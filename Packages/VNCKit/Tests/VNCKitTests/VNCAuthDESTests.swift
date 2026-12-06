import Foundation
import XCTest
@testable import VNCKit

final class VNCAuthDESTests: XCTestCase {
    func testStandardNISTDESVectors() {
        // Classic FIPS 46-3 / Grabbe DES test vector
        let c1 = VNCAuthDES.encryptBlock(0x0123_4567_89AB_CDEF, key: 0x1334_5779_9BBC_DFF1)
        XCTAssertEqual(c1, 0x85E8_1354_0F0A_B405)

        // NIST SP 800-17 known-answer test vector
        let c2 = VNCAuthDES.encryptBlock(0x95F8_A5E5_DD31_D900, key: 0x0101_0101_0101_0101)
        XCTAssertEqual(c2, 0x8000_0000_0000_0000)

        // All-zero key and plaintext NIST vector
        let c3 = VNCAuthDES.encryptBlock(0x0000_0000_0000_0000, key: 0x0000_0000_0000_0000)
        XCTAssertEqual(c3, 0x8CA6_4DE9_C1B1_23A7)
    }

    func testReverseBits() {
        XCTAssertEqual(VNCAuthDES.reverseBits(0x00), 0x00)
        XCTAssertEqual(VNCAuthDES.reverseBits(0xFF), 0xFF)
        XCTAssertEqual(VNCAuthDES.reverseBits(0x01), 0x80)
        XCTAssertEqual(VNCAuthDES.reverseBits(0x80), 0x01)
        XCTAssertEqual(VNCAuthDES.reverseBits(0xA5), 0xA5)
        XCTAssertEqual(VNCAuthDES.reverseBits(0x70), 0x0E) // 'p' = 0b01110000 -> 0b00001110
    }

    func testVNCKeyDerivationPaddingAndTruncation() {
        let shortKey = VNCAuthDES.vncKey(from: "ab")
        XCTAssertEqual(shortKey.count, 8)
        XCTAssertEqual(shortKey[0], VNCAuthDES.reverseBits(UInt8(ascii: "a")))
        XCTAssertEqual(shortKey[1], VNCAuthDES.reverseBits(UInt8(ascii: "b")))
        XCTAssertEqual(Array(shortKey[2..<8]), [0, 0, 0, 0, 0, 0])

        let longKey = VNCAuthDES.vncKey(from: "1234567890extra")
        let exactKey = VNCAuthDES.vncKey(from: "12345678")
        XCTAssertEqual(longKey, exactKey)
    }

    func testVNCAuthChallengeResponseVector() {
        // Known vector: empty password -> bit-reversed key is 0x0000000000000000.
        // Challenge: 16 zero bytes -> each 8-byte block encrypts to NIST DES(0, 0) = 0x8CA64DE9C1B123A7.
        let zeroChallenge = Data(repeating: 0x00, count: 16)
        let response = VNCAuthDES.encryptChallenge(zeroChallenge, password: "")
        let expectedBlock: [UInt8] = [0x8C, 0xA6, 0x4D, 0xE9, 0xC1, 0xB1, 0x23, 0xA7]
        XCTAssertEqual(response, Data(expectedBlock + expectedBlock))

        // Known vector with bit-reversed key matching FIPS 46-3 key 0x133457799BBCDFF1:
        // Bit-reverse each byte of 0x13, 0x34, 0x57, 0x79, 0x9B, 0xBC, 0xDF, 0xF1.
        // Instead, test with an ASCII password "password" and verify both 8-byte ECB blocks match direct DES.
        let password = "password"
        let challenge = Data([
            0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF,
            0xFE, 0xDC, 0xBA, 0x98, 0x76, 0x54, 0x32, 0x10,
        ])
        let vncResponse = VNCAuthDES.encryptChallenge(challenge, password: password)
        XCTAssertNotNil(vncResponse)
        XCTAssertEqual(vncResponse?.count, 16)

        // Independently construct bit-reversed key UInt64 and verify each ECB block
        let keyBytes = VNCAuthDES.vncKey(from: password)
        var key64: UInt64 = 0
        for b in keyBytes { key64 = (key64 << 8) | UInt64(b) }
        let expected1 = VNCAuthDES.encryptBlock(0x0123_4567_89AB_CDEF, key: key64)
        let expected2 = VNCAuthDES.encryptBlock(0xFEDC_BA98_7654_3210, key: key64)

        var expectedData = Data()
        for shift in stride(from: 56, through: 0, by: -8) {
            expectedData.append(UInt8((expected1 >> shift) & 0xFF))
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            expectedData.append(UInt8((expected2 >> shift) & 0xFF))
        }
        XCTAssertEqual(vncResponse, expectedData)
    }

    func testInvalidChallengeLengthReturnsNil() {
        XCTAssertNil(VNCAuthDES.encryptChallenge(Data(repeating: 0, count: 15), password: "secret"))
        XCTAssertNil(VNCAuthDES.encryptChallenge(Data(repeating: 0, count: 17), password: "secret"))
    }
}
