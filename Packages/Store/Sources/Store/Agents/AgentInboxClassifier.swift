import Foundation

/// High-level triage status for a remote AI agent `tmux` session.
public enum AgentInboxStatus: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    /// Agent is waiting for user approval, confirmation, or input.
    case blocked
    /// Agent is actively thinking, editing, or running tools.
    case working
    /// Agent finished its turn and is waiting at an AI prompt.
    case done
    /// Quiet shell or inactive session.
    case idle

    /// Triage sort order (`0` = highest urgency).
    public var sortPriority: Int {
        switch self {
        case .blocked: 0
        case .working: 1
        case .done: 2
        case .idle: 3
        }
    }

    /// Human-readable label shown in inbox badges and section headers.
    public var displayTitle: String {
        switch self {
        case .blocked: "Blocked"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        }
    }
}

/// Classification and clean preview extracted from a captured `tmux` pane snapshot.
public struct AgentPanePeekResult: Equatable, Hashable, Sendable {
    public let status: AgentInboxStatus
    public let previewLines: [String]
    public let blockedPrompt: String?

    public init(
        status: AgentInboxStatus,
        previewLines: [String],
        blockedPrompt: String? = nil
    ) {
        self.status = status
        self.previewLines = previewLines
        self.blockedPrompt = blockedPrompt
    }

    /// Multi-line preview snippet joined by newlines.
    public var previewSnippet: String {
        previewLines.joined(separator: "\n")
    }
}

/// Pure, ANSI-aware classifier that turns raw `tmux capture-pane` text into an `AgentPanePeekResult`.
public enum AgentInboxClassifier {
    private static let maxPreviewLineLength = 140

    private static let brailleSpinners: Set<Unicode.Scalar> = Set("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏".unicodeScalars)

    private static let plainShellCommands: Set<String> = [
        "zsh", "bash", "sh", "fish", "tcsh", "csh", "ksh", "dash", "nu", "pwsh", "login",
    ]

    private static let knownAICommands: Set<String> = {
        var commands = Set(BuiltInAIAgent.allCases.map { $0.command.lowercased() })
        commands.formUnion(["goose", "gemini", "copilot", "cursor", "amp", "cline", "kiro"])
        return commands
    }()

    private static let toolCallPrefixes: [String] = [
        "● bash(", "● edit(", "● read(", "● write(", "● glob(", "● grep(",
        "● search(", "● multiedit(", "● webfetch(", "● task(", "● update(",
    ]

    private static let workingVerbs: [String] = [
        "working", "thinking", "running", "reading", "editing", "searching",
        "analyzing", "generating", "compiling", "building", "testing",
        "fetching", "planning", "reasoning", "executing", "writing", "processing",
    ]

    private static let workingStatusSymbols: Set<Unicode.Scalar> = Set("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏●•✻✳✶✢✽▸›◐◓◑◒⏳⚙⚡".unicodeScalars)

    // MARK: - ANSI Stripping

    /// Strips ANSI CSI, OSC, DCS/APC, 2-byte ESC sequences, and non-printable control characters.
    public static func stripANSI(_ raw: String) -> String {
        let scalars = Array(raw.unicodeScalars)
        let count = scalars.count
        var output = String.UnicodeScalarView()
        output.reserveCapacity(count)

        var i = 0
        while i < count {
            let s = scalars[i]

            if s.value == 0x1B { // ESC
                i += 1
                guard i < count else { break }
                let next = scalars[i]

                if next.value == 0x5B { // CSI: ESC [
                    i += 1
                    while i < count, (0x30...0x3F).contains(scalars[i].value) { i += 1 }
                    while i < count, (0x20...0x2F).contains(scalars[i].value) { i += 1 }
                    if i < count, (0x40...0x7E).contains(scalars[i].value) { i += 1 }
                } else if next.value == 0x5D { // OSC: ESC ] ... (BEL | ST)
                    i += 1
                    while i < count {
                        if scalars[i].value == 0x07 {
                            i += 1
                            break
                        }
                        if scalars[i].value == 0x1B, i + 1 < count, scalars[i + 1].value == 0x5C {
                            i += 2
                            break
                        }
                        i += 1
                    }
                } else if next.value == 0x50 || next.value == 0x58 || next.value == 0x5E || next.value == 0x5F {
                    // DCS (P), SOS (X), PM (^), APC (_): terminated by ST (ESC \)
                    i += 1
                    while i < count {
                        if scalars[i].value == 0x1B, i + 1 < count, scalars[i + 1].value == 0x5C {
                            i += 2
                            break
                        }
                        i += 1
                    }
                } else if (0x20...0x2F).contains(next.value) {
                    // nF escape sequence (e.g. ESC ( B)
                    i += 1
                    while i < count, (0x20...0x2F).contains(scalars[i].value) { i += 1 }
                    if i < count, (0x30...0x7E).contains(scalars[i].value) { i += 1 }
                } else {
                    // Single-byte Fe/Fp/Fs escape sequence
                    i += 1
                }
                continue
            }

            if s.value == 0x0D { // CR
                if i + 1 < count, scalars[i + 1].value == 0x0A {
                    i += 1
                    continue
                }
                i += 1
                continue
            }

            if s.value == 0x0A || s.value == 0x09 || (s.value >= 0x20 && s.value != 0x7F) {
                output.append(s)
            }
            i += 1
        }

        return String(output)
    }

    // MARK: - Classification

    /// Classifies raw captured pane text into an `AgentInboxStatus`, clean preview lines, and optional blocked prompt.
    public static func classify(paneOutput: String, detectedCommand: String? = nil) -> AgentPanePeekResult {
        let stripped = stripANSI(paneOutput)
        let cleanLines = extractCleanLines(from: stripped)

        guard !cleanLines.isEmpty else {
            return AgentPanePeekResult(status: .idle, previewLines: [], blockedPrompt: nil)
        }

        let previewLines = cleanLines.suffix(2).map(truncatePreviewLine)
        let tail = Array(cleanLines.suffix(10))

        let normalizedCmd = normalizedCommandName(detectedCommand)
        let isAICmd = normalizedCmd.map { knownAICommands.contains($0) } ?? false
        let isPlainShell = normalizedCmd.map { plainShellCommands.contains($0) } ?? false

        // Track recency of signals within the bottom tail window.
        var lastBlockedIndex: Int?
        var blockedIndices: [Int] = []
        var lastActiveWorkingIndex: Int?
        var lastToolCallIndex: Int?
        var lastDonePromptIndex: Int?
        var lastCompletionIndex: Int?

        for (index, line) in tail.enumerated() {
            if isBlockedLine(line) {
                lastBlockedIndex = index
                blockedIndices.append(index)
            }
            if isActiveWorkingLine(line) {
                lastActiveWorkingIndex = index
            }
            if isToolCallLine(line) {
                lastToolCallIndex = index
            }
            if isDonePromptLine(line, isAICommand: isAICmd, isPlainShell: isPlainShell) {
                lastDonePromptIndex = index
            }
            if isCompletionSummaryLine(line) {
                lastCompletionIndex = index
            }
        }

        let tailCount = tail.count

        // 1. Blocked: approval/confirmation/permission prompt near the bottom,
        //    not superseded by a newer active working spinner/status or a newer done prompt.
        if let blockedIdx = lastBlockedIndex, blockedIdx >= max(0, tailCount - 6) {
            let supersededByWorking = (lastActiveWorkingIndex ?? -1) > blockedIdx
            let supersededByDonePrompt = (lastDonePromptIndex ?? -1) > blockedIdx
            if !supersededByWorking && !supersededByDonePrompt {
                let prompt = selectBlockedPrompt(in: tail, matchedIndices: blockedIndices)
                return AgentPanePeekResult(
                    status: .blocked,
                    previewLines: previewLines,
                    blockedPrompt: prompt.map(truncatePreviewLine)
                )
            }
        }

        // 2. Working: active spinner / interrupt hint / progress status near the bottom,
        //    or a tool invocation line not followed by a done prompt or completion summary.
        if let workingIdx = lastActiveWorkingIndex, workingIdx >= max(0, tailCount - 4) {
            let supersededByDonePrompt = (lastDonePromptIndex ?? -1) > workingIdx
            if !supersededByDonePrompt {
                return AgentPanePeekResult(
                    status: .working,
                    previewLines: previewLines,
                    blockedPrompt: nil
                )
            }
        }

        if let toolIdx = lastToolCallIndex, toolIdx >= max(0, tailCount - 4) {
            let followedByPrompt = (lastDonePromptIndex ?? -1) > toolIdx
            let followedByCompletion = (lastCompletionIndex ?? -1) > toolIdx
            if !followedByPrompt && !followedByCompletion {
                return AgentPanePeekResult(
                    status: .working,
                    previewLines: previewLines,
                    blockedPrompt: nil
                )
            }
        }

        // 3. Done: AI agent waiting at prompt or showing a completion summary
        //    when an AI command is detected or agent markers are present.
        let hasExplicitPrompt = tail.suffix(2).contains { isExplicitAgentPrompt($0) }
        let hasAgentContext = isAICmd || hasExplicitPrompt || (!isPlainShell && hasAgentMarkers(in: cleanLines))

        if hasAgentContext {
            let promptAtBottom = lastDonePromptIndex.map { $0 >= max(0, tailCount - 2) } ?? false
            let completionAtBottom = lastCompletionIndex.map { $0 >= max(0, tailCount - 3) } ?? false
            if promptAtBottom || completionAtBottom {
                return AgentPanePeekResult(
                    status: .done,
                    previewLines: previewLines,
                    blockedPrompt: nil
                )
            }
        }

        // 4. Idle: plain shell or quiet session.
        return AgentPanePeekResult(
            status: .idle,
            previewLines: previewLines,
            blockedPrompt: nil
        )
    }

    // MARK: - Line Cleaning & Chrome Filtering

    private static func extractCleanLines(from stripped: String) -> [String] {
        var result: [String] = []
        for rawLine in stripped.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let unwrapped = unwrapBoxBorders(String(rawLine))
            let trimmed = unwrapped.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard !isPureBoxDrawingOrRule(trimmed) else { continue }
            guard !isTmuxStatusBarLine(trimmed) else { continue }
            result.append(trimmed)
        }
        return result
    }

    private static func unwrapBoxBorders(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        while let first = s.first, first == "│" || first == "┃" || first == "║" {
            s.removeFirst()
            s = s.trimmingCharacters(in: .whitespaces)
        }
        while let last = s.last, last == "│" || last == "┃" || last == "║" {
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespaces)
        }
        return s
    }

    private static func isPureBoxDrawingOrRule(_ line: String) -> Bool {
        var hasNonSpace = false
        for scalar in line.unicodeScalars {
            if CharacterSet.whitespaces.contains(scalar) { continue }
            hasNonSpace = true
            let v = scalar.value
            let isBoxOrBlock = (0x2500...0x259F).contains(v)
            let isRuleChar = scalar == "-" || scalar == "=" || scalar == "_" || scalar == "*"
                || scalar == "~" || scalar == "·" || scalar == "•" || scalar == "─"
            if !isBoxOrBlock && !isRuleChar {
                return false
            }
        }
        return hasNonSpace
    }

    private static func isTmuxStatusBarLine(_ line: String) -> Bool {
        // Matches classic tmux status bars like: [0] 0:zsh* 1:claude- "host" 14:32 15-Dec-26
        guard line.hasPrefix("["), let closeBracket = line.firstIndex(of: "]") else {
            return false
        }
        let afterBracket = line[line.index(after: closeBracket)...].trimmingCharacters(in: .whitespaces)
        guard !afterBracket.isEmpty else { return false }
        let tokens = afterBracket.split(whereSeparator: \.isWhitespace)
        guard let firstToken = tokens.first, let colonIdx = firstToken.firstIndex(of: ":") else {
            return false
        }
        let windowNumber = firstToken[..<colonIdx]
        guard !windowNumber.isEmpty, windowNumber.allSatisfy(\.isNumber) else {
            return false
        }
        // Require a window name after the colon and either multiple tokens or an active/last flag.
        let windowName = firstToken[firstToken.index(after: colonIdx)...]
        guard !windowName.isEmpty else { return false }
        return tokens.count >= 2 || windowName.hasSuffix("*") || windowName.hasSuffix("-")
    }

    private static func truncatePreviewLine(_ line: String) -> String {
        guard line.count > maxPreviewLineLength else { return line }
        let prefix = line.prefix(maxPreviewLineLength - 1)
        let trimmed = String(prefix).trimmingCharacters(in: .whitespaces)
        return "\(trimmed)…"
    }

    // MARK: - Signal Matchers

    private static func normalizedCommandName(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let firstToken = trimmed.split(whereSeparator: \.isWhitespace).first {
            trimmed = String(firstToken)
        }
        if let lastSlash = trimmed.lastIndex(of: "/") {
            trimmed = String(trimmed[trimmed.index(after: lastSlash)...])
        }
        if trimmed.hasPrefix("-"), trimmed.count > 1 {
            trimmed.removeFirst()
        }
        return trimmed.isEmpty ? nil : trimmed.lowercased()
    }

    private static func isBlockedLine(_ line: String) -> Bool {
        let lower = line.lowercased()

        let directSubstrings = [
            "do you want to",
            "allow once",
            "allow always",
            "allow for this session",
            "yes, allow",
            "approve?",
            "approve command",
            "approve tool",
            "approve this",
            "approve / deny",
            "approve/deny",
            "press y to approve",
            "waiting for confirmation",
            "waiting for approval",
            "waiting for user",
            "waiting for input",
            "awaiting confirmation",
            "awaiting approval",
            "confirmation required",
            "permission required",
            "needs your input",
            "press enter to continue",
            "press any key to continue",
            "hit enter to continue",
            "[y/n]",
            "(y/n)",
            "(y)es/(n)o",
            "yes / no",
            "yes/no",
            "y/n?",
            "proceed?",
            "ready to proceed",
            "want to proceed",
            "run this command?",
            "execute this command?",
            "apply these changes?",
            "add to the chat?",
        ]
        for pattern in directSubstrings where lower.contains(pattern) {
            return true
        }

        // Prefix-based permission prompts: "Allow Bash(...)", "Allow Edit(...)", "Allow command", "Approve ..."
        if lower.hasPrefix("allow ") || lower.hasPrefix("allow?") || lower.hasPrefix("approve ") {
            if lower.contains("?") || lower.contains("(") || lower.contains("bash")
                || lower.contains("edit") || lower.contains("write") || lower.contains("read")
                || lower.contains("command") || lower.contains("tool") || lower.contains("action")
                || lower.contains("permission") || lower.contains("once") || lower.contains("always")
            {
                return true
            }
        }

        // Menu option lines inside permission dialogs: "❯ 1. Yes" / "1. Yes"
        let strippedCursor = lower
            .trimmingCharacters(in: CharacterSet(charactersIn: "❯›>• "))
        if strippedCursor == "1. yes" || strippedCursor.hasPrefix("1. yes,") || strippedCursor == "1. allow" {
            return true
        }

        return false
    }

    private static func selectBlockedPrompt(in tail: [String], matchedIndices: [Int]) -> String? {
        guard !matchedIndices.isEmpty else { return nil }

        // Prefer the most recent line that looks like the actual question/prompt
        // rather than a menu option like "1. Yes" or "Allow once".
        for idx in matchedIndices.reversed() {
            let line = tail[idx]
            let lower = line.lowercased()
            if line.contains("?")
                || lower.contains("do you want to")
                || lower.contains("waiting for")
                || lower.contains("awaiting ")
                || lower.contains("press enter")
                || lower.contains("[y/n]")
                || lower.contains("(y/n)")
                || lower.contains("(y)es/(n)o")
                || lower.contains("yes / no")
                || lower.contains("approve")
                || lower.hasPrefix("allow ")
            {
                return line
            }
        }

        // If only menu options matched (e.g. "❯ 1. Yes"), check the line immediately above it for a question.
        if let firstIdx = matchedIndices.first, firstIdx > 0 {
            let above = tail[firstIdx - 1]
            if above.contains("?") || !above.isEmpty {
                return above
            }
        }

        return matchedIndices.last.map { tail[$0] }
    }

    private static func isActiveWorkingLine(_ line: String) -> Bool {
        if line.unicodeScalars.contains(where: { brailleSpinners.contains($0) }) {
            return true
        }

        let lower = line.lowercased()
        if lower.contains("esc to interrupt")
            || lower.contains("ctrl+c to cancel")
            || lower.contains("ctrl-c to cancel")
        {
            return true
        }

        // Strip leading spinner/bullet symbols and whitespace to check active status verbs.
        var trimmed = lower
        while let first = trimmed.unicodeScalars.first,
              workingStatusSymbols.contains(first) || CharacterSet.whitespaces.contains(first)
        {
            trimmed.unicodeScalars.removeFirst()
        }

        for verb in workingVerbs {
            if trimmed == verb || trimmed.hasPrefix("\(verb)…") || trimmed.hasPrefix("\(verb)...") {
                return true
            }
            if trimmed.hasPrefix("\(verb) ") {
                let startsWithSymbol = line.unicodeScalars.first.map { workingStatusSymbols.contains($0) } ?? false
                if startsWithSymbol || trimmed.hasSuffix("...") || trimmed.hasSuffix("…") {
                    return true
                }
            }
        }

        return false
    }

    private static func isToolCallLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        return toolCallPrefixes.contains { lower.hasPrefix($0) }
    }

    private static func isExplicitAgentPrompt(_ line: String) -> Bool {
        let lower = line.lowercased()
        let explicitPrefixes = ["claude>", "agy>", "codex>", "aider>", "opencode>", "goose>", "gemini>"]
        for prefix in explicitPrefixes where lower == prefix || lower.hasPrefix("\(prefix) ") {
            return true
        }
        return false
    }

    private static func isDonePromptLine(_ line: String, isAICommand: Bool, isPlainShell: Bool) -> Bool {
        if isExplicitAgentPrompt(line) {
            return true
        }

        // Do not treat numbered approval menu cursors ("❯ 1. Yes") as a done prompt.
        let lower = line.lowercased()
        if lower.hasPrefix("❯ 1.") || lower.hasPrefix("❯ 2.") || lower.hasPrefix("❯ 3.") {
            return false
        }

        // Standalone Claude / Antigravity / Codex prompt glyph.
        if line == "❯" || line.hasPrefix("❯ ") {
            // Avoid mistaking a plain shell prompt when command is explicitly a shell.
            if isPlainShell { return false }
            return true
        }

        if isAICommand {
            if line == ">" || line == ">>>" || line.hasPrefix("> ") {
                return true
            }
        } else if !isPlainShell {
            if line == ">" || line == ">>>" {
                return true
            }
        }

        return false
    }

    private static func isCompletionSummaryLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        if lower == "done" || lower == "done." || lower == "done!" || lower == "finished" || lower == "finished." {
            return true
        }
        let phrases = [
            "ready for next prompt",
            "tests passed",
            "all tests passed",
            "build succeeded",
            "task complete",
            "completed successfully",
        ]
        return phrases.contains { lower.contains($0) }
    }

    private static func hasAgentMarkers(in lines: [String]) -> Bool {
        for line in lines {
            if isExplicitAgentPrompt(line) || isToolCallLine(line) {
                return true
            }
            if line == "❯" || line.hasPrefix("❯ ") {
                return true
            }
            let lower = line.lowercased()
            if lower.contains("claude code") || lower.contains("antigravity")
                || lower.contains("aider") || lower.contains("codex")
                || lower.contains("opencode") || lower.contains("ready for next prompt")
            {
                return true
            }
        }
        return false
    }
}
