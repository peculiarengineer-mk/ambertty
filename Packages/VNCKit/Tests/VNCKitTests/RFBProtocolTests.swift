import Foundation
import XCTest
@testable import VNCKit

final class RFBProtocolTests: XCTestCase {
    func testVersionNegotiation() throws {
        XCTAssertEqual(try RFBVersion.negotiate(serverBanner: Data("RFB 003.008\n".utf8)), .v3_8)
        XCTAssertEqual(try RFBVersion.negotiate(serverBanner: Data("RFB 003.007\n".utf8)), .v3_7)
        XCTAssertEqual(try RFBVersion.negotiate(serverBanner: Data("RFB 003.003\n".utf8)), .v3_3)
        XCTAssertEqual(try RFBVersion.negotiate(serverBanner: Data("RFB 003.005\n".utf8)), .v3_3)
        XCTAssertEqual(try RFBVersion.negotiate(serverBanner: Data("RFB 004.000\n".utf8)), .v3_8)

        XCTAssertEqual(RFBVersion.v3_8.wireString, "RFB 003.008\n")
        XCTAssertEqual(RFBVersion.v3_7.wireString, "RFB 003.007\n")
        XCTAssertEqual(RFBVersion.v3_3.wireString, "RFB 003.003\n")
    }

    func testInvalidVersionBannersThrow() {
        XCTAssertThrowsError(try RFBVersion.negotiate(serverBanner: Data("HTTP/1.1 200".utf8))) { error in
            guard case RFBError.invalidHandshake = error else {
                return XCTFail("Expected invalidHandshake, got \(error)")
            }
        }
        XCTAssertThrowsError(try RFBVersion.negotiate(serverBanner: Data("RFB 003.002\n".utf8))) { error in
            XCTAssertEqual(error as? RFBError, .unsupportedVersion(major: 3, minor: 2))
        }
        XCTAssertThrowsError(try RFBVersion.negotiate(serverBanner: Data("RFB 003.008".utf8))) // 11 bytes
    }

    func testPixelFormatRoundTrip() throws {
        let format = RFBPixelFormat.bgra32LittleEndian
        let encoded = format.encode()
        XCTAssertEqual(encoded.count, 16)
        XCTAssertEqual(Array(encoded), [
            32, 24, 0, 1,
            0, 255, 0, 255, 0, 255,
            16, 8, 0,
            0, 0, 0,
        ])

        let decoded = try RFBPixelFormat.decode(from: encoded)
        XCTAssertEqual(decoded, format)
    }

    func testServerInitDecode() throws {
        var payload = Data()
        payload.append(contentsOf: [0x07, 0x80]) // width = 1920
        payload.append(contentsOf: [0x04, 0x38]) // height = 1080
        payload.append(RFBPixelFormat.bgra32LittleEndian.encode())
        let desktop = "AmberTTY Desktop"
        let nameBytes = Data(desktop.utf8)
        payload.append(contentsOf: [0x00, 0x00, 0x00, UInt8(nameBytes.count)])
        payload.append(nameBytes)

        let serverInit = try RFBServerInit.decode(from: payload)
        XCTAssertEqual(serverInit.width, 1920)
        XCTAssertEqual(serverInit.height, 1080)
        XCTAssertEqual(serverInit.pixelFormat, .bgra32LittleEndian)
        XCTAssertEqual(serverInit.desktopName, desktop)
    }

    func testRectangleHeaderDecodeIncludingNegativeEncoding() throws {
        // x=10, y=20, w=800, h=600, encoding=-223 (0xFFFFFF21)
        let bytes: [UInt8] = [
            0x00, 0x0A,
            0x00, 0x14,
            0x03, 0x20,
            0x02, 0x58,
            0xFF, 0xFF, 0xFF, 0x21,
        ]
        let rect = try RFBRectangleHeader.decode(from: Data(bytes))
        XCTAssertEqual(rect.x, 10)
        XCTAssertEqual(rect.y, 20)
        XCTAssertEqual(rect.width, 800)
        XCTAssertEqual(rect.height, 600)
        XCTAssertEqual(rect.encodingRawValue, -223)
        XCTAssertEqual(rect.encoding, .desktopSize)
    }

    func testClientMessagesWireFormat() {
        XCTAssertEqual(RFBClientMessage.clientInit(shared: true), Data([1]))
        XCTAssertEqual(RFBClientMessage.clientInit(shared: false), Data([0]))

        let spf = RFBClientMessage.setPixelFormat(.bgra32LittleEndian)
        XCTAssertEqual(spf.count, 20)
        XCTAssertEqual(Array(spf.prefix(4)), [0, 0, 0, 0])

        let encodings = RFBClientMessage.setEncodings([.zrle, .zlib, .copyRect, .raw, .desktopSize])
        XCTAssertEqual(encodings.count, 4 + 5 * 4)
        XCTAssertEqual(Array(encodings.prefix(4)), [2, 0, 0, 5])
        XCTAssertEqual(Array(encodings.suffix(4)), [0xFF, 0xFF, 0xFF, 0x21]) // -223

        let fbur = RFBClientMessage.framebufferUpdateRequest(incremental: true, x: 1, y: 2, width: 300, height: 400)
        XCTAssertEqual(Array(fbur), [3, 1, 0, 1, 0, 2, 0x01, 0x2C, 0x01, 0x90])

        let key = RFBClientMessage.keyEvent(down: true, keysym: 0xFF0D)
        XCTAssertEqual(Array(key), [4, 1, 0, 0, 0x00, 0x00, 0xFF, 0x0D])

        let ptr = RFBClientMessage.pointerEvent(buttonMask: 0x01, x: 512, y: 256)
        XCTAssertEqual(Array(ptr), [5, 0x01, 0x02, 0x00, 0x01, 0x00])

        let cut = RFBClientMessage.clientCutText("Hi")
        XCTAssertEqual(Array(cut), [6, 0, 0, 0, 0, 0, 0, 2, 0x48, 0x69])
    }

    func testExtendedDesktopSizeEncodingAndScreenRoundTrip() throws {
        XCTAssertEqual(RFBEncoding.extendedDesktopSize.rawValue, -308)

        // x=0, y=0, w=2560, h=1440, encoding=-308 (0xFFFFFECC)
        let rectBytes: [UInt8] = [
            0x00, 0x00,
            0x00, 0x00,
            0x0A, 0x00,
            0x05, 0xA0,
            0xFF, 0xFF, 0xFE, 0xCC,
        ]
        let rect = try RFBRectangleHeader.decode(from: Data(rectBytes))
        XCTAssertEqual(rect.width, 2560)
        XCTAssertEqual(rect.height, 1440)
        XCTAssertEqual(rect.encodingRawValue, -308)
        XCTAssertEqual(rect.encoding, .extendedDesktopSize)

        let screen = RFBScreen(
            id: 0x1122_3344,
            x: 100,
            y: 200,
            width: 2560,
            height: 1440,
            flags: 0x0000_0001
        )
        let encoded = screen.encode()
        XCTAssertEqual(encoded.count, 16)
        XCTAssertEqual(Array(encoded), [
            0x11, 0x22, 0x33, 0x44, // id
            0x00, 0x64,             // x = 100
            0x00, 0xC8,             // y = 200
            0x0A, 0x00,             // width = 2560
            0x05, 0xA0,             // height = 1440
            0x00, 0x00, 0x00, 0x01, // flags
        ])

        let decoded = try RFBScreen.decode(from: encoded)
        XCTAssertEqual(decoded, screen)

        // Short buffer throws invalidRectangleHeader.
        XCTAssertThrowsError(try RFBScreen.decode(from: Data(repeating: 0, count: 15))) { error in
            XCTAssertEqual(error as? RFBError, .invalidRectangleHeader)
        }
    }

    func testSetDesktopSizeMessageWireFormat() throws {
        let primary = RFBScreen(id: 1, x: 0, y: 0, width: 1920, height: 1080, flags: 0)
        let secondary = RFBScreen(id: 2, x: 1920, y: 0, width: 1280, height: 720, flags: 0)
        let msg = RFBClientMessage.setDesktopSize(width: 3200, height: 1080, screens: [primary, secondary])

        XCTAssertEqual(msg.count, 8 + 2 * 16)
        XCTAssertEqual(Array(msg.prefix(8)), [
            251,        // SetDesktopSize message type
            0,          // pad
            0x0C, 0x80, // width = 3200
            0x04, 0x38, // height = 1080
            2,          // number of screens
            0,          // pad
        ])

        let decodedPrimary = try RFBScreen.decode(from: msg.subdata(in: 8..<24))
        let decodedSecondary = try RFBScreen.decode(from: msg.subdata(in: 24..<40))
        XCTAssertEqual(decodedPrimary, primary)
        XCTAssertEqual(decodedSecondary, secondary)
    }
}
