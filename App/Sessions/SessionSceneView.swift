import GameController
import SwiftUI
import SwiftData
import UIKit
import SSHKit
import Store
import TermUI

/// Pure, unit-testable ANSI-stripping terminal scrollback search & match navigation helper.
struct TerminalScrollbackSearcher: Sendable, Equatable {
    enum InitialSelection: Sendable, Equatable {
        case first
        case latest
    }

    struct Match: Identifiable, Sendable, Equatable {
        /// Zero-based index into `lines` (matches SwiftTerm buffer row index).
        let lineIndex: Int
        /// Zero-based character offset of the match start within `lineText`.
        let columnOffset: Int
        /// Matched character length within `lineText`.
        let matchLength: Int
        /// Full ANSI-stripped line text containing the match.
        let lineText: String
        /// Compact single-line preview around the match.
        let previewText: String
        /// Zero-based character offset of the match within `previewText`.
        let previewMatchOffset: Int
        /// Matched character length within `previewText`.
        let previewMatchLength: Int
        /// Preceding neighbor line (`lineIndex - 1`), ANSI-stripped, if available.
        let previousLineText: String?
        /// Following neighbor line (`lineIndex + 1`), ANSI-stripped, if available.
        let nextLineText: String?

        var id: String { "\(lineIndex):\(columnOffset)" }

        /// One-based line number suitable for UI display (`1...N`).
        var lineNumber: Int { lineIndex + 1 }

        /// Highlight range inside `lineText`.
        var highlightRangeInLine: Range<String.Index>? {
            Self.characterRange(in: lineText, offset: columnOffset, length: matchLength)
        }

        /// Highlight range inside `previewText`.
        var highlightRangeInPreview: Range<String.Index>? {
            Self.characterRange(in: previewText, offset: previewMatchOffset, length: previewMatchLength)
        }

        /// Matched substring extracted from `previewText`.
        var matchedSubstring: Substring? {
            guard let range = highlightRangeInPreview else { return nil }
            return previewText[range]
        }

        private static func characterRange(
            in text: String,
            offset: Int,
            length: Int
        ) -> Range<String.Index>? {
            guard offset >= 0, length > 0 else { return nil }
            guard let start = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex),
                  let end = text.index(start, offsetBy: length, limitedBy: text.endIndex) else {
                return nil
            }
            return start..<end
        }
    }

    private(set) var lines: [String]
    private(set) var query: String
    private(set) var matches: [Match]
    private(set) var currentMatchIndex: Int?
    let initialSelection: InitialSelection
    let maxPreviewLength: Int

    init(
        lines rawLines: [String] = [],
        query: String = "",
        initialSelection: InitialSelection = .latest,
        maxPreviewLength: Int = 120
    ) {
        let cleaned = rawLines.map(Self.stripANSI)
        self.lines = cleaned
        self.query = query
        self.initialSelection = initialSelection
        self.maxPreviewLength = max(24, maxPreviewLength)
        let computed = Self.searchNormalized(
            lines: cleaned,
            query: query,
            maxPreviewLength: max(24, maxPreviewLength)
        )
        self.matches = computed
        self.currentMatchIndex = Self.defaultIndex(for: computed, preference: initialSelection)
    }

    var currentMatch: Match? {
        guard let currentMatchIndex, matches.indices.contains(currentMatchIndex) else {
            return nil
        }
        return matches[currentMatchIndex]
    }

    /// Compact match counter badge string (`"2/7"`, `"0"`, or `""` when `query` is empty).
    var matchCountDisplay: String {
        guard !query.isEmpty else { return "" }
        guard !matches.isEmpty, let currentMatchIndex else { return "0" }
        return "\(currentMatchIndex + 1)/\(matches.count)"
    }

    mutating func updateQuery(_ newQuery: String) {
        guard newQuery != query else { return }
        query = newQuery
        matches = Self.searchNormalized(lines: lines, query: newQuery, maxPreviewLength: maxPreviewLength)
        currentMatchIndex = Self.defaultIndex(for: matches, preference: initialSelection)
    }

    mutating func updateLines(_ rawLines: [String]) {
        let cleaned = rawLines.map(Self.stripANSI)
        guard cleaned != lines else { return }
        let previousAnchor = currentMatch
        let previousIndex = currentMatchIndex
        lines = cleaned
        matches = Self.searchNormalized(lines: cleaned, query: query, maxPreviewLength: maxPreviewLength)
        guard !matches.isEmpty else {
            currentMatchIndex = nil
            return
        }
        if let anchor = previousAnchor,
           let preserved = matches.firstIndex(where: {
               $0.lineIndex == anchor.lineIndex && $0.columnOffset == anchor.columnOffset
           }) {
            currentMatchIndex = preserved
        } else if let previousIndex {
            currentMatchIndex = min(max(0, previousIndex), matches.count - 1)
        } else {
            currentMatchIndex = Self.defaultIndex(for: matches, preference: initialSelection)
        }
    }

    @discardableResult
    mutating func selectNext() -> Match? {
        currentMatchIndex = Self.nextIndex(after: currentMatchIndex, count: matches.count)
        return currentMatch
    }

    @discardableResult
    mutating func selectPrevious() -> Match? {
        currentMatchIndex = Self.previousIndex(before: currentMatchIndex, count: matches.count)
        return currentMatch
    }

    @discardableResult
    mutating func selectMatch(at index: Int) -> Match? {
        guard matches.indices.contains(index) else { return nil }
        currentMatchIndex = index
        return currentMatch
    }

    static func nextIndex(after current: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return 0 }
        let normalized = ((current % count) + count) % count
        return (normalized + 1) % count
    }

    static func previousIndex(before current: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return count - 1 }
        let normalized = ((current % count) + count) % count
        return (normalized - 1 + count) % count
    }

    /// Searches `lines` (stripping ANSI escape sequences first) for case-insensitive occurrences of `query`.
    static func search(
        lines rawLines: [String],
        query: String,
        maxPreviewLength: Int = 120
    ) -> [Match] {
        let cleaned = rawLines.map(stripANSI)
        return searchNormalized(lines: cleaned, query: query, maxPreviewLength: max(24, maxPreviewLength))
    }

    /// Splits raw PTY output into ANSI-stripped searchable lines, trimming trailing blank lines.
    static func lines(fromRawOutput raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        let stripped = stripANSI(raw)
        var result = stripped
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        while let last = result.last, last.isEmpty {
            result.removeLast()
        }
        return result
    }

    /// Strips ANSI CSI/OSC/DCS/charset escape codes, NULs, carriage-return overwrites, and backspaces.
    static func stripANSI(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let scalars = Array(raw.unicodeScalars)
        let count = scalars.count
        var completedLines: [String] = []
        var lineBuffer: [Character] = []
        var cursor = 0
        var i = 0

        func putCharacter(_ ch: Character) {
            if cursor < lineBuffer.count {
                lineBuffer[cursor] = ch
            } else {
                while lineBuffer.count < cursor {
                    lineBuffer.append(" ")
                }
                lineBuffer.append(ch)
            }
            cursor += 1
        }

        while i < count {
            let s = scalars[i]
            let v = s.value

            if v == 0x1B { // ESC
                i += 1
                guard i < count else { break }
                let next = scalars[i].value
                if next == 0x5B { // CSI: ESC [
                    i += 1
                    let paramStart = i
                    while i < count && (0x20...0x3F).contains(scalars[i].value) {
                        i += 1
                    }
                    let paramEnd = i
                    if i < count && (0x40...0x7E).contains(scalars[i].value) {
                        let finalByte = scalars[i].value
                        let params = String(String.UnicodeScalarView(scalars[paramStart..<paramEnd]))
                        i += 1
                        applyCSILineEffect(finalByte: finalByte, params: params, buffer: &lineBuffer, cursor: &cursor)
                    }
                    continue
                } else if next == 0x5D || next == 0x50 || next == 0x58 || next == 0x5E || next == 0x5F {
                    // OSC (]), DCS (P), SOS (X), PM (^), APC (_): consume until BEL (0x07), ST (ESC \), or 0x9C
                    i += 1
                    while i < count {
                        let cur = scalars[i].value
                        if cur == 0x07 || cur == 0x9C {
                            i += 1
                            break
                        }
                        if cur == 0x1B, i + 1 < count, scalars[i + 1].value == 0x5C {
                            i += 2
                            break
                        }
                        i += 1
                    }
                    continue
                } else if (0x20...0x2F).contains(next) {
                    // Charset / intermediate ESC sequence (e.g. ESC ( B, ESC # 8)
                    i += 1
                    while i < count && (0x20...0x2F).contains(scalars[i].value) {
                        i += 1
                    }
                    if i < count {
                        i += 1
                    }
                    continue
                } else {
                    // Single-character ESC command (e.g. ESC 7, ESC 8, ESC =, ESC >, ESC M, ESC c)
                    i += 1
                    continue
                }
            } else if v == 0x9B { // 8-bit CSI
                i += 1
                let paramStart = i
                while i < count && (0x20...0x3F).contains(scalars[i].value) {
                    i += 1
                }
                let paramEnd = i
                if i < count && (0x40...0x7E).contains(scalars[i].value) {
                    let finalByte = scalars[i].value
                    let params = String(String.UnicodeScalarView(scalars[paramStart..<paramEnd]))
                    i += 1
                    applyCSILineEffect(finalByte: finalByte, params: params, buffer: &lineBuffer, cursor: &cursor)
                }
                continue
            } else if v == 0x0A { // LF
                completedLines.append(String(lineBuffer))
                lineBuffer.removeAll(keepingCapacity: true)
                cursor = 0
                i += 1
                continue
            } else if v == 0x0D { // CR
                cursor = 0
                i += 1
                continue
            } else if v == 0x08 { // BS
                cursor = max(0, cursor - 1)
                i += 1
                continue
            } else if v == 0x00 { // NUL cell -> space
                putCharacter(" ")
                i += 1
                continue
            } else if v == 0x09 { // TAB
                putCharacter("\t")
                i += 1
                continue
            } else if v < 0x20 || v == 0x7F {
                // Strip remaining C0 control characters (BEL, VT, FF, SI/SO, etc.)
                i += 1
                continue
            }

            // Reconstruct the full Extended Grapheme Cluster starting at `i` from original String if needed,
            // or combine contiguous non-control scalars via a String segment so emojis/combining marks stay intact.
            let runStart = i
            i += 1
            while i < count {
                let nv = scalars[i].value
                if nv < 0x20 || nv == 0x7F || nv == 0x9B {
                    break
                }
                i += 1
            }
            let segment = String(String.UnicodeScalarView(scalars[runStart..<i]))
            for ch in segment {
                putCharacter(ch)
            }
        }

        if completedLines.isEmpty {
            return String(lineBuffer)
        }
        completedLines.append(String(lineBuffer))
        return completedLines.joined(separator: "\n")
    }

    private static func applyCSILineEffect(
        finalByte: UInt32,
        params: String,
        buffer: inout [Character],
        cursor: inout Int
    ) {
        switch finalByte {
        case 0x4B: // 'K' — Erase in Line (EL)
            let mode = Int(params.trimmingCharacters(in: .whitespaces)) ?? 0
            switch mode {
            case 0: // Cursor to end of line
                if cursor < buffer.count {
                    buffer.removeSubrange(cursor..<buffer.count)
                }
            case 1: // Start of line through cursor
                let upper = min(cursor + 1, buffer.count)
                for idx in 0..<upper {
                    buffer[idx] = " "
                }
            case 2: // Entire line
                buffer.removeAll(keepingCapacity: true)
                cursor = 0
            default:
                break
            }
        case 0x43: // 'C' — Cursor Forward (CUF)
            let step = max(1, Int(params.split(separator: ";").first ?? "") ?? 1)
            let target = min(cursor + step, 4_096)
            while buffer.count < target {
                buffer.append(" ")
            }
            cursor = target
        case 0x44: // 'D' — Cursor Backward (CUB)
            let step = max(1, Int(params.split(separator: ";").first ?? "") ?? 1)
            cursor = max(0, cursor - step)
        case 0x47: // 'G' — Cursor Character Absolute (CHA, 1-based)
            let col = max(1, Int(params.split(separator: ";").first ?? "") ?? 1) - 1
            let target = min(col, 4_096)
            while buffer.count < target {
                buffer.append(" ")
            }
            cursor = target
        default:
            break
        }
    }

    private static func defaultIndex(for matches: [Match], preference: InitialSelection) -> Int? {
        guard !matches.isEmpty else { return nil }
        switch preference {
        case .first: return 0
        case .latest: return matches.count - 1
        }
    }

    private static func searchNormalized(
        lines: [String],
        query: String,
        maxPreviewLength: Int
    ) -> [Match] {
        guard !query.isEmpty, !lines.isEmpty else { return [] }
        var results: [Match] = []

        for (lineIndex, lineText) in lines.enumerated() {
            guard !lineText.isEmpty else { continue }
            var searchStart = lineText.startIndex
            while searchStart < lineText.endIndex,
                  let foundRange = lineText.range(
                      of: query,
                      options: [.caseInsensitive],
                      range: searchStart..<lineText.endIndex
                  ) {
                let colOffset = lineText.distance(from: lineText.startIndex, to: foundRange.lowerBound)
                let matchLen = lineText.distance(from: foundRange.lowerBound, to: foundRange.upperBound)
                guard matchLen > 0 else {
                    searchStart = lineText.index(after: searchStart)
                    continue
                }
                let preview = makePreview(
                    lineText: lineText,
                    columnOffset: colOffset,
                    matchLength: matchLen,
                    maxLength: maxPreviewLength
                )
                let prevLine = lineIndex > 0 ? lines[lineIndex - 1] : nil
                let nextLine = (lineIndex + 1) < lines.count ? lines[lineIndex + 1] : nil
                results.append(
                    Match(
                        lineIndex: lineIndex,
                        columnOffset: colOffset,
                        matchLength: matchLen,
                        lineText: lineText,
                        previewText: preview.text,
                        previewMatchOffset: preview.matchOffset,
                        previewMatchLength: preview.matchLength,
                        previousLineText: prevLine,
                        nextLineText: nextLine
                    )
                )
                searchStart = foundRange.upperBound
            }
        }
        return results
    }

    private static func makePreview(
        lineText: String,
        columnOffset: Int,
        matchLength: Int,
        maxLength: Int
    ) -> (text: String, matchOffset: Int, matchLength: Int) {
        let totalCount = lineText.count
        guard totalCount > maxLength else {
            return (lineText, columnOffset, matchLength)
        }

        let clampedMatchLen = min(matchLength, maxLength)
        let contextBudget = max(0, maxLength - clampedMatchLen)
        let leadingBudget = contextBudget / 2
        var windowStart = max(0, columnOffset - leadingBudget)
        var windowEnd = min(totalCount, windowStart + maxLength)
        if windowEnd - windowStart < maxLength {
            windowStart = max(0, windowEnd - maxLength)
        }
        if columnOffset + clampedMatchLen > windowEnd {
            windowEnd = min(totalCount, columnOffset + clampedMatchLen)
            windowStart = max(0, windowEnd - maxLength)
        }

        let startIdx = lineText.index(lineText.startIndex, offsetBy: windowStart)
        let endIdx = lineText.index(lineText.startIndex, offsetBy: windowEnd)
        var snippet = String(lineText[startIdx..<endIdx])
        var adjustedOffset = columnOffset - windowStart

        if windowStart > 0 {
            snippet = "…" + snippet
            adjustedOffset += 1
        }
        if windowEnd < totalCount {
            snippet += "…"
        }
        return (snippet, adjustedOffset, clampedMatchLen)
    }
}

/// Tracks inline modal presentation independently for `TerminalPane` and `AITerminalControlsOverlay`
/// so neither view can clear the other's active modal flag on `LiveSession`.
struct TerminalInlineModalState: Equatable, Sendable {
    var hasTerminalModalPresented: Bool = false
    var hasAIControlsModalPresented: Bool = false

    var hasInlineModalPresented: Bool {
        hasTerminalModalPresented || hasAIControlsModalPresented
    }
}

/// A terminal with its extra keys bar and hardware key commands; one per visible session.
/// The controller and bar live on the session; the pane is keyed by the bridge so a replaced
/// bridge rebuilds the terminal view.
struct TerminalPane: View {
    let live: LiveSession
    var terminalTabCount: Int = 1
    var isFocusedPane: Bool = true
    var explicitFocusSequence: UInt64 = 0
    var findTriggerSequence: UInt64 = 0
    var onFocusPane: (() -> Void)? = nil
    var onOpenGitDiff: (() -> Void)? = nil
    var onOpenDevPreview: (() -> Void)? = nil
    @Environment(AppLockManager.self) private var appLock
    @Environment(ProStore.self) private var proStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @AppStorage(AppearanceSettings.fontSizeKey) private var fontSize = AppearanceSettings.defaultFontSize
    @AppStorage(AppearanceSettings.fontFamilyKey) private var fontFamilyRaw = AppearanceSettings.defaultFontFamilyRaw
    @AppStorage(AppearanceSettings.cursorStyleKey) private var cursorStyleRaw = AppearanceSettings.defaultCursorStyleRaw
    @AppStorage(AppearanceSettings.hapticsKey) private var hapticsEnabled = AppearanceSettings.defaultHapticsEnabled
    @State private var isVisible = false
    @State private var inspectingSecurity = false
    @State private var hostWindow: UIWindow?
    @State private var zoomHUDText: String?
    @State private var zoomHUDTask: Task<Void, Never>?
    @State private var scene: UIWindowScene?
    @State private var ownsKeyboard = false
    @State private var isKeyboardOrAccessoryVisible = false
    @State private var aiComposerToggleSequence: UInt64 = 0
    @State private var showingPaywall = false
    @State private var showingQuickSnippets = false
    @State private var pendingMultilinePaste: String?
    @State private var isSearchVisible = false
    @State private var isSearchContextExpanded = true
    @State private var searchQuery = ""
    @State private var searchState = TerminalScrollbackSearcher()
    @State private var copiedSearchLineID: String?
    @State private var copyResetTask: Task<Void, Never>?
    @State private var inlineModalState = TerminalInlineModalState()
    @FocusState private var isSearchFieldFocused: Bool

    private var hasTerminalModalPresented: Bool {
        inspectingSecurity || showingPaywall || showingQuickSnippets
    }

    /// Defaults scrollback search match context to collapsed (`false`) in `verticalSizeClass == .compact`
    /// (`844×390` landscape) so terminal rows remain visible instead of being crushed to `0pt`.
    nonisolated static func shouldExpandSearchContextByDefault(isCompactVerticalSize: Bool) -> Bool {
        !isCompactVerticalSize
    }

    static var hasHardwareKeyboardAttached: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return GCKeyboard.coalesced != nil
        #endif
    }

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var fontFamily: TerminalFontFamily { TerminalFontFamily(rawValue: fontFamilyRaw) ?? .sfMono }
    private var cursorStyle: TerminalCursorStyle { TerminalCursorStyle(rawValue: cursorStyleRaw) ?? .block }
    private var showFloatingKeyDock: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        horizontalSizeClass == .compact
            && live.overlay == nil
            && !isKeyboardOrAccessoryVisible
        #else
        false
        #endif
    }

    var body: some View {
        let controller = live.controller
        ZStack {
            VStack(spacing: 0) {
                if live.overlay == nil, let a = live.algorithms, a.isPostQuantum == false, !live.quantumNoticeDismissed {
                    quantumNoticeBanner(algorithms: a)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task(id: live.id) {
                            try? await Task.sleep(for: .seconds(4))
                            while inspectingSecurity && !Task.isCancelled {
                                try? await Task.sleep(for: .milliseconds(250))
                            }
                            guard !Task.isCancelled, !live.quantumNoticeDismissed else { return }
                            if reduceMotion {
                                live.quantumNoticeDismissed = true
                            } else {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    live.quantumNoticeDismissed = true
                                }
                            }
                        }
                }

                if isSearchVisible, live.overlay == nil {
                    TerminalScrollbackSearchBar(
                        query: $searchQuery,
                        isFieldFocused: $isSearchFieldFocused,
                        isContextExpanded: $isSearchContextExpanded,
                        searchState: searchState,
                        theme: theme,
                        copiedMatchID: copiedSearchLineID,
                        onPrevious: { navigateSearchMatch(forward: false) },
                        onNext: { navigateSearchMatch(forward: true) },
                        onSelectCurrentMatch: {
                            if let match = searchState.currentMatch {
                                scrollToSearchMatch(match, dismissSoftwareKeyboard: true)
                            }
                        },
                        onCopyCurrentMatch: {
                            if let match = searchState.currentMatch {
                                copySearchMatchLine(match)
                            }
                        },
                        onDismiss: { dismissSearch() }
                    )
                    .padding(.horizontal, 8)
                    .padding(.vertical, verticalSizeClass == .compact ? 2 : 6)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                TerminalHostView(
                    io: live.bridge,
                    theme: theme,
                    fontSize: CGFloat(fontSize),
                    fontFamily: fontFamily,
                    cursorStyle: cursorStyle,
                    controller: controller,
                    accessoryView: live.bar,
                    keyCommands: appLock.isLocked ? [] : Self.terminalKeyCommands(tabCount: terminalTabCount),
                    autoFocus: isFocusedPane && live.shouldAutoFocus && live.overlay == nil && !appLock.isLocked && !isSearchVisible,
                    hapticsEnabled: hapticsEnabled,
                    onKeyCommand: appLock.isLocked ? nil : { [controller, appLock] command in
                        MainActor.assumeIsolated {
                            guard !appLock.isLocked else { return }
                            if command.input?.lowercased() == "f", command.modifierFlags == .command {
                                presentOrFocusSearch()
                                return
                            }
                            HardwareKeyCommands.handle(command, controller: controller)
                        }
                    },
                    onFontSizeChange: { newSize in
                        let updated = Double(newSize)
                        fontSize = updated
                        showZoomHUD(for: updated)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(minHeight: verticalSizeClass == .compact ? 64 : 44)
                .layoutPriority(1)
                .simultaneousGesture(
                    TapGesture().onEnded {
                        live.recordTerminalFocusInteraction()
                        onFocusPane?()
                    }
                )

                if proStore.isProUnlocked, live.showAIAgentControls, live.overlay == nil {
                    AITerminalControlsOverlay(
                        live: live,
                        theme: theme,
                        composerToggleSequence: aiComposerToggleSequence,
                        isCompactDockActive: showFloatingKeyDock,
                        onOpenGitDiff: onOpenGitDiff,
                        onOpenDevPreview: onOpenDevPreview,
                        onInlineModalPresentationChanged: { isPresented in
                            inlineModalState.hasAIControlsModalPresented = isPresented
                            live.hasInlineModalPresented = inlineModalState.hasInlineModalPresented
                        }
                    )
                }

                if showFloatingKeyDock {
                    CalmTerminalFloatingDock(
                        live: live,
                        theme: theme,
                        isKeyboardActive: isKeyboardOrAccessoryVisible,
                        onToggleKeyboard: {
                            toggleSoftwareKeyboard()
                        },
                        onTriggerAI: {
                            triggerAIComposer()
                        },
                        onOpenSnippets: {
                            showingQuickSnippets = true
                        },
                        onRequestMultilinePaste: { text in
                            pendingMultilinePaste = text
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            if let zoomHUDText, live.overlay == nil {
                Text(zoomHUDText)
                    .font(.subheadline.monospaced().weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(theme.isDark ? 0.16 : 0.12), lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(theme.isDark ? 0.35 : 0.12), radius: 10, x: 0, y: 4)
                    .padding(.top, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .accessibilityLabel("Font size \(zoomHUDText)")
            }

            if let overlay = live.overlay { overlay }
        }
        .background(
            (theme.isDark ? Color(red: 12 / 255, green: 14 / 255, blue: 17 / 255) : theme.backgroundColor)
                .ignoresSafeArea(.container, edges: .bottom)
        )
        .sheet(isPresented: $showingPaywall) {
            ProPaywallView()
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(theme.accentColor)
        }
        .sheet(isPresented: $showingQuickSnippets) {
            SnippetDrawerView { snippet in
                live.controller.send(snippet.payloadBytes)
            }
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(theme.accentColor)
        }
        .alert(
            "Paste Multiple Lines?",
            isPresented: Binding(
                get: { pendingMultilinePaste != nil },
                set: { if !$0 { pendingMultilinePaste = nil } }
            ),
            presenting: pendingMultilinePaste
        ) { text in
            Button("Cancel", role: .cancel) {
                pendingMultilinePaste = nil
            }
            Button("Paste", role: .destructive) {
                pendingMultilinePaste = nil
                live.controller.send(Array(text.utf8))
            }
        } message: { text in
            let lineCount = max(2, text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count)
            Text("This text contains \(lineCount) lines and may immediately execute commands in your shell.")
        }
        .background(WindowReader(window: $hostWindow))
        .background(SceneReader(scene: $scene))
        .id(ObjectIdentifier(live.bridge))
        .onAppear {
            isVisible = true
            live.terminalAppeared()
            inlineModalState.hasTerminalModalPresented = hasTerminalModalPresented
            live.hasInlineModalPresented = inlineModalState.hasInlineModalPresented
            syncExtraKeysBar()
        }
        .onDisappear {
            isVisible = false
            ownsKeyboard = false
            isKeyboardOrAccessoryVisible = false
            isSearchFieldFocused = false
            live.terminalDisappeared()
            inlineModalState = TerminalInlineModalState()
            live.hasInlineModalPresented = false
            zoomHUDTask?.cancel()
            zoomHUDTask = nil
            copyResetTask?.cancel()
            copyResetTask = nil
        }
        .onChange(of: hasTerminalModalPresented) { _, isPresented in
            inlineModalState.hasTerminalModalPresented = isPresented
            live.hasInlineModalPresented = inlineModalState.hasInlineModalPresented
        }
        .onChange(of: findTriggerSequence) { _, _ in
            guard isVisible, !appLock.isLocked else { return }
            presentOrFocusSearch()
        }
        .onChange(of: searchQuery) { _, newValue in
            refreshScrollbackLinesIfNeeded()
            searchState.updateQuery(newValue)
            if let match = searchState.currentMatch {
                if verticalSizeClass == .compact {
                    isSearchContextExpanded = false
                }
                _ = live.controller.scrollToBufferRow(match.lineIndex, animated: !reduceMotion)
            }
        }
        .onChange(of: verticalSizeClass) { _, newClass in
            if newClass == .compact {
                isSearchContextExpanded = false
            }
        }
        .task(id: isSearchVisible) {
            guard isSearchVisible else { return }
            while !Task.isCancelled && isSearchVisible {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled, isSearchVisible else { break }
                refreshScrollbackLinesIfNeeded()
            }
        }
        .onChange(of: isFocusedPane) { _, focused in
            if focused, !appLock.isLocked {
                focusTerminalIfNeeded(onlyIfKeyboardActiveOrHardwareAttached: true)
            }
        }
        .onChange(of: explicitFocusSequence) { _, _ in
            if isFocusedPane, !appLock.isLocked {
                focusTerminalIfNeeded(onlyIfKeyboardActiveOrHardwareAttached: true)
            }
        }
        .onChange(of: hostWindow) { _, newWindow in
            if newWindow != nil, isFocusedPane, live.shouldAutoFocus, !appLock.isLocked {
                focusTerminalIfNeeded()
            }
        }
        .onChange(of: live.shouldAutoFocus) { _, autoFocus in
            if isFocusedPane, autoFocus, !appLock.isLocked {
                focusTerminalIfNeeded()
            }
        }
        .onChange(of: appLock.isLocked) { _, isLocked in
            if isLocked {
                ownsKeyboard = false
                isKeyboardOrAccessoryVisible = false
                isSearchFieldFocused = false
                isSearchVisible = false
                live.controller.dismissKeyboard()
            }
        }
        .onChange(of: themeName) { _, _ in syncExtraKeysBar() }
        .onChange(of: hapticsEnabled) { _, _ in syncExtraKeysBar() }
        .onChange(of: live.connectionStatus) { _, status in
            if status == .connected {
                live.dispatchPendingLaunchCommandIfReady()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            let frameHeight = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.height ?? 0
            if frameHeight > 20 || live.bar.window != nil {
                isKeyboardOrAccessoryVisible = true
            }
            DispatchQueue.main.async {
                if isVisible, live.overlay == nil, !inspectingSecurity, !appLock.isLocked, live.bar.window != nil {
                    ownsKeyboard = true
                    isKeyboardOrAccessoryVisible = true
                    live.recordTerminalFocusInteraction()
                    onFocusPane?()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { note in
            let frameHeight = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.height ?? 0
            if frameHeight > 20 || live.bar.window != nil {
                isKeyboardOrAccessoryVisible = true
            }
            if isVisible, live.overlay == nil, !inspectingSecurity, !appLock.isLocked {
                if live.bar.window != nil {
                    ownsKeyboard = true
                    live.shouldAutoFocus = true
                    live.recordTerminalFocusInteraction()
                    onFocusPane?()
                } else {
                    ownsKeyboard = false
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardOrAccessoryVisible = false
            if isVisible, live.bar.window != nil {
                ownsKeyboard = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            isKeyboardOrAccessoryVisible = false
            let owned = ownsKeyboard
            ownsKeyboard = false
            DispatchQueue.main.async {
                guard isVisible,
                      owned,
                      !appLock.isLocked,
                      live.overlay == nil,
                      !inspectingSecurity,
                      !hasPresentedModal,
                      scene == nil || scene?.activationState == .foregroundActive else {
                    return
                }
                live.shouldAutoFocus = false
            }
        }
    }

    private func toggleSoftwareKeyboard() {
        AppHaptics.impact(.light)
        if isKeyboardOrAccessoryVisible {
            live.shouldAutoFocus = false
            live.controller.dismissKeyboard()
        } else {
            live.shouldAutoFocus = true
            focusTerminalIfNeeded(onlyIfKeyboardActiveOrHardwareAttached: false)
        }
    }

    private func triggerAIComposer() {
        AppHaptics.impact(.light)
        guard proStore.isProUnlocked else {
            showingPaywall = true
            return
        }
        if !live.showAIAgentControls {
            live.showAIAgentControls = true
            DispatchQueue.main.async {
                aiComposerToggleSequence &+= 1
            }
        } else {
            aiComposerToggleSequence &+= 1
        }
    }

    static func terminalKeyCommands(tabCount: Int = 1) -> [UIKeyCommand] {
        var list = HardwareKeyCommands.commands(action: TerminalHostView.keyCommandAction).filter { command in
            if command.modifierFlags == .command,
               let input = command.input,
               let number = Int(input),
               (1...9).contains(number) {
                return tabCount > 1 && number <= tabCount
            }
            return true
        }
        let find = UIKeyCommand(
            title: "Find in Scrollback",
            action: TerminalHostView.keyCommandAction,
            input: "f",
            modifierFlags: .command
        )
        find.wantsPriorityOverSystemBehavior = true
        list.append(find)
        return list
    }

    private func extractScrollbackLines() -> [String] {
        let controllerLines = live.controller.scrollbackLines()
        if !controllerLines.isEmpty {
            return controllerLines
        }
        return TerminalScrollbackSearcher.lines(fromRawOutput: live.bridge.bufferedOutputText())
    }

    private func refreshScrollbackLinesIfNeeded() {
        searchState.updateLines(extractScrollbackLines())
    }

    private func presentOrFocusSearch() {
        AppHaptics.impact(.light)
        onFocusPane?()
        live.controller.dismissKeyboard()
        refreshScrollbackLinesIfNeeded()
        if !isSearchVisible {
            isSearchContextExpanded = Self.shouldExpandSearchContextByDefault(
                isCompactVerticalSize: verticalSizeClass == .compact
            )
            if reduceMotion {
                isSearchVisible = true
            } else {
                withAnimation(.easeOut(duration: 0.18)) {
                    isSearchVisible = true
                }
            }
            if let match = searchState.currentMatch {
                _ = live.controller.scrollToBufferRow(match.lineIndex, animated: !reduceMotion)
            }
        }
        Task { @MainActor in
            isSearchFieldFocused = true
        }
    }

    private func dismissSearch() {
        AppHaptics.impact(.light)
        isSearchFieldFocused = false
        if reduceMotion {
            isSearchVisible = false
        } else {
            withAnimation(.easeInOut(duration: 0.16)) {
                isSearchVisible = false
            }
        }
        Task { @MainActor in
            focusTerminalIfNeeded(onlyIfKeyboardActiveOrHardwareAttached: true)
        }
    }

    private func navigateSearchMatch(forward: Bool) {
        refreshScrollbackLinesIfNeeded()
        let target = forward ? searchState.selectNext() : searchState.selectPrevious()
        guard let target else {
            AppHaptics.notify(.warning)
            return
        }
        AppHaptics.impact(.light)
        if verticalSizeClass == .compact {
            isSearchContextExpanded = false
        }
        _ = live.controller.scrollToBufferRow(target.lineIndex, animated: !reduceMotion)
    }

    private func scrollToSearchMatch(_ match: TerminalScrollbackSearcher.Match, dismissSoftwareKeyboard: Bool) {
        AppHaptics.impact(.light)
        onFocusPane?()
        if dismissSoftwareKeyboard && !Self.hasHardwareKeyboardAttached {
            isSearchFieldFocused = false
        }
        if verticalSizeClass == .compact {
            isSearchContextExpanded = false
        }
        let scrolled = live.controller.scrollToBufferRow(match.lineIndex, animated: !reduceMotion)
        if !scrolled {
            copySearchMatchLine(match)
        }
    }

    private func copySearchMatchLine(_ match: TerminalScrollbackSearcher.Match) {
        UIPasteboard.general.string = match.lineText
        AppHaptics.notify(.success)
        copiedSearchLineID = match.id
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            if copiedSearchLineID == match.id {
                copiedSearchLineID = nil
            }
        }
    }

    private func focusTerminalIfNeeded(onlyIfKeyboardActiveOrHardwareAttached: Bool = false) {
        guard isVisible,
              isFocusedPane,
              !appLock.isLocked,
              !isSearchFieldFocused,
              live.overlay == nil,
              !inspectingSecurity,
              !hasPresentedModal,
              let hostWindow,
              let terminalView = Self.findTerminalView(in: hostWindow, matchingAccessory: live.bar) else {
            return
        }
        if onlyIfKeyboardActiveOrHardwareAttached {
            let shouldFocus = live.shouldAutoFocus
                || Self.hasHardwareKeyboardAttached
                || Self.hasFirstResponderTerminal(in: hostWindow)
            guard shouldFocus else { return }
        }
        live.shouldAutoFocus = true
        guard !terminalView.isFirstResponder else { return }
        _ = terminalView.becomeFirstResponder()
        live.recordTerminalFocusInteraction()
    }

    private static func hasFirstResponderTerminal(in view: UIView) -> Bool {
        if view.isFirstResponder, view.inputAccessoryView != nil {
            return true
        }
        return view.subviews.contains { hasFirstResponderTerminal(in: $0) }
    }

    private static func findTerminalView(in view: UIView, matchingAccessory bar: UIView) -> UIView? {
        if view.inputAccessoryView === bar, view.canBecomeFirstResponder {
            return view
        }
        for subview in view.subviews {
            if let match = findTerminalView(in: subview, matchingAccessory: bar) {
                return match
            }
        }
        return nil
    }

    private func quantumNoticeBanner(algorithms: NegotiatedAlgorithms) -> some View {
        HStack(spacing: 8) {
            Button {
                AppHaptics.impact(.light)
                inspectingSecurity = true
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.orange)
                        .accessibilityHidden(true)

                    Text("Not quantum-safe. Server offered \(algorithms.kex).")
                        .font(.footnote)
                        .foregroundStyle(theme.foregroundColor)
                        .multilineTextAlignment(.leading)

                    Spacer(minLength: 4)
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Connection security warning: Not quantum-safe. Tap for algorithm details.")
            .popover(isPresented: $inspectingSecurity) {
                ConnectionSecuritySheet(title: live.title, algorithms: algorithms)
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            }

            Button {
                AppHaptics.impact(.light)
                live.quantumNoticeDismissed = true
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.secondaryForegroundColor)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss quantum-safety warning")
        }
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .background(
            Color.orange.opacity(theme.isDark ? 0.14 : 0.10),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.orange.opacity(0.38), lineWidth: 1)
        )
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var hasPresentedModal: Bool {
        let windows: [UIWindow]
        if let scene {
            windows = scene.windows
        } else {
            windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
        }
        return windows.contains { $0.isKeyWindow && $0.rootViewController?.presentedViewController != nil }
    }

    private func syncExtraKeysBar() {
        let controller = live.controller
        live.bar.apply(theme: theme)
        live.bar.hapticsEnabled = hapticsEnabled
        live.bar.onDismissKeyboard = { [weak controller, weak live] in
            live?.shouldAutoFocus = false
            controller?.dismissKeyboard()
        }
    }

    private func showZoomHUD(for size: Double) {
        zoomHUDTask?.cancel()
        let formatted = AppearanceSettings.formattedFontSize(size)
        if reduceMotion {
            zoomHUDText = formatted
        } else {
            withAnimation(.easeOut(duration: 0.15)) {
                zoomHUDText = formatted
            }
        }
        zoomHUDTask = Task {
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }
            if reduceMotion {
                zoomHUDText = nil
            } else {
                withAnimation(.easeInOut(duration: 0.25)) {
                    zoomHUDText = nil
                }
            }
        }
    }
}

/// Content of a window opened for one session (`WindowGroup(for: UUID.self)`).
struct SessionSceneView: View {
    static let windowGroupID = "session"
    let id: UUID?

    /// Parses both `termapp://` and `ambertty://` external URLs into `TermAppDeepLink`.
    nonisolated static func parseExternalDeepLink(_ url: URL) -> TermAppDeepLink? {
        if let direct = TermAppDeepLink.parse(url) {
            return direct
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "ambertty" else {
            return nil
        }
        components.scheme = TermAppDeepLink.scheme
        guard let normalizedURL = components.url else { return nil }
        return TermAppDeepLink.parse(normalizedURL)
    }
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(SessionManager.self) private var manager
    @Environment(AppLockManager.self) private var appLock
    @Environment(ProStore.self) private var proStore
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @AppStorage(AppearanceSettings.fontSizeKey) private var fontSize = AppearanceSettings.defaultFontSize
    @State private var windowID = UUID()
    @State private var scene: UIWindowScene?
    /// Set once this window has asked to close; it then never claims a session again.
    @State private var dismissing = false
    @State private var inspectingSecurity = false
    @State private var activeToolSheet: SessionToolSheet?
    @State private var confirmingClose = false
    @State private var findTriggerSequence: UInt64 = 0

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }

    private var ownedLiveSession: LiveSession? {
        guard !dismissing, let id, let live = manager.session(id: id),
              live.windowID == windowID || live.windowID == nil else {
            return nil
        }
        return live
    }

    private var isModalOverTerminal: Bool {
        activeToolSheet != nil || inspectingSecurity
    }

    private var isModalFree: Bool {
        activeToolSheet == nil && !inspectingSecurity && !confirmingClose && !appLock.isLocked
    }

    var body: some View {
        Group {
            if dismissing {
                Color.clear // closing: never the terminal, never a placeholder
            } else if let id, let live = manager.session(id: id) {
                Group {
                    // Render only while this window owns the session, so two windows never run
                    // terminals on one bridge (or share its accessory bar), even for a moment.
                    if live.windowID == windowID || live.windowID == nil {
                        VStack(spacing: 0) {
                            windowHeaderBar(for: live)
                            TerminalPane(
                                live: live,
                                findTriggerSequence: findTriggerSequence,
                                onOpenGitDiff: { openGitDiffShortcut(for: live) },
                                onOpenDevPreview: { openDevServerPreviewShortcut(for: live) }
                            )
                        }
                    } else {
                        ContentUnavailableView {
                            Label("Shown in another window", systemImage: "rectangle.on.rectangle")
                        } actions: {
                            Button("Close Window") { dismissSelf() }
                        }
                    }
                }
                .onAppear {
                    if !dismissing {
                        manager.show(live.id, in: windowID)
                        live.hasModalSheetPresented = isModalOverTerminal
                    }
                }
                .onDisappear {
                    if live.windowID == windowID {
                        live.hasModalSheetPresented = false
                    }
                }
                .onChange(of: live.windowID) { _, w in
                    if dismissing { return }
                    if w == nil {
                        manager.show(live.id, in: windowID) // detached to reopen here: claim it
                    } else if w != windowID {
                        live.hasModalSheetPresented = false
                        dismissSelf() // another window took the session
                    }
                }
                .onChange(of: isModalOverTerminal) { _, isPresented in
                    if !dismissing, live.windowID == windowID {
                        live.hasModalSheetPresented = isPresented
                    }
                }
                .alert(
                    "Close active session?",
                    isPresented: $confirmingClose
                ) {
                    if live.ephemeralHost != nil {
                        Button("Save Host") {
                            manager.saveEphemeralHost(for: live.id, in: modelContext)
                        }
                    }
                    Button("Close Session", role: .destructive) { closeWindow() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Closing this window will disconnect the active SSH session for \(live.title).")
                }
            } else {
                ContentUnavailableView {
                    Label("Session ended", systemImage: "terminal")
                } actions: {
                    Button("Close Window") { dismissSelf() }
                }
            }
        }
        .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
        .tint(theme.accentColor)
        .modifier(PrivacyBlurModifier())
        .sessionToolSheets(item: $activeToolSheet, theme: theme)
        .onAppear {
            ReconnectCoordinator.bindAppLock(appLock)
        }
        .onChange(of: appLock.isLocked) { _, _ in
            ReconnectCoordinator.bindAppLock(appLock)
        }
        .onOpenURL { url in
            if let link = Self.parseExternalDeepLink(url) {
                DeepLinkRouter.shared.enqueue(link)
            }
        }
        .background(SceneReader(scene: $scene))
        .onChange(of: scene) { _, s in
            if dismissing, let s { UIApplication.shared.requestSceneSessionDestruction(s.session, options: nil) }
        }
        .background {
            if let scene, isModalFree {
                SceneNotifications(
                    scene: scene,
                    onNewTab: { requestNewTabInMainWindow() },
                    onCloseTab: { requestCloseWindow() },
                    onFindInScrollback: {
                        guard ownedLiveSession != nil else { return }
                        findTriggerSequence &+= 1
                    },
                    onClearTerminal: {
                        ownedLiveSession?.controller.clear()
                    }
                )
            }
        }
        .background { keyboardShortcutsLayer }
    }

    private func windowHeaderBar(for live: LiveSession) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    ConnectionStatusDot(status: live.connectionStatus, size: 8, glow: live.connectionStatus == .connected)
                    Text(live.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.foregroundColor)
                        .lineLimit(1)
                    AgentActivityBadge(state: live.agentActivityState)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    theme.isDark
                        ? Color(red: 19 / 255, green: 22 / 255, blue: 27 / 255)
                        : theme.accentColor.opacity(0.16),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            theme.isDark
                                ? Color(red: 36 / 255, green: 41 / 255, blue: 51 / 255)
                                : theme.accentColor.opacity(0.45),
                            lineWidth: 1
                        )
                )
                .accessibilityElement(children: .combine)
                .accessibilityLabel(live.title)
                .accessibilityValue(live.connectionStatus.accessibilityLabel)

                Spacer(minLength: 8)

                HStack(spacing: 2) {
                    SessionToolsMenu(
                        live: live,
                        isProUnlocked: proStore.isProUnlocked,
                        foregroundColor: theme.foregroundColor,
                        onFindInScrollback: {
                            findTriggerSequence &+= 1
                        },
                        onCloseSession: {
                            requestCloseWindow()
                        }
                    ) { tool in
                        activeToolSheet = tool
                    }

                    if horizontalSizeClass != .compact, let algorithms = live.algorithms {
                        Button {
                            AppHaptics.impact(.light)
                            inspectingSecurity = true
                        } label: {
                            Image(systemName: algorithms.isPostQuantum ? "lock.shield.fill" : "lock.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(algorithms.isPostQuantum ? Color.green : Color.orange)
                                .minTapTarget()
                        }
                        .accessibilityLabel(algorithms.isPostQuantum ? "Connection security: Post-quantum" : "Connection security: Classical")
                        .popover(isPresented: $inspectingSecurity) {
                            ConnectionSecuritySheet(title: live.title, algorithms: algorithms)
                                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                        }
                    }

                    Button {
                        mergeBackToMainWindow()
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.foregroundColor)
                            .minTapTarget()
                    }
                    .accessibilityLabel("Merge Back to Main Window")

                    Button {
                        AppHaptics.impact(.light)
                        requestCloseWindow()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.secondaryForegroundColor)
                            .minTapTarget()
                    }
                    .accessibilityLabel("Close \(live.title)")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)

            if !theme.isDark {
                Rectangle()
                    .fill(Color.black.opacity(0.12))
                    .frame(height: 0.5)
            }
        }
        .background(
            (theme.isDark ? Color(red: 12 / 255, green: 14 / 255, blue: 17 / 255) : theme.backgroundColor)
                .ignoresSafeArea(.container, edges: .top)
        )
    }

    private func mergeBackToMainWindow() {
        guard !dismissing, let id else { return }
        AppHaptics.impact(.light)
        manager.session(id: id)?.hasModalSheetPresented = false
        dismissSelf()
        manager.requestMergeBack(id)
    }

    private func requestNewTabInMainWindow() {
        guard activeToolSheet == nil, !inspectingSecurity, !confirmingClose else { return }
        AppHaptics.impact(.light)
        manager.requestNewTabInMainWindow()
        let hasOtherScene = UIApplication.shared.connectedScenes.contains { $0 !== scene }
        if !hasOtherScene {
            UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil)
        }
    }

    private func adjustFontSize(by delta: Double) {
        fontSize = SessionFontShortcuts.adjustedFontSize(from: fontSize, delta: delta)
        AppHaptics.impact(.light)
    }

    private func resetFontSize() {
        fontSize = AppearanceSettings.defaultFontSize
        AppHaptics.impact(.light)
    }

    private func openGitDiffShortcut(for live: LiveSession) {
        guard activeToolSheet == nil,
              !inspectingSecurity,
              !confirmingClose,
              let sheet = SessionToolSheet.gitDiff(for: live, isProUnlocked: proStore.isProUnlocked) else {
            return
        }
        AppHaptics.impact(.light)
        activeToolSheet = sheet
    }

    private func openDevServerPreviewShortcut(for live: LiveSession) {
        guard activeToolSheet == nil,
              !inspectingSecurity,
              !confirmingClose,
              let sheet = SessionToolSheet.devServerPreview(for: live, isProUnlocked: proStore.isProUnlocked) else {
            return
        }
        AppHaptics.impact(.light)
        activeToolSheet = sheet
    }

    @ViewBuilder
    private var keyboardShortcutsLayer: some View {
        let modalFree = activeToolSheet == nil && !inspectingSecurity && !confirmingClose && !appLock.isLocked
        ZStack {
            if let live = ownedLiveSession, modalFree {
                SessionShortcutButton("Hosts Quick Connect", key: "t", modifiers: .command) {
                    requestNewTabInMainWindow()
                }
                SessionShortcutButton("Close Window", key: "w", modifiers: .command) {
                    requestCloseWindow()
                }
                SessionShortcutButton("Increase Font Size", key: "=", modifiers: .command) {
                    adjustFontSize(by: 1)
                }
                SessionShortcutButton("", key: "+", modifiers: .command) {
                    adjustFontSize(by: 1)
                }
                SessionShortcutButton("", key: "+", modifiers: [.command, .shift]) {
                    adjustFontSize(by: 1)
                }
                SessionShortcutButton("Decrease Font Size", key: "-", modifiers: .command) {
                    adjustFontSize(by: -1)
                }
                SessionShortcutButton("Reset Font Size", key: "0", modifiers: .command) {
                    resetFontSize()
                }
                SessionShortcutButton("Find in Scrollback", key: "f", modifiers: .command) {
                    findTriggerSequence &+= 1
                }
                SessionShortcutButton("Clear Terminal", key: "k", modifiers: [.command, .shift]) {
                    live.controller.clear()
                }
                SessionShortcutButton("Git Diff Inspector", key: "d", modifiers: [.command, .shift]) {
                    openGitDiffShortcut(for: live)
                }
                SessionShortcutButton("Dev Server Preview", key: "p", modifiers: [.command, .shift]) {
                    openDevServerPreviewShortcut(for: live)
                }
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func requestCloseWindow() {
        if let id, let live = manager.session(id: id) {
            live.controller.dismissKeyboard()
            if live.connectionStatus == .connected {
                confirmingClose = true
                return
            }
        }
        closeWindow()
    }

    private func closeWindow() {
        confirmingClose = false
        // The window that owns the session (or renders it unclaimed) ends it; a non-owner just closes itself.
        if !dismissing, let id, let live = manager.session(id: id), live.windowID == windowID || live.windowID == nil {
            live.controller.dismissKeyboard()
            manager.close(id)
        }
        dismissSelf()
    }

    /// Closes exactly this window by destroying its own scene. Never closes by value: another
    /// window can show the same session id. If the scene is not known yet, the close happens as
    /// soon as it is (see `onChange(of: scene)`).
    private func dismissSelf() {
        dismissing = true
        if let scene { UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil) }
    }
}

/// Observes HardwareKeyCommands and menu-bar window-scoped notifications for this secondary scene.
private struct SceneNotifications: View {
    let scene: UIWindowScene
    let onNewTab: () -> Void
    let onCloseTab: () -> Void
    let onFindInScrollback: () -> Void
    let onClearTerminal: () -> Void
    private let center = NotificationCenter.default

    var body: some View {
        Color.clear
            .onReceive(center.publisher(for: .termNewTab, object: scene)) { _ in onNewTab() }
            .onReceive(center.publisher(for: .termCloseTab, object: scene)) { _ in onCloseTab() }
            .onReceive(center.publisher(for: .termFindInScrollback, object: scene)) { _ in onFindInScrollback() }
            .onReceive(center.publisher(for: .termClearTerminal, object: scene)) { _ in onClearTerminal() }
            .allowsHitTesting(false)
    }
}

/// Finds the `UIWindow` hosting this view so split focus can target the pane's terminal view.
private struct WindowReader: UIViewRepresentable {
    @Binding var window: UIWindow?

    final class Probe: UIView {
        var onWindow: ((UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindow?(window)
        }
    }

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.onWindow = { newWindow in
            DispatchQueue.main.async {
                window = newWindow
            }
        }
        return view
    }

    func updateUIView(_ uiView: Probe, context: Context) {}
}

/// Floating Smoked Carbon (`#13161B` fill, `#242933` hairline border) scrollback search bar and collapsible match-context strip.
private struct TerminalScrollbackSearchBar: View {
    @Binding var query: String
    var isFieldFocused: FocusState<Bool>.Binding
    @Binding var isContextExpanded: Bool
    let searchState: TerminalScrollbackSearcher
    let theme: TerminalTheme
    let copiedMatchID: String?
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onSelectCurrentMatch: () -> Void
    let onCopyCurrentMatch: () -> Void
    let onDismiss: () -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var isCompactHeight: Bool { verticalSizeClass == .compact }

    private static let smokedCarbonFill = Color(red: 0x13 / 255.0, green: 0x16 / 255.0, blue: 0x1B / 255.0)
    private static let smokedCarbonBorder = Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
    private static let warmAmber = Color(red: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0)

    private var barFill: Color {
        theme.isDark ? Self.smokedCarbonFill : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var barBorder: Color {
        theme.isDark ? Self.smokedCarbonBorder : Color.black.opacity(0.12)
    }

    private var inputPillFill: Color {
        theme.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.04)
    }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            topControlsRow

            if let match = searchState.currentMatch {
                Rectangle()
                    .fill(barBorder)
                    .frame(height: 0.5)

                matchContextSection(for: match)
            }
        }
        .frame(maxWidth: 560)
        .background(barFill, in: cardShape)
        .overlay(cardShape.strokeBorder(barBorder, lineWidth: 1))
        .shadow(color: Color.black.opacity(theme.isDark ? 0.45 : 0.14), radius: 14, x: 0, y: 6)
        .background {
            ZStack {
                Button("Dismiss Search", action: onDismiss)
                    .keyboardShortcut(.escape, modifiers: [])
                if !searchState.matches.isEmpty {
                    Button("Next Match", action: onNext)
                        .keyboardShortcut("g", modifiers: .command)
                    Button("Previous Match", action: onPrevious)
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                }
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var topControlsRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isFieldFocused.wrappedValue ? Self.warmAmber : theme.secondaryForegroundColor)
                    .accessibilityHidden(true)

                TextField("Find in scrollback…", text: $query)
                    .font(.system(size: 13.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(theme.foregroundColor)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused(isFieldFocused)
                    .onSubmit(onNext)
                    .accessibilityLabel("Find in scrollback")

                if !query.isEmpty {
                    Text(searchState.matchCountDisplay)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(searchState.matches.isEmpty ? theme.secondaryForegroundColor : Self.warmAmber)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (searchState.matches.isEmpty
                                ? Color.primary.opacity(theme.isDark ? 0.08 : 0.06)
                                : Self.warmAmber.opacity(theme.isDark ? 0.16 : 0.12)),
                            in: Capsule()
                        )
                        .fixedSize()
                        .accessibilityLabel(
                            searchState.matches.isEmpty
                                ? "0 matches"
                                : "Match \(searchState.matchCountDisplay)"
                        )
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, isCompactHeight ? 4 : 7)
            .frame(minWidth: 0, maxWidth: .infinity)
            .background(inputPillFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isFieldFocused.wrappedValue ? Self.warmAmber.opacity(0.55) : barBorder,
                        lineWidth: 0.75
                    )
            )

            HStack(spacing: 0) {
                Button(action: onPrevious) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(
                            searchState.matches.isEmpty
                                ? theme.secondaryForegroundColor.opacity(0.4)
                                : theme.foregroundColor
                        )
                        .frame(width: 30, height: isCompactHeight ? 28 : 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(searchState.matches.isEmpty)
                .accessibilityLabel("Previous match")

                Button(action: onNext) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(
                            searchState.matches.isEmpty
                                ? theme.secondaryForegroundColor.opacity(0.4)
                                : theme.foregroundColor
                        )
                        .frame(width: 30, height: isCompactHeight ? 28 : 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(searchState.matches.isEmpty)
                .accessibilityLabel("Next match")

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(theme.secondaryForegroundColor)
                        .frame(width: 30, height: isCompactHeight ? 28 : 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close search")
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, isCompactHeight ? 3 : 6)
    }

    private func matchContextSection(for match: TerminalScrollbackSearcher.Match) -> some View {
        let isCopied = copiedMatchID == match.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    AppHaptics.impact(.light)
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isContextExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isContextExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Line \(match.lineNumber)")
                            .font(.caption2.monospaced().weight(.semibold))
                        if !isContextExpanded {
                            Text(match.previewText)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(theme.secondaryForegroundColor)
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(Self.warmAmber)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isContextExpanded ? "Collapse match context" : "Expand match context")

                Spacer(minLength: 4)

                Button(action: onCopyCurrentMatch) {
                    HStack(spacing: 4) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                        Text(isCopied ? "Copied" : "Copy")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(isCopied ? Color.green : theme.secondaryForegroundColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCopied ? "Copied matched line" : "Copy matched line")
            }
            .padding(.horizontal, 10)

            if isContextExpanded {
                Button(action: onSelectCurrentMatch) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let prev = match.previousLineText {
                            contextRow(
                                lineNumber: match.lineNumber - 1,
                                text: prev,
                                primaryRange: nil,
                                isMatchedLine: false
                            )
                        }

                        contextRow(
                            lineNumber: match.lineNumber,
                            text: match.previewText,
                            primaryRange: match.highlightRangeInPreview,
                            isMatchedLine: true
                        )

                        if let next = match.nextLineText {
                            contextRow(
                                lineNumber: match.lineNumber + 1,
                                text: next,
                                primaryRange: nil,
                                isMatchedLine: false
                            )
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Jump to match on line \(match.lineNumber)")
            }
        }
    }

    private func contextRow(
        lineNumber: Int,
        text: String,
        primaryRange: Range<String.Index>?,
        isMatchedLine: Bool
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(lineNumber)")
                .font(.system(size: 10.5, weight: isMatchedLine ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(
                    isMatchedLine
                        ? Self.warmAmber
                        : theme.secondaryForegroundColor.opacity(0.6)
                )
                .frame(minWidth: 28, alignment: .trailing)

            Text(
                highlightedLine(
                    text: text,
                    primaryRange: primaryRange,
                    isMatchedLine: isMatchedLine
                )
            )
            .font(.system(size: 11.5, weight: .regular, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 6)
        .background(
            isMatchedLine
                ? Self.warmAmber.opacity(theme.isDark ? 0.08 : 0.07)
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
        )
        .overlay(alignment: .leading) {
            if isMatchedLine {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Self.warmAmber)
                    .frame(width: 2)
                    .padding(.vertical, 2)
            }
        }
    }

    private func highlightedLine(
        text: String,
        primaryRange: Range<String.Index>?,
        isMatchedLine: Bool
    ) -> AttributedString {
        guard !text.isEmpty else {
            return AttributedString(" ")
        }
        let baseColor = isMatchedLine
            ? theme.foregroundColor
            : theme.secondaryForegroundColor.opacity(0.78)
        var attributed = AttributedString(text)
        attributed.foregroundColor = baseColor

        if !query.isEmpty {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let found = text.range(
                      of: query,
                      options: [.caseInsensitive],
                      range: searchStart..<text.endIndex
                  ) {
                if found.isEmpty {
                    searchStart = text.index(after: searchStart)
                    continue
                }
                if let lower = AttributedString.Index(found.lowerBound, within: attributed),
                   let upper = AttributedString.Index(found.upperBound, within: attributed) {
                    let isPrimary = (primaryRange == found)
                    attributed[lower..<upper].foregroundColor = Self.warmAmber
                    attributed[lower..<upper].backgroundColor = Self.warmAmber.opacity(
                        isPrimary ? 0.28 : (isMatchedLine ? 0.16 : 0.10)
                    )
                    if isPrimary {
                        attributed[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
                    }
                }
                searchStart = found.upperBound
            }
        }

        if let primaryRange,
           let lower = AttributedString.Index(primaryRange.lowerBound, within: attributed),
           let upper = AttributedString.Index(primaryRange.upperBound, within: attributed) {
            attributed[lower..<upper].foregroundColor = Self.warmAmber
            attributed[lower..<upper].backgroundColor = Self.warmAmber.opacity(0.28)
            attributed[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
        }

        return attributed
    }
}

/// Herdr-style floating dual-pill bottom key dock for compact iOS terminals.
struct CalmTerminalFloatingDock: View {
    let live: LiveSession
    let theme: TerminalTheme
    let isKeyboardActive: Bool
    let onToggleKeyboard: () -> Void
    let onTriggerAI: () -> Void
    let onOpenSnippets: () -> Void
    let onRequestMultilinePaste: (String) -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var currentPage = 0
    @State private var ctrlActive = false
    @State private var altActive = false
    @State private var showArrowPad = false
    @State private var lastArrowStepOffset: CGPoint = .zero

    private var isCompactHeight: Bool { verticalSizeClass == .compact }
    private var keyRowHeight: CGFloat { isCompactHeight ? 26 : 32 }

    private var pillFill: Color {
        theme.isDark
            ? Color(red: 19 / 255, green: 22 / 255, blue: 27 / 255)
            : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var pillBorder: Color {
        theme.isDark
            ? Color(red: 36 / 255, green: 41 / 255, blue: 51 / 255)
            : Color.black.opacity(0.10)
    }

    private var warmAmber: Color {
        Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255)
    }

    private var shadowColor: Color {
        Color.black.opacity(theme.isDark ? 0.45 : 0.12)
    }

    var body: some View {
        VStack(spacing: isCompactHeight ? 4 : 8) {
            if showArrowPad {
                floatingArrowPad
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
            }

            HStack(spacing: 8) {
                leftQuickKeysPill
                rightActionPill
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 10)
        .padding(.top, isCompactHeight ? 2 : 5)
        .padding(.bottom, isCompactHeight ? 3 : 8)
        .onAppear {
            syncModifiersFromBar()
        }
        .onChange(of: isKeyboardActive) { _, _ in
            syncModifiersFromBar()
        }
    }

    private var leftQuickKeysPill: some View {
        VStack(spacing: isCompactHeight ? 1 : 3) {
            ScrollView(.horizontal, showsIndicators: false) {
                Group {
                    if currentPage == 0 {
                        pageOneKeys
                    } else {
                        pageTwoKeys
                    }
                }
                .frame(height: keyRowHeight)
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .frame(height: keyRowHeight)

            HStack(spacing: 5) {
                ForEach(0..<2, id: \.self) { index in
                    Circle()
                        .fill(
                            currentPage == index
                                ? theme.foregroundColor
                                : theme.secondaryForegroundColor.opacity(0.35)
                        )
                        .frame(width: isCompactHeight ? 3.5 : 4.5, height: isCompactHeight ? 3.5 : 4.5)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                AppHaptics.impact(.light)
                withAnimation(.easeInOut(duration: 0.18)) {
                    currentPage = currentPage == 0 ? 1 : 0
                }
            }
            .accessibilityLabel("Quick keys page \(currentPage + 1) of 2")
        }
        .padding(.horizontal, 8)
        .padding(.top, isCompactHeight ? 3 : 6)
        .padding(.bottom, isCompactHeight ? 3 : 5)
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(pillFill, in: Capsule())
        .overlay(Capsule().strokeBorder(pillBorder, lineWidth: 1))
        .shadow(color: shadowColor, radius: 12, x: 0, y: 4)
        .simultaneousGesture(
            DragGesture(minimumDistance: 28)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 1.4 else { return }
                    if value.translation.width < -28, currentPage == 0 {
                        AppHaptics.impact(.light)
                        withAnimation(.easeInOut(duration: 0.18)) { currentPage = 1 }
                    } else if value.translation.width > 28, currentPage == 1 {
                        AppHaptics.impact(.light)
                        withAnimation(.easeInOut(duration: 0.18)) { currentPage = 0 }
                    }
                }
        )
    }

    private var pageOneKeys: some View {
        HStack(spacing: 4) {
            dockPageOneTextKey("esc", accessibilityLabel: "Escape") {
                emitBytes(KeyEncoder.escape)
            }
            dockPageOneModifierKey("ctrl", active: ctrlActive, accessibilityLabel: "Control") {
                toggleBarModifier(accessibilityLabel: "Control")
            }
            dockPageOneModifierKey("alt", active: altActive, accessibilityLabel: "Alt") {
                toggleBarModifier(accessibilityLabel: "Alt")
            }
            dockPageOneTextKey("tab", accessibilityLabel: "Tab") {
                emitBytes(KeyEncoder.tab)
            }
            dockPageOneTextKey("⇧tab", accessibilityLabel: "Shift Tab") {
                emitBytes([0x1B, 0x5B, 0x5A])
            }
            arrowPadTriggerButton
        }
        .padding(.horizontal, 2)
    }

    private var pageTwoKeys: some View {
        HStack(spacing: 4) {
            dockTextKey("|", accessibilityLabel: "Pipe") {
                emitText("|")
            }
            dockTextKey("/", accessibilityLabel: "Slash") {
                emitText("/")
            }
            dockTextKey("-", accessibilityLabel: "Hyphen") {
                emitText("-")
            }
            dockTextKey("~", accessibilityLabel: "Tilde") {
                emitText("~")
            }
            dockTextKey("paste", accessibilityLabel: "Paste") {
                handleSafePaste()
            }
            dockIconKey("bolt.fill", tint: warmAmber, accessibilityLabel: "Command Snippets") {
                AppHaptics.impact(.light)
                clearModifiers()
                onOpenSnippets()
            }
        }
        .padding(.horizontal, 2)
    }

    private var arrowPadTriggerButton: some View {
        Button {
            AppHaptics.impact(.light)
            withAnimation(.easeInOut(duration: 0.16)) {
                showArrowPad.toggle()
            }
        } label: {
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(showArrowPad ? warmAmber : theme.foregroundColor)
                .padding(.horizontal, 5)
                .frame(minWidth: 26, minHeight: keyRowHeight)
                .background(
                    showArrowPad ? warmAmber.opacity(0.16) : .clear,
                    in: Capsule()
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .highPriorityGesture(
            DragGesture(minimumDistance: 14)
                .onChanged { value in
                    let step: CGFloat = 20
                    let dx = value.translation.width - lastArrowStepOffset.x
                    let dy = value.translation.height - lastArrowStepOffset.y
                    if abs(dx) >= step || abs(dy) >= step {
                        if abs(dx) >= abs(dy) {
                            emitArrow(dx > 0 ? .right : .left)
                        } else {
                            emitArrow(dy > 0 ? .down : .up)
                        }
                        lastArrowStepOffset = CGPoint(x: value.translation.width, y: value.translation.height)
                    }
                }
                .onEnded { _ in
                    lastArrowStepOffset = .zero
                }
        )
        .accessibilityLabel("Arrow keys")
        .accessibilityHint("Tap to toggle arrow pad or drag in a direction")
    }

    private var floatingArrowPad: some View {
        HStack(spacing: 6) {
            arrowButton("arrow.left", label: "Left arrow", direction: .left)
            arrowButton("arrow.down", label: "Down arrow", direction: .down)
            arrowButton("arrow.up", label: "Up arrow", direction: .up)
            arrowButton("arrow.right", label: "Right arrow", direction: .right)

            Rectangle()
                .fill(pillBorder)
                .frame(width: 1, height: 18)
                .padding(.horizontal, 2)

            Button {
                AppHaptics.impact(.light)
                withAnimation(.easeInOut(duration: 0.16)) {
                    showArrowPad = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(theme.secondaryForegroundColor)
                    .frame(width: 30, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close arrow pad")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(pillFill, in: Capsule())
        .overlay(Capsule().strokeBorder(pillBorder, lineWidth: 1))
        .shadow(color: shadowColor, radius: 10, x: 0, y: 4)
    }

    private func arrowButton(_ symbol: String, label: String, direction: KeyEncoder.Arrow) -> some View {
        Button {
            emitArrow(direction)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.foregroundColor)
                .frame(width: 34, height: isCompactHeight ? 28 : 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var rightActionPill: some View {
        let actionHeight: CGFloat = isCompactHeight ? 33 : 42
        let actionWidth: CGFloat = isCompactHeight ? 34 : 36
        return HStack(spacing: 1) {
            Button {
                emitBytes([0x0D])
            } label: {
                Image(systemName: "return")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(warmAmber)
                    .frame(width: actionWidth, height: actionHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Return")

            Button(action: onToggleKeyboard) {
                Image(systemName: "keyboard")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isKeyboardActive ? warmAmber : theme.foregroundColor)
                    .frame(width: actionWidth, height: actionHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isKeyboardActive ? "Hide Keyboard" : "Show Keyboard")

            Button(action: onTriggerAI) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(live.showAIAgentControls ? warmAmber : theme.foregroundColor)
                    .frame(width: actionWidth, height: actionHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("AI Prompt Composer")
        }
        .padding(.horizontal, 5)
        .padding(.vertical, isCompactHeight ? 2 : 3)
        .fixedSize(horizontal: true, vertical: false)
        .background(pillFill, in: Capsule())
        .overlay(Capsule().strokeBorder(pillBorder, lineWidth: 1))
        .shadow(color: shadowColor, radius: 12, x: 0, y: 4)
    }

    private func dockPageOneTextKey(
        _ title: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.foregroundColor)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .frame(minHeight: keyRowHeight)
                .fixedSize(horizontal: true, vertical: false)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private func dockPageOneModifierKey(
        _ title: String,
        active: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: active ? .bold : .medium, design: .monospaced))
                .foregroundStyle(active ? warmAmber : theme.foregroundColor)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(minHeight: keyRowHeight)
                .fixedSize(horizontal: true, vertical: false)
                .background(
                    active ? warmAmber.opacity(0.16) : .clear,
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(active ? warmAmber.opacity(0.45) : .clear, lineWidth: 0.75)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(active ? "Active" : "Off")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func dockTextKey(
        _ title: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.foregroundColor)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(minWidth: 32, minHeight: keyRowHeight)
                .fixedSize(horizontal: true, vertical: false)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private func dockIconKey(
        _ symbolName: String,
        tint: Color,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .frame(minWidth: 32, minHeight: keyRowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private func syncModifiersFromBar() {
        ctrlActive = live.bar.ctrlActive || live.controller.controlModifier
        altActive = live.bar.altActive || live.controller.metaModifier
    }

    private func toggleBarModifier(accessibilityLabel: String) {
        if let button = Self.findButton(in: live.bar, accessibilityLabel: accessibilityLabel) {
            button.sendActions(for: .touchUpInside)
        } else {
            AppHaptics.impact(.medium)
            if accessibilityLabel == "Control" {
                live.controller.controlModifier.toggle()
            } else if accessibilityLabel == "Alt" {
                live.controller.metaModifier.toggle()
            }
        }
        syncModifiersFromBar()
    }

    private static func findButton(in view: UIView, accessibilityLabel: String) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel == accessibilityLabel {
            return button
        }
        for subview in view.subviews {
            if let match = findButton(in: subview, accessibilityLabel: accessibilityLabel) {
                return match
            }
        }
        return nil
    }

    private func clearModifiers() {
        if !live.bar.ctrlLocked {
            live.controller.controlModifier = false
        }
        if !live.bar.altLocked {
            live.controller.metaModifier = false
        }
        ctrlActive = live.bar.ctrlLocked
        altActive = live.bar.altLocked
    }

    nonisolated static func encodeDockBytes(_ bytes: [UInt8], ctrl: Bool, alt: Bool) -> [UInt8] {
        var out = bytes
        if ctrl, bytes.count == 1, let scalar = UnicodeScalar(Int(bytes[0])),
           let ctrlBytes = KeyEncoder.ctrl(Character(scalar)) {
            out = ctrlBytes
        }
        return alt ? KeyEncoder.meta(out) : out
    }

    private func emitBytes(_ bytes: [UInt8]) {
        AppHaptics.impact(.light)
        let out = Self.encodeDockBytes(bytes, ctrl: ctrlActive, alt: altActive)
        clearModifiers()
        live.controller.send(out)
    }

    private func emitText(_ text: String) {
        AppHaptics.impact(.light)
        let out = KeyEncoder.text(text, ctrl: ctrlActive, alt: altActive)
        clearModifiers()
        live.controller.send(out)
    }

    private func emitArrow(_ direction: KeyEncoder.Arrow) {
        AppHaptics.impact(.light)
        let out = KeyEncoder.arrow(
            direction,
            applicationCursor: live.controller.isApplicationCursorMode,
            ctrl: ctrlActive,
            alt: altActive
        )
        clearModifiers()
        live.controller.send(out)
    }

    private func handleSafePaste() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            AppHaptics.notify(.warning)
            return
        }
        AppHaptics.impact(.light)
        if text.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D }) {
            onRequestMultilinePaste(text)
        } else {
            live.controller.send(Array(text.utf8))
        }
    }
}
