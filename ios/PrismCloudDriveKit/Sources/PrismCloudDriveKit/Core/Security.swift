import Foundation
#if canImport(Security)
import Security
#endif

/// Opaque credential storage. The production implementation is the device-only
/// Keychain; tests inject `MemoryCredentialVault`.
public protocol CredentialVault: Sendable {
    func read(_ key: String) throws -> Data?
    func write(_ data: Data, key: String) throws
    func delete(_ key: String)
}

public final class MemoryCredentialVault: CredentialVault, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init() {}

    public func read(_ key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    public func write(_ data: Data, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = data
    }

    public func delete(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }

    public func keys() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(storage.keys).sorted()
    }
}

#if canImport(Security)
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`: never synced to iCloud,
/// never restored to another iPhone, unreadable while the device is locked.
public final class KeychainCredentialVault: CredentialVault, @unchecked Sendable {
    public let service: String
    private let lock = NSLock()

    public init(service: String = "studio.prism.clouddrive") {
        self.service = service
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key,
         kSecAttrSynchronizable as String: false]
    }

    public func read(_ key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        var query = query(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw PrismError.denied }
        return data
    }

    public func write(_ data: Data, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let fields: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(query(key) as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(key)
            add.merge(fields) { _, new in new }
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw PrismError.denied }
        } else if status != errSecSuccess {
            throw PrismError.denied
        }
    }

    public func delete(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        SecItemDelete(query(key) as CFDictionary)
    }
}
#endif

public enum SecureRandom {
    public static func bytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        var data = Data(count: count)
        for index in 0..<count {
            data[index] = UInt8.random(in: 0...255, using: &generator)
        }
        return data
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Pure Swift MD5 for vendor request signatures on iOS and Windows alike.
public enum MD5 {
    private static let shifts: [Int] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
    ]
    private static let constants: [UInt32] = [
        0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
        0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
        0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
        0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
        0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
        0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
        0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
        0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
    ]

    public static func hash(_ data: Data) -> Data {
        var message = [UInt8](data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for index in 0..<8 { message.append(UInt8((bitLength >> UInt64(index * 8)) & 0xff)) }
        var a0: UInt32 = 0x67452301, b0: UInt32 = 0xefcdab89
        var c0: UInt32 = 0x98badcfe, d0: UInt32 = 0x10325476
        var chunk = 0
        while chunk < message.count {
            var words = [UInt32](repeating: 0, count: 16)
            for index in 0..<16 {
                let base = chunk + index * 4
                words[index] = UInt32(message[base]) | (UInt32(message[base + 1]) << 8) |
                    (UInt32(message[base + 2]) << 16) | (UInt32(message[base + 3]) << 24)
            }
            var a = a0, b = b0, c = c0, d = d0
            for index in 0..<64 {
                let f: UInt32
                let g: Int
                switch index {
                case 0..<16: f = (b & c) | ((~b) & d); g = index
                case 16..<32: f = (d & b) | ((~d) & c); g = (5 * index + 1) % 16
                case 32..<48: f = b ^ c ^ d; g = (3 * index + 5) % 16
                default: f = c ^ (b | (~d)); g = (7 * index) % 16
                }
                let temp = d
                d = c
                c = b
                let sum = a &+ f &+ constants[index] &+ words[g]
                let shift = UInt32(shifts[index])
                b = b &+ ((sum << shift) | (sum >> (32 - shift)))
                a = temp
            }
            a0 = a0 &+ a; b0 = b0 &+ b; c0 = c0 &+ c; d0 = d0 &+ d
            chunk += 64
        }
        var out = Data(capacity: 16)
        for value in [a0, b0, c0, d0] {
            out.append(UInt8(value & 0xff))
            out.append(UInt8((value >> 8) & 0xff))
            out.append(UInt8((value >> 16) & 0xff))
            out.append(UInt8((value >> 24) & 0xff))
        }
        return out
    }

    public static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    public static func hex(_ text: String) -> String { hex(Data(text.utf8)) }
}

/// Pure Swift SHA-1 for the 139 login signature.
public enum SHA1 {
    public static func hash(_ data: Data) -> Data {
        var h0: UInt32 = 0x67452301, h1: UInt32 = 0xefcdab89
        var h2: UInt32 = 0x98badcfe, h3: UInt32 = 0x10325476, h4: UInt32 = 0xc3d2e1f0
        var message = [UInt8](data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }
        var chunk = 0
        while chunk < message.count {
            var w = [UInt32](repeating: 0, count: 80)
            for index in 0..<16 {
                let base = chunk + index * 4
                w[index] = (UInt32(message[base]) << 24) | (UInt32(message[base + 1]) << 16) |
                    (UInt32(message[base + 2]) << 8) | UInt32(message[base + 3])
            }
            for index in 16..<80 {
                w[index] = rotl(w[index - 3] ^ w[index - 8] ^ w[index - 14] ^ w[index - 16], 1)
            }
            var a = h0, b = h1, c = h2, d = h3, e = h4
            for index in 0..<80 {
                let f: UInt32
                let k: UInt32
                switch index {
                case 0..<20: f = (b & c) | ((~b) & d); k = 0x5a827999
                case 20..<40: f = b ^ c ^ d; k = 0x6ed9eba1
                case 40..<60: f = (b & c) | (b & d) | (c & d); k = 0x8f1bbcdc
                default: f = b ^ c ^ d; k = 0xca62c1d6
                }
                let temp = rotl(a, 5) &+ f &+ e &+ k &+ w[index]
                e = d; d = c; c = rotl(b, 30); b = a; a = temp
            }
            h0 = h0 &+ a; h1 = h1 &+ b; h2 = h2 &+ c; h3 = h3 &+ d; h4 = h4 &+ e
            chunk += 64
        }
        var out = Data(capacity: 20)
        for value in [h0, h1, h2, h3, h4] {
            out.append(UInt8((value >> 24) & 0xff))
            out.append(UInt8((value >> 16) & 0xff))
            out.append(UInt8((value >> 8) & 0xff))
            out.append(UInt8(value & 0xff))
        }
        return out
    }

    public static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    public static func hex(_ text: String) -> String { hex(Data(text.utf8)) }

    private static func rotl(_ value: UInt32, _ count: UInt32) -> UInt32 {
        (value << count) | (value >> (32 - count))
    }
}

/// AES-128 ECB decryption with PKCS#7 unpadding (139 encrypted login payload).
public enum AES128ECB {
    private static let sbox: [UInt8] = [
        0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
        0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
        0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
        0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
        0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
        0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
        0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
        0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
        0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
        0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
        0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
        0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
        0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
        0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
        0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
        0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16
    ]
    private static let invSbox: [UInt8] = {
        var inverse = [UInt8](repeating: 0, count: 256)
        for index in 0..<256 { inverse[Int(sbox[index])] = UInt8(index) }
        return inverse
    }()

    public static func decrypt(_ data: Data, key: Data) -> Data? {
        guard key.count == 16, data.count % 16 == 0 else { return nil }
        let keys = expandKey([UInt8](key))
        let input = [UInt8](data)
        var output = [UInt8]()
        output.reserveCapacity(input.count)
        var offset = 0
        while offset < input.count {
            var state = Array(input[offset..<(offset + 16)])
            addRoundKey(&state, keys, 10)
            for round in stride(from: 9, through: 1, by: -1) {
                invShiftRows(&state)
                invSubBytes(&state)
                addRoundKey(&state, keys, round)
                invMixColumns(&state)
            }
            invShiftRows(&state)
            invSubBytes(&state)
            addRoundKey(&state, keys, 0)
            output.append(contentsOf: state)
            offset += 16
        }
        guard let pad = output.last, pad >= 1, pad <= 16,
              output.suffix(Int(pad)).allSatisfy({ $0 == pad }) else { return nil }
        return Data(output.dropLast(Int(pad)))
    }

    private static func expandKey(_ key: [UInt8]) -> [UInt8] {
        var w = [UInt32](repeating: 0, count: 44)
        for index in 0..<4 {
            let base = index * 4
            w[index] = (UInt32(key[base]) << 24) | (UInt32(key[base + 1]) << 16) |
                (UInt32(key[base + 2]) << 8) | UInt32(key[base + 3])
        }
        let rcon: [UInt32] = [0, 0x01000000, 0x02000000, 0x04000000, 0x08000000, 0x10000000,
                              0x20000000, 0x40000000, 0x80000000, 0x1b000000, 0x36000000]
        for index in 4..<44 {
            var temp = w[index - 1]
            if index % 4 == 0 { temp = subWord(rotWord(temp)) ^ rcon[index / 4] }
            w[index] = w[index - 4] ^ temp
        }
        var out = [UInt8](repeating: 0, count: 176)
        for index in 0..<44 {
            out[index * 4] = UInt8((w[index] >> 24) & 0xff)
            out[index * 4 + 1] = UInt8((w[index] >> 16) & 0xff)
            out[index * 4 + 2] = UInt8((w[index] >> 8) & 0xff)
            out[index * 4 + 3] = UInt8(w[index] & 0xff)
        }
        return out
    }

    private static func rotWord(_ value: UInt32) -> UInt32 { (value << 8) | (value >> 24) }

    private static func subWord(_ value: UInt32) -> UInt32 {
        let b0 = UInt32(sbox[Int((value >> 24) & 0xff)])
        let b1 = UInt32(sbox[Int((value >> 16) & 0xff)])
        let b2 = UInt32(sbox[Int((value >> 8) & 0xff)])
        let b3 = UInt32(sbox[Int(value & 0xff)])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    private static func addRoundKey(_ state: inout [UInt8], _ keys: [UInt8], _ round: Int) {
        let base = round * 16
        for index in 0..<16 { state[index] ^= keys[base + index] }
    }

    private static func invSubBytes(_ state: inout [UInt8]) {
        for index in 0..<16 { state[index] = invSbox[Int(state[index])] }
    }

    private static func invShiftRows(_ state: inout [UInt8]) {
        let copy = state
        for column in 0..<4 {
            for row in 0..<4 {
                let source = (column - row + 4) % 4
                state[column * 4 + row] = copy[source * 4 + row]
            }
        }
    }

    private static func invMixColumns(_ state: inout [UInt8]) {
        for column in 0..<4 {
            let base = column * 4
            let a0 = state[base], a1 = state[base + 1], a2 = state[base + 2], a3 = state[base + 3]
            state[base] = mul(a0, 14) ^ mul(a1, 11) ^ mul(a2, 13) ^ mul(a3, 9)
            state[base + 1] = mul(a0, 9) ^ mul(a1, 14) ^ mul(a2, 11) ^ mul(a3, 13)
            state[base + 2] = mul(a0, 13) ^ mul(a1, 9) ^ mul(a2, 14) ^ mul(a3, 11)
            state[base + 3] = mul(a0, 11) ^ mul(a1, 13) ^ mul(a2, 9) ^ mul(a3, 14)
        }
    }

    private static func mul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var result: UInt8 = 0
        var left = a
        var right = b
        for _ in 0..<8 {
            if right & 1 != 0 { result ^= left }
            let high = left & 0x80
            left <<= 1
            if high != 0 { left ^= 0x1b }
            right >>= 1
        }
        return result
    }
}

/// Pure Swift SHA-256 so PKCE works on iOS and on the Windows test harness.
public enum SHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    public static func hash(_ data: Data) -> Data {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                           0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var message = [UInt8](data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }
        var w = [UInt32](repeating: 0, count: 64)
        var chunk = 0
        while chunk < message.count {
            for i in 0..<16 {
                let j = chunk + i * 4
                w[i] = (UInt32(message[j]) << 24) | (UInt32(message[j + 1]) << 16) |
                    (UInt32(message[j + 2]) << 8) | UInt32(message[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ temp1
                d = c; c = b; b = a; a = temp1 &+ temp2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
            chunk += 64
        }
        var out = Data(capacity: 32)
        for value in h {
            out.append(UInt8((value >> 24) & 0xff))
            out.append(UInt8((value >> 16) & 0xff))
            out.append(UInt8((value >> 8) & 0xff))
            out.append(UInt8(value & 0xff))
        }
        return out
    }

    public static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func rotr(_ value: UInt32, _ count: UInt32) -> UInt32 {
        (value >> count) | (value << (32 - count))
    }
}
