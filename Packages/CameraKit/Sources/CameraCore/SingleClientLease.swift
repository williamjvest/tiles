import Foundation
import Network
import os
#if canImport(UIKit)
import UIKit
#endif

/// Coordinates exclusive access to single-client cameras (Sony PTP-IP and Sony VENICE) across multiple Tiles
/// instances on the same local network or HaLow mesh.
///
/// - When a Tiles instance holds a live connection to a single-client camera, it advertises the camera's normalized
///   host in a lightweight `_tiles-lease._tcp` Bonjour TXT record (`v=1`, `id`, `dev`, `hosts`).
/// - Other Tiles instances browse `_tiles-lease._tcp` (metadata-only, zero TCP traffic while idle). If a peer already
///   holds a single-client camera, this instance pauses in `.inUse("In use by <device>")` instead of knocking on the
///   camera or tripping up a VENICE.
/// - When the peer backgrounds, quits, or disconnects, its Bonjour record disappears and this instance reconnects
///   automatically.
/// - When the operator explicitly taps **Take Over**, this instance sends a single-line
///   `TILES-LEASE 1 RELEASE <host> <device>\n` message to the peer's listener so the peer drops cleanly without
///   tug-of-war retries.
public final class SingleClientLease: @unchecked Sendable {
    public static let serviceType = "_tiles-lease._tcp"
    static let protocolPrefix = "TILES-LEASE 1 RELEASE "

    public struct PeerLease: Sendable, Equatable {
        public let instanceID: String
        public let deviceName: String
        let endpoint: NWEndpoint
    }

    public let instanceID: String
    public let deviceName: String

    private let queue = DispatchQueue(label: "com.toldwell.tiles.single-client-lease")
    private let lock = OSAllocatedUnfairLock()
    private var claimedHosts: Set<String> = []
    private var peerLeases: [String: PeerLease] = [:]
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var isBrowsing = false
    private var startedBrowsingAt: Date?

    private var onPeersChanged: (@Sendable ([String: String]) -> Void)?
    private var onReleaseRequested: (@Sendable (_ host: String, _ requester: String) -> Void)?

    public init(
        instanceID: String = String(UUID().uuidString.prefix(8)).lowercased(),
        deviceName: String? = nil,
        onPeersChanged: (@Sendable ([String: String]) -> Void)? = nil,
        onReleaseRequested: (@Sendable (_ host: String, _ requester: String) -> Void)? = nil
    ) {
        self.instanceID = instanceID
        self.deviceName = Self.sanitizeDeviceName(deviceName ?? Self.defaultDeviceName())
        self.onPeersChanged = onPeersChanged
        self.onReleaseRequested = onReleaseRequested
    }

    public func setCallbacks(
        onPeersChanged: @escaping @Sendable ([String: String]) -> Void,
        onReleaseRequested: @escaping @Sendable (_ host: String, _ requester: String) -> Void
    ) {
        lock.withLock {
            self.onPeersChanged = onPeersChanged
            self.onReleaseRequested = onReleaseRequested
        }
    }

    /// Normalizes a camera host string for lease matching (lowercased, trimmed, stripped of trailing dot/brackets).
    public static func normalizeHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]"), host.count > 2 {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    /// True for loopback addresses used by local test fakes; skipped in production stores so parallel tests stay isolated.
    public static func isLoopback(_ raw: String) -> Bool {
        let host = normalizeHost(raw)
        return host == "localhost" || host == "::1" || host == "127.0.0.1" || host.hasPrefix("127.")
    }

    /// Current peer owner device name for `host`, if another Tiles instance on the network is claiming it.
    public func peerOwner(for host: String) -> String? {
        let key = Self.normalizeHost(host)
        return lock.withLock { peerLeases[key]?.deviceName }
    }

    /// True when browsing was just started within `window` seconds (used to give mDNS a short initial peek before
    /// connecting to a single-client camera on app launch/resume).
    public func needsInitialPeek(window: TimeInterval = 0.35) -> Bool {
        lock.withLock {
            guard isBrowsing, let started = startedBrowsingAt else { return false }
            return Date().timeIntervalSince(started) < window
        }
    }

    /// Starts browsing for peer leases on the local network. Safe to call repeatedly.
    public func startBrowsing() {
        let shouldStart: Bool = lock.withLock {
            if isBrowsing { return false }
            isBrowsing = true
            startedBrowsingAt = Date()
            return true
        }
        guard shouldStart else { return }

        let params = NWParameters()
        params.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.handleBrowseResults(results)
        }
        browser.stateUpdateHandler = { [weak self] state in
            guard case .failed = state, let self else { return }
            self.lock.withLock {
                self.browser?.cancel()
                self.browser = nil
                self.isBrowsing = false
                self.startedBrowsingAt = nil
            }
        }
        lock.withLock { self.browser = browser }
        browser.start(queue: queue)
    }

    /// Updates the set of single-client camera hosts this Tiles instance is currently connected to.
    /// Starts advertising when non-empty; stops advertising immediately when empty.
    public func setClaimedHosts(_ hosts: Set<String>) {
        let normalized = Set(hosts.map(Self.normalizeHost).filter { !$0.isEmpty })
        let changed: Bool = lock.withLock {
            if claimedHosts == normalized { return false }
            claimedHosts = normalized
            return true
        }
        guard changed else { return }
        if normalized.isEmpty {
            stopAdvertising()
        } else {
            updateAdvertisement(hosts: normalized)
        }
    }

    /// Stops both advertising (releasing all leases immediately on mDNS) and browsing.
    public func stop() {
        let (oldListener, oldBrowser): (NWListener?, NWBrowser?) = lock.withLock {
            let l = listener; listener = nil
            let b = browser; browser = nil
            claimedHosts = []
            peerLeases = [:]
            isBrowsing = false
            startedBrowsingAt = nil
            return (l, b)
        }
        oldListener?.cancel()
        oldBrowser?.cancel()
    }

    /// Asks the peer currently holding `host` to release it cleanly so this device can take over.
    /// Returns true if the peer acknowledged `"OK"`, false if no peer was found or it didn't answer in time.
    public func requestRelease(host: String, timeout: TimeInterval = 2.0) async -> Bool {
        let key = Self.normalizeHost(host)
        guard let peer = lock.withLock({ peerLeases[key] }) else { return false }
        let line = "\(Self.protocolPrefix)\(key) \(deviceName)\n"
        return await Self.sendRelease(to: peer.endpoint, payload: Data(line.utf8), timeout: timeout, queue: queue)
    }

    // MARK: - Advertising

    private func updateAdvertisement(hosts: Set<String>) {
        let txt = Self.makeTXTRecord(instanceID: instanceID, deviceName: deviceName, hosts: hosts)
        let service = NWListener.Service(name: "tiles-\(instanceID)", type: Self.serviceType, txtRecord: txt)
        let existing = lock.withLock { listener }
        if let existing {
            existing.service = service
            return
        }
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        guard let newListener = try? NWListener(using: params) else { return }
        newListener.service = service
        newListener.newConnectionHandler = { [weak self] conn in
            self?.handleIncomingRelease(conn)
        }
        newListener.stateUpdateHandler = { [weak self] state in
            guard case .failed = state else { return }
            if let self {
                self.lock.withLock {
                    if self.listener === newListener { self.listener = nil }
                }
            }
            newListener.cancel()
        }
        lock.withLock { listener = newListener }
        newListener.start(queue: queue)
    }

    private func stopAdvertising() {
        let old = lock.withLock { () -> NWListener? in
            let l = listener; listener = nil; return l
        }
        old?.cancel()
    }

    // MARK: - Browsing

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        var next: [String: PeerLease] = [:]
        for result in results {
            guard case .bonjour(let txt) = result.metadata else { continue }
            guard let parsed = Self.parseTXTRecord(txt), parsed.instanceID != instanceID else { continue }
            let lease = PeerLease(instanceID: parsed.instanceID, deviceName: parsed.deviceName, endpoint: result.endpoint)
            for host in parsed.hosts {
                // Deterministic tie-breaker if two peers ever list the same host briefly: keep lexicographically smaller id.
                if let existing = next[host], existing.instanceID <= lease.instanceID { continue }
                next[host] = lease
            }
        }
        let snapshot = next
        let (changed, owners, callback): (Bool, [String: String], (@Sendable ([String: String]) -> Void)?) = lock.withLock {
            let oldOwners = peerLeases.mapValues(\.deviceName)
            peerLeases = snapshot
            let newOwners = snapshot.mapValues(\.deviceName)
            return (oldOwners != newOwners, newOwners, onPeersChanged)
        }
        if changed { callback?(owners) }
    }

    // MARK: - Incoming RELEASE protocol

    private func handleIncomingRelease(_ conn: NWConnection) {
        conn.start(queue: queue)
        // Hard 2 s cap on any incoming client so a stray scanner can never hold a socket open.
        queue.asyncAfter(deadline: .now() + 2) { [weak conn] in conn?.cancel() }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 256) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, !data.isEmpty,
                  let text = String(data: data, encoding: .utf8),
                  let parsed = Self.parseReleaseLine(text) else {
                conn.cancel()
                return
            }
            let (isClaimed, callback): (Bool, (@Sendable (String, String) -> Void)?) = self.lock.withLock {
                (self.claimedHosts.contains(parsed.host), self.onReleaseRequested)
            }
            guard isClaimed else {
                conn.send(content: Data("NO\n".utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            callback?(parsed.host, parsed.requester)
            conn.send(content: Data("OK\n".utf8), completion: .contentProcessed { _ in conn.cancel() })
        }
    }

    private static func sendRelease(
        to endpoint: NWEndpoint,
        payload: Data,
        timeout: TimeInterval,
        queue: DispatchQueue
    ) async -> Bool {
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let conn = NWConnection(to: endpoint, using: params)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                let finished = OSAllocatedUnfairLock(initialState: false)
                @Sendable func finish(_ ok: Bool) {
                    let first = finished.withLock { done -> Bool in
                        if done { return false }
                        done = true
                        return true
                    }
                    guard first else { return }
                    conn.cancel()
                    cont.resume(returning: ok)
                }

                queue.asyncAfter(deadline: .now() + timeout) { finish(false) }

                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        conn.send(content: payload, completion: .contentProcessed { err in
                            guard err == nil else { finish(false); return }
                            conn.receive(minimumIncompleteLength: 1, maximumLength: 32) { data, _, _, rerr in
                                guard rerr == nil, let data,
                                      let reply = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                                    finish(false); return
                                }
                                finish(reply == "OK")
                            }
                        })
                    case .failed, .cancelled:
                        finish(false)
                    default:
                        break
                    }
                }
                conn.start(queue: queue)
            }
        } onCancel: {
            conn.cancel()
        }
    }

    // MARK: - TXT & Wire helpers

    static func makeTXTRecord(instanceID: String, deviceName: String, hosts: Set<String>) -> NWTXTRecord {
        var record = NWTXTRecord()
        record["v"] = "1"
        record["id"] = instanceID
        record["dev"] = sanitizeDeviceName(deviceName)
        record["hosts"] = hosts.sorted().joined(separator: ",")
        return record
    }

    static func parseTXTRecord(_ record: NWTXTRecord) -> (instanceID: String, deviceName: String, hosts: [String])? {
        guard record["v"] == "1",
              let id = record["id"], !id.isEmpty,
              let rawHosts = record["hosts"], !rawHosts.isEmpty else { return nil }
        let dev = sanitizeDeviceName(record["dev"] ?? "another Tiles device")
        let hosts = rawHosts.split(separator: ",").map { normalizeHost(String($0)) }.filter { !$0.isEmpty }
        guard !hosts.isEmpty else { return nil }
        return (id, dev, hosts)
    }

    static func parseReleaseLine(_ text: String) -> (host: String, requester: String)? {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        guard firstLine.hasPrefix(protocolPrefix) else { return nil }
        let rest = firstLine.dropFirst(protocolPrefix.count).trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let host = normalizeHost(String(parts[0]))
        guard !host.isEmpty else { return nil }
        let requester = parts.count > 1 ? sanitizeDeviceName(String(parts[1])) : "another Tiles device"
        return (host, requester)
    }

    static func sanitizeDeviceName(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let capped = String(cleaned.prefix(40))
        return capped.isEmpty ? "another Tiles device" : capped
    }

    private static func defaultDeviceName() -> String {
        #if os(iOS)
        return ProcessInfo.processInfo.hostName.hasSuffix(".local")
            ? String(ProcessInfo.processInfo.hostName.dropLast(6))
            : "another Tiles device"
        #else
        return Host.current().localizedName ?? "another Tiles Mac"
        #endif
    }
}
