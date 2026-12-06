import CryptoKit
import Foundation
import Network
import XCTest
@testable import VNCKit

final class VNCAuthARDTests: XCTestCase {
    /// RFC 2409 1024-bit Oakley Group 2 safe prime (128 bytes big-endian).
    private static let oakley1024PrimeHex =
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1" +
        "29024E088A67CC74020BBEA63B139B22514A08798E3404DD" +
        "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245" +
        "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED" +
        "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381" +
        "FFFFFFFFFFFFFFFF"

    private static var oakley1024Prime: Data {
        dataFromHex(oakley1024PrimeHex)
    }

    // MARK: - BigUIntMath.modPow

    func testModPowSmallKnownValues() {
        // 2^10 mod 1000 = 1024 mod 1000 = 24
        XCTAssertEqual(
            BigUIntMath.modPow(base: Data([2]), exponent: Data([10]), modulus: Data([0x03, 0xE8])),
            Data([24])
        )

        // 3^13 mod 17 = 1594323 mod 17 = 12
        XCTAssertEqual(
            BigUIntMath.modPow(base: Data([3]), exponent: Data([13]), modulus: Data([17])),
            Data([12])
        )

        // 4^13 mod 497 = 445 (0x01BD) — classic textbook modular exponentiation vector
        XCTAssertEqual(
            BigUIntMath.modPow(base: Data([4]), exponent: Data([13]), modulus: Data([0x01, 0xF1])),
            Data([0x01, 0xBD])
        )

        // Edge cases: exponent 0 -> 1, base 0 -> 0, modulus 1 -> 0
        XCTAssertEqual(BigUIntMath.modPow(base: Data([5]), exponent: Data([0]), modulus: Data([7])), Data([1]))
        XCTAssertEqual(BigUIntMath.modPow(base: Data([0]), exponent: Data([5]), modulus: Data([7])), Data([0]))
        XCTAssertEqual(BigUIntMath.modPow(base: Data([0x12, 0x34]), exponent: Data([0x56]), modulus: Data([1])), Data([0]))
    }

    func testModPow1024BitDiffieHellmanCommutativity() {
        let prime = Self.oakley1024Prime
        XCTAssertEqual(prime.count, 128)

        let generator = Data([0x00, 0x02])
        let alicePriv = Self.deterministicKey(seed: 0x3A, length: 128)
        let bobPriv = Self.deterministicKey(seed: 0x7F, length: 128)

        let alicePub = BigUIntMath.leftPad(
            BigUIntMath.modPow(base: generator, exponent: alicePriv, modulus: prime),
            to: 128
        )
        let bobPub = BigUIntMath.leftPad(
            BigUIntMath.modPow(base: generator, exponent: bobPriv, modulus: prime),
            to: 128
        )

        let aliceShared = BigUIntMath.leftPad(
            BigUIntMath.modPow(base: bobPub, exponent: alicePriv, modulus: prime),
            to: 128
        )
        let bobShared = BigUIntMath.leftPad(
            BigUIntMath.modPow(base: alicePub, exponent: bobPriv, modulus: prime),
            to: 128
        )

        XCTAssertEqual(aliceShared, bobShared)
        XCTAssertFalse(aliceShared.allSatisfy { $0 == 0 })
    }

    // MARK: - VNCAuthARD Full DH + AES-128-ECB Round-Trip

    func testARDFullDiffieHellmanRoundTrip() throws {
        let prime = Self.oakley1024Prime
        let keyLength = prime.count // 128 bytes (1024-bit)
        let generator: UInt16 = 2
        let generatorData = Data([0x00, 0x02])

        let serverPrivate = Self.deterministicKey(seed: 0x55, length: keyLength)
        let serverPublic = BigUIntMath.leftPad(
            BigUIntMath.modPow(base: generatorData, exponent: serverPrivate, modulus: prime),
            to: keyLength
        )

        let challenge = try VNCARDChallenge(
            generator: generator,
            keyLength: keyLength,
            prime: prime,
            serverPublicKey: serverPublic
        )

        let expectedUser = "keith"
        let expectedPass = "MacMini-S3cr3t!2026"
        let response = try VNCAuthARD.makeResponse(
            challenge: challenge,
            username: expectedUser,
            password: expectedPass
        )

        XCTAssertEqual(response.count, 128 + keyLength)

        // Server side: derive shared secret from clientPublicKey^serverPrivate mod prime
        let encryptedCreds = Data(response.prefix(128))
        let clientPublic = Data(response.suffix(keyLength))

        let serverShared = BigUIntMath.leftPad(
            BigUIntMath.modPow(base: clientPublic, exponent: serverPrivate, modulus: prime),
            to: keyLength
        )
        let serverAESKey = Data(Insecure.MD5.hash(data: serverShared))

        let recovered = try VNCAuthARD.decryptCredentials(encryptedCreds, aesKey: serverAESKey)
        XCTAssertEqual(recovered.username, expectedUser)
        XCTAssertEqual(recovered.password, expectedPass)
    }

    func testARDTruncatesCredentialsAt63Bytes() throws {
        let prime = Self.oakley1024Prime
        let keyLength = prime.count
        let generator: UInt16 = 2
        let serverPrivate = Self.deterministicKey(seed: 0x19, length: keyLength)
        let serverPublic = BigUIntMath.leftPad(
            BigUIntMath.modPow(base: Data([0x00, 0x02]), exponent: serverPrivate, modulus: prime),
            to: keyLength
        )
        let challenge = try VNCARDChallenge(
            generator: generator,
            keyLength: keyLength,
            prime: prime,
            serverPublicKey: serverPublic
        )

        let longUser = String(repeating: "u", count: 80)
        let longPass = String(repeating: "p", count: 80)
        let response = try VNCAuthARD.makeResponse(challenge: challenge, username: longUser, password: longPass)

        let encryptedCreds = Data(response.prefix(128))
        let clientPublic = Data(response.suffix(keyLength))
        let serverShared = BigUIntMath.leftPad(
            BigUIntMath.modPow(base: clientPublic, exponent: serverPrivate, modulus: prime),
            to: keyLength
        )
        let serverAESKey = Data(Insecure.MD5.hash(data: serverShared))
        let recovered = try VNCAuthARD.decryptCredentials(encryptedCreds, aesKey: serverAESKey)

        XCTAssertEqual(recovered.username, String(repeating: "u", count: 63))
        XCTAssertEqual(recovered.password, String(repeating: "p", count: 63))
    }

    // MARK: - RFB 003.889 Handshake & Security Type Priority

    func testRFB3889NegotiatesRFB3008() throws {
        let version = try RFBVersion.negotiate(serverBanner: Data("RFB 003.889\n".utf8))
        XCTAssertEqual(version, .v3_8)
        XCTAssertEqual(version.wireString, "RFB 003.008\n")
    }

    func testSecurityTypeSelectionPriority() {
        // macOS Screen Sharing default offer: [30, 33, 36, 35] -> selects ARD (30)
        XCTAssertEqual(RFBSecurityType.selectPreferred(from: [30, 33, 36, 35]), RFBSecurityType.appleRemoteDesktop)
        // Priority: None (1) > VNCAuth (2) > ARD (30)
        XCTAssertEqual(RFBSecurityType.selectPreferred(from: [30, 2, 1]), RFBSecurityType.none)
        XCTAssertEqual(RFBSecurityType.selectPreferred(from: [30, 2]), RFBSecurityType.vncAuth)
        XCTAssertNil(RFBSecurityType.selectPreferred(from: [33, 35, 36]))
    }

    // MARK: - Loopback VNCClient <-> Mock RFB 3.889 ARD Server

    func testLoopbackRFB3889ARDAuthenticationSuccess() async throws {
        let prime = Self.oakley1024Prime
        let keyLength = prime.count
        let generator: UInt16 = 2
        let serverPrivate = Self.deterministicKey(seed: 0xA1, length: keyLength)
        let serverPublic = BigUIntMath.leftPad(
            BigUIntMath.modPow(base: Data([0x00, 0x02]), exponent: serverPrivate, modulus: prime),
            to: keyLength
        )

        let expectedUser = "macmini"
        let expectedPass = "apple-screen-sharing-pass"

        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "com.ambertty.vnckit.mockardserver")

        let portReady = expectation(description: "Listener ready")
        let serverVerified = expectation(description: "Mock ARD server verified credentials")

        listener.stateUpdateHandler = { state in
            if case .ready = state {
                portReady.fulfill()
            }
        }

        listener.newConnectionHandler = { serverConn in
            serverConn.start(queue: queue)
            Self.driveMockARDServer(
                conn: serverConn,
                generator: generator,
                prime: prime,
                serverPrivate: serverPrivate,
                serverPublic: serverPublic,
                expectedUsername: expectedUser,
                expectedPassword: expectedPass,
                onVerified: { serverVerified.fulfill() }
            )
        }

        listener.start(queue: queue)
        await fulfillment(of: [portReady], timeout: 5.0)
        defer { listener.cancel() }

        let port = try XCTUnwrap(listener.port?.rawValue)
        let client = VNCClient()

        let requestedUsernameFlag = expectation(description: "credentialsProvider called with requiresUsername == true")

        try await client.connect(host: "127.0.0.1", port: port) { requiresUsername in
            if requiresUsername {
                requestedUsernameFlag.fulfill()
            }
            return VNCCredentials(username: expectedUser, password: expectedPass)
        }

        let state = await client.state
        XCTAssertEqual(state, .connected(desktopName: "Mac Mini", width: 4, height: 4))

        await fulfillment(of: [requestedUsernameFlag, serverVerified], timeout: 5.0)
        await client.disconnect()
    }

    func testLoopbackRFB3889ARDAuthenticationRejected() async throws {
        let prime = Self.oakley1024Prime
        let keyLength = prime.count
        let generator: UInt16 = 2
        let serverPrivate = Self.deterministicKey(seed: 0xB2, length: keyLength)
        let serverPublic = BigUIntMath.leftPad(
            BigUIntMath.modPow(base: Data([0x00, 0x02]), exponent: serverPrivate, modulus: prime),
            to: keyLength
        )

        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "com.ambertty.vnckit.mockardserver.fail")

        let portReady = expectation(description: "Listener ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { portReady.fulfill() }
        }
        listener.newConnectionHandler = { serverConn in
            serverConn.start(queue: queue)
            Self.driveMockARDServer(
                conn: serverConn,
                generator: generator,
                prime: prime,
                serverPrivate: serverPrivate,
                serverPublic: serverPublic,
                expectedUsername: "macmini",
                expectedPassword: "correct-password",
                onVerified: {}
            )
        }
        listener.start(queue: queue)
        await fulfillment(of: [portReady], timeout: 5.0)
        defer { listener.cancel() }

        let port = try XCTUnwrap(listener.port?.rawValue)
        let client = VNCClient()

        do {
            try await client.connect(host: "127.0.0.1", port: port) { _ in
                VNCCredentials(username: "macmini", password: "wrong-password")
            }
            XCTFail("Expected authenticationFailed error")
        } catch let error as RFBError {
            XCTAssertEqual(error, .authenticationFailed("Invalid macOS credentials"))
        }

        await client.disconnect()
    }

    // MARK: - Mock RFB 3.889 ARD Server

    private static func driveMockARDServer(
        conn: NWConnection,
        generator: UInt16,
        prime: Data,
        serverPrivate: Data,
        serverPublic: Data,
        expectedUsername: String,
        expectedPassword: String,
        onVerified: @escaping @Sendable () -> Void
    ) {
        let keyLength = prime.count

        // 1. Send macOS Screen Sharing banner RFB 003.889\n
        conn.send(content: Data("RFB 003.889\n".utf8), completion: .contentProcessed { _ in
            // 2. Receive client's 12-byte banner and verify it replies RFB 003.008\n
            receiveExact(conn: conn, count: 12) { clientBanner in
                guard String(data: clientBanner, encoding: .ascii) == "RFB 003.008\n" else {
                    conn.cancel()
                    return
                }
                // 3. Offer macOS Screen Sharing security types: [30, 33, 36, 35]
                conn.send(content: Data([4, 30, 33, 36, 35]), completion: .contentProcessed { _ in
                    // 4. Receive client's chosen security type (must be 30)
                    receiveExact(conn: conn, count: 1) { chosen in
                        guard chosen.first == RFBSecurityType.appleRemoteDesktop.rawValue else {
                            conn.cancel()
                            return
                        }
                        // 5. Send ARD DH challenge: generator(2) + keyLength(2) + prime + serverPublic
                        var challenge = Data(capacity: 4 + 2 * keyLength)
                        challenge.appendBigEndian(generator)
                        challenge.appendBigEndian(UInt16(keyLength))
                        challenge.append(prime)
                        challenge.append(serverPublic)

                        conn.send(content: challenge, completion: .contentProcessed { _ in
                            // 6. Receive 128-byte encrypted creds + keyLength-byte clientPublicKey
                            receiveExact(conn: conn, count: 128 + keyLength) { response in
                                let encrypted = Data(response.prefix(128))
                                let clientPub = Data(response.suffix(keyLength))
                                let shared = BigUIntMath.leftPad(
                                    BigUIntMath.modPow(base: clientPub, exponent: serverPrivate, modulus: prime),
                                    to: keyLength
                                )
                                let aesKey = Data(Insecure.MD5.hash(data: shared))
                                let creds = try? VNCAuthARD.decryptCredentials(encrypted, aesKey: aesKey)
                                let ok = (creds?.username == expectedUsername && creds?.password == expectedPassword)

                                if !ok {
                                    var failMsg = Data([0, 0, 0, 1])
                                    let reason = Data("Invalid macOS credentials".utf8)
                                    failMsg.appendBigEndian(UInt32(reason.count))
                                    failMsg.append(reason)
                                    conn.send(content: failMsg, completion: .contentProcessed { _ in
                                        conn.cancel()
                                    })
                                    return
                                }

                                // 7. Send SecurityResult = 0 (OK)
                                conn.send(content: Data([0, 0, 0, 0]), completion: .contentProcessed { _ in
                                    // 8. Receive ClientInit (1 byte)
                                    receiveExact(conn: conn, count: 1) { _ in
                                        // 9. Send ServerInit (4x4, "Mac Mini")
                                        var serverInit = Data()
                                        serverInit.append(contentsOf: [0, 4, 0, 4])
                                        serverInit.append(RFBPixelFormat.bgra32LittleEndian.encode())
                                        let name = Data("Mac Mini".utf8)
                                        serverInit.appendBigEndian(UInt32(name.count))
                                        serverInit.append(name)
                                        conn.send(content: serverInit, completion: .contentProcessed { _ in
                                            onVerified()
                                        })
                                    }
                                })
                            }
                        })
                    }
                })
            }
        })
    }

    private static func receiveExact(
        conn: NWConnection,
        count: Int,
        accumulated: Data = Data(),
        completion: @escaping @Sendable (Data) -> Void
    ) {
        let remaining = count - accumulated.count
        if remaining <= 0 {
            completion(accumulated)
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, _, _ in
            guard let data, !data.isEmpty else { return }
            var next = accumulated
            next.append(data)
            if next.count >= count {
                completion(next)
            } else {
                receiveExact(conn: conn, count: count, accumulated: next, completion: completion)
            }
        }
    }

    // MARK: - Helpers

    private static func dataFromHex(_ hex: String) -> Data {
        let chars = Array(hex)
        var data = Data(capacity: chars.count / 2)
        var i = 0
        while i + 1 < chars.count {
            let byteStr = String(chars[i...(i + 1)])
            data.append(UInt8(byteStr, radix: 16)!)
            i += 2
        }
        return data
    }

    private static func deterministicKey(seed: UInt8, length: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: length)
        var x = seed
        for i in 0..<length {
            x = x &* 31 &+ 17
            bytes[i] = x
        }
        bytes[0] |= 0x40 // ensure high bit is well populated without exceeding prime
        return Data(bytes)
    }
}
