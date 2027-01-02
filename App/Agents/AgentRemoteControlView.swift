import PhotosUI
import SSHKit
import Store
import SwiftData
import SwiftUI
import TermUI
import UIKit

extension Notification.Name {
    static let termInsertAgentDraftPrompt = Notification.Name("TermAppInsertAgentDraftPrompt")
}

/// Pure, unit-testable live status resolver for `AgentRemoteControlView`.
/// Combines static pane classification with live transcript streaming activity and recent user sends.
enum AgentLiveStatusResolver {
    static let recentTranscriptChangeWindow: TimeInterval = 3.5
    static let recentSendWindow: TimeInterval = 4.0

    static func resolve(
        classifiedStatus: AgentInboxStatus,
        transcriptChanged: Bool,
        isInitialLoad: Bool,
        lastTranscriptChangedAt: Date?,
        lastSentAt: Date?,
        hasInteractiveQuestion: Bool = false,
        now: Date = Date()
    ) -> AgentInboxStatus {
        switch classifiedStatus {
        case .blocked:
            return .blocked
        case .working:
            return .working
        case .idle, .done:
            if transcriptChanged && !isInitialLoad {
                return .working
            }
            if let lastTranscriptChangedAt {
                let elapsed = now.timeIntervalSince(lastTranscriptChangedAt)
                if elapsed >= 0 && elapsed <= recentTranscriptChangeWindow {
                    return .working
                }
            }
            if let lastSentAt {
                let elapsed = now.timeIntervalSince(lastSentAt)
                if elapsed >= 0 && elapsed <= recentSendWindow {
                    return .working
                }
            }
            if hasInteractiveQuestion {
                return .blocked
            }
            return classifiedStatus
        }
    }
}

/// Pure, unit-testable transcript cleaner for `tmux capture-pane` output shown in `AgentRemoteControlView`.
enum AgentRemoteTranscriptFormatter {
    /// Strips ANSI escape sequences, normalizes CRLF/CR line endings, trims trailing per-line spaces,
    /// removes leading/trailing blank lines, and collapses runs of multiple blank lines into a single blank line.
    static func format(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }

        let normalizedNewlines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let stripped = AgentInboxClassifier.stripANSI(normalizedNewlines)
        guard !stripped.isEmpty else { return "" }

        let rawLines = stripped.split(separator: "\n", omittingEmptySubsequences: false)
        var cleanedLines: [String] = []
        cleanedLines.reserveCapacity(rawLines.count)

        var previousWasBlank = false
        for rawLine in rawLines {
            let trimmedRight = trimTrailingWhitespace(String(rawLine))
            let isBlank = trimmedRight.trimmingCharacters(in: .whitespaces).isEmpty

            if isBlank {
                if cleanedLines.isEmpty || previousWasBlank {
                    continue
                }
                cleanedLines.append("")
                previousWasBlank = true
            } else {
                cleanedLines.append(trimmedRight)
                previousWasBlank = false
            }
        }

        while let last = cleanedLines.last, last.isEmpty {
            cleanedLines.removeLast()
        }

        return cleanedLines.joined(separator: "\n")
    }

    private static func trimTrailingWhitespace(_ line: String) -> String {
        var result = line
        while let last = result.last, last == " " || last == "\t" {
            result.removeLast()
        }
        return result
    }
}

/// Pure, unit-testable pane selection resolver for multi-pane `tmux` remote control.
enum AgentRemotePaneResolver {
    /// Resolves which `paneID` should be active given the user's `currentSelection` and the latest `availablePanes`.
    ///
    /// - Keeps `currentSelection` if it still exists in `availablePanes`.
    /// - Otherwise selects the first pane marked `isActive == true`.
    /// - Otherwise falls back to the first pane in `availablePanes`, or `nil` when empty.
    static func resolveSelectedPaneID(
        currentSelection: String?,
        availablePanes: [TMuxSessionHelper.TMuxPaneInfo]
    ) -> String? {
        guard !availablePanes.isEmpty else { return nil }
        if let currentSelection,
           availablePanes.contains(where: { $0.paneID == currentSelection }) {
            return currentSelection
        }
        if let active = availablePanes.first(where: \.isActive) {
            return active.paneID
        }
        return availablePanes.first?.paneID
    }

    /// Formats a concise chip title for the pane switcher strip.
    static func chipLabel(
        for pane: TMuxSessionHelper.TMuxPaneInfo,
        includeWindowIndex: Bool = false
    ) -> String {
        let cmd = pane.currentCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCmd = cmd.isEmpty ? "shell" : cmd
        if includeWindowIndex {
            return "W\(pane.windowIndex)·P\(pane.paneIndex) · \(resolvedCmd)"
        }
        return "Pane \(pane.paneIndex) · \(resolvedCmd)"
    }

    /// Returns `candidate` when it is non-empty and more specific than `"~"`/`"$HOME"`, otherwise falls back to `fallback`.
    static func preferSpecificPath(_ candidate: String?, fallback: String?) -> String {
        if let specific = specificWorkingDirectory(from: candidate) {
            return specific
        }
        if let specificFallback = specificWorkingDirectory(from: fallback) {
            return specificFallback
        }
        let trimmedCandidate = (candidate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCandidate.isEmpty {
            return trimmedCandidate
        }
        let trimmedFallback = (fallback ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFallback.isEmpty {
            return trimmedFallback
        }
        return "~"
    }

    /// Resolves the best live working directory from the selected or active tmux pane,
    /// preferring a concrete path over `"~"` or a stale fallback.
    static func resolveLiveWorkingDirectory(
        selectedPaneID: String?,
        availablePanes: [TMuxSessionHelper.TMuxPaneInfo],
        fallbackPath: String?
    ) -> String {
        if let selectedPaneID,
           let selectedPane = availablePanes.first(where: { $0.paneID == selectedPaneID }),
           let specific = specificWorkingDirectory(from: selectedPane.currentPath) {
            return specific
        }
        if let activePane = availablePanes.first(where: \.isActive),
           let specific = specificWorkingDirectory(from: activePane.currentPath) {
            return specific
        }
        if let anySpecific = availablePanes.compactMap({ specificWorkingDirectory(from: $0.currentPath) }).first {
            return anySpecific
        }
        return preferSpecificPath(fallbackPath, fallback: availablePanes.first?.currentPath)
    }

    private static func specificWorkingDirectory(from raw: String?) -> String? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "~", trimmed != "~/", trimmed != "$HOME", trimmed != "$HOME/" else {
            return nil
        }
        return trimmed
    }
}

/// Pure, unit-testable detector for interactive TUI question/choice menus in captured pane output.
enum AgentQuestionNavigationDetector {
    private static let navigationHints: [String] = [
        "↑/↓",
        "up/down",
        "←/→",
        "left/right",
        "enter confirm",
        "enter to confirm",
        "enter to select",
        "space to toggle",
        "esc to cancel",
        "use arrow keys",
        "tab to",
        "select an option",
    ]

    private static let checkboxIndicators: [String] = [
        "[ ]",
        "[x]",
        "◉",
        "○",
        "☐",
        "☑",
    ]

    private static let asciiCursorChoicePrefixes: [String] = [
        "yes",
        "no",
        "allow",
        "deny",
        "accept",
        "reject",
        "cancel",
        "continue",
        "skip",
        "always",
        "once",
        "other",
        "edit",
    ]

    /// Returns `true` when the last ~20 non-empty lines of `transcript` exhibit interactive
    /// TUI selector cues (selection cursor, multiple numbered options, checkboxes, or nav hints).
    static func hasInteractiveMenu(in transcript: String) -> Bool {
        let lines = recentNonEmptyLines(from: transcript)
        guard !lines.isEmpty else { return false }

        var numberedOptionCount = 0

        for line in lines {
            let lowered = line.lowercased()

            if navigationHints.contains(where: { lowered.contains($0) })
                || AgentTranscriptParser.containsPaginationFooter(line)
            {
                return true
            }

            if checkboxIndicators.contains(where: { lowered.contains($0) }) {
                return true
            }

            if hasSelectionCursorOption(in: line) {
                return true
            }

            if parseOptionNumber(from: stripOptionalLeadingMarker(line)) != nil {
                numberedOptionCount += 1
                if numberedOptionCount >= 2 {
                    return true
                }
            }
        }

        return false
    }

    /// Inspects the last ~20 non-empty lines for numbered options (`1.`..`6.` or `1)`..`6)`)
    /// and returns sorted unique option numbers capped to `1...6`.
    static func detectedOptionNumbers(in transcript: String) -> [Int] {
        let lines = recentNonEmptyLines(from: transcript)
        guard !lines.isEmpty else { return [] }

        var numbers: Set<Int> = []
        for line in lines {
            let stripped = stripOptionalLeadingMarker(line)
            if let number = parseOptionNumber(from: stripped), (1...6).contains(number) {
                numbers.insert(number)
            }
        }
        return numbers.sorted()
    }

    /// Computes the ordered sequence of tmux special keys (`"Up"`/`"Down"` or `"Left"`/`"Right"`,
    /// plus optional `"Enter"`) needed to move from `selectedIndex` to `targetIndex`.
    static func navigationKeys(
        fromSelectedIndex selectedIndex: Int,
        toTargetIndex targetIndex: Int,
        isHorizontal: Bool = false,
        pressEnter: Bool = true
    ) -> [String] {
        let delta = targetIndex - selectedIndex
        var keys: [String] = []
        if delta > 0 {
            keys.append(contentsOf: Array(repeating: isHorizontal ? "Right" : "Down", count: delta))
        } else if delta < 0 {
            keys.append(contentsOf: Array(repeating: isHorizontal ? "Left" : "Up", count: -delta))
        }
        if pressEnter {
            keys.append("Enter")
        }
        return keys
    }

    /// Computes the tmux special key sequence to select `option` within an unnumbered `question`.
    static func navigationKeys(
        selecting option: AgentChoiceOption,
        in question: AgentInteractiveQuestion
    ) -> [String] {
        let selectedIndex = question.options.firstIndex(where: \.isSelected) ?? 0
        let targetIndex = question.options.firstIndex(where: { $0.id == option.id }) ?? selectedIndex
        return navigationKeys(
            fromSelectedIndex: selectedIndex,
            toTargetIndex: targetIndex,
            isHorizontal: question.isHorizontalPicker,
            pressEnter: true
        )
    }

    private static func recentNonEmptyLines(from transcript: String) -> [String] {
        guard !transcript.isEmpty else { return [] }
        let nonEmpty = transcript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(nonEmpty.suffix(20))
    }

    private static func hasSelectionCursorOption(in line: String) -> Bool {
        guard let first = line.first else { return false }
        let remainder = line.dropFirst()

        if first == "❯" || first == "›" {
            let trimmed = remainder.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty
        }

        if first == "▸" || first == "▹" || first == "▶" {
            guard remainder.first?.isWhitespace == true else { return false }
            let trimmed = remainder.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return false }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("thought for ") || AgentTranscriptParser.isToolActivityLine(trimmed) {
                return false
            }
            return true
        }

        if first == ">" {
            guard remainder.first?.isWhitespace == true else { return false }
            let trimmed = remainder.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return false }
            if parseOptionNumber(from: trimmed) != nil {
                return true
            }
            let lower = trimmed.lowercased()
            return asciiCursorChoicePrefixes.contains { prefix in
                lower == prefix
                    || lower.hasPrefix(prefix + " ")
                    || lower.hasPrefix(prefix + ",")
                    || lower.hasPrefix(prefix + ".")
                    || lower.hasPrefix(prefix + "(")
            }
        }

        return false
    }

    private static func stripOptionalLeadingMarker(_ line: String) -> String {
        guard let first = line.first,
              first == "❯" || first == "›" || first == ">" || first == "•" || first == "*" else {
            return line
        }
        return line.dropFirst().trimmingCharacters(in: .whitespaces)
    }

    private static func parseOptionNumber(from line: String) -> Int? {
        var idx = line.startIndex
        while idx < line.endIndex, line[idx].isASCII, line[idx].isNumber {
            idx = line.index(after: idx)
        }
        guard idx > line.startIndex, idx < line.endIndex else { return nil }
        let delimiter = line[idx]
        guard delimiter == "." || delimiter == ")" else { return nil }

        let afterDelimiter = line.index(after: idx)
        guard afterDelimiter < line.endIndex, line[afterDelimiter].isWhitespace else { return nil }
        let label = line[afterDelimiter...].trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return nil }

        return Int(line[..<idx])
    }
}

/// Pure, unit-testable target selector for workspace-level batch actions.
enum AgentWorkspaceBatchPlanner {
    /// Returns eligible `.blocked` sessions in a workspace for batch approval.
    /// Excludes cached/offline sessions and deduplicates by `(hostID, sessionName)`, preferring live sessions.
    static func approveBlockedTargets(in items: [AgentInboxItem]) -> [AgentInboxItem] {
        let blocked = items.filter { !$0.isCached && $0.status == .blocked }
        return deduplicatedTargets(from: blocked)
    }

    /// Returns all eligible non-cached sessions in a workspace for prompt broadcasting.
    /// Excludes cached/offline sessions and deduplicates by `(hostID, sessionName)`, preferring live sessions.
    static func broadcastTargets(in items: [AgentInboxItem]) -> [AgentInboxItem] {
        let active = items.filter { !$0.isCached }
        return deduplicatedTargets(from: active)
    }

    /// Returns unique host IDs represented by `targets` while preserving first-seen order.
    static func uniqueHostIDs(for targets: [AgentInboxItem]) -> [UUID] {
        var seen: Set<UUID> = []
        var ordered: [UUID] = []
        for target in targets where seen.insert(target.hostID).inserted {
            ordered.append(target.hostID)
        }
        return ordered
    }

    private static func deduplicatedTargets(from items: [AgentInboxItem]) -> [AgentInboxItem] {
        var indexByKey: [String: Int] = [:]
        var result: [AgentInboxItem] = []

        for item in items {
            let key = AgentInboxReducer.deduplicationKey(hostID: item.hostID, sessionName: item.sessionName)
            if let existingIndex = indexByKey[key] {
                if item.isLive && !result[existingIndex].isLive {
                    result[existingIndex] = item
                }
            } else {
                indexByKey[key] = result.count
                result.append(item)
            }
        }
        return result
    }
}

/// Presentation container style for `AgentRemoteControlView`.
enum AgentRemotePresentationStyle: Equatable, Sendable {
    /// Standalone modal sheet with its own `NavigationStack` and `Done` button.
    case sheet
    /// Pushed onto an existing `NavigationStack` (iOS compact push navigation with native Back button).
    case pushed
    /// Embedded directly in the center column of a multi-pane workspace (macOS / iPadOS regular width).
    case splitPane
}

/// Equatable, Sendable user prompt outline item cached in `CachedTranscriptSnapshot`.
struct AgentPromptOutlineItem: Identifiable, Equatable, Sendable {
    let id: String
    let index: Int
    let preview: String
}

/// Pure, unit-testable snapshot of all derived transcript state for `AgentRemoteControlView`.
/// Rebuilt only when the transcript or slash-command preservation state changes.
struct CachedTranscriptSnapshot: Equatable, Sendable {
    let reconciliation: AgentSlashCommandReconciliation
    let interactiveQuestion: AgentInteractiveQuestion?
    let hasInteractiveTUIPickerCue: Bool
    let contextUsage: AgentContextUsage?
    let hasScrollableTranscript: Bool
    let promptOutlineItems: [AgentPromptOutlineItem]
    let detectedMenuOptions: [Int]
    let liveActivityLabel: String?
    let brainConversationIDs: Set<String>

    static func build(
        transcript: String,
        previousBlocks: [AgentChatBlock] = [],
        previousTranscript: String = "",
        pendingSlashCommand: String? = nil,
        clearsConversation: Bool = false
    ) -> CachedTranscriptSnapshot {
        let reconciliation = AgentSlashCommandReconciler.reconcile(
            previousBlocks: previousBlocks,
            previousTranscript: previousTranscript,
            newTranscript: transcript,
            pendingSlashCommand: pendingSlashCommand,
            clearsConversation: clearsConversation
        )
        let interactiveQuestion = AgentTranscriptParser.parseInteractiveQuestion(from: transcript)
        let hasInteractiveTUIPickerCue = AgentTranscriptParser.hasInteractiveTUIPickerCue(in: transcript)
        let contextUsage = AgentContextMeterParser.parse(from: transcript)
        let hasScrollableTranscript = checkHasScrollableTranscript(transcript)
        let promptOutlineItems = AgentChatSearchHelper.userPromptOutline(from: reconciliation.blocks).map {
            AgentPromptOutlineItem(id: $0.id, index: $0.index, preview: $0.preview)
        }
        let detectedMenuOptions = AgentQuestionNavigationDetector.detectedOptionNumbers(in: transcript)
        let liveActivityLabel = AgentTranscriptParser.extractLiveActivityLabel(from: transcript)
        let brainConversationIDs = AgentArtifactsHelper.extractBrainConversationIDs(from: transcript)
        return CachedTranscriptSnapshot(
            reconciliation: reconciliation,
            interactiveQuestion: interactiveQuestion,
            hasInteractiveTUIPickerCue: hasInteractiveTUIPickerCue,
            contextUsage: contextUsage,
            hasScrollableTranscript: hasScrollableTranscript,
            promptOutlineItems: promptOutlineItems,
            detectedMenuOptions: detectedMenuOptions,
            liveActivityLabel: liveActivityLabel,
            brainConversationIDs: brainConversationIDs
        )
    }

    private static func checkHasScrollableTranscript(_ transcript: String) -> Bool {
        var newlineCount = 0
        for byte in transcript.utf8 where byte == 0x0A {
            newlineCount += 1
            if newlineCount >= 5 {
                return true
            }
        }
        return false
    }
}

/// Pure, unit-testable detector for exited AI CLI shells and killed `tmux` sessions in `AgentRemoteControlView`.
enum AgentSessionLifecycleDetector {
    static let loginShellCommands: Set<String> = [
        "zsh",
        "bash",
        "sh",
        "fish",
        "-zsh",
        "-bash",
    ]

    static let exitedMarkerPrefix = "[agent exited ("

    /// Returns `true` when `rawCommand` resolves to a login/interactive shell (`zsh`, `bash`, `sh`, `fish`, `-zsh`, `-bash`).
    static func isLoginShellCommand(_ rawCommand: String?) -> Bool {
        guard let rawCommand else { return false }
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let firstToken = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? trimmed
        let normalized: String
        if let lastSlash = firstToken.lastIndex(of: "/") {
            let base = String(firstToken[firstToken.index(after: lastSlash)...])
            normalized = (firstToken.hasPrefix("-") && !base.hasPrefix("-")) ? "-\(base)" : base
        } else {
            normalized = firstToken
        }
        return loginShellCommands.contains(normalized.lowercased())
    }

    /// Returns `true` when the recent tail of `transcript` contains `[agent exited (`.
    static func hasExitedToShellMarker(in transcript: String, recentLineWindow: Int = 10) -> Bool {
        let recent = recentNonEmptyLines(from: transcript, limit: max(1, recentLineWindow))
        return recent.contains { $0.lowercased().contains(exitedMarkerPrefix) }
    }

    /// Returns `true` when `[agent exited (` is within the final 2 non-empty lines of `transcript`.
    static func isExitMarkerAtImmediateTail(of transcript: String) -> Bool {
        let recent = recentNonEmptyLines(from: transcript, limit: 2)
        return recent.contains { $0.lowercased().contains(exitedMarkerPrefix) }
    }

    /// Returns `true` when `item` represents a managed or recognized AI agent session (rather than a plain shell tmux session).
    static func isManagedAISession(agentSlug: String, sessionName: String) -> Bool {
        !agentSlug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || sessionName.hasPrefix(TMuxSessionHelper.sessionPrefix)
    }

    /// Determines whether an AI agent session's CLI has exited back to an interactive shell.
    static func isExitedToShell(
        isManagedAISession: Bool,
        transcript: String,
        resolvedPaneCommand: String?,
        hasLoadedPanes: Bool,
        liveStatus: AgentInboxStatus
    ) -> Bool {
        let tailHasExitMarker = hasExitedToShellMarker(in: transcript)
        let trimmedCmd = resolvedPaneCommand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let paneIsShell = !trimmedCmd.isEmpty && isLoginShellCommand(trimmedCmd)
        let paneIsActiveNonShellProcess = hasLoadedPanes && !trimmedCmd.isEmpty && !paneIsShell

        if tailHasExitMarker {
            if paneIsActiveNonShellProcess && !isExitMarkerAtImmediateTail(of: transcript) {
                return false
            }
            return true
        }

        guard isManagedAISession else { return false }
        guard liveStatus != .working && liveStatus != .blocked else { return false }
        return hasLoadedPanes && paneIsShell
    }

    /// Composer placeholder reflecting whether typing goes to an AI agent or directly to a login shell.
    static func composerPlaceholder(isExitedToShell: Bool) -> String {
        isExitedToShell
            ? "Send shell command…"
            : "Ask anything, @ to mention, / for actions"
    }

    private static func recentNonEmptyLines(from transcript: String, limit: Int) -> [String] {
        guard !transcript.isEmpty else { return [] }
        let nonEmpty = transcript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(nonEmpty.suffix(limit))
    }
}

/// One-shot draft mutation request sent from `AgentRemoteControlView` into `AgentChatComposerSection`.
struct AgentDraftInjectionRequest: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case replace
        case appendRemotePath
        case restoreFailedPrompt
    }

    let id: UUID
    let text: String
    let mode: Mode

    init(id: UUID = UUID(), text: String, mode: Mode = .replace) {
        self.id = id
        self.text = text
        self.mode = mode
    }
}

/// Native Apple Pro Dark chat-first remote-control view for monitoring and driving any AI agent session
/// without opening the raw interactive terminal PTY.
struct AgentRemoteControlView: View {
    private struct PollTaskID: Equatable {
        let scenePhase: ScenePhase
        let isAppLocked: Bool
        let hostID: UUID?
        let sessionName: String
        let isSessionEnded: Bool
    }

    private struct SkillsTaskID: Equatable {
        let hostID: UUID?
        let workingDirectory: String?
        let isAppLocked: Bool
    }

    private struct ModelsTaskID: Equatable {
        let hostID: UUID?
        let agentSlug: String
        let agentName: String
        let isAppLocked: Bool
    }

    let item: AgentInboxItem
    let host: Host?
    let theme: TerminalTheme
    let presentationStyle: AgentRemotePresentationStyle
    let artifactCount: Int
    let initialDraftPrompt: String
    let composerStore: AgentComposerStateStore
    let onOpenArtifacts: ((String) -> Void)?
    let onOpenArtifactFile: ((String, String) -> Void)?
    let onWorkingDirectoryResolved: ((String) -> Void)?
    let onBrainConversationIDsResolved: ((Set<String>) -> Void)?
    let onStatusSynchronized: ((AgentInboxStatus, [String], Bool) -> Void)?
    let onDismissSessionEnded: (() -> Void)?
    let onOpenTerminal: () -> Void
    let onKillSession: () -> Void
    let onDidSendAction: () -> Void

    private var embeddedInSplitView: Bool {
        presentationStyle == .splitPane
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(AppLockManager.self) private var appLock: AppLockManager?
    @Environment(SessionManager.self) private var sessionManager
    @Query(sort: \Host.label) private var allHosts: [Host]

    @State private var displayMode: AgentRemoteDisplayMode = .chat
    @State private var transcript: String
    @State private var cachedSnapshot: CachedTranscriptSnapshot
    @State private var snapshotGeneration: Int = 0
    @State private var snapshotRebuildTask: Task<Void, Never>? = nil
    @State private var liveStatus: AgentInboxStatus
    @State private var liveBlockedPrompt: String?
    @State private var panes: [TMuxSessionHelper.TMuxPaneInfo] = []
    @State private var selectedPaneID: String? = nil
    @State private var isLoadingInitial = true
    @State private var isPolling = false
    @State private var isSending = false
    @State private var autoScrollEnabled = true
    @State private var actionError: String? = nil
    @State private var pollError: String? = nil
    @State private var pollErrorNeedsInteractiveReconnect = false
    @State private var isReconnecting = false
    @State private var showingReconnectSheet = false
    @State private var isSessionEnded = false
    @State private var didNotifySessionEnded = false
    @State private var isRelaunchingSession = false
    @State private var pollCycleCount = 0
    @State private var availableMainHeight: CGFloat = 0
    @State private var scrollToBottomTrigger = 0
    @State private var confirmingKill = false
    @State private var showArrowKeysPad = false
    @State private var preservedBlocksSnapshot: [AgentChatBlock] = []
    @State private var preservedTranscriptSnapshot: String = ""
    @State private var pendingSlashCommand: String? = nil
    @State private var pendingSlashClearsConversation: Bool = false
    @State private var discoveredSkills: [RemoteAgentSkill] = []
    @State private var discoveredRepoFiles: [String] = []
    @State private var discoveredModels: [AgentModelPreset] = []
    @State private var selectedModelLabel: String? = nil
    @State private var showingCustomModelAlert = false
    @State private var customModelInput = ""
    @State private var confirmingCompact = false
    @State private var showingPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var isUploadingAttachment = false
    @State private var attachmentUploadTask: Task<Void, Never>? = nil
    @State private var hasClipboardImage = false
    @State private var dismissedDecisionTranscriptHash: Int? = nil
    @State private var lastSentAt: Date? = nil
    @State private var lastTranscriptChangedAt: Date? = nil
    @State private var hasLoadedInitialTranscript = false
    @State private var optimisticMessages: [OptimisticUserMessage] = []
    @State private var isSearchPresented = false
    @State private var searchQuery = ""
    @State private var cachedSearchMatchIDs: [String] = []
    @State private var currentSearchMatchIndex = 0
    @State private var scrollToBlockID: String? = nil
    @State private var scrollToBlockTrigger = 0
    @State private var composerFocusTrigger = 0
    @State private var draftInjectionRequest: AgentDraftInjectionRequest? = nil
    @State private var didRegisterAgentControlPresentation = false
    @FocusState private var isSearchFieldFocused: Bool

    init(
        item: AgentInboxItem,
        host: Host?,
        theme: TerminalTheme,
        embeddedInSplitView: Bool = false,
        presentationStyle: AgentRemotePresentationStyle? = nil,
        artifactCount: Int = 0,
        initialDraftPrompt: String = "",
        composerStore: AgentComposerStateStore? = nil,
        onOpenArtifacts: ((String) -> Void)? = nil,
        onOpenArtifactFile: ((String, String) -> Void)? = nil,
        onWorkingDirectoryResolved: ((String) -> Void)? = nil,
        onBrainConversationIDsResolved: ((Set<String>) -> Void)? = nil,
        onStatusSynchronized: ((AgentInboxStatus, [String], Bool) -> Void)? = nil,
        onDismissSessionEnded: (() -> Void)? = nil,
        onOpenTerminal: @escaping () -> Void,
        onKillSession: @escaping () -> Void,
        onDidSendAction: @escaping () -> Void
    ) {
        self.item = item
        self.host = host
        self.theme = theme
        self.presentationStyle = presentationStyle ?? (embeddedInSplitView ? .splitPane : .sheet)
        self.artifactCount = artifactCount
        self.initialDraftPrompt = initialDraftPrompt
        self.composerStore = composerStore ?? .shared
        self.onOpenArtifacts = onOpenArtifacts
        self.onOpenArtifactFile = onOpenArtifactFile
        self.onWorkingDirectoryResolved = onWorkingDirectoryResolved
        self.onBrainConversationIDsResolved = onBrainConversationIDsResolved
        self.onStatusSynchronized = onStatusSynchronized
        self.onDismissSessionEnded = onDismissSessionEnded
        self.onOpenTerminal = onOpenTerminal
        self.onKillSession = onKillSession
        self.onDidSendAction = onDidSendAction
        let initialTranscript = item.previewLines.joined(separator: "\n")
        _transcript = State(initialValue: initialTranscript)
        _cachedSnapshot = State(initialValue: CachedTranscriptSnapshot.build(transcript: initialTranscript))
        _liveStatus = State(initialValue: item.status)
        _liveBlockedPrompt = State(initialValue: item.blockedPrompt)
    }

    private var palette: ProDesign.Palette {
        ProDesign.Palette(theme: theme)
    }

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var agentTint: Color {
        AgentVisuals.agentTint(forSlug: item.agentSlug)
    }

    private var customIconAssetName: String? {
        AgentCustomIcons.assetName(
            forSlug: item.agentSlug,
            fallbackName: item.agentName,
            sessionName: item.sessionName
        )
    }

    private var statusColor: Color {
        switch liveStatus {
        case .blocked: p3.p3Phosphor
        case .working: p3.p31Mint
        case .done: p3.schematicBlue
        case .idle: p3.mutedSlate
        }
    }

    @ViewBuilder
    private var transcriptBackdrop: some View {
        p3.smokedCarbon
    }

    private var surfaceBase: Color {
        palette.isDark ? p3.smokedCarbon : theme.backgroundColor
    }

    private var surfaceElevated: Color {
        p3.machinedGraphite
    }

    private var hasMultipleWindows: Bool {
        Set(panes.map(\.windowIndex)).count > 1
    }

    private var isAppLocked: Bool {
        appLock?.isLocked == true
    }

    private var isCompactVertical: Bool {
        verticalSizeClass == .compact
    }

    private var queuedPrompts: [QueuedAgentPrompt] {
        composerStore.queuedPrompts(for: item.id)
    }

    private var resolvedPaneCommandFromTmux: String? {
        if let selectedPaneID,
           let pane = panes.first(where: { $0.paneID == selectedPaneID }) {
            return pane.currentCommand
        }
        return panes.first(where: \.isActive)?.currentCommand ?? panes.first?.currentCommand
    }

    private var selectedPaneCommand: String? {
        resolvedPaneCommandFromTmux ?? item.agentSlug
    }

    private var isManagedAISession: Bool {
        AgentSessionLifecycleDetector.isManagedAISession(
            agentSlug: item.agentSlug,
            sessionName: item.sessionName
        )
    }

    private var isExitedToShell: Bool {
        guard !isSessionEnded else { return false }
        return AgentSessionLifecycleDetector.isExitedToShell(
            isManagedAISession: isManagedAISession,
            transcript: transcript,
            resolvedPaneCommand: resolvedPaneCommandFromTmux,
            hasLoadedPanes: !panes.isEmpty,
            liveStatus: liveStatus
        )
    }

    private var liveWorkingDirectory: String {
        AgentRemotePaneResolver.resolveLiveWorkingDirectory(
            selectedPaneID: selectedPaneID,
            availablePanes: panes,
            fallbackPath: item.currentPath
        )
    }

    private var canDispatchRemote: Bool {
        !isSessionEnded && (host != nil || connectedLiveSession != nil)
    }

    static func minimumTranscriptHeight(isCompactVertical: Bool) -> CGFloat {
        isCompactVertical ? 96 : 64
    }

    /// Only allow the unverified `live.bridge.send` PTY fast-path when the session is NOT `tmux`-backed
    /// (or has no saved/ephemeral `Host` for `AgentAuthHelper.exec`), so `tmux`-backed sessions always
    /// verify command delivery and transparently survive half-open dead sockets.
    static func shouldUseLiveBridgeFastPath(
        allowLiveFastPath: Bool,
        hasHost: Bool,
        liveSessionIsTmuxBacked: Bool?,
        selectedPaneID: String?
    ) -> Bool {
        guard allowLiveFastPath, selectedPaneID == nil, let isTmuxBacked = liveSessionIsTmuxBacked else {
            return false
        }
        return !hasHost || !isTmuxBacked
    }

    static func requiresInteractiveReconnect(for error: Error) -> Bool {
        if let remoteError = error as? AgentRemoteError {
            return remoteError.isAuthOrTrustIssue
        }
        if let sshError = error as? SSHError {
            switch sshError {
            case .authenticationFailed, .hostKeyRejected:
                return true
            default:
                return false
            }
        }
        return false
    }

    @discardableResult
    static func syncCacheAndReadState(
        item: AgentInboxItem,
        liveStatus: AgentInboxStatus,
        transcript: String,
        workingDirectory: String,
        markDoneAsRead: Bool,
        now: Date = Date(),
        defaults: UserDefaults
    ) -> [String] {
        let nonEmptyLines = transcript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let previewLines: [String] = !nonEmptyLines.isEmpty
            ? Array(nonEmptyLines.suffix(2))
            : item.previewLines
        let snippet = AgentsDashboardView.previewSnippet(from: previewLines)

        let existing = AISessionCacheStore.load(defaults: defaults).first {
            $0.hostID == item.hostID && $0.sessionName == item.sessionName
        }

        let isAI = AgentSessionLifecycleDetector.isManagedAISession(
            agentSlug: item.agentSlug,
            sessionName: item.sessionName
        ) || (existing?.isAISession == true)

        guard isAI else { return previewLines }

        let shouldClearRead = AgentInboxReducer.shouldClearReadState(for: liveStatus)
        var ackAt = shouldClearRead ? nil : existing?.acknowledgedAt
        var lastHash = shouldClearRead ? nil : existing?.lastPreviewHash

        if markDoneAsRead && liveStatus == .done {
            ackAt = now
            lastHash = AISessionCacheStore.previewHash(for: snippet)
        }

        let resolvedPath: String? = {
            let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? (existing?.currentPath ?? item.currentPath) : trimmed
        }()

        let entry = CachedAISession(
            hostID: item.hostID,
            hostLabel: item.hostLabel.isEmpty ? (existing?.hostLabel ?? "") : item.hostLabel,
            sessionName: item.sessionName,
            agentSlug: item.agentSlug.isEmpty ? (existing?.agentSlug ?? "") : item.agentSlug,
            projectSlug: item.projectSlug.isEmpty ? (existing?.projectSlug ?? item.sessionName) : item.projectSlug,
            currentPath: resolvedPath,
            isTermAppManaged: existing?.isTermAppManaged ?? item.sessionName.hasPrefix(TMuxSessionHelper.sessionPrefix),
            detectedCommand: existing?.detectedCommand,
            lastSeenAt: now,
            wasOpenInApp: existing?.wasOpenInApp ?? item.isLive,
            lastInboxStatus: liveStatus,
            previewSnippet: snippet,
            acknowledgedAt: ackAt,
            lastPreviewHash: lastHash
        )
        AISessionCacheStore.upsert(entry, defaults: defaults)
        return previewLines
    }

    private var connectedLiveSession: LiveSession? {
        guard let liveID = item.liveSessionID,
              let live = sessionManager.session(id: liveID),
              live.connectionStatus == .connected else {
            return nil
        }
        return live
    }

    private var searchMatchIDs: [String] {
        cachedSearchMatchIDs
    }

    private var activeSearchMatchID: String? {
        guard isSearchPresented, !searchMatchIDs.isEmpty else { return nil }
        let clampedIndex = min(max(currentSearchMatchIndex, 0), searchMatchIDs.count - 1)
        return searchMatchIDs[clampedIndex]
    }

    private var promptOutlineItems: [AgentPromptOutlineItem] {
        cachedSnapshot.promptOutlineItems
    }

    private var currentReconciliation: AgentSlashCommandReconciliation {
        cachedSnapshot.reconciliation
    }

    private var parsedBlocks: [AgentChatBlock] {
        cachedSnapshot.reconciliation.blocks
    }

    private var displayedBlocks: [AgentChatBlock] {
        AgentTranscriptParser.blocksForDisplay(
            parsedBlocks,
            activeDecisionQuestion: shouldShowDecisionCard ? interactiveQuestion : nil
        )
    }

    static func shouldSuppressActiveSessionPill(for style: AgentRemotePresentationStyle) -> Bool {
        style == .pushed || style == .splitPane
    }

    static func compactHeaderSubtitle(for item: AgentInboxItem) -> String {
        let host = item.hostLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let agent = item.agentName.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleContainsAgent = !agent.isEmpty
            && item.displayTitle.localizedCaseInsensitiveContains(agent)
        if titleContainsAgent {
            if !host.isEmpty {
                return host
            }
            return item.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if host.isEmpty {
            return agent
        }
        if agent.isEmpty {
            return host
        }
        return "\(agent) · \(host)"
    }

    private var slashCommandResult: AgentSlashCommandResult? {
        cachedSnapshot.reconciliation.slashCommandResult
    }

    private var modelPresets: [AgentModelPreset] {
        if !discoveredModels.isEmpty {
            return discoveredModels + [AgentModelCatalog.interactivePreset]
        }
        return AgentModelCatalog.presets(forSlug: item.agentSlug, fallbackName: item.agentName)
    }

    private var contextUsage: AgentContextUsage? {
        cachedSnapshot.contextUsage
    }

    private var interactiveQuestion: AgentInteractiveQuestion? {
        cachedSnapshot.interactiveQuestion
    }

    private var liveActivityLabel: String? {
        cachedSnapshot.liveActivityLabel
    }

    static func shouldShowDecisionCard(
        liveStatus: AgentInboxStatus,
        interactiveQuestion: AgentInteractiveQuestion?,
        isDismissed: Bool
    ) -> Bool {
        guard !isDismissed else {
            return false
        }
        if liveStatus == .blocked {
            return true
        }
        guard let question = interactiveQuestion else {
            return false
        }
        if liveStatus == .working {
            return question.isApprovalPrompt || question.options.contains(where: \.isSelected)
        }
        return true
    }

    private var shouldShowDecisionCard: Bool {
        Self.shouldShowDecisionCard(
            liveStatus: liveStatus,
            interactiveQuestion: interactiveQuestion,
            isDismissed: dismissedDecisionTranscriptHash == transcript.hashValue
        )
    }

    private var effectiveArtifactBadgeCount: Int {
        if artifactCount > 0 {
            return artifactCount
        }
        return parsedBlocks.reduce(into: 0) { count, block in
            if case .artifactHint = block {
                count += 1
            }
        }
    }

    private var detectedMenuOptions: [Int] {
        cachedSnapshot.detectedMenuOptions
    }

    private var quickNumberOptions: [Int] {
        if !detectedMenuOptions.isEmpty {
            return detectedMenuOptions
        }
        return liveStatus == .blocked ? [1, 2, 3, 4] : []
    }

    var body: some View {
        Group {
            switch presentationStyle {
            case .splitPane:
                mainContent
            case .pushed:
                #if os(iOS) && !targetEnvironment(macCatalyst)
                mainContent
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.hidden, for: .tabBar)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            compactHeaderTitle
                        }
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            compactTrailingToolbarItems(dismissBeforeOpeningTerminal: false)
                        }
                    }
                #else
                mainContent
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            compactHeaderTitle
                        }
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            compactTrailingToolbarItems(dismissBeforeOpeningTerminal: false)
                        }
                    }
                #endif
            case .sheet:
                NavigationStack {
                    mainContent
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") {
                                    dismiss()
                                }
                            }
                            ToolbarItem(placement: .principal) {
                                compactHeaderTitle
                            }
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                compactTrailingToolbarItems(dismissBeforeOpeningTerminal: true)
                            }
                        }
                }
            }
        }
        .alert(
            "Kill remote tmux session?",
            isPresented: $confirmingKill
        ) {
            Button("Kill Session", role: .destructive) {
                if presentationStyle != .splitPane {
                    dismiss()
                }
                onKillSession()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This terminates \"\(item.sessionName)\" on \(item.hostLabel). Unsaved agent state in that tmux session will stop.")
        }
        .alert("Switch Model", isPresented: $showingCustomModelAlert) {
            TextField("e.g. claude-opus-4-6, o3, pro", text: $customModelInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Switch") {
                if let command = AgentModelCatalog.customSwitchCommand(modelID: customModelInput) {
                    selectedModelLabel = customModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    dispatchSlashCommand(command)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a model ID or alias to send via /model to \(item.agentName).")
        }
        .alert(
            "Compact agent context?",
            isPresented: $confirmingCompact
        ) {
            Button("Send /compact") {
                AppHaptics.impact(.medium)
                dispatchSlashCommand("/compact")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let usage = contextUsage, let pct = usage.percentUsed {
                Text("Context window is at \(pct)% usage. Send /compact to \(item.agentName) to summarize and reclaim space?")
            } else {
                Text("Send /compact to \(item.agentName) to summarize and reclaim context window space?")
            }
        }
        .photosPicker(
            isPresented: $showingPhotoPicker,
            selection: $selectedPhotoItem,
            matching: .images
        )
        .sheet(isPresented: $showingReconnectSheet) {
            if let host {
                NavigationStack {
                    HostConnectionView(
                        host: host,
                        onConnected: { _ in
                            showingReconnectSheet = false
                            pollError = nil
                            pollErrorNeedsInteractiveReconnect = false
                            Task { await refreshAll(includePanes: true) }
                        },
                        onCancel: {
                            showingReconnectSheet = false
                        }
                    )
                    .navigationTitle(item.hostLabel.isEmpty ? host.hostname : item.hostLabel)
                    .navigationBarTitleDisplayMode(.inline)
                }
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
            }
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            selectedPhotoItem = nil
            startAttachmentUpload {
                await uploadPickedPhoto(newItem)
            }
        }
        .onAppear {
            let trimmedInitial = initialDraftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedInitial.isEmpty {
                composerStore.setDraftPrompt(initialDraftPrompt, for: item.id)
            }
            refreshClipboardImageAvailability()
            if Self.shouldSuppressActiveSessionPill(for: presentationStyle) && !didRegisterAgentControlPresentation {
                didRegisterAgentControlPresentation = true
                sessionManager.beginAgentControlPresentation()
            }
            if liveStatus == .done && !isAppLocked {
                synchronizeStatusToCacheAndParent(markDoneAsRead: true)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refreshClipboardImageAvailability()
                if liveStatus == .done && !isAppLocked {
                    synchronizeStatusToCacheAndParent(markDoneAsRead: true)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            refreshClipboardImageAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: .termDismissModalsForDeepLink)) { _ in
            showingPhotoPicker = false
            showingReconnectSheet = false
            showingCustomModelAlert = false
            confirmingKill = false
            confirmingCompact = false
        }
        .onDisappear {
            snapshotRebuildTask?.cancel()
            snapshotRebuildTask = nil
            cancelAttachmentUpload()
            if liveStatus == .done {
                synchronizeStatusToCacheAndParent(markDoneAsRead: true)
            }
            if didRegisterAgentControlPresentation {
                didRegisterAgentControlPresentation = false
                sessionManager.endAgentControlPresentation()
            }
        }
        .onChange(of: liveWorkingDirectory) { _, newDirectory in
            onWorkingDirectoryResolved?(newDirectory)
        }
        .onChange(of: cachedSnapshot.brainConversationIDs) { _, newIDs in
            if !newIDs.isEmpty {
                onBrainConversationIDsResolved?(newIDs)
            }
        }
        .onAppear {
            if !cachedSnapshot.brainConversationIDs.isEmpty {
                onBrainConversationIDsResolved?(cachedSnapshot.brainConversationIDs)
            }
        }
        .task(id: SkillsTaskID(hostID: host?.id, workingDirectory: liveWorkingDirectory, isAppLocked: isAppLocked)) {
            guard !isAppLocked else { return }
            await discoverRemoteSkills()
        }
        .task(id: SkillsTaskID(hostID: host?.id, workingDirectory: liveWorkingDirectory, isAppLocked: isAppLocked)) {
            guard !isAppLocked else { return }
            await discoverRepoFiles()
        }
        .task(id: ModelsTaskID(hostID: host?.id, agentSlug: item.agentSlug, agentName: item.agentName, isAppLocked: isAppLocked)) {
            guard !isAppLocked else { return }
            await discoverRemoteModels()
        }
        .task(id: PollTaskID(
            scenePhase: scenePhase,
            isAppLocked: isAppLocked,
            hostID: host?.id,
            sessionName: item.sessionName,
            isSessionEnded: isSessionEnded
        )) {
            guard AgentPollCadence.shouldPoll(
                scenePhaseIsActive: scenePhase == .active,
                isAppLocked: isAppLocked,
                hasHost: host != nil,
                isSessionEnded: isSessionEnded
            ) else {
                isLoadingInitial = false
                return
            }

            hasLoadedInitialTranscript = false
            lastTranscriptChangedAt = nil
            pollCycleCount = 0
            await refreshAll(includePanes: true)
            isLoadingInitial = false

            while !Task.isCancelled && AgentPollCadence.shouldPoll(
                scenePhaseIsActive: scenePhase == .active,
                isAppLocked: isAppLocked,
                hasHost: host != nil,
                isSessionEnded: isSessionEnded
            ) {
                let secondsSinceLastSend = lastSentAt.map { Date().timeIntervalSince($0) }
                let pollIntervalMs = AgentPollCadence.intervalMilliseconds(
                    status: liveStatus,
                    secondsSinceLastSend: secondsSinceLastSend
                )
                do {
                    try await Task.sleep(for: .milliseconds(pollIntervalMs))
                } catch {
                    return
                }
                guard !Task.isCancelled && AgentPollCadence.shouldPoll(
                    scenePhaseIsActive: scenePhase == .active,
                    isAppLocked: isAppLocked,
                    hasHost: host != nil,
                    isSessionEnded: isSessionEnded
                ) else { return }
                if !optimisticMessages.isEmpty {
                    reconcileOptimisticMessages()
                }
                guard !isSending else { continue }
                pollCycleCount &+= 1
                if pollCycleCount % 4 == 0 {
                    await refreshPanes()
                }
                await refreshTranscript()
            }
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            if embeddedInSplitView {
                headerStrip
            }

            if isSearchPresented {
                conversationSearchBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if panes.count > 1 {
                paneSwitcherStrip
            }

            if let pollError, !pollError.isEmpty, !isSessionEnded {
                AgentPinnedPollErrorBar(
                    message: pollError,
                    needsInteractiveAuth: pollErrorNeedsInteractiveReconnect,
                    isReconnecting: isReconnecting,
                    palette: palette,
                    onReconnect: {
                        handleReconnectTap()
                    }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            transcriptSection
                .frame(minHeight: Self.minimumTranscriptHeight(isCompactVertical: isCompactVertical))

            if isSessionEnded {
                AgentSessionEndedCard(
                    sessionName: item.sessionName,
                    hostLabel: item.hostLabel.isEmpty ? (host?.hostname ?? "host") : item.hostLabel,
                    agentName: item.agentName,
                    isRelaunching: isRelaunchingSession,
                    canRelaunch: host != nil,
                    palette: palette,
                    onRelaunchAgent: {
                        Task { await relaunchEndedSession() }
                    },
                    onBackToAgents: {
                        handleBackToAgentsFromEndedSession()
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if shouldShowDecisionCard {
                if !isCompactVertical && liveStatus == .blocked && interactiveQuestion != nil {
                    HStack(spacing: 6) {
                        ProStatusLED(
                            color: p3.p3Phosphor,
                            size: 5.5,
                            glow: true,
                            pulse: true
                        )
                        Text("Waiting for user input…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(p3.mutedSlate)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                    .transition(.opacity)
                }

                AgentDecisionCard(
                    question: interactiveQuestion,
                    fallbackPrompt: liveBlockedPrompt,
                    isDisabled: isSending || !canDispatchRemote,
                    palette: palette,
                    isTUIPickerFallback: cachedSnapshot.hasInteractiveTUIPickerCue,
                    availableViewportHeight: availableMainHeight > 0 ? availableMainHeight : nil,
                    onSelectOption: { option in
                        Task { await selectDecisionOption(option, in: interactiveQuestion) }
                    },
                    onApprove: {
                        Task { await handleDecisionApprove() }
                    },
                    onDeny: {
                        Task { await handleDecisionDeny() }
                    },
                    onDismiss: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            dismissedDecisionTranscriptHash = transcript.hashValue
                        }
                        composerFocusTrigger += 1
                    },
                    onSubmitCustomReply: { text in
                        sendPromptText(text)
                    },
                    onSelectMultipleOptions: { options, customText in
                        submitMultipleDecisionOptions(
                            options,
                            customText: customText,
                            in: interactiveQuestion
                        )
                    },
                    onSendNavigationKey: { key in
                        Task { await sendSpecialKey(key.tmuxKeyName, refreshDelay: .milliseconds(250)) }
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if showArrowKeysPad && !isSessionEnded {
                questionNavigationBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if isExitedToShell && !isSessionEnded {
                AgentExitedToShellBanner(
                    agentName: item.agentName,
                    isDisabled: isSending || !canDispatchRemote,
                    palette: palette,
                    onRelaunch: {
                        Task { await relaunchAgentInShell() }
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let actionError, !actionError.isEmpty {
                AgentPinnedActionErrorBanner(
                    message: actionError,
                    palette: palette,
                    onDismiss: {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            self.actionError = nil
                        }
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if !queuedPrompts.isEmpty {
                queuedMessagesStrip
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            AgentChatComposerSection(
                itemID: item.id,
                agentName: item.agentName,
                theme: theme,
                palette: palette,
                liveStatus: liveStatus,
                isSending: isSending,
                canDispatchRemote: canDispatchRemote,
                hasHost: host != nil,
                hasClipboardImage: hasClipboardImage,
                isUploadingAttachment: isUploadingAttachment,
                showArrowKeysPad: showArrowKeysPad,
                isExitedToShell: isExitedToShell,
                isSessionEnded: isSessionEnded,
                composerStore: composerStore,
                discoveredSkills: discoveredSkills,
                discoveredRepoFiles: discoveredRepoFiles,
                modelPresets: modelPresets,
                currentModelDisplayName: selectedModelLabel,
                initialDraftPrompt: initialDraftPrompt,
                focusTrigger: composerFocusTrigger,
                draftInjectionRequest: draftInjectionRequest,
                onSendPrompt: { text in
                    sendPromptText(text)
                },
                onQueuePrompt: { text in
                    queuePromptText(text)
                },
                onInterruptTurn: {
                    Task { await interruptActiveTurn() }
                },
                onSelectModel: { preset in
                    if preset.modelArgument != nil {
                        selectedModelLabel = preset.displayName
                    }
                    dispatchSlashCommand(AgentModelCatalog.switchCommand(for: preset))
                },
                onRequestCustomModel: {
                    customModelInput = ""
                    showingCustomModelAlert = true
                },
                onDispatchSlashCommand: { command in
                    dispatchSlashCommand(command)
                },
                onAttachPhoto: {
                    showingPhotoPicker = true
                },
                onPasteClipboardImage: {
                    startAttachmentUpload {
                        await uploadClipboardImage()
                    }
                },
                onCancelAttachmentUpload: {
                    cancelAttachmentUpload()
                },
                onSendSpecialKey: { key in
                    Task { await sendSpecialKey(key) }
                },
                onToggleArrowKeysPad: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showArrowKeysPad.toggle()
                    }
                },
                onSplitPane: { horizontal in
                    Task { await splitPane(horizontal: horizontal) }
                },
                onOpenRawTerminal: {
                    if presentationStyle == .sheet {
                        dismiss()
                    }
                    onOpenTerminal()
                },
                onRequestKillSession: {
                    confirmingKill = true
                }
            )
            .layoutPriority(1)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            if abs(availableMainHeight - newHeight) > 0.5 {
                availableMainHeight = newHeight
            }
        }
        .background(surfaceBase)
        .background {
            SessionShortcutButton("Find in Chat", key: "f", modifiers: .command) {
                toggleSearchBar()
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onChange(of: searchQuery) { _, newQuery in
            currentSearchMatchIndex = 0
            rebuildSearchMatchesIfNeeded()
            let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let firstMatch = cachedSearchMatchIDs.first {
                jumpToBlock(firstMatch)
            }
        }
    }

    // MARK: - Minimal Top Header (iOS Compact Nav Bar & Split-Pane Header)

    private var compactHeaderTitle: some View {
        HStack(spacing: 8) {
            AgentBadgeImageView(
                assetName: customIconAssetName,
                fallbackSymbol: item.agentSymbol,
                tint: agentTint,
                size: 24,
                isDark: palette.isDark
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(p3.warmIvory)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 4) {
                    ProStatusLED(
                        color: item.isCached ? palette.neutral : statusColor,
                        size: 6,
                        glow: !item.isCached && (liveStatus == .blocked || liveStatus == .working),
                        pulse: liveStatus == .blocked
                    )

                    Text(Self.compactHeaderSubtitle(for: item))
                        .font(.caption2)
                        .foregroundStyle(p3.calmMutedText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func compactTrailingToolbarItems(dismissBeforeOpeningTerminal: Bool) -> some View {
        Menu {
            Label(item.hostLabel, systemImage: "server.rack")

            if let usage = contextUsage, !usage.badgeText.isEmpty {
                Button {
                    AppHaptics.impact(.light)
                    confirmingCompact = true
                } label: {
                    Label(
                        "Context \(usage.badgeText) · Compact",
                        systemImage: "gauge.with.dots.needle.67percent"
                    )
                }
                .disabled(isSending || !canDispatchRemote)
            }

            Divider()

            Button {
                AppHaptics.impact(.light)
                withAnimation(.easeInOut(duration: 0.16)) {
                    displayMode = displayMode == .chat ? .raw : .chat
                }
            } label: {
                Label(
                    displayMode == .chat ? "Raw Transcript View" : "Chat View",
                    systemImage: displayMode == .chat ? "text.alignleft" : "bubble.left.and.bubble.right"
                )
            }

            Button {
                AppHaptics.impact(.light)
                toggleSearchBar()
            } label: {
                Label(
                    isSearchPresented ? "Hide Search" : "Search Conversation",
                    systemImage: "magnifyingglass"
                )
            }

            Button {
                AppHaptics.impact(.light)
                Task { await refreshAll(includePanes: true) }
            } label: {
                Label("Refresh Transcript", systemImage: "arrow.clockwise")
            }
            .disabled(isPolling || isSending || host == nil)

            Divider()

            Button(role: .destructive) {
                confirmingKill = true
            } label: {
                Label("Kill Session", systemImage: "xmark.octagon")
            }
            .disabled(isSending)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(p3.warmIvory.opacity(0.88))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Session options")

        if let onOpenArtifacts {
            Button {
                AppHaptics.impact(.light)
                let currentDir = liveWorkingDirectory
                onWorkingDirectoryResolved?(currentDir)
                if !cachedSnapshot.brainConversationIDs.isEmpty {
                    onBrainConversationIDsResolved?(cachedSnapshot.brainConversationIDs)
                }
                onOpenArtifacts(currentDir)
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "tray.full")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(p3.warmIvory.opacity(0.88))
                        .frame(width: 30, height: 30)

                    if effectiveArtifactBadgeCount > 0 {
                        Text(effectiveArtifactBadgeCount > 99 ? "99+" : "\(effectiveArtifactBadgeCount)")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.proBrandAmberButtonInk)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(palette.proBrandAmber, in: Capsule())
                            .offset(x: 4, y: -2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                effectiveArtifactBadgeCount > 0
                    ? "Open artifacts, \(effectiveArtifactBadgeCount) items"
                    : "Open artifacts"
            )
        }

        Button {
            AppHaptics.impact(.light)
            if dismissBeforeOpeningTerminal {
                dismiss()
            }
            onOpenTerminal()
        } label: {
            Image(systemName: "terminal")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(agentTint)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open raw terminal")
    }

    private var headerStrip: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    AgentBadgeImageView(
                        assetName: customIconAssetName,
                        fallbackSymbol: item.agentSymbol,
                        tint: agentTint,
                        size: 22,
                        isDark: palette.isDark
                    )

                    Text(item.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(p3.warmIvory)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    ProStatusLED(
                        color: item.isCached ? palette.neutral : statusColor,
                        size: 7,
                        glow: !item.isCached && (liveStatus == .blocked || liveStatus == .working),
                        pulse: liveStatus == .blocked
                    )

                    if !item.hostLabel.isEmpty {
                        Text(item.hostLabel)
                            .font(.caption)
                            .foregroundStyle(p3.mutedSlate)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 6)

                if let usage = contextUsage, !usage.badgeText.isEmpty {
                    contextMeterPill(usage)
                }

                Button {
                    AppHaptics.impact(.light)
                    toggleSearchBar()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isSearchPresented ? p3.p3Phosphor : .secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            isSearchPresented ? p3.p3Phosphor.opacity(0.14) : palette.inputFill,
                            in: Circle()
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    isSearchPresented ? p3.p3Phosphor.opacity(0.55) : palette.borderSubtle,
                                    lineWidth: 0.75
                                )
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSearchPresented ? "Hide conversation search" : "Search conversation")

                AgentChatModeToggle(mode: $displayMode, palette: palette)

                if let onOpenArtifacts {
                    Button {
                        AppHaptics.impact(.light)
                        let currentDir = liveWorkingDirectory
                        onWorkingDirectoryResolved?(currentDir)
                        if !cachedSnapshot.brainConversationIDs.isEmpty {
                            onBrainConversationIDsResolved?(cachedSnapshot.brainConversationIDs)
                        }
                        onOpenArtifacts(currentDir)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "tray.full")
                                .font(.caption.weight(.semibold))
                            if effectiveArtifactBadgeCount > 0 {
                                Text("\(effectiveArtifactBadgeCount)")
                                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                                    .foregroundStyle(palette.proBrandAmberButtonInk)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(palette.proBrandAmber, in: Capsule())
                            }
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(palette.inputFill, in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open artifacts")
                }

                Button {
                    AppHaptics.impact(.light)
                    Task { await refreshAll(includePanes: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(palette.inputFill, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(isPolling || isSending || host == nil)
                .accessibilityLabel("Refresh transcript")

                terminalEscapeButton(dismissBeforeOpening: false)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(surfaceElevated)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
        }
    }

    private var conversationSearchBar: some View {
        let matches = searchMatchIDs
        let hasQuery = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let clampedIndex = matches.isEmpty ? 0 : min(max(currentSearchMatchIndex, 0), matches.count - 1)
        let outline = promptOutlineItems

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(p3.p3Phosphor)

                    TextField("Search conversation…", text: $searchQuery)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($isSearchFieldFocused)
                        .onSubmit {
                            stepSearchMatch(delta: 1)
                        }

                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                            currentSearchMatchIndex = 0
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search query")
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(palette.inputFill, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isSearchFieldFocused ? p3.p3Phosphor.opacity(0.65) : palette.borderSubtle,
                            lineWidth: 0.75
                        )
                )

                if hasQuery {
                    Text(matches.isEmpty ? "0 / 0" : "\(clampedIndex + 1) / \(matches.count)")
                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                        .foregroundStyle(matches.isEmpty ? p3.mutedSlate : p3.p3Phosphor)
                        .fixedSize(horizontal: true, vertical: false)

                    HStack(spacing: 3) {
                        Button {
                            AppHaptics.impact(.light)
                            stepSearchMatch(delta: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(matches.isEmpty ? .secondary : .primary)
                                .frame(width: 24, height: 24)
                                .background(palette.cardFill, in: Circle())
                                .overlay(
                                    Circle()
                                        .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(matches.isEmpty)
                        .accessibilityLabel("Previous match")

                        Button {
                            AppHaptics.impact(.light)
                            stepSearchMatch(delta: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(matches.isEmpty ? .secondary : .primary)
                                .frame(width: 24, height: 24)
                                .background(palette.cardFill, in: Circle())
                                .overlay(
                                    Circle()
                                        .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(matches.isEmpty)
                        .accessibilityLabel("Next match")
                    }
                }

                Menu {
                    if outline.isEmpty {
                        Text("No user prompts yet")
                    } else {
                        ForEach(outline, id: \.id) { entry in
                            Button {
                                AppHaptics.impact(.light)
                                jumpToBlock(entry.id)
                            } label: {
                                Text("\(entry.index). \(entry.preview)")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(p3.p3Phosphor)
                        Text("Prompts")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(p3.warmIvory)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if !outline.isEmpty {
                            Text("\(outline.count)")
                                .font(.system(.caption2, design: .monospaced).weight(.bold))
                                .foregroundStyle(p3.mutedSlate)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(p3.machinedGraphite, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(p3.p3Phosphor.opacity(0.35), lineWidth: 0.75)
                    )
                }
                .accessibilityLabel("Jump to user prompt outline")

                Button {
                    AppHaptics.impact(.light)
                    closeSearchBar()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(palette.cardFill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close search")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(surfaceElevated)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
        }
    }

    private func contextMeterPill(_ usage: AgentContextUsage) -> some View {
        let isHigh = usage.isHighUsage
        let tint = isHigh ? p3.p3Phosphor : p3.mutedSlate
        return Button {
            AppHaptics.impact(.light)
            confirmingCompact = true
        } label: {
            HStack(spacing: 4) {
                if isHigh {
                    ProStatusLED(
                        color: p3.p3Phosphor,
                        size: 5.5,
                        glow: true,
                        pulse: true
                    )
                }
                Text(usage.badgeText)
                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                isHigh ? p3.p3Phosphor.opacity(0.14) : p3.machinedGraphite,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isHigh ? p3.p3Phosphor.opacity(0.55) : palette.borderSubtle,
                        lineWidth: 0.75
                    )
            )
            .shadow(color: isHigh ? p3.p3Phosphor.opacity(0.28) : .clear, radius: 5, y: 0)
        }
        .buttonStyle(.plain)
        .disabled(isSending || !canDispatchRemote)
        .opacity((isSending || !canDispatchRemote) ? 0.5 : 1)
        .accessibilityLabel("Context usage \(usage.badgeText). Tap to compact.")
    }

    private func terminalEscapeButton(dismissBeforeOpening: Bool) -> some View {
        Button {
            AppHaptics.impact(.light)
            if dismissBeforeOpening {
                dismiss()
            }
            onOpenTerminal()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "terminal")
                    .font(.caption.weight(.semibold))
                Text("Terminal")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(agentTint)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(palette.pillFill(for: agentTint), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(agentTint.opacity(0.38), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open raw terminal")
    }

    private var paneSwitcherStrip: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(panes) { pane in
                        let isSelected = pane.paneID == selectedPaneID
                        let label = AgentRemotePaneResolver.chipLabel(
                            for: pane,
                            includeWindowIndex: hasMultipleWindows
                        )
                        Button {
                            guard selectedPaneID != pane.paneID else { return }
                            AppHaptics.impact(.light)
                            selectedPaneID = pane.paneID
                            Task { await selectPaneAndRefresh(pane.paneID) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isSelected ? "rectangle.inset.filled" : "rectangle")
                                    .font(.caption2.weight(.semibold))
                                Text(label)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(isSelected ? palette.proBrandAmberButtonInk : .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? palette.proBrandAmber : palette.cardFill,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        isSelected ? palette.proBrandAmber : palette.borderSubtle,
                                        lineWidth: 0.75
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(label)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .background(surfaceBase)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
        }
    }

    // MARK: - Live Transcript

    private var transcriptSection: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Color.clear
                            .frame(height: 1)
                            .id("transcript-top")

                        if isLoadingInitial && transcript.isEmpty && optimisticMessages.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Capturing live pane output…")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 12)
                        } else if transcript.isEmpty && optimisticMessages.isEmpty {
                            Text("No pane output yet. Send a message or open the raw terminal.")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 12)
                        } else if displayMode == .chat {
                            chatStreamContent
                        } else {
                            Text(transcript)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .multilineTextAlignment(.leading)
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("transcript-bottom")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .background(transcriptBackdrop)
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            if value.translation.height > 12 {
                                autoScrollEnabled = false
                            }
                        }
                )
                .onChange(of: transcript) { _, _ in
                    reconcileOptimisticMessages()
                    guard autoScrollEnabled else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo("transcript-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: optimisticMessages.count) { _, _ in
                    guard autoScrollEnabled else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo("transcript-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: liveStatus) { _, newStatus in
                    guard newStatus == .working, autoScrollEnabled else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo("transcript-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: scrollToBlockTrigger) { _, _ in
                    let displayItems = AgentChatActivityGrouper.group(displayedBlocks)
                    guard let targetID = AgentChatActivityGrouper.displayItemID(
                        forBlockID: scrollToBlockID,
                        in: displayItems
                    ) else { return }
                    withAnimation(.easeInOut(duration: 0.22)) {
                        proxy.scrollTo(targetID, anchor: .center)
                    }
                }
                .onChange(of: scrollToBottomTrigger) { _, _ in
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo("transcript-bottom", anchor: .bottom)
                    }
                }
                .onAppear {
                    guard autoScrollEnabled else { return }
                    DispatchQueue.main.async {
                        guard autoScrollEnabled else { return }
                        proxy.scrollTo("transcript-bottom", anchor: .bottom)
                    }
                }

                if !autoScrollEnabled {
                    Button {
                        AppHaptics.impact(.light)
                        autoScrollEnabled = true
                        scrollToBottomTrigger += 1
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(
                                palette.isDark
                                    ? Color(red: 0x9B / 255.0, green: 0xA3 / 255.0, blue: 0xB0 / 255.0)
                                    : Color.secondary
                            )
                            .frame(width: 34, height: 34)
                            .background(p3.userBubbleFill, in: Circle())
                            .overlay(
                                Circle()
                                    .strokeBorder(p3.subtleCardBorder, lineWidth: 1)
                            )
                            .shadow(
                                color: .black.opacity(palette.isDark ? 0.30 : 0.10),
                                radius: 6,
                                y: 2
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Jump to bottom and resume auto-scroll")
                    .padding(.trailing, 14)
                    .padding(.bottom, 10)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
        }
    }

    static func shouldShowAssistantHeader(at index: Int, in blocks: [AgentChatBlock]) -> Bool {
        guard index > 0, index < blocks.count else { return true }
        switch blocks[index - 1] {
        case .thinking, .toolActivity, .assistantMessage:
            return false
        case .userMessage:
            return true
        case .artifactHint:
            var cursor = index - 1
            while cursor >= 0 {
                switch blocks[cursor] {
                case .userMessage:
                    return true
                case .assistantMessage, .thinking, .toolActivity:
                    return false
                case .artifactHint:
                    cursor -= 1
                }
            }
            return true
        }
    }

    private var chatStreamContent: some View {
        let blocks = displayedBlocks
        let displayItems = AgentChatActivityGrouper.group(blocks)
        let slashResult = slashCommandResult
        let activeMatchID = activeSearchMatchID
        let lastAssistantBlockID = blocks.last(where: {
            if case .assistantMessage = $0 { return true }
            return false
        })?.id
        return Group {
            if blocks.isEmpty && slashResult == nil && optimisticMessages.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    if liveStatus != .working || liveActivityLabel == nil {
                        Text(transcript)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if liveStatus == .working {
                        AgentLiveWorkingRow(
                            label: liveActivityLabel ?? "Thinking…",
                            agentTint: agentTint,
                            isDark: palette.isDark
                        )
                        .id("live-working-row")
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(displayItems) { displayItem in
                        let isActiveSearchMatch = displayItem.containsBlockID(activeMatchID)
                        Group {
                            switch displayItem {
                            case .activityGroup(_, let steps):
                                AgentActivityGroupRow(steps: steps, palette: palette)
                            case .block(let block, _):
                                switch block {
                                case .userMessage(_, let text):
                                    AgentUserMessageBubble(text: text, palette: palette)
                                case .assistantMessage(let id, let text):
                                    AgentAssistantMessageBlock(
                                        text: text,
                                        agentName: item.agentName,
                                        agentSymbol: item.agentSymbol,
                                        agentSlug: item.agentSlug,
                                        sessionName: item.sessionName,
                                        hostLabel: item.hostLabel,
                                        agentTint: agentTint,
                                        isLatestMessage: id == lastAssistantBlockID,
                                        showHeader: false,
                                        palette: palette,
                                        onOpenFilePath: onOpenArtifactFile.map { handler in
                                            { path in
                                                let currentDir = liveWorkingDirectory
                                                onWorkingDirectoryResolved?(currentDir)
                                                let combinedIDs = cachedSnapshot.brainConversationIDs.union(
                                                    AgentArtifactsHelper.extractBrainConversationIDs(from: path)
                                                )
                                                if !combinedIDs.isEmpty {
                                                    onBrainConversationIDsResolved?(combinedIDs)
                                                }
                                                handler(path, currentDir)
                                            }
                                        }
                                    )
                                case .thinking(_, let summary, let text):
                                    AgentThinkingPill(summary: summary, text: text, palette: palette)
                                case .toolActivity(_, let summary, let entries):
                                    AgentToolActivityPill(summary: summary, entries: entries, palette: palette)
                                case .artifactHint(_, let kind, let title, let subtitle):
                                    let artifactChipTap: (() -> Void)? = {
                                        let currentDir = liveWorkingDirectory
                                        if (kind == .file || kind == .plan),
                                           !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                           let onOpenArtifactFile {
                                            return {
                                                onWorkingDirectoryResolved?(currentDir)
                                                let combinedIDs = cachedSnapshot.brainConversationIDs.union(
                                                    AgentArtifactsHelper.extractBrainConversationIDs(from: subtitle)
                                                )
                                                if !combinedIDs.isEmpty {
                                                    onBrainConversationIDsResolved?(combinedIDs)
                                                }
                                                onOpenArtifactFile(subtitle, currentDir)
                                            }
                                        }
                                        return onOpenArtifacts.map { handler in
                                            {
                                                onWorkingDirectoryResolved?(currentDir)
                                                if !cachedSnapshot.brainConversationIDs.isEmpty {
                                                    onBrainConversationIDsResolved?(cachedSnapshot.brainConversationIDs)
                                                }
                                                handler(currentDir)
                                            }
                                        }
                                    }()
                                    AgentArtifactChip(
                                        kind: kind,
                                        title: title,
                                        subtitle: subtitle,
                                        palette: palette,
                                        onTap: artifactChipTap
                                    )
                                }
                            }
                        }
                        .padding(isActiveSearchMatch ? 4 : 0)
                        .background(
                            isActiveSearchMatch ? p3.p3Phosphor.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous)
                                .strokeBorder(
                                    isActiveSearchMatch ? p3.p3Phosphor.opacity(0.85) : Color.clear,
                                    lineWidth: isActiveSearchMatch ? 1.5 : 0
                                )
                        )
                        .shadow(
                            color: isActiveSearchMatch ? p3.p3Phosphor.opacity(0.25) : .clear,
                            radius: isActiveSearchMatch ? 6 : 0
                        )
                        .id(displayItem.id)
                    }

                    ForEach(optimisticMessages) { optimistic in
                        VStack(alignment: .trailing, spacing: 4) {
                            AgentUserMessageBubble(text: optimistic.text, palette: palette)
                            if let failureMessage = optimistic.failureMessage {
                                AgentFailedOptimisticBubbleFooter(
                                    errorMessage: failureMessage,
                                    isDisabled: isSending || !canDispatchRemote,
                                    palette: palette,
                                    onRetry: {
                                        retryFailedOptimisticMessage(optimistic)
                                    },
                                    onRestoreToComposer: {
                                        restoreFailedOptimisticMessageToComposer(optimistic)
                                    },
                                    onCopy: {
                                        UIPasteboard.general.string = optimistic.text
                                    }
                                )
                            } else {
                                HStack(spacing: 4) {
                                    if !optimistic.isDelivered {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.7)
                                            .tint(p3.p3Phosphor)
                                        Text("Sending…")
                                            .font(.system(.caption2, design: .monospaced).weight(.medium))
                                            .foregroundStyle(p3.p3Phosphor.opacity(0.85))
                                    } else {
                                        Text("Sent")
                                            .font(.system(.caption2, design: .monospaced).weight(.medium))
                                            .foregroundStyle(p3.mutedSlate)
                                    }
                                }
                                .padding(.trailing, 6)
                            }
                        }
                        .id("optimistic-\(optimistic.id.uuidString)")
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if let slashResult {
                        AgentSlashCommandCard(
                            result: slashResult,
                            isDisabled: isSending || !canDispatchRemote,
                            palette: palette,
                            onDismiss: {
                                dismissSlashCommandOverlay()
                            }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if liveStatus == .working {
                        AgentLiveWorkingRow(
                            label: liveActivityLabel ?? "Thinking…",
                            agentTint: agentTint,
                            isDark: palette.isDark
                        )
                        .id("live-working-row")
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
        }
    }

    // MARK: - Question Navigation Bar (Optional Edge-Case TUI Pad)

    private var questionNavigationBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)

            VStack(spacing: 6) {
                if !quickNumberOptions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Text("Option")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.trailing, 2)

                            ForEach(quickNumberOptions, id: \.self) { number in
                                navKeyPill(
                                    title: "\(number)",
                                    systemImage: nil,
                                    isProminent: false,
                                    accessibilityLabel: "Select option \(number)"
                                ) {
                                    Task { await sendSpecialKey("\(number)", refreshDelay: .milliseconds(250)) }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        navKeyPill(
                            title: nil,
                            systemImage: "arrow.up",
                            isProminent: false,
                            accessibilityLabel: "Up arrow"
                        ) {
                            Task { await sendSpecialKey("Up", refreshDelay: .milliseconds(250)) }
                        }

                        navKeyPill(
                            title: nil,
                            systemImage: "arrow.down",
                            isProminent: false,
                            accessibilityLabel: "Down arrow"
                        ) {
                            Task { await sendSpecialKey("Down", refreshDelay: .milliseconds(250)) }
                        }

                        navKeyPill(
                            title: nil,
                            systemImage: "arrow.left",
                            isProminent: false,
                            accessibilityLabel: "Left arrow"
                        ) {
                            Task { await sendSpecialKey("Left", refreshDelay: .milliseconds(250)) }
                        }

                        navKeyPill(
                            title: nil,
                            systemImage: "arrow.right",
                            isProminent: false,
                            accessibilityLabel: "Right arrow"
                        ) {
                            Task { await sendSpecialKey("Right", refreshDelay: .milliseconds(250)) }
                        }

                        navKeyPill(
                            title: "Space",
                            systemImage: nil,
                            isProminent: false,
                            accessibilityLabel: "Space key"
                        ) {
                            Task { await sendSpecialKey("Space", refreshDelay: .milliseconds(250)) }
                        }

                        navKeyPill(
                            title: "Tab",
                            systemImage: nil,
                            isProminent: false,
                            accessibilityLabel: "Tab key"
                        ) {
                            Task { await sendSpecialKey("Tab", refreshDelay: .milliseconds(250)) }
                        }

                        navKeyPill(
                            title: "Enter",
                            systemImage: "return",
                            isProminent: true,
                            accessibilityLabel: "Enter key"
                        ) {
                            Task { await sendSpecialKey("Enter", refreshDelay: .milliseconds(250)) }
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
            .padding(.vertical, 8)
            .background(surfaceElevated)
        }
    }

    private func navKeyPill(
        title: String?,
        systemImage: String?,
        isProminent: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        let enabled = !isSending && canDispatchRemote
        let fg: Color = isProminent ? palette.proBrandAmberButtonInk : .primary
        let bg: Color = isProminent ? palette.proBrandAmber : palette.cardFill
        let stroke: Color = isProminent ? palette.proBrandAmber : palette.borderSubtle

        return Button {
            AppHaptics.impact(isProminent ? .medium : .light)
            action()
        } label: {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.bold))
                }
                if let title {
                    Text(title)
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(fg)
            .frame(minWidth: title == nil ? 36 : 32, minHeight: 32)
            .padding(.horizontal, title == nil ? 4 : 10)
            .background(bg, in: Capsule())
            .overlay(Capsule().strokeBorder(stroke, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Queued Follow-Up Messages Strip

    private var queuedMessagesStrip: some View {
        let nextPrompt = queuedPrompts.first
        return VStack(spacing: 0) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)

            HStack(spacing: 8) {
                ProStatusLED(
                    color: p3.p3Phosphor,
                    size: 6,
                    glow: true,
                    pulse: liveStatus == .working
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text("Queued (\(queuedPrompts.count)) · Sends when Ready")
                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                        .foregroundStyle(p3.p3Phosphor)
                        .lineLimit(1)

                    if let preview = nextPrompt?.text {
                        Text(preview)
                            .font(.caption)
                            .foregroundStyle(p3.warmIvory.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 6)

                Button {
                    AppHaptics.impact(.medium)
                    dispatchNextQueuedPrompt()
                } label: {
                    Text("Send Now")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.proBrandAmberButtonInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(p3.p3Phosphor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isSending || !canDispatchRemote)
                .opacity((isSending || !canDispatchRemote) ? 0.5 : 1)
                .accessibilityLabel("Send next queued prompt now")

                Button {
                    AppHaptics.impact(.light)
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if let first = queuedPrompts.first {
                            composerStore.removeQueuedPrompt(id: first.id, for: item.id)
                        }
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(palette.cardFill, in: Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel next queued prompt")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(p3.machinedGraphite)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(p3.p3Phosphor.opacity(0.7))
                    .frame(width: 2.5)
            }
        }
    }

    private func selectDecisionOption(
        _ option: AgentChoiceOption,
        in question: AgentInteractiveQuestion?
    ) async {
        if let question, !question.isNumbered {
            let keys = AgentQuestionNavigationDetector.navigationKeys(selecting: option, in: question)
            await sendSpecialKeysSequence(keys)
            return
        }
        await sendKeys(text: "\(option.number)", pressEnter: true)
    }

    private func submitMultipleDecisionOptions(
        _ options: [AgentChoiceOption],
        customText: String,
        in question: AgentInteractiveQuestion?
    ) {
        let reply = AgentTranscriptParser.formatMultiSelectReply(
            options: options,
            customText: customText
        )
        guard !reply.isEmpty else { return }
        dismissedDecisionTranscriptHash = nil
        sendPromptText(reply)
    }

    private func handleDecisionApprove() async {
        if let question = interactiveQuestion, !question.options.isEmpty {
            let preferred = question.options.first {
                let lower = $0.label.lowercased()
                return lower == "yes"
                    || lower.hasPrefix("yes,")
                    || lower.hasPrefix("yes ")
                    || lower.hasPrefix("allow")
                    || lower.hasPrefix("approve")
                    || lower.hasPrefix("trust")
            } ?? question.options.first
            if let option = preferred {
                await selectDecisionOption(option, in: question)
                return
            }
        }
        await sendKeys(text: "y", pressEnter: true)
    }

    private func handleDecisionDeny() async {
        switch AgentTranscriptParser.planDenyAction(for: interactiveQuestion) {
        case .selectOption(let option):
            await selectDecisionOption(option, in: interactiveQuestion)
        case .sendText(let text):
            await sendKeys(text: text, pressEnter: true)
        case .sendEscape:
            await sendSpecialKey("Escape")
        }
    }

    // MARK: - Remote Execution & Polling

    private func makeHostTarget() -> AgentHostTarget? {
        guard let host else { return nil }
        return AgentHostTarget(host: host, sessionManager: sessionManager, allHosts: allHosts)
    }

    private func discoverRemoteSkills() async {
        guard let target = makeHostTarget() else { return }
        do {
            let result = try await AgentAuthHelper.exec(
                AgentSkillDiscovery.listSkillsCommand(workingDirectory: liveWorkingDirectory),
                on: target,
                timeout: .seconds(6)
            )
            guard !Task.isCancelled, result.exitCode == 0 else { return }
            discoveredSkills = AgentSkillDiscovery.parseSkills(from: result.stdout)
        } catch {
            // Best-effort non-blocking remote skill discovery.
        }
    }

    private func discoverRepoFiles() async {
        guard let target = makeHostTarget() else { return }
        do {
            let result = try await AgentAuthHelper.exec(
                AgentFileMentionHelper.listRepoFilesCommand(workingDirectory: liveWorkingDirectory),
                on: target,
                timeout: .seconds(6)
            )
            guard !Task.isCancelled, result.exitCode == 0 else { return }
            discoveredRepoFiles = AgentFileMentionHelper.parseFileList(from: result.stdout)
        } catch {
            // Best-effort non-blocking remote file discovery for @file mentions.
        }
    }

    private func discoverRemoteModels() async {
        guard let host else {
            discoveredModels = []
            return
        }

        if let cached = AgentModelDiscoveryCache.shared.models(
            forHostID: host.id,
            agentSlug: item.agentSlug
        ) {
            discoveredModels = cached
            return
        }

        guard let target = makeHostTarget(),
              let command = AgentModelDiscovery.listModelsCommand(
                  forSlug: item.agentSlug,
                  fallbackName: item.agentName
              ) else {
            return
        }

        do {
            let result = try await AgentAuthHelper.exec(
                command,
                on: target,
                timeout: .seconds(10)
            )
            guard !Task.isCancelled else { return }
            let liveModels = AgentModelDiscovery.parseLiveModels(
                from: result.stdout,
                forSlug: item.agentSlug,
                fallbackName: item.agentName
            )
            if !liveModels.isEmpty {
                AgentModelDiscoveryCache.shared.store(
                    liveModels,
                    forHostID: host.id,
                    agentSlug: item.agentSlug
                )
                discoveredModels = liveModels
            }
        } catch {
            // Best-effort non-blocking remote model discovery.
        }
    }

    private func refreshAll(includePanes: Bool) async {
        if includePanes {
            await refreshPanes()
        }
        await refreshTranscript()
    }

    private func refreshPanes() async {
        guard let target = makeHostTarget() else { return }
        do {
            let result = try await AgentAuthHelper.exec(
                TMuxSessionHelper.listSessionPanesCommand(sessionName: item.sessionName),
                on: target,
                timeout: .seconds(6)
            )
            guard !Task.isCancelled, result.exitCode == 0 else { return }
            let parsed = TMuxSessionHelper.parseSessionPanes(from: result.stdout)
            panes = parsed
            selectedPaneID = AgentRemotePaneResolver.resolveSelectedPaneID(
                currentSelection: selectedPaneID,
                availablePanes: parsed
            )
            onWorkingDirectoryResolved?(liveWorkingDirectory)
        } catch {
            // Keep existing pane list on transient poll failure.
        }
    }

    private func selectPaneAndRefresh(_ paneID: String) async {
        hasLoadedInitialTranscript = false
        if let target = makeHostTarget() {
            _ = try? await AgentAuthHelper.exec(
                TMuxSessionHelper.selectPaneCommand(sessionName: item.sessionName, paneID: paneID),
                on: target,
                timeout: .seconds(5)
            )
        }
        await refreshTranscript()
    }

    private func refreshTranscript() async {
        guard let target = makeHostTarget(), !isPolling, !isSessionEnded else { return }
        isPolling = true
        defer { isPolling = false }

        do {
            let result = try await AgentAuthHelper.exec(
                TMuxSessionHelper.capturePaneCommand(
                    sessionName: item.sessionName,
                    paneID: selectedPaneID,
                    lines: nil
                ),
                on: target,
                timeout: .seconds(6)
            )
            guard !Task.isCancelled else { return }

            if result.exitCode == 0 {
                pollError = nil
                pollErrorNeedsInteractiveReconnect = false
                if isSessionEnded {
                    isSessionEnded = false
                    didNotifySessionEnded = false
                }
                let now = Date()
                let formatted = AgentRemoteTranscriptFormatter.format(result.stdout)
                let isInitialLoad = !hasLoadedInitialTranscript
                let transcriptChanged = (!formatted.isEmpty || transcript.isEmpty) && formatted != transcript
                if transcriptChanged {
                    transcript = formatted
                    if !isInitialLoad {
                        lastTranscriptChangedAt = now
                    }
                    if pendingSlashCommand != nil, formatted != preservedTranscriptSnapshot {
                        let check = AgentSlashCommandReconciler.reconcile(
                            previousBlocks: preservedBlocksSnapshot,
                            previousTranscript: preservedTranscriptSnapshot,
                            newTranscript: formatted,
                            pendingSlashCommand: pendingSlashCommand,
                            clearsConversation: pendingSlashClearsConversation
                        )
                        if !check.preservedConversation {
                            clearSlashCommandState(rebuildSnapshot: false)
                        }
                    }
                    scheduleSnapshotRebuild()
                    if AgentSessionLifecycleDetector.hasExitedToShellMarker(in: formatted) {
                        Task { await refreshPanes() }
                    }
                }
                hasLoadedInitialTranscript = true
                let classified = AgentInboxClassifier.classify(
                    paneOutput: result.stdout,
                    detectedCommand: selectedPaneCommand
                )
                let hasInteractiveQuestion = transcriptChanged
                    ? (AgentTranscriptParser.parseInteractiveQuestion(from: formatted) != nil
                        || AgentTranscriptParser.hasInteractiveTUIPickerCue(in: formatted))
                    : (cachedSnapshot.interactiveQuestion != nil
                        || cachedSnapshot.hasInteractiveTUIPickerCue)
                let previousStatus = liveStatus
                liveStatus = AgentLiveStatusResolver.resolve(
                    classifiedStatus: classified.status,
                    transcriptChanged: transcriptChanged,
                    isInitialLoad: isInitialLoad,
                    lastTranscriptChangedAt: lastTranscriptChangedAt,
                    lastSentAt: lastSentAt,
                    hasInteractiveQuestion: hasInteractiveQuestion,
                    now: now
                )
                liveBlockedPrompt = classified.blockedPrompt

                if let live = connectedLiveSession, live.isTmuxBacked {
                    let reconciled = AgentInboxReducer.reconciledActivityState(
                        liveState: live.agentActivityState,
                        isTmuxBacked: live.isTmuxBacked,
                        remoteRawStatus: liveStatus,
                        remoteBlockedPrompt: liveBlockedPrompt,
                        isRemoteCached: false
                    )
                    if live.agentActivityState != reconciled {
                        live.agentActivityState = reconciled
                    }
                }

                let isCurrentlyVisible = scenePhase == .active && !isAppLocked
                if liveStatus != previousStatus
                    || (isInitialLoad && liveStatus == .done)
                    || (transcriptChanged && liveStatus == .done)
                {
                    synchronizeStatusToCacheAndParent(
                        markDoneAsRead: liveStatus == .done && isCurrentlyVisible
                    )
                }

                reconcileOptimisticMessages()

                if AgentQueuePolicy.shouldAutoDispatch(
                    previousStatus: previousStatus,
                    newStatus: liveStatus,
                    queueCount: queuedPrompts.count,
                    isSending: isSending
                ) {
                    dispatchNextQueuedPrompt()
                }
            } else {
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let combined = [stderr, result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)]
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                if TMuxSessionHelper.isSessionAlreadyGoneError(result.stderr)
                    || TMuxSessionHelper.isSessionAlreadyGoneError(combined)
                {
                    markSessionEnded()
                } else if !stderr.isEmpty {
                    pollError = stderr
                    pollErrorNeedsInteractiveReconnect = false
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            pollError = error.localizedDescription
            pollErrorNeedsInteractiveReconnect = Self.requiresInteractiveReconnect(for: error)
        }
    }

    private func synchronizeStatusToCacheAndParent(markDoneAsRead: Bool) {
        let previewLines = Self.syncCacheAndReadState(
            item: item,
            liveStatus: liveStatus,
            transcript: transcript,
            workingDirectory: liveWorkingDirectory,
            markDoneAsRead: markDoneAsRead,
            defaults: sessionManager.cacheDefaults
        )
        sessionManager.noteCacheChanged()
        onStatusSynchronized?(liveStatus, previewLines, markDoneAsRead && liveStatus == .done)
    }

    private func markSessionEnded() {
        withAnimation(.easeInOut(duration: 0.18)) {
            isSessionEnded = true
            pollError = nil
            pollErrorNeedsInteractiveReconnect = false
        }
        if !didNotifySessionEnded {
            didNotifySessionEnded = true
            onDidSendAction()
        }
    }

    private func handleReconnectTap() {
        if pollErrorNeedsInteractiveReconnect, host != nil {
            showingReconnectSheet = true
            return
        }
        guard !isReconnecting else { return }
        isReconnecting = true
        Task {
            defer { isReconnecting = false }
            if let host,
               let live = sessionManager.connectedSession(for: host.id) {
                _ = await live.session.probe(timeout: .seconds(3))
            }
            guard let target = makeHostTarget() else {
                if host != nil {
                    showingReconnectSheet = true
                }
                return
            }
            do {
                let probeResult = try await AgentAuthHelper.exec(
                    TMuxSessionHelper.capturePaneCommand(
                        sessionName: item.sessionName,
                        paneID: selectedPaneID,
                        lines: 50
                    ),
                    on: target,
                    timeout: .seconds(8)
                )
                guard !Task.isCancelled else { return }
                if probeResult.exitCode == 0 {
                    pollError = nil
                    pollErrorNeedsInteractiveReconnect = false
                    await refreshAll(includePanes: true)
                } else if TMuxSessionHelper.isSessionAlreadyGoneError(probeResult.stderr) {
                    markSessionEnded()
                } else {
                    let stderr = probeResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    pollError = stderr.isEmpty ? "Reconnect failed (exit \(probeResult.exitCode))." : stderr
                }
            } catch {
                guard !Task.isCancelled else { return }
                pollError = error.localizedDescription
                let needsInteractive = Self.requiresInteractiveReconnect(for: error)
                pollErrorNeedsInteractiveReconnect = needsInteractive
                if needsInteractive, host != nil {
                    showingReconnectSheet = true
                }
            }
        }
    }

    private func relaunchAgentInShell() async {
        let descriptor = AgentVisuals.agentDescriptor(forSlug: item.agentSlug)
        let command = TMuxSessionHelper.relaunchInShellCommand(
            agent: descriptor,
            workingDirectory: liveWorkingDirectory
        )
        let succeeded = await sendKeys(text: command, pressEnter: true, allowLiveFastPath: false)
        if succeeded {
            await refreshAll(includePanes: true)
        }
    }

    private func relaunchEndedSession() async {
        guard !isRelaunchingSession else { return }
        guard let target = makeHostTarget() else {
            actionError = "Host is unavailable."
            AppHaptics.notify(.error)
            return
        }
        isRelaunchingSession = true
        defer { isRelaunchingSession = false }

        let descriptor = AgentVisuals.agentDescriptor(forSlug: item.agentSlug)
        let launchCommand = TMuxSessionHelper.launchDetachedCommand(
            agent: descriptor,
            workingDirectory: liveWorkingDirectory,
            sessionName: item.sessionName,
            forceNewSession: false
        )
        do {
            let result = try await AgentAuthHelper.exec(launchCommand, on: target, timeout: .seconds(10))
            guard result.exitCode == 0 else {
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                actionError = !stderr.isEmpty
                    ? stderr
                    : (!stdout.isEmpty ? stdout : "Failed to relaunch \(item.agentName) (exit \(result.exitCode)).")
                AppHaptics.notify(.error)
                return
            }
            actionError = nil
            pollError = nil
            pollErrorNeedsInteractiveReconnect = false
            withAnimation(.easeInOut(duration: 0.18)) {
                isSessionEnded = false
                didNotifySessionEnded = false
                liveStatus = .working
            }
            AppHaptics.notify(.success)
            onDidSendAction()
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await refreshAll(includePanes: true)
        } catch {
            actionError = error.localizedDescription
            AppHaptics.notify(.error)
        }
    }

    private func handleBackToAgentsFromEndedSession() {
        onDidSendAction()
        if presentationStyle == .splitPane {
            onDismissSessionEnded?()
        } else {
            dismiss()
        }
    }

    private func sendPromptText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending, canDispatchRemote else { return }
        if !isExitedToShell && AgentSlashCommandCatalog.isSlashCommand(trimmed) {
            dispatchSlashCommand(trimmed)
            return
        }
        clearSlashCommandState()
        autoScrollEnabled = true
        let previousStatus = liveStatus
        let optimistic = OptimisticUserMessage(text: trimmed)
        lastSentAt = optimistic.sentAt
        liveStatus = .working
        withAnimation(.easeOut(duration: 0.16)) {
            optimisticMessages.append(optimistic)
        }
        scrollToBottomTrigger += 1
        Task {
            await dispatchOptimisticSend(
                optimisticID: optimistic.id,
                sentAt: optimistic.sentAt,
                text: trimmed,
                previousStatus: previousStatus,
                reinsertQueuedPromptOnFailure: nil
            )
        }
    }

    private func queuePromptText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, canDispatchRemote else { return }
        AppHaptics.impact(.light)
        withAnimation(.easeInOut(duration: 0.16)) {
            composerStore.enqueuePrompt(QueuedAgentPrompt(text: trimmed), for: item.id)
        }
    }

    private func dispatchNextQueuedPrompt() {
        guard !queuedPrompts.isEmpty, !isSending, canDispatchRemote else { return }
        var dequeued: QueuedAgentPrompt?
        withAnimation(.easeInOut(duration: 0.16)) {
            dequeued = composerStore.dequeueNextPrompt(for: item.id)
        }
        guard let nextPrompt = dequeued else { return }
        let trimmed = nextPrompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if !isExitedToShell && AgentSlashCommandCatalog.isSlashCommand(trimmed) {
            dispatchSlashCommand(trimmed, reinsertQueuedPromptOnFailure: nextPrompt)
            return
        }

        clearSlashCommandState()
        autoScrollEnabled = true
        let previousStatus = liveStatus
        let optimistic = OptimisticUserMessage(text: trimmed)
        lastSentAt = optimistic.sentAt
        liveStatus = .working
        withAnimation(.easeOut(duration: 0.16)) {
            optimisticMessages.append(optimistic)
        }
        scrollToBottomTrigger += 1
        Task {
            await dispatchOptimisticSend(
                optimisticID: optimistic.id,
                sentAt: optimistic.sentAt,
                text: trimmed,
                previousStatus: previousStatus,
                reinsertQueuedPromptOnFailure: nextPrompt
            )
        }
    }

    private func dispatchOptimisticSend(
        optimisticID: UUID,
        sentAt: Date,
        text: String,
        previousStatus: AgentInboxStatus,
        reinsertQueuedPromptOnFailure: QueuedAgentPrompt?
    ) async {
        let succeeded = await sendKeys(
            text: text,
            pressEnter: true,
            allowLiveFastPath: true,
            optimisticID: optimisticID
        )
        if succeeded {
            markOptimisticMessageDelivered(optimisticID)
            if let changedAt = lastTranscriptChangedAt, changedAt >= sentAt {
                removeOptimisticMessage(optimisticID)
            }
        } else {
            lastSentAt = nil
            if liveStatus == .working && previousStatus != .working {
                liveStatus = previousStatus
            }
            if let queuedPrompt = reinsertQueuedPromptOnFailure {
                withAnimation(.easeInOut(duration: 0.16)) {
                    composerStore.reinsertPromptAtFront(queuedPrompt, for: item.id)
                }
                removeOptimisticMessage(optimisticID)
            } else {
                markOptimisticMessageFailed(
                    optimisticID,
                    errorMessage: actionError ?? "Delivery failed."
                )
            }
        }
    }

    private func markOptimisticMessageDelivered(_ id: UUID) {
        guard let index = optimisticMessages.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            optimisticMessages[index].isDelivered = true
            optimisticMessages[index].failureMessage = nil
        }
    }

    private func markOptimisticMessageFailed(_ id: UUID, errorMessage: String) {
        guard let index = optimisticMessages.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            optimisticMessages[index].isDelivered = false
            optimisticMessages[index].failureMessage = errorMessage
        }
    }

    private func retryFailedOptimisticMessage(_ message: OptimisticUserMessage) {
        guard !isSending, canDispatchRemote,
              let index = optimisticMessages.firstIndex(where: { $0.id == message.id })
        else { return }
        let now = Date()
        let previousStatus = liveStatus
        withAnimation(.easeOut(duration: 0.14)) {
            optimisticMessages[index].failureMessage = nil
            optimisticMessages[index].isDelivered = false
            optimisticMessages[index].sentAt = now
        }
        actionError = nil
        lastSentAt = now
        liveStatus = .working
        Task {
            await dispatchOptimisticSend(
                optimisticID: message.id,
                sentAt: now,
                text: message.text,
                previousStatus: previousStatus,
                reinsertQueuedPromptOnFailure: nil
            )
        }
    }

    private func restoreFailedOptimisticMessageToComposer(_ message: OptimisticUserMessage) {
        let merged = composerStore.restoreFailedPromptToComposer(message.text, for: item.id)
        draftInjectionRequest = AgentDraftInjectionRequest(
            text: merged,
            mode: .restoreFailedPrompt
        )
        removeOptimisticMessage(message.id)
        composerFocusTrigger += 1
    }

    private func removeOptimisticMessage(_ id: UUID) {
        guard optimisticMessages.contains(where: { $0.id == id }) else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            optimisticMessages.removeAll { $0.id == id }
        }
    }

    private func reconcileOptimisticMessages(
        blocks: [AgentChatBlock]? = nil,
        rawTranscript: String? = nil
    ) {
        guard !optimisticMessages.isEmpty else { return }
        let remaining = AgentOptimisticReconciler.unconfirmedMessages(
            optimisticMessages,
            blocks: blocks ?? parsedBlocks,
            rawTranscript: rawTranscript ?? transcript
        )
        if remaining != optimisticMessages {
            withAnimation(.easeOut(duration: 0.14)) {
                optimisticMessages = remaining
            }
        }
    }

    private func scheduleSnapshotRebuild() {
        snapshotGeneration += 1
        let generation = snapshotGeneration
        let currentTranscript = transcript
        let prevBlocks = preservedBlocksSnapshot
        let prevTranscript = preservedTranscriptSnapshot
        let pendingSlash = pendingSlashCommand
        let clearsConv = pendingSlashClearsConversation

        snapshotRebuildTask?.cancel()

        if currentTranscript.count <= 4_000 {
            let snapshot = CachedTranscriptSnapshot.build(
                transcript: currentTranscript,
                previousBlocks: prevBlocks,
                previousTranscript: prevTranscript,
                pendingSlashCommand: pendingSlash,
                clearsConversation: clearsConv
            )
            cachedSnapshot = snapshot
            rebuildSearchMatchesIfNeeded(blocks: snapshot.reconciliation.blocks)
            reconcileOptimisticMessages(blocks: snapshot.reconciliation.blocks, rawTranscript: currentTranscript)
            return
        }

        snapshotRebuildTask = Task.detached(priority: .userInitiated) {
            let snapshot = CachedTranscriptSnapshot.build(
                transcript: currentTranscript,
                previousBlocks: prevBlocks,
                previousTranscript: prevTranscript,
                pendingSlashCommand: pendingSlash,
                clearsConversation: clearsConv
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard snapshotGeneration == generation else { return }
                cachedSnapshot = snapshot
                rebuildSearchMatchesIfNeeded(blocks: snapshot.reconciliation.blocks)
                reconcileOptimisticMessages(blocks: snapshot.reconciliation.blocks, rawTranscript: currentTranscript)
            }
        }
    }

    private func rebuildSearchMatchesIfNeeded(blocks: [AgentChatBlock]? = nil) {
        guard isSearchPresented, !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if !cachedSearchMatchIDs.isEmpty {
                cachedSearchMatchIDs = []
            }
            return
        }
        let sourceBlocks = blocks ?? cachedSnapshot.reconciliation.blocks
        cachedSearchMatchIDs = AgentChatSearchHelper.matchingBlockIDs(in: sourceBlocks, query: searchQuery)
    }

    private func toggleSearchBar() {
        withAnimation(.easeInOut(duration: 0.18)) {
            if isSearchPresented {
                isSearchPresented = false
                searchQuery = ""
                cachedSearchMatchIDs = []
                currentSearchMatchIndex = 0
                isSearchFieldFocused = false
            } else {
                isSearchPresented = true
                if displayMode == .raw {
                    displayMode = .chat
                }
                isSearchFieldFocused = true
                rebuildSearchMatchesIfNeeded()
            }
        }
    }

    private func closeSearchBar() {
        withAnimation(.easeInOut(duration: 0.18)) {
            isSearchPresented = false
            searchQuery = ""
            cachedSearchMatchIDs = []
            currentSearchMatchIndex = 0
            isSearchFieldFocused = false
        }
    }

    private func stepSearchMatch(delta: Int) {
        let matches = searchMatchIDs
        guard !matches.isEmpty else { return }
        let nextIndex = (currentSearchMatchIndex + delta + matches.count) % matches.count
        currentSearchMatchIndex = nextIndex
        jumpToBlock(matches[nextIndex])
    }

    private func jumpToBlock(_ blockID: String) {
        if displayMode != .chat {
            displayMode = .chat
        }
        autoScrollEnabled = false
        scrollToBlockID = blockID
        scrollToBlockTrigger += 1
    }

    private func refreshClipboardImageAvailability() {
        hasClipboardImage = UIPasteboard.general.hasImages
    }

    private func startAttachmentUpload(_ work: @escaping @MainActor () async -> Void) {
        guard !isUploadingAttachment else { return }
        attachmentUploadTask?.cancel()
        attachmentUploadTask = Task { @MainActor in
            defer { attachmentUploadTask = nil }
            await work()
        }
    }

    private func cancelAttachmentUpload() {
        attachmentUploadTask?.cancel()
        attachmentUploadTask = nil
        isUploadingAttachment = false
    }

    private func uploadPickedPhoto(_ pickerItem: PhotosPickerItem) async {
        guard !isUploadingAttachment else { return }
        guard let target = makeHostTarget() else {
            actionError = AgentComposerMediaError.hostUnavailable.localizedDescription
            AppHaptics.notify(.error)
            return
        }
        isUploadingAttachment = true
        defer { isUploadingAttachment = false }

        do {
            let uploaded = try await AgentComposerMedia.upload(item: pickerItem, target: target)
            guard !Task.isCancelled else { return }
            composerStore.addAttachmentPath(uploaded.remotePath, for: item.id)
            composerFocusTrigger += 1
            actionError = nil
            AppHaptics.notify(.success)
        } catch is CancellationError {
            // User cancelled image upload cleanly.
        } catch {
            guard !Task.isCancelled else { return }
            actionError = error.localizedDescription
            AppHaptics.notify(.error)
        }
    }

    private func uploadClipboardImage() async {
        guard !isUploadingAttachment else { return }
        guard let target = makeHostTarget() else {
            actionError = AgentComposerMediaError.hostUnavailable.localizedDescription
            AppHaptics.notify(.error)
            return
        }
        guard let image = UIPasteboard.general.image else {
            refreshClipboardImageAvailability()
            actionError = AgentComposerMediaError.invalidImage.localizedDescription
            AppHaptics.notify(.error)
            return
        }
        isUploadingAttachment = true
        defer { isUploadingAttachment = false }

        do {
            let uploaded = try await AgentComposerMedia.upload(image: image, target: target)
            guard !Task.isCancelled else { return }
            composerStore.addAttachmentPath(uploaded.remotePath, for: item.id)
            composerFocusTrigger += 1
            actionError = nil
            AppHaptics.notify(.success)
        } catch is CancellationError {
            // User cancelled image upload cleanly.
        } catch {
            guard !Task.isCancelled else { return }
            actionError = error.localizedDescription
            AppHaptics.notify(.error)
        }
    }

    private func dispatchSlashCommand(
        _ commandText: String,
        reinsertQueuedPromptOnFailure: QueuedAgentPrompt? = nil
    ) {
        let trimmed = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending, canDispatchRemote else { return }

        let clearsConversation = AgentSlashCommandCatalog.clearsConversation(for: trimmed)
        if clearsConversation {
            clearSlashCommandState()
        } else {
            let currentBlocks = parsedBlocks
            if !currentBlocks.isEmpty && preservedBlocksSnapshot.isEmpty {
                preservedBlocksSnapshot = currentBlocks
                preservedTranscriptSnapshot = transcript
            }
            pendingSlashCommand = AgentSlashCommandCatalog.commandToken(from: trimmed) ?? trimmed
            pendingSlashClearsConversation = false
            scheduleSnapshotRebuild()
        }

        autoScrollEnabled = true
        lastSentAt = Date()
        Task {
            let succeeded = await sendKeys(text: trimmed, pressEnter: true, allowLiveFastPath: true)
            if !succeeded {
                lastSentAt = nil
                clearSlashCommandState()
                if let queuedPrompt = reinsertQueuedPromptOnFailure {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        composerStore.reinsertPromptAtFront(queuedPrompt, for: item.id)
                    }
                } else {
                    let failed = OptimisticUserMessage(
                        text: trimmed,
                        isDelivered: false,
                        failureMessage: actionError ?? "Delivery failed."
                    )
                    withAnimation(.easeOut(duration: 0.14)) {
                        optimisticMessages.append(failed)
                    }
                }
            }
        }
    }

    private func dismissSlashCommandOverlay() {
        withAnimation(.easeInOut(duration: 0.16)) {
            clearSlashCommandState()
        }
        Task { await sendSpecialKey("Escape", refreshDelay: .milliseconds(350)) }
    }

    private func clearSlashCommandState(rebuildSnapshot: Bool = true) {
        let hadState = !preservedBlocksSnapshot.isEmpty
            || !preservedTranscriptSnapshot.isEmpty
            || pendingSlashCommand != nil
            || pendingSlashClearsConversation
        preservedBlocksSnapshot = []
        preservedTranscriptSnapshot = ""
        pendingSlashCommand = nil
        pendingSlashClearsConversation = false
        if rebuildSnapshot && hadState {
            scheduleSnapshotRebuild()
        }
    }

    @discardableResult
    private func sendKeys(
        text: String,
        pressEnter: Bool,
        allowLiveFastPath: Bool = false,
        optimisticID: UUID? = nil
    ) async -> Bool {
        guard !isSending, !isSessionEnded else { return false }
        isSending = true
        lastSentAt = Date()
        defer { isSending = false }

        if Self.shouldUseLiveBridgeFastPath(
            allowLiveFastPath: allowLiveFastPath,
            hasHost: host != nil,
            liveSessionIsTmuxBacked: connectedLiveSession?.isTmuxBacked,
            selectedPaneID: selectedPaneID
        ), let live = connectedLiveSession {
            let isAlive = await live.session.probe(timeout: .seconds(3))
            guard isAlive else {
                actionError = "Connection to \(item.hostLabel.isEmpty ? "host" : item.hostLabel) was lost."
                AppHaptics.notify(.error)
                return false
            }
            let payload = TMuxSessionHelper.bracketedPastePayload(for: text, submit: pressEnter)
            live.bridge.send(Array(payload))
            actionError = nil
            if let optimisticID {
                markOptimisticMessageDelivered(optimisticID)
            }
            AppHaptics.notify(.success)
            onDidSendAction()
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return true }
            await refreshTranscript()
            return true
        }

        guard let target = makeHostTarget() else {
            actionError = "Host is unavailable."
            AppHaptics.notify(.error)
            return false
        }

        let command = TMuxSessionHelper.sendKeysCommand(
            sessionName: item.sessionName,
            paneID: selectedPaneID,
            text: text,
            pressEnter: pressEnter
        )
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(8))
            guard result.exitCode == 0 else {
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                if TMuxSessionHelper.isSessionAlreadyGoneError(result.stderr) {
                    markSessionEnded()
                }
                actionError = stderr.isEmpty ? "Failed to send command (exit \(result.exitCode))." : stderr
                AppHaptics.notify(.error)
                return false
            }
            actionError = nil
            if let optimisticID {
                markOptimisticMessageDelivered(optimisticID)
            }
            AppHaptics.notify(.success)
            onDidSendAction()
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return true }
            await refreshTranscript()
            return true
        } catch {
            actionError = error.localizedDescription
            AppHaptics.notify(.error)
            return false
        }
    }

    private func interruptActiveTurn() async {
        // Never gate on `isSending` (tapping Stop immediately after sending must work)
        // and never set `lastSentAt = Date()` (which would force `.working` for 4s).
        lastSentAt = nil
        lastTranscriptChangedAt = nil

        if Self.shouldUseLiveBridgeFastPath(
            allowLiveFastPath: true,
            hasHost: host != nil,
            liveSessionIsTmuxBacked: connectedLiveSession?.isTmuxBacked,
            selectedPaneID: selectedPaneID
        ), let live = connectedLiveSession {
            guard await live.session.probe(timeout: .seconds(3)) else {
                actionError = "Connection to \(item.hostLabel.isEmpty ? "host" : item.hostLabel) was lost."
                AppHaptics.notify(.error)
                return
            }
            live.bridge.send([0x1B])
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            live.bridge.send([0x03])
            actionError = nil
            AppHaptics.notify(.success)
            onDidSendAction()
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await refreshTranscript()
            return
        }

        guard let target = makeHostTarget() else {
            actionError = "Host is unavailable."
            AppHaptics.notify(.error)
            return
        }

        do {
            let escCommand = TMuxSessionHelper.sendSpecialKeyCommand(
                sessionName: item.sessionName,
                paneID: selectedPaneID,
                key: "Escape"
            )
            let escResult = try await AgentAuthHelper.exec(escCommand, on: target, timeout: .seconds(8))
            guard escResult.exitCode == 0 else {
                let stderr = escResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                if TMuxSessionHelper.isSessionAlreadyGoneError(escResult.stderr) {
                    markSessionEnded()
                }
                actionError = stderr.isEmpty ? "Failed to interrupt turn (exit \(escResult.exitCode))." : stderr
                AppHaptics.notify(.error)
                return
            }

            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }

            let ctrlCCommand = TMuxSessionHelper.sendSpecialKeyCommand(
                sessionName: item.sessionName,
                paneID: selectedPaneID,
                key: "C-c"
            )
            let ctrlCResult = try await AgentAuthHelper.exec(ctrlCCommand, on: target, timeout: .seconds(8))
            guard ctrlCResult.exitCode == 0 else {
                let stderr = ctrlCResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                actionError = stderr.isEmpty ? "Failed to interrupt turn (exit \(ctrlCResult.exitCode))." : stderr
                AppHaptics.notify(.error)
                return
            }

            actionError = nil
            AppHaptics.notify(.success)
            onDidSendAction()
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await refreshTranscript()
        } catch {
            actionError = error.localizedDescription
            AppHaptics.notify(.error)
        }
    }

    private func sendSpecialKey(
        _ key: String,
        refreshDelay: Duration = .milliseconds(250)
    ) async {
        guard !isSessionEnded else { return }
        let isInterruptOrEscape = (key == "C-c" || key == "Escape")
        if isInterruptOrEscape {
            lastSentAt = nil
            lastTranscriptChangedAt = nil
        } else {
            guard !isSending else { return }
            isSending = true
            lastSentAt = Date()
        }
        defer {
            if !isInterruptOrEscape {
                isSending = false
            }
        }

        if isInterruptOrEscape,
           Self.shouldUseLiveBridgeFastPath(
               allowLiveFastPath: true,
               hasHost: host != nil,
               liveSessionIsTmuxBacked: connectedLiveSession?.isTmuxBacked,
               selectedPaneID: selectedPaneID
           ),
           let live = connectedLiveSession
        {
            guard await live.session.probe(timeout: .seconds(3)) else {
                actionError = "Connection to \(item.hostLabel.isEmpty ? "host" : item.hostLabel) was lost."
                AppHaptics.notify(.error)
                return
            }
            let byte: UInt8 = key == "C-c" ? 0x03 : 0x1B
            live.bridge.send([byte])
            actionError = nil
            AppHaptics.notify(.success)
            onDidSendAction()
            try? await Task.sleep(for: refreshDelay)
            guard !Task.isCancelled else { return }
            await refreshTranscript()
            return
        }

        guard let target = makeHostTarget() else {
            actionError = "Host is unavailable."
            AppHaptics.notify(.error)
            return
        }

        let command = TMuxSessionHelper.sendSpecialKeyCommand(
            sessionName: item.sessionName,
            paneID: selectedPaneID,
            key: key
        )
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(8))
            guard result.exitCode == 0 else {
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                if TMuxSessionHelper.isSessionAlreadyGoneError(result.stderr) {
                    markSessionEnded()
                }
                actionError = stderr.isEmpty ? "Failed to send key (exit \(result.exitCode))." : stderr
                AppHaptics.notify(.error)
                return
            }
            actionError = nil
            AppHaptics.notify(.success)
            onDidSendAction()
            try? await Task.sleep(for: refreshDelay)
            guard !Task.isCancelled else { return }
            await refreshTranscript()
        } catch {
            actionError = error.localizedDescription
            AppHaptics.notify(.error)
        }
    }

    private func sendSpecialKeysSequence(
        _ keys: [String],
        refreshDelay: Duration = .milliseconds(400)
    ) async {
        guard !keys.isEmpty, !isSending, !isSessionEnded else { return }
        isSending = true
        lastSentAt = Date()
        defer { isSending = false }

        guard let target = makeHostTarget() else {
            actionError = "Host is unavailable."
            AppHaptics.notify(.error)
            return
        }

        do {
            for (index, key) in keys.enumerated() {
                let command = TMuxSessionHelper.sendSpecialKeyCommand(
                    sessionName: item.sessionName,
                    paneID: selectedPaneID,
                    key: key
                )
                let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(8))
                guard result.exitCode == 0 else {
                    let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    if TMuxSessionHelper.isSessionAlreadyGoneError(result.stderr) {
                        markSessionEnded()
                    }
                    actionError = stderr.isEmpty ? "Failed to send key (exit \(result.exitCode))." : stderr
                    AppHaptics.notify(.error)
                    return
                }
                if index < keys.count - 1 {
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled else { return }
                }
            }
            actionError = nil
            AppHaptics.notify(.success)
            onDidSendAction()
            try? await Task.sleep(for: refreshDelay)
            guard !Task.isCancelled else { return }
            await refreshTranscript()
        } catch {
            actionError = error.localizedDescription
            AppHaptics.notify(.error)
        }
    }

    private func splitPane(horizontal: Bool) async {
        guard !isSending, !isSessionEnded, let target = makeHostTarget() else { return }
        isSending = true
        defer { isSending = false }

        let command = TMuxSessionHelper.splitPaneCommand(
            sessionName: item.sessionName,
            horizontal: horizontal
        )
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(8))
            guard result.exitCode == 0 else {
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                if TMuxSessionHelper.isSessionAlreadyGoneError(result.stderr) {
                    markSessionEnded()
                }
                actionError = stderr.isEmpty ? "Failed to split pane (exit \(result.exitCode))." : stderr
                AppHaptics.notify(.error)
                return
            }
            actionError = nil
            AppHaptics.notify(.success)
            onDidSendAction()
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await refreshAll(includePanes: true)
        } catch {
            actionError = error.localizedDescription
            AppHaptics.notify(.error)
        }
    }
}

/// Pure, unit-testable primary action mode for `AgentChatComposerSection`.
enum AgentComposerPrimaryAction: Equatable, Sendable {
    /// Agent is actively working and draft is empty -> show vermilion Stop button to interrupt turn.
    case stop
    /// Agent is actively working and user has typed a follow-up -> show compact Queue pill + amber Send.
    case sendWithQueue
    /// Default -> show amber Send button.
    case send

    static func resolve(
        liveStatus: AgentInboxStatus,
        draftPrompt: String,
        hasAttachments: Bool = false
    ) -> Self {
        let hasPayload = hasAttachments || !draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if liveStatus == .working {
            return hasPayload ? .sendWithQueue : .stop
        }
        return .send
    }
}

/// Pure, unit-testable layout metrics condensing `AgentChatComposerSection` in iPhone landscape (`verticalSizeClass == .compact`).
struct AgentComposerCompactMetrics: Equatable, Sendable {
    let maxTextFieldLines: Int
    let textFieldMinHeight: CGFloat
    let textFieldTopPadding: CGFloat
    let textFieldBottomPadding: CGFloat
    let controlButtonSize: CGFloat
    let sendButtonSize: CGFloat
    let actionRowTopPadding: CGFloat
    let actionRowBottomPadding: CGFloat
    let outerTopPadding: CGFloat
    let outerBottomPadding: CGFloat
    let cardCornerRadius: CGFloat

    static func resolve(isCompactVertical: Bool) -> AgentComposerCompactMetrics {
        if isCompactVertical {
            return AgentComposerCompactMetrics(
                maxTextFieldLines: 2,
                textFieldMinHeight: 26,
                textFieldTopPadding: 6,
                textFieldBottomPadding: 2,
                controlButtonSize: 28,
                sendButtonSize: 30,
                actionRowTopPadding: 0,
                actionRowBottomPadding: 5,
                outerTopPadding: 2,
                outerBottomPadding: 4,
                cardCornerRadius: 16
            )
        }
        return AgentComposerCompactMetrics(
            maxTextFieldLines: 6,
            textFieldMinHeight: 40,
            textFieldTopPadding: 12,
            textFieldBottomPadding: 4,
            controlButtonSize: 32,
            sendButtonSize: 34,
            actionRowTopPadding: 2,
            actionRowBottomPadding: 8,
            outerTopPadding: 4,
            outerBottomPadding: 8,
            cardCornerRadius: 20
        )
    }
}

/// Isolated chat composer child view owning `draftPrompt`, focus, slash/file pickers, and voice dictation.
/// Keeping composer state out of `AgentRemoteControlView` guarantees zero parent/transcript re-evaluation on keystrokes.
struct AgentChatComposerSection: View {
    let itemID: String
    let agentName: String
    let theme: TerminalTheme
    let palette: ProDesign.Palette
    let liveStatus: AgentInboxStatus
    let isSending: Bool
    let canDispatchRemote: Bool
    let hasHost: Bool
    let hasClipboardImage: Bool
    let isUploadingAttachment: Bool
    let showArrowKeysPad: Bool
    let isExitedToShell: Bool
    let isSessionEnded: Bool
    let composerStore: AgentComposerStateStore
    let discoveredSkills: [RemoteAgentSkill]
    let discoveredRepoFiles: [String]
    let modelPresets: [AgentModelPreset]
    let currentModelDisplayName: String?
    let focusTrigger: Int
    let draftInjectionRequest: AgentDraftInjectionRequest?
    let onSendPrompt: (String) -> Void
    let onQueuePrompt: (String) -> Void
    let onInterruptTurn: () -> Void
    let onSelectModel: (AgentModelPreset) -> Void
    let onRequestCustomModel: () -> Void
    let onDispatchSlashCommand: (String) -> Void
    let onAttachPhoto: () -> Void
    let onPasteClipboardImage: () -> Void
    let onCancelAttachmentUpload: (() -> Void)?
    let onSendSpecialKey: (String) -> Void
    let onToggleArrowKeysPad: () -> Void
    let onSplitPane: (Bool) -> Void
    let onOpenRawTerminal: () -> Void
    let onRequestKillSession: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var draftPrompt: String
    @State private var composerFieldRevision: Int = 0
    @State private var isSlashPickerPinned: Bool = false
    @State private var voiceDictation = AgentVoiceDictationController()
    @State private var micPulse = false
    @State private var macroStore = AgentPromptMacroStore.shared
    @State private var showingMacroManager = false
    @FocusState private var isPromptFocused: Bool

    init(
        itemID: String,
        agentName: String,
        theme: TerminalTheme,
        palette: ProDesign.Palette,
        liveStatus: AgentInboxStatus,
        isSending: Bool,
        canDispatchRemote: Bool,
        hasHost: Bool,
        hasClipboardImage: Bool,
        isUploadingAttachment: Bool,
        showArrowKeysPad: Bool,
        isExitedToShell: Bool = false,
        isSessionEnded: Bool = false,
        composerStore: AgentComposerStateStore? = nil,
        discoveredSkills: [RemoteAgentSkill],
        discoveredRepoFiles: [String],
        modelPresets: [AgentModelPreset] = [],
        currentModelDisplayName: String? = nil,
        initialDraftPrompt: String = "",
        focusTrigger: Int,
        draftInjectionRequest: AgentDraftInjectionRequest?,
        onSendPrompt: @escaping (String) -> Void,
        onQueuePrompt: @escaping (String) -> Void,
        onInterruptTurn: @escaping () -> Void = {},
        onSelectModel: @escaping (AgentModelPreset) -> Void = { _ in },
        onRequestCustomModel: @escaping () -> Void = {},
        onDispatchSlashCommand: @escaping (String) -> Void,
        onAttachPhoto: @escaping () -> Void,
        onPasteClipboardImage: @escaping () -> Void,
        onCancelAttachmentUpload: (() -> Void)? = nil,
        onSendSpecialKey: @escaping (String) -> Void,
        onToggleArrowKeysPad: @escaping () -> Void,
        onSplitPane: @escaping (Bool) -> Void,
        onOpenRawTerminal: @escaping () -> Void,
        onRequestKillSession: @escaping () -> Void
    ) {
        let resolvedStore = composerStore ?? .shared
        self.itemID = itemID
        self.agentName = agentName
        self.theme = theme
        self.palette = palette
        self.liveStatus = liveStatus
        self.isSending = isSending
        self.canDispatchRemote = canDispatchRemote
        self.hasHost = hasHost
        self.hasClipboardImage = hasClipboardImage
        self.isUploadingAttachment = isUploadingAttachment
        self.showArrowKeysPad = showArrowKeysPad
        self.isExitedToShell = isExitedToShell
        self.isSessionEnded = isSessionEnded
        self.composerStore = resolvedStore
        self.discoveredSkills = discoveredSkills
        self.discoveredRepoFiles = discoveredRepoFiles
        self.modelPresets = modelPresets
        self.currentModelDisplayName = currentModelDisplayName
        self.focusTrigger = focusTrigger
        self.draftInjectionRequest = draftInjectionRequest
        self.onSendPrompt = onSendPrompt
        self.onQueuePrompt = onQueuePrompt
        self.onInterruptTurn = onInterruptTurn
        self.onSelectModel = onSelectModel
        self.onRequestCustomModel = onRequestCustomModel
        self.onDispatchSlashCommand = onDispatchSlashCommand
        self.onAttachPhoto = onAttachPhoto
        self.onPasteClipboardImage = onPasteClipboardImage
        self.onCancelAttachmentUpload = onCancelAttachmentUpload
        self.onSendSpecialKey = onSendSpecialKey
        self.onToggleArrowKeysPad = onToggleArrowKeysPad
        self.onSplitPane = onSplitPane
        self.onOpenRawTerminal = onOpenRawTerminal
        self.onRequestKillSession = onRequestKillSession
        let hydratedDraft = !initialDraftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? initialDraftPrompt
            : resolvedStore.draftPrompt(for: itemID)
        _draftPrompt = State(initialValue: hydratedDraft)
    }

    private var isCompactVertical: Bool {
        verticalSizeClass == .compact
    }

    private var compactMetrics: AgentComposerCompactMetrics {
        AgentComposerCompactMetrics.resolve(isCompactVertical: isCompactVertical)
    }

    private var attachmentPaths: [String] {
        composerStore.attachmentPaths(for: itemID)
    }

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var surfaceBase: Color {
        palette.isDark ? p3.smokedCarbon : theme.backgroundColor
    }

    private var composerCardFill: Color {
        palette.isDark ? p3.machinedGraphite : palette.inputFill
    }

    enum ReturnKeyRoute: Equatable, Sendable {
        case send
        case queue
        case ignore
    }

    static func resolveReturnKeyRoute(
        primaryActionMode: AgentComposerPrimaryAction,
        isBareReturn: Bool,
        canSend: Bool,
        canQueue: Bool
    ) -> ReturnKeyRoute {
        if isBareReturn && primaryActionMode == .sendWithQueue {
            return canQueue ? .queue : .ignore
        }
        if canSend {
            return .send
        }
        if primaryActionMode == .sendWithQueue && canQueue {
            return .queue
        }
        return .ignore
    }

    static func canSendDraft(
        draftPrompt: String,
        attachmentCount: Int = 0,
        isSending: Bool,
        isUploadingAttachment: Bool,
        isSessionEnded: Bool = false,
        canDispatchRemote: Bool
    ) -> Bool {
        let hasPayload = attachmentCount > 0 || !draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !isSending && !isUploadingAttachment && !isSessionEnded && canDispatchRemote && hasPayload
    }

    private var primaryActionMode: AgentComposerPrimaryAction {
        AgentComposerPrimaryAction.resolve(
            liveStatus: liveStatus,
            draftPrompt: draftPrompt,
            hasAttachments: !attachmentPaths.isEmpty
        )
    }

    private var canSendDraftPrompt: Bool {
        Self.canSendDraft(
            draftPrompt: draftPrompt,
            attachmentCount: attachmentPaths.count,
            isSending: isSending,
            isUploadingAttachment: isUploadingAttachment,
            isSessionEnded: isSessionEnded,
            canDispatchRemote: canDispatchRemote
        )
    }

    private var canQueuePrompt: Bool {
        let hasPayload = !attachmentPaths.isEmpty || !draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !isUploadingAttachment && !isSessionEnded && canDispatchRemote && hasPayload
    }

    private var matchingSlashCommands: [AgentSlashCommand] {
        guard !isExitedToShell, !isSessionEnded else { return [] }
        let matched = AgentSlashCommandCatalog.matching(query: draftPrompt)
        if !matched.isEmpty {
            return matched
        }
        if isSlashPickerPinned && !draftPrompt.trimmingCharacters(in: .whitespaces).hasPrefix("/") {
            return AgentSlashCommandCatalog.all
        }
        return []
    }

    private var matchingRemoteSkills: [RemoteAgentSkill] {
        guard !isExitedToShell, !isSessionEnded else { return [] }
        let matched = AgentSkillDiscovery.matching(skills: discoveredSkills, query: draftPrompt)
        if !matched.isEmpty {
            return matched
        }
        if isSlashPickerPinned && !draftPrompt.trimmingCharacters(in: .whitespaces).hasPrefix("/") {
            return discoveredSkills
        }
        return []
    }

    private var matchingMacros: [AgentPromptMacro] {
        guard !isExitedToShell, !isSessionEnded else { return [] }
        let trimmed = draftPrompt.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("/") {
            return macroStore.matching(query: trimmed)
        }
        if isSlashPickerPinned {
            return macroStore.allMacros
        }
        return []
    }

    private var isShowingSlashPicker: Bool {
        !matchingSlashCommands.isEmpty || !matchingRemoteSkills.isEmpty || !matchingMacros.isEmpty
    }

    private var activeFileMentionQuery: String? {
        guard !isSessionEnded else { return nil }
        return AgentFileMentionHelper.activeMentionQuery(in: draftPrompt)
    }

    private var matchingRepoFiles: [String] {
        guard let query = activeFileMentionQuery else { return [] }
        return AgentFileMentionHelper.matchingFiles(in: discoveredRepoFiles, query: query, limit: 12)
    }

    private var isShowingFileMentionPicker: Bool {
        !isShowingSlashPicker && activeFileMentionQuery != nil && !discoveredRepoFiles.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            if isShowingSlashPicker {
                AgentSlashCommandPickerStrip(
                    commands: matchingSlashCommands,
                    skills: matchingRemoteSkills,
                    macros: matchingMacros,
                    palette: palette,
                    onSelect: { cmd in
                        voiceDictation.stopRecording()
                        resetComposerDraft(preserveFocus: true)
                        onDispatchSlashCommand(cmd.command)
                    },
                    onSelectSkill: { skill in
                        withAnimation(.easeInOut(duration: 0.16)) {
                            draftPrompt = "\(skill.slashTrigger) "
                            isSlashPickerPinned = false
                        }
                        isPromptFocused = true
                    },
                    onSelectMacro: { macro in
                        withAnimation(.easeInOut(duration: 0.16)) {
                            draftPrompt = macro.prompt
                            isSlashPickerPinned = false
                        }
                        isPromptFocused = true
                    },
                    onManageMacros: {
                        isSlashPickerPinned = false
                        showingMacroManager = true
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if isShowingFileMentionPicker, let mentionQuery = activeFileMentionQuery {
                AgentFileMentionPickerStrip(
                    query: mentionQuery,
                    files: matchingRepoFiles,
                    palette: palette,
                    onSelect: { filePath in
                        withAnimation(.easeInOut(duration: 0.14)) {
                            draftPrompt = AgentFileMentionHelper.applyingMention(filePath, to: draftPrompt)
                        }
                        isPromptFocused = true
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            promptBar
        }
        .onAppear {
            if !draftPrompt.isEmpty {
                composerStore.setDraftPrompt(draftPrompt, for: itemID)
            } else {
                let stored = composerStore.draftPrompt(for: itemID)
                if !stored.isEmpty {
                    draftPrompt = stored
                }
            }
        }
        .onChange(of: itemID) { _, newItemID in
            voiceDictation.stopRecording()
            isSlashPickerPinned = false
            draftPrompt = composerStore.draftPrompt(for: newItemID)
        }
        .onChange(of: draftPrompt) { _, newDraft in
            composerStore.setDraftPrompt(newDraft, for: itemID)
            voiceDictation.syncExternalDraftChange(newDraft)
        }
        .onChange(of: focusTrigger) { _, _ in
            isPromptFocused = true
        }
        .onChange(of: draftInjectionRequest) { _, request in
            guard let request else { return }
            switch request.mode {
            case .replace, .restoreFailedPrompt:
                draftPrompt = request.text
            case .appendRemotePath:
                composerStore.addAttachmentPath(request.text, for: itemID)
            }
            isSlashPickerPinned = false
            isPromptFocused = true
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active && voiceDictation.isRecording {
                voiceDictation.stopRecording()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .termInsertAgentDraftPrompt)) { notification in
            guard let targetID = notification.userInfo?["itemID"] as? String,
                  targetID == itemID,
                  let prompt = notification.userInfo?["prompt"] as? String else {
                return
            }
            draftPrompt = prompt
            isSlashPickerPinned = false
            isPromptFocused = true
        }
        .sheet(isPresented: $showingMacroManager) {
            AgentPromptMacroManagerSheet(theme: theme) { macro in
                withAnimation(.easeInOut(duration: 0.16)) {
                    draftPrompt = macro.prompt
                    isSlashPickerPinned = false
                }
                isPromptFocused = true
            }
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(palette.accent)
        }
        .onDisappear {
            voiceDictation.stopRecording()
        }
    }

    private var cardBorderColor: Color {
        if voiceDictation.isRecording {
            return p3.avionicsVermilion.opacity(0.85)
        }
        if isPromptFocused {
            return palette.proBrandAmber.opacity(0.75)
        }
        return p3.graphiteEdge
    }

    private var cardGlowColor: Color {
        if voiceDictation.isRecording {
            return p3.avionicsVermilion.opacity(palette.isDark ? 0.24 : 0.16)
        }
        if isPromptFocused {
            return palette.proBrandAmber.opacity(palette.isDark ? 0.18 : 0.12)
        }
        return Color.black.opacity(palette.isDark ? 0.26 : 0.06)
    }

    private var attachmentChipsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachmentPaths, id: \.self) { path in
                    HStack(spacing: 5) {
                        Image(systemName: "photo.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(p3.schematicBlue)
                        Text(AgentComposerStateStore.displayAttachmentName(for: path))
                            .font(.system(.caption2, design: .monospaced).weight(.medium))
                            .foregroundStyle(p3.warmIvory)
                            .lineLimit(1)
                        Button {
                            AppHaptics.impact(.light)
                            withAnimation(.easeInOut(duration: 0.14)) {
                                composerStore.removeAttachmentPath(path, for: itemID)
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(p3.mutedSlate)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove attachment \(AgentComposerStateStore.displayAttachmentName(for: path))")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(p3.recessedWell, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(p3.schematicBlue.opacity(0.35), lineWidth: 0.75)
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, isCompactVertical ? 5 : 8)
            .padding(.bottom, 2)
        }
    }

    private var promptBar: some View {
        let metrics = compactMetrics
        let cardShape = RoundedRectangle(cornerRadius: metrics.cardCornerRadius, style: .continuous)
        let placeholder = isSessionEnded
            ? "Session ended — relaunch to continue"
            : AgentSessionLifecycleDetector.composerPlaceholder(isExitedToShell: isExitedToShell)

        return VStack(spacing: 0) {
            if isUploadingAttachment || voiceDictation.isRecording || voiceDictation.errorMessage != nil {
                composerStatusStrip
            }

            VStack(alignment: .leading, spacing: 0) {
                if !attachmentPaths.isEmpty {
                    attachmentChipsStrip
                }

                // Row 1: Full 100% width input area
                TextField(placeholder, text: $draftPrompt, axis: .vertical)
                    .id(composerFieldRevision)
                    .font(.subheadline)
                    .lineLimit(1...metrics.maxTextFieldLines)
                    .frame(maxWidth: .infinity, minHeight: metrics.textFieldMinHeight, alignment: .topLeading)
                    .textInputAutocapitalization(isExitedToShell ? .never : .sentences)
                    .autocorrectionDisabled(isExitedToShell)
                    .disabled(isSessionEnded)
                    .submitLabel(.send)
                    .focused($isPromptFocused)
                    .onSubmit {
                        switch Self.resolveReturnKeyRoute(
                            primaryActionMode: primaryActionMode,
                            isBareReturn: true,
                            canSend: canSendDraftPrompt,
                            canQueue: canQueuePrompt
                        ) {
                        case .send:
                            handleSendDraftPrompt()
                        case .queue:
                            handleQueueDraftPrompt()
                        case .ignore:
                            break
                        }
                    }
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                            return .ignored
                        }
                        guard press.modifiers.isEmpty || press.modifiers == [.command] else {
                            return .ignored
                        }
                        switch Self.resolveReturnKeyRoute(
                            primaryActionMode: primaryActionMode,
                            isBareReturn: press.modifiers.isEmpty,
                            canSend: canSendDraftPrompt,
                            canQueue: canQueuePrompt
                        ) {
                        case .send:
                            handleSendDraftPrompt()
                            return .handled
                        case .queue:
                            handleQueueDraftPrompt()
                            return .handled
                        case .ignore:
                            return .ignored
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, metrics.textFieldTopPadding)
                    .padding(.bottom, metrics.textFieldBottomPadding)

                // Row 2: Clean bottom action bar inside the same card
                HStack(spacing: 6) {
                    composerActionsMenu

                    if horizontalSizeClass != .compact && !isExitedToShell {
                        slashCommandButton
                    }

                    if !modelPresets.isEmpty && !isExitedToShell {
                        composerModelPickerPill
                    }

                    Spacer(minLength: 4)

                    voiceDictationButton

                    primaryActionCluster
                }
                .padding(.horizontal, 10)
                .padding(.bottom, metrics.actionRowBottomPadding)
                .padding(.top, metrics.actionRowTopPadding)
            }
            .background(composerCardFill, in: cardShape)
            .overlay(
                cardShape
                    .strokeBorder(cardBorderColor, lineWidth: 1)
            )
            .shadow(
                color: cardGlowColor,
                radius: (isPromptFocused || voiceDictation.isRecording) ? 9 : 6,
                x: 0,
                y: 2
            )
            .padding(.horizontal, 10)
            .padding(.top, metrics.outerTopPadding)
            .padding(.bottom, metrics.outerBottomPadding)
        }
        .background(surfaceBase)
    }

    private var slashCommandButton: some View {
        let btnSize = compactMetrics.controlButtonSize
        return Button {
            AppHaptics.impact(.light)
            toggleSlashCommandPicker()
        } label: {
            Text("/")
                .font(.system(.subheadline, design: .monospaced).weight(.bold))
                .foregroundStyle(isShowingSlashPicker ? p3.p3Phosphor : p3.warmIvory.opacity(0.8))
                .frame(width: btnSize, height: btnSize)
                .background(
                    isShowingSlashPicker
                        ? palette.pillFill(for: p3.p3Phosphor)
                        : (palette.isDark ? Color.white.opacity(0.05) : palette.cardFill),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            isShowingSlashPicker ? p3.p3Phosphor.opacity(0.55) : p3.hairlineBorder,
                            lineWidth: 0.75
                        )
                )
        }
        .buttonStyle(.plain)
        .disabled(isSending || !canDispatchRemote)
        .accessibilityLabel("Slash commands")
    }

    private var composerModelPickerPill: some View {
        let activeTint = currentModelDisplayName != nil ? p3.p3Phosphor : p3.schematicBlue
        let pillHeight = compactMetrics.controlButtonSize
        return Menu {
            ForEach(modelPresets) { preset in
                Button {
                    AppHaptics.impact(.light)
                    onSelectModel(preset)
                } label: {
                    VStack(alignment: .leading) {
                        Text(preset.displayName)
                        Text(preset.subtitle)
                    }
                }
            }

            Divider()

            Button {
                AppHaptics.impact(.light)
                onRequestCustomModel()
            } label: {
                Label("Custom Model…", systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 4) {
                Text("✦")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(activeTint)
                Text(currentModelDisplayName ?? "Model")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(p3.warmIvory.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .scaleEffect(0.8)
                    .foregroundStyle(p3.mutedSlate)
            }
            .padding(.horizontal, 9)
            .frame(height: pillHeight)
            .background(
                palette.isDark ? Color.white.opacity(0.05) : palette.cardFill,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        currentModelDisplayName != nil ? activeTint.opacity(0.38) : p3.hairlineBorder,
                        lineWidth: 0.75
                    )
            )
        }
        .disabled(isSending || !canDispatchRemote)
        .opacity((isSending || !canDispatchRemote) ? 0.5 : 1)
        .accessibilityLabel("Switch model, current \(currentModelDisplayName ?? "default")")
    }

    @ViewBuilder
    private var primaryActionCluster: some View {
        let sendSize = compactMetrics.sendButtonSize
        let pillHeight = compactMetrics.controlButtonSize
        switch primaryActionMode {
        case .stop:
            Button {
                AppHaptics.impact(.medium)
                onInterruptTurn()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: sendSize, height: sendSize)
                    .background(
                        p3.avionicsVermilion,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canDispatchRemote)
            .opacity(canDispatchRemote ? 1 : 0.55)
            .accessibilityLabel("Stop active turn")

        case .sendWithQueue:
            HStack(spacing: 6) {
                Button {
                    handleQueueDraftPrompt()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.caption2.weight(.semibold))
                        Text("Queue")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(canQueuePrompt ? p3.p3Phosphor : .secondary)
                    .padding(.horizontal, 9)
                    .frame(height: pillHeight)
                    .background(
                        canQueuePrompt ? p3.p3Phosphor.opacity(0.14) : palette.cardFill,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                canQueuePrompt ? p3.p3Phosphor.opacity(0.55) : p3.hairlineBorder,
                                lineWidth: 0.75
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canQueuePrompt)
                .accessibilityLabel("Queue follow-up message for when \(agentName) is ready")

                sendDraftButton
            }

        case .send:
            sendDraftButton
        }
    }

    private var sendDraftButton: some View {
        let isActiveSend = canSendDraftPrompt
        let sendSize = compactMetrics.sendButtonSize
        return Button {
            handleSendDraftPrompt()
        } label: {
            Group {
                if isSending {
                    ProgressView()
                        .controlSize(.small)
                        .tint(palette.proBrandAmberButtonInk)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.subheadline.weight(.bold))
                }
            }
            .foregroundStyle(isActiveSend ? palette.proBrandAmberButtonInk : p3.mutedSlate)
            .frame(width: sendSize, height: sendSize)
            .background(
                isActiveSend
                    ? p3.p3Phosphor
                    : (palette.isDark ? Color.white.opacity(0.06) : palette.cardFill),
                in: Circle()
            )
            .overlay(
                Circle()
                    .strokeBorder(
                        isActiveSend ? p3.p3Phosphor : p3.hairlineBorder,
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(!isActiveSend)
        .accessibilityLabel("Send message to \(agentName)")
    }

    private var composerStatusStrip: some View {
        HStack(spacing: 8) {
            if isUploadingAttachment {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Uploading image to host…")
                        .font(.system(.caption2, design: .monospaced).weight(.medium))
                        .foregroundStyle(p3.p3Phosphor)
                    if let onCancelAttachmentUpload {
                        Button {
                            AppHaptics.impact(.light)
                            onCancelAttachmentUpload()
                        } label: {
                            Text("Cancel")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(p3.mutedSlate)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(palette.cardFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cancel image upload")
                    }
                }
            }

            if voiceDictation.isRecording {
                HStack(spacing: 6) {
                    Circle()
                        .fill(p3.avionicsVermilion)
                        .frame(width: 7, height: 7)
                        .scaleEffect(micPulse ? 1.25 : 0.85)
                        .opacity(micPulse ? 1.0 : 0.55)
                    Text("Listening…")
                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                        .foregroundStyle(p3.avionicsVermilion)
                }
            }

            if let errorMsg = voiceDictation.errorMessage, !voiceDictation.isRecording {
                HStack(spacing: 6) {
                    Image(systemName: "mic.slash")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(p3.avionicsVermilion)
                    Text(errorMsg)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if voiceDictation.isPermissionDenied {
                        Button {
                            AppHaptics.impact(.light)
                            voiceDictation.openSystemSettings()
                        } label: {
                            Text("Open Settings")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .foregroundStyle(palette.proBrandAmberButtonInk)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(p3.p3Phosphor, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel("Open Settings to enable microphone and speech permissions")
                    }
                    Button {
                        voiceDictation.clearError()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss dictation error")
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, isCompactVertical ? 3 : 6)
        .padding(.bottom, 2)
    }

    private var voiceDictationButton: some View {
        let isRecording = voiceDictation.isRecording
        let btnSize = compactMetrics.controlButtonSize
        return Button {
            AppHaptics.impact(isRecording ? .light : .medium)
            Task {
                await voiceDictation.toggleRecording(existingText: draftPrompt) { updated in
                    draftPrompt = updated
                }
            }
        } label: {
            ZStack {
                if isRecording {
                    Circle()
                        .fill(p3.avionicsVermilion.opacity(0.22))
                        .frame(width: btnSize, height: btnSize)
                        .scaleEffect(micPulse ? 1.18 : 0.94)
                }

                Image(systemName: isRecording ? "mic.fill" : "mic")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isRecording ? p3.avionicsVermilion : p3.warmIvory.opacity(0.75))
                    .frame(width: btnSize, height: btnSize)
                    .contentShape(Circle())
            }
            .frame(width: btnSize, height: btnSize)
        }
        .buttonStyle(.plain)
        .disabled(isSending || isSessionEnded || voiceDictation.isRequestingPermission)
        .accessibilityLabel(isRecording ? "Stop voice dictation" : "Dictate prompt with voice")
        .onChange(of: voiceDictation.isRecording) { _, recording in
            if recording {
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                    micPulse = true
                }
            } else {
                withAnimation(.easeOut(duration: 0.15)) {
                    micPulse = false
                }
            }
        }
    }

    private var composerActionsMenu: some View {
        Menu {
            Button {
                AppHaptics.impact(.light)
                onAttachPhoto()
            } label: {
                Label("Attach Photo…", systemImage: "photo.on.rectangle.angled")
            }
            .disabled(isUploadingAttachment || isSending || !hasHost)

            if hasClipboardImage && hasHost {
                Button {
                    AppHaptics.impact(.light)
                    onPasteClipboardImage()
                } label: {
                    Label("Paste Image from Clipboard", systemImage: "doc.on.clipboard")
                }
                .disabled(isUploadingAttachment || isSending)
            }

            Divider()

            Button {
                AppHaptics.impact(.light)
                toggleSlashCommandPicker()
            } label: {
                Label("Slash Commands", systemImage: "command")
            }
            .disabled(isSending || !canDispatchRemote)

            Button {
                AppHaptics.impact(.light)
                isSlashPickerPinned = false
                showingMacroManager = true
            } label: {
                Label("Prompt Macros…", systemImage: "text.badge.star")
            }

            Divider()

            Button {
                AppHaptics.impact(.medium)
                onSendSpecialKey("C-c")
            } label: {
                Label("Interrupt (Ctrl+C)", systemImage: "stop.circle")
            }
            .disabled(!canDispatchRemote)

            Button {
                AppHaptics.impact(.light)
                onSendSpecialKey("Escape")
            } label: {
                Label("Escape", systemImage: "escape")
            }
            .disabled(!canDispatchRemote)

            Button {
                AppHaptics.impact(.light)
                onToggleArrowKeysPad()
            } label: {
                Label(
                    showArrowKeysPad ? "Hide Arrow Keys Pad" : "Arrow Keys Pad",
                    systemImage: "dpad"
                )
            }

            Button {
                AppHaptics.impact(.light)
                onSendSpecialKey("BTab")
            } label: {
                Label("Shift+Tab", systemImage: "arrow.left.to.line")
            }
            .disabled(isSending || !canDispatchRemote)

            Button {
                AppHaptics.impact(.light)
                voiceDictation.stopRecording()
                resetComposerDraft(preserveFocus: true)
                onDispatchSlashCommand("/compact")
            } label: {
                Label("Send /compact", systemImage: "arrow.down.right.and.arrow.up.left")
            }
            .disabled(isSending || !canDispatchRemote)

            if hasHost {
                Divider()

                Button {
                    AppHaptics.impact(.light)
                    onSplitPane(true)
                } label: {
                    Label("Split Pane Right", systemImage: "rectangle.split.2x1")
                }
                .disabled(isSending)

                Button {
                    AppHaptics.impact(.light)
                    onSplitPane(false)
                } label: {
                    Label("Split Pane Down", systemImage: "rectangle.split.1x2")
                }
                .disabled(isSending)
            }

            Divider()

            Button {
                AppHaptics.impact(.light)
                onOpenRawTerminal()
            } label: {
                Label("Open Raw Terminal", systemImage: "terminal")
            }

            Button(role: .destructive) {
                onRequestKillSession()
            } label: {
                Label("Kill Session", systemImage: "xmark.octagon")
            }
            .disabled(isSending)
        } label: {
            let btnSize = compactMetrics.controlButtonSize
            Image(systemName: "plus")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(showArrowKeysPad ? palette.proBrandAmber : p3.warmIvory.opacity(0.85))
                .frame(width: btnSize, height: btnSize)
                .background(
                    showArrowKeysPad
                        ? palette.pillFill(for: palette.proBrandAmber)
                        : (palette.isDark ? Color.white.opacity(0.05) : palette.cardFill),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            showArrowKeysPad ? palette.proBrandAmber.opacity(0.6) : p3.hairlineBorder,
                            lineWidth: 0.75
                        )
                )
        }
        .accessibilityLabel("Composer and session actions")
    }

    private func resetComposerDraft(preserveFocus: Bool) {
        let wasFocused = isPromptFocused
        draftPrompt = ""
        composerStore.setDraftPrompt("", for: itemID)
        composerStore.clearAttachments(for: itemID)
        isSlashPickerPinned = false
        #if !targetEnvironment(macCatalyst)
        composerFieldRevision &+= 1
        #endif
        if preserveFocus && wasFocused {
            DispatchQueue.main.async {
                isPromptFocused = true
            }
        }
    }

    private func toggleSlashCommandPicker() {
        let trimmed = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        withAnimation(.easeInOut(duration: 0.16)) {
            if trimmed.isEmpty {
                draftPrompt = "/"
                isSlashPickerPinned = false
                isPromptFocused = true
            } else if trimmed == "/" {
                resetComposerDraft(preserveFocus: true)
            } else {
                isSlashPickerPinned.toggle()
            }
        }
    }

    private func handleSendDraftPrompt() {
        voiceDictation.stopRecording()
        guard canSendDraftPrompt else { return }
        let outgoing = AgentComposerStateStore.composeOutgoingPrompt(
            draftPrompt: draftPrompt,
            attachmentPaths: attachmentPaths
        )
        guard !outgoing.isEmpty else { return }
        resetComposerDraft(preserveFocus: true)
        onSendPrompt(outgoing)
    }

    private func handleQueueDraftPrompt() {
        voiceDictation.stopRecording()
        guard canQueuePrompt else { return }
        let outgoing = AgentComposerStateStore.composeOutgoingPrompt(
            draftPrompt: draftPrompt,
            attachmentPaths: attachmentPaths
        )
        guard !outgoing.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.16)) {
            resetComposerDraft(preserveFocus: true)
        }
        onQueuePrompt(outgoing)
    }
}
