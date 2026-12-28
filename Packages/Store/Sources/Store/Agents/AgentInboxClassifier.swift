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

    private static let spinnerScalars: Set<Unicode.Scalar> = Set("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏◐◓◑◒".unicodeScalars)

    private static func isBrailleSpinnerScalar(_ scalar: Unicode.Scalar) -> Bool {
        (0x2801...0x28FF).contains(scalar.value)
    }

    private static func isSpinnerScalar(_ scalar: Unicode.Scalar) -> Bool {
        isBrailleSpinnerScalar(scalar) || spinnerScalars.contains(scalar)
    }

    private static func isWorkingStatusSymbol(_ scalar: Unicode.Scalar) -> Bool {
        workingStatusSymbols.contains(scalar) || isBrailleSpinnerScalar(scalar)
    }

    private static func isThinkingPrefixSymbol(_ scalar: Unicode.Scalar) -> Bool {
        thinkingPrefixSymbols.contains(scalar) || isBrailleSpinnerScalar(scalar)
    }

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
        "analyzing", "generating", "streaming", "compiling", "building", "testing",
        "fetching", "planning", "reasoning", "executing", "writing", "processing",
    ]

    private static let workingStatusSymbols: Set<Unicode.Scalar> = Set("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏●•✻✳✶✢✽▸›◐◓◑◒⏳⚙⚡".unicodeScalars)

    private static let paginationRangeRegex = try? NSRegularExpression(
        pattern: #"\[\s*\d+\s*[-–]\s*\d+\s+of\s+\d+(?:\s+\w+)?\s*\]"#,
        options: [.caseInsensitive]
    )

    private static let standalonePaginationRegex = try? NSRegularExpression(
        pattern: #"^(?:\[\s*\d+\s*[-–]\s*\d+\s+of\s+\d+(?:\s+\w+)?\s*\]|[\(\[]\s*\d+\s*/\s*\d+\s*[\)\]])$"#,
        options: [.caseInsensitive]
    )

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
        let (cleanLines, hadCLIStatusFooter) = extractCleanLines(from: stripped)

        guard !cleanLines.isEmpty else {
            return AgentPanePeekResult(status: .idle, previewLines: [], blockedPrompt: nil)
        }

        let previewLines = extractPreviewLines(from: cleanLines)
        let tail = Array(cleanLines.suffix(12))

        let normalizedCmd = normalizedCommandName(detectedCommand)
        let isAICmd = normalizedCmd.map { knownAICommands.contains($0) } ?? false
        let isPlainShell = normalizedCmd.map { plainShellCommands.contains($0) } ?? false

        // Track recency of signals within the bottom tail window.
        var lastBlockedIndex: Int?
        var blockedIndices: [Int] = []
        var lastStrongWorkingIndex: Int?
        var lastActiveWorkingIndex: Int?
        var lastToolCallIndex: Int?
        var lastDonePromptIndex: Int?
        var lastPinnedPromptIndex: Int?
        var lastNonPinnedDonePromptIndex: Int?
        var lastCompletionIndex: Int?

        for (index, line) in tail.enumerated() {
            if isBlockedLine(line) {
                lastBlockedIndex = index
                blockedIndices.append(index)
            }
            if isStrongActiveWorkingLine(line) {
                lastStrongWorkingIndex = index
            }
            if isActiveWorkingLine(line) {
                lastActiveWorkingIndex = index
            }
            if isToolCallLine(line) {
                lastToolCallIndex = index
            }
            if isDonePromptLine(line, isAICommand: isAICmd, isPlainShell: isPlainShell) {
                lastDonePromptIndex = index
                if isPinnedInputPromptLine(line) {
                    lastPinnedPromptIndex = index
                } else {
                    lastNonPinnedDonePromptIndex = index
                }
            }
            if isCompletionSummaryLine(line) {
                lastCompletionIndex = index
            }
        }

        let tailCount = tail.count

        // 1. Blocked: approval/confirmation/permission prompt near the bottom,
        //    not superseded by newer working activity, tool calls, a non-pinned done prompt,
        //    a completion summary, or non-question reply prose before a pinned input box.
        if let blockedIdx = lastBlockedIndex, blockedIdx >= max(0, tailCount - 6) {
            let supersededByWorking = (lastStrongWorkingIndex ?? -1) > blockedIdx
                || (lastActiveWorkingIndex ?? -1) > blockedIdx
            let supersededByToolCall = (lastToolCallIndex ?? -1) > blockedIdx
            let supersededByNonPinnedPrompt = (lastNonPinnedDonePromptIndex ?? -1) > blockedIdx
            let supersededByCompletion = (lastCompletionIndex ?? -1) > blockedIdx
            let supersededByReplyProse: Bool = {
                guard let promptIdx = lastPinnedPromptIndex, promptIdx > blockedIdx + 1 else {
                    return false
                }
                return tail[(blockedIdx + 1)..<promptIdx].contains { line in
                    !isBlockedLine(line)
                        && !isNumberedChoiceLine(line)
                        && !isShortMenuChoiceLine(line)
                        && !isNaturalLanguageQuestion(line)
                        && !isChoicePromptLine(line)
                }
            }()
            if !supersededByWorking
                && !supersededByToolCall
                && !supersededByNonPinnedPrompt
                && !supersededByCompletion
                && !supersededByReplyProse
            {
                let prompt = selectBlockedPrompt(in: tail, matchedIndices: blockedIndices)
                return AgentPanePeekResult(
                    status: .blocked,
                    previewLines: previewLines,
                    blockedPrompt: prompt.map(truncatePreviewLine)
                )
            }
        }

        // 2. Working:
        //    a) Strong live working signal (spinner, interrupt hint, elapsed timer, or active gerund)
        //       within the bottom 8 clean lines. Pinned bottom input prompts (e.g. `❯`, `›`, `>`)
        //       never supersede a strong live working signal.
        if let strongIdx = lastStrongWorkingIndex, strongIdx >= max(0, tailCount - 8) {
            let supersededByNonPinnedPrompt = (lastNonPinnedDonePromptIndex ?? -1) > strongIdx
            let supersededByCompletion = (lastCompletionIndex ?? -1) > strongIdx
            if !supersededByNonPinnedPrompt && !supersededByCompletion {
                return AgentPanePeekResult(
                    status: .working,
                    previewLines: previewLines,
                    blockedPrompt: nil
                )
            }
        }

        //    b) Weaker/past-tense working signal (e.g. "Thought for 12s") within the bottom 8 lines,
        //       superseded by any done prompt or completion summary below it.
        if let workingIdx = lastActiveWorkingIndex, workingIdx >= max(0, tailCount - 8) {
            let supersededByDonePrompt = (lastDonePromptIndex ?? -1) > workingIdx
            let supersededByCompletion = (lastCompletionIndex ?? -1) > workingIdx
            if !supersededByDonePrompt && !supersededByCompletion {
                return AgentPanePeekResult(
                    status: .working,
                    previewLines: previewLines,
                    blockedPrompt: nil
                )
            }
        }

        //    c) In-progress tool invocation line not followed by a non-pinned prompt, completion summary,
        //       or assistant reply prose before a pinned prompt.
        if let toolIdx = lastToolCallIndex, toolIdx >= max(0, tailCount - 4) {
            let followedByNonPinnedPrompt = (lastNonPinnedDonePromptIndex ?? -1) > toolIdx
            let followedByCompletion = (lastCompletionIndex ?? -1) > toolIdx
            let hasReplyProseBeforePinnedPrompt: Bool = {
                guard let promptIdx = lastDonePromptIndex, promptIdx > toolIdx + 1 else {
                    return false
                }
                return tail[(toolIdx + 1)..<promptIdx].contains { line in
                    !line.hasPrefix("⎿") && !isToolCallLine(line) && !isActiveWorkingLine(line)
                }
            }()
            if !followedByNonPinnedPrompt && !followedByCompletion && !hasReplyProseBeforePinnedPrompt {
                return AgentPanePeekResult(
                    status: .working,
                    previewLines: previewLines,
                    blockedPrompt: nil
                )
            }
        }

        // 3. Done / Trailing Question: AI agent waiting at prompt or showing a completion summary
        //    when an AI command is detected or agent markers are present.
        let hasExplicitPrompt = tail.suffix(4).contains { isExplicitAgentPrompt($0) }
        let hasAgentContext = isAICmd
            || hasExplicitPrompt
            || (!isPlainShell && (hadCLIStatusFooter || hasAgentMarkers(in: cleanLines)))

        if hasAgentContext {
            if let questionLine = detectTrailingQuestionPrompt(
                in: tail,
                lastPinnedPromptIndex: lastPinnedPromptIndex
            ) {
                return AgentPanePeekResult(
                    status: .blocked,
                    previewLines: previewLines,
                    blockedPrompt: truncatePreviewLine(questionLine)
                )
            }

            let promptAtBottom = lastDonePromptIndex.map { $0 >= max(0, tailCount - 4) } ?? false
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

    // MARK: - Smart Agent Detection

    /// Infers a canonical AI agent slug from a remote `tmux` session's command, pane title,
    /// captured pane output, and session name, or returns `nil` for plain shells/non-AI sessions.
    public static func detectAgentSlug(
        sessionName: String,
        detectedCommand: String?,
        paneTitle: String?,
        paneOutput: String,
        knownCommands: [String: String] = [:]
    ) -> String? {
        let normalizedCmd = normalizedCommandName(detectedCommand)

        // 1. Exact command match against built-in agents, common extras, and caller-supplied knownCommands.
        var commandLookup: [String: String] = [:]
        for builtIn in BuiltInAIAgent.allCases {
            commandLookup[builtIn.command.lowercased()] = builtIn.rawValue
        }
        for extra in ["goose", "gemini", "copilot", "cursor", "amp", "cline", "kiro"] {
            commandLookup[extra] = extra
        }
        for (rawCommand, rawSlug) in knownCommands {
            let slug = rawSlug.trimmingCharacters(in: .whitespacesAndNewlines)
            if let key = normalizedCommandName(rawCommand), !slug.isEmpty {
                commandLookup[key] = slug
            }
        }
        if let normalizedCmd, let matchedSlug = commandLookup[normalizedCmd] {
            return matchedSlug
        }

        // 2. Pane title match (case-insensitive substring / token check).
        let trimmedTitle = paneTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedTitle.isEmpty {
            let lowerTitle = trimmedTitle.lowercased()
            let titleTokens = splitAlphanumericTokens(lowerTitle)
            if lowerTitle.contains("claude") { return "claude" }
            if lowerTitle.contains("codex") { return "codex" }
            if lowerTitle.contains("opencode") { return "opencode" }
            if lowerTitle.contains("aider") { return "aider" }
            if lowerTitle.contains("antigravity") || titleTokens.contains("agy") { return "agy" }
            if lowerTitle.contains("gemini") { return "gemini" }
            if lowerTitle.contains("cursor") { return "cursor" }
            if lowerTitle.contains("copilot") { return "copilot" }
            if lowerTitle.contains("goose") { return "goose" }
        }

        // 3. ANSI-stripped pane output signature match.
        let strippedOutput = stripANSI(paneOutput)
        let lowerOutput = strippedOutput.lowercased()
        if !lowerOutput.isEmpty {
            let claudeSignatures = [
                "claude code", "bypass permissions", "shift+tab to cycle",
                "anthropic", "claude-sonnet", "claude-opus", "claude-haiku",
            ]
            if claudeSignatures.contains(where: { lowerOutput.contains($0) }) {
                return "claude"
            }
            if lowerOutput.contains("openai codex") || lowerOutput.contains("codex cli") {
                return "codex"
            }
            if lowerOutput.contains("opencode") {
                return "opencode"
            }
            let aiderSignatures = ["aider v", "aider.chat", "/architect", "/ask "]
            if aiderSignatures.contains(where: { lowerOutput.contains($0) }) {
                return "aider"
            }
            if lowerOutput.contains("antigravity") {
                return "agy"
            }
            if lowerOutput.contains("gemini cli") {
                return "gemini"
            }
        }

        // 4. Session name token match.
        let sessionTokens = splitAlphanumericTokens(sessionName.lowercased())
        let sessionTokenMap: [String: String] = [
            "claude": "claude",
            "codex": "codex",
            "opencode": "opencode",
            "aider": "aider",
            "agy": "agy",
            "antigravity": "agy",
            "gemini": "gemini",
            "goose": "goose",
            "copilot": "copilot",
            "cursor": "cursor",
        ]
        for token in sessionTokens {
            if let slug = sessionTokenMap[token] {
                return slug
            }
        }

        // 5. Claude Code semver process name (e.g. "2.1.45" on Linux/macOS).
        if let normalizedCmd, isSemverVersion(normalizedCmd) {
            let hasOutput = !strippedOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasClaudeTitleHint = trimmedTitle.contains("✳")
                || trimmedTitle.contains("✻")
                || trimmedTitle.lowercased().contains("claude")
            if hasOutput || hasClaudeTitleHint {
                return "claude"
            }
        }

        // 6. Plain shell or unrecognized process.
        return nil
    }

    private static func splitAlphanumericTokens(_ text: String) -> [String] {
        text.split { scalar in
            !(scalar.isLetter || scalar.isNumber)
        }.map(String.init)
    }

    private static func isSemverVersion(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { scalar in
                scalar.value >= 48 && scalar.value <= 57
            }
        }
    }

    // MARK: - Line Cleaning & Chrome Filtering

    private static func extractCleanLines(from stripped: String) -> (lines: [String], hadCLIStatusFooter: Bool) {
        var result: [String] = []
        var hadCLIStatusFooter = false
        for rawLine in stripped.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let unwrapped = unwrapBoxBorders(String(rawLine))
            let trimmed = unwrapped.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard !isPureBoxDrawingOrRule(trimmed) else { continue }
            guard !isTmuxStatusBarLine(trimmed) else { continue }
            if isCLIStatusFooterLine(trimmed) {
                hadCLIStatusFooter = true
                continue
            }
            result.append(trimmed)
        }
        return (result, hadCLIStatusFooter)
    }

    private static func isCLIStatusFooterLine(_ line: String) -> Bool {
        // Never filter out active working or blocked/interactive prompt signals.
        if isActiveWorkingLine(line) || isBlockedLine(line) {
            return false
        }

        let lower = line.lowercased()
        let footerSubstrings = [
            "? for shortcuts",
            "shift+tab to cycle",
            "bypass permissions",
            "accept edits on",
            "plan mode on",
            "context left until auto-compact",
        ]
        if footerSubstrings.contains(where: { lower.contains($0) }) {
            return true
        }

        // Model/mode footer bars separated by middle dots, e.g.:
        // "auto · Gemini 4 Neon · medium" or "plan · Claude Sonnet 4 · high"
        if line.contains(" · ") {
            let segments = line.components(separatedBy: " · ")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty }
            if segments.count >= 2 {
                let modePrefixes: Set<String> = [
                    "auto", "plan", "fast", "ask", "agent", "edit", "chat", "normal", "bypass",
                ]
                let effortSuffixes: Set<String> = [
                    "low", "medium", "high", "max", "minimal", "off",
                ]
                if let first = segments.first, modePrefixes.contains(first) {
                    return true
                }
                if let last = segments.last, effortSuffixes.contains(last), segments.count >= 3 {
                    return true
                }
            }
        }

        return false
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

    private static let previewChromeSubstrings: [String] = [
        "esc to cancel",
        "esc to interrupt",
        "ctrl+c to cancel",
        "ctrl-c to cancel",
        "ctrl+c to interrupt",
        "ctrl-c to interrupt",
        "ctrl+c to stop",
        "ctrl-c to stop",
        "press esc",
        "↑/↓ navigate",
        "enter confirm",
        "enter to confirm",
        "enter to select",
        "? for shortcuts",
        "shift+tab",
    ]

    private static let thinkingPrefixSymbols: Set<Unicode.Scalar> = {
        var symbols = workingStatusSymbols
        symbols.formUnion("▾▸▼▶⌄".unicodeScalars)
        return symbols
    }()

    private static let pureThinkingFillerPhrases: Set<String> = [
        "thinking",
        "working",
        "reasoning",
        "planning",
        "waiting for response",
        "streaming response",
        "running command",
    ]

    /// Selects up to 2 meaningful conversation/tool lines for card previews, filtering out
    /// TUI chrome (bare/pinned prompts, interrupt & navigation hints) and pure thinking/spinner
    /// filler when substantive lines are available.
    private static func extractPreviewLines(from cleanLines: [String]) -> [String] {
        guard !cleanLines.isEmpty else { return [] }

        let nonChrome = cleanLines.filter { !isPreviewChromeLine($0) }
        let substantive = nonChrome.filter { !isPureThinkingOrSpinnerFillerLine($0) }

        if !substantive.isEmpty {
            return substantive.suffix(2).map(truncatePreviewLine)
        }
        if !nonChrome.isEmpty {
            return nonChrome.suffix(2).map(truncatePreviewLine)
        }
        return cleanLines.suffix(2).map(truncatePreviewLine)
    }

    private static func isPreviewChromeLine(_ line: String) -> Bool {
        if isPinnedInputPromptLine(line)
            || isBareExplicitAgentPrompt(line)
            || isPaginationFooterLine(line)
            || isSliderTrackLine(line)
        {
            return true
        }
        let lower = line.lowercased()
        return previewChromeSubstrings.contains { lower.contains($0) }
    }

    private static func isBareExplicitAgentPrompt(_ line: String) -> Bool {
        guard isExplicitAgentPrompt(line) else { return false }
        let lower = line.lowercased().trimmingCharacters(in: .whitespaces)
        let explicitPrefixes = ["claude>", "agy>", "codex>", "aider>", "opencode>", "goose>", "gemini>"]
        return explicitPrefixes.contains(lower)
    }

    private static func isPureThinkingOrSpinnerFillerLine(_ line: String) -> Bool {
        if isToolCallLine(line) {
            return false
        }

        let lower = line.lowercased()
        var trimmed = lower
        var hadLeadingSymbol = false
        while let first = trimmed.unicodeScalars.first,
              isThinkingPrefixSymbol(first) || CharacterSet.whitespaces.contains(first)
        {
            if isThinkingPrefixSymbol(first) {
                hadLeadingSymbol = true
            }
            trimmed.unicodeScalars.removeFirst()
        }

        if trimmed.isEmpty {
            return true
        }

        if trimmed.hasPrefix("thought for ") {
            return true
        }

        let hasEllipsis = trimmed.hasSuffix("...") || trimmed.hasSuffix("…")
        let hasTimer = hasElapsedTimer(lower)

        // Strip trailing tip/footer fragments and elapsed timers like "(4s)", "(1m 5s · 402 tokens)", or "7s".
        var core = trimmed
        for marker in ["└ tip:", "⎿ tip:", "tip:", "esc to cancel", "esc to interrupt"] {
            if let range = core.range(of: marker) {
                core = String(core[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
        }
        if let parenStart = core.lastIndex(of: "("), core.hasSuffix(")") {
            let inside = String(core[parenStart...])
            if hasElapsedTimer(inside) {
                core = String(core[..<parenStart]).trimmingCharacters(in: .whitespaces)
            }
        }
        core = stripTrailingBareElapsedTimer(core)
        while core.hasSuffix("…") || core.hasSuffix(".") {
            core.removeLast()
        }
        core = core.trimmingCharacters(in: .whitespaces)

        if core.isEmpty {
            return true
        }

        if pureThinkingFillerPhrases.contains(core) {
            return hadLeadingSymbol || hasEllipsis || hasTimer
        }

        // Single-word gerund status filler (e.g. "⠋ Thinking...", "✻ Churning…", "✻ Boondoggling… (1m 5s)").
        if !core.contains(where: \.isWhitespace),
           core.count >= 4,
           core.hasSuffix("ing"),
           core.allSatisfy({ $0.isLetter })
        {
            return hadLeadingSymbol || hasEllipsis || hasTimer
        }

        return false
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
            "do you trust",
            "trust this folder",
            "trust the contents",
            "requires permission",
            "↑/↓ navigate",
            "enter confirm",
            "enter to select",
            "use arrow keys",
            "select an option",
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

        // Menu option lines inside permission dialogs: "❯ 1. Yes" / "1. Yes" / "> Yes, I trust this folder"
        let strippedCursor = lower
            .trimmingCharacters(in: CharacterSet(charactersIn: "❯›>• "))
        if strippedCursor == "1. yes" || strippedCursor.hasPrefix("1. yes,") || strippedCursor == "1. allow" {
            return true
        }

        let hasCursorPrefix = lower.hasPrefix(">") || lower.hasPrefix("❯") || lower.hasPrefix("›")
        if hasCursorPrefix && (strippedCursor == "yes" || strippedCursor.hasPrefix("yes,") || strippedCursor.hasPrefix("yes ")) {
            return true
        }

        if containsPaginationFooter(line) {
            return true
        }

        return false
    }

    private static func containsPaginationFooter(_ line: String) -> Bool {
        guard !line.isEmpty else { return false }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        if let regex = paginationRangeRegex, regex.firstMatch(in: line, range: range) != nil {
            return true
        }
        if let regex = standalonePaginationRegex, regex.firstMatch(in: line, range: range) != nil {
            return true
        }
        return false
    }

    private static func isPaginationFooterLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = standalonePaginationRegex else { return false }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return regex.firstMatch(in: trimmed, range: range) != nil
    }

    private static func isSliderTrackLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return false }
        let sliderGlyphs: Set<Character> = ["●", "◎", "○", "◉", "◯", "◌"]
        let dashChars: Set<Character> = ["─", "━", "═", "-"]
        var hasSliderGlyph = false
        var dashCount = 0
        for ch in trimmed {
            if sliderGlyphs.contains(ch) {
                hasSliderGlyph = true
            } else if dashChars.contains(ch) {
                dashCount += 1
            } else if ch != " " && ch != "\t" {
                return false
            }
        }
        return hasSliderGlyph && dashCount >= 3
    }

    private static func focusHeadingText(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 48,
              let last = trimmed.last,
              last == "◂" || last == "◀" else {
            return nil
        }
        let cleaned = String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func selectBlockedPrompt(in tail: [String], matchedIndices: [Int]) -> String? {
        guard !matchedIndices.isEmpty else { return nil }

        // Prefer the most recent line that looks like the actual question/prompt
        // rather than a menu option like "1. Yes" or "Allow once".
        for idx in matchedIndices.reversed() {
            let line = tail[idx]
            if isPaginationFooterLine(line) || isSliderTrackLine(line) {
                continue
            }
            let lower = line.lowercased()
            if line.contains("?")
                || lower.contains("do you want to")
                || lower.contains("do you trust")
                || lower.contains("requires permission")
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

        // If only menu options, nav hints, or pagination footers matched, check above for a
        // focused TUI section heading (e.g. "Effort ◂") or clean question/prompt line.
        if let firstIdx = matchedIndices.first, firstIdx > 0 {
            let searchStart = max(0, firstIdx - 6)
            for idx in stride(from: firstIdx - 1, through: searchStart, by: -1) {
                if let heading = focusHeadingText(from: tail[idx]) {
                    return heading
                }
            }
            for idx in stride(from: firstIdx - 1, through: searchStart, by: -1) {
                let candidate = tail[idx]
                if candidate.isEmpty
                    || containsPaginationFooter(candidate)
                    || isSliderTrackLine(candidate)
                    || candidate.contains("▸")
                    || isPreviewChromeLine(candidate)
                {
                    continue
                }
                return candidate
            }
        }

        if let lastIdx = matchedIndices.last {
            let fallback = tail[lastIdx]
            if !containsPaginationFooter(fallback) && !isSliderTrackLine(fallback) {
                return fallback
            }
        }
        return nil
    }

    private static func detectTrailingQuestionPrompt(
        in tail: [String],
        lastPinnedPromptIndex: Int?
    ) -> String? {
        guard !tail.isEmpty else { return nil }

        var idx = tail.count - 1
        if let pinnedIdx = lastPinnedPromptIndex, pinnedIdx >= max(0, tail.count - 3) {
            idx = pinnedIdx - 1
        }

        // Skip any trailing pinned input prompts or explicit agent prompts.
        while idx >= 0 {
            let line = tail[idx]
            if isPinnedInputPromptLine(line) || isExplicitAgentPrompt(line) {
                idx -= 1
                continue
            }
            break
        }
        guard idx >= 0 else { return nil }

        // Skip trailing numbered choice items (e.g. "1. PostgreSQL", "2. SQLite") right below a question.
        while idx >= 0, isNumberedChoiceLine(tail[idx]) {
            idx -= 1
        }
        guard idx >= 0 else { return nil }

        let candidate = tail[idx]

        // Ignore user-echoed prompts, tool calls, tool outputs, and completion summaries.
        if candidate.hasPrefix("❯ ") || candidate.hasPrefix("› ")
            || isExplicitAgentPrompt(candidate)
            || isToolCallLine(candidate)
            || candidate.hasPrefix("⎿")
            || isCompletionSummaryLine(candidate)
        {
            return nil
        }

        if isNaturalLanguageQuestion(candidate) || isChoicePromptLine(candidate) {
            return candidate
        }

        return nil
    }

    private static func isNumberedChoiceLine(_ line: String) -> Bool {
        let stripped = line.trimmingCharacters(in: CharacterSet(charactersIn: "❯›>•-* "))
        guard !stripped.isEmpty else { return false }

        var idx = stripped.startIndex
        var digitCount = 0
        while idx < stripped.endIndex, stripped[idx].isNumber {
            digitCount += 1
            idx = stripped.index(after: idx)
            if digitCount > 2 { return false }
        }
        guard digitCount > 0, idx < stripped.endIndex else { return false }
        let delimiter = stripped[idx]
        guard delimiter == "." || delimiter == ")" else { return false }
        let afterDelimiter = stripped.index(after: idx)
        guard afterDelimiter < stripped.endIndex, stripped[afterDelimiter] == " " else { return false }
        let rest = stripped[stripped.index(after: afterDelimiter)...].trimmingCharacters(in: .whitespaces)
        return !rest.isEmpty
    }

    private static func isShortMenuChoiceLine(_ line: String) -> Bool {
        let stripped = line
            .trimmingCharacters(in: CharacterSet(charactersIn: "❯›>•-* "))
            .lowercased()
        guard !stripped.isEmpty, stripped.count <= 40 else { return false }
        let exactChoices: Set<String> = [
            "no", "deny", "cancel", "skip", "reject", "abort", "exit", "no, exit", "no, cancel",
        ]
        if exactChoices.contains(stripped) {
            return true
        }
        return stripped.hasPrefix("no, ") || stripped.hasPrefix("deny ")
    }

    private static func isNaturalLanguageQuestion(_ line: String) -> Bool {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        while let first = trimmed.first, first == "●" || first == "•" || first == "▸" || first == "◆" || first == "✦" {
            trimmed.removeFirst()
            trimmed = trimmed.trimmingCharacters(in: .whitespaces)
        }
        guard trimmed.hasSuffix("?"), trimmed.count >= 4 else { return false }

        // Reject space before `?` (e.g. ternary operator fragments like `foo ?`).
        let beforeQuestion = trimmed.index(before: trimmed.endIndex)
        if trimmed[trimmed.index(before: beforeQuestion)].isWhitespace {
            return false
        }

        let lower = trimmed.lowercased()

        // Reject common code declarations / expressions ending in `?` (e.g. `let x: String?`, `func f() -> Int?`).
        let codePrefixes = [
            "let ", "var ", "const ", "func ", "def ", "class ", "struct ", "enum ",
            "protocol ", "typealias ", "import ", "return ", "guard ", "public ",
            "private ", "internal ", "fileprivate ", "static ", "override ", "async ",
            "export ", "interface ", "type ",
        ]
        let hasCodePunctuation = trimmed.contains(":")
            || trimmed.contains("=")
            || trimmed.contains("->")
            || trimmed.contains("{")
            || trimmed.contains("}")
            || trimmed.contains(";")
        if hasCodePunctuation && codePrefixes.contains(where: { lower.hasPrefix($0) }) {
            return false
        }

        let tokens = trimmed.split(whereSeparator: \.isWhitespace)
        guard let lastToken = tokens.last else { return false }
        // Reject URLs or paths ending in `?` (e.g. `https://example.com/api?`).
        if lastToken.contains("://") || lastToken.contains("/") || lastToken.contains("=") || lastToken.contains(":") {
            return false
        }

        // Require at least 2 words containing letters.
        let alphabeticWordCount = tokens.filter { token in
            token.contains(where: \.isLetter)
        }.count
        return alphabeticWordCount >= 2
    }

    private static func isChoicePromptLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        let cues = [
            "let me know which",
            "which direction",
            "which option",
            "which approach",
            "pick a ",
            "choose one",
            "select one",
            "reply with",
        ]
        return cues.contains { lower.contains($0) }
    }

    private static func isStrongActiveWorkingLine(_ line: String) -> Bool {
        if line.unicodeScalars.contains(where: isSpinnerScalar) {
            return true
        }

        let lower = line.lowercased()
        let isInteractiveMenuHint = lower.contains("↑/↓")
            || lower.contains("enter confirm")
            || lower.contains("enter to select")
            || lower.contains("use arrow keys")

        if !isInteractiveMenuHint {
            let interruptAndProgressHints = [
                "esc to interrupt",
                "esc to cancel",
                "ctrl+c to cancel",
                "ctrl-c to cancel",
                "ctrl+c to interrupt",
                "ctrl-c to interrupt",
                "ctrl+c to stop",
                "ctrl-c to stop",
                "press esc",
                "waiting for response",
                "running command",
                "⎿ running",
            ]
            if interruptAndProgressHints.contains(where: { lower.contains($0) }) {
                return true
            }
        }

        // Strip leading spinner/bullet symbols and whitespace to check active status text.
        var trimmed = lower
        while let first = trimmed.unicodeScalars.first,
              isWorkingStatusSymbol(first) || CharacterSet.whitespaces.contains(first)
        {
            trimmed.unicodeScalars.removeFirst()
        }

        // Past-tense "Thought for Xs" is a weak signal, not a strong live working indicator.
        if trimmed.hasPrefix("thought for ") {
            return false
        }

        let startsWithSymbol = line.unicodeScalars.first.map(isWorkingStatusSymbol) ?? false
        let hasTimer = hasElapsedTimer(lower)
        if startsWithSymbol && hasTimer {
            return true
        }

        // Symbol-prefixed gerund ending in ellipsis (e.g. "✻ Churning…", "✶ Brewing…", "● Reading…", "▸ Running...").
        if startsWithSymbol && (trimmed.hasSuffix("…") || trimmed.hasSuffix("...")) {
            let firstWord = trimmed.prefix { $0.isLetter }
            if firstWord.count >= 4 && firstWord.hasSuffix("ing") {
                return true
            }
        }

        for verb in workingVerbs {
            if trimmed == verb || trimmed.hasPrefix("\(verb)…") || trimmed.hasPrefix("\(verb)...") {
                return true
            }
            if trimmed.hasPrefix("\(verb) ") {
                if startsWithSymbol || trimmed.hasSuffix("...") || trimmed.hasSuffix("…") || hasTimer {
                    return true
                }
            }
        }

        return false
    }

    private static func isActiveWorkingLine(_ line: String) -> Bool {
        if isStrongActiveWorkingLine(line) {
            return true
        }

        var trimmed = line.lowercased()
        while let first = trimmed.unicodeScalars.first,
              isWorkingStatusSymbol(first) || CharacterSet.whitespaces.contains(first)
        {
            trimmed.unicodeScalars.removeFirst()
        }

        return trimmed.hasPrefix("thought for ")
    }

    private static func isPinnedInputPromptLine(_ line: String) -> Bool {
        if line == "❯" || line == "›" || line == ">" {
            return true
        }
        guard line.hasPrefix("❯ ") || line.hasPrefix("› ") || line.hasPrefix("> ") else {
            return false
        }
        let rest = line.dropFirst().trimmingCharacters(in: .whitespaces).lowercased()
        if rest.isEmpty {
            return true
        }
        let placeholderPrefixes = [
            "type a message",
            "ask anything",
            "send a message",
            "enter a message",
            "enter a prompt",
            "type your message",
            "ask a question",
            "what would you like",
            "try \"",
            "type /",
            "message ",
        ]
        return placeholderPrefixes.contains { rest.hasPrefix($0) }
    }

    private static func hasElapsedTimer(_ lower: String) -> Bool {
        // Matches both parenthesized timers like "(4s)", "(12s)", "(1m 5s)", "(1m 5s · ...)"
        // and bare elapsed timers like "Running command... 7s", "Thinking... 4s", "Working... 1m 12s".
        let bytes = Array(lower.utf8)
        let count = bytes.count

        func isLeftBoundary(at index: Int) -> Bool {
            if index == 0 { return true }
            let prev = bytes[index - 1]
            if prev == UInt8(ascii: "(")
                || prev == UInt8(ascii: " ")
                || prev == UInt8(ascii: "\t")
                || prev == UInt8(ascii: ".")
            {
                return true
            }
            // Ellipsis `…` (UTF-8: 0xE2 0x80 0xA6)
            if index >= 3, bytes[index - 3] == 0xE2, bytes[index - 2] == 0x80, bytes[index - 1] == 0xA6 {
                return true
            }
            return false
        }

        func isRightBoundary(at index: Int) -> Bool {
            if index >= count { return true }
            let next = bytes[index]
            if next == UInt8(ascii: ")")
                || next == UInt8(ascii: " ")
                || next == UInt8(ascii: "\t")
                || next == UInt8(ascii: ",")
                || next == UInt8(ascii: ";")
                || next == UInt8(ascii: "|")
            {
                return true
            }
            // Middle dot `·` (UTF-8: 0xC2 0xB7)
            if index + 1 < count, bytes[index] == 0xC2, bytes[index + 1] == 0xB7 {
                return true
            }
            return false
        }

        var i = 0
        while i < count {
            if bytes[i] >= UInt8(ascii: "0"), bytes[i] <= UInt8(ascii: "9"), isLeftBoundary(at: i) {
                var j = i
                while j < count, bytes[j] >= UInt8(ascii: "0"), bytes[j] <= UInt8(ascii: "9") {
                    j += 1
                }
                let digitCount = j - i
                if (1...3).contains(digitCount), j < count {
                    if bytes[j] == UInt8(ascii: "s"), isRightBoundary(at: j + 1) {
                        return true
                    }
                    if bytes[j] == UInt8(ascii: "m") {
                        var k = j + 1
                        while k < count, bytes[k] == UInt8(ascii: " ") { k += 1 }
                        let secStart = k
                        while k < count, bytes[k] >= UInt8(ascii: "0"), bytes[k] <= UInt8(ascii: "9") {
                            k += 1
                        }
                        let secDigits = k - secStart
                        if (1...3).contains(secDigits), k < count, bytes[k] == UInt8(ascii: "s"), isRightBoundary(at: k + 1) {
                            return true
                        }
                    }
                }
                i = j
                continue
            }
            i += 1
        }
        return false
    }

    private static func stripTrailingBareElapsedTimer(_ text: String) -> String {
        var working = text.trimmingCharacters(in: .whitespaces)
        let tokens = working.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return working }

        func isUnitToken(_ token: String, unit: Character) -> Bool {
            guard token.hasSuffix(String(unit)), token.count >= 2, token.count <= 4 else { return false }
            return token.dropLast().allSatisfy(\.isNumber)
        }

        if tokens.count >= 2,
           isUnitToken(tokens[tokens.count - 1], unit: "s"),
           isUnitToken(tokens[tokens.count - 2], unit: "m")
        {
            working = tokens.dropLast(2).joined(separator: " ")
        } else if isUnitToken(tokens[tokens.count - 1], unit: "s") {
            working = tokens.dropLast(1).joined(separator: " ")
        }
        return working.trimmingCharacters(in: .whitespaces)
    }

    private static func isToolCallLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        if toolCallPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        if lower.contains("⎿ running") {
            return true
        }
        if line.hasPrefix("● ") || line.hasPrefix("▸ ") || line.hasPrefix("○ ") {
            let rest = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if let openParen = rest.firstIndex(of: "("), openParen > rest.startIndex {
                let name = rest[..<openParen]
                if name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }) {
                    return true
                }
            }
        }
        return false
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

        // Do not treat blocked/approval menu cursors ("❯ 1. Yes", "> Yes, I trust this folder") as a done prompt.
        if isBlockedLine(line) {
            return false
        }
        let lower = line.lowercased()
        if lower.hasPrefix("❯ 1.") || lower.hasPrefix("❯ 2.") || lower.hasPrefix("❯ 3.")
            || lower.hasPrefix("› 1.") || lower.hasPrefix("› 2.") || lower.hasPrefix("› 3.")
            || lower.hasPrefix("> 1.") || lower.hasPrefix("> 2.") || lower.hasPrefix("> 3.")
        {
            return false
        }

        // Standalone Claude / Antigravity / Codex prompt glyph.
        if line == "❯" || line.hasPrefix("❯ ") || line == "›" || line.hasPrefix("› ") {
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
            if line == "❯" || line.hasPrefix("❯ ") || line == "›" || line.hasPrefix("› ") {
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
