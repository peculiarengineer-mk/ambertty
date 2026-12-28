import XCTest
import UIKit
import SwiftTerm
@testable import TermUI

private final class CapturingDeleteDelegate: TerminalViewDelegate {
    var sentPayloads: [[UInt8]] = []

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

@MainActor
final class TerminalDeleteRepeatTests: XCTestCase {
    private func makeHostView() -> (HostTerminalView, CapturingDeleteDelegate) {
        let view = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let delegate = CapturingDeleteDelegate()
        view.terminalDelegate = delegate
        return (view, delegate)
    }

    func testHasTextRemainsTrueOnEmptyBufferAndDoesNotMutateSuperclass() {
        let (hostView, _) = makeHostView()
        let keyInput: any UIKeyInput = hostView

        XCTAssertTrue(keyInput.hasText, "UIKeyInput.hasText must return true on empty buffer so iOS auto-repeats Backspace")
        XCTAssertEqual(hostView.value(forKey: "hasText") as? Bool, true)

        // Ensure the override is scoped strictly to HostTerminalView and does not mutate TerminalView.
        let baseView = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let baseKeyInput: any UIKeyInput = baseView
        XCTAssertFalse(baseKeyInput.hasText)
    }

    func testRepeatedDeleteBackwardOnEmptyBufferSendsDEL() {
        let (hostView, delegate) = makeHostView()
        let keyInput: any UIKeyInput = hostView

        for _ in 0..<5 {
            XCTAssertTrue(keyInput.hasText)
            hostView.deleteBackward()
        }

        XCTAssertEqual(delegate.sentPayloads, Array(repeating: [0x7f], count: 5))
        XCTAssertTrue(keyInput.hasText)
    }

    func testRepeatedDeleteBackwardRespectsBackspaceSendsControlH() {
        let (hostView, delegate) = makeHostView()
        hostView.backspaceSendsControlH = true

        for _ in 0..<3 {
            hostView.deleteBackward()
        }

        XCTAssertEqual(delegate.sentPayloads, Array(repeating: [0x08], count: 3))
        XCTAssertTrue((hostView as any UIKeyInput).hasText)
    }

    func testHasTextRemainsTrueAfterReturnAndBackspacingPastTypedText() {
        let (hostView, delegate) = makeHostView()
        let keyInput: any UIKeyInput = hostView

        hostView.insertText("ab")
        hostView.insertText("\n")
        XCTAssertTrue(keyInput.hasText, "hasText must stay true after Return resets SwiftTerm's input buffer")

        delegate.sentPayloads.removeAll()
        hostView.insertText("xy")
        delegate.sentPayloads.removeAll()

        // Delete past the 2 typed characters (e.g. deleting recalled history or pasted text).
        for _ in 0..<4 {
            XCTAssertTrue(keyInput.hasText)
            hostView.deleteBackward()
        }

        XCTAssertEqual(delegate.sentPayloads, Array(repeating: [0x7f], count: 4))
        XCTAssertTrue(keyInput.hasText)
    }

    func testMarkedTextCompositionAndBackspaceStillWork() {
        let (hostView, delegate) = makeHostView()

        hostView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertNotNil(hostView.markedTextRange)
        XCTAssertTrue((hostView as any UIKeyInput).hasText)

        hostView.deleteBackward()
        XCTAssertNil(hostView.markedTextRange)
        XCTAssertEqual(delegate.sentPayloads, [[0x7f], [0x7f]])
        XCTAssertTrue((hostView as any UIKeyInput).hasText)
    }
}
