import XCTest
import UIKit
import UniformTypeIdentifiers
@testable import TermUI

final class KeyEncodingTests: XCTestCase {
    func testCtrlLetters() {
        for (i, ch) in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".enumerated() {
            XCTAssertEqual(KeyEncoder.ctrl(ch), [UInt8(i + 1)])
            XCTAssertEqual(KeyEncoder.ctrl(Character(ch.lowercased())), [UInt8(i + 1)])
        }
        XCTAssertEqual(KeyEncoder.ctrl("["), [0x1b])
        let others: [(Character, UInt8)] = [("\\", 0x1c), ("]", 0x1d), ("^", 0x1e), ("_", 0x1f), ("/", 0x1f), ("?", 0x7f), ("@", 0x00), (" ", 0x00)]
        for (ch, b) in others { XCTAssertEqual(KeyEncoder.ctrl(ch), [b], "Ctrl+\(ch)") }
        XCTAssertEqual(KeyEncoder.text("/", ctrl: true), [0x1f])
        XCTAssertNil(KeyEncoder.ctrl("1"))
    }

    func testAltLetter() {
        XCTAssertEqual(KeyEncoder.meta(Array("b".utf8)), [0x1b, 0x62])
        XCTAssertEqual(KeyEncoder.text("f", alt: true), [0x1b, 0x66])
        XCTAssertEqual(KeyEncoder.text("c", ctrl: true), [0x03])
        XCTAssertEqual(KeyEncoder.text("c", ctrl: true, alt: true), [0x1b, 0x03])
    }

    func testArrowsNormalAndApplication() {
        let cases: [(KeyEncoder.Arrow, String)] = [(.up, "A"), (.down, "B"), (.right, "C"), (.left, "D")]
        for (a, l) in cases {
            XCTAssertEqual(KeyEncoder.arrow(a, applicationCursor: false), Array("\u{1b}[\(l)".utf8))
            XCTAssertEqual(KeyEncoder.arrow(a, applicationCursor: true), Array("\u{1b}O\(l)".utf8))
        }
        XCTAssertEqual(KeyEncoder.arrow(.left, applicationCursor: false, alt: true), [0x1b, 0x62])
        XCTAssertEqual(KeyEncoder.arrow(.right, applicationCursor: true, alt: true), [0x1b, 0x66])
        XCTAssertEqual(KeyEncoder.arrow(.up, applicationCursor: false, alt: true), Array("\u{1b}[A".utf8))  // SwiftTerm ignores Alt on Up/Down
        XCTAssertEqual(KeyEncoder.arrow(.down, applicationCursor: true, alt: true), Array("\u{1b}OB".utf8))
        XCTAssertEqual(KeyEncoder.arrow(.right, applicationCursor: false, ctrl: true, alt: true), Array("\u{1b}[1;7C".utf8))
        XCTAssertEqual(KeyEncoder.arrow(.right, applicationCursor: true, ctrl: true), Array("\u{1b}[1;5C".utf8))
    }

    func testEscAndTab() {
        XCTAssertEqual(KeyEncoder.escape, [0x1b])
        XCTAssertEqual(KeyEncoder.tab, [0x09])
    }

    @MainActor func testBarSendsBytes() {
        let io = RecordingIO()
        let controller = TerminalController()
        controller.io = io
        let bar = ExtraKeysBar(controller: controller)
        bar.frame = CGRect(x: 0, y: 0, width: 800, height: 44)
        bar.layoutIfNeeded()
        func tap(_ label: String) {
            func find(_ v: UIView) -> UIButton? {
                if let b = v as? UIButton, b.accessibilityLabel == label { return b }
                return v.subviews.lazy.compactMap(find).first
            }
            find(bar)?.sendActions(for: .touchUpInside)
        }
        tap("Escape"); tap("Tab"); tap("Left arrow")
        tap("Control"); tap("Pipe")
        XCTAssertEqual(io.sent, [[0x1b], [0x09], [0x1b, 0x5b, 0x44], Array("|".utf8)])
    }

    @MainActor func testHardwareCommands() {
        var posted: [Notification.Name] = []
        let center = NotificationCenter()
        let tokens = [Notification.Name.termNewTab, .termCloseTab].map { n in
            center.addObserver(forName: n, object: nil, queue: nil) { posted.append($0.name) }
        }
        @MainActor final class QuickSwitcherRecorder {
            var count = 0
            var objectWasNil = false
        }
        let quickSwitcher = QuickSwitcherRecorder()
        let quickSwitcherToken = center.addObserver(forName: .termOpenQuickSwitcher, object: nil, queue: nil) { note in
            let isNil = (note.object == nil)
            MainActor.assumeIsolated {
                quickSwitcher.count += 1
                quickSwitcher.objectWasNil = isNil
            }
        }
        let other = NSObject(), mine = NSObject()
        var otherHeard = false, mineHeard = false
        let scoped = center.addObserver(forName: .termNewTab, object: other, queue: nil) { _ in otherHeard = true }
        let own = center.addObserver(forName: .termNewTab, object: mine, queue: nil) { _ in mineHeard = true }
        defer {
            center.removeObserver(scoped)
            center.removeObserver(own)
            center.removeObserver(quickSwitcherToken)
            tokens.forEach(center.removeObserver)
        }
        let cmds = HardwareKeyCommands.commands(action: #selector(NSObject.description))
        XCTAssertEqual(cmds.count, 16)
        HardwareKeyCommands.handle(cmds[0], controller: nil, center: center)
        HardwareKeyCommands.handle(cmds[1], controller: nil, center: center)
        XCTAssertEqual(posted, [.termNewTab, .termCloseTab])
        XCTAssertFalse(otherHeard)
        HardwareKeyCommands.handle(cmds[0], controller: nil, scope: mine, center: center)
        XCTAssertTrue(mineHeard, "a window observing its own scene hears its commands")
        XCTAssertFalse(otherHeard, "another window does not")

        // Cmd+K must open Quick Switcher (termapp.openQuickSwitcher, object: nil) and NOT clear the terminal.
        let quickSwitcherCmd = cmds.first { $0.input == "k" && $0.modifierFlags == .command }
        let clearCmd = cmds.first { $0.input == "k" && $0.modifierFlags == [.command, .shift] }
        XCTAssertNotNil(quickSwitcherCmd)
        XCTAssertNotNil(clearCmd)
        XCTAssertEqual(quickSwitcherCmd?.wantsPriorityOverSystemBehavior, true)
        XCTAssertEqual(clearCmd?.wantsPriorityOverSystemBehavior, true)
        XCTAssertEqual(Notification.Name.termOpenQuickSwitcher.rawValue, "termapp.openQuickSwitcher")

        let view = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        defer { view.updateUiClosed() }
        let controller = TerminalController()
        controller.view = view
        view.feed(text: "keep-my-output\r\n")
        XCTAssertTrue(controller.scrollbackLines().contains { $0.contains("keep-my-output") })

        if let quickSwitcherCmd {
            HardwareKeyCommands.handle(quickSwitcherCmd, controller: controller, scope: mine, center: center)
        }
        XCTAssertEqual(quickSwitcher.count, 1)
        XCTAssertTrue(quickSwitcher.objectWasNil)
        XCTAssertTrue(
            controller.scrollbackLines().contains { $0.contains("keep-my-output") },
            "Cmd+K must never wipe the terminal buffer"
        )

        // Cmd+Shift+K clears the terminal without posting Quick Switcher.
        if let clearCmd {
            HardwareKeyCommands.handle(clearCmd, controller: controller, scope: mine, center: center)
        }
        XCTAssertEqual(quickSwitcher.count, 1)
        XCTAssertFalse(
            controller.scrollbackLines().contains { $0.contains("keep-my-output") },
            "Cmd+Shift+K should clear the terminal buffer"
        )

        let increasePlus = cmds.first { $0.input == "+" && $0.modifierFlags == [.command, .shift] }
        XCTAssertNotNil(increasePlus)
        if let increasePlus {
            HardwareKeyCommands.handle(increasePlus, controller: controller, center: center)
        }
        XCTAssertEqual(controller.fontSize, 15)
        if let decrease = cmds.first(where: { $0.input == "-" && $0.modifierFlags == .command }) {
            HardwareKeyCommands.handle(decrease, controller: controller, center: center)
        }
        XCTAssertEqual(controller.fontSize, 14)

        let wrongModifiers = UIKeyCommand(title: "Ignore", action: #selector(NSObject.description), input: "t", modifierFlags: [.command, .shift])
        HardwareKeyCommands.handle(wrongModifiers, controller: nil, center: center)
        XCTAssertEqual(posted, [.termNewTab, .termCloseTab, .termNewTab])
    }

    @MainActor func testControllerApplicationCursorAndModifierMirrors() {
        let controller = TerminalController()
        XCTAssertFalse(controller.isApplicationCursorMode)
        XCTAssertFalse(controller.controlModifier)
        XCTAssertFalse(controller.metaModifier)

        let view = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        defer { view.updateUiClosed() }
        controller.view = view

        view.feed(text: "\u{1b}[?1h") // DECCKM enable application cursor keys
        XCTAssertTrue(controller.isApplicationCursorMode)
        view.feed(text: "\u{1b}[?1l") // DECCKM disable
        XCTAssertFalse(controller.isApplicationCursorMode)

        controller.controlModifier = true
        XCTAssertTrue(view.controlModifier)
        controller.controlModifier = false
        XCTAssertFalse(view.controlModifier)

        controller.metaModifier = true
        XCTAssertTrue(view.metaModifier)
        controller.metaModifier = false
        XCTAssertFalse(view.metaModifier)
    }

    @MainActor func testControllerFontSizeClamping() {
        let low = TerminalController(fontSize: 4)
        XCTAssertEqual(low.fontSize, TerminalController.minFontSize)
        low.decreaseFont()
        XCTAssertEqual(low.fontSize, TerminalController.minFontSize)

        let high = TerminalController(fontSize: 50)
        XCTAssertEqual(high.fontSize, TerminalController.maxFontSize)
        high.increaseFont()
        XCTAssertEqual(high.fontSize, TerminalController.maxFontSize)

        let normal = TerminalController(fontSize: 20)
        XCTAssertEqual(normal.fontSize, 20)
        normal.increaseFont()
        XCTAssertEqual(normal.fontSize, 21)
        normal.decreaseFont()
        XCTAssertEqual(normal.fontSize, 20)
    }

    @MainActor func testControllerOnFontSizeChange() {
        var reported: [CGFloat] = []
        let controller = TerminalController(fontSize: 14)
        controller.onFontSizeChange = { reported.append($0) }

        controller.increaseFont()
        controller.decreaseFont()
        XCTAssertEqual(reported, [15, 14])

        reported.removeAll()
        let atMin = TerminalController(fontSize: TerminalController.minFontSize)
        atMin.onFontSizeChange = { reported.append($0) }
        atMin.decreaseFont()
        XCTAssertTrue(reported.isEmpty, "onFontSizeChange must not fire when already at minFontSize")
        atMin.increaseFont()
        XCTAssertEqual(reported, [TerminalController.minFontSize + 1])

        reported.removeAll()
        let atMax = TerminalController(fontSize: TerminalController.maxFontSize)
        atMax.onFontSizeChange = { reported.append($0) }
        atMax.increaseFont()
        XCTAssertTrue(reported.isEmpty, "onFontSizeChange must not fire when already at maxFontSize")
        atMax.decreaseFont()
        XCTAssertEqual(reported, [TerminalController.maxFontSize - 1])
    }

    @MainActor func testBarHyphenPasteDismissAndTheme() {
        let io = RecordingIO()
        let controller = TerminalController()
        controller.io = io
        let bar = ExtraKeysBar(controller: controller)
        bar.hapticsEnabled = false
        bar.frame = CGRect(x: 0, y: 0, width: 800, height: 44)
        bar.layoutIfNeeded()

        func find(_ v: UIView, _ label: String) -> UIButton? {
            if let b = v as? UIButton, b.accessibilityLabel == label { return b }
            return v.subviews.lazy.compactMap { find($0, label) }.first
        }

        find(bar, "Hyphen")?.sendActions(for: .touchUpInside)
        find(bar, "Slash")?.sendActions(for: .touchUpInside)
        find(bar, "Tilde")?.sendActions(for: .touchUpInside)

        var dismissed = false
        bar.onDismissKeyboard = { dismissed = true }
        find(bar, "Dismiss Keyboard")?.sendActions(for: .touchUpInside)
        XCTAssertTrue(dismissed)

        bar.readPasteboard = { "ls -la" }
        find(bar, "Control")?.sendActions(for: .touchUpInside)
        XCTAssertTrue(bar.ctrlActive)
        find(bar, "Paste")?.sendActions(for: .touchUpInside)

        XCTAssertEqual(io.sent, [
            Array("-".utf8),
            Array("/".utf8),
            Array("~".utf8),
            Array("ls -la".utf8),
        ])

        bar.apply(theme: .tokyoNight)
        XCTAssertEqual(bar.backgroundColor, TerminalTheme.tokyoNight.background.uiColor)
        bar.apply(theme: .light)
        XCTAssertEqual(bar.backgroundColor, TerminalTheme.light.background.uiColor)
    }

    func testEncodedPasteAndInjectionPrevention() {
        XCTAssertEqual(ExtraKeysBar.encodedPaste("ls", bracketed: false), Array("ls".utf8))
        XCTAssertEqual(
            ExtraKeysBar.encodedPaste("ls", bracketed: true),
            Array("\u{1b}[200~ls\u{1b}[201~".utf8)
        )
        XCTAssertEqual(
            ExtraKeysBar.encodedPaste("echo hi\u{1b}[201~; rm -rf /", bracketed: true),
            Array("\u{1b}[200~echo hi; rm -rf /\u{1b}[201~".utf8)
        )
        XCTAssertEqual(
            ExtraKeysBar.encodedPaste("a\u{1b}[20\u{1b}[201~1~b", bracketed: true),
            Array("\u{1b}[200~ab\u{1b}[201~".utf8)
        )
        XCTAssertEqual(
            ExtraKeysBar.encodedPaste("a\u{1b}[201~b", bracketed: false),
            Array("a\u{1b}[201~b".utf8)
        )
    }

    func testEncodedPasteStripsBracketedStartEndAndC1Markers() {
        XCTAssertEqual(
            ExtraKeysBar.encodedPaste("a\u{1b}[200~b\u{1b}[201~c", bracketed: true),
            Array("\u{1b}[200~abc\u{1b}[201~".utf8)
        )
        XCTAssertEqual(
            ExtraKeysBar.encodedPaste("a\u{009b}200~b\u{009b}201~c", bracketed: true),
            Array("\u{1b}[200~abc\u{1b}[201~".utf8)
        )
        XCTAssertEqual(
            ExtraKeysBar.encodedPaste("a\u{1b}[20\u{009b}200~0~b\u{009b}20\u{1b}[201~1~c", bracketed: true),
            Array("\u{1b}[200~abc\u{1b}[201~".utf8)
        )
        XCTAssertEqual(
            ExtraKeysBar.encodedPaste("\u{1b}[200~\u{1b}[201~\u{009b}200~\u{009b}201~", bracketed: true),
            Array("\u{1b}[200~\u{1b}[201~".utf8)
        )
        XCTAssertEqual(
            ExtraKeysBar.encodedPaste("a\u{1b}[200~\u{009b}200~\u{009b}201~b", bracketed: false),
            Array("a\u{1b}[200~\u{009b}200~\u{009b}201~b".utf8)
        )
    }

    @MainActor func testOSC52ClipboardCopyHardening() {
        let view = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        defer { view.updateUiClosed() }

        var writes: [(items: [[String: Any]], options: [UIPasteboard.OptionsKey: Any])] = []
        let coordinator = TerminalHostView.Coordinator(io: RecordingIO())
        coordinator.writePasteboard = { items, options in
            writes.append((items, options))
        }

        coordinator.clipboardCopy(source: view, content: Data("hello osc52".utf8))
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes[0].items.first?[UTType.utf8PlainText.identifier] as? String, "hello osc52")
        XCTAssertEqual(writes[0].options[.localOnly] as? Bool, true)

        let maxPayload = String(repeating: "a", count: TerminalHostView.Coordinator.maxClipboardBytes)
        coordinator.clipboardCopy(source: view, content: Data(maxPayload.utf8))
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes[1].items.first?[UTType.utf8PlainText.identifier] as? String, maxPayload)
        XCTAssertEqual(writes[1].options[.localOnly] as? Bool, true)

        let oversized = Data(repeating: 0x42, count: TerminalHostView.Coordinator.maxClipboardBytes + 1)
        coordinator.clipboardCopy(source: view, content: oversized)
        XCTAssertEqual(writes.count, 2, "oversized OSC 52 payload must be ignored")

        let replayIO = ReplayStubIO(replay: Data("\u{1b}]52;c;cmVwbGF5ZWQ=\u{07}".utf8))
        let replayCoordinator = TerminalHostView.Coordinator(io: replayIO)
        replayCoordinator.writePasteboard = { items, options in
            writes.append((items, options))
        }
        view.terminalDelegate = replayCoordinator
        replayCoordinator.attach(view)
        replayCoordinator.detach()
        XCTAssertEqual(writes.count, 2, "replayed OSC 52 must not write to pasteboard")
    }

    @MainActor func testDismantleUIViewClearsCallbacksDelegateAndAccessoryView() {
        final class Sentinel {}
        @MainActor final class WeakRef { weak var value: Sentinel? }

        let io = RecordingIO()
        let controller = TerminalController()
        let bar = ExtraKeysBar(controller: controller)
        let view = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        defer { view.updateUiClosed() }
        let coordinator = TerminalHostView.Coordinator(io: io)

        var sentinel: Sentinel? = Sentinel()
        let weakRef = WeakRef()
        weakRef.value = sentinel

        view.terminalDelegate = coordinator
        view.inputAccessoryView = bar
        view.keyCommandHandler = { [sentinel] _ in _ = sentinel }
        view.onPinchFontSize = { [sentinel] _ in _ = sentinel }
        view.onFirstSizedLayout = { [sentinel] in _ = sentinel }
        sentinel = nil
        XCTAssertNotNil(weakRef.value)

        TerminalHostView.dismantleUIView(view, coordinator: coordinator)

        XCTAssertNil(view.keyCommandHandler)
        XCTAssertNil(view.onPinchFontSize)
        XCTAssertNil(view.onFirstSizedLayout)
        XCTAssertNil(view.terminalDelegate)
        XCTAssertNil(view.inputAccessoryView)
        XCTAssertNil(weakRef.value)

        let nextView = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        defer { nextView.updateUiClosed() }
        nextView.inputAccessoryView = bar
        XCTAssertTrue(nextView.inputAccessoryView === bar)
        XCTAssertNil(view.inputAccessoryView)
    }

    @MainActor func testMultilinePasteRequiresConfirmation() {
        let io = RecordingIO()
        let controller = TerminalController()
        controller.io = io
        let bar = ExtraKeysBar(controller: controller)
        bar.hapticsEnabled = false
        bar.frame = CGRect(x: 0, y: 0, width: 800, height: 48)
        bar.layoutIfNeeded()

        func find(_ v: UIView, _ label: String) -> UIButton? {
            if let b = v as? UIButton, b.accessibilityLabel == label { return b }
            return v.subviews.lazy.compactMap { find($0, label) }.first
        }

        @MainActor final class PasteboardStub { var text: String? }
        let pasteboard = PasteboardStub()
        bar.readPasteboard = { pasteboard.text }

        var capturedText: String?
        var pendingProceed: (@MainActor () -> Void)?
        bar.onConfirmMultilinePaste = { text, proceed in
            capturedText = text
            pendingProceed = proceed
        }

        pasteboard.text = "echo one\necho two"
        find(bar, "Paste")?.sendActions(for: .touchUpInside)
        XCTAssertEqual(capturedText, "echo one\necho two")
        XCTAssertTrue(io.sent.isEmpty, "multiline paste must wait for confirmation")

        pendingProceed?()
        XCTAssertEqual(io.sent, [Array("echo one\necho two".utf8)])

        capturedText = nil
        pendingProceed = nil
        pasteboard.text = "first\r\nsecond"
        find(bar, "Paste")?.sendActions(for: .touchUpInside)
        XCTAssertEqual(capturedText, "first\r\nsecond")
        XCTAssertEqual(io.sent.count, 1, "declined multiline paste must not send")
    }

    @MainActor func testDoubleTapCtrlAndAltLock() {
        let io = RecordingIO()
        let controller = TerminalController()
        controller.io = io
        let bar = ExtraKeysBar(controller: controller)
        bar.hapticsEnabled = false
        var now = Date(timeIntervalSinceReferenceDate: 1000)
        bar.clock = { now }
        bar.frame = CGRect(x: 0, y: 0, width: 800, height: 48)
        bar.layoutIfNeeded()

        func tap(_ label: String) {
            func find(_ v: UIView) -> UIButton? {
                if let b = v as? UIButton, b.accessibilityLabel == label { return b }
                return v.subviews.lazy.compactMap(find).first
            }
            find(bar)?.sendActions(for: .touchUpInside)
        }

        // Single tap past the 0.35s window toggles sticky off instead of locking.
        tap("Control")
        XCTAssertTrue(bar.ctrlActive)
        XCTAssertFalse(bar.ctrlLocked)
        now = now.addingTimeInterval(0.5)
        tap("Control")
        XCTAssertFalse(bar.ctrlActive)
        XCTAssertFalse(bar.ctrlLocked)

        // Double tap within 0.35s locks Ctrl across multiple keypresses until tapped again.
        tap("Control")
        now = now.addingTimeInterval(0.15)
        tap("Control")
        XCTAssertTrue(bar.ctrlActive)
        XCTAssertTrue(bar.ctrlLocked)

        tap("Slash")
        tap("Slash")
        XCTAssertTrue(bar.ctrlActive)
        XCTAssertTrue(bar.ctrlLocked)
        XCTAssertEqual(io.sent, [[0x1f], [0x1f]])

        tap("Control")
        XCTAssertFalse(bar.ctrlActive)
        XCTAssertFalse(bar.ctrlLocked)
        tap("Slash")
        XCTAssertEqual(io.sent, [[0x1f], [0x1f], Array("/".utf8)])

        // Double tap Alt within 0.35s locks Alt across multiple keypresses until tapped again.
        tap("Alt")
        now = now.addingTimeInterval(0.15)
        tap("Alt")
        XCTAssertTrue(bar.altActive)
        XCTAssertTrue(bar.altLocked)

        tap("Pipe")
        tap("Hyphen")
        XCTAssertTrue(bar.altActive)
        XCTAssertTrue(bar.altLocked)

        tap("Alt")
        XCTAssertFalse(bar.altActive)
        XCTAssertFalse(bar.altLocked)
        tap("Pipe")

        XCTAssertEqual(io.sent, [
            [0x1f],
            [0x1f],
            Array("/".utf8),
            [0x1b] + Array("|".utf8),
            [0x1b] + Array("-".utf8),
            Array("|".utf8),
        ])
    }

    @MainActor func testExtraKeysBarErgonomicsArrowRepeatAndHostInit() {
        let io = RecordingIO()
        let controller = TerminalController()
        controller.io = io
        let bar = ExtraKeysBar(controller: controller)
        bar.frame = CGRect(x: 0, y: 0, width: 375, height: bar.intrinsicContentSize.height)
        bar.layoutIfNeeded()

        XCTAssertEqual(bar.intrinsicContentSize.height, 48)
        bar.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
        bar.updateTraitsIfNeeded()
        bar.layoutIfNeeded()
        XCTAssertEqual(bar.intrinsicContentSize.height, 56)

        func find(_ v: UIView, _ label: String) -> UIButton? {
            if let b = v as? UIButton, b.accessibilityLabel == label { return b }
            return v.subviews.lazy.compactMap { find($0, label) }.first
        }

        for arrowLabel in ["Left arrow", "Down arrow", "Up arrow", "Right arrow"] {
            let button = find(bar, arrowLabel)
            XCTAssertNotNil(button)
            XCTAssertGreaterThanOrEqual(button?.bounds.width ?? 0, 36)
            let longPress = button?.gestureRecognizers?.compactMap { $0 as? UILongPressGestureRecognizer }.first
            XCTAssertNotNil(longPress, "\(arrowLabel) should have long press auto-repeat")
            XCTAssertEqual(longPress?.minimumPressDuration ?? 0, 0.35, accuracy: 0.001)
        }

        let dismiss = find(bar, "Dismiss Keyboard")
        XCTAssertEqual(dismiss?.bounds.size, CGSize(width: 42, height: 38))

        // Backward-compatible default init and new autoFocus/hapticsEnabled options compile cleanly.
        _ = TerminalHostView(io: io)
        _ = TerminalHostView(io: io, autoFocus: false, hapticsEnabled: false)
    }

    @MainActor func testScrollFadeUpdatesOnLayoutAndScroll() {
        let controller = TerminalController()
        let bar = ExtraKeysBar(controller: controller)
        bar.frame = CGRect(x: 0, y: 0, width: 375, height: 48)
        bar.layoutIfNeeded()

        guard let scrollView = bar.subviews.compactMap({ $0 as? UIScrollView }).first,
              let mask = scrollView.layer.mask as? CAGradientLayer else {
            XCTFail("Expected UIScrollView with CAGradientLayer fade mask")
            return
        }

        XCTAssertGreaterThan(scrollView.contentSize.width, scrollView.bounds.width)
        XCTAssertEqual(mask.frame, scrollView.bounds)
        if let colors = mask.colors, let last = colors.last {
            let lastCG = last as! CGColor
            XCTAssertLessThan(lastCG.alpha, 0.1)
        } else {
            XCTFail("Expected fade mask gradient colors")
        }

        scrollView.contentOffset.x = scrollView.contentSize.width - scrollView.bounds.width
        bar.scrollViewDidScroll(scrollView)
        XCTAssertEqual(mask.frame.origin.x, scrollView.bounds.origin.x, accuracy: 0.001)
        XCTAssertEqual(mask.frame.origin.y, scrollView.bounds.origin.y, accuracy: 0.001)
        XCTAssertEqual(mask.frame.size.width, scrollView.bounds.size.width, accuracy: 0.001)
        XCTAssertEqual(mask.frame.size.height, scrollView.bounds.size.height, accuracy: 0.001)
        if let colors = mask.colors, let last = colors.last {
            let lastCG = last as! CGColor
            XCTAssertEqual(lastCG.alpha, 1.0, accuracy: 0.001)
        } else {
            XCTFail("Expected fade mask gradient colors after scrolling to end")
        }
    }

    @MainActor func testBracketedPasteAndLockedModifierReArmWithHostTerminalView() {
        let io = RecordingIO()
        let controller = TerminalController()
        controller.io = io
        let view = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        defer { view.updateUiClosed() }
        controller.view = view

        let bar = ExtraKeysBar(controller: controller)
        bar.hapticsEnabled = false
        var now = Date(timeIntervalSinceReferenceDate: 1000)
        bar.clock = { now }
        bar.frame = CGRect(x: 0, y: 0, width: 800, height: 48)
        bar.layoutIfNeeded()

        func find(_ v: UIView, _ label: String) -> UIButton? {
            if let b = v as? UIButton, b.accessibilityLabel == label { return b }
            return v.subviews.lazy.compactMap { find($0, label) }.first
        }

        // Enable DECSET 2004 (bracketed paste mode) on SwiftTerm and verify Paste wraps output.
        view.feed(text: "\u{1b}[?2004h")
        XCTAssertTrue(view.getTerminal().bracketedPasteMode)

        bar.readPasteboard = { "echo ok" }
        find(bar, "Paste")?.sendActions(for: .touchUpInside)
        XCTAssertEqual(io.sent, [Array("\u{1b}[200~echo ok\u{1b}[201~".utf8)])

        // Double tap Ctrl to lock, simulate SwiftTerm resetting controlModifier, verify bar re-arms it.
        find(bar, "Control")?.sendActions(for: .touchUpInside)
        now = now.addingTimeInterval(0.1)
        find(bar, "Control")?.sendActions(for: .touchUpInside)
        XCTAssertTrue(bar.ctrlLocked)
        XCTAssertTrue(view.controlModifier)

        view.controlModifier = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))

        XCTAssertTrue(bar.ctrlLocked)
        XCTAssertTrue(bar.ctrlActive)
        XCTAssertTrue(view.controlModifier)
    }

    @MainActor func testExtraKeysBarDefaultsToAppleProDarkAndKeycapShadows() {
        let controller = TerminalController()
        let bar = ExtraKeysBar(controller: controller)
        bar.hapticsEnabled = false
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 100))
        window.addSubview(bar)
        defer { bar.removeFromSuperview() }
        bar.frame = CGRect(x: 0, y: 0, width: 800, height: 48)
        bar.layoutIfNeeded()

        XCTAssertEqual(bar.backgroundColor, TerminalTheme.appleProDark.background.uiColor)
        XCTAssertEqual(bar.tintColor, TerminalTheme.appleProDark.accentUIColor)

        func find(_ v: UIView, _ label: String) -> UIButton? {
            if let b = v as? UIButton, b.accessibilityLabel == label { return b }
            return v.subviews.lazy.compactMap { find($0, label) }.first
        }

        guard let escButton = find(bar, "Escape"), let ctrlButton = find(bar, "Control") else {
            XCTFail("Expected Escape and Control buttons")
            return
        }
        escButton.updateConfiguration()
        ctrlButton.updateConfiguration()

        XCTAssertEqual(escButton.configuration?.background.strokeWidth ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(escButton.layer.shadowOffset, CGSize(width: 0, height: 1))
        XCTAssertEqual(escButton.layer.shadowRadius, 0.5, accuracy: 0.001)
        XCTAssertEqual(escButton.layer.shadowOpacity, 0.35, accuracy: 0.001)
        XCTAssertEqual(escButton.layer.shadowColor, UIColor.black.cgColor)

        // Latched Ctrl keeps the glowing accent shadow.
        ctrlButton.sendActions(for: .touchUpInside)
        ctrlButton.setNeedsLayout()
        ctrlButton.layoutIfNeeded()
        ctrlButton.updateConfiguration()
        XCTAssertTrue(bar.ctrlActive)
        XCTAssertEqual(ctrlButton.layer.shadowOffset, .zero)
        XCTAssertEqual(ctrlButton.layer.shadowOpacity, 0.65, accuracy: 0.001)
        XCTAssertEqual(ctrlButton.layer.shadowColor, TerminalTheme.appleProDark.accentUIColor.cgColor)

        // Light theme softens normal keycap drop shadow opacity to 0.18.
        bar.apply(theme: .light)
        escButton.setNeedsLayout()
        escButton.layoutIfNeeded()
        escButton.updateConfiguration()
        XCTAssertEqual(escButton.layer.shadowOpacity, 0.18, accuracy: 0.001)
        XCTAssertEqual(escButton.layer.shadowColor, UIColor.black.cgColor)
    }
}

/// Records bytes sent through a `TerminalController`. The lock makes the `Sendable` conformance real.
private final class RecordingIO: TerminalIO, @unchecked Sendable {  // @unchecked: state guarded by `lock`
    private let lock = NSLock()
    private var _sent: [[UInt8]] = []
    var sent: [[UInt8]] { lock.lock(); defer { lock.unlock() }; return _sent }
    func send(_ bytes: [UInt8]) { lock.lock(); _sent.append(bytes); lock.unlock() }
    func resized(cols: Int, rows: Int) {}
    var incoming: AsyncStream<Data> { AsyncStream { $0.finish() } }
}

private final class ReplayStubIO: TerminalIO, @unchecked Sendable {
    private let replay: Data
    init(replay: Data) { self.replay = replay }
    func send(_ bytes: [UInt8]) {}
    func resized(cols: Int, rows: Int) {}
    var incoming: AsyncStream<Data> { AsyncStream { $0.finish() } }
    func subscribe() -> (replay: Data, live: AsyncStream<Data>) {
        (replay, AsyncStream { $0.finish() })
    }
}
