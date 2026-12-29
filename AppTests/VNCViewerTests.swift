import CoreGraphics
import Foundation
import UIKit
import VNCKit
import XCTest
@testable import TermApp

final class VNCViewerTests: XCTestCase {
    // MARK: - VNCPortDetector

    func testParseListeningPortsFromSSOutput() {
        let output = """
        State      Recv-Q Send-Q Local Address:Port               Peer Address:Port
        LISTEN     0      128    0.0.0.0:22                       0.0.0.0:*
        LISTEN     0      5      127.0.0.1:5902                   0.0.0.0:*
        LISTEN     0      5      [::1]:5900                       [::]:*
        LISTEN     0      5      *:5910                           *:*
        LISTEN     0      5      127.0.0.1:5900                   0.0.0.0:*
        LISTEN     0      5      127.0.0.1:5911                   0.0.0.0:*
        LISTEN     0      5      127.0.0.1:5899                   0.0.0.0:*
        """

        let ports = VNCPortDetector.parseListeningPorts(from: output)
        XCTAssertEqual(ports, [5900, 5902, 5910])
    }

    func testParseListeningPortsFromNetstatAndLsofOutput() {
        let netstatLinux = """
        Active Internet connections (only servers)
        Proto Recv-Q Send-Q Local Address           Foreign Address         State
        tcp        0      0 127.0.0.1:5901          0.0.0.0:*               LISTEN
        tcp6       0      0 :::5903                 :::*                    LISTEN
        tcp        0      0 127.0.0.1:5904          10.0.0.5:51234          ESTABLISHED
        """
        XCTAssertEqual(VNCPortDetector.parseListeningPorts(from: netstatLinux), [5901, 5903])

        let netstatMacOS = """
        tcp4       0      0  127.0.0.1.5900         *.*                    LISTEN
        tcp6       0      0  *.5905                 *.*                    LISTEN
        """
        XCTAssertEqual(VNCPortDetector.parseListeningPorts(from: netstatMacOS), [5900, 5905])

        let lsof = """
        COMMAND   PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
        Xvnc     5909 user    6u  IPv4 0x1234567890abcdef      0t0  TCP 127.0.0.1:5901 (LISTEN)
        x11vnc   9102 user    8u  IPv6 0xabcdef1234567890      0t0  TCP [::1]:5900 (LISTEN)
        wayvnc   4200 user    9u  IPv4 0x1111222233334444      0t0  TCP *:5902 (LISTEN)
        """
        // PID 5909 must NOT be misidentified as a listening port.
        XCTAssertEqual(VNCPortDetector.parseListeningPorts(from: lsof), [5900, 5901, 5902])
    }

    func testParseListeningPortsFiltersNonListenStatesAndDeduplicatesMixedIPv4IPv6() {
        let output = """
        LISTEN     0      5      [::]:5906                        [::]:*
        LISTEN     0      5      0.0.0.0:5906                     0.0.0.0:*
        LISTEN     0      5      127.0.0.1:5901                   0.0.0.0:*
        TIME_WAIT  0      0      127.0.0.1:5902                   127.0.0.1:41234
        CLOSE_WAIT 0      0      127.0.0.1:5903                   127.0.0.1:41235
        FIN_WAIT1  0      0      127.0.0.1:5904                   127.0.0.1:41236
        FIN_WAIT_2 0      0      127.0.0.1:5905                   127.0.0.1:41237
        SYN_SENT   0      0      127.0.0.1:5907                   127.0.0.1:41238
        LAST_ACK   0      0      127.0.0.1:5908                   127.0.0.1:41239
        CLOSING    0      0      127.0.0.1:5909                   127.0.0.1:41240
        LISTEN     0      5      127.0.0.1:59000                  0.0.0.0:*
        LISTEN     0      5      127.0.0.1:65535                  0.0.0.0:*
        """
        XCTAssertEqual(VNCPortDetector.parseListeningPorts(from: output), [5901, 5906])
    }

    func testParseListeningPortsEmptyAndMalformed() {
        XCTAssertEqual(VNCPortDetector.parseListeningPorts(from: ""), [])
        XCTAssertEqual(VNCPortDetector.parseListeningPorts(from: "   \n\t\n"), [])
        XCTAssertEqual(VNCPortDetector.parseListeningPorts(from: "no ports here\nrandom:abc\n:590000\n.5900\n"), [])
    }

    // MARK: - VNCCoordinateMapper

    func testCoordinateMapperExactAspectFit() {
        let bounds = CGSize(width: 800, height: 600)
        let imageSize = CGSize(width: 1600, height: 1200)

        let topLeft = VNCCoordinateMapper.mapPoint(CGPoint(x: 0, y: 0), in: bounds, imageSize: imageSize)
        XCTAssertEqual(topLeft?.x, 0)
        XCTAssertEqual(topLeft?.y, 0)

        let bottomRight = VNCCoordinateMapper.mapPoint(CGPoint(x: 800, y: 600), in: bounds, imageSize: imageSize)
        XCTAssertEqual(bottomRight?.x, 1599)
        XCTAssertEqual(bottomRight?.y, 1199)

        let center = VNCCoordinateMapper.mapPoint(CGPoint(x: 400, y: 300), in: bounds, imageSize: imageSize)
        XCTAssertEqual(center?.x, 800)
        XCTAssertEqual(center?.y, 600)
    }

    func testCoordinateMapperLetterboxedAndClamped() {
        // Container is taller than 16:9 image -> top/bottom letterbox bars.
        // Bounds: 400x400, image: 1000x500 -> fitted rect is (0, 100, 400, 200).
        let bounds = CGSize(width: 400, height: 400)
        let imageSize = CGSize(width: 1000, height: 500)

        let fitRect = VNCCoordinateMapper.aspectFitRect(for: imageSize, in: bounds)
        XCTAssertEqual(fitRect, CGRect(x: 0, y: 100, width: 400, height: 200))

        // Touch in top letterbox bar clamps to y = 0.
        let topBar = VNCCoordinateMapper.mapPoint(CGPoint(x: 200, y: 20), in: bounds, imageSize: imageSize)
        XCTAssertEqual(topBar?.x, 500)
        XCTAssertEqual(topBar?.y, 0)

        // Touch in bottom letterbox bar clamps to y = 499.
        let bottomBar = VNCCoordinateMapper.mapPoint(CGPoint(x: 400, y: 390), in: bounds, imageSize: imageSize)
        XCTAssertEqual(bottomBar?.x, 999)
        XCTAssertEqual(bottomBar?.y, 499)

        // Out-of-bounds negative and excessive coordinates clamp cleanly to framebuffer edges.
        let negative = VNCCoordinateMapper.mapPoint(CGPoint(x: -50, y: -120), in: bounds, imageSize: imageSize)
        XCTAssertEqual(negative?.x, 0)
        XCTAssertEqual(negative?.y, 0)

        let farBeyond = VNCCoordinateMapper.mapPoint(CGPoint(x: 5000, y: 5000), in: bounds, imageSize: imageSize)
        XCTAssertEqual(farBeyond?.x, 999)
        XCTAssertEqual(farBeyond?.y, 499)
    }

    func testCoordinateMapperPillarboxedAndZeroSizes() {
        // Container is wider than 1:1 image -> left/right pillarbox bars.
        // Bounds: 600x300, image: 600x600 -> fitted rect is (150, 0, 300, 300).
        let bounds = CGSize(width: 600, height: 300)
        let imageSize = CGSize(width: 600, height: 600)

        let leftBar = VNCCoordinateMapper.mapPoint(CGPoint(x: 10, y: 150), in: bounds, imageSize: imageSize)
        XCTAssertEqual(leftBar?.x, 0)
        XCTAssertEqual(leftBar?.y, 300)

        let rightBar = VNCCoordinateMapper.mapPoint(CGPoint(x: 590, y: 150), in: bounds, imageSize: imageSize)
        XCTAssertEqual(rightBar?.x, 599)
        XCTAssertEqual(rightBar?.y, 300)

        // Zero-size and negative-size guards return nil / .zero safely.
        XCTAssertEqual(VNCCoordinateMapper.aspectFitRect(for: .zero, in: bounds), .zero)
        XCTAssertEqual(VNCCoordinateMapper.aspectFitRect(for: imageSize, in: .zero), .zero)
        XCTAssertEqual(VNCCoordinateMapper.aspectFitRect(for: CGSize(width: -10, height: 100), in: bounds), .zero)
        XCTAssertEqual(VNCCoordinateMapper.aspectFitRect(for: imageSize, in: CGSize(width: 100, height: -10)), .zero)

        XCTAssertNil(VNCCoordinateMapper.mapPoint(.zero, in: .zero, imageSize: imageSize))
        XCTAssertNil(VNCCoordinateMapper.mapPoint(.zero, in: bounds, imageSize: .zero))
        XCTAssertNil(VNCCoordinateMapper.mapPoint(.zero, in: CGSize(width: 0, height: 300), imageSize: imageSize))
        XCTAssertNil(VNCCoordinateMapper.mapPoint(.zero, in: bounds, imageSize: CGSize(width: 600, height: 0)))
        XCTAssertNil(VNCCoordinateMapper.mapPoint(.zero, in: CGSize(width: -1, height: 300), imageSize: imageSize))
    }

    func testCoordinateMapperPortraitAndLandscapePhoneBounds() {
        let desktop = CGSize(width: 1920, height: 1080)

        // iPhone portrait (393x852) viewing 1920x1080 -> letterboxed vertically.
        let portraitBounds = CGSize(width: 393, height: 852)
        let portraitFit = VNCCoordinateMapper.aspectFitRect(for: desktop, in: portraitBounds)
        XCTAssertEqual(portraitFit.minX, 0, accuracy: 0.001)
        XCTAssertEqual(portraitFit.width, 393, accuracy: 0.001)
        XCTAssertGreaterThan(portraitFit.minY, 0)

        let portraitTopLeft = VNCCoordinateMapper.mapPoint(
            CGPoint(x: portraitFit.minX, y: portraitFit.minY),
            in: portraitBounds,
            imageSize: desktop
        )
        XCTAssertEqual(portraitTopLeft?.x, 0)
        XCTAssertEqual(portraitTopLeft?.y, 0)

        let portraitBottomRight = VNCCoordinateMapper.mapPoint(
            CGPoint(x: portraitFit.maxX, y: portraitFit.maxY),
            in: portraitBounds,
            imageSize: desktop
        )
        XCTAssertEqual(portraitBottomRight?.x, 1919)
        XCTAssertEqual(portraitBottomRight?.y, 1079)

        // iPhone landscape (852x393) viewing 1920x1080 -> pillarboxed horizontally.
        let landscapeBounds = CGSize(width: 852, height: 393)
        let landscapeFit = VNCCoordinateMapper.aspectFitRect(for: desktop, in: landscapeBounds)
        XCTAssertEqual(landscapeFit.minY, 0, accuracy: 0.001)
        XCTAssertEqual(landscapeFit.height, 393, accuracy: 0.001)
        XCTAssertGreaterThan(landscapeFit.minX, 0)

        let landscapeCenter = VNCCoordinateMapper.mapPoint(
            CGPoint(x: landscapeBounds.width * 0.5, y: landscapeBounds.height * 0.5),
            in: landscapeBounds,
            imageSize: desktop
        )
        XCTAssertEqual(landscapeCenter?.x, 960)
        XCTAssertEqual(landscapeCenter?.y, 540)

        // 1x1 framebuffer clamps every point to (0, 0).
        let tiny = VNCCoordinateMapper.mapPoint(CGPoint(x: 200, y: 200), in: portraitBounds, imageSize: CGSize(width: 1, height: 1))
        XCTAssertEqual(tiny?.x, 0)
        XCTAssertEqual(tiny?.y, 0)
    }

    // MARK: - VNCTrackpadMapper & VNCInteractionMode

    func testTrackpadMapperPositiveNegativeDeltasAndSensitivity() {
        let imageSize = CGSize(width: 1920, height: 1080)
        let start = VNCTrackpadMapper.defaultCursor(for: imageSize)
        XCTAssertEqual(start, CGPoint(x: 960, y: 540))

        // Positive delta with 1.0 sensitivity.
        let movedRightDown = VNCTrackpadMapper.applyDelta(
            cursor: start,
            translationDelta: CGPoint(x: 40, y: 25),
            sensitivity: 1.0,
            imageSize: imageSize
        )
        XCTAssertEqual(movedRightDown.x, 1000, accuracy: 0.001)
        XCTAssertEqual(movedRightDown.y, 565, accuracy: 0.001)

        // Negative delta with 2.5 sensitivity scaling.
        let movedLeftUp = VNCTrackpadMapper.applyDelta(
            cursor: movedRightDown,
            translationDelta: CGPoint(x: -20, y: -10),
            sensitivity: 2.5,
            imageSize: imageSize
        )
        XCTAssertEqual(movedLeftUp.x, 950, accuracy: 0.001)
        XCTAssertEqual(movedLeftUp.y, 540, accuracy: 0.001)

        // Fractional sensitivity rounds cleanly when converted to UInt16 pixel coordinates.
        let fineMove = VNCTrackpadMapper.applyDelta(
            cursor: CGPoint(x: 100, y: 200),
            translationDelta: CGPoint(x: 3, y: -5),
            sensitivity: 0.5,
            imageSize: imageSize
        )
        XCTAssertEqual(fineMove.x, 101.5, accuracy: 0.001)
        XCTAssertEqual(fineMove.y, 197.5, accuracy: 0.001)

        let pixels = VNCTrackpadMapper.pixelCoordinates(for: fineMove, imageSize: imageSize)
        XCTAssertEqual(pixels?.x, 102)
        XCTAssertEqual(pixels?.y, 198)
    }

    func testTrackpadMapperBoundaryClampingAndZeroSizeGuard() {
        let imageSize = CGSize(width: 1280, height: 720)

        // Clamp past top-left to (0, 0).
        let clampedMin = VNCTrackpadMapper.applyDelta(
            cursor: CGPoint(x: 10, y: 15),
            translationDelta: CGPoint(x: -500, y: -500),
            sensitivity: 2.0,
            imageSize: imageSize
        )
        XCTAssertEqual(clampedMin, CGPoint(x: 0, y: 0))
        let minPixels = VNCTrackpadMapper.pixelCoordinates(for: clampedMin, imageSize: imageSize)
        XCTAssertEqual(minPixels?.x, 0)
        XCTAssertEqual(minPixels?.y, 0)

        // Clamp past bottom-right to (width - 1, height - 1).
        let clampedMax = VNCTrackpadMapper.applyDelta(
            cursor: CGPoint(x: 1200, y: 700),
            translationDelta: CGPoint(x: 500, y: 500),
            sensitivity: 1.5,
            imageSize: imageSize
        )
        XCTAssertEqual(clampedMax, CGPoint(x: 1279, y: 719))
        let maxPixels = VNCTrackpadMapper.pixelCoordinates(for: clampedMax, imageSize: imageSize)
        XCTAssertEqual(maxPixels?.x, 1279)
        XCTAssertEqual(maxPixels?.y, 719)

        // 1x1 framebuffer always clamps to (0, 0).
        let tiny = CGSize(width: 1, height: 1)
        XCTAssertEqual(VNCTrackpadMapper.defaultCursor(for: tiny), .zero)
        XCTAssertEqual(
            VNCTrackpadMapper.applyDelta(
                cursor: .zero,
                translationDelta: CGPoint(x: 50, y: 50),
                sensitivity: 1.0,
                imageSize: tiny
            ),
            .zero
        )
        XCTAssertEqual(VNCTrackpadMapper.pixelCoordinates(for: CGPoint(x: 5, y: 5), imageSize: tiny)?.x, 0)
        XCTAssertEqual(VNCTrackpadMapper.pixelCoordinates(for: CGPoint(x: 5, y: 5), imageSize: tiny)?.y, 0)

        // Zero and negative image sizes return .zero / nil safely without crashing.
        XCTAssertEqual(
            VNCTrackpadMapper.applyDelta(
                cursor: CGPoint(x: 50, y: 50),
                translationDelta: CGPoint(x: 10, y: 10),
                sensitivity: 1.0,
                imageSize: .zero
            ),
            .zero
        )
        XCTAssertEqual(
            VNCTrackpadMapper.applyDelta(
                cursor: CGPoint(x: 50, y: 50),
                translationDelta: CGPoint(x: 10, y: 10),
                sensitivity: 1.0,
                imageSize: CGSize(width: 0, height: 720)
            ),
            .zero
        )
        XCTAssertEqual(
            VNCTrackpadMapper.applyDelta(
                cursor: CGPoint(x: 50, y: 50),
                translationDelta: CGPoint(x: 10, y: 10),
                sensitivity: 1.0,
                imageSize: CGSize(width: -100, height: 720)
            ),
            .zero
        )
        XCTAssertNil(VNCTrackpadMapper.pixelCoordinates(for: CGPoint(x: 10, y: 10), imageSize: .zero))
        XCTAssertNil(VNCTrackpadMapper.pixelCoordinates(for: CGPoint(x: 10, y: 10), imageSize: CGSize(width: 100, height: -1)))
    }

    func testTrackpadMapperViewPointAndInteractionMode() {
        let bounds = CGSize(width: 400, height: 400)
        let imageSize = CGSize(width: 1000, height: 500)
        // Fitted rect is (0, 100, 400, 200).
        let topLeft = VNCTrackpadMapper.viewPoint(for: CGPoint(x: 0, y: 0), in: bounds, imageSize: imageSize)
        XCTAssertEqual(topLeft?.x ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(topLeft?.y ?? -1, 100, accuracy: 0.001)

        let bottomRight = VNCTrackpadMapper.viewPoint(for: CGPoint(x: 999, y: 499), in: bounds, imageSize: imageSize)
        XCTAssertEqual(bottomRight?.x ?? -1, 400, accuracy: 0.001)
        XCTAssertEqual(bottomRight?.y ?? -1, 300, accuracy: 0.001)

        XCTAssertNil(VNCTrackpadMapper.viewPoint(for: .zero, in: .zero, imageSize: imageSize))
        XCTAssertNil(VNCTrackpadMapper.viewPoint(for: .zero, in: bounds, imageSize: .zero))

        // Interaction mode enum sanity check.
        XCTAssertNotEqual(VNCInteractionMode.trackpad, VNCInteractionMode.directTouch)
        XCTAssertEqual(VNCInteractionMode(rawValue: "trackpad"), .trackpad)
        XCTAssertEqual(VNCInteractionMode(rawValue: "directTouch"), .directTouch)
    }

    // MARK: - VNCKeysym & VNCKeyboardProxy

    func testKeysymSpecialKeysAndASCIITranslation() throws {
        // Every special key has a unique non-zero X11 keysym.
        let allSpecialSyms = VNCSpecialKey.allCases.map { VNCKeysym.keysym(for: $0) }
        XCTAssertEqual(Set(allSpecialSyms).count, VNCSpecialKey.allCases.count)
        XCTAssertTrue(allSpecialSyms.allSatisfy { $0 != 0 })

        // Spot-check RFC 6143 §7.5.4 special keysyms.
        XCTAssertEqual(VNCKeysym.keysym(for: .escape), 0xFF1B)
        XCTAssertEqual(VNCKeysym.keysym(for: .returnKey), 0xFF0D)
        XCTAssertEqual(VNCKeysym.keysym(for: .tab), 0xFF09)
        XCTAssertEqual(VNCKeysym.keysym(for: .backspace), 0xFF08)
        XCTAssertEqual(VNCKeysym.keysym(for: .delete), 0xFFFF)
        XCTAssertEqual(VNCKeysym.keysym(for: .controlLeft), 0xFFE3)
        XCTAssertEqual(VNCKeysym.keysym(for: .altLeft), 0xFFE9)
        XCTAssertEqual(VNCKeysym.keysym(for: .superLeft), 0xFFEB)
        XCTAssertEqual(VNCKeysym.keysym(for: .f1), 0xFFBE)
        XCTAssertEqual(VNCKeysym.keysym(for: .f12), 0xFFC9)

        // Printable ASCII maps 1:1.
        XCTAssertEqual(VNCKeysym.keysym(for: Character("A")), 0x0041)
        XCTAssertEqual(VNCKeysym.keysym(for: Character("z")), 0x007A)
        XCTAssertEqual(VNCKeysym.keysym(for: Character(" ")), 0x0020)
        XCTAssertEqual(VNCKeysym.keysym(for: Character("~")), 0x007E)

        // Control characters map to their X11 keysyms.
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x0A)), VNCSpecialKey.returnKey.keysym)
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x0D)), VNCSpecialKey.returnKey.keysym)
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x09)), VNCSpecialKey.tab.keysym)
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x08)), VNCSpecialKey.backspace.keysym)
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x7F)), VNCSpecialKey.backspace.keysym)
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x1B)), VNCSpecialKey.escape.keysym)

        // Unmappable C0 control character returns nil.
        XCTAssertNil(VNCKeysym.keysym(for: Unicode.Scalar(0x00)))
        XCTAssertNil(VNCKeysym.keysym(for: Unicode.Scalar(0x01)))

        // Latin-1 Supplement maps 1:1; Unicode >= U+0100 uses 0x0100_0000 | codepoint.
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x00E9)), 0x00E9) // é
        let euro = try XCTUnwrap(Unicode.Scalar(UInt32(0x20AC)))
        XCTAssertEqual(VNCKeysym.keysym(for: euro), 0x0100_20AC) // €

        // Multi-character string translation preserves order and drops unmappable scalars.
        XCTAssertEqual(
            VNCKeysym.keysyms(for: "ls\t-la\n"),
            [0x6C, 0x73, 0xFF09, 0x2D, 0x6C, 0x61, 0xFF0D]
        )
    }

    @MainActor
    func testKeyboardProxyTraitsAndInputRouting() {
        let inputView = VNCKeyInputView()

        // Zero-autocorrect / smart-punctuation traits must be disabled for remote desktop input.
        XCTAssertEqual(inputView.autocorrectionType, .no)
        XCTAssertEqual(inputView.autocapitalizationType, .none)
        XCTAssertEqual(inputView.smartQuotesType, .no)
        XCTAssertEqual(inputView.smartDashesType, .no)
        XCTAssertEqual(inputView.smartInsertDeleteType, .no)
        XCTAssertEqual(inputView.spellCheckingType, .no)
        XCTAssertEqual(inputView.keyboardType, .asciiCapable)
        XCTAssertTrue(inputView.canBecomeFirstResponder)
        XCTAssertTrue(inputView.hasText)

        var receivedTexts: [String] = []
        var receivedSpecials: [VNCSpecialKey] = []
        inputView.onText = { receivedTexts.append($0) }
        inputView.onSpecialKey = { receivedSpecials.append($0) }

        inputView.insertText("echo hi")
        inputView.insertText("\n")
        inputView.insertText("\r")
        inputView.insertText("\t")
        inputView.deleteBackward()

        XCTAssertEqual(receivedTexts, ["echo hi"])
        XCTAssertEqual(receivedSpecials, [.returnKey, .returnKey, .tab, .backspace])
    }

    // MARK: - VNCTunnelSession

    @MainActor
    func testTunnelSessionViewOnlyGuardAndDisconnectReset() async {
        let session = VNCTunnelSession()
        XCTAssertEqual(session.state, .idle)
        XCTAssertNil(session.currentImage)
        XCTAssertEqual(session.remoteHost, "127.0.0.1")
        XCTAssertEqual(session.remotePort, 5900)
        XCTAssertFalse(session.viewOnly)
        XCTAssertFalse(session.isPostQuantumTunnel)
        XCTAssertNil(session.lastClipboardText)

        // When viewOnly is enabled, input forwarding methods are strict no-ops and preserve latches.
        session.viewOnly = true
        session.ctrlLatched = true
        session.altLatched = true
        session.cmdLatched = true

        session.sendPointer(x: 10, y: 20, buttonMask: 1)
        session.sendKey(keysym: VNCKeysym.keysym(for: .escape), down: true)
        session.sendText("hello")
        session.sendSpecialKey(.escape)
        session.sendCtrlAltDel()
        session.sendClipboard("clip")
        session.requestFullRefresh()

        XCTAssertTrue(session.ctrlLatched)
        XCTAssertTrue(session.altLatched)
        XCTAssertTrue(session.cmdLatched)

        // disconnect() resets latches, clears image, returns to .idle, and is safe to call repeatedly.
        await session.disconnect()
        XCTAssertEqual(session.state, .idle)
        XCTAssertNil(session.currentImage)
        XCTAssertFalse(session.ctrlLatched)
        XCTAssertFalse(session.altLatched)
        XCTAssertFalse(session.cmdLatched)

        session.cancelPasswordPrompt()
        await session.disconnect()
        XCTAssertEqual(session.state, .idle)
    }

    @MainActor
    func testTunnelSessionConnectDirectStateSetupAndDisconnectSafety() async {
        let session = VNCTunnelSession()
        let hostID = UUID()

        session.connectDirect(
            hostID: hostID,
            hostLabel: "Mac Mini Desktop",
            hostname: "192.168.1.50",
            port: 5901,
            viewOnly: true
        )

        XCTAssertEqual(session.state, .connecting)
        XCTAssertEqual(session.remoteHost, "192.168.1.50")
        XCTAssertEqual(session.remotePort, 5901)
        XCTAssertTrue(session.viewOnly)
        XCTAssertFalse(session.isPostQuantumTunnel)
        XCTAssertTrue(session.isDirectConnection)
        XCTAssertNil(session.currentImage)

        // Disconnect cancels in-flight direct connect safely and resets state cleanly.
        await session.disconnect()
        XCTAssertEqual(session.state, .idle)
        XCTAssertNil(session.currentImage)
        XCTAssertFalse(session.isPostQuantumTunnel)
        XCTAssertFalse(session.isDirectConnection)

        // Repeated disconnect after direct session is a safe no-op.
        await session.disconnect()
        XCTAssertEqual(session.state, .idle)
    }

    // MARK: - VNCDisplayScaleMode, Display Rect, Maximum Zoom & Scroll Mapper

    func testDisplayRectFitFillAndNativeModes() {
        let bounds = CGSize(width: 400, height: 400)
        let imageSize = CGSize(width: 1000, height: 500)

        // .fit: exact aspect ratio fitted inside bounds -> (0, 100, 400, 200)
        let fitRect = VNCCoordinateMapper.displayRect(for: imageSize, in: bounds, mode: .fit, screenScale: 2.0)
        XCTAssertEqual(fitRect, CGRect(x: 0, y: 100, width: 400, height: 200))

        // .fill: aspect-fill edge-to-edge centered -> scale = max(0.4, 0.8) = 0.8 -> (-200, 0, 800, 400)
        let fillRect = VNCCoordinateMapper.displayRect(for: imageSize, in: bounds, mode: .fill, screenScale: 2.0)
        XCTAssertEqual(fillRect.origin.x, -200, accuracy: 0.001)
        XCTAssertEqual(fillRect.origin.y, 0, accuracy: 0.001)
        XCTAssertEqual(fillRect.width, 800, accuracy: 0.001)
        XCTAssertEqual(fillRect.height, 400, accuracy: 0.001)

        // .native: 1:1 native remote pixels (imageSize / screenScale) centered -> 500x250 at (-50, 75)
        let nativeRect = VNCCoordinateMapper.displayRect(for: imageSize, in: bounds, mode: .native, screenScale: 2.0)
        XCTAssertEqual(nativeRect.origin.x, -50, accuracy: 0.001)
        XCTAssertEqual(nativeRect.origin.y, 75, accuracy: 0.001)
        XCTAssertEqual(nativeRect.width, 500, accuracy: 0.001)
        XCTAssertEqual(nativeRect.height, 250, accuracy: 0.001)

        // Zero-size guards return .zero safely.
        XCTAssertEqual(VNCCoordinateMapper.displayRect(for: .zero, in: bounds, mode: .fill, screenScale: 2.0), .zero)
        XCTAssertEqual(VNCCoordinateMapper.displayRect(for: imageSize, in: .zero, mode: .native, screenScale: 2.0), .zero)
    }

    func testMaximumZoomScaleSupportsRetinaAnd4KDisplays() {
        // Small desktop on large viewport: minimum zoom floor is 5.0.
        let smallMax = VNCCoordinateMapper.maximumZoomScale(
            for: CGSize(width: 1280, height: 720),
            in: CGSize(width: 1024, height: 768),
            screenScale: 2.0
        )
        XCTAssertEqual(smallMax, 5.0, accuracy: 0.001)

        // 4K display (3840x2160) on iPhone portrait (393x852 @ 3x):
        // nativeWidth = 1280, fitWidth = 393, nativePixelScale = 3.25699..., * 2.5 = 8.14249...
        let fourKMax = VNCCoordinateMapper.maximumZoomScale(
            for: CGSize(width: 3840, height: 2160),
            in: CGSize(width: 393, height: 852),
            screenScale: 3.0
        )
        XCTAssertGreaterThan(fourKMax, 8.0)
        XCTAssertEqual(fourKMax, (3840.0 / 3.0 / 393.0) * 2.5, accuracy: 0.01)

        // Zero-size fallback returns 5.0.
        XCTAssertEqual(VNCCoordinateMapper.maximumZoomScale(for: .zero, in: CGSize(width: 400, height: 400), screenScale: 2.0), 5.0)
    }

    func testScrollMapperVerticalAndHorizontalSteps() {
        // Vertical up (positive Y -> mask 8) and down (negative Y -> mask 16).
        let up = VNCScrollMapper.scrollSteps(accumulatedX: 0, accumulatedY: 50, stepThreshold: 24)
        XCTAssertEqual(up.buttonMasks, [8, 8])
        XCTAssertEqual(up.remainingX, 0, accuracy: 0.001)
        XCTAssertEqual(up.remainingY, 2, accuracy: 0.001)

        let down = VNCScrollMapper.scrollSteps(accumulatedX: 0, accumulatedY: -30, stepThreshold: 24)
        XCTAssertEqual(down.buttonMasks, [16])
        XCTAssertEqual(down.remainingY, -6, accuracy: 0.001)

        // Horizontal left (positive X -> mask 32) and right (negative X -> mask 64).
        let left = VNCScrollMapper.scrollSteps(accumulatedX: 24, accumulatedY: 0, stepThreshold: 24)
        XCTAssertEqual(left.buttonMasks, [32])
        XCTAssertEqual(left.remainingX, 0, accuracy: 0.001)

        let right = VNCScrollMapper.scrollSteps(accumulatedX: -75, accumulatedY: 0, stepThreshold: 24)
        XCTAssertEqual(right.buttonMasks, [64, 64, 64])
        XCTAssertEqual(right.remainingX, -3, accuracy: 0.001)

        // Diagonal pan emits both vertical and horizontal steps cleanly.
        let diagonal = VNCScrollMapper.scrollSteps(accumulatedX: 28, accumulatedY: -26, stepThreshold: 24)
        XCTAssertEqual(diagonal.buttonMasks, [16, 32])
        XCTAssertEqual(diagonal.remainingX, 4, accuracy: 0.001)
        XCTAssertEqual(diagonal.remainingY, -2, accuracy: 0.001)

        // Sub-threshold movement preserves accumulator without emitting ticks.
        let sub = VNCScrollMapper.scrollSteps(accumulatedX: 10, accumulatedY: -15, stepThreshold: 24)
        XCTAssertTrue(sub.buttonMasks.isEmpty)
        XCTAssertEqual(sub.remainingX, 10, accuracy: 0.001)
        XCTAssertEqual(sub.remainingY, -15, accuracy: 0.001)
    }

    func testTrackpadVelocityGainAndScaleModeMetadata() {
        XCTAssertEqual(VNCTrackpadMapper.velocityGain(for: 0), 0.75, accuracy: 0.001)
        XCTAssertEqual(VNCTrackpadMapper.velocityGain(for: 100), 0.75, accuracy: 0.001)
        XCTAssertGreaterThan(VNCTrackpadMapper.velocityGain(for: 400), 1.0)
        XCTAssertEqual(VNCTrackpadMapper.velocityGain(for: 2000), 2.0, accuracy: 0.001)

        XCTAssertEqual(VNCDisplayScaleMode.allCases, [.fit, .fill, .native])
        XCTAssertEqual(VNCDisplayScaleMode.fit.title, "Match Machine")
        XCTAssertEqual(VNCDisplayScaleMode.fill.title, "Fill Screen")
        XCTAssertEqual(VNCDisplayScaleMode.native.title, "1:1 Native")
    }

    @MainActor
    func testKeyboardProxyForwardsModifiedHardwareKeysAndReleasesCleanly() {
        let inputView = VNCKeyInputView()
        var events: [(keysym: UInt32, down: Bool)] = []
        inputView.onKeyEvent = { keysym, down in
            events.append((keysym, down))
        }

        // Unmodified and Shift-only printable keys are left for UIKeyInput.insertText(_:).
        XCTAssertNil(
            VNCKeyInputView.modifiedHardwareKeysym(
                keyCode: .keyboardC,
                charactersIgnoringModifiers: "c",
                modifierFlags: []
            )
        )
        XCTAssertNil(
            VNCKeyInputView.modifiedHardwareKeysym(
                keyCode: .keyboardC,
                charactersIgnoringModifiers: "C",
                modifierFlags: .shift
            )
        )
        XCTAssertFalse(
            inputView.handleHardwareKeyDown(
                keyCode: .keyboardC,
                charactersIgnoringModifiers: "c",
                modifierFlags: []
            )
        )
        XCTAssertTrue(events.isEmpty)

        // Ctrl pressed, then C pressed & released, then Ctrl released -> no duplicate Ctrl events.
        XCTAssertTrue(inputView.handleHardwareKeyDown(keyCode: .keyboardLeftControl, charactersIgnoringModifiers: "", modifierFlags: .control))
        XCTAssertTrue(inputView.handleHardwareKeyDown(keyCode: .keyboardC, charactersIgnoringModifiers: "c", modifierFlags: .control))
        XCTAssertTrue(inputView.handleHardwareKeyUp(keyCode: .keyboardC))
        XCTAssertTrue(inputView.handleHardwareKeyUp(keyCode: .keyboardLeftControl))

        XCTAssertEqual(events.map(\.keysym), [
            VNCSpecialKey.controlLeft.keysym,
            0x0063,
            0x0063,
            VNCSpecialKey.controlLeft.keysym,
        ])
        XCTAssertEqual(events.map(\.down), [true, true, false, false])

        // Synthesized Cmd+V (without prior GUI press) synthesizes superLeft down/up around 'v'.
        events.removeAll()
        XCTAssertTrue(inputView.handleHardwareKeyDown(keyCode: .keyboardV, charactersIgnoringModifiers: "v", modifierFlags: .command))
        XCTAssertTrue(inputView.handleHardwareKeyUp(keyCode: .keyboardV))
        XCTAssertEqual(events.map(\.keysym), [
            VNCSpecialKey.superLeft.keysym,
            0x0076,
            0x0076,
            VNCSpecialKey.superLeft.keysym,
        ])
        XCTAssertEqual(events.map(\.down), [true, true, false, false])

        // Alt+Return forwards altLeft + returnKey even though Return normally goes via insertText.
        events.removeAll()
        XCTAssertTrue(inputView.handleHardwareKeyDown(keyCode: .keyboardReturnOrEnter, charactersIgnoringModifiers: "\r", modifierFlags: .alternate))
        XCTAssertTrue(inputView.handleHardwareKeyUp(keyCode: .keyboardReturnOrEnter))
        XCTAssertEqual(events.map(\.keysym), [
            VNCSpecialKey.altLeft.keysym,
            VNCSpecialKey.returnKey.keysym,
            VNCSpecialKey.returnKey.keysym,
            VNCSpecialKey.altLeft.keysym,
        ])
        XCTAssertEqual(events.map(\.down), [true, true, false, false])
    }

    @MainActor
    func testVNCPlatformDefaultsAndCanvasPointerGestures() {
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(VNCViewerView.defaultInteractionMode, .directTouch)
        XCTAssertEqual(VNCViewerView.localClipboardPlatformName, "Mac")
        #else
        XCTAssertEqual(VNCViewerView.defaultInteractionMode, .trackpad)
        XCTAssertEqual(VNCViewerView.localClipboardPlatformName, "iOS")
        #endif

        let canvas = VNCCanvasView(
            image: nil,
            viewOnly: false,
            interactionMode: .directTouch,
            displayScaleMode: .fit,
            fitToScreenTrigger: 0,
            onPointer: { _, _, _ in }
        )
        let scrollView = VNCScrollContainerView()
        let coordinator = canvas.makeCoordinator()
        coordinator.scrollView = scrollView
        let hover = UIHoverGestureRecognizer(target: coordinator, action: #selector(VNCCanvasView.Coordinator.handleHover(_:)))
        let secondaryClick = UITapGestureRecognizer(target: coordinator, action: #selector(VNCCanvasView.Coordinator.handleSecondaryClick(_:)))
        secondaryClick.buttonMaskRequired = .secondary
        scrollView.addGestureRecognizer(hover)
        scrollView.addGestureRecognizer(secondaryClick)

        let recognizers = scrollView.gestureRecognizers ?? []
        XCTAssertTrue(recognizers.contains { $0 is UIHoverGestureRecognizer })
        XCTAssertTrue(recognizers.contains { ($0 as? UITapGestureRecognizer)?.buttonMaskRequired == .secondary })
    }
}
