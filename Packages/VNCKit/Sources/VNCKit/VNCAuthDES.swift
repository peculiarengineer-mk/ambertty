import Foundation

/// Pure-Swift DES ECB and RFC 6143 §7.2.2 VNC Authentication challenge-response implementation.
public enum VNCAuthDES: Sendable {
    /// Reverses the bit order of a single byte (bit 0 <-> bit 7, bit 1 <-> bit 6, etc.)
    /// as required for VNC DES keys per RFC 6143 §7.2.2.
    public static func reverseBits(_ byte: UInt8) -> UInt8 {
        var x = byte
        x = ((x & 0xF0) >> 4) | ((x & 0x0F) << 4)
        x = ((x & 0xCC) >> 2) | ((x & 0x33) << 2)
        x = ((x & 0xAA) >> 1) | ((x & 0x55) << 1)
        return x
    }

    /// Derives the 8-byte bit-reversed DES key from a VNC password.
    /// Passwords longer than 8 bytes are truncated; shorter ones are zero-padded.
    public static func vncKey(from password: String) -> [UInt8] {
        var key = [UInt8](repeating: 0, count: 8)
        let utf8 = Array(password.utf8)
        let count = min(utf8.count, 8)
        for i in 0..<count {
            key[i] = reverseBits(utf8[i])
        }
        return key
    }

    /// Encrypts a 16-byte RFB VNCAuth challenge using the given password in DES ECB mode
    /// with RFB bit-reversed key bytes per RFC 6143 §7.2.2.
    ///
    /// - Parameters:
    ///   - challenge: Exactly 16 bytes received from the VNC server.
    ///   - password: User password (truncated or zero-padded to 8 bytes).
    /// - Returns: 16-byte encrypted response, or `nil` if `challenge.count != 16`.
    public static func encryptChallenge(_ challenge: Data, password: String) -> Data? {
        guard challenge.count == 16 else { return nil }
        let keyBytes = vncKey(from: password)
        let key = loadUInt64BE(keyBytes, offset: 0)
        let subkeys = generateSubkeys(key: key)

        let bytes = Array(challenge)
        let block1 = encryptBlock(loadUInt64BE(bytes, offset: 0), subkeys: subkeys)
        let block2 = encryptBlock(loadUInt64BE(bytes, offset: 8), subkeys: subkeys)

        var out = Data(capacity: 16)
        appendUInt64BE(block1, to: &out)
        appendUInt64BE(block2, to: &out)
        return out
    }

    /// Encrypts a single 64-bit block using standard NIST FIPS 46-3 DES with a 64-bit key
    /// (without VNC bit-reversal — exposed for direct NIST vector verification).
    public static func encryptBlock(_ block: UInt64, key: UInt64) -> UInt64 {
        let subkeys = generateSubkeys(key: key)
        return encryptBlock(block, subkeys: subkeys)
    }

    // MARK: - Core DES Implementation (NIST FIPS 46-3)

    private static func loadUInt64BE(_ bytes: [UInt8], offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(bytes[offset + i])
        }
        return value
    }

    private static func appendUInt64BE(_ value: UInt64, to data: inout Data) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((value >> shift) & 0xFF))
        }
    }

    private static func permute(_ input: UInt64, table: [Int], inputBits: Int) -> UInt64 {
        var output: UInt64 = 0
        for pos in table {
            let bit = (input >> (inputBits - pos)) & 1
            output = (output << 1) | bit
        }
        return output
    }

    private static func leftRotate28(_ value: UInt32, by shift: Int) -> UInt32 {
        let mask: UInt32 = 0x0FFF_FFFF
        return ((value << shift) | (value >> (28 - shift))) & mask
    }

    private static func generateSubkeys(key: UInt64) -> [UInt64] {
        let permutedKey = permute(key, table: pc1, inputBits: 64)
        var c = UInt32((permutedKey >> 28) & 0x0FFF_FFFF)
        var d = UInt32(permutedKey & 0x0FFF_FFFF)

        var subkeys: [UInt64] = []
        subkeys.reserveCapacity(16)

        for shift in keyShifts {
            c = leftRotate28(c, by: shift)
            d = leftRotate28(d, by: shift)
            let combined = (UInt64(c) << 28) | UInt64(d)
            let subkey = permute(combined, table: pc2, inputBits: 56)
            subkeys.append(subkey)
        }
        return subkeys
    }

    private static func feistel(_ right: UInt32, subkey: UInt64) -> UInt32 {
        let expanded = permute(UInt64(right), table: expansionTable, inputBits: 32)
        let xored = expanded ^ subkey

        var sOutput: UInt32 = 0
        for boxIndex in 0..<8 {
            let shift = 42 - (boxIndex * 6)
            let chunk = Int((xored >> shift) & 0x3F)
            let row = ((chunk & 0x20) >> 4) | (chunk & 0x01)
            let col = (chunk >> 1) & 0x0F
            let val = UInt32(sBoxes[boxIndex][row * 16 + col])
            sOutput = (sOutput << 4) | val
        }

        return UInt32(permute(UInt64(sOutput), table: permutationP, inputBits: 32))
    }

    private static func encryptBlock(_ block: UInt64, subkeys: [UInt64]) -> UInt64 {
        let ip = permute(block, table: initialPermutation, inputBits: 64)
        var left = UInt32((ip >> 32) & 0xFFFF_FFFF)
        var right = UInt32(ip & 0xFFFF_FFFF)

        for round in 0..<16 {
            let nextRight = left ^ feistel(right, subkey: subkeys[round])
            left = right
            right = nextRight
        }

        // Preoutput swaps left and right after round 16
        let preOutput = (UInt64(right) << 32) | UInt64(left)
        return permute(preOutput, table: finalPermutation, inputBits: 64)
    }

    // MARK: - FIPS 46-3 Tables

    private static let initialPermutation: [Int] = [
        58, 50, 42, 34, 26, 18, 10, 2,
        60, 52, 44, 36, 28, 20, 12, 4,
        62, 54, 46, 38, 30, 22, 14, 6,
        64, 56, 48, 40, 32, 24, 16, 8,
        57, 49, 41, 33, 25, 17,  9, 1,
        59, 51, 43, 35, 27, 19, 11, 3,
        61, 53, 45, 37, 29, 21, 13, 5,
        63, 55, 47, 39, 31, 23, 15, 7,
    ]

    private static let finalPermutation: [Int] = [
        40, 8, 48, 16, 56, 24, 64, 32,
        39, 7, 47, 15, 55, 23, 63, 31,
        38, 6, 46, 14, 54, 22, 62, 30,
        37, 5, 45, 13, 53, 21, 61, 29,
        36, 4, 44, 12, 52, 20, 60, 28,
        35, 3, 43, 11, 51, 19, 59, 27,
        34, 2, 42, 10, 50, 18, 58, 26,
        33, 1, 41,  9, 49, 17, 57, 25,
    ]

    private static let expansionTable: [Int] = [
        32,  1,  2,  3,  4,  5,
         4,  5,  6,  7,  8,  9,
         8,  9, 10, 11, 12, 13,
        12, 13, 14, 15, 16, 17,
        16, 17, 18, 19, 20, 21,
        20, 21, 22, 23, 24, 25,
        24, 25, 26, 27, 28, 29,
        28, 29, 30, 31, 32,  1,
    ]

    private static let permutationP: [Int] = [
        16,  7, 20, 21, 29, 12, 28, 17,
         1, 15, 23, 26,  5, 18, 31, 10,
         2,  8, 24, 14, 32, 27,  3,  9,
        19, 13, 30,  6, 22, 11,  4, 25,
    ]

    private static let pc1: [Int] = [
        57, 49, 41, 33, 25, 17,  9,
         1, 58, 50, 42, 34, 26, 18,
        10,  2, 59, 51, 43, 35, 27,
        19, 11,  3, 60, 52, 44, 36,
        63, 55, 47, 39, 31, 23, 15,
         7, 62, 54, 46, 38, 30, 22,
        14,  6, 61, 53, 45, 37, 29,
        21, 13,  5, 28, 20, 12,  4,
    ]

    private static let pc2: [Int] = [
        14, 17, 11, 24,  1,  5,  3, 28,
        15,  6, 21, 10, 23, 19, 12,  4,
        26,  8, 16,  7, 27, 20, 13,  2,
        41, 52, 31, 37, 47, 55, 30, 40,
        51, 45, 33, 48, 44, 49, 39, 56,
        34, 53, 46, 42, 50, 36, 29, 32,
    ]

    private static let keyShifts: [Int] = [
        1, 1, 2, 2, 2, 2, 2, 2,
        1, 2, 2, 2, 2, 2, 2, 1,
    ]

    private static let sBoxes: [[UInt8]] = [
        // S1
        [
            14,  4, 13,  1,  2, 15, 11,  8,  3, 10,  6, 12,  5,  9,  0,  7,
             0, 15,  7,  4, 14,  2, 13,  1, 10,  6, 12, 11,  9,  5,  3,  8,
             4,  1, 14,  8, 13,  6,  2, 11, 15, 12,  9,  7,  3, 10,  5,  0,
            15, 12,  8,  2,  4,  9,  1,  7,  5, 11,  3, 14, 10,  0,  6, 13,
        ],
        // S2
        [
            15,  1,  8, 14,  6, 11,  3,  4,  9,  7,  2, 13, 12,  0,  5, 10,
             3, 13,  4,  7, 15,  2,  8, 14, 12,  0,  1, 10,  6,  9, 11,  5,
             0, 14,  7, 11, 10,  4, 13,  1,  5,  8, 12,  6,  9,  3,  2, 15,
            13,  8, 10,  1,  3, 15,  4,  2, 11,  6,  7, 12,  0,  5, 14,  9,
        ],
        // S3
        [
            10,  0,  9, 14,  6,  3, 15,  5,  1, 13, 12,  7, 11,  4,  2,  8,
            13,  7,  0,  9,  3,  4,  6, 10,  2,  8,  5, 14, 12, 11, 15,  1,
            13,  6,  4,  9,  8, 15,  3,  0, 11,  1,  2, 12,  5, 10, 14,  7,
             1, 10, 13,  0,  6,  9,  8,  7,  4, 15, 14,  3, 11,  5,  2, 12,
        ],
        // S4
        [
             7, 13, 14,  3,  0,  6,  9, 10,  1,  2,  8,  5, 11, 12,  4, 15,
            13,  8, 11,  5,  6, 15,  0,  3,  4,  7,  2, 12,  1, 10, 14,  9,
            10,  6,  9,  0, 12, 11,  7, 13, 15,  1,  3, 14,  5,  2,  8,  4,
             3, 15,  0,  6, 10,  1, 13,  8,  9,  4,  5, 11, 12,  7,  2, 14,
        ],
        // S5
        [
             2, 12,  4,  1,  7, 10, 11,  6,  8,  5,  3, 15, 13,  0, 14,  9,
            14, 11,  2, 12,  4,  7, 13,  1,  5,  0, 15, 10,  3,  9,  8,  6,
             4,  2,  1, 11, 10, 13,  7,  8, 15,  9, 12,  5,  6,  3,  0, 14,
            11,  8, 12,  7,  1, 14,  2, 13,  6, 15,  0,  9, 10,  4,  5,  3,
        ],
        // S6
        [
            12,  1, 10, 15,  9,  2,  6,  8,  0, 13,  3,  4, 14,  7,  5, 11,
            10, 15,  4,  2,  7, 12,  9,  5,  6,  1, 13, 14,  0, 11,  3,  8,
             9, 14, 15,  5,  2,  8, 12,  3,  7,  0,  4, 10,  1, 13, 11,  6,
             4,  3,  2, 12,  9,  5, 15, 10, 11, 14,  1,  7,  6,  0,  8, 13,
        ],
        // S7
        [
             4, 11,  2, 14, 15,  0,  8, 13,  3, 12,  9,  7,  5, 10,  6,  1,
            13,  0, 11,  7,  4,  9,  1, 10, 14,  3,  5, 12,  2, 15,  8,  6,
             1,  4, 11, 13, 12,  3,  7, 14, 10, 15,  6,  8,  0,  5,  9,  2,
             6, 11, 13,  8,  1,  4, 10,  7,  9,  5,  0, 15, 14,  2,  3, 12,
        ],
        // S8
        [
            13,  2,  8,  4,  6, 15, 11,  1, 10,  9,  3, 14,  5,  0, 12,  7,
             1, 15, 13,  8, 10,  3,  7,  4, 12,  5,  6, 11,  0, 14,  9,  2,
             7, 11,  4,  1,  9, 12, 14,  2,  0,  6, 10, 13, 15,  3,  5,  8,
             2,  1, 14,  7,  4, 10,  8, 13, 15, 12,  9,  0,  3,  5,  6, 11,
        ],
    ]
}
