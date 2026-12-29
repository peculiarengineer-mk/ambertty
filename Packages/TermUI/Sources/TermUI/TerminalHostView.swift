import CoreText
import SwiftUI
import UIKit
import ObjectiveC.runtime
import SwiftTerm
import UniformTypeIdentifiers

/// Handle a parent keeps to drive the terminal from outside (toolbar buttons, shortcuts).
@MainActor
public final class TerminalController {
    public static let minFontSize: CGFloat = 8
    public static let maxFontSize: CGFloat = 32
    public static let defaultScrollbackLines: Int = 2_000

    weak var view: HostTerminalView?
    weak var io: (any TerminalIO)?
    public internal(set) var fontSize: CGFloat
    public internal(set) var fontFamily: TerminalFontFamily
    public var onFontSizeChange: ((CGFloat) -> Void)?

    public init(fontSize: CGFloat = 14, fontFamily: TerminalFontFamily = .sfMono) {
        self.fontSize = Self.clampFontSize(fontSize)
        self.fontFamily = fontFamily
    }

    /// Clears the screen and scrollback locally (does not talk to the remote).
    public func clear() {
        view?.feed(text: "\u{1b}[2J\u{1b}[3J\u{1b}[H")
    }

    public func increaseFont() { setFontSize(fontSize + 1) }
    public func decreaseFont() { setFontSize(fontSize - 1) }

    /// Updates the active font family and applies it to the attached terminal view.
    public func setFontFamily(_ family: TerminalFontFamily) {
        fontFamily = family
        applyFont()
    }

    /// Dismisses the software keyboard by resigning first responder from the terminal view.
    public func dismissKeyboard() {
        _ = view?.resignFirstResponder()
    }

    /// Sends bytes to the remote side as if typed.
    public func send(_ bytes: [UInt8]) { io?.send(bytes) }

    /// Whether the attached terminal currently uses DECCKM application cursor keys (`ESC O A/B/C/D`).
    public var isApplicationCursorMode: Bool {
        view?.getTerminal().applicationCursor ?? false
    }

    /// Mirrors SwiftTerm's sticky control modifier so external floating key docks stay synced with `ExtraKeysBar`.
    public var controlModifier: Bool {
        get { view?.controlModifier ?? false }
        set { view?.controlModifier = newValue }
    }

    /// Mirrors SwiftTerm's sticky alt/meta modifier so external floating key docks stay synced with `ExtraKeysBar`.
    public var metaModifier: Bool {
        get { view?.metaModifier ?? false }
        set { view?.metaModifier = newValue }
    }

    /// Extracts all scrollback and visible viewport lines from the attached terminal buffer in top-to-bottom order.
    /// Trailing unwritten empty viewport rows are trimmed so indices remain 1-to-1 with SwiftTerm buffer rows.
    public func scrollbackLines() -> [String] {
        guard let view else { return [] }
        let terminal = view.getTerminal()
        var lines: [String] = []

        if terminal.getScrollInvariantLine(row: 0) != nil {
            var row = 0
            while let bufferLine = terminal.getScrollInvariantLine(row: row) {
                let translated = bufferLine.translateToString(
                    trimRight: true,
                    startCol: 0,
                    endCol: -1,
                    skipNullCellsFollowingWide: true,
                    characterProvider: { terminal.getCharacter(for: $0) }
                ).replacingOccurrences(of: "\u{0}", with: " ")
                lines.append(translated)
                row += 1
            }
        } else {
            let data = terminal.getBufferAsData(kind: .active, encoding: .utf8)
            var decoded = String(decoding: data, as: UTF8.self)
            if decoded.hasSuffix("\n") {
                decoded.removeLast()
            }
            if !decoded.isEmpty {
                lines = decoded
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { Self.cleanBufferDataLine(String($0)) }
            }
        }

        while let last = lines.last, last.isEmpty {
            lines.removeLast()
        }
        return lines
    }

    /// Scrolls the terminal scroll view to center `row` (zero-based buffer row index) when in normal buffer mode.
    /// Returns `true` when the terminal viewport is in normal scrollback mode and positioned for `row`.
    @discardableResult
    public func scrollToBufferRow(_ row: Int, animated: Bool = true) -> Bool {
        guard let view, row >= 0 else { return false }
        let terminal = view.getTerminal()
        guard !terminal.isCurrentBufferAlternate, view.bounds.height > 0 else {
            return false
        }
        let ctFont = view.font as CTFont
        let cellHeight = max(
            1,
            ceil(CTFontGetAscent(ctFont) + CTFontGetDescent(ctFont) + CTFontGetLeading(ctFont))
        )
        let maxOffsetY = max(0, view.contentSize.height - view.bounds.height)
        let rowTopY = CGFloat(row) * cellHeight
        let centeredY = rowTopY - (view.bounds.height - cellHeight) * 0.5
        let targetOffsetY = min(max(0, centeredY), maxOffsetY)
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: targetOffsetY), animated: animated)
        view.setNeedsDisplay(view.bounds)
        return true
    }

    private static func cleanBufferDataLine(_ raw: String) -> String {
        guard raw.contains("\u{0}") else { return raw }
        var out = ""
        out.reserveCapacity(raw.count)
        var previousWasWide = false
        for scalar in raw.unicodeScalars {
            if scalar.value == 0 {
                if previousWasWide {
                    previousWasWide = false
                    continue
                }
                out.unicodeScalars.append(" ")
                previousWasWide = false
            } else {
                out.unicodeScalars.append(scalar)
                previousWasWide = isLikelyWideScalar(scalar)
            }
        }
        return out
    }

    private static func isLikelyWideScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return scalar.properties.isEmojiPresentation
            || (0x1100...0x115F).contains(v)
            || (0x2E80...0xA4CF).contains(v)
            || (0xAC00...0xD7A3).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE6F).contains(v)
            || (0xFF01...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v)
            || (0x1F000...0x1FAFF).contains(v)
            || (0x20000...0x3FFFD).contains(v)
    }

    static func clampFontSize(_ size: CGFloat) -> CGFloat {
        guard !size.isNaN else { return 14 }
        return min(max(size, minFontSize), maxFontSize)
    }

    func setFontSize(_ size: CGFloat, notify: Bool = true) {
        let clamped = Self.clampFontSize(size)
        let changed = clamped != fontSize
        fontSize = clamped
        applyFont()
        if changed && notify {
            onFontSizeChange?(clamped)
        }
    }

    private func applyFont() {
        let targetFont = fontFamily.uiFont(ofSize: fontSize)
        if view?.font != targetFont {
            view?.font = targetFont
        }
    }
}

enum TerminalTouchScrollMode: Equatable, Sendable {
    case mouseWheel
    case alternateArrows
    case nativeScrollback
}

struct TerminalScrollAccumulator: Sendable {
    private(set) var remainder: CGFloat = 0

    /// Accumulates vertical pan translation in points and returns a signed count of scroll lines.
    /// Positive values scroll up toward older history (finger drags down); negative values scroll down.
    mutating func consume(deltaY: CGFloat, lineHeight: CGFloat) -> Int {
        guard deltaY.isFinite, lineHeight.isFinite else { return 0 }
        let step = max(TerminalTouchScroll.minimumLineHeight, lineHeight)
        remainder += deltaY
        let quotient = remainder / step
        guard quotient.isFinite, abs(quotient) < CGFloat(Int.max / 2) else {
            remainder = 0
            return 0
        }
        let lines = Int(quotient)
        remainder -= CGFloat(lines) * step
        return lines
    }

    mutating func reset() {
        remainder = 0
    }
}

enum TerminalTouchScroll {
    static let minimumLineHeight: CGFloat = 16
    static let flickVelocityThreshold: CGFloat = 400
    static let flickVelocityPerStep: CGFloat = 350
    static let maxFlickSteps: Int = 5

    static func mode(
        allowMouseReporting: Bool,
        mouseModeActive: Bool,
        isAlternateBuffer: Bool
    ) -> TerminalTouchScrollMode {
        if allowMouseReporting && mouseModeActive {
            return .mouseWheel
        }
        if isAlternateBuffer {
            return .alternateArrows
        }
        return .nativeScrollback
    }

    static func mouseWheelButton(scrollUp: Bool) -> Int {
        scrollUp ? 4 : 5
    }

    static func alternateArrowBytes(scrollUp: Bool, applicationCursor: Bool) -> [UInt8] {
        switch (scrollUp, applicationCursor) {
        case (true, true):   return [0x1B, 0x4F, 0x41] // ESC O A
        case (false, true):  return [0x1B, 0x4F, 0x42] // ESC O B
        case (true, false):  return [0x1B, 0x5B, 0x41] // ESC [ A
        case (false, false): return [0x1B, 0x5B, 0x42] // ESC [ B
        }
    }

    static func flickSteps(velocityY: CGFloat) -> Int {
        guard velocityY.isFinite else { return 0 }
        let magnitude = abs(velocityY)
        guard magnitude > flickVelocityThreshold else { return 0 }
        let raw = Int(((magnitude - flickVelocityThreshold) / flickVelocityPerStep).rounded(.down)) + 1
        let clamped = min(maxFlickSteps, max(1, raw))
        return velocityY > 0 ? clamped : -clamped
    }

    static func gridLocation(
        point: CGPoint,
        bounds: CGSize,
        cols: Int,
        rows: Int
    ) -> (col: Int, row: Int, pixelX: Int, pixelY: Int) {
        let safeCols = max(1, cols)
        let safeRows = max(1, rows)
        let clampedX = min(max(point.x, 0), max(0, bounds.width))
        let clampedY = min(max(point.y, 0), max(0, bounds.height))
        let cellW = bounds.width > 0 ? bounds.width / CGFloat(safeCols) : 1
        let cellH = bounds.height > 0 ? bounds.height / CGFloat(safeRows) : 1
        let col = min(max(0, Int(clampedX / cellW)), safeCols - 1)
        let row = min(max(0, Int(clampedY / cellH)), safeRows - 1)
        return (col, row, Int(clampedX.rounded(.towardZero)), Int(clampedY.rounded(.towardZero)))
    }
}

private final class ScrollPanGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    private weak var host: HostTerminalView?

    init(host: HostTerminalView) {
        self.host = host
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let host, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        return host.shouldBeginScrollPan(pan)
    }
}

/// TerminalView subclass that exposes extra key commands for the hardware-keyboard layer (T6),
/// pinch-to-zoom, and vertical touch scrolling for mouse-reporting and alternate-screen apps.
final class HostTerminalView: TerminalView {
    var extraKeyCommands: [UIKeyCommand] = []
    var keyCommandHandler: ((UIKeyCommand) -> Void)?
    var onPinchFontSize: ((CGFloat) -> Void)?
    var hapticsEnabled: Bool = true
    private var fontPinchGesture: UIPinchGestureRecognizer?
    private var pinchStartFontSize: CGFloat = 14
    private let selectionFeedback = UISelectionFeedbackGenerator()
    private(set) var scrollPanGesture: UIPanGestureRecognizer?
    private lazy var scrollPanDelegate = ScrollPanGestureDelegate(host: self)
    private var scrollAccumulator = TerminalScrollAccumulator()
    private var scrollTouchLocation: (col: Int, row: Int, pixelX: Int, pixelY: Int) = (0, 0, 0, 0)

    /// SwiftTerm 1.11.2 declares `UIKeyInput.hasText` as `public` (not `open`) and returns
    /// `!textInputStorage.isEmpty`. Whenever the local shadow buffer is empty (after Return,
    /// paste, shell history recall, tab switch, or backspacing past newly typed text), UIKit
    /// sees `hasText == false` and stops auto-repeating `deleteBackward()` after a single press
    /// on both software and hardware keyboards.
    ///
    /// Registering an Objective-C `hasText` implementation directly on `HostTerminalView` overrides
    /// `TerminalView`'s `UIKeyInput` getter for UIKit without mutating `TerminalView` globally or
    /// disrupting IME composition, dictation, selection, or modifiers.
    private static let installHasTextOverride: Void = {
        let selector = #selector(getter: UIKeyInput.hasText)
        let impl: @convention(c) (AnyObject, Selector) -> Bool = { _, _ in true }
        let imp = unsafeBitCast(impl, to: IMP.self)
        let added: Bool
        if let superMethod = class_getInstanceMethod(TerminalView.self, selector),
           let encoding = method_getTypeEncoding(superMethod) {
            added = class_addMethod(HostTerminalView.self, selector, imp, encoding)
        } else {
            added = "B@:".withCString { encoding in
                class_addMethod(HostTerminalView.self, selector, imp, encoding)
            }
        }
        assert(added, "Failed to install HostTerminalView.hasText override")
    }()

    override init(frame: CGRect) {
        _ = Self.installHasTextOverride
        super.init(frame: frame)
        installCustomGestures()
    }

    required init?(coder: NSCoder) {
        _ = Self.installHasTextOverride
        super.init(coder: coder)
        installCustomGestures()
    }

    private func installCustomGestures() {
        getTerminal().changeHistorySize(TerminalController.defaultScrollbackLines)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        addGestureRecognizer(pinch)
        fontPinchGesture = pinch

        let scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleScrollPan(_:)))
        scrollPan.maximumNumberOfTouches = 1
        scrollPan.allowedScrollTypesMask = .all
        scrollPan.delegate = scrollPanDelegate
        addGestureRecognizer(scrollPan)
        panGestureRecognizer.require(toFail: scrollPan)
        scrollPanGesture = scrollPan
    }

    /// Prevent SwiftTerm's default `panMouseGesture` from hijacking vertical drags as left-click-drags.
    /// Single/double/triple tap gestures for mouse clicks remain installed by `TerminalView.setupGestures()`.
    override func mouseModeChanged(source: Terminal) {}

    func currentScrollMode() -> TerminalTouchScrollMode {
        let terminal = getTerminal()
        return TerminalTouchScroll.mode(
            allowMouseReporting: allowMouseReporting,
            mouseModeActive: terminal.mouseMode != .off,
            isAlternateBuffer: terminal.isCurrentBufferAlternate
        )
    }

    func shouldBeginScrollPan(_ gesture: UIPanGestureRecognizer) -> Bool {
        guard !selectionActive else { return false }
        guard currentScrollMode() != .nativeScrollback else { return false }
        let velocity = gesture.velocity(in: self)
        if abs(velocity.x) > abs(velocity.y) {
            return false
        }
        return true
    }

    func emitScrollSteps(_ steps: Int) {
        guard steps != 0 else { return }
        let terminal = getTerminal()
        let mode = currentScrollMode()
        let scrollUp = steps > 0
        let count = abs(steps)

        switch mode {
        case .mouseWheel:
            let button = TerminalTouchScroll.mouseWheelButton(scrollUp: scrollUp)
            let flags = terminal.encodeButton(
                button: button,
                release: false,
                shift: false,
                meta: false,
                control: false
            )
            for _ in 0..<count {
                terminal.sendEvent(
                    buttonFlags: flags,
                    x: scrollTouchLocation.col,
                    y: scrollTouchLocation.row,
                    pixelX: scrollTouchLocation.pixelX,
                    pixelY: scrollTouchLocation.pixelY
                )
            }
        case .alternateArrows:
            let bytes = TerminalTouchScroll.alternateArrowBytes(
                scrollUp: scrollUp,
                applicationCursor: terminal.applicationCursor
            )
            for _ in 0..<count {
                terminalDelegate?.send(source: self, data: bytes[...])
            }
        case .nativeScrollback:
            break
        }
    }

    @objc private func handleScrollPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            scrollAccumulator.reset()
            let terminal = getTerminal()
            let raw = gesture.location(in: self)
            let viewportPoint = CGPoint(x: raw.x - contentOffset.x, y: raw.y - contentOffset.y)
            scrollTouchLocation = TerminalTouchScroll.gridLocation(
                point: viewportPoint,
                bounds: bounds.size,
                cols: terminal.cols,
                rows: terminal.rows
            )
        case .changed:
            let translation = gesture.translation(in: self)
            gesture.setTranslation(.zero, in: self)
            let steps = scrollAccumulator.consume(deltaY: translation.y, lineHeight: font.lineHeight)
            if steps != 0 {
                emitScrollSteps(steps)
            }
        case .ended:
            let flick = TerminalTouchScroll.flickSteps(velocityY: gesture.velocity(in: self).y)
            if flick != 0 {
                emitScrollSteps(flick)
            }
            scrollAccumulator.reset()
        case .cancelled, .failed:
            scrollAccumulator.reset()
        default:
            break
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            pinchStartFontSize = font.pointSize
            if hapticsEnabled {
                selectionFeedback.prepare()
            }
        case .changed:
            let scaled = pinchStartFontSize * gesture.scale
            let stepped = (scaled * 2).rounded() / 2
            let clamped = TerminalController.clampFontSize(stepped)
            guard clamped != font.pointSize else { return }
            if hapticsEnabled {
                selectionFeedback.selectionChanged()
                selectionFeedback.prepare()
            }
            onPinchFontSize?(clamped)
        default:
            break
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        let base = super.keyCommands ?? []
        return extraKeyCommands.isEmpty ? super.keyCommands : base + extraKeyCommands
    }

    /// SwiftTerm's `canPerformAction` (not overridable) refuses every non-edit action, so UIKit passes
    /// the extra key commands up the responder chain. This responder sits right after the terminal
    /// in the chain and forwards them to the caller's handler.
    private lazy var commandResponder = KeyCommandResponder(owner: self)

    /// Called once, after the first layout that gives the terminal a real size.
    var onFirstSizedLayout: (() -> Void)?
    private(set) var hasSizedLayout = false
    override func layoutSubviews() {
        super.layoutSubviews()
        // Wait for a grid larger than SwiftTerm's minimum, not just a non-zero frame.
        let t = getTerminal()
        if bounds.width > 0, bounds.height > 0, t.cols > 2, t.rows > 1 {
            hasSizedLayout = true
            if let start = onFirstSizedLayout {
                onFirstSizedLayout = nil
                start()
            }
        }
    }
    override var next: UIResponder? { keyCommandHandler == nil ? super.next : commandResponder }
    fileprivate var superNext: UIResponder? { super.next }
}

/// Receives `TerminalHostView.keyCommandAction` and forwards it to `HostTerminalView.keyCommandHandler`.
final class KeyCommandResponder: UIResponder {
    private weak var owner: HostTerminalView?
    init(owner: HostTerminalView) { self.owner = owner }
    override var next: UIResponder? { owner?.superNext }

    @objc func handleExtraKeyCommand(_ command: UIKeyCommand) { owner?.keyCommandHandler?(command) }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(handleExtraKeyCommand(_:)) { return owner?.keyCommandHandler != nil }
        return super.canPerformAction(action, withSender: sender)
    }
}

public struct TerminalHostView: UIViewRepresentable {
    let io: any TerminalIO
    let theme: TerminalTheme
    let fontSize: CGFloat?
    let fontFamily: TerminalFontFamily
    let cursorStyle: TerminalCursorStyle
    let controller: TerminalController?
    let accessoryView: UIView?
    let keyCommands: [UIKeyCommand]
    let autoFocus: Bool
    let hapticsEnabled: Bool
    let onKeyCommand: ((UIKeyCommand) -> Void)?
    let onFontSizeChange: ((CGFloat) -> Void)?

    public init(
        io: any TerminalIO,
        theme: TerminalTheme = .dark,
        fontSize: CGFloat? = nil,
        fontFamily: TerminalFontFamily = .sfMono,
        cursorStyle: TerminalCursorStyle = .block,
        controller: TerminalController? = nil,
        accessoryView: UIView? = nil,
        keyCommands: [UIKeyCommand] = [],
        autoFocus: Bool = true,
        hapticsEnabled: Bool = true,
        onKeyCommand: ((UIKeyCommand) -> Void)? = nil,
        onFontSizeChange: ((CGFloat) -> Void)? = nil
    ) {
        self.autoFocus = autoFocus
        self.hapticsEnabled = hapticsEnabled
        self.onKeyCommand = onKeyCommand
        self.onFontSizeChange = onFontSizeChange
        self.io = io; self.theme = theme; self.fontSize = fontSize
        self.fontFamily = fontFamily; self.cursorStyle = cursorStyle
        self.controller = controller; self.accessoryView = accessoryView; self.keyCommands = keyCommands
    }

    private var resolvedFontSize: CGFloat {
        TerminalController.clampFontSize(fontSize ?? controller?.fontSize ?? 14)
    }

    private func bindCallbacks(view: HostTerminalView, coordinator: Coordinator) {
        if let onFontSizeChange {
            controller?.onFontSizeChange = onFontSizeChange
        }
        let callback = onFontSizeChange
        let fallbackFamily = fontFamily
        view.onPinchFontSize = { [weak controller, weak view, weak coordinator] newSize in
            let clamped = TerminalController.clampFontSize(newSize)
            coordinator?.appliedFontSize = clamped
            if let controller {
                controller.setFontSize(clamped)
            } else {
                let targetFamily = coordinator?.appliedFontFamily ?? fallbackFamily
                view?.font = targetFamily.uiFont(ofSize: clamped)
                callback?(clamped)
            }
        }
    }

    /// Action selector callers must use when building `keyCommands`; it reaches `onKeyCommand`.
    public static var keyCommandAction: Selector { #selector(KeyCommandResponder.handleExtraKeyCommand(_:)) }

    public func makeCoordinator() -> Coordinator { Coordinator(io: io) }

    public func makeUIView(context: Context) -> TerminalView {
        let view = HostTerminalView(frame: .zero)
        view.terminalDelegate = context.coordinator
        // Output (replay and live) starts only once the view is laid out at its real size with the
        // font and theme applied; fed at the initial 2x1 grid, replayed screens would be mangled.
        let coordinator = context.coordinator
        view.onFirstSizedLayout = { [weak view, weak coordinator] in
            if let view { coordinator?.attach(view) }
        }
        let initialFontSize = resolvedFontSize
        controller?.view = view
        controller?.io = io
        if let controller {
            controller.setFontFamily(fontFamily)
            controller.setFontSize(initialFontSize, notify: false)
        } else {
            view.font = fontFamily.uiFont(ofSize: initialFontSize)
        }
        theme.apply(to: view)
        cursorStyle.apply(to: view)
        view.inputAccessoryView = accessoryView
        view.extraKeyCommands = keyCommands
        view.keyCommandHandler = onKeyCommand
        view.hapticsEnabled = hapticsEnabled
        context.coordinator.appliedFontSize = initialFontSize
        context.coordinator.appliedFontFamily = fontFamily
        context.coordinator.appliedTheme = theme
        context.coordinator.appliedCursorStyle = cursorStyle
        bindCallbacks(view: view, coordinator: context.coordinator)
        if autoFocus {
            DispatchQueue.main.async { [weak view] in
                guard let view, view.window != nil else { return }
                _ = view.becomeFirstResponder()
            }
        }
        return view
    }

    public func updateUIView(_ view: TerminalView, context: Context) {
        guard let view = view as? HostTerminalView else { return }
        let c = context.coordinator
        if c.io !== io {
            c.detach()
            c.io = io
            if view.hasSizedLayout {
                c.attach(view)
            }
        }
        controller?.view = view
        controller?.io = io
        if c.appliedTheme != theme {
            theme.apply(to: view)
            c.appliedTheme = theme
        }
        if c.appliedCursorStyle != cursorStyle {
            cursorStyle.apply(to: view)
            c.appliedCursorStyle = cursorStyle
        }
        if c.appliedFontFamily != fontFamily {
            if let controller {
                controller.setFontFamily(fontFamily)
            } else {
                view.font = fontFamily.uiFont(ofSize: resolvedFontSize)
            }
            c.appliedFontFamily = fontFamily
        }
        let targetFontSize = resolvedFontSize
        if c.appliedFontSize != targetFontSize {
            if let controller {
                controller.setFontSize(targetFontSize, notify: false)
            } else {
                view.font = fontFamily.uiFont(ofSize: targetFontSize)
            }
            c.appliedFontSize = targetFontSize
        }
        if view.inputAccessoryView !== accessoryView {
            view.inputAccessoryView = accessoryView
            if view.isFirstResponder { view.reloadInputViews() }
        }
        view.extraKeyCommands = keyCommands
        view.keyCommandHandler = onKeyCommand
        view.hapticsEnabled = hapticsEnabled
        bindCallbacks(view: view, coordinator: c)
    }

    public static func dismantleUIView(_ view: TerminalView, coordinator: Coordinator) {
        if let host = view as? HostTerminalView {
            host.onFirstSizedLayout = nil  // a late layout must not attach after detach
            host.onPinchFontSize = nil
            host.keyCommandHandler = nil
        }
        view.terminalDelegate = nil
        view.inputAccessoryView = nil
        coordinator.detach()
    }

    @MainActor
    public final class Coordinator: NSObject, TerminalViewDelegate {
        static let maxClipboardBytes = 64 * 1024

        var io: any TerminalIO
        var appliedFontSize: CGFloat = 0
        var appliedFontFamily: TerminalFontFamily?
        var appliedTheme: TerminalTheme?
        var appliedCursorStyle: TerminalCursorStyle?
        var writePasteboard: @MainActor (_ items: [[String: Any]], _ options: [UIPasteboard.OptionsKey: Any]) -> Void = { items, options in
            UIPasteboard.general.setItems(items, options: options)
        }
        private var pump: Task<Void, Never>?
        /// True while replayed output is being fed: the terminal's answers to queries in it
        /// (DA, DSR, OSC colour) were already sent by an earlier view and must not reach the remote again.
        private var replaying = false

        init(io: any TerminalIO) { self.io = io }

        func attach(_ view: TerminalView) {
            detach()
            let (replay, stream) = io.subscribe()
            if !replay.isEmpty {
                replaying = true
                view.feed(byteArray: [UInt8](replay)[...])
                replaying = false
            }
            pump = Task { @MainActor [weak view] in
                for await data in stream {
                    guard !Task.isCancelled, let view else { return }
                    view.feed(byteArray: [UInt8](data)[...])
                }
            }
        }

        func detach() { pump?.cancel(); pump = nil }

        public nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
            // SwiftTerm calls delegates on the main thread, synchronously from `feed`.
            MainActor.assumeIsolated {
                if !replaying { io.send(Array(data)) }
            }
        }
        public nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            MainActor.assumeIsolated {
                io.resized(cols: newCols, rows: newRows)
            }
        }
        public nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
        public nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        public nonisolated func scrolled(source: TerminalView, position: Double) {}
        public nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            guard let url = URL(string: link), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else { return }
            MainActor.assumeIsolated { UIApplication.shared.open(url) }
        }
        public nonisolated func clipboardCopy(source: TerminalView, content: Data) {
            MainActor.assumeIsolated {
                guard !replaying, content.count <= Self.maxClipboardBytes else { return }
                let text = String(decoding: content, as: UTF8.self)
                writePasteboard(
                    [[UTType.utf8PlainText.identifier: text]],
                    [.localOnly: true]
                )
            }
        }
        public nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
