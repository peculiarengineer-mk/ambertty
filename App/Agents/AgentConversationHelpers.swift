import Foundation
import Store

/// Adaptive polling cadence for `AgentRemoteControlView` so active generation and post-send
/// responses stream at 500ms while idle/blocked/done sessions conserve SSH bandwidth.
enum AgentPollCadence {
    /// Returns `true` only when the app is active, unlocked, backed by a host, and the session is still alive.
    static func shouldPoll(
        scenePhaseIsActive: Bool,
        isAppLocked: Bool,
        hasHost: Bool,
        isSessionEnded: Bool = false
    ) -> Bool {
        scenePhaseIsActive && !isAppLocked && hasHost && !isSessionEnded
    }

    /// Returns the poll sleep interval in milliseconds.
    ///
    /// - `500ms` when `status == .working` OR `secondsSinceLastSend` is non-nil and `< 8.0`.
    /// - `2500ms` when `status == .blocked` or `.done`.
    /// - `3500ms` when `status == .idle`.
    static func intervalMilliseconds(
        status: AgentInboxStatus,
        secondsSinceLastSend: TimeInterval?
    ) -> Int {
        if status == .working {
            return 500
        }
        if let secondsSinceLastSend, secondsSinceLastSend < 8.0 {
            return 500
        }
        switch status {
        case .working:
            return 500
        case .blocked, .done:
            return 2500
        case .idle:
            return 3500
        }
    }
}

/// An optimistically rendered user message shown immediately on send before `tmux` echoes it back.
struct OptimisticUserMessage: Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    var sentAt: Date
    var isDelivered: Bool
    var isConfirmed: Bool
    var failureMessage: String?

    var isFailed: Bool {
        failureMessage != nil
    }

    init(
        id: UUID = UUID(),
        text: String,
        sentAt: Date = Date(),
        isDelivered: Bool = false,
        isConfirmed: Bool = false,
        failureMessage: String? = nil
    ) {
        self.id = id
        self.text = text
        self.sentAt = sentAt
        self.isDelivered = isDelivered
        self.isConfirmed = isConfirmed
        self.failureMessage = failureMessage
    }
}

/// Reconciles optimistic user bubbles against parsed transcript blocks and raw pane output
/// so bubbles disappear seamlessly as soon as `tmux` echoes them or after a safety timeout.
enum AgentOptimisticReconciler {
    private static let expirationSeconds: TimeInterval = 8.0
    private static let transcriptTailLength = 2_000
    private static let wrappedPrefixLength = 28

    /// Returns only the pending optimistic messages that have not yet appeared in the last 3
    /// `.userMessage` blocks or in the tail of `rawTranscript` (normalized substring or wrapped
    /// 28-char prefix match) and are not older than 8 seconds.
    ///
    /// Failed messages (`isFailed == true`) are NEVER expired or silently dropped until explicitly
    /// retried, restored to the composer, or dismissed by the user.
    static func unconfirmedMessages(
        _ pending: [OptimisticUserMessage],
        blocks: [AgentChatBlock],
        rawTranscript: String,
        now: Date = Date()
    ) -> [OptimisticUserMessage] {
        guard !pending.isEmpty else { return [] }

        let recentUserTexts: [String] = blocks
            .compactMap { block -> String? in
                if case .userMessage(_, let text) = block {
                    return normalizedForMatching(text)
                }
                return nil
            }
            .suffix(3)

        let transcriptTailNormalized = normalizedForMatching(
            String(rawTranscript.suffix(transcriptTailLength))
        )

        return pending.filter { message in
            guard !message.isConfirmed else { return false }

            if message.isFailed {
                return true
            }

            let normalizedMessage = normalizedForMatching(message.text)
            guard !normalizedMessage.isEmpty else { return false }

            if now.timeIntervalSince(message.sentAt) > expirationSeconds {
                return false
            }

            let prefixNeedle: String? = normalizedMessage.count >= wrappedPrefixLength
                ? String(normalizedMessage.prefix(wrappedPrefixLength))
                : nil

            func matches(_ haystack: String) -> Bool {
                guard !haystack.isEmpty else { return false }
                if haystack.contains(normalizedMessage) {
                    return true
                }
                if let prefixNeedle, haystack.contains(prefixNeedle) {
                    return true
                }
                return false
            }

            if recentUserTexts.contains(where: matches) {
                return false
            }

            if matches(transcriptTailNormalized) {
                return false
            }

            return true
        }
    }

    /// Normalizes whitespace, curly/smart quotes, dashes, and casing so wrapped or
    /// punctuation-normalized `tmux` echoes reliably match optimistic messages.
    static func normalizedForMatching(_ text: String) -> String {
        let foldedPunctuation = text
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .replacingOccurrences(of: "\u{2014}", with: "-")

        return foldedPunctuation
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }
}

/// A follow-up prompt queued by the user while the agent is actively working.
struct QueuedAgentPrompt: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let text: String
    let queuedAt: Date

    init(
        id: UUID = UUID(),
        text: String,
        queuedAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.queuedAt = queuedAt
    }
}

/// Pure policy determining when queued follow-up prompts should auto-dispatch.
enum AgentQueuePolicy {
    /// Returns `true` when at least one prompt is queued, no send is currently in flight,
    /// and the agent just transitioned from `.working` to `.done` or `.idle`.
    static func shouldAutoDispatch(
        previousStatus: AgentInboxStatus,
        newStatus: AgentInboxStatus,
        queueCount: Int,
        isSending: Bool
    ) -> Bool {
        queueCount > 0
            && !isSending
            && previousStatus == .working
            && (newStatus == .done || newStatus == .idle)
    }

    /// Re-inserts a queued prompt at index `0` when its delivery attempt fails so queued work is never lost.
    static func reinsertFailedPrompt(
        _ prompt: QueuedAgentPrompt,
        into queue: inout [QueuedAgentPrompt]
    ) {
        queue.removeAll { $0.id == prompt.id }
        queue.insert(prompt, at: 0)
    }
}

/// Pure search and prompt-outline helpers for `AgentRemoteControlView`.
enum AgentChatSearchHelper {
    private static let previewMaxLength = 64

    /// Returns the IDs of all `AgentChatBlock`s whose textual content matches `query`
    /// (case-insensitive substring match), preserving block order.
    static func matchingBlockIDs(in blocks: [AgentChatBlock], query: String) -> [String] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }
        let loweredQuery = trimmedQuery.lowercased()

        return blocks.compactMap { block -> String? in
            switch block {
            case .userMessage(let id, let text):
                return text.lowercased().contains(loweredQuery) ? id : nil
            case .assistantMessage(let id, let text):
                return text.lowercased().contains(loweredQuery) ? id : nil
            case .thinking(let id, let summary, let text):
                return (summary.lowercased().contains(loweredQuery)
                    || text.lowercased().contains(loweredQuery)) ? id : nil
            case .toolActivity(let id, let summary, let entries):
                if summary.lowercased().contains(loweredQuery) {
                    return id
                }
                return entries.contains(where: { $0.lowercased().contains(loweredQuery) }) ? id : nil
            case .artifactHint(let id, _, let title, let subtitle):
                return (title.lowercased().contains(loweredQuery)
                    || subtitle.lowercased().contains(loweredQuery)) ? id : nil
            }
        }
    }

    /// Returns a 1-based numbered outline of all `.userMessage` blocks with concise 1-line previews.
    static func userPromptOutline(
        from blocks: [AgentChatBlock]
    ) -> [(id: String, index: Int, preview: String)] {
        var result: [(id: String, index: Int, preview: String)] = []
        var turnIndex = 0

        for block in blocks {
            guard case .userMessage(let id, let text) = block else { continue }
            turnIndex += 1
            result.append((id: id, index: turnIndex, preview: singleLinePreview(from: text)))
        }

        return result
    }

    private static func singleLinePreview(from text: String) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard collapsed.count > previewMaxLength else {
            return collapsed
        }

        let cutoff = collapsed.index(collapsed.startIndex, offsetBy: previewMaxLength - 1)
        let prefix = collapsed[..<cutoff].trimmingCharacters(in: .whitespaces)
        return "\(prefix)…"
    }
}

/// A single non-prose activity step inside a grouped activity disclosure row.
enum AgentActivityStep: Identifiable, Equatable, Sendable {
    case thinking(id: String, summary: String, text: String)
    case toolActivity(id: String, summary: String, entries: [String])

    var id: String {
        switch self {
        case .thinking(let id, _, _),
             .toolActivity(let id, _, _):
            return id
        }
    }
}

/// Display-level stream item that groups consecutive `.thinking` and `.toolActivity` blocks
/// into a single quiet expandable disclosure row while keeping prose, user messages, and artifacts intact.
enum AgentChatDisplayItem: Identifiable, Equatable, Sendable {
    case block(AgentChatBlock, originalIndex: Int)
    case activityGroup(id: String, steps: [AgentActivityStep])

    var id: String {
        switch self {
        case .block(let block, _):
            return block.id
        case .activityGroup(let id, _):
            return id
        }
    }

    func containsBlockID(_ blockID: String?) -> Bool {
        guard let blockID else { return false }
        switch self {
        case .block(let block, _):
            return block.id == blockID
        case .activityGroup(_, let steps):
            return steps.contains(where: { $0.id == blockID })
        }
    }
}

/// Pure, unit-testable grouper for consecutive non-prose agent activity blocks (thinking & tool calls).
enum AgentChatActivityGrouper {
    /// Groups runs of 2+ consecutive `.thinking` and/or `.toolActivity` blocks into a single
    /// `.activityGroup` item while leaving single activity blocks and all other blocks unchanged.
    static func group(_ blocks: [AgentChatBlock]) -> [AgentChatDisplayItem] {
        guard !blocks.isEmpty else { return [] }

        var items: [AgentChatDisplayItem] = []
        items.reserveCapacity(blocks.count)

        var pending: [(block: AgentChatBlock, index: Int, step: AgentActivityStep)] = []

        func flushPending() {
            guard !pending.isEmpty else { return }
            if pending.count == 1, let single = pending.first {
                items.append(.block(single.block, originalIndex: single.index))
            } else if let first = pending.first {
                items.append(.activityGroup(id: first.step.id, steps: pending.map(\.step)))
            }
            pending.removeAll(keepingCapacity: true)
        }

        for (index, block) in blocks.enumerated() {
            switch block {
            case .thinking(let id, let summary, let text):
                pending.append((block, index, .thinking(id: id, summary: summary, text: text)))
            case .toolActivity(let id, let summary, let entries):
                pending.append((block, index, .toolActivity(id: id, summary: summary, entries: entries)))
            case .userMessage, .assistantMessage, .artifactHint:
                flushPending()
                items.append(.block(block, originalIndex: index))
            }
        }

        flushPending()
        return items
    }

    /// Resolves the scroll target ID in `items` for a given raw `AgentChatBlock.id`.
    static func displayItemID(forBlockID blockID: String?, in items: [AgentChatDisplayItem]) -> String? {
        guard let blockID else { return nil }
        return items.first(where: { $0.containsBlockID(blockID) })?.id ?? blockID
    }

    /// Returns the preferred SF Symbol name for a grouped activity disclosure row.
    static func leadingSymbol(for steps: [AgentActivityStep]) -> String {
        let hasThinking = steps.contains {
            if case .thinking = $0 { return true }
            return false
        }
        return hasThinking ? "brain" : "terminal"
    }

    /// Formats a compact, calm summary such as `"Thought 14s · 2 commands"` for grouped activity steps.
    static func summaryText(for steps: [AgentActivityStep]) -> String {
        var thinkingSummaries: [String] = []
        var toolSummaries: [String] = []
        var allToolEntries: [String] = []

        for step in steps {
            switch step {
            case .thinking(_, let summary, _):
                thinkingSummaries.append(summary)
            case .toolActivity(_, let summary, let entries):
                toolSummaries.append(summary)
                allToolEntries.append(contentsOf: entries)
            }
        }

        var parts: [String] = []

        if !thinkingSummaries.isEmpty {
            parts.append(compactThinkingSummary(from: thinkingSummaries))
        }

        if !toolSummaries.isEmpty {
            parts.append(compactToolSummary(from: toolSummaries, entries: allToolEntries))
        }

        return parts.isEmpty ? "Activity" : parts.joined(separator: " · ")
    }

    /// Simplifies a standalone thinking summary like `"Thought for 14s"` into `"Thought 14s"`.
    static func compactThinkingLabel(_ summary: String) -> String {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("thought for ") {
            let remainder = String(trimmed.dropFirst("thought for ".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !remainder.isEmpty {
                return "Thought \(remainder)"
            }
        }
        return trimmed.isEmpty ? "Thought" : trimmed
    }

    private static func compactThinkingSummary(from summaries: [String]) -> String {
        if summaries.count == 1, let single = summaries.first {
            return compactThinkingLabel(single)
        }

        var totalSeconds = 0
        var parsedAnyDuration = false

        for summary in summaries {
            if let seconds = parseDurationSeconds(from: summary) {
                totalSeconds += seconds
                parsedAnyDuration = true
            }
        }

        if parsedAnyDuration && totalSeconds > 0 {
            if totalSeconds >= 60 {
                let mins = totalSeconds / 60
                let secs = totalSeconds % 60
                return secs > 0 ? "Thought \(mins)m \(secs)s" : "Thought \(mins)m"
            }
            return "Thought \(totalSeconds)s"
        }

        return "Thought (\(summaries.count))"
    }

    private static func compactToolSummary(from summaries: [String], entries: [String]) -> String {
        let commands = AgentTranscriptParser.displayableCommands(from: entries)
        if !commands.isEmpty {
            return commands.count == 1 ? "1 command" : "\(commands.count) commands"
        }

        if summaries.count == 1, let single = summaries.first {
            let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("ran ") {
                return String(trimmed.dropFirst(4))
            }
            return trimmed
        }

        let total = max(summaries.count, entries.count)
        return total == 1 ? "1 command" : "\(total) commands"
    }

    private static func parseDurationSeconds(from summary: String) -> Int? {
        let lower = summary.lowercased()
        let tokens = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "." })
        var seconds = 0
        var found = false

        for token in tokens {
            let str = String(token)
            if str.hasSuffix("ms"), let value = Double(str.dropLast(2)) {
                seconds += max(1, Int((value / 1000.0).rounded()))
                found = true
            } else if str.hasSuffix("m"), let value = Int(str.dropLast(1)) {
                seconds += value * 60
                found = true
            } else if str.hasSuffix("s"), let value = Double(str.dropLast(1)) {
                seconds += max(1, Int(value.rounded()))
                found = true
            }
        }

        return found ? seconds : nil
    }
}
