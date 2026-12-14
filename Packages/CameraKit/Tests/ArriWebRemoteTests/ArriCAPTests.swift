import CryptoKit
import Foundation
import Network
import Testing
@testable import ArriWebRemote
@testable import CameraCore

// MARK: - ALF-2 .cube → .aml encoder

@Test func arriLookFileEncodesCubeToALF2WithValidCRCAndBlueFastestOrder() throws {
    // 2×2×2 identity-like cube with distinct R, G, B channel ramps to verify axis transposition (cube R-fastest → ALF-2 B-fastest).
    let cubeText = """
        TITLE "Test"
        LUT_3D_SIZE 2
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
    let aml = try ArriLookFile.encodeLook(data: Data(cubeText.utf8), sourceFilename: "ShowLUT")
    #expect(aml.count == ArriLookFile.alf2Size)
    #expect(ArriLookFile.isALF2(aml))

    // Verify stored CRC-32 at offset 8 matches IEEE CRC-32 of bytes[12...].
    let storedCRC = aml.withUnsafeBytes { $0.load(fromByteOffset: 8, as: UInt32.self).littleEndian }
    #expect(storedCRC == ArriLookFile.crc32(aml.dropFirst(12)))

    // Helper to read (R, G, B) uint16 at ALF-2 (r, g, b) index where B is fastest: r*33*33 + g*33 + b.
    func rgb(_ r: Int, _ g: Int, _ b: Int) -> (UInt16, UInt16, UInt16) {
        let off = 1648 + (r * 33 * 33 + g * 33 + b) * 6
        return aml.withUnsafeBytes { raw in
            (raw.load(fromByteOffset: off, as: UInt16.self).littleEndian,
             raw.load(fromByteOffset: off + 2, as: UInt16.self).littleEndian,
             raw.load(fromByteOffset: off + 4, as: UInt16.self).littleEndian)
        }
    }
    #expect(rgb(0, 0, 0) == (0, 0, 0))
    #expect(rgb(32, 0, 0) == (65535, 0, 0), "pure red lives at r=32 (slowest axis in ALF-2)")
    #expect(rgb(0, 32, 0) == (0, 65535, 0), "pure green lives at g=32 (middle axis)")
    #expect(rgb(0, 0, 32) == (0, 0, 65535), "pure blue lives at b=32 (fastest axis in ALF-2)")
    #expect(rgb(32, 32, 32) == (65535, 65535, 65535))

    // Native ALF-2 binary passes through untouched.
    #expect(try ArriLookFile.encodeLook(data: aml, sourceFilename: "Ignored") == aml)
}

@Test func arriLookFileEncodesCubeToALF4WithValidCRCAndBlueFastestOrder() throws {
    let cubeText = """
        LUT_3D_SIZE 2
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
    let alf4 = try ArriLookFile.encodeLook(data: Data(cubeText.utf8), sourceFilename: "Nature", format: .alf4)
    #expect(alf4.count == ArriLookFile.alf4Size)
    #expect(ArriLookFile.isALF4(alf4))

    let storedSize = alf4.withUnsafeBytes { $0.load(fromByteOffset: 8, as: UInt32.self).littleEndian }
    let storedCRC = alf4.withUnsafeBytes { $0.load(fromByteOffset: 12, as: UInt32.self).littleEndian }
    #expect(Int(storedSize) == ArriLookFile.alf4Size)
    #expect(storedCRC == ArriLookFile.crc32(alf4.dropFirst(16)))

    func rgb(_ r: Int, _ g: Int, _ b: Int) -> (UInt16, UInt16, UInt16) {
        let off = 1624 + (r * 33 * 33 + g * 33 + b) * 6
        return alf4.withUnsafeBytes { raw in
            (raw.load(fromByteOffset: off, as: UInt16.self).littleEndian,
             raw.load(fromByteOffset: off + 2, as: UInt16.self).littleEndian,
             raw.load(fromByteOffset: off + 4, as: UInt16.self).littleEndian)
        }
    }
    #expect(rgb(0, 0, 0) == (0, 0, 0))
    #expect(rgb(32, 0, 0) == (65535, 0, 0), "pure red on slowest axis")
    #expect(rgb(0, 32, 0) == (0, 65535, 0), "pure green on middle axis")
    #expect(rgb(0, 0, 32) == (0, 0, 65535), "pure blue on fastest axis")
    #expect(rgb(32, 32, 32) == (65535, 65535, 65535))

    // Native ALF-4 binary passes through untouched when targeting .alf4, and is rejected when targeting .alf2.
    #expect(try ArriLookFile.encodeLook(data: alf4, sourceFilename: "Ignored", format: .alf4) == alf4)
    #expect(throws: ArriLookFile.Error.self) {
        _ = try ArriLookFile.encodeLook(data: alf4, sourceFilename: "WrongBody", format: .alf2)
    }
    var corrupt = alf4
    corrupt[2000] ^= 0xFF
    #expect(throws: ArriLookFile.Error.self) {
        _ = try ArriLookFile.encodeLook(data: corrupt, sourceFilename: "Corrupt", format: .alf4)
    }
}

@Test func arriLookFileAppliesCustomCubeDomainAndCAPAllowsOnlySafeOpcodes() throws {
    // Non-default domain [0.25, 0.75] must clamp inputs <= 0.25 to 0 and >= 0.75 to 1.
    let cubeText = """
        LUT_3D_SIZE 2
        DOMAIN_MIN 0.25 0.25 0.25
        DOMAIN_MAX 0.75 0.75 0.75
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
    let aml = try ArriLookFile.encodeLook(data: Data(cubeText.utf8), sourceFilename: "ShrunkDomain", format: .alf2)
    // At r = 8/32 = 0.25, normalized domain coord is 0.0 → red output must be 0.
    // At r = 24/32 = 0.75, normalized domain coord is 1.0 → red output must be 65535.
    let offLow = 1648 + (8 * 33 * 33) * 6
    let offHigh = 1648 + (24 * 33 * 33) * 6
    let rLow = aml.withUnsafeBytes { $0.load(fromByteOffset: offLow, as: UInt16.self).littleEndian }
    let rHigh = aml.withUnsafeBytes { $0.load(fromByteOffset: offHigh, as: UInt16.self).littleEndian }
    #expect(rLow == 0)
    #expect(rHigh == 65535)

    // Pin CAP opcodes to the exact safe allowlist — no delete, format, erase or factory-reset opcodes exist.
    let safeOpcodes: Set<UInt16> = [
        ArriCAPClient.Command.requestPwdChallenge.rawValue,
        ArriCAPClient.Command.password.rawValue,
        ArriCAPClient.Command.clientName.rawValue,
        ArriCAPClient.Command.welcome.rawValue,
        ArriCAPClient.Command.loadLookFile.rawValue,
        ArriCAPClient.Command.addLookFile.rawValue,
        ArriCAPClient.Command.renameLookFile.rawValue,
        ArriCAPClient.Command.getLookFile.rawValue,
    ]
    #expect(safeOpcodes == [0x0081, 0x0082, 0x0083, 0x0087, 0x00B1, 0x00F0, 0x00F1, 0x00F3])
}

@Test func arriCAPClientTimesOutCleanlyWhenServerGoesSilent() async throws {
    // Silent TCP listener accepts connection and never sends Welcome (simulates dropped HaLow link without FIN).
    let listener = try NWListener(using: .tcp, on: .any)
    let queue = DispatchQueue(label: "SilentCAPServer")
    let port: UInt16 = try await withCheckedThrowingContinuation { cont in
        listener.newConnectionHandler = { conn in conn.start(queue: queue) }
        listener.stateUpdateHandler = { state in
            if case .ready = state, let p = listener.port?.rawValue { cont.resume(returning: p) }
            else if case .failed(let e) = state { cont.resume(throwing: e) }
        }
        listener.start(queue: queue)
    }
    defer { listener.cancel() }

    let started = ContinuousClock.now
    let client = ArriCAPClient(host: "127.0.0.1", port: port, password: "arri", timeout: 0.4)
    await #expect(throws: ArriCAPClient.Error.timedOut) {
        try await client.loadLookFile(filename: "Any.AML")
    }
    let elapsed = ContinuousClock.now - started
    #expect(elapsed < .seconds(2), "timeout must cancel the underlying NWConnection immediately, not hang")
}

@Test func arriDesqueezeNormalizationAndBonjourDisplayNames() {
    #expect(ArriFormat.desqueezeLabel("1.00") == "Off")
    #expect(ArriFormat.desqueezeLabel("1.0") == "Off")
    #expect(ArriFormat.desqueezeLabel("1.0x") == "Off")
    #expect(ArriFormat.desqueezeLabel("None") == "Off")
    #expect(ArriFormat.desqueezeLabel("1.25") == "1.25x")
    #expect(ArriFormat.desqueezeLabel("1.30") == "1.3x")
    #expect(ArriFormat.desqueezeLabel("1.50") == "1.5x")
    #expect(ArriFormat.desqueezeLabel("1.65") == "1.65x")
    #expect(ArriFormat.desqueezeLabel("1.80") == "1.8x")
    #expect(ArriFormat.desqueezeLabel("2.00") == "2.0x")

    #expect(ArriAdverts.Advert.displayName(for: "MINI-LF-00001") == "ALEXA Mini LF")
    #expect(ArriAdverts.Advert.displayName(for: "mini-10001") == "ALEXA Mini")
    #expect(ArriAdverts.Advert.displayName(for: "ALEXA35-55555") == "ALEXA 35")
    #expect(ArriAdverts.Advert.displayName(for: "AMIRA-12345") == "AMIRA")
}

// MARK: - CAP TCP protocol against in-process fake CAP server

final class FakeCAPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "FakeCAPServer")
    private let lock = NSLock()
    let expectedPassword: String
    let challenge = "cap-test-challenge-127.0.0.1"
    var storedLooks: [String: Data] = [:]
    var loadedLook: String?

    init(password: String = "arri") throws {
        self.expectedPassword = password
        self.listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { cont in
            listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let port = self?.listener.port?.rawValue { cont.resume(returning: port) }
                case .failed(let err):
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        // Send Welcome (0x0087) immediately on connect
        var welcome = Data()
        ArriCAPClient.appendU16(&welcome, 0x0004); ArriCAPClient.appendU16(&welcome, 0x0000)
        ArriCAPClient.appendU16(&welcome, 0x0004); ArriCAPClient.appendU16(&welcome, 0x010A)
        welcome.append(ArriCAPClient.tlvString("ALEXA Mini LF"))
        conn.send(content: ArriCAPClient.frame(msgType: 0x03, msgID: 0, cmd: 0x0087, payload: welcome), completion: .idempotent)
        readNext(conn, buffer: Data())
    }

    private func readNext(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, _ in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            while buf.count >= 8 {
                let plen = Int(ArriCAPClient.readU32(buf, at: 0))
                guard buf.count >= 8 + plen else { break }
                let msgID = buf[5]
                let cmd = ArriCAPClient.readU16(buf, at: 6)
                let body = buf.subdata(in: 8..<(8 + plen))
                buf = buf.subdata(in: (8 + plen)..<buf.count)
                let reply = self.respond(cmd: cmd, body: body)
                conn.send(content: ArriCAPClient.frame(msgType: 0x02, msgID: msgID, cmd: cmd, payload: reply), completion: .idempotent)
            }
            if !isComplete { self.readNext(conn, buffer: buf) }
        }
    }

    private func ok(_ extra: Data = Data()) -> Data {
        var out = Data()
        ArriCAPClient.appendU16(&out, 0x0004); ArriCAPClient.appendU16(&out, 0x0000)
        out.append(extra)
        return out
    }

    private func err(_ code: UInt16) -> Data {
        var out = Data()
        ArriCAPClient.appendU16(&out, 0x0004); ArriCAPClient.appendU16(&out, code)
        return out
    }

    private func readTLV(_ data: Data, at offset: Int) -> (tag: UInt16, value: Data, next: Int)? {
        guard data.count >= offset + 6 else { return nil }
        let tag = ArriCAPClient.readU16(data, at: offset)
        let len = Int(ArriCAPClient.readU32(data, at: offset + 2))
        guard data.count >= offset + 6 + len else { return nil }
        return (tag, data.subdata(in: (offset + 6)..<(offset + 6 + len)), offset + 6 + len)
    }

    private func respond(cmd: UInt16, body: Data) -> Data {
        switch cmd {
        case 0x0081: // RequestPwdChallenge
            return ok(ArriCAPClient.tlvString(challenge))
        case 0x0082: // Password
            guard let tlv = readTLV(body, at: 0), tlv.tag == 0x000A else { return err(0x0009) }
            let want = ArriCAPClient.authDigest(password: expectedPassword, challenge: Data(challenge.utf8))
            return tlv.value == want ? ok() : err(0x0002)
        case 0x0083: // ClientName
            return ok()
        case 0x00F0: // AddLookFile(stem, blob) → appends .AML
            guard let s = readTLV(body, at: 0), s.tag == 0x0009,
                  let b = readTLV(body, at: s.next), b.tag == 0x000A,
                  let stem = String(data: s.value, encoding: .utf8) else { return err(0x0009) }
            lock.withLock { storedLooks["\(stem).AML"] = b.value }
            return ok()
        case 0x00F1: // RenameLookFile(oldFilename, newStem) → appends .AML
            guard let old = readTLV(body, at: 0), old.tag == 0x0009,
                  let neo = readTLV(body, at: old.next), neo.tag == 0x0009,
                  let oldName = String(data: old.value, encoding: .utf8),
                  let newStem = String(data: neo.value, encoding: .utf8) else { return err(0x0009) }
            let found: Bool = lock.withLock {
                guard let existing = storedLooks.removeValue(forKey: oldName) else { return false }
                storedLooks["\(newStem).AML"] = existing
                return true
            }
            return found ? ok() : err(0x0010)
        case 0x00B1: // LoadLookFile(filename)
            guard let s = readTLV(body, at: 0), s.tag == 0x0009,
                  let name = String(data: s.value, encoding: .utf8) else { return err(0x0009) }
            let exists = lock.withLock {
                if storedLooks[name] != nil { loadedLook = name; return true }
                return false
            }
            return exists ? ok() : err(0x0010)
        case 0x00F3: // GetLookFile(filename)
            guard let s = readTLV(body, at: 0), s.tag == 0x0009,
                  let name = String(data: s.value, encoding: .utf8) else { return err(0x0009) }
            guard let bytes = lock.withLock({ storedLooks[name] }) else { return err(0x0010) }
            return ok(ArriCAPClient.tlvBlob(bytes))
        default:
            return err(0x0001)
        }
    }
}

@Test func arriCAPClientUploadsRenamesLoadsAndDownloadsLooks() async throws {
    let server = try FakeCAPServer(password: "arri")
    let port = try await server.start()
    defer { server.stop() }

    let client = ArriCAPClient(host: "127.0.0.1", port: port, password: "arri", timeout: 5)
    let sample = Data("KOLA-fake-aml-bytes".utf8)
    try await client.addLookFile(name: "ShowLook.aml", data: sample)
    #expect(server.storedLooks["ShowLook.AML"] == sample)

    try await client.renameLookFile(from: "ShowLook.AML", to: "NightLook")
    #expect(server.storedLooks["ShowLook.AML"] == nil)
    #expect(server.storedLooks["NightLook.AML"] == sample)

    try await client.loadLookFile(filename: "NightLook.AML")
    #expect(server.loadedLook == "NightLook.AML")

    let downloaded = try await client.getLookFile(filename: "NightLook.AML")
    #expect(downloaded == sample)

    let badAuth = ArriCAPClient(host: "127.0.0.1", port: port, password: "wrong", timeout: 5)
    await #expect(throws: ArriCAPClient.Error.authFailed) {
        try await badAuth.addLookFile(name: "Fail", data: sample)
    }
}
