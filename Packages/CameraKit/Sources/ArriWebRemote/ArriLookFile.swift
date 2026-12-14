import Foundation

/// ARRI Look File 2 (ALF-2, `.aml`) binary encoder and `.cube` 3D LUT parser.
///
/// Verified byte-for-byte against a real ALEXA Mini LF (SUP 7.3.2) `.aml` pulled via CAP `GetLookFile`:
/// - `0x0000` (4 B): magic `"KOLA"` (`0x414C4F4B` LE)
/// - `0x0004` (4 B): version `3` (u32 LE)
/// - `0x0008` (4 B): IEEE CRC-32 of `bytes[12...]` (u32 LE)
/// - `0x000C` (4 B): CDL/parameter table offset `1408` (`0x0580`)
/// - `0x0010` (4 B): parameter count `30` (`30 × 8 = 240` bytes → ends at `1648`)
/// - `0x0014` (4 B): 3D LUT data offset `1648` (`0x0670`)
/// - `0x0018` (4 B): 3D LUT grid size `33` (`0x21`)
/// - `0x001C` (4 B): `0x001E0000` (format flags)
/// - `0x0020` (4 B): `0x00240000` (format flags)
/// - `0x0100` (256 B): null-terminated source filename (e.g. `"ShowLUT.cube"`)
/// - `0x0540` (64 B): null-terminated target colorspace (`"com.apple.proapps.colorspace.rec1886"`)
/// - `0x0580` (240 B): 30 neutral `(u32 LE paramID, f32 LE value)` pairs
/// - `0x0670` (215,622 B): `33 × 33 × 33 × 3` uint16 LE (`0…65535`), **blue-fastest** (`r * 33 * 33 + g * 33 + b`).
public enum ArriLookFile {
    public enum Format: Sendable, Equatable {
        /// ARRI Look File 2 (`.aml`): ALEXA Mini, Mini LF, AMIRA, LF, SXT (LogC3).
        case alf2
        /// ARRI Look File 4 (`.alf4`): ALEXA 35, ALEXA 35 Xtreme, ALEXA 265 (LogC4 / ACM).
        case alf4
    }

    public static let magic = Data("KOLA".utf8)
    public static let alf4Magic = Data("3FLA".utf8)
    public static let alf2Size = 1648 + 33 * 33 * 33 * 3 * 2  // 217,270 bytes
    public static let alf4Size = 1624 + 33 * 33 * 33 * 3 * 2  // 217,246 bytes

    public enum Error: Swift.Error, LocalizedError, Equatable, Sendable {
        case invalidCube(String)

        public var errorDescription: String? {
            switch self {
            case .invalidCube(let why): "Invalid LUT file: \(why)"
            }
        }
    }

    public struct Cube: Sendable, Equatable {
        public var size: Int
        /// Standard `.cube` order: red-fastest (`b * size * size + g * size + r`), 3 floats `[r, g, b]` per entry.
        public var values: [Float]
        public var domainMin: (Float, Float, Float)
        public var domainMax: (Float, Float, Float)

        public static func == (lhs: Cube, rhs: Cube) -> Bool {
            lhs.size == rhs.size && lhs.values == rhs.values
                && lhs.domainMin.0 == rhs.domainMin.0 && lhs.domainMin.1 == rhs.domainMin.1 && lhs.domainMin.2 == rhs.domainMin.2
                && lhs.domainMax.0 == rhs.domainMax.0 && lhs.domainMax.1 == rhs.domainMax.1 && lhs.domainMax.2 == rhs.domainMax.2
        }
    }

    /// True when `data` is already a binary ALF-2 `.aml` file (`KOLA` magic).
    public static func isALF2(_ data: Data) -> Bool {
        data.count >= 28 && data.prefix(4) == magic
    }

    /// True when `data` is already a binary ALF-4 `.alf4` file (`3FLA` magic).
    public static func isALF4(_ data: Data) -> Bool {
        data.count >= 28 && data.prefix(4) == alf4Magic
    }

    /// Maximum accepted `.cube` text file size (25 MB — a 65³ cube is ~8 MB).
    public static let maxCubeBytes = 25 * 1024 * 1024

    /// Returns native `.aml` / `.alf4` data after validating format compatibility, byte length and CRC-32, or parses
    /// a `.cube` file and wraps it into ALF-2 (`.aml`) or ALF-4 (`.alf4`) matching the target camera body.
    public static func encodeLook(data: Data, sourceFilename: String, format: Format = .alf2) throws -> Data {
        if isALF2(data) {
            guard format == .alf2 else {
                throw Error.invalidCube("this camera requires ALF-4 (.alf4) Looks, not ALF-2 (.aml)")
            }
            try validateALF2(data)
            return data
        }
        if isALF4(data) {
            guard format == .alf4 else {
                throw Error.invalidCube("this camera requires ALF-2 (.aml) Looks, not ALF-4 (.alf4)")
            }
            try validateALF4(data)
            return data
        }
        let cube = try parseCube(data)
        switch format {
        case .alf2: return buildALF2(from: cube, sourceFilename: sourceFilename)
        case .alf4: return buildALF4(from: cube, sourceFilename: sourceFilename)
        }
    }

    public static func validateALF2(_ data: Data) throws {
        guard data.count >= 28, data.prefix(4) == magic else {
            throw Error.invalidCube("not a valid ALF-2 (.aml) file")
        }
        let storedCRC = data.withUnsafeBytes { $0.load(fromByteOffset: 8, as: UInt32.self).littleEndian }
        let computed = crc32(data.dropFirst(12))
        guard storedCRC == computed else {
            throw Error.invalidCube("ALF-2 (.aml) checksum mismatch — file may be corrupt")
        }
    }

    public static func validateALF4(_ data: Data) throws {
        guard data.count >= 28, data.prefix(4) == alf4Magic else {
            throw Error.invalidCube("not a valid ALF-4 (.alf4) file")
        }
        let storedSize = data.withUnsafeBytes { $0.load(fromByteOffset: 8, as: UInt32.self).littleEndian }
        guard Int(storedSize) == data.count else {
            throw Error.invalidCube("ALF-4 (.alf4) size mismatch — file may be truncated")
        }
        let storedCRC = data.withUnsafeBytes { $0.load(fromByteOffset: 12, as: UInt32.self).littleEndian }
        let computed = crc32(data.dropFirst(16))
        guard storedCRC == computed else {
            throw Error.invalidCube("ALF-4 (.alf4) checksum mismatch — file may be corrupt")
        }
    }

    /// Parses an Adobe/Resolve `.cube` 3D LUT file.
    public static func parseCube(_ data: Data) throws -> Cube {
        guard data.count <= maxCubeBytes else {
            throw Error.invalidCube("file exceeds 25 MB limit")
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw Error.invalidCube("not readable text")
        }
        var size = 0
        var domainMin: (Float, Float, Float) = (0, 0, 0)
        var domainMax: (Float, Float, Float) = (1, 1, 1)
        var values: [Float] = []

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let first = parts.first else { continue }
            if first == "LUT_3D_SIZE", parts.count >= 2, let n = Int(parts[1]) {
                guard (2...129).contains(n) else { throw Error.invalidCube("unsupported LUT_3D_SIZE \(n)") }
                size = n
                values.reserveCapacity(n * n * n * 3)
                continue
            }
            if first == "DOMAIN_MIN", parts.count >= 4,
               let r = Float(parts[1]), let g = Float(parts[2]), let b = Float(parts[3]) {
                domainMin = (r, g, b)
                continue
            }
            if first == "DOMAIN_MAX", parts.count >= 4,
               let r = Float(parts[1]), let g = Float(parts[2]), let b = Float(parts[3]) {
                domainMax = (r, g, b)
                continue
            }
            if parts.count == 3,
               let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]),
               r.isFinite, g.isFinite, b.isFinite {
                values.append(r)
                values.append(g)
                values.append(b)
            }
        }
        guard size >= 2 else { throw Error.invalidCube("missing LUT_3D_SIZE") }
        let expected = size * size * size * 3
        guard values.count == expected else {
            throw Error.invalidCube("expected \(size * size * size) RGB entries, found \(values.count / 3)")
        }
        return Cube(size: size, values: values, domainMin: domainMin, domainMax: domainMax)
    }

    /// Encodes a parsed 3D cube into a 217,270-byte ALF-2 `.aml` binary (resampling trilinearly to 33³ if needed).
    public static func buildALF2(from cube: Cube, sourceFilename: String) -> Data {
        var bytes = Data(count: alf2Size)
        func writeU32(_ offset: Int, _ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes.replaceSubrange(offset..<(offset + 4), with: $0) }
        }
        func writeF32(_ offset: Int, _ value: Float) {
            writeU32(offset, value.bitPattern)
        }
        func writeCString(_ offset: Int, _ text: String, maxBytes: Int) {
            let utf8 = Data(text.utf8.prefix(max(0, maxBytes - 1)))
            bytes.replaceSubrange(offset..<(offset + utf8.count), with: utf8)
        }

        // Header
        bytes.replaceSubrange(0..<4, with: magic)
        writeU32(4, 3)                  // version 3
        writeU32(12, 1408)              // CDL/parameter table offset (0x0580)
        writeU32(16, UInt32(neutralParams.count))  // 30 parameters
        writeU32(20, 1648)              // 3D LUT offset (0x0670)
        writeU32(24, 33)                // 3D LUT size
        writeU32(28, 0x001E_0000)
        writeU32(32, 0x0024_0000)

        let cleanName = sourceFilename.hasSuffix(".cube") ? sourceFilename : "\(sourceFilename).cube"
        writeCString(256, cleanName, maxBytes: 256)
        writeCString(1344, "com.apple.proapps.colorspace.rec1886", maxBytes: 64)

        // Neutral CDL + video parameter block (offset 1408)
        for (i, pair) in neutralParams.enumerated() {
            let off = 1408 + i * 8
            writeU32(off, pair.id)
            writeF32(off + 4, pair.value)
        }

        // 33×33×33 3D LUT in ARRI blue-fastest order (r * 33 * 33 + g * 33 + b), uint16 LE scaled 0…65535.
        let grid = 33
        let isDefaultDomain = cube.domainMin == (0, 0, 0) && cube.domainMax == (1, 1, 1)
        bytes.withUnsafeMutableBytes { raw in
            let out = raw.baseAddress!.advanced(by: 1648).assumingMemoryBound(to: UInt16.self)
            var idx = 0
            for r in 0..<grid {
                let rf = Float(r) / Float(grid - 1)
                for g in 0..<grid {
                    let gf = Float(g) / Float(grid - 1)
                    for b in 0..<grid {
                        let bf = Float(b) / Float(grid - 1)
                        let rgb: (Float, Float, Float)
                        if cube.size == grid && isDefaultDomain {
                            let src = (b * grid * grid + g * grid + r) * 3
                            rgb = (cube.values[src], cube.values[src + 1], cube.values[src + 2])
                        } else {
                            rgb = sampleTrilinear(cube: cube, r: rf, g: gf, b: bf)
                        }
                        out[idx] = toU16(rgb.0).littleEndian
                        out[idx + 1] = toU16(rgb.1).littleEndian
                        out[idx + 2] = toU16(rgb.2).littleEndian
                        idx += 3
                    }
                }
            }
        }

        // IEEE CRC-32 over bytes[12...] stored at offset 8
        let checksum = crc32(bytes.dropFirst(12))
        writeU32(8, checksum)
        return bytes
    }

    /// Encodes a parsed 3D cube into a 217,246-byte ALF-4 (`.alf4`) binary for ALEXA 35 / ALEXA 265 (LogC4 / ACM),
    /// verified byte-for-byte against ARRI's official Look Library LogC4 `.alf4` files.
    public static func buildALF4(from cube: Cube, sourceFilename: String, description: String? = nil) -> Data {
        var bytes = Data(count: alf4Size)
        func writeU16(_ offset: Int, _ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes.replaceSubrange(offset..<(offset + 2), with: $0) }
        }
        func writeU32(_ offset: Int, _ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes.replaceSubrange(offset..<(offset + 4), with: $0) }
        }
        func writeF32(_ offset: Int, _ value: Float) {
            writeU32(offset, value.bitPattern)
        }
        func writeCString(_ offset: Int, _ text: String, maxBytes: Int) -> Int {
            let utf8 = Data(text.utf8.prefix(max(0, maxBytes - 1)))
            bytes.replaceSubrange(offset..<(offset + utf8.count), with: utf8)
            return utf8.count
        }

        let cleanName = sourceFilename.hasSuffix(".cube") ? sourceFilename : "\(sourceFilename).cube"
        let desc = description ?? (cleanName as NSString).deletingPathExtension

        // File header (0x0000..0x00FF)
        bytes.replaceSubrange(0..<4, with: alf4Magic)
        writeU32(4, 3)                            // version 3
        writeU32(8, UInt32(alf4Size))             // total file size (217,246 = 0x3509E)
        let descLen = writeCString(256, desc, maxBytes: 256)
        writeU32(16, UInt32(descLen))             // description string length
        writeU32(20, 1280)                        // CDL parameter table offset (0x0500)
        writeU32(24, UInt32(alf4NeutralParams.count))  // 11 parameters
        _ = writeCString(28, "com.arri.blackbox.alf4", maxBytes: 64)
        writeU32(92, 1368)                        // LUT descriptor offset (0x0558)
        writeU32(100, 1)                          // LUT count
        writeU32(104, 1368)                       // first LUT descriptor offset

        // Neutral CDL + intensity parameter block (offset 1280, 11 × 8 = 88 B → 1368)
        for (i, pair) in alf4NeutralParams.enumerated() {
            let off = 1280 + i * 8
            writeU32(off, pair.id)
            writeF32(off + 4, pair.value)
        }

        // LUT descriptor block (offset 1368 / 0x0558, 256 B → 1624 / 0x0658)
        let cs = "com.arri.colorspace.awg4.d65.logcv4"
        let csLen = writeCString(1370, cs, maxBytes: 64)
        writeU16(1368, UInt16(csLen))
        writeU16(1434, 33)                        // 3D LUT grid size
        writeU16(1436, 65535)                     // max uint16 scale
        let fnLen = writeCString(1442, cleanName, maxBytes: 64)
        writeU16(1440, UInt16(fnLen))
        writeU32(1506, 1624)                      // LUT data offset (0x0658)

        // 33×33×33 3D LUT in ARRI blue-fastest order (r * 33 * 33 + g * 33 + b), uint16 LE scaled 0…65535.
        let grid = 33
        let isDefaultDomain = cube.domainMin == (0, 0, 0) && cube.domainMax == (1, 1, 1)
        bytes.withUnsafeMutableBytes { raw in
            let out = raw.baseAddress!.advanced(by: 1624).assumingMemoryBound(to: UInt16.self)
            var idx = 0
            for r in 0..<grid {
                let rf = Float(r) / Float(grid - 1)
                for g in 0..<grid {
                    let gf = Float(g) / Float(grid - 1)
                    for b in 0..<grid {
                        let bf = Float(b) / Float(grid - 1)
                        let rgb: (Float, Float, Float)
                        if cube.size == grid && isDefaultDomain {
                            let src = (b * grid * grid + g * grid + r) * 3
                            rgb = (cube.values[src], cube.values[src + 1], cube.values[src + 2])
                        } else {
                            rgb = sampleTrilinear(cube: cube, r: rf, g: gf, b: bf)
                        }
                        out[idx] = toU16(rgb.0).littleEndian
                        out[idx + 1] = toU16(rgb.1).littleEndian
                        out[idx + 2] = toU16(rgb.2).littleEndian
                        idx += 3
                    }
                }
            }
        }

        // IEEE CRC-32 over bytes[16...] stored at offset 12
        let checksum = crc32(bytes.dropFirst(16))
        writeU32(12, checksum)
        return bytes
    }

    private static func toU16(_ v: Float) -> UInt16 {
        let clamped = min(max(v, 0), 1)
        return UInt16((clamped * 65535.0).rounded())
    }

    private static func sampleTrilinear(cube: Cube, r: Float, g: Float, b: Float) -> (Float, Float, Float) {
        let n = cube.size
        let maxIdx = Float(n - 1)
        func norm(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
            guard hi > lo else { return min(max(v, 0), 1) }
            return min(max((v - lo) / (hi - lo), 0), 1)
        }
        let rx = norm(r, cube.domainMin.0, cube.domainMax.0) * maxIdx
        let gx = norm(g, cube.domainMin.1, cube.domainMax.1) * maxIdx
        let bx = norm(b, cube.domainMin.2, cube.domainMax.2) * maxIdx
        let r0 = Int(rx), g0 = Int(gx), b0 = Int(bx)
        let r1 = min(r0 + 1, n - 1), g1 = min(g0 + 1, n - 1), b1 = min(b0 + 1, n - 1)
        let dr = rx - Float(r0), dg = gx - Float(g0), db = bx - Float(b0)

        func entry(_ ri: Int, _ gi: Int, _ bi: Int) -> (Float, Float, Float) {
            let i = (bi * n * n + gi * n + ri) * 3
            return (cube.values[i], cube.values[i + 1], cube.values[i + 2])
        }
        func lerp(_ a: (Float, Float, Float), _ b: (Float, Float, Float), _ t: Float) -> (Float, Float, Float) {
            (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
        }
        let c00 = lerp(entry(r0, g0, b0), entry(r1, g0, b0), dr)
        let c10 = lerp(entry(r0, g1, b0), entry(r1, g1, b0), dr)
        let c01 = lerp(entry(r0, g0, b1), entry(r1, g0, b1), dr)
        let c11 = lerp(entry(r0, g1, b1), entry(r1, g1, b1), dr)
        return lerp(lerp(c00, c10, dg), lerp(c01, c11, dg), db)
    }

    /// Standard IEEE 802.3 CRC-32 (polynomial `0xEDB88320`), matching ALF-2's header checksum at offset 8.
    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
            }
        }
        return ~crc
    }

    /// The 30 neutral ALF-2 CDL & video parameter defaults captured from an ALEXA Mini LF (SUP 7.3.2) `.aml`.
    private static let neutralParams: [(id: UInt32, value: Float)] = [
        (0x0BC3, 1.0), (0x0BC4, 1.0), (0x0BC5, 1.0),
        (0x0BB9, 0.0), (0x0BBA, 0.0), (0x0BBB, 0.0),
        (0x0BCD, 1.0), (0x0BCE, 1.0), (0x0BCF, 1.0),
        (0x0BE0, 1.0), (0x0FA2, 0.5), (0x0FA1, 0.5),
        (0x13B0, 1.0), (0x13BB, 1.0),
        (0x13C5, 1.0), (0x13C6, 1.0), (0x13C7, 1.0), (0x13C8, 1.0),
        (0x13C9, 1.0), (0x13CA, 1.0), (0x13CB, 1.0), (0x13CC, 1.0),
        (0x13CD, 1.0), (0x13CE, 1.0), (0x13CF, 1.0), (0x13D0, 1.0),
        (0x13D1, 0.0), (0x13D2, 0.0), (0x13D3, 0.0), (0x1F41, 0.0),
    ]

    /// The 11 neutral ALF-4 CDL + intensity parameters (0x2716 = 100% look intensity, 0x0BE0 = saturation, CDL).
    private static let alf4NeutralParams: [(id: UInt32, value: Float)] = [
        (0x2716, 1.0), (0x0BE0, 1.0),
        (0x0BC3, 1.0), (0x0BC4, 1.0), (0x0BC5, 1.0),
        (0x0BB9, 0.0), (0x0BBA, 0.0), (0x0BBB, 0.0),
        (0x0BCD, 1.0), (0x0BCE, 1.0), (0x0BCF, 1.0),
    ]
}
