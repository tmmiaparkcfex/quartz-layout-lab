import Foundation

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
