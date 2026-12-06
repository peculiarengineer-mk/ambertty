import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Pure-Swift unsigned big-integer modular exponentiation for Diffie-Hellman key exchange.
///
/// Represents arbitrary-precision unsigned integers as little-endian `[UInt32]` limbs
/// (base `2^32`) with Knuth Algorithm D modular reduction so 1024-bit and 2048-bit DH
/// primes execute cleanly and fast with zero external dependencies.
public enum BigUIntMath: Sendable {
    /// Computes `(base ^ exponent) mod modulus` for big-endian unsigned byte buffers.
    ///
    /// - Parameters:
    ///   - base: Big-endian unsigned integer base.
    ///   - exponent: Big-endian unsigned integer exponent.
    ///   - modulus: Big-endian unsigned integer modulus (must be non-zero).
    /// - Returns: Minimal big-endian unsigned byte representation of the result (`Data([0])` for zero,
    ///   or empty `Data()` if `modulus` is zero).
    public static func modPow(base: Data, exponent: Data, modulus: Data) -> Data {
        let modLimbs = fromBigEndian(modulus)
        guard !modLimbs.isEmpty else { return Data() }
        // Anything mod 1 is 0
        if modLimbs.count == 1 && modLimbs[0] == 1 {
            return Data([0])
        }

        let expLimbs = fromBigEndian(exponent)
        // b^0 mod m == 1 (for m > 1)
        if expLimbs.isEmpty {
            return Data([1])
        }

        var baseLimbs = modulo(fromBigEndian(base), modLimbs)
        if baseLimbs.isEmpty {
            return Data([0])
        }

        // Right-to-left binary square-and-multiply
        var result: [UInt32] = [1]
        for limbIndex in 0..<expLimbs.count {
            let limb = expLimbs[limbIndex]
            let bitCount = (limbIndex == expLimbs.count - 1) ? (32 - limb.leadingZeroBitCount) : 32
            for bit in 0..<bitCount {
                if (limb & (UInt32(1) << bit)) != 0 {
                    result = modulo(multiply(result, baseLimbs), modLimbs)
                }
                if limbIndex < expLimbs.count - 1 || bit < bitCount - 1 {
                    baseLimbs = modulo(multiply(baseLimbs, baseLimbs), modLimbs)
                }
            }
        }

        return toBigEndian(result)
    }

    /// Left-pads a big-endian unsigned integer buffer with `0x00` bytes to exactly `length` bytes.
    public static func leftPad(_ data: Data, to length: Int) -> Data {
        guard length > 0 else { return Data() }
        if data.count == length {
            return data
        }
        if data.count < length {
            var padded = Data(repeating: 0, count: length - data.count)
            padded.append(data)
            return padded
        }
        return Data(data.suffix(length))
    }

    // MARK: - Big-Endian <-> Little-Endian Limb Conversion

    private static func fromBigEndian(_ data: Data) -> [UInt32] {
        let bytes = Array(data)
        var firstNonZero = 0
        while firstNonZero < bytes.count && bytes[firstNonZero] == 0 {
            firstNonZero += 1
        }
        guard firstNonZero < bytes.count else { return [] }

        let sigCount = bytes.count - firstNonZero
        let limbCount = (sigCount + 3) / 4
        var limbs = [UInt32](repeating: 0, count: limbCount)

        var byteIdx = bytes.count - 1
        for limbIdx in 0..<limbCount {
            var value: UInt32 = 0
            for shift in stride(from: 0, through: 24, by: 8) {
                if byteIdx >= firstNonZero {
                    value |= UInt32(bytes[byteIdx]) << shift
                    byteIdx -= 1
                }
            }
            limbs[limbIdx] = value
        }

        normalize(&limbs)
        return limbs
    }

    private static func toBigEndian(_ limbs: [UInt32]) -> Data {
        guard !limbs.isEmpty else { return Data([0]) }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(limbs.count * 4)

        let top = limbs[limbs.count - 1]
        var started = false
        for shift in stride(from: 24, through: 0, by: -8) {
            let b = UInt8((top >> shift) & 0xFF)
            if b != 0 || started {
                bytes.append(b)
                started = true
            }
        }

        if limbs.count > 1 {
            for limbIdx in stride(from: limbs.count - 2, through: 0, by: -1) {
                let limb = limbs[limbIdx]
                bytes.append(UInt8((limb >> 24) & 0xFF))
                bytes.append(UInt8((limb >> 16) & 0xFF))
                bytes.append(UInt8((limb >> 8) & 0xFF))
                bytes.append(UInt8(limb & 0xFF))
            }
        }

        return bytes.isEmpty ? Data([0]) : Data(bytes)
    }

    private static func normalize(_ limbs: inout [UInt32]) {
        while let last = limbs.last, last == 0 {
            limbs.removeLast()
        }
    }

    private static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        if a.count != b.count {
            return a.count < b.count ? -1 : 1
        }
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            if a[i] != b[i] {
                return a[i] < b[i] ? -1 : 1
            }
        }
        return 0
    }

    private static func shiftLeft(_ limbs: [UInt32], by shift: Int) -> [UInt32] {
        guard shift > 0, !limbs.isEmpty else { return limbs }
        var out = [UInt32](repeating: 0, count: limbs.count + 1)
        var carry: UInt32 = 0
        for i in 0..<limbs.count {
            let val = limbs[i]
            out[i] = (val << shift) | carry
            carry = val >> (32 - shift)
        }
        out[limbs.count] = carry
        normalize(&out)
        return out
    }

    private static func shiftRight(_ limbs: [UInt32], by shift: Int) -> [UInt32] {
        guard shift > 0, !limbs.isEmpty else { return limbs }
        var out = [UInt32](repeating: 0, count: limbs.count)
        var carry: UInt32 = 0
        for i in stride(from: limbs.count - 1, through: 0, by: -1) {
            let val = limbs[i]
            out[i] = (val >> shift) | carry
            carry = val << (32 - shift)
        }
        normalize(&out)
        return out
    }

    // MARK: - Multiplication & Knuth Algorithm D Remainder

    private static func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var out = [UInt32](repeating: 0, count: a.count + b.count)
        for i in 0..<a.count {
            let ai = UInt64(a[i])
            if ai == 0 { continue }
            var carry: UInt64 = 0
            for j in 0..<b.count {
                let prod = ai * UInt64(b[j]) + UInt64(out[i + j]) + carry
                out[i + j] = UInt32(prod & 0xFFFF_FFFF)
                carry = prod >> 32
            }
            var k = i + b.count
            while carry > 0 {
                let sum = UInt64(out[k]) + carry
                out[k] = UInt32(sum & 0xFFFF_FFFF)
                carry = sum >> 32
                k += 1
            }
        }
        normalize(&out)
        return out
    }

    private static func modulo(_ u: [UInt32], _ v: [UInt32]) -> [UInt32] {
        guard !v.isEmpty else { return [] }
        let cmp = compare(u, v)
        if cmp < 0 { return u }
        if cmp == 0 { return [] }

        // Fast path: single-limb divisor
        if v.count == 1 {
            let divisor = UInt64(v[0])
            var rem: UInt64 = 0
            for i in stride(from: u.count - 1, through: 0, by: -1) {
                rem = ((rem << 32) | UInt64(u[i])) % divisor
            }
            return rem == 0 ? [] : [UInt32(rem)]
        }

        // Knuth Algorithm D (multi-limb division for remainder)
        let n = v.count
        let m = u.count - n
        let shift = v[n - 1].leadingZeroBitCount

        let vn = shift == 0 ? v : shiftLeft(v, by: shift)
        var un = shift == 0 ? u : shiftLeft(u, by: shift)
        while un.count <= m + n {
            un.append(0)
        }

        let vTop = UInt64(vn[n - 1])
        let vSecond = UInt64(vn[n - 2])
        let base: UInt64 = 1 << 32

        for j in stride(from: m, through: 0, by: -1) {
            let top = (UInt64(un[j + n]) << 32) | UInt64(un[j + n - 1])
            var qhat = top / vTop
            var rhat = top % vTop

            while qhat >= base || qhat * vSecond > (rhat << 32) | UInt64(un[j + n - 2]) {
                qhat -= 1
                rhat += vTop
                if rhat >= base {
                    break
                }
            }

            // Multiply and subtract: un[j...(j + n)] -= qhat * vn
            var carry: UInt64 = 0
            var borrow: Int64 = 0
            for i in 0..<n {
                let prod = qhat * UInt64(vn[i]) + carry
                carry = prod >> 32
                let low = Int64(prod & 0xFFFF_FFFF)
                let diff = Int64(un[j + i]) - low - borrow
                if diff < 0 {
                    un[j + i] = UInt32(diff + Int64(base))
                    borrow = 1
                } else {
                    un[j + i] = UInt32(diff)
                    borrow = 0
                }
            }

            let finalDiff = Int64(un[j + n]) - Int64(carry) - borrow
            if finalDiff < 0 {
                // qhat was 1 too large; add back vn
                un[j + n] = UInt32(finalDiff + Int64(base))
                var addCarry: UInt64 = 0
                for i in 0..<n {
                    let sum = UInt64(un[j + i]) + UInt64(vn[i]) + addCarry
                    un[j + i] = UInt32(sum & 0xFFFF_FFFF)
                    addCarry = sum >> 32
                }
                un[j + n] = un[j + n] &+ UInt32(addCarry)
            } else {
                un[j + n] = UInt32(finalDiff)
            }
        }

        var rem = Array(un[0..<n])
        normalize(&rem)
        return shift == 0 ? rem : shiftRight(rem, by: shift)
    }
}

/// Parsed server challenge for Apple Remote Desktop (RFB Security Type `30` / `0x1E`).
public struct VNCARDChallenge: Sendable, Equatable {
    public let generator: UInt16
    public let keyLength: Int
    public let prime: Data
    public let serverPublicKey: Data

    public init(generator: UInt16, keyLength: Int, prime: Data, serverPublicKey: Data) throws {
        guard (1...512).contains(keyLength) else {
            throw RFBError.authenticationFailed("Invalid ARD key length: \(keyLength)")
        }
        guard prime.count == keyLength, serverPublicKey.count == keyLength else {
            throw RFBError.authenticationFailed("ARD challenge payload length mismatch")
        }
        self.generator = generator
        self.keyLength = keyLength
        self.prime = prime
        self.serverPublicKey = serverPublicKey
    }

    /// Parses a full ARD challenge buffer (`generator[2] + keyLength[2] + prime[keyLength] + serverPublicKey[keyLength]`).
    public static func parse(from data: Data) throws -> VNCARDChallenge {
        guard data.count >= 4 else {
            throw RFBError.authenticationFailed("Truncated ARD challenge header")
        }
        let generator = data.readUInt16BE(at: 0)
        let keyLength = Int(data.readUInt16BE(at: 2))
        guard (1...512).contains(keyLength) else {
            throw RFBError.authenticationFailed("Invalid ARD key length: \(keyLength)")
        }
        guard data.count == 4 + 2 * keyLength else {
            throw RFBError.authenticationFailed("Truncated ARD challenge payload")
        }
        let prime = data.subdata(in: 4..<(4 + keyLength))
        let serverPublicKey = data.subdata(in: (4 + keyLength)..<(4 + 2 * keyLength))
        return try VNCARDChallenge(
            generator: generator,
            keyLength: keyLength,
            prime: prime,
            serverPublicKey: serverPublicKey
        )
    }
}

/// Apple Remote Desktop (`ARD`, RFB Security Type `30`) Diffie-Hellman + AES-128-ECB authentication.
public enum VNCAuthARD: Sendable {
    /// Generates the `128 + challenge.keyLength`-byte client response for an ARD authentication challenge.
    ///
    /// - Parameters:
    ///   - challenge: Parsed server DH challenge (`generator`, `keyLength`, `prime`, `serverPublicKey`).
    ///   - username: macOS account username (UTF-8, truncated to 63 bytes).
    ///   - password: macOS account password (UTF-8, truncated to 63 bytes).
    ///   - privateKey: Optional explicit client DH private key (`keyLength` bytes); generated randomly when `nil`.
    /// - Returns: `encryptedCredentials (128 bytes) + clientPublicKey (keyLength bytes)`.
    public static func makeResponse(
        challenge: VNCARDChallenge,
        username: String,
        password: String,
        privateKey: Data? = nil
    ) throws -> Data {
        let keyLength = challenge.keyLength
        let clientPrivateKey: Data
        if let privateKey {
            guard privateKey.count == keyLength else {
                throw RFBError.authenticationFailed("Invalid ARD private key length")
            }
            clientPrivateKey = privateKey
        } else {
            var generated = randomBytes(count: keyLength)
            // Ensure private key is non-zero
            if generated.allSatisfy({ $0 == 0 }) {
                generated[keyLength - 1] = 1
            }
            clientPrivateKey = generated
        }

        let generatorData = Data([
            UInt8((challenge.generator >> 8) & 0xFF),
            UInt8(challenge.generator & 0xFF),
        ])

        let rawClientPublic = BigUIntMath.modPow(
            base: generatorData,
            exponent: clientPrivateKey,
            modulus: challenge.prime
        )
        let clientPublicKey = BigUIntMath.leftPad(rawClientPublic, to: keyLength)

        let rawSharedSecret = BigUIntMath.modPow(
            base: challenge.serverPublicKey,
            exponent: clientPrivateKey,
            modulus: challenge.prime
        )
        let sharedSecret = BigUIntMath.leftPad(rawSharedSecret, to: keyLength)

        let aesKey = Data(Insecure.MD5.hash(data: sharedSecret))
        let plainCredentials = buildCredentialBuffer(username: username, password: password)
        let encryptedCredentials = try aes128ECB(
            operation: CCOperation(kCCEncrypt),
            data: plainCredentials,
            key: aesKey
        )

        var response = Data(capacity: 128 + keyLength)
        response.append(encryptedCredentials)
        response.append(clientPublicKey)
        return response
    }

    /// Decrypts a 128-byte AES-128-ECB ARD credential block using the derived 16-byte MD5 AES key.
    /// Exposed for round-trip verification and testing.
    public static func decryptCredentials(_ encrypted: Data, aesKey: Data) throws -> (username: String, password: String) {
        guard encrypted.count == 128, aesKey.count == kCCKeySizeAES128 else {
            throw RFBError.authenticationFailed("Invalid ARD encrypted credential buffer")
        }
        let plain = try aes128ECB(operation: CCOperation(kCCDecrypt), data: encrypted, key: aesKey)
        let userSlice = plain.prefix(64)
        let passSlice = plain.suffix(64)

        let userEnd = userSlice.firstIndex(of: 0) ?? userSlice.endIndex
        let passEnd = passSlice.firstIndex(of: 0) ?? passSlice.endIndex

        let username = String(decoding: userSlice[..<userEnd], as: UTF8.self)
        let password = String(decoding: passSlice[..<passEnd], as: UTF8.self)
        return (username, password)
    }

    // MARK: - Internal Helpers

    private static func buildCredentialBuffer(username: String, password: String) -> Data {
        var buffer = Array(randomBytes(count: 128))

        let userUTF8 = Array(username.utf8.prefix(63))
        for i in 0..<userUTF8.count {
            buffer[i] = userUTF8[i]
        }
        buffer[userUTF8.count] = 0x00

        let passUTF8 = Array(password.utf8.prefix(63))
        for i in 0..<passUTF8.count {
            buffer[64 + i] = passUTF8[i]
        }
        buffer[64 + passUTF8.count] = 0x00

        return Data(buffer)
    }

    private static func aes128ECB(operation: CCOperation, data: Data, key: Data) throws -> Data {
        guard key.count == kCCKeySizeAES128, data.count == 128 else {
            throw RFBError.authenticationFailed("Invalid AES-128-ECB input size")
        }

        var output = Data(count: 128)
        var outLength: size_t = 0

        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBuf in
            data.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyBuf.baseAddress,
                        kCCKeySizeAES128,
                        nil,
                        inBuf.baseAddress,
                        data.count,
                        outBuf.baseAddress,
                        outBuf.count,
                        &outLength
                    )
                }
            }
        }

        guard status == kCCSuccess, outLength == 128 else {
            throw RFBError.authenticationFailed("ARD AES-128-ECB operation failed (\(status))")
        }
        return output
    }

    private static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in 0..<count {
                bytes[i] = UInt8.random(in: 0...UInt8.max, using: &rng)
            }
        }
        return Data(bytes)
    }
}
