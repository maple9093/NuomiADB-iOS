import Foundation
import Security

/// RSA-2048 identity used for ADB AUTH, persisted in the iOS Keychain.
/// Signing follows AOSP: PKCS#1 v1.5 with the SHA-1 DigestInfo prefix over
/// the 20-byte token (token is already a digest, it is not hashed again).
/// Public key is exported in Android's RSAPublicKey binary layout
/// (libcrypto_utils/android_pubkey.cpp), base64 + " name\0".
final class ADBKey {
    private let privateKey: SecKey
    private static let tag = Data("com.aple.nuomiadb.adbkey".utf8)

    init() throws {
        if let existing = Self.loadFromKeychain() {
            privateKey = existing
        } else {
            privateKey = try Self.generate()
        }
    }

    private static func loadFromKeychain() -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tag,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecReturnRef as String: true,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let ref = item else { return nil }
        return (ref as! SecKey)
    }

    private static func generate() throws -> SecKey {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: tag,
            ],
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
            let msg = error.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "unknown"
            throw ADBError.keyFailed("生成 RSA 密钥失败：\(msg)")
        }
        return key
    }

    /// Delete the stored identity; next connection will pair as a new host.
    static func deleteStoredKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tag,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
        ]
        SecItemDelete(query as CFDictionary)
    }

    func sign(token: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(privateKey,
                                              .rsaSignatureDigestPKCS1v15SHA1,
                                              token as CFData,
                                              &error) as Data? else {
            let msg = error.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "unknown"
            throw ADBError.keyFailed("签名失败：\(msg)")
        }
        return sig
    }

    /// Payload for AUTH(RSAPUBLICKEY): base64(android_pubkey) + " nuomi-adb@iphone\0"
    func androidPublicKeyPayload() throws -> Data {
        guard let pub = SecKeyCopyPublicKey(privateKey) else {
            throw ADBError.keyFailed("无法导出公钥")
        }
        var error: Unmanaged<CFError>?
        guard let der = SecKeyCopyExternalRepresentation(pub, &error) as Data? else {
            throw ADBError.keyFailed("无法导出公钥数据")
        }
        let (modulus, exponent) = try Self.parseRSAPublicKeyDER(der)
        let encoded = Self.androidEncode(modulus: modulus, exponent: exponent)
        var payload = Data(encoded.base64EncodedString().utf8)
        payload.append(Data(" nuomi-adb@iphone".utf8))
        payload.append(0)
        return payload
    }

    // MARK: - DER parsing (SEQUENCE { INTEGER modulus, INTEGER exponent })

    static func parseRSAPublicKeyDER(_ der: Data) throws -> (modulus: Data, exponent: UInt32) {
        var reader = DERReader(data: der)
        let seq = try reader.readTLV(expectedTag: 0x30)
        var inner = DERReader(data: seq)
        var modulus = try inner.readTLV(expectedTag: 0x02)
        let expBytes = try inner.readTLV(expectedTag: 0x02)
        while modulus.count > 1 && modulus.first == 0 { modulus.removeFirst() }
        guard modulus.count == 256 else {
            throw ADBError.keyFailed("RSA 模数长度异常：\(modulus.count)")
        }
        var exponent: UInt32 = 0
        for b in expBytes { exponent = (exponent << 8) | UInt32(b) }
        return (modulus, exponent)
    }

    // MARK: - Android RSAPublicKey encoding

    /// struct RSAPublicKey { u32 len; u32 n0inv; u32 modulus[64]; u32 rr[64]; int exponent; }
    /// All little-endian. rr = R^2 mod n with R = 2^(32*64).
    static func androidEncode(modulus: Data, exponent: UInt32) -> Data {
        let words = modulusWordsLE(modulus) // 64 words, little-endian order
        let n0inv = montgomeryN0Inv(words[0])
        let rr = montgomeryRR(modulusWords: words)
        var out = Data()
        out.appendLE(64)
        out.appendLE(n0inv)
        for w in words { out.appendLE(w) }
        for w in rr { out.appendLE(w) }
        out.appendLE(exponent)
        return out
    }

    static func modulusWordsLE(_ modulusBE: Data) -> [UInt32] {
        var bytes = [UInt8](modulusBE)
        if bytes.count < 256 {
            bytes = [UInt8](repeating: 0, count: 256 - bytes.count) + bytes
        }
        var words = [UInt32](repeating: 0, count: 64)
        for i in 0..<64 {
            // word i (LE) = bytes[255-4i-3 ..< 255-4i+1] big-endian within word
            let base = 252 - 4 * i
            words[i] = (UInt32(bytes[base]) << 24)
                | (UInt32(bytes[base + 1]) << 16)
                | (UInt32(bytes[base + 2]) << 8)
                | UInt32(bytes[base + 3])
        }
        return words
    }

    /// -n^-1 mod 2^32 via Newton iteration.
    static func montgomeryN0Inv(_ n0: UInt32) -> UInt32 {
        var inv: UInt32 = 1
        for _ in 0..<5 {
            inv = inv &* (2 &- n0 &* inv)
        }
        return 0 &- inv
    }

    /// R^2 mod n, R = 2^2048, by 4096 doublings modulo n.
    static func montgomeryRR(modulusWords n: [UInt32]) -> [UInt32] {
        var result = [UInt32](repeating: 0, count: 65)
        result[0] = 1
        var modulus = n + [0] // 65 words
        for _ in 0..<4096 {
            // result <<= 1
            var carry: UInt32 = 0
            for i in 0..<65 {
                let newCarry = result[i] >> 31
                result[i] = (result[i] << 1) | carry
                carry = newCarry
            }
            if compare(result, modulus) >= 0 {
                subtract(&result, modulus)
            }
        }
        modulus.removeLast()
        return Array(result[0..<64])
    }

    private static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            if a[i] != b[i] { return a[i] > b[i] ? 1 : -1 }
        }
        return 0
    }

    private static func subtract(_ a: inout [UInt32], _ b: [UInt32]) {
        var borrow: Int64 = 0
        for i in 0..<a.count {
            let v = Int64(a[i]) - Int64(b[i]) - borrow
            if v < 0 {
                a[i] = UInt32(v + (1 << 32))
                borrow = 1
            } else {
                a[i] = UInt32(v)
                borrow = 0
            }
        }
    }
}

private struct DERReader {
    let data: Data
    var offset: Int = 0

    mutating func readTLV(expectedTag: UInt8) throws -> Data {
        guard offset < data.count else { throw ADBError.keyFailed("DER 数据截断") }
        let tag = data[data.startIndex + offset]; offset += 1
        guard tag == expectedTag else { throw ADBError.keyFailed("DER 标签异常") }
        guard offset < data.count else { throw ADBError.keyFailed("DER 数据截断") }
        var length = Int(data[data.startIndex + offset]); offset += 1
        if length & 0x80 != 0 {
            let numBytes = length & 0x7f
            guard numBytes >= 1 && numBytes <= 4 && offset + numBytes <= data.count else {
                throw ADBError.keyFailed("DER 长度异常")
            }
            length = 0
            for _ in 0..<numBytes {
                length = (length << 8) | Int(data[data.startIndex + offset])
                offset += 1
            }
        }
        guard offset + length <= data.count else { throw ADBError.keyFailed("DER 数据截断") }
        let start = data.startIndex + offset
        let value = data[start..<(start + length)]
        offset += length
        return Data(value)
    }
}
