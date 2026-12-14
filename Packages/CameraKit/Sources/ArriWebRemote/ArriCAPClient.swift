import CryptoKit
import Foundation
import Network

/// Minimal ARRI Camera Access Protocol (CAP) TCP client (port 5055) for Look file management:
/// upload (`AddLookFile` `0x00F0`), rename (`RenameLookFile` `0x00F1`), load (`LoadLookFile` `0x00B1`),
/// and download (`GetLookFile` `0x00F3`).
///
/// Verified live against an ALEXA Mini LF (SUP 7.3.2, CAP 1.10) on 2026-12-13:
/// - Framing: 8-byte header (`u32 BE payloadLen`, `u8 msgType`, `u8 msgID`, `u16 BE cmdCode`) + TLV payload.
/// - TLVs: `0x0004` u16, `0x0009` u32-len UTF-8 string, `0x000A` u32-len raw byte blob.
/// - Auth: receive `Welcome` (`0x0087`) → send `RequestPwdChallenge` (`0x0081`) → send `Password` (`0x0082`)
///   with `MD5(password + challenge)` as `0x000A` blob → send `ClientName` (`0x0083`).
public struct ArriCAPClient: Sendable {
    public static let defaultPort: UInt16 = 5055

    public let host: String
    public let port: UInt16
    public let password: String
    public let timeout: TimeInterval

    public enum Error: Swift.Error, LocalizedError, Equatable, Sendable {
        case invalidAddress(String)
        case authFailed
        case status(UInt16, command: UInt16)
        case protocolError(String)
        case connectionFailed(String)
        case timedOut

        public var errorDescription: String? {
            switch self {
            case .invalidAddress(let h): "Invalid CAP address: \(h)"
            case .authFailed: "CAP authentication failed — check the CAP password on the camera."
            case .status(0x0010, _): "Look file not found on the camera."
            case .status(let code, let cmd): String(format: "Camera rejected CAP 0x%04X (status 0x%04X).", cmd, code)
            case .protocolError(let msg): "CAP protocol error: \(msg)"
            case .connectionFailed(let msg): "Couldn't connect to CAP on port 5055: \(msg)"
            case .timedOut: "Camera CAP server did not respond in time."
            }
        }
    }

    public enum Command: UInt16, Sendable {
        case requestPwdChallenge = 0x0081
        case password = 0x0082
        case clientName = 0x0083
        case welcome = 0x0087
        case loadLookFile = 0x00B1
        case addLookFile = 0x00F0
        case renameLookFile = 0x00F1
        case getLookFile = 0x00F3
    }

    public init(host: String, port: UInt16 = defaultPort, password: String = "arri", timeout: TimeInterval = 20) {
        self.host = host
        self.port = port
        self.password = password
        self.timeout = timeout
    }

    /// Uploads a Look file (`.aml` binary) under `name` (without extension; the camera appends `.AML`).
    public func addLookFile(name: String, data: Data) async throws {
        let stem = Self.stripLookExtension(name)
        guard !stem.isEmpty else { throw Error.protocolError("empty look name") }
        try await withSession { session in
            _ = try await session.call(.addLookFile, payload: Self.tlvString(stem) + Self.tlvBlob(data))
        }
    }

    /// Renames an installed Look file (`oldFilename`, e.g. `"MyLook.AML"`) to `newName` (stem; camera appends `.AML`).
    public func renameLookFile(from oldFilename: String, to newName: String) async throws {
        let stem = Self.stripLookExtension(newName)
        guard !oldFilename.isEmpty, !stem.isEmpty else { throw Error.protocolError("empty look name") }
        try await withSession { session in
            _ = try await session.call(.renameLookFile, payload: Self.tlvString(oldFilename) + Self.tlvString(stem))
        }
    }

    /// Loads an installed Look file (`filename`, e.g. `"MyLook.AML"`) onto the camera.
    public func loadLookFile(filename: String) async throws {
        guard !filename.isEmpty else { throw Error.protocolError("empty look filename") }
        try await withSession { session in
            _ = try await session.call(.loadLookFile, payload: Self.tlvString(filename))
        }
    }

    /// Downloads an installed Look file's `.aml` bytes from the camera.
    public func getLookFile(filename: String) async throws -> Data {
        try await withSession { session in
            let body = try await session.call(.getLookFile, payload: Self.tlvString(filename))
            // Reply payload: [0004 0000] status + [000a len32 bytes...]
            guard body.count >= 10,
                  Self.readU16(body, at: 4) == 0x000A else {
                throw Error.protocolError("unexpected GetLookFile reply")
            }
            let len = Int(Self.readU32(body, at: 6))
            guard body.count >= 10 + len else { throw Error.protocolError("truncated GetLookFile blob") }
            return body.subdata(in: 10..<(10 + len))
        }
    }

    // MARK: - Wire encoding

    public static func tlvString(_ text: String) -> Data {
        let utf8 = Data(text.utf8)
        var out = Data(capacity: 6 + utf8.count)
        appendU16(&out, 0x0009)
        appendU32(&out, UInt32(utf8.count))
        out.append(utf8)
        return out
    }

    public static func tlvBlob(_ bytes: Data) -> Data {
        var out = Data(capacity: 6 + bytes.count)
        appendU16(&out, 0x000A)
        appendU32(&out, UInt32(bytes.count))
        out.append(bytes)
        return out
    }

    public static func authDigest(password: String, challenge: Data) -> Data {
        var input = Data(password.utf8)
        input.append(challenge)
        return Data(Insecure.MD5.hash(data: input))
    }

    public static func stripLookExtension(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = (trimmed as NSString).pathExtension.lowercased()
        return ["aml", "alf", "alf4", "alf4c", "cube"].contains(ext) ? (trimmed as NSString).deletingPathExtension : trimmed
    }

    static func frame(msgType: UInt8, msgID: UInt8, cmd: UInt16, payload: Data) -> Data {
        var out = Data(capacity: 8 + payload.count)
        appendU32(&out, UInt32(payload.count))
        out.append(msgType)
        out.append(msgID)
        appendU16(&out, cmd)
        out.append(payload)
        return out
    }

    static func appendU16(_ data: inout Data, _ v: UInt16) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    static func appendU32(_ data: inout Data, _ v: UInt32) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    static func readU16(_ data: Data, at offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return (UInt16(data[i]) << 8) | UInt16(data[i + 1])
    }

    static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24) | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8) | UInt32(data[i + 3])
    }

    // MARK: - Authenticated short-lived session

    private func withSession<T: Sendable>(_ work: @Sendable (Session) async throws -> T) async throws -> T {
        let bareHost = host.split(separator: ":").first.map(String.init) ?? host
        guard !bareHost.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw Error.invalidAddress(host)
        }
        let conn = NWConnection(host: NWEndpoint.Host(bareHost), port: nwPort, using: .tcp)
        let session = Session(connection: conn, timeout: timeout)
        defer { session.close() }
        try await session.connect()
        // 1. Receive Welcome (0x0087)
        let welcome = try await session.receiveMessage()
        guard welcome.cmd == Command.welcome.rawValue else {
            throw Error.protocolError(String(format: "expected Welcome (0x0087), got 0x%04X", welcome.cmd))
        }
        // 2. RequestPwdChallenge (0x0081)
        let chalReply = try await session.call(.requestPwdChallenge)
        guard chalReply.count >= 10, Self.readU16(chalReply, at: 4) == 0x0009 else {
            throw Error.protocolError("missing challenge string")
        }
        let chalLen = Int(Self.readU32(chalReply, at: 6))
        guard chalReply.count >= 10 + chalLen else { throw Error.protocolError("truncated challenge") }
        let challenge = chalReply.subdata(in: 10..<(10 + chalLen))
        // 3. Password (0x0082)
        do {
            _ = try await session.call(.password, payload: Self.tlvBlob(Self.authDigest(password: password, challenge: challenge)))
        } catch Error.status {
            throw Error.authFailed
        }
        // 4. ClientName (0x0083)
        _ = try await session.call(.clientName, payload: Self.tlvString("Tiles"))
        return try await work(session)
    }

    private final class Session: @unchecked Sendable {
        private let connection: NWConnection
        private let queue = DispatchQueue(label: "ArriCAPClient")
        private let timeout: TimeInterval
        private var nextID: UInt8 = 2

        init(connection: NWConnection, timeout: TimeInterval) {
            self.connection = connection
            self.timeout = timeout
        }

        /// Maximum accepted CAP reply payload (4 MB; Look files are ~217 KB, frame grabs ~1–2 MB).
        private static let maxPayloadBytes = 4 * 1024 * 1024

        func connect() async throws {
            try await withTimeout(timeout) {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Swift.Error>) in
                        let settled = OSAllocatedUnfairLock(initialState: false)
                        self.connection.stateUpdateHandler = { state in
                            switch state {
                            case .ready:
                                if settled.withLock({ let was = $0; $0 = true; return !was }) {
                                    cont.resume()
                                }
                            case .failed(let err):
                                if settled.withLock({ let was = $0; $0 = true; return !was }) {
                                    cont.resume(throwing: Error.connectionFailed(err.localizedDescription))
                                }
                            case .cancelled:
                                if settled.withLock({ let was = $0; $0 = true; return !was }) {
                                    cont.resume(throwing: Error.connectionFailed("cancelled"))
                                }
                            default:
                                break
                            }
                        }
                        self.connection.start(queue: self.queue)
                    }
                } onCancel: {
                    self.connection.cancel()
                }
            }
        }

        func close() {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }

        func call(_ command: Command, payload: Data = Data()) async throws -> Data {
            let id = nextID
            nextID = nextID == 255 ? 2 : nextID + 1
            let packet = ArriCAPClient.frame(msgType: 0x01, msgID: id, cmd: command.rawValue, payload: payload)
            try await sendAll(packet)
            while true {
                let msg = try await receiveMessage()
                if msg.type == 0x03 { continue } // ignore asynchronous camera events
                guard msg.id == id else { continue }
                guard msg.body.count >= 4, ArriCAPClient.readU16(msg.body, at: 0) == 0x0004 else {
                    throw Error.protocolError("missing CAP status word")
                }
                let status = ArriCAPClient.readU16(msg.body, at: 2)
                guard status == 0 else { throw Error.status(status, command: command.rawValue) }
                return msg.body
            }
        }

        func receiveMessage() async throws -> (type: UInt8, id: UInt8, cmd: UInt16, body: Data) {
            let hdr = try await receiveExact(8)
            let plen = Int(ArriCAPClient.readU32(hdr, at: 0))
            guard plen >= 0, plen <= Self.maxPayloadBytes else {
                throw Error.protocolError("CAP payload size \(plen) exceeds limit")
            }
            let type = hdr[4]
            let id = hdr[5]
            let cmd = ArriCAPClient.readU16(hdr, at: 6)
            let body = plen > 0 ? try await receiveExact(plen) : Data()
            return (type, id, cmd, body)
        }

        private func sendAll(_ data: Data) async throws {
            let sendTimeout = max(timeout, Double(data.count) * 8.0 / 32_000.0 + 15.0)
            try await withTimeout(sendTimeout) {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Swift.Error>) in
                        self.connection.send(content: data, completion: .contentProcessed { err in
                            if let err { cont.resume(throwing: Error.connectionFailed(err.localizedDescription)) }
                            else { cont.resume() }
                        })
                    }
                } onCancel: {
                    self.connection.cancel()
                }
            }
        }

        private func receiveExact(_ count: Int) async throws -> Data {
            try await withTimeout(timeout) {
                try await withTaskCancellationHandler {
                    var buf = Data()
                    buf.reserveCapacity(count)
                    while buf.count < count {
                        let remaining = count - buf.count
                        let chunk: Data = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Swift.Error>) in
                            self.connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, isComplete, err in
                                if let err {
                                    cont.resume(throwing: Error.connectionFailed(err.localizedDescription))
                                } else if let data, !data.isEmpty {
                                    cont.resume(returning: data)
                                } else if isComplete {
                                    cont.resume(throwing: Error.connectionFailed("connection closed"))
                                } else {
                                    cont.resume(returning: Data())
                                }
                            }
                        }
                        buf.append(chunk)
                    }
                    return buf
                } onCancel: {
                    self.connection.cancel()
                }
            }
        }
    }
}

import os

private func withTimeout<T: Sendable>(_ seconds: TimeInterval, operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw ArriCAPClient.Error.timedOut
        }
        guard let result = try await group.next() else { throw ArriCAPClient.Error.timedOut }
        group.cancelAll()
        return result
    }
}
