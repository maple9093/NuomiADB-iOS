import Foundation

/// ADB wire protocol message (AOSP protocol.txt).
/// 24-byte little-endian header + payload.
struct ADBMessage {
    enum Command: UInt32 {
        case sync = 0x434e5953 // SYNC (obsolete)
        case cnxn = 0x4e584e43 // CNXN
        case auth = 0x48545541 // AUTH
        case open = 0x4e45504f // OPEN
        case okay = 0x59414b4f // OKAY
        case clse = 0x45534c43 // CLSE
        case wrte = 0x45545257 // WRTE
        case stls = 0x534c5453 // STLS
    }

    var command: Command
    var arg0: UInt32
    var arg1: UInt32
    var payload: Data

    static let headerSize = 24
    /// Original protocol version. We deliberately announce the old version so
    /// Android 4.2 head units (which verify the byte-sum checksum) accept us.
    static let protocolVersion: UInt32 = 0x0100_0000
    static let maxPayload: UInt32 = 256 * 1024

    func encoded() -> Data {
        var out = Data(capacity: Self.headerSize + payload.count)
        out.appendLE(command.rawValue)
        out.appendLE(arg0)
        out.appendLE(arg1)
        out.appendLE(UInt32(payload.count))
        // Field is named data_crc32 but is a plain byte sum in protocol v1.
        var sum: UInt32 = 0
        for b in payload { sum = sum &+ UInt32(b) }
        out.appendLE(sum)
        out.appendLE(command.rawValue ^ 0xffff_ffff)
        out.append(payload)
        return out
    }

    /// Decode one header. Returns nil if fewer than 24 bytes are available.
    /// Throws on bad magic.
    static func decodeHeader(_ data: Data) throws -> (command: Command, arg0: UInt32, arg1: UInt32, length: Int)? {
        guard data.count >= headerSize else { return nil }
        let cmdRaw = data.leUInt32(at: 0)
        let magic = data.leUInt32(at: 20)
        guard magic == (cmdRaw ^ 0xffff_ffff) else { throw ADBError.badMagic }
        guard let cmd = Command(rawValue: cmdRaw) else { throw ADBError.unknownCommand(cmdRaw) }
        return (cmd, data.leUInt32(at: 4), data.leUInt32(at: 8), Int(data.leUInt32(at: 12)))
    }
}

enum ADBError: LocalizedError {
    case badMagic
    case unknownCommand(UInt32)
    case connectionFailed(String)
    case disconnected
    case timeout(String)
    case authFailed(String)
    case streamRefused(String)
    case syncFailed(String)
    case keyFailed(String)
    case notConnected
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .badMagic: return "协议错误：报文校验失败"
        case .unknownCommand(let c): return String(format: "协议错误：未知命令 0x%08x", c)
        case .connectionFailed(let s): return "连接失败：\(s)"
        case .disconnected: return "连接已断开"
        case .timeout(let s): return "超时：\(s)"
        case .authFailed(let s): return "授权失败：\(s)"
        case .streamRefused(let s): return "设备拒绝了服务：\(s)"
        case .syncFailed(let s): return "文件传输失败：\(s)"
        case .keyFailed(let s): return "密钥错误：\(s)"
        case .notConnected: return "尚未连接车机"
        case .invalidInput(let s): return s
        }
    }
}

extension Data {
    mutating func appendLE(_ v: UInt32) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func leUInt32(at offset: Int) -> UInt32 {
        let b0 = UInt32(self[startIndex + offset])
        let b1 = UInt32(self[startIndex + offset + 1]) << 8
        let b2 = UInt32(self[startIndex + offset + 2]) << 16
        let b3 = UInt32(self[startIndex + offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    mutating func appendLE16(_ v: UInt16) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
