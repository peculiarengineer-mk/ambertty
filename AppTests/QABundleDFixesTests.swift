import TermUI
import UIKit
import XCTest
@testable import TermApp

final class QABundleDFixesTests: XCTestCase {
    func testTerminalInlineModalStateCombinesFlagsIndependently() {
        var state = TerminalInlineModalState()
        XCTAssertFalse(state.hasInlineModalPresented)

        state.hasTerminalModalPresented = true
        XCTAssertTrue(state.hasInlineModalPresented)

        // Closing AI controls modal must NOT clear an open terminal modal.
        state.hasAIControlsModalPresented = false
        XCTAssertTrue(state.hasInlineModalPresented)

        // Opening both and closing terminal modal keeps inline modal active for AI controls.
        state.hasAIControlsModalPresented = true
        state.hasTerminalModalPresented = false
        XCTAssertTrue(state.hasInlineModalPresented)

        // Closing both clears inline modal state.
        state.hasAIControlsModalPresented = false
        XCTAssertFalse(state.hasInlineModalPresented)
    }

    @MainActor
    func testTerminalKeyCommandsRespectTabCountAndQuickSwitcherShortcut() {
        // Single terminal tab: Cmd+1...9 must not be claimed so top-level app tab shortcuts are not swallowed.
        let singleTabCommands = TerminalPane.terminalKeyCommands(tabCount: 1)
        let singleDigitInputs = singleTabCommands
            .filter { $0.modifierFlags == .command }
            .compactMap(\.input)
            .compactMap(Int.init)
        XCTAssertTrue(singleDigitInputs.isEmpty)

        // Cmd+K is Quick Switcher, Cmd+Shift+K is Clear, Cmd+F is Find.
        XCTAssertTrue(singleTabCommands.contains { $0.input == "k" && $0.modifierFlags == .command })
        XCTAssertTrue(singleTabCommands.contains { $0.input == "k" && $0.modifierFlags == [.command, .shift] })
        XCTAssertTrue(singleTabCommands.contains { $0.input == "f" && $0.modifierFlags == .command })

        // Multiple terminal tabs: only valid 1...tabCount shortcuts are registered.
        let threeTabCommands = TerminalPane.terminalKeyCommands(tabCount: 3)
        let threeDigitInputs = threeTabCommands
            .filter { $0.modifierFlags == .command }
            .compactMap(\.input)
            .compactMap(Int.init)
            .sorted()
        XCTAssertEqual(threeDigitInputs, [1, 2, 3])
    }

    func testCalmDockEncodeBytesAppliesCtrlAndAlt() {
        XCTAssertEqual(CalmTerminalFloatingDock.encodeDockBytes(Array("c".utf8), ctrl: true, alt: false), [0x03])
        XCTAssertEqual(CalmTerminalFloatingDock.encodeDockBytes(Array("c".utf8), ctrl: true, alt: true), [0x1B, 0x03])
        XCTAssertEqual(CalmTerminalFloatingDock.encodeDockBytes(KeyEncoder.escape, ctrl: false, alt: false), [0x1B])
        XCTAssertEqual(CalmTerminalFloatingDock.encodeDockBytes(KeyEncoder.tab, ctrl: false, alt: true), [0x1B, 0x09])
        XCTAssertEqual(CalmTerminalFloatingDock.encodeDockBytes([0x0D], ctrl: false, alt: true), [0x1B, 0x0D])
    }
}
