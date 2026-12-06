import Foundation
import Network
import XCTest
@testable import VNCKit

final class VNCClientTests: XCTestCase {
    func testDisconnectFinishesEventStream() async {
        let client = VNCClient()
        let initialState = await client.state
        XCTAssertEqual(initialState, .disconnected)

        let consumeTask = Task<[VNCClientEvent], Never> {
            var collected: [VNCClientEvent] = []
            for await event in client.events {
                collected.append(event)
            }
            return collected
        }

        await client.disconnect()
        let events = await consumeTask.value
        XCTAssertTrue(events.isEmpty)
    }

    func testLoopbackRFB38VNCAuthAndUpdates() async throws {
        let challenge = Data([
            0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80,
            0x90, 0xA0, 0xB0, 0xC0, 0xD0, 0xE0, 0xF0, 0x01,
        ])
        let password = "vncpass"
        let expectedResponse = try XCTUnwrap(VNCAuthDES.encryptChallenge(challenge, password: password))

        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "com.ambertty.vnckit.mockserver")

        let portReady = expectation(description: "Listener ready")
        let serverFinished = expectation(description: "Mock server completed handshake")

        listener.stateUpdateHandler = { state in
            if case .ready = state {
                portReady.fulfill()
            }
        }

        listener.newConnectionHandler = { serverConn in
            serverConn.start(queue: queue)
            Self.driveMockServer(
                conn: serverConn,
                challenge: challenge,
                expectedResponse: expectedResponse,
                onComplete: { serverFinished.fulfill() }
            )
        }

        listener.start(queue: queue)
        await fulfillment(of: [portReady], timeout: 5.0)
        defer { listener.cancel() }

        let port = try XCTUnwrap(listener.port?.rawValue)
        let client = VNCClient()

        let receivedFrame = expectation(description: "Received framebuffer update")
        let receivedBell = expectation(description: "Received bell")
        let receivedClipboard = expectation(description: "Received clipboard")

        let collector = Task {
            for await event in client.events {
                switch event {
                case .framebufferUpdated(let image):
                    if image.width == 2 && image.height == 2 {
                        receivedFrame.fulfill()
                    }
                case .bell:
                    receivedBell.fulfill()
                case .clipboardReceived(let text):
                    if text == "Hello from VNC" {
                        receivedClipboard.fulfill()
                    }
                case .stateChanged:
                    break
                }
            }
        }

        try await client.connect(host: "127.0.0.1", port: port) {
            password
        }

        let connectedState = await client.state
        XCTAssertEqual(connectedState, .connected(desktopName: "MockVNC", width: 2, height: 2))

        await fulfillment(of: [serverFinished, receivedFrame, receivedBell, receivedClipboard], timeout: 5.0)
        await client.disconnect()
        _ = await collector.value
    }

    // MARK: - Minimal Mock RFB 3.8 Server

    private static func driveMockServer(
        conn: NWConnection,
        challenge: Data,
        expectedResponse: Data,
        onComplete: @escaping @Sendable () -> Void
    ) {
        // 1. Send server RFB 3.8 banner
        conn.send(content: Data("RFB 003.008\n".utf8), completion: .contentProcessed { _ in
            // 2. Receive client 12-byte banner
            receiveExact(conn: conn, count: 12) { _ in
                // 3. Offer VNCAuth (security type 2)
                conn.send(content: Data([1, RFBSecurityType.vncAuth.rawValue]), completion: .contentProcessed { _ in
                    // 4. Receive client's chosen security type (1 byte)
                    receiveExact(conn: conn, count: 1) { _ in
                        // 5. Send 16-byte VNCAuth challenge
                        conn.send(content: challenge, completion: .contentProcessed { _ in
                            // 6. Receive 16-byte DES response
                            receiveExact(conn: conn, count: 16) { response in
                                let ok = (response == expectedResponse)
                                let secResult: [UInt8] = ok ? [0, 0, 0, 0] : [0, 0, 0, 1]
                                conn.send(content: Data(secResult), completion: .contentProcessed { _ in
                                    guard ok else { return }
                                    // 7. Receive ClientInit (1 byte)
                                    receiveExact(conn: conn, count: 1) { _ in
                                        // 8. Send ServerInit (2x2, "MockVNC")
                                        var serverInit = Data()
                                        serverInit.append(contentsOf: [0, 2, 0, 2]) // 2x2
                                        serverInit.append(RFBPixelFormat.bgra32LittleEndian.encode())
                                        let name = Data("MockVNC".utf8)
                                        serverInit.append(contentsOf: [0, 0, 0, UInt8(name.count)])
                                        serverInit.append(name)

                                        conn.send(content: serverInit, completion: .contentProcessed { _ in
                                            // 9. Send FramebufferUpdate (1 Raw 2x2 rect) + Bell + ServerCutText
                                            var updates = Data()
                                            // FramebufferUpdate: type=0, pad=0, rects=1
                                            updates.append(contentsOf: [0, 0, 0, 1])
                                            // Rect: x=0, y=0, w=2, h=2, encoding=0 (Raw)
                                            updates.append(contentsOf: [0, 0, 0, 0, 0, 2, 0, 2, 0, 0, 0, 0])
                                            // 4 BGRA pixels
                                            updates.append(Data(repeating: 0xAA, count: 16))
                                            // Bell: type=2
                                            updates.append(2)
                                            // ServerCutText: type=3, 3 pad, len, text
                                            let clip = Data("Hello from VNC".utf8)
                                            updates.append(contentsOf: [3, 0, 0, 0, 0, 0, 0, UInt8(clip.count)])
                                            updates.append(clip)

                                            conn.send(content: updates, completion: .contentProcessed { _ in
                                                onComplete()
                                            })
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
}
