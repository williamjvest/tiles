import Foundation
import os
import Testing
@testable import CameraCore

@Suite("Single-client safeguards")
struct SingleClientLeaseTests {

    @Test("Only Sony network (PTP-IP) and VENICE are single-client; ARRI, Blackmagic, USB and demo are not")
    func singleClientClassification() {
        #expect(CameraConnection.sony(SonyConnection()).isSingleClient(host: "192.0.2.50"))
        #expect(!CameraConnection.sony(SonyConnection()).isSingleClient(host: "usb:12345"))
        #expect(CameraConnection.venice(VeniceConnection(host: "192.0.2.60", username: "admin")).isSingleClient(host: "192.0.2.60"))
        #expect(!CameraConnection.arri(ArriConnection(host: "192.0.2.178")).isSingleClient(host: "192.0.2.178"))
        #expect(!CameraConnection.blackmagic(BlackmagicConnection(host: "192.0.2.70")).isSingleClient(host: "192.0.2.70"))
        #expect(!CameraConnection.blackmagicBluetooth(BlackmagicBluetoothConnection(peripheralID: UUID(), name: "PYXIS")).isSingleClient(host: "bt:abc"))
        #expect(!CameraConnection.demo(.alexaMiniLF).isSingleClient(host: "demo"))
    }

    @Test("TXT record and RELEASE wire parsing sanitize inputs and reject malformed frames")
    func wireHelpers() {
        let txt = SingleClientLease.makeTXTRecord(
            instanceID: "abcd1234",
            deviceName: "Cart iPad\nInjected",
            hosts: ["192.0.2.50", "192.0.2.60."]
        )
        let parsed = SingleClientLease.parseTXTRecord(txt)
        #expect(parsed?.instanceID == "abcd1234")
        #expect(parsed?.deviceName == "Cart iPad Injected")
        #expect(parsed?.hosts == ["192.0.2.50", "192.0.2.60"])

        let rel = SingleClientLease.parseReleaseLine("TILES-LEASE 1 RELEASE 192.0.2.50 AC iPhone\n")
        #expect(rel?.host == "192.0.2.50")
        #expect(rel?.requester == "AC iPhone")

        #expect(SingleClientLease.parseReleaseLine("GET / HTTP/1.1\r\n") == nil)
        #expect(SingleClientLease.parseReleaseLine("TILES-LEASE 1 RELEASE \n") == nil)
        #expect(SingleClientLease.isLoopback("127.0.0.1"))
        #expect(SingleClientLease.isLoopback("localhost"))
        #expect(!SingleClientLease.isLoopback("192.0.2.50"))
    }

    /// Minimal scripted backend for verifying CameraController's `.inUse` retry suppression and Take Over hooks.
    private final class ScriptedBackend: CameraBackend, @unchecked Sendable {
        let updates: AsyncStream<CameraState>
        private let continuation: AsyncStream<CameraState>.Continuation
        private let lock = OSAllocatedUnfairLock()
        private var _connectCalls = 0
        private var _disconnectCalls = 0
        var connectResult: ConnectionState = .inUse("Another controller is connected.")

        var connectCalls: Int { lock.withLock { _connectCalls } }
        var disconnectCalls: Int { lock.withLock { _disconnectCalls } }

        init() {
            var cont: AsyncStream<CameraState>.Continuation!
            updates = AsyncStream { cont = $0 }
            continuation = cont
        }

        func connect() async {
            let result = lock.withLock { () -> ConnectionState in
                _connectCalls += 1
                return connectResult
            }
            var state = CameraState()
            state.connection = result
            continuation.yield(state)
        }

        func disconnect() async {
            lock.withLock { _disconnectCalls += 1 }
            var state = CameraState()
            state.connection = .disconnected
            continuation.yield(state)
        }

        func send(_ command: CameraCommand) async {}
    }

    @MainActor
    @Test("CameraController never auto-retries on .inUse, keeps .inUse across trailing disconnect, and reconnects on peer release or Take Over")
    func controllerInUseLifecycle() async throws {
        let backend = ScriptedBackend()
        backend.connectResult = .inUse("Another controller is connected.")
        let controller = CameraController(
            slot: CameraSlot(label: "A", color: .red, host: "192.0.2.50"),
            backend: backend,
            initialRetryDelay: 0.02
        )
        defer { controller.disconnect() }

        func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 2.0) async {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline, !condition() {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        controller.start()
        await waitUntil { controller.state.connection == .inUse("Another controller is connected.") }
        #expect(controller.state.connection == .inUse("Another controller is connected."))
        // Wait well past initialRetryDelay (0.02 s) to prove .inUse never auto-retries.
        try await Task.sleep(for: .milliseconds(200))
        #expect(backend.connectCalls == 1, ".inUse must never schedule automatic retries")

        // Hold for a peer lease: stays .inUse even after backend.disconnect() emits .disconnected.
        backend.connectResult = .connected
        controller.holdInUse("In use by Cart iPad")
        try await Task.sleep(for: .milliseconds(150))
        #expect(controller.state.connection == .inUse("In use by Cart iPad"))
        #expect(backend.connectCalls == 1)

        // When the peer releases, controller automatically reconnects.
        controller.connectAfterPeerRelease()
        await waitUntil { controller.state.connection == .connected }
        #expect(backend.connectCalls == 2)
        #expect(controller.state.connection == .connected)

        // Explicit Take Over from `.inUse` invokes `onTakeOver` instead of connecting blindly.
        var takeOverFired = false
        controller.onTakeOver = { cam in
            takeOverFired = true
            cam.connectNow()
        }
        controller.holdInUse("In use by Cart iPad")
        await waitUntil { controller.state.connection == .inUse("In use by Cart iPad") }
        #expect(controller.state.connection == .inUse("In use by Cart iPad"))
        controller.reconnectNow()
        await waitUntil { controller.state.connection == .connected }
        #expect(takeOverFired)
        #expect(backend.connectCalls == 3)
        #expect(controller.state.connection == .connected)
    }

    @Test("Two SingleClientLease peers discover each other over Bonjour and coordinate a clean RELEASE handoff",
          .timeLimit(.minutes(1)))
    func bonjourPeerDiscoveryAndRelease() async throws {
        let testHost = "198.51.100.\(Int.random(in: 20...240))"
        let releaseReceived = OSAllocatedUnfairLock(initialState: (host: "", requester: ""))

        let peerA = SingleClientLease(
            instanceID: "peera001",
            deviceName: "Cart iPad",
            onReleaseRequested: { host, requester in
                releaseReceived.withLock { $0 = (host, requester) }
            }
        )
        let peerB = SingleClientLease(
            instanceID: "peerb002",
            deviceName: "AC iPhone"
        )
        defer {
            peerA.stop()
            peerB.stop()
        }

        peerB.startBrowsing()
        peerA.setClaimedHosts([testHost])

        // Wait up to 5 s for mDNS on the local machine to deliver peerA's TXT record to peerB.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, peerB.peerOwner(for: testHost) == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(peerB.peerOwner(for: testHost) == "Cart iPad")

        // Peer B asks Peer A to release the host cleanly.
        let ok = await peerB.requestRelease(host: testHost, timeout: 3.0)
        #expect(ok)
        let got = releaseReceived.withLock { $0 }
        #expect(got.host == testHost)
        #expect(got.requester == "AC iPhone")

        // Peer A drops the claim → Peer B sees the host free again.
        peerA.setClaimedHosts([])
        let clearDeadline = Date().addingTimeInterval(5)
        while Date() < clearDeadline, peerB.peerOwner(for: testHost) != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(peerB.peerOwner(for: testHost) == nil)
    }
}
