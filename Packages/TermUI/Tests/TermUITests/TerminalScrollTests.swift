import XCTest
import SwiftTerm
@testable import TermUI

private final class CapturingTerminalViewDelegate: TerminalViewDelegate {
    var sentPayloads: [[UInt8]] = []

    var sentStrings: [String] {
        sentPayloads.map { String(decoding: $0, as: UTF8.self) }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        sentPayloads.append(Array(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

final class TerminalScrollTests: XCTestCase {
    func testModeSelectionAllCombinations() {
        XCTAssertEqual(
            TerminalTouchScroll.mode(allowMouseReporting: true, mouseModeActive: true, isAlternateBuffer: true),
            .mouseWheel
        )
        XCTAssertEqual(
            TerminalTouchScroll.mode(allowMouseReporting: true, mouseModeActive: true, isAlternateBuffer: false),
            .mouseWheel
        )
        XCTAssertEqual(
            TerminalTouchScroll.mode(allowMouseReporting: false, mouseModeActive: true, isAlternateBuffer: true),
            .alternateArrows
        )
        XCTAssertEqual(
            TerminalTouchScroll.mode(allowMouseReporting: false, mouseModeActive: true, isAlternateBuffer: false),
            .nativeScrollback
        )
        XCTAssertEqual(
            TerminalTouchScroll.mode(allowMouseReporting: true, mouseModeActive: false, isAlternateBuffer: true),
            .alternateArrows
        )
        XCTAssertEqual(
            TerminalTouchScroll.mode(allowMouseReporting: true, mouseModeActive: false, isAlternateBuffer: false),
            .nativeScrollback
        )
        XCTAssertEqual(
            TerminalTouchScroll.mode(allowMouseReporting: false, mouseModeActive: false, isAlternateBuffer: true),
            .alternateArrows
        )
        XCTAssertEqual(
            TerminalTouchScroll.mode(allowMouseReporting: false, mouseModeActive: false, isAlternateBuffer: false),
            .nativeScrollback
        )
    }

    func testAccumulatorNaturalDirectionAndFractionalRemainder() {
        var acc = TerminalScrollAccumulator()

        // Finger drags down (+deltaY) -> scroll up toward older history (+steps)
        XCTAssertEqual(acc.consume(deltaY: 10, lineHeight: 20), 0)
        XCTAssertEqual(acc.remainder, 10, accuracy: 0.001)

        XCTAssertEqual(acc.consume(deltaY: 15, lineHeight: 20), 1)
        XCTAssertEqual(acc.remainder, 5, accuracy: 0.001)

        XCTAssertEqual(acc.consume(deltaY: 40, lineHeight: 20), 2)
        XCTAssertEqual(acc.remainder, 5, accuracy: 0.001)

        // Finger drags up (-deltaY) -> scroll down toward newer output (-steps)
        XCTAssertEqual(acc.consume(deltaY: -25, lineHeight: 20), -1)
        XCTAssertEqual(acc.remainder, 0, accuracy: 0.001)

        XCTAssertEqual(acc.consume(deltaY: -45, lineHeight: 20), -2)
        XCTAssertEqual(acc.remainder, -5, accuracy: 0.001)

        acc.reset()
        XCTAssertEqual(acc.remainder, 0, accuracy: 0.001)
    }

    func testAccumulatorMinimumLineHeightAndNonFiniteGuards() {
        var acc = TerminalScrollAccumulator()

        // lineHeight smaller than minimum (16) clamps to 16pt per line
        XCTAssertEqual(acc.consume(deltaY: 15, lineHeight: 8), 0)
        XCTAssertEqual(acc.consume(deltaY: 1, lineHeight: 8), 1)

        XCTAssertEqual(acc.consume(deltaY: .nan, lineHeight: 20), 0)
        XCTAssertEqual(acc.consume(deltaY: .infinity, lineHeight: 20), 0)
        XCTAssertEqual(acc.consume(deltaY: 20, lineHeight: .nan), 0)
    }

    func testFlickStepsBoundedAndSigned() {
        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: 0), 0)
        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: 400), 0)
        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: -400), 0)

        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: 450), 1)
        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: -450), -1)

        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: 800), 2)
        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: -800), -2)

        // Bounded at maxFlickSteps (5)
        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: 10_000), TerminalTouchScroll.maxFlickSteps)
        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: -10_000), -TerminalTouchScroll.maxFlickSteps)

        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: .nan), 0)
        XCTAssertEqual(TerminalTouchScroll.flickSteps(velocityY: .infinity), 0)
    }

    func testArrowKeyEncodingAndMouseWheelButtons() {
        XCTAssertEqual(TerminalTouchScroll.mouseWheelButton(scrollUp: true), 4)
        XCTAssertEqual(TerminalTouchScroll.mouseWheelButton(scrollUp: false), 5)

        XCTAssertEqual(
            String(decoding: TerminalTouchScroll.alternateArrowBytes(scrollUp: true, applicationCursor: false), as: UTF8.self),
            "\u{1B}[A"
        )
        XCTAssertEqual(
            String(decoding: TerminalTouchScroll.alternateArrowBytes(scrollUp: false, applicationCursor: false), as: UTF8.self),
            "\u{1B}[B"
        )
        XCTAssertEqual(
            String(decoding: TerminalTouchScroll.alternateArrowBytes(scrollUp: true, applicationCursor: true), as: UTF8.self),
            "\u{1B}OA"
        )
        XCTAssertEqual(
            String(decoding: TerminalTouchScroll.alternateArrowBytes(scrollUp: false, applicationCursor: true), as: UTF8.self),
            "\u{1B}OB"
        )
    }

    func testGridLocationClamping() {
        let normal = TerminalTouchScroll.gridLocation(
            point: CGPoint(x: 100, y: 120),
            bounds: CGSize(width: 400, height: 480),
            cols: 80,
            rows: 24
        )
        XCTAssertEqual(normal.col, 20)
        XCTAssertEqual(normal.row, 6)
        XCTAssertEqual(normal.pixelX, 100)
        XCTAssertEqual(normal.pixelY, 120)

        let negative = TerminalTouchScroll.gridLocation(
            point: CGPoint(x: -50, y: -20),
            bounds: CGSize(width: 400, height: 480),
            cols: 80,
            rows: 24
        )
        XCTAssertEqual(negative.col, 0)
        XCTAssertEqual(negative.row, 0)
        XCTAssertEqual(negative.pixelX, 0)
        XCTAssertEqual(negative.pixelY, 0)

        let overflow = TerminalTouchScroll.gridLocation(
            point: CGPoint(x: 999, y: 999),
            bounds: CGSize(width: 400, height: 480),
            cols: 80,
            rows: 24
        )
        XCTAssertEqual(overflow.col, 79)
        XCTAssertEqual(overflow.row, 23)
    }

    @MainActor
    func testHostTerminalViewSGRMouseWheelEndToEnd() {
        let view = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        view.layoutIfNeeded()
        let delegate = CapturingTerminalViewDelegate()
        view.terminalDelegate = delegate

        XCTAssertNotNil(view.scrollPanGesture)
        XCTAssertEqual(view.scrollPanGesture?.maximumNumberOfTouches, 1)
        XCTAssertEqual(view.scrollPanGesture?.allowedScrollTypesMask, .all)
        XCTAssertEqual(view.currentScrollMode(), .nativeScrollback)

        let initialGestureCount = view.gestureRecognizers?.count ?? 0

        // Enable X10/normal mouse tracking + SGR extended mouse reporting (used by Claude Code, Codex, tmux mouse on)
        view.feed(text: "\u{1B}[?1000h\u{1B}[?1006h")

        let terminal = view.getTerminal()
        XCTAssertNotEqual(terminal.mouseMode, .off)
        XCTAssertEqual(view.currentScrollMode(), .mouseWheel)
        // Overriding mouseModeChanged must prevent SwiftTerm from adding panMouseGesture
        XCTAssertEqual(view.gestureRecognizers?.count ?? 0, initialGestureCount)

        delegate.sentPayloads.removeAll()
        view.emitScrollSteps(1)
        view.emitScrollSteps(-2)

        XCTAssertEqual(delegate.sentStrings.count, 3)
        XCTAssertTrue(delegate.sentStrings[0].hasPrefix("\u{1B}[<64;"), "Expected wheel up SGR, got: \(delegate.sentStrings[0])")
        XCTAssertTrue(delegate.sentStrings[0].hasSuffix("M"))
        XCTAssertTrue(delegate.sentStrings[1].hasPrefix("\u{1B}[<65;"), "Expected wheel down SGR, got: \(delegate.sentStrings[1])")
        XCTAssertTrue(delegate.sentStrings[1].hasSuffix("M"))
        XCTAssertTrue(delegate.sentStrings[2].hasPrefix("\u{1B}[<65;"), "Expected second wheel down SGR, got: \(delegate.sentStrings[2])")
    }

    @MainActor
    func testHostTerminalViewAlternateBufferArrowFallbackEndToEnd() {
        let view = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        view.layoutIfNeeded()
        let delegate = CapturingTerminalViewDelegate()
        view.terminalDelegate = delegate

        // Enter alternate screen buffer without enabling mouse reporting
        view.feed(text: "\u{1B}[?1049h")
        XCTAssertTrue(view.getTerminal().isCurrentBufferAlternate)
        XCTAssertEqual(view.getTerminal().mouseMode, .off)
        XCTAssertEqual(view.currentScrollMode(), .alternateArrows)

        delegate.sentPayloads.removeAll()
        view.emitScrollSteps(1)
        view.emitScrollSteps(-1)
        XCTAssertEqual(delegate.sentStrings, ["\u{1B}[A", "\u{1B}[B"])

        // Enable DECCKM (application cursor keys)
        view.feed(text: "\u{1B}[?1h")
        XCTAssertTrue(view.getTerminal().applicationCursor)

        delegate.sentPayloads.removeAll()
        view.emitScrollSteps(1)
        view.emitScrollSteps(-1)
        XCTAssertEqual(delegate.sentStrings, ["\u{1B}OA", "\u{1B}OB"])

        // Leave alternate screen buffer -> back to native scrollback (no synthetic bytes emitted)
        view.feed(text: "\u{1B}[?1049l")
        XCTAssertFalse(view.getTerminal().isCurrentBufferAlternate)
        XCTAssertEqual(view.currentScrollMode(), .nativeScrollback)

        delegate.sentPayloads.removeAll()
        view.emitScrollSteps(2)
        XCTAssertTrue(delegate.sentStrings.isEmpty)
    }
}
