import Foundation

/// Kind of inline artifact cue detected in an AI agent transcript.
enum ArtifactHintKind: String, Equatable, Sendable, Hashable {
    case file
    case plan
    case previewURL
}

/// Structured block produced from cleaned `tmux capture-pane` transcript text.
enum AgentChatBlock: Identifiable, Equatable, Sendable {
    case userMessage(id: String, text: String)
    case assistantMessage(id: String, text: String)
    case thinking(id: String, summary: String, text: String)
    case toolActivity(id: String, summary: String, entries: [String])
    case artifactHint(id: String, kind: ArtifactHintKind, title: String, subtitle: String)

    var id: String {
        switch self {
        case .userMessage(let id, _),
             .assistantMessage(let id, _),
             .thinking(let id, _, _),
             .toolActivity(let id, _, _),
             .artifactHint(let id, _, _, _):
            return id
        }
    }
}

/// Segment inside an assistant message, separating prose, fenced/unfenced code blocks, and Markdown tables.
enum MarkdownSegment: Equatable, Sendable {
    case prose(String)
    case codeBlock(language: String?, code: String)
    case table(headers: [String], rows: [[String]])
}

/// Single selectable option extracted from an interactive TUI choice menu.
struct AgentChoiceOption: Identifiable, Equatable, Sendable {
    let number: Int
    let label: String
    let isSelected: Bool

    var id: Int { number }
}

/// Structured representation of an active interactive prompt or approval card.
struct AgentInteractiveQuestion: Equatable, Sendable {
    let prompt: String?
    let options: [AgentChoiceOption]
    let isApprovalPrompt: Bool
    let isNumbered: Bool
    let allowsMultipleSelection: Bool
    let usesCheckboxTUI: Bool
    let isHorizontalPicker: Bool
    let isInteractiveTUIPicker: Bool

    init(
        prompt: String?,
        options: [AgentChoiceOption],
        isApprovalPrompt: Bool,
        isNumbered: Bool = true,
        allowsMultipleSelection: Bool = false,
        usesCheckboxTUI: Bool = false,
        isHorizontalPicker: Bool = false,
        isInteractiveTUIPicker: Bool = false
    ) {
        self.prompt = prompt
        self.options = options
        self.isApprovalPrompt = isApprovalPrompt
        self.isNumbered = isNumbered
        self.allowsMultipleSelection = allowsMultipleSelection
        self.usesCheckboxTUI = usesCheckboxTUI
        self.isHorizontalPicker = isHorizontalPicker
        self.isInteractiveTUIPicker = isInteractiveTUIPicker
    }
}

/// Non-destructive action planned when the user taps Deny / Decline on `AgentDecisionCard`.
/// Never emits `Ctrl+C` (`C-c`), so denying or declining never kills the running agent conversation.
enum AgentDecisionDenyAction: Equatable, Sendable {
    case selectOption(AgentChoiceOption)
    case sendText(String)
    case sendEscape
}

/// Pure, unit-testable parser that converts cleaned `tmux capture-pane` output from
/// Claude Code, Codex, Antigravity, Gemini CLI, etc. into chat-first blocks and interactive decision cards.
enum AgentTranscriptParser {
    private static let toolCallPrefixes: [String] = [
        "Read(",
        "Edit(",
        "Write(",
        "Bash(",
        "Update(",
        "Search(",
        "Grep(",
        "Glob(",
        "MultiEdit(",
        "NotebookEdit(",
        "WebFetch(",
        "WebSearch(",
        "Task(",
        "Agent(",
    ]

    private static let toolLeadingSymbols: Set<Character> = [
        "✓",
        "✔",
        "✗",
        "⏺",
        "●",
        "⎿",
        "↳",
    ]

    private static let toolLinePrefixes: [String] = [
        "$ ",
        "diff --git",
        "@@ ",
        "Running ",
        "Testing ",
        "Building ",
        "Compiling ",
        "Installing ",
        "Fetching ",
    ]

    private static let planFilenames: Set<String> = [
        "task.md",
        "implementation_plan.md",
        "walkthrough.md",
        "plan.md",
        "spec.md",
        "design.md",
        "todo.md",
    ]

    private static let approvalKeywords: [String] = [
        "allow",
        "approve",
        "proceed",
        "confirm",
        "permission",
        "trust",
        "[y/n]",
        "(y/n)",
        "[y/n/a]",
        "yes/no",
    ]

    private static let choicePrefixes: [String] = [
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

    private static let unnumberedChoicePrefixes: [String] = [
        "yes",
        "no",
        "allow",
        "deny",
        "trust",
        "approve",
        "cancel",
        "continue",
        "skip",
        "accept",
        "reject",
        "always",
        "once",
        "exit",
    ]

    private static let navigationHintSubstrings: [String] = [
        "↑/↓",
        "up/down",
        "←/→",
        "left/right",
        "enter confirm",
        "enter to confirm",
        "enter to select",
        "press 1-",
        "space to select",
        "space to toggle",
        "space toggle",
    ]

    private static let paginationRangeRegex = try? NSRegularExpression(
        pattern: #"\[\s*\d+\s*[-–]\s*\d+\s+of\s+\d+(?:\s+\w+)?\s*\]"#,
        options: [.caseInsensitive]
    )

    private static let standalonePaginationRegex = try? NSRegularExpression(
        pattern: #"^(?:\[\s*\d+\s*[-–]\s*\d+\s+of\s+\d+(?:\s+\w+)?\s*\]|[\(\[]\s*\d+\s*/\s*\d+\s*[\)\]])$"#,
        options: [.caseInsensitive]
    )

    private static let tuiCursorChars: Set<Character> = [
        "❯", "›", ">", "▸", "▹", "▶",
    ]

    private static let horizontalTUICursorChars: Set<Character> = [
        "▸", "▹", "▶", "❯", "›",
    ]

    private static let knownHorizontalOptionTokens: Set<String> = [
        "off", "none", "minimal", "low", "med", "medium", "high", "xhigh",
        "max", "auto", "fast", "balanced", "deep", "on", "default",
    ]

    private static let toolCallInvocationRegex = try? NSRegularExpression(
        pattern: #"^[A-Za-z_][A-Za-z0-9_]*\("#
    )

    private static let multiSelectNavHintSubstrings: [String] = [
        "space to select",
        "space to toggle",
        "space toggle",
        "multi-select",
    ]

    private static let multiSelectQuestionCues: [String] = [
        "select all that apply",
        "check all that apply",
        "choose all that apply",
        "all that apply",
        "one or more",
        "which ones",
        "select multiple",
        "choose multiple",
        "pick any",
        "select any",
        "choose any",
        "multiple options",
        "multiple choices",
        "as many as",
    ]

    private static let questionChoiceCues: [String] = [
        "which ",
        "would you like",
        "do you want",
        "want me to",
        "let me know which",
        "let me know what",
        "choose ",
        "select ",
        "pick ",
        "prefer",
        "what would you",
        "how would you",
        "should i ",
        "should we ",
        "shall i ",
        "shall we ",
        "which direction",
        "which option",
        "which approach",
        "reply with",
        "tell me which",
    ]

    // MARK: - Transcript Block Parsing

    /// Parses cleaned transcript text into structured `AgentChatBlock` values.
    static func parse(_ transcript: String) -> [AgentChatBlock] {
        let normalized = transcript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [AgentChatBlock] = []
        var blockCounter = 0

        var pendingUserLines: [String] = []
        var pendingUserLastRawLength = 0
        var pendingUserUsedIndentation = false
        var pendingAssistantLines: [String] = []
        var pendingThinkingLines: [String] = []
        var pendingThinkingDuration: String?
        var pendingThinkingHeaderFallback: String?
        var pendingThinkingAllowsUnindentedBody = false
        var pendingThinkingUsedIndentation = false
        var sawBlankLineInThinking = false
        var inThinkingTag = false
        var pendingToolEntries: [String] = []
        var sawBlankLineInToolRun = false
        var seenArtifactKeys: Set<String> = []
        var turnArtifactCount = 0
        let maxArtifactsPerTurn = 3
        var inCodeFence = false
        var previousLineWasWrappedStatusFooter = false

        func nextID(_ prefix: String) -> String {
            defer { blockCounter += 1 }
            return "\(prefix)-\(blockCounter)"
        }

        var hasActiveThinking: Bool {
            inThinkingTag || !pendingThinkingLines.isEmpty || pendingThinkingHeaderFallback != nil
        }

        func appendArtifacts(from sourceLines: [String]) {
            guard turnArtifactCount < maxArtifactsPerTurn else { return }
            let hints = extractArtifactHints(from: sourceLines)
            for hint in hints {
                guard turnArtifactCount < maxArtifactsPerTurn else { break }
                let dedupeKey = "\(hint.kind.rawValue)::\(hint.subtitle.lowercased())"
                guard seenArtifactKeys.insert(dedupeKey).inserted else { continue }
                blocks.append(
                    .artifactHint(
                        id: nextID("artifact"),
                        kind: hint.kind,
                        title: hint.title,
                        subtitle: hint.subtitle
                    )
                )
                turnArtifactCount += 1
            }
        }

        func flushUser() {
            guard !pendingUserLines.isEmpty else { return }
            let joined = joinWrappedUserPromptLines(pendingUserLines)
            pendingUserLines.removeAll(keepingCapacity: true)
            pendingUserLastRawLength = 0
            pendingUserUsedIndentation = false
            guard !joined.isEmpty else { return }
            blocks.append(.userMessage(id: nextID("user"), text: joined))
        }

        func flushThinking() {
            let trimmedLines = trimBlankBoundaryLines(pendingThinkingLines)
            let duration = pendingThinkingDuration
            let fallback = pendingThinkingHeaderFallback
            pendingThinkingLines.removeAll(keepingCapacity: true)
            pendingThinkingDuration = nil
            pendingThinkingHeaderFallback = nil
            pendingThinkingAllowsUnindentedBody = false
            pendingThinkingUsedIndentation = false
            sawBlankLineInThinking = false
            inThinkingTag = false

            if trimmedLines.isEmpty {
                guard let fallback, !fallback.isEmpty else { return }
                let summary = summarizeThinking(lines: [fallback], duration: duration)
                blocks.append(.thinking(id: nextID("thinking"), summary: summary, text: fallback))
                return
            }

            let summary = summarizeThinking(lines: trimmedLines, duration: duration)
            let cleanedText = trimmedLines.joined(separator: "\n")
            blocks.append(.thinking(id: nextID("thinking"), summary: summary, text: cleanedText))
        }

        func flushAssistant() {
            let trimmed = trimBlankBoundaryLines(pendingAssistantLines)
            pendingAssistantLines.removeAll(keepingCapacity: true)
            guard !trimmed.isEmpty else { return }
            let joinedLines = joinWrappedAssistantPathLines(trimmed)
            let text = joinedLines.joined(separator: "\n")
            blocks.append(.assistantMessage(id: nextID("assistant"), text: text))
            appendArtifacts(from: joinedLines)
        }

        func flushTools() {
            guard !pendingToolEntries.isEmpty else { return }
            let entries = pendingToolEntries
            pendingToolEntries.removeAll(keepingCapacity: true)
            sawBlankLineInToolRun = false
            let summary = summarizeToolEntries(entries)
            blocks.append(.toolActivity(id: nextID("tool"), summary: summary, entries: entries))
            appendArtifacts(from: entries)
        }

        for (lineIndex, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Track fenced code blocks inside assistant messages so code lines
            // (e.g. `$ npm test` or `> quote`) are never split into tool/user/thinking blocks.
            if !inThinkingTag && trimmed.hasPrefix("```") {
                flushUser()
                flushThinking()
                flushTools()
                inCodeFence.toggle()
                pendingAssistantLines.append(line)
                continue
            }

            if inCodeFence {
                pendingAssistantLines.append(line)
                continue
            }

            // Inside an explicit `<thinking>...</thinking>` tag block, absorb lines until `</thinking>`.
            if inThinkingTag {
                if let closeRange = line.range(of: "</thinking>", options: [.caseInsensitive]) {
                    let beforeClose = String(line[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if !beforeClose.isEmpty {
                        pendingThinkingLines.append(beforeClose)
                    }
                    flushThinking()
                    let afterClose = String(line[closeRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !afterClose.isEmpty {
                        pendingAssistantLines.append(afterClose)
                    }
                } else {
                    pendingThinkingLines.append(trimmed.isEmpty ? "" : stripThinkingContinuationIndent(line))
                }
                continue
            }

            // Preserve table horizontal rules (e.g. `───┼───`, `├───┼───┤`, `---|---`) when adjacent
            // to pipe/bar-delimited table rows so table boundaries survive transcript parsing.
            if isTableHorizontalRule(trimmed) && hasAdjacentPipeDelimitedLine(at: lineIndex, in: lines) {
                flushUser()
                flushThinking()
                flushTools()
                pendingAssistantLines.append(line)
                continue
            }

            // Skip TUI chrome, boxed banners, spinners, status footers, and shell login preambles.
            if isTUINoiseLine(trimmed) {
                flushUser()
                previousLineWasWrappedStatusFooter = isWrappedModeModelStatusFooterPrefix(trimmed)
                continue
            }

            // Skip a wrapped effort-level continuation line (e.g. standalone `medium` / `high` / `low`
            // immediately following `auto · Gemini Neon ·`).
            if previousLineWasWrappedStatusFooter {
                previousLineWasWrappedStatusFooter = false
                if isStandaloneEffortToken(trimmed) {
                    continue
                }
            }

            // Blank line: end any buffered user prompt, preserve paragraph breaks inside assistant prose,
            // keep an active tool run open so consecutive tool steps collapse into one pill,
            // and mark a potential boundary for active thinking blocks.
            if trimmed.isEmpty {
                flushUser()
                if hasActiveThinking {
                    sawBlankLineInThinking = true
                    if !pendingThinkingLines.isEmpty {
                        pendingThinkingLines.append("")
                    }
                    continue
                }
                if !pendingAssistantLines.isEmpty {
                    pendingAssistantLines.append("")
                }
                if !pendingToolEntries.isEmpty {
                    sawBlankLineInToolRun = true
                }
                continue
            }

            // 0. Thinking / reasoning header cue.
            if let header = parseThinkingHeader(from: trimmed) {
                flushUser()
                if !hasActiveThinking {
                    flushTools()
                    flushAssistant()
                } else if header.opensTag {
                    flushThinking()
                }

                sawBlankLineInThinking = false
                if let duration = header.duration, pendingThinkingDuration == nil {
                    pendingThinkingDuration = duration
                }
                if let body = header.inlineBody, !body.isEmpty {
                    pendingThinkingLines.append(body)
                } else if pendingThinkingHeaderFallback == nil, let fallback = header.fallbackText {
                    pendingThinkingHeaderFallback = fallback
                }

                if header.closesTagInline || (!header.allowsUnindentedBody && !header.opensTag) {
                    flushThinking()
                } else if header.opensTag {
                    inThinkingTag = true
                } else if header.allowsUnindentedBody {
                    pendingThinkingAllowsUnindentedBody = true
                }
                continue
            }

            // 1. User prompt line (excluding interactive choice menu lines like `❯ 1. Yes`).
            if let userText = extractUserPrompt(from: trimmed) {
                flushUser()
                flushThinking()
                flushTools()
                flushAssistant()
                turnArtifactCount = 0
                pendingUserLines = [userText]
                pendingUserLastRawLength = rawVisualLineLength(line)
                pendingUserUsedIndentation = false
                continue
            }

            // Ignore bare empty prompt markers like `❯` or `›` sitting at the bottom of the pane.
            if isBarePromptMarker(trimmed) {
                flushUser()
                continue
            }

            // 2. Tool / command activity line.
            if isToolActivityLine(trimmed) {
                flushUser()
                flushThinking()
                flushAssistant()
                sawBlankLineInToolRun = false
                pendingToolEntries.append(trimmed)
                continue
            }

            // 1b. Contiguous wrapped continuation lines belonging to the active user prompt.
            if !pendingUserLines.isEmpty {
                if isUserPromptContinuationLine(
                    rawLine: line,
                    trimmed: trimmed,
                    lineIndex: lineIndex,
                    in: lines,
                    pendingUserLines: pendingUserLines,
                    lastRawLineLength: pendingUserLastRawLength,
                    usedIndentation: pendingUserUsedIndentation
                ) {
                    if line.hasPrefix(" ") || line.hasPrefix("\t") {
                        pendingUserUsedIndentation = true
                    }
                    pendingUserLines.append(trimmed)
                    pendingUserLastRawLength = rawVisualLineLength(line)
                    continue
                }
                flushUser()
            }

            // 2a. Contiguous thinking continuation lines.
            if hasActiveThinking {
                if sawBlankLineInThinking && !inThinkingTag {
                    flushThinking()
                } else {
                    let isIndented = line.hasPrefix("  ") || line.hasPrefix("\t")
                    if isIndented {
                        sawBlankLineInThinking = false
                        pendingThinkingUsedIndentation = true
                        pendingThinkingLines.append(stripThinkingContinuationIndent(line))
                        continue
                    }
                    if !sawBlankLineInThinking && pendingThinkingAllowsUnindentedBody && !pendingThinkingUsedIndentation {
                        pendingThinkingLines.append(trimmed)
                        continue
                    }
                    flushThinking()
                }
            }

            // 2b. Indented tool output & diff/build/test log lines while inside a tool run.
            if !pendingToolEntries.isEmpty,
               isToolContinuationLine(rawLine: line, trimmed: trimmed, afterBlankLine: sawBlankLineInToolRun) {
                sawBlankLineInToolRun = false
                let entryText = (line.hasPrefix("  ") || line.hasPrefix("\t")) ? line : trimmed
                pendingToolEntries.append(entryText)
                continue
            }

            // 3. Regular assistant prose line.
            flushTools()
            pendingAssistantLines.append(line)
        }

        flushUser()
        flushThinking()
        flushTools()
        flushAssistant()

        return deduplicateAdjacentAssistantBlocks(coalesceAdjacentToolBlocks(blocks))
    }

    // MARK: - Markdown Fenced & Unfenced Code Splitting

    private static let unambiguousCodePrefixes: [String] = [
        "export ",
        "const ",
        "func ",
        "function ",
        "async ",
        "if (",
        "else if (",
        "else {",
        "} else",
        "for (",
        "while (",
        "switch (",
        "struct ",
        "enum ",
        "protocol ",
        "extension ",
        "def ",
        "try {",
        "catch (",
        "} catch",
        "guard ",
    ]

    private static let proseAdjacentCodePrefixes: [String] = [
        "public ",
        "private ",
        "static ",
        "throw ",
        "await ",
    ]

    private static let codePunctuationChars: Set<Character> = [
        "(", ")", "{", "}", "[", "]", ";", ".", "=", "\"", "'", "`",
        "!", "?", ":", "+", "-", "*", "/", "<", ">", "&", "|",
    ]

    private static let structuralOnlyChars: Set<Character> = [
        "{", "}", "[", "]", "(", ")", ",", ";", " ", "\t",
    ]

    private static let propertyKeyColonRegex = try? NSRegularExpression(
        pattern: #"^[A-Za-z_$][A-Za-z0-9_$-]*\s*:"#
    )

    private static let jsonQuotedKeyColonRegex = try? NSRegularExpression(
        pattern: #"^"[^"]+"\s*:"#
    )

    private static let shorthandPropertyRegex = try? NSRegularExpression(
        pattern: #"^[A-Za-z_$][A-Za-z0-9_$]*,$"#
    )

    private static let numberedListPrefixRegex = try? NSRegularExpression(
        pattern: #"^\d+[.)]\s+"#
    )

    /// Splits assistant message text into ordered `.prose` and `.codeBlock` segments,
    /// supporting both explicit ```` ``` ```` fenced blocks and automatic unfenced code detection.
    static func splitMarkdownSegments(_ text: String) -> [MarkdownSegment] {
        guard !text.isEmpty else { return [] }

        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var segments: [MarkdownSegment] = []
        var proseLines: [String] = []
        var codeLines: [String] = []
        var currentLanguage: String?
        var inCodeFence = false

        func flushProse() {
            let trimmed = trimBlankBoundaryLines(proseLines)
            proseLines.removeAll(keepingCapacity: true)
            guard !trimmed.isEmpty else { return }
            segments.append(contentsOf: splitTablesProseAndUnfencedCode(trimmed))
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !inCodeFence {
                    flushProse()
                    let langToken = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    currentLanguage = langToken.isEmpty ? nil : langToken
                    inCodeFence = true
                } else {
                    segments.append(.codeBlock(language: currentLanguage, code: codeLines.joined(separator: "\n")))
                    codeLines.removeAll(keepingCapacity: true)
                    currentLanguage = nil
                    inCodeFence = false
                }
            } else if inCodeFence {
                codeLines.append(line)
            } else {
                proseLines.append(line)
            }
        }

        if inCodeFence {
            // Unclosed code fence (e.g., streaming response): still emit as code block.
            segments.append(.codeBlock(language: currentLanguage, code: codeLines.joined(separator: "\n")))
        } else {
            flushProse()
        }

        return segments
    }

    /// Returns `true` when `rawLine` exhibits unambiguous programming language syntax
    /// (statements, declarations, structural brackets/braces, or JS/JSON/Swift property-value lines)
    /// while rejecting normal English prose, markdown headings, bullets, and numbered lists.
    static func isUnfencedCodeLine(_ rawLine: String) -> Bool {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }

        // Reject Markdown headings, bullets, and numbered list items.
        if trimmed.hasPrefix("# ") || trimmed.hasPrefix("## ") || trimmed.hasPrefix("### ") {
            return false
        }
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
            return false
        }
        if matchesWholeOrPrefix(numberedListPrefixRegex, in: trimmed) {
            return false
        }

        // Comment lines.
        if trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*/") {
            return true
        }

        // Pure structural bracket/brace lines (e.g., `{`, `}`, `});`, `},`, `};`, `],`, `];`, `);`, `),`).
        if trimmed.allSatisfy({ structuralOnlyChars.contains($0) })
            && trimmed.contains(where: { "{}[]()".contains($0) })
        {
            return true
        }

        // Single-line object/block literal (e.g., `{ status: 503 }`, `{ email: fromEmail },`).
        if trimmed.hasPrefix("{")
            && (trimmed.hasSuffix("}") || trimmed.hasSuffix("},") || trimmed.hasSuffix("};"))
        {
            return true
        }

        if trimmed == "return;" {
            return true
        }

        // Unambiguous statement & declaration prefixes.
        if unambiguousCodePrefixes.contains(where: { trimmed.hasPrefix($0) }) {
            return true
        }

        // Prose-adjacent keywords guarded against English sentences (e.g., "return to the app", "let me know").
        if trimmed.hasPrefix("return ") {
            let rest = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty && (!rest.contains(" ") || rest.contains(where: { codePunctuationChars.contains($0) })) {
                return true
            }
        }

        if trimmed.hasPrefix("let ") || trimmed.hasPrefix("var ") {
            let rest = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            if rest.contains("=") || rest.contains(":") || rest.contains("{") || rest.contains("[") || rest.hasSuffix(";") {
                return true
            }
        }

        if trimmed.hasPrefix("import ") {
            let rest = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty
                && (!rest.contains(" ")
                    || rest.contains("{")
                    || rest.contains("*")
                    || rest.contains(" from ")
                    || rest.contains("\"")
                    || rest.contains("'")
                    || rest.hasSuffix(";"))
            {
                return true
            }
        }

        if trimmed.hasPrefix("case ") {
            if trimmed.hasSuffix(":")
                || trimmed.contains(".")
                || trimmed.contains("(")
                || trimmed.contains("\"")
                || trimmed.contains("'")
            {
                return true
            }
        }

        if trimmed.hasPrefix("class ") {
            let rest = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            if rest.contains("{")
                || rest.contains(":")
                || rest.contains("(")
                || rest.contains(" extends ")
                || rest.contains(" implements ")
            {
                return true
            }
        }

        for prefix in proseAdjacentCodePrefixes where trimmed.hasPrefix(prefix) {
            let rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if rest.contains(where: { codePunctuationChars.contains($0) })
                || unambiguousCodePrefixes.contains(where: { rest.hasPrefix($0) })
                || rest.hasPrefix("let ")
                || rest.hasPrefix("var ")
                || rest.hasPrefix("class ")
                || rest.hasPrefix("new ")
            {
                return true
            }
        }

        // Statements ending with `;`, ` {`, `({`, `([`, or `=>`.
        if trimmed.hasSuffix(";")
            || trimmed.hasSuffix(" {")
            || trimmed.hasSuffix("({")
            || trimmed.hasSuffix("([")
            || trimmed.hasSuffix("=>")
        {
            return true
        }

        // JSON quoted property lines (e.g., `"error": "Direct form...",`).
        if matchesWholeOrPrefix(jsonQuotedKeyColonRegex, in: trimmed) {
            return true
        }

        // JS/Swift object property-value lines (e.g., `from: { email: fromEmail },`, `status: 503,`, `error: "...",`).
        if matchesWholeOrPrefix(propertyKeyColonRegex, in: trimmed) {
            if trimmed.hasSuffix(",") || trimmed.hasSuffix(";") || trimmed.hasSuffix("{") || trimmed.hasSuffix("[") {
                return true
            }
            if let colonIndex = trimmed.firstIndex(of: ":"),
               let firstChar = trimmed.first,
               firstChar.isLowercase || firstChar == "_" || firstChar == "$"
            {
                let value = String(trimmed[trimmed.index(after: colonIndex)...])
                    .trimmingCharacters(in: .whitespaces)
                if value.hasPrefix("\"")
                    || value.hasPrefix("'")
                    || value.hasPrefix("`")
                    || value.hasPrefix("{")
                    || value.hasPrefix("[")
                    || value == "true"
                    || value == "false"
                    || value == "null"
                    || value == "undefined"
                    || Double(value) != nil
                {
                    return true
                }
            }
        }

        // Shorthand JS object property lines (e.g., `subject,`).
        if matchesWholeOrPrefix(shorthandPropertyRegex, in: trimmed) {
            return true
        }

        // Quoted string array/argument elements ending with `,`.
        if (trimmed.hasPrefix("\"") || trimmed.hasPrefix("'") || trimmed.hasPrefix("`"))
            && trimmed.hasSuffix(",")
        {
            return true
        }

        return false
    }

    /// Infers a syntax-highlighting language tag for an unfenced code block.
    static func inferCodeLanguage(from lines: [String]) -> String? {
        let trimmedLines = lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !trimmedLines.isEmpty else { return "code" }

        let joined = trimmedLines.joined(separator: "\n")

        // Swift signals
        if trimmedLines.contains(where: {
            $0.hasPrefix("func ")
                || $0.hasPrefix("struct ")
                || $0.hasPrefix("guard let")
                || $0.hasPrefix("protocol ")
                || $0.hasPrefix("extension ")
                || $0.hasPrefix("import SwiftUI")
                || $0.hasPrefix("import Foundation")
        }) || joined.contains("var body: some View") || joined.contains("guard let ") {
            return "swift"
        }

        // TypeScript signals
        if trimmedLines.contains(where: { $0.hasPrefix("interface ") || $0.hasPrefix("export interface ") })
            || joined.contains(": string")
            || joined.contains(": number")
            || joined.contains(": boolean")
            || joined.contains(": Promise<")
        {
            return "typescript"
        }

        // JavaScript signals
        if joined.contains("export default")
            || trimmedLines.contains(where: {
                $0.hasPrefix("const ")
                    || $0.hasPrefix("function ")
                    || $0.hasPrefix("async function ")
                    || $0.hasPrefix("async fetch")
                    || $0.hasPrefix("export const ")
                    || $0.hasPrefix("export async ")
                    || $0.hasPrefix("export function ")
            })
            || joined.contains("async fetch")
            || joined.contains("new URL(")
            || joined.contains("===")
            || joined.contains("!==")
            || joined.contains("=>")
            || joined.contains("Response.json")
            || joined.contains("console.log")
        {
            return "javascript"
        }

        // Python signals
        if trimmedLines.contains(where: {
            $0.hasPrefix("def ")
                || $0.hasPrefix("elif ")
                || $0.hasPrefix("if __name__ ==")
        }) {
            return "python"
        }

        // JSON signals: pure `{` / `[` + `"key":` blocks without code keywords.
        let hasJSONKey = trimmedLines.contains(where: { matchesWholeOrPrefix(jsonQuotedKeyColonRegex, in: $0) })
        let hasBraceOrBracket = trimmedLines.contains(where: { $0.hasPrefix("{") || $0.hasPrefix("[") })
        let hasImperativeKeyword = trimmedLines.contains(where: {
            $0.hasPrefix("const ") || $0.hasPrefix("let ") || $0.hasPrefix("var ")
                || $0.hasPrefix("return ") || $0.hasPrefix("export ") || $0.hasPrefix("import ")
        })
        if hasJSONKey && hasBraceOrBracket && !hasImperativeKeyword {
            return "json"
        }

        return "code"
    }

    private static let tableJunctionChars: Set<Character> = [
        "┼", "┬", "┴", "╬", "╦", "╩", "╪", "╫",
    ]

    private static let tableBoxBorderOnlyChars: Set<Character> = [
        "─", "━", "═", "┼", "┬", "┴", "╬", "╦", "╩", "╪", "╫",
        "├", "┤", "╠", "╣", "┌", "┐", "└", "┘", "╭", "╮", "╰", "╯",
        "╔", "╗", "╚", "╝", "│", "┃", "|", "-", "=", ":", " ", "\t",
    ]

    /// Returns `true` for a horizontal table rule containing column junctions (`┼`, `┬`, `┴`, `╬`, ...)
    /// or a GFM pipe separator row (`| --- | --- |` or `---|---`).
    private static func isTableHorizontalRule(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty else { return false }
        if trimmed.allSatisfy({ tableBoxBorderOnlyChars.contains($0) })
            && trimmed.contains(where: { tableJunctionChars.contains($0) })
            && trimmed.contains(where: { $0 == "─" || $0 == "━" || $0 == "═" || $0 == "-" || $0 == "=" })
        {
            return true
        }
        if let cells = splitTableRowCells(trimmed), isPureSeparatorRow(cells) {
            return true
        }
        return false
    }

    private static func hasAdjacentPipeDelimitedLine(at index: Int, in lines: [String]) -> Bool {
        if index > 0 {
            for prevIdx in stride(from: index - 1, through: max(0, index - 2), by: -1) {
                let candidate = lines[prevIdx].trimmingCharacters(in: .whitespaces)
                if candidate.isEmpty { break }
                if splitTableRowCells(candidate) != nil {
                    return true
                }
            }
        }
        if index + 1 < lines.count {
            for nextIdx in (index + 1)..<min(lines.count, index + 3) {
                let candidate = lines[nextIdx].trimmingCharacters(in: .whitespaces)
                if candidate.isEmpty { break }
                if splitTableRowCells(candidate) != nil {
                    return true
                }
            }
        }
        return false
    }

    /// Splits non-fenced lines into `.table`, `.codeBlock` (unfenced), and `.prose` segments.
    private static func splitTablesProseAndUnfencedCode(_ lines: [String]) -> [MarkdownSegment] {
        var result: [MarkdownSegment] = []
        var pendingLines: [String] = []

        func flushPending() {
            let trimmed = trimBlankBoundaryLines(pendingLines)
            pendingLines.removeAll(keepingCapacity: true)
            guard !trimmed.isEmpty else { return }
            result.append(contentsOf: splitProseAndUnfencedCode(trimmed))
        }

        var i = 0
        while i < lines.count {
            if let (tableSegment, consumedCount) = extractTableSegment(startingAt: i, in: lines) {
                flushPending()
                result.append(tableSegment)
                i += consumedCount
                continue
            }
            pendingLines.append(lines[i])
            i += 1
        }

        flushPending()
        return result
    }

    /// Attempts to extract a Markdown or terminal-wrapped CLI table starting at `startIndex`.
    /// Requires a consistent column count (`>= 2`) and at least 2 logical rows (header + >= 1 data row).
    private static func extractTableSegment(
        startingAt startIndex: Int,
        in lines: [String]
    ) -> (segment: MarkdownSegment, consumedCount: Int)? {
        var cursor = startIndex
        var candidateLines: [String] = []

        while cursor < lines.count {
            let raw = lines[cursor]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { break }
            if isTableHorizontalRule(trimmed) || splitTableRowCells(raw) != nil {
                candidateLines.append(raw)
                cursor += 1
            } else {
                break
            }
        }

        guard candidateLines.count >= 2 else { return nil }

        var headers: [String]?
        var dataRows: [[String]] = []
        var columnCount: Int?
        var pastHeaderSeparator = false
        var consumed = 0

        for raw in candidateLines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            if isTableHorizontalRule(trimmed) {
                if headers != nil {
                    pastHeaderSeparator = true
                }
                consumed += 1
                continue
            }

            guard let cells = splitTableRowCells(raw) else {
                break
            }

            if isPureSeparatorRow(cells) {
                if headers != nil {
                    pastHeaderSeparator = true
                }
                consumed += 1
                continue
            }

            if let expectedColumns = columnCount {
                guard cells.count == expectedColumns else {
                    break
                }
            } else {
                guard cells.count >= 2, cells.contains(where: { !$0.isEmpty }) else {
                    return nil
                }
                columnCount = cells.count
            }

            if headers == nil {
                headers = cells
                consumed += 1
                continue
            }

            if cells[0].isEmpty {
                if !dataRows.isEmpty {
                    let lastIndex = dataRows.count - 1
                    for col in 1..<cells.count where !cells[col].isEmpty {
                        dataRows[lastIndex][col] = joinWrappedTableCell(
                            dataRows[lastIndex][col],
                            continuation: cells[col]
                        )
                    }
                    consumed += 1
                    continue
                } else if !pastHeaderSeparator, var currentHeaders = headers {
                    for col in 1..<cells.count where !cells[col].isEmpty {
                        currentHeaders[col] = joinWrappedTableCell(
                            currentHeaders[col],
                            continuation: cells[col]
                        )
                    }
                    headers = currentHeaders
                    consumed += 1
                    continue
                }
            }

            dataRows.append(cells)
            consumed += 1
        }

        guard let finalHeaders = headers,
              finalHeaders.count >= 2,
              !dataRows.isEmpty,
              consumed >= 2 else {
            return nil
        }

        return (.table(headers: finalHeaders, rows: dataRows), consumed)
    }

    /// Splits a single table row across unescaped `|` (not `||`) or `│`/`┃` separators outside backtick spans.
    /// Returns `nil` for non-table lines, shell commands, code statements, or rows with fewer than 2 columns.
    static func splitTableRowCells(_ rawLine: String) -> [String]? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        // Reject shell commands, comments, headings, blockquotes, and obvious code control lines.
        if trimmed.hasPrefix("$ ")
            || trimmed.hasPrefix("//")
            || trimmed.hasPrefix("#")
            || trimmed.hasPrefix("> ")
            || trimmed.hasPrefix("if ")
            || trimmed.hasPrefix("if(")
            || trimmed.hasPrefix("guard ")
            || trimmed.hasPrefix("while ")
        {
            return nil
        }

        let chars = Array(trimmed)
        var separatorIndices: [Int] = []
        var inBacktick = false

        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            if ch == "\\" && idx + 1 < chars.count {
                idx += 2
                continue
            }
            if ch == "`" {
                inBacktick.toggle()
                idx += 1
                continue
            }
            if !inBacktick {
                if ch == "│" || ch == "┃" {
                    separatorIndices.append(idx)
                } else if ch == "|" {
                    let prevIsPipe = idx > 0 && chars[idx - 1] == "|"
                    let nextIsPipe = idx + 1 < chars.count && chars[idx + 1] == "|"
                    if !prevIsPipe && !nextIsPipe {
                        separatorIndices.append(idx)
                    }
                }
            }
            idx += 1
        }

        guard !separatorIndices.isEmpty else { return nil }

        var rawCells: [String] = []
        var start = 0
        for sep in separatorIndices {
            rawCells.append(String(chars[start..<sep]))
            start = sep + 1
        }
        rawCells.append(String(chars[start..<chars.count]))

        // Strip optional outer pipes only when the row is actually bordered on both ends
        // (e.g. `| Col 1 | Col 2 |` or `│ Col 1 │ Col 2 │`). For unbordered CLI tables,
        // a leading pipe after whitespace (e.g. `         | wrapped continuation`) is the
        // separator after an empty first column and must NOT be stripped.
        let hasLeadingPipe = separatorIndices.first == 0
        let hasTrailingPipe = separatorIndices.last == chars.count - 1
        if hasLeadingPipe && hasTrailingPipe {
            if !rawCells.isEmpty { rawCells.removeFirst() }
            if !rawCells.isEmpty { rawCells.removeLast() }
        } else if hasTrailingPipe && rawCells.count > 2 {
            rawCells.removeLast()
        }

        let cells = rawCells.map { cell in
            cell
                .replacingOccurrences(of: #"\|"#, with: "|")
                .trimmingCharacters(in: .whitespaces)
        }

        guard cells.count >= 2 else { return nil }
        return cells
    }

    private static func isPureSeparatorRow(_ cells: [String]) -> Bool {
        let separatorChars: Set<Character> = ["-", "=", "─", "━", "═", ":", "+", "┼", "┬", "┴", "╬", " "]
        var hasRuleChar = false
        for cell in cells {
            if cell.isEmpty { continue }
            for ch in cell {
                if !separatorChars.contains(ch) {
                    return false
                }
                if ch == "-" || ch == "=" || ch == "─" || ch == "━" || ch == "═" {
                    hasRuleChar = true
                }
            }
        }
        return hasRuleChar
    }

    private static func joinWrappedTableCell(_ existing: String, continuation: String) -> String {
        guard !existing.isEmpty else { return continuation }
        guard !continuation.isEmpty else { return existing }
        if existing.hasSuffix("-"),
           existing.count >= 2,
           let firstNext = continuation.first,
           firstNext.isLetter || firstNext.isNumber
        {
            let beforeHyphen = existing[existing.index(existing.endIndex, offsetBy: -2)]
            if beforeHyphen.isLetter || beforeHyphen.isNumber {
                return existing + continuation
            }
        }
        return existing + " " + continuation
    }

    private static func splitProseAndUnfencedCode(_ lines: [String]) -> [MarkdownSegment] {
        var result: [MarkdownSegment] = []
        var currentProse: [String] = []

        func flushCurrentProse() {
            let trimmed = trimBlankBoundaryLines(currentProse)
            currentProse.removeAll(keepingCapacity: true)
            guard !trimmed.isEmpty else { return }
            result.append(.prose(trimmed.joined(separator: "\n")))
        }

        var i = 0
        while i < lines.count {
            if isUnfencedCodeLine(lines[i]) {
                var runEnd = i
                var codeLineCount = 1
                var j = i + 1

                while j < lines.count {
                    if isUnfencedCodeLine(lines[j]) {
                        runEnd = j
                        codeLineCount += 1
                        j += 1
                    } else if lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                        // Allow a single blank line inside a code run if the next line is also code-like.
                        if j + 1 < lines.count && isUnfencedCodeLine(lines[j + 1]) {
                            j += 1
                        } else {
                            break
                        }
                    } else {
                        break
                    }
                }

                if codeLineCount >= 2 {
                    flushCurrentProse()
                    let runLines = Array(lines[i...runEnd])
                    let language = inferCodeLanguage(from: runLines)
                    result.append(.codeBlock(language: language, code: runLines.joined(separator: "\n")))
                    i = runEnd + 1
                    continue
                }
            }

            currentProse.append(lines[i])
            i += 1
        }

        flushCurrentProse()
        return result
    }

    private static func matchesWholeOrPrefix(_ regex: NSRegularExpression?, in text: String) -> Bool {
        guard let regex else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    // MARK: - Interactive Decision Card Parser

    /// Extracts an active interactive choice menu or approval prompt from the recent tail of `transcript`.
    static func parseInteractiveQuestion(from transcript: String) -> AgentInteractiveQuestion? {
        guard !transcript.isEmpty else { return nil }

        let rawLines = transcript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !isBoxDrawingChrome($0) }

        guard rawLines.contains(where: { !$0.isEmpty }) else { return nil }

        let tail = Array(rawLines.suffix(35))

        struct IndexedChoiceOption {
            let index: Int
            let option: AgentChoiceOption
            let hasCheckbox: Bool
        }

        // Group numbered options into contiguous sequential clusters (allowing at most 1 wrapped
        // continuation/description line per option, breaking on blank lines, bullets, section prose,
        // or non-sequential jumps).
        var clusters: [[IndexedChoiceOption]] = []
        var currentCluster: [IndexedChoiceOption] = []

        for (index, line) in tail.enumerated() {
            guard let parsed = parseChoiceOptionWithMeta(from: line),
                  (1...9).contains(parsed.option.number) else {
                continue
            }
            let option = parsed.option
            let hasCheckbox = parsed.hasCheckbox

            if let previous = currentCluster.last {
                let gap = index - previous.index - 1
                let isSequential = option.number == previous.option.number + 1
                let canContinueCluster: Bool
                if isSequential && gap == 0 {
                    canContinueCluster = true
                } else if isSequential && gap == 1 {
                    canContinueCluster = isAllowedOptionContinuationLine(tail[previous.index + 1])
                } else {
                    canContinueCluster = false
                }

                if canContinueCluster {
                    currentCluster.append(IndexedChoiceOption(index: index, option: option, hasCheckbox: hasCheckbox))
                } else {
                    clusters.append(currentCluster)
                    currentCluster = [IndexedChoiceOption(index: index, option: option, hasCheckbox: hasCheckbox)]
                }
            } else {
                currentCluster = [IndexedChoiceOption(index: index, option: option, hasCheckbox: hasCheckbox)]
            }
        }

        if !currentCluster.isEmpty {
            clusters.append(currentCluster)
        }

        let tailHasMultiSelectNavHint = tail.contains(where: { isMultiSelectNavigationHintLine($0) })

        // Evaluate the most recent contiguous cluster near the end of `tail`.
        if let candidateCluster = clusters.last,
           let firstOptionIndex = candidateCluster.first?.index,
           let lastOptionIndex = candidateCluster.last?.index {
            let options = candidateCluster.map(\.option)
            let hasCheckboxMarkers = candidateCluster.contains(where: \.hasCheckbox)
            let hasValidOptionMenu = options.count >= 2
                || (options.count == 1 && options[0].isSelected)

            if hasValidOptionMenu {
                let prompt = findPromptBefore(index: firstOptionIndex, in: tail)
                let trailingLines = (lastOptionIndex + 1 < tail.count)
                    ? Array(tail[(lastOptionIndex + 1)...])
                    : []
                let hasCursorSelected = options.contains(where: \.isSelected)
                let hasNavHintAfter = trailingLines.contains(where: { isNavigationHintLine($0) })
                let isApproval = isApprovalContext(prompt: prompt, options: options)
                let usesCheckboxTUI = hasCheckboxMarkers || tailHasMultiSelectNavHint
                let hasMultiSelectPromptCue = hasMultiSelectCue(prompt: prompt, trailingLines: trailingLines)

                if hasCursorSelected || hasNavHintAfter || isApproval || hasCheckboxMarkers {
                    return AgentInteractiveQuestion(
                        prompt: prompt,
                        options: options,
                        isApprovalPrompt: isApproval,
                        isNumbered: true,
                        allowsMultipleSelection: usesCheckboxTUI || hasMultiSelectPromptCue,
                        usesCheckboxTUI: usesCheckboxTUI
                    )
                }

                // Plain conversational numbered list (no cursor, no nav hint, not approval):
                // 1. Must start at 1 and have sequential numbering (1, 2, 3...).
                let startsAtOneAndSequential = options.first?.number == 1
                    && options.enumerated().allSatisfy { offset, opt in opt.number == offset + 1 }

                if startsAtOneAndSequential {
                    // 2. Must be at the active end of the transcript: any lines after the last option
                    //    may only be TUI noise/footers, bare prompt markers, or a single short trailing question.
                    let trailingProse = trailingLines.filter { line in
                        !line.isEmpty && !isTUINoiseLine(line) && !isBarePromptMarker(line)
                    }

                    var trailingQuestion: String? = nil
                    let isAtActiveEnd: Bool
                    if trailingProse.isEmpty {
                        isAtActiveEnd = true
                    } else if trailingProse.count == 1,
                              trailingProse[0].count <= 160,
                              isQuestionOrChoicePrompt(trailingProse[0]) {
                        trailingQuestion = trailingProse[0]
                        isAtActiveEnd = true
                    } else {
                        isAtActiveEnd = false
                    }

                    // 3. Either the preceding prompt or the short trailing line must explicitly ask a question
                    //    or invite a choice.
                    let promptIsQuestion = prompt.map(isQuestionOrChoicePrompt) ?? false
                    if isAtActiveEnd && (promptIsQuestion || trailingQuestion != nil) {
                        let effectivePrompt = promptIsQuestion ? prompt : (trailingQuestion ?? prompt)
                        let allowsMulti = usesCheckboxTUI
                            || hasMultiSelectCue(prompt: effectivePrompt, trailingLines: trailingLines)
                            || hasMultiSelectCue(prompt: prompt, trailingLines: [])
                        return AgentInteractiveQuestion(
                            prompt: effectivePrompt,
                            options: options,
                            isApprovalPrompt: false,
                            isNumbered: true,
                            allowsMultipleSelection: allowsMulti,
                            usesCheckboxTUI: usesCheckboxTUI
                        )
                    }
                }
            }
        }

        // Horizontal cursor-selected / slider TUI pickers (e.g. `Effort ◂` / `●───◎───○` / `▸ low   medium   high`).
        if let horizontalPicker = parseHorizontalTUIPicker(from: tail) {
            return horizontalPicker
        }

        // Unnumbered cursor-selected or checkbox TUI menus (e.g., Antigravity CLI workspace trust prompt, `/model` list, checkbox lists).
        if let unnumberedQuestion = parseUnnumberedCursorQuestion(from: transcript) {
            return unnumberedQuestion
        }
        if let unnumberedCheckboxQuestion = parseUnnumberedCheckboxQuestion(from: tail) {
            return unnumberedCheckboxQuestion
        }

        // Fallback: check the last few non-empty lines for a standalone yes/no approval prompt.
        let nonEmptyTail = tail.filter { !$0.isEmpty }
        for line in nonEmptyTail.suffix(5).reversed() {
            if isStandaloneApprovalPrompt(line) {
                return AgentInteractiveQuestion(
                    prompt: line,
                    options: [],
                    isApprovalPrompt: true,
                    isNumbered: true
                )
            }
        }

        return nil
    }

    /// Removes the duplicate trailing interactive question prompt and option lines from the tail
    /// of an assistant message when `AgentDecisionCard` is actively presenting `question`.
    static func strippingTrailingInteractiveQuestion(
        _ question: AgentInteractiveQuestion,
        fromAssistantText text: String
    ) -> String {
        guard !text.isEmpty else { return text }

        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var endIndex = lines.count - 1
        while endIndex >= 0 {
            let trimmed = lines[endIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || isTUINoiseLine(trimmed) || isBarePromptMarker(trimmed) || isNavigationHintLine(trimmed) {
                endIndex -= 1
            } else {
                break
            }
        }
        guard endIndex >= 0 else { return "" }

        let normalizedPrompt = question.prompt.map(normalizedDecisionMatchText)

        // Case 1: Standalone approval prompt with no options.
        if question.options.isEmpty {
            guard let normalizedPrompt, !normalizedPrompt.isEmpty else { return text }
            let lastTrimmed = lines[endIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            if normalizedDecisionMatchText(lastTrimmed) == normalizedPrompt {
                return trimTrailingBlankLines(Array(lines[..<endIndex])).joined(separator: "\n")
            }
            return text
        }

        // Case 2: Horizontal picker (e.g. Effort slider).
        if question.isHorizontalPicker {
            var cutIndex = endIndex + 1
            var matchedOptionCount = 0
            let optionLabels = question.options.map { normalizedDecisionMatchText($0.label) }
            let scanFloor = max(0, endIndex - 10)
            var idx = endIndex
            while idx >= scanFloor {
                let trimmed = lines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || isSliderTrackLine(trimmed) || isPaginationFooterLine(trimmed) || isNavigationHintLine(trimmed) {
                    idx -= 1
                    continue
                }
                let norm = normalizedDecisionMatchText(trimmed)
                let containsAnyOption = optionLabels.contains { !$0.isEmpty && norm.contains($0) }
                let matchesPrompt = normalizedPrompt.map { !$0.isEmpty && (norm == $0 || norm.hasPrefix($0)) } ?? false
                if containsAnyOption {
                    matchedOptionCount += 1
                    cutIndex = idx
                    idx -= 1
                } else if matchesPrompt && matchedOptionCount > 0 {
                    cutIndex = idx
                    break
                } else if matchedOptionCount == 0 && endIndex - idx <= 2 {
                    // Allow short description line directly below horizontal options.
                    idx -= 1
                } else {
                    break
                }
            }
            if matchedOptionCount > 0 && cutIndex <= endIndex {
                return trimTrailingBlankLines(Array(lines[..<cutIndex])).joined(separator: "\n")
            }
            return text
        }

        // Case 3: Vertical numbered or unnumbered option list.
        var scanIndex = endIndex

        // If the prompt was printed *after* the numbered list, step past that trailing question line.
        if let normalizedPrompt, !normalizedPrompt.isEmpty {
            let tailNorm = normalizedDecisionMatchText(lines[scanIndex])
            if tailNorm == normalizedPrompt {
                scanIndex -= 1
                while scanIndex >= 0 && lines[scanIndex].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    scanIndex -= 1
                }
            }
        }

        // Match options backward from the last option to the first.
        var optionCursor = question.options.count - 1
        var matchedIndices: [Int] = []
        var skippedBetweenOptions = 0
        var skippedAtTail = 0
        let scanFloor = max(0, scanIndex - 35)

        var idx = scanIndex
        while idx >= scanFloor && optionCursor >= 0 {
            let rawLine = lines[idx]
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            if trimmed.isEmpty || isNavigationHintLine(trimmed) || isTUINoiseLine(trimmed) {
                idx -= 1
                continue
            }

            let targetOption = question.options[optionCursor]
            if lineMatchesDecisionOption(trimmed, option: targetOption, isNumbered: question.isNumbered) {
                matchedIndices.append(idx)
                optionCursor -= 1
                skippedBetweenOptions = 0
                idx -= 1
                continue
            }

            // Allow up to 2 short wrapped/indented description lines below an option.
            let isIndented = rawLine.hasPrefix("  ") || rawLine.hasPrefix("\t")
            let isContinuation = isIndented || isAllowedOptionContinuationLine(trimmed)
            if matchedIndices.isEmpty {
                if isContinuation && skippedAtTail < 2 {
                    skippedAtTail += 1
                    idx -= 1
                    continue
                }
                break
            } else {
                if isContinuation && skippedBetweenOptions < 2 {
                    skippedBetweenOptions += 1
                    idx -= 1
                    continue
                }
                break
            }
        }

        let requiredMatches = question.options.count == 1 ? 1 : min(question.options.count, max(2, question.options.count))
        guard matchedIndices.count >= requiredMatches, let firstOptionIndex = matchedIndices.last else {
            return text
        }

        var cutIndex = firstOptionIndex

        // Strip matching question prompt directly above the first option line (handling 1-2 line prompts).
        if let normalizedPrompt, !normalizedPrompt.isEmpty {
            var promptIndex = cutIndex - 1
            while promptIndex >= 0 && lines[promptIndex].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                promptIndex -= 1
            }
            if promptIndex >= 0 {
                let candidateTrimmed = lines[promptIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                let candidateNorm = normalizedDecisionMatchText(candidateTrimmed)
                if candidateNorm == normalizedPrompt {
                    cutIndex = promptIndex
                } else if !candidateNorm.isEmpty,
                          normalizedPrompt.hasSuffix(candidateNorm),
                          promptIndex > 0 {
                    let prevTrimmed = lines[promptIndex - 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    let joinedNorm = normalizedDecisionMatchText("\(prevTrimmed) \(candidateTrimmed)")
                    if joinedNorm == normalizedPrompt {
                        cutIndex = promptIndex - 1
                    }
                }
            }
        }

        return trimTrailingBlankLines(Array(lines[..<cutIndex])).joined(separator: "\n")
    }

    /// Returns chat blocks prepared for display, stripping any duplicate trailing question + options
    /// from the final assistant message when `activeDecisionQuestion` is shown in `AgentDecisionCard`.
    static func blocksForDisplay(
        _ blocks: [AgentChatBlock],
        activeDecisionQuestion: AgentInteractiveQuestion?
    ) -> [AgentChatBlock] {
        guard let question = activeDecisionQuestion, !blocks.isEmpty else {
            return blocks
        }

        // Only strip from the last assistant message if no user message follows it.
        var lastAssistantIndex: Int?
        for index in stride(from: blocks.count - 1, through: 0, by: -1) {
            switch blocks[index] {
            case .assistantMessage:
                lastAssistantIndex = index
            case .userMessage:
                return blocks
            case .thinking, .toolActivity, .artifactHint:
                continue
            }
            if lastAssistantIndex != nil {
                break
            }
        }

        guard let targetIndex = lastAssistantIndex,
              case .assistantMessage(let id, let text) = blocks[targetIndex] else {
            return blocks
        }

        let stripped = strippingTrailingInteractiveQuestion(question, fromAssistantText: text)
        guard stripped != text else { return blocks }

        var updated = blocks
        if stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated.remove(at: targetIndex)
        } else {
            updated[targetIndex] = .assistantMessage(id: id, text: stripped)
        }
        return updated
    }

    private static func lineMatchesDecisionOption(
        _ trimmedLine: String,
        option: AgentChoiceOption,
        isNumbered: Bool
    ) -> Bool {
        let targetLabel = normalizedDecisionMatchText(option.label)
        if isNumbered {
            guard let parsed = parseChoiceOptionWithMeta(from: trimmedLine)?.option,
                  parsed.number == option.number else {
                return false
            }
            let parsedLabel = normalizedDecisionMatchText(parsed.label)
            return parsedLabel == targetLabel
                || (!targetLabel.isEmpty && (parsedLabel.hasPrefix(targetLabel) || targetLabel.hasPrefix(parsedLabel)))
        }

        var working = trimmedLine
        let leadingMarkers: Set<Character> = ["❯", "›", ">", "▸", "▶", "•", "*"]
        while let first = working.first, leadingMarkers.contains(first) || first.isWhitespace {
            working.removeFirst()
        }
        if let checkbox = parseCheckboxPrefix(from: working) {
            working = checkbox.remainder
        }
        let cleaned = normalizedDecisionMatchText(working)
        guard !cleaned.isEmpty, !targetLabel.isEmpty else { return false }
        return cleaned == targetLabel
            || cleaned.hasPrefix(targetLabel)
            || targetLabel.hasPrefix(cleaned)
    }

    private static func normalizedDecisionMatchText(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = cleaned.last, last == "◂" || last == "▸" || last.isWhitespace {
            cleaned.removeLast()
        }
        let collapsed = cleaned
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return collapsed.lowercased()
    }

    private static func trimTrailingBlankLines(_ lines: [String]) -> [String] {
        var result = lines
        while let last = result.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.removeLast()
        }
        return result
    }

    /// Formats a multi-select reply combining selected options and optional custom text.
    static func formatMultiSelectReply(options: [AgentChoiceOption], customText: String) -> String {
        let trimmedCustom = customText.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedOptions = options.map { option -> String in
            let label = option.label.trimmingCharacters(in: .whitespacesAndNewlines)
            return label.isEmpty ? "\(option.number)" : "\(option.number). \(label)"
        }.joined(separator: ", ")

        if formattedOptions.isEmpty {
            return trimmedCustom
        }
        if trimmedCustom.isEmpty {
            return formattedOptions
        }
        return "\(formattedOptions); \(trimmedCustom)"
    }

    private static let denyOptionPrefixes: [String] = [
        "no",
        "deny",
        "reject",
        "cancel",
        "skip",
    ]

    /// Plans a safe, non-destructive deny/decline action for `AgentDecisionCard`.
    /// Never returns `C-c` so the agent process and conversation are never killed.
    static func planDenyAction(for question: AgentInteractiveQuestion?) -> AgentDecisionDenyAction {
        if let question,
           let denyOption = question.options.first(where: { option in
               let lower = option.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
               return denyOptionPrefixes.contains { prefix in
                   matchesLeadingWord(prefix, in: lower)
               }
           }) {
            return .selectOption(denyOption)
        }

        if question?.isApprovalPrompt == false {
            return .sendText("No")
        }

        if question?.isNumbered == false {
            return .sendEscape
        }

        return .sendText("n")
    }

    private static func matchesLeadingWord(_ word: String, in lowercasedText: String) -> Bool {
        guard lowercasedText.hasPrefix(word) else { return false }
        if lowercasedText.count == word.count {
            return true
        }
        let nextIndex = lowercasedText.index(lowercasedText.startIndex, offsetBy: word.count)
        return !lowercasedText[nextIndex].isLetter
    }

    // MARK: - TUI Noise Filtering & Tool Activity Classification

    private static let thinkingGlyphChars: Set<Character> = [
        "✶", "✻", "✽", "✢", "·",
    ]

    private static let thoughtLeadingGlyphs: Set<Character> = [
        "▾", "▸", "▼", "▶", "•", "✻", "✶", "✽", "✢",
    ]

    private static let expandedThoughtGlyphs: Set<Character> = [
        "▾", "▼",
    ]

    private static let thinkingStatusPrefixes: [String] = [
        "thinking",
        "working",
        "churning",
        "brewing",
        "pondering",
        "shimmying",
        "generating",
        "searching",
    ]

    private static let tuiFooterSubstrings: [String] = [
        "? for shortcuts",
        "shift+tab to cycle",
        "esc to interrupt",
        "esc to cancel",
        "ctrl+c to exit",
        "ctrl+c to cancel",
        "ctrl+c to interrupt",
        "ctrl+r to",
        "ctrl+o to",
        "enter to confirm",
        "bypass permissions",
        "accept edits on",
        "plan mode on",
        "context left until auto-compact",
        "auto-compact",
        "press enter to",
        "type /help",
        "tip: press ctrl+g",
        "open an external editor",
        "└ tip:",
        "⎿ tip:",
    ]

    private static let runningCommandElapsedRegex = try? NSRegularExpression(
        pattern: #"running\s+command(?:\.{3}|…)\s*\d+(?:\.\d+)?\s*(?:ms|s|m)\b"#,
        options: [.caseInsensitive]
    )

    private static let liveActivitySymbolGlyphs: Set<Character> = [
        "✻", "✶", "✽", "✢", "✳", "●", "•", "▸", "◐", "◓", "◑", "◒",
    ]

    private static let liveActivityCircularSpinners: Set<Character> = [
        "◐", "◓", "◑", "◒",
    ]

    private static let liveActivityVerbs: [String] = [
        "running", "thinking", "working", "churning", "brewing", "pondering",
        "shimmying", "generating", "searching", "reading", "editing", "analyzing",
        "streaming", "compiling", "building", "testing", "fetching", "planning",
        "reasoning", "executing", "writing", "processing", "waiting",
    ]

    private static let liveActivityStripMarkers: [String] = [
        "└ tip:",
        "⎿ tip:",
        "tip:",
        "esc to cancel",
        "esc to interrupt",
        "ctrl+c to cancel",
        "ctrl-c to cancel",
        "ctrl+c to interrupt",
        "ctrl-c to interrupt",
        "ctrl+c to stop",
        "ctrl-c to stop",
        "auto · ",
        "plan · ",
        "fast · ",
        "ask · ",
        "agent · ",
        "normal · ",
        "bypass · ",
    ]

    private static let liveActivityDurationRegex = try? NSRegularExpression(
        pattern: #"(?:^|[\s(.…])(\d{1,3}(?:\.\d+)?\s*(?:ms|s)|\d{1,3}m\s+\d{1,3}s)(?:$|[\s),·•|])"#,
        options: [.caseInsensitive]
    )

    /// Inspects the last 10 non-empty lines of `transcript` (tail-first) for a live spinner or
    /// progress indicator line, returning a crisp human-readable label (e.g. `"Running command… 7s"`,
    /// `"Thinking… 4s"`) capped at ~48 characters, or `nil` if no live activity line is present.
    static func extractLiveActivityLabel(from transcript: String) -> String? {
        guard !transcript.isEmpty else { return nil }

        let normalized = transcript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let nonEmptyTail = normalized
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .suffix(10)

        for line in nonEmptyTail.reversed() {
            if let label = extractLiveActivityLabel(fromSingleLine: line) {
                return label
            }
        }

        return nil
    }

    private static func extractLiveActivityLabel(fromSingleLine line: String) -> String? {
        guard !line.isEmpty else { return nil }

        let firstChar = line.first
        let startsWithBrailleSpinner = firstChar.map { ch in
            guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
            return (0x2801...0x28FF).contains(scalar.value)
        } ?? false
        let startsWithCircularSpinner = firstChar.map { liveActivityCircularSpinners.contains($0) } ?? false
        let startsWithActivitySymbol = firstChar.map { liveActivitySymbolGlyphs.contains($0) } ?? false

        // Strip leading spinner / status glyphs and whitespace.
        var body = line
        while let ch = body.first,
              isBrailleSpinnerChar(ch) || liveActivitySymbolGlyphs.contains(ch) || ch.isWhitespace
        {
            body.removeFirst()
        }
        guard !body.isEmpty else { return nil }

        let bodyLower = body.lowercased()

        // Never treat past-tense completed thinking headers or tool invocations as live spinner labels.
        if bodyLower.hasPrefix("thought for ") {
            return nil
        }
        if toolCallPrefixes.contains(where: { body.hasPrefix($0) }) {
            return nil
        }

        let hasEllipsis = body.contains("...") || body.contains("…")
        let hasTimer: Bool = {
            guard let regex = liveActivityDurationRegex else { return false }
            let range = NSRange(body.startIndex..<body.endIndex, in: body)
            return regex.firstMatch(in: body, range: range) != nil
        }()
        let startsWithWorkingVerb = liveActivityVerbs.contains { verb in
            bodyLower == verb
                || bodyLower.hasPrefix("\(verb)…")
                || bodyLower.hasPrefix("\(verb)...")
                || bodyLower.hasPrefix("\(verb) ")
        }
        let startsWithGerund: Bool = {
            let firstWord = bodyLower.prefix { $0.isLetter }
            return firstWord.count >= 4 && firstWord.hasSuffix("ing")
        }()

        let isLiveProgressLine: Bool
        if startsWithBrailleSpinner || startsWithCircularSpinner {
            isLiveProgressLine = true
        } else if startsWithActivitySymbol {
            isLiveProgressLine = startsWithWorkingVerb
                || (startsWithGerund && (hasEllipsis || hasTimer))
                || hasTimer
                || bodyLower.contains("esc to interrupt")
                || bodyLower.contains("esc to cancel")
        } else {
            isLiveProgressLine = startsWithWorkingVerb && (hasEllipsis || hasTimer)
        }

        guard isLiveProgressLine else { return nil }

        // Strip trailing tip / interrupt / model-mode footer fragments.
        var cleaned = body
        let lowerForScan = cleaned.lowercased()
        var earliestCutIndex: String.Index?
        for marker in liveActivityStripMarkers {
            if let range = lowerForScan.range(of: marker) {
                if earliestCutIndex == nil || range.lowerBound < earliestCutIndex! {
                    earliestCutIndex = range.lowerBound
                }
            }
        }
        if let cutIndex = earliestCutIndex {
            cleaned = String(cleaned[..<cutIndex])
        }

        // Trim trailing whitespace and stray separators left behind after stripping markers.
        let trailingJunk = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·•|-–—("))
        cleaned = cleaned.trimmingCharacters(in: trailingJunk)

        // If stripping an inline hint inside parentheses left an unclosed `(`, close it cleanly (e.g. `(12s` -> `(12s)`).
        let openParens = cleaned.filter { $0 == "(" }.count
        let closeParens = cleaned.filter { $0 == ")" }.count
        if openParens > closeParens {
            cleaned.append(String(repeating: ")", count: openParens - closeParens))
        }

        // Normalize ASCII ellipsis and collapse multiple spaces.
        cleaned = cleaned.replacingOccurrences(of: "...", with: "…")
        cleaned = cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty else { return nil }

        let maxLength = 48
        if cleaned.count > maxLength {
            let truncated = String(cleaned.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces)
            return "\(truncated)…"
        }
        return cleaned
    }

    private static let effortTokens: Set<String> = [
        "low", "medium", "high", "max", "minimal", "off", "on", "auto", "xhigh",
    ]

    private static func isBrailleSpinnerChar(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else {
            return false
        }
        return (0x2800...0x28FF).contains(scalar.value)
    }

    private static func isWrappedModeModelStatusFooterPrefix(_ trimmed: String) -> Bool {
        guard trimmed.hasSuffix("·") || trimmed.hasSuffix("•") else { return false }
        let lower = trimmed.lowercased()
        return lower.contains("auto · ") || lower.contains(" · ")
    }

    private static func isStandaloneEffortToken(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty, trimmed.count <= 16 else { return false }
        return effortTokens.contains(trimmed.lowercased())
    }

    /// Returns `true` when `trimmedLine` is a standalone TUI pagination indicator
    /// such as `[1-6 of 7 items]`, `[7-7 of 7 items]`, or `(1/7)`.
    static func isPaginationFooterLine(_ trimmedLine: String) -> Bool {
        let trimmed = trimmedLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = standalonePaginationRegex else { return false }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return regex.firstMatch(in: trimmed, range: range) != nil
    }

    /// Returns `true` when `text` contains a TUI pagination indicator (even when wrapped
    /// onto the end of a description line such as `tasks [1-6 of 7 items]`).
    static func containsPaginationFooter(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if isPaginationFooterLine(trimmed) {
            return true
        }
        guard let regex = paginationRangeRegex else { return false }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return regex.firstMatch(in: trimmed, range: range) != nil
    }

    /// Returns `true` when `trimmedLine` is a pure slider track graphic such as `●──────────◎──────────○`.
    static func isSliderTrackLine(_ trimmedLine: String) -> Bool {
        let trimmed = trimmedLine.trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// Returns `true` when the recent tail of `transcript` exhibits interactive TUI picker cues
    /// (pagination footers like `[1-6 of 7 items]`, slider tracks, or focus-arrow headings like `Effort ◂`).
    static func hasInteractiveTUIPickerCue(in transcript: String) -> Bool {
        guard !transcript.isEmpty else { return false }
        let tail = transcript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .suffix(12)

        for line in tail {
            if containsPaginationFooter(line) || isSliderTrackLine(line) || focusHeadingText(from: line) != nil {
                return true
            }
            let lower = line.lowercased()
            if (lower.contains("←/→") || lower.contains("left/right"))
                && (lower.contains("select") || lower.contains("adjust") || lower.contains("effort") || lower.contains("enter"))
            {
                return true
            }
        }
        return false
    }

    /// Returns `true` for TUI chrome, boxed banners, status footers, spinners,
    /// shell login preambles, and standalone cost/token telemetry lines.
    static func isTUINoiseLine(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty else { return false }

        // 1. Standalone box-drawing dividers, slider tracks, and pagination footers.
        if isBoxDrawingChrome(trimmed) || isSliderTrackLine(trimmed) || isPaginationFooterLine(trimmed) {
            return true
        }

        // 2. Boxed/bordered TUI banner lines (e.g., Claude Code startup box, Codex welcome box).
        // Preserve boxed multi-column table rows (e.g., `│ Language │ Verdict │`) that contain interior bars.
        if trimmed.count >= 2, let first = trimmed.first, let last = trimmed.last {
            let leftBorders: Set<Character> = ["│", "┃", "╭", "╰", "├", "┤"]
            let rightBorders: Set<Character> = ["│", "┃", "╮", "╯", "├", "┤"]
            if leftBorders.contains(first) && rightBorders.contains(last) {
                let inner = trimmed.dropFirst().dropLast()
                let isBoxedTableRow = (first == "│" || first == "┃")
                    && (last == "│" || last == "┃")
                    && inner.contains(where: { $0 == "│" || $0 == "┃" })
                if !isBoxedTableRow {
                    return true
                }
            }
        }

        // 3. Spinner & thinking status lines.
        if let first = trimmed.first {
            if isBrailleSpinnerChar(first) {
                return true
            }
            if thinkingGlyphChars.contains(first) {
                let rest = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                let restLower = rest.lowercased()
                if !restLower.hasPrefix("thought for ")
                    && (thinkingStatusPrefixes.contains(where: { restLower.hasPrefix($0) })
                        || restLower.contains("esc to interrupt")
                        || restLower.contains("tokens")
                        || containsDurationBadge(rest))
                {
                    return true
                }
            }
        }

        if let regex = runningCommandElapsedRegex {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if regex.firstMatch(in: trimmed, range: range) != nil {
                return true
            }
        }

        let lower = trimmed.lowercased()

        // 4. TUI shortcut & status footers.
        if tuiFooterSubstrings.contains(where: { lower.contains($0) }) {
            return true
        }
        if lower.hasPrefix("cwd:")
            || lower.hasPrefix("model:")
            || lower.contains("· cwd:")
            || lower.contains("· model:")
            || lower.contains("| cwd:")
            || lower.contains("| model:")
            || lower.contains("context left")
        {
            return true
        }
        if lower.hasPrefix("tab to ")
            || lower.contains("· tab to ")
            || lower.contains("| tab to ")
            || lower.contains("  tab to ")
            || (lower.contains("tab to ") && trimmed.count <= 60)
        {
            return true
        }
        if (lower.contains("↑/↓") || lower.contains("up/down") || lower.contains("←/→") || lower.contains("left/right"))
            && (lower.contains("enter") || lower.contains("navigate") || lower.contains("select") || lower.contains("confirm") || lower.contains("adjust") || lower.contains("effort"))
        {
            return true
        }
        if isModeModelStatusFooter(trimmed, lower: lower) {
            return true
        }

        // 5. Shell login & bare shell prompt preambles.
        if lower.hasPrefix("last login:") || lower.hasPrefix("restored session:") {
            return true
        }
        if isBareShellPrompt(trimmed) {
            return true
        }

        // 6. Standalone cost / token telemetry lines (e.g., `12.4k tokens · $0.08`, `Cost: $0.12`).
        if isTelemetryLine(trimmed, lower: lower) {
            return true
        }

        return false
    }

    static func isToolActivityLine(_ trimmedLine: String) -> Bool {
        guard !trimmedLine.isEmpty, !isSliderTrackLine(trimmedLine) else { return false }

        if let first = trimmedLine.first, toolLeadingSymbols.contains(first) {
            return true
        }

        for prefix in toolCallPrefixes where trimmedLine.hasPrefix(prefix) {
            return true
        }

        for prefix in toolLinePrefixes where trimmedLine.hasPrefix(prefix) {
            return true
        }

        return false
    }

    static func summarizeToolEntries(_ entries: [String]) -> String {
        var editedFiles: Set<String> = []
        var editCount = 0
        var readCount = 0
        var searchCount = 0
        var commandCount = 0

        for rawEntry in entries {
            // Indented or continuation/output lines belong to the parent tool call.
            if rawEntry.hasPrefix("  ")
                || rawEntry.hasPrefix("\t")
                || rawEntry.hasPrefix("⎿")
                || rawEntry.hasPrefix("↳")
            {
                continue
            }

            let normalized = stripLeadingToolSymbol(rawEntry)

            if normalized.hasPrefix("Edit(")
                || normalized.hasPrefix("Write(")
                || normalized.hasPrefix("Update(")
                || normalized.hasPrefix("MultiEdit(")
                || normalized.hasPrefix("NotebookEdit(")
            {
                editCount += 1
                if let arg = extractFirstParenthesizedArg(from: normalized) {
                    editedFiles.insert(arg)
                }
            } else if normalized.hasPrefix("diff --git") {
                editCount += 1
                if let path = extractDiffPath(from: normalized) {
                    editedFiles.insert(path)
                }
            } else if normalized.hasPrefix("Read(") {
                readCount += 1
            } else if normalized.hasPrefix("Search(")
                || normalized.hasPrefix("Grep(")
                || normalized.hasPrefix("Glob(")
                || normalized.hasPrefix("WebSearch(")
            {
                searchCount += 1
            } else if normalized.hasPrefix("Bash(")
                || normalized.hasPrefix("$ ")
                || normalized.hasPrefix("Running ")
                || normalized.hasPrefix("Testing ")
                || normalized.hasPrefix("Building ")
                || normalized.hasPrefix("Compiling ")
                || normalized.hasPrefix("Installing ")
            {
                commandCount += 1
            }
        }

        var parts: [String] = []
        let effectiveEdits = max(editedFiles.count, editCount)
        if effectiveEdits > 0 {
            parts.append(effectiveEdits == 1 ? "Edited 1 file" : "Edited \(effectiveEdits) files")
        }
        if readCount > 0 {
            parts.append(readCount == 1 ? "Read 1 file" : "Read \(readCount) files")
        }
        if searchCount > 0 {
            parts.append(searchCount == 1 ? "1 search" : "\(searchCount) searches")
        }
        if commandCount > 0 {
            parts.append(commandCount == 1 ? "Ran 1 command" : "Ran \(commandCount) commands")
        }

        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }

        let count = entries.count
        return count == 1 ? "1 tool action" : "\(count) tool actions"
    }

    /// Extracts clean, human-readable top-level commands and tool invocations from raw tool activity entries,
    /// omitting continuation output (`⎿ ...`), indented build/test stdout, and diff hunk noise.
    static func displayableCommands(from entries: [String]) -> [String] {
        var matched: [String] = []
        var fallback: [String] = []

        for rawEntry in entries {
            // Indented lines are stdout/stderr/diff continuation output from a parent command.
            if rawEntry.hasPrefix("  ") || rawEntry.hasPrefix("\t") {
                continue
            }

            let trimmed = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // Skip continuation symbols, diff hunks, and collapsed-output markers.
            if isCommandPreviewNoise(trimmed) {
                continue
            }

            let normalized = stripLeadingToolSymbol(trimmed)
            guard !normalized.isEmpty else { continue }

            if let formatted = formatTopLevelCommand(from: normalized) {
                matched.append(formatted)
            } else {
                fallback.append(normalized)
            }
        }

        return matched.isEmpty ? fallback : matched
    }

    // MARK: - Private Helpers

    private struct ThinkingHeaderMatch {
        let duration: String?
        let inlineBody: String?
        let fallbackText: String?
        let allowsUnindentedBody: Bool
        let opensTag: Bool
        let closesTagInline: Bool
    }

    private static let thoughtDurationRegex = try? NSRegularExpression(
        pattern: #"^thought\s+for\s+(\d+(?:\.\d+)?\s*(?:ms|s|sec|secs|seconds?|m|min|mins|minutes?|h|hr|hrs|hours?)(?:\s+\d+\s*(?:s|sec|seconds?|m|min|minutes?))?)(?:\s*(?:,|·|•|\||-)?\s*\(?\s*[\d,.]+[kKmM]?\s+tokens?\s*\)?)?"#,
        options: [.caseInsensitive]
    )

    private static let parenthesizedDurationRegex = try? NSRegularExpression(
        pattern: #"\(\s*(\d+(?:\.\d+)?[smh](?:\s+\d+[smh])?)\s*\)"#,
        options: [.caseInsensitive]
    )

    private static func parseThinkingHeader(from trimmed: String) -> ThinkingHeaderMatch? {
        let lower = trimmed.lowercased()

        // 1. XML `<thinking>` tag (single-line or multi-line).
        if lower.hasPrefix("<thinking>") {
            let afterOpen = String(trimmed.dropFirst("<thinking>".count))
            if let closeRange = afterOpen.range(of: "</thinking>", options: [.caseInsensitive]) {
                let inner = String(afterOpen[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                return ThinkingHeaderMatch(
                    duration: nil,
                    inlineBody: inner.isEmpty ? nil : inner,
                    fallbackText: inner.isEmpty ? nil : inner,
                    allowsUnindentedBody: false,
                    opensTag: false,
                    closesTagInline: true
                )
            }
            let inner = afterOpen.trimmingCharacters(in: .whitespaces)
            return ThinkingHeaderMatch(
                duration: nil,
                inlineBody: inner.isEmpty ? nil : inner,
                fallbackText: nil,
                allowsUnindentedBody: true,
                opensTag: true,
                closesTagInline: false
            )
        }

        // 2. Leading reasoning glyphs: `∴ ...` or `💭 ...`
        if trimmed.hasPrefix("∴") || trimmed.hasPrefix("💭") {
            let remainder = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            guard !remainder.isEmpty else { return nil }
            if let thoughtMatch = parseThoughtForLine(remainder) {
                return thoughtMatch
            }
            return ThinkingHeaderMatch(
                duration: extractParenthesizedDuration(from: remainder),
                inlineBody: remainder,
                fallbackText: remainder,
                allowsUnindentedBody: false,
                opensTag: false,
                closesTagInline: false
            )
        }

        // 3. `Thought for <duration>...` (with optional leading disclosure/spinner glyph).
        // Only explicitly expanded downward triangles (`▾`, `▼`) allow thinking body lines
        // beneath them; collapsed (`▸`, `▶`), decorative (`✻`, `•`, etc.), and bare headers
        // are 1-line summaries that flush immediately so 2-space-indented replies (e.g. `agy`)
        // are never swallowed into a collapsed thinking pill.
        if let thoughtMatch = parseThoughtForLine(trimmed, allowsUnindentedBody: false) {
            return thoughtMatch
        }
        if let first = trimmed.first, thoughtLeadingGlyphs.contains(first) {
            let stripped = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            let allowsUnindentedBody = expandedThoughtGlyphs.contains(first)
            if !stripped.isEmpty,
               let thoughtMatch = parseThoughtForLine(stripped, allowsUnindentedBody: allowsUnindentedBody)
            {
                return thoughtMatch
            }
        }

        // 4. Case-insensitive explicit reasoning prefixes.
        let colonPrefixes = [
            "thinking process:",
            "thinking:",
            "reasoning:",
        ]
        for prefix in colonPrefixes where lower.hasPrefix(prefix) {
            let remainder = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return ThinkingHeaderMatch(
                duration: extractParenthesizedDuration(from: remainder),
                inlineBody: remainder.isEmpty ? nil : remainder,
                fallbackText: remainder.isEmpty ? trimmed : remainder,
                allowsUnindentedBody: true,
                opensTag: false,
                closesTagInline: false
            )
        }

        let ellipsisPrefixes = ["thinking...", "thinking…"]
        for prefix in ellipsisPrefixes where lower.hasPrefix(prefix) {
            let remainder = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            let duration = extractParenthesizedDuration(from: remainder)
            let body: String? = (remainder.isEmpty || duration != nil && remainder.hasPrefix("(") && remainder.hasSuffix(")"))
                ? nil
                : remainder
            return ThinkingHeaderMatch(
                duration: duration,
                inlineBody: body,
                fallbackText: body ?? trimmed,
                allowsUnindentedBody: true,
                opensTag: false,
                closesTagInline: false
            )
        }

        return nil
    }

    private static func parseThoughtForLine(
        _ text: String,
        allowsUnindentedBody: Bool = false
    ) -> ThinkingHeaderMatch? {
        guard let regex = thoughtDurationRegex else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              match.numberOfRanges >= 2,
              let fullRange = Range(match.range(at: 0), in: text),
              let durationRange = Range(match.range(at: 1), in: text)
        else {
            return nil
        }

        let duration = String(text[durationRange]).trimmingCharacters(in: .whitespaces)
        var remainder = String(text[fullRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        if remainder.hasPrefix(":") {
            remainder = String(remainder.dropFirst()).trimmingCharacters(in: .whitespaces)
        } else if remainder.hasPrefix("...") || remainder.hasPrefix("…") {
            remainder = remainder.trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
        }

        return ThinkingHeaderMatch(
            duration: duration,
            inlineBody: remainder.isEmpty ? nil : remainder,
            fallbackText: remainder.isEmpty ? "Thought for \(duration)" : remainder,
            allowsUnindentedBody: allowsUnindentedBody,
            opensTag: false,
            closesTagInline: !allowsUnindentedBody
        )
    }

    private static func extractParenthesizedDuration(from text: String) -> String? {
        guard let regex = parenthesizedDurationRegex else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let swiftRange = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[swiftRange])
    }

    private static func summarizeThinking(lines: [String], duration: String?) -> String {
        if let duration, !duration.isEmpty {
            return "Thought for \(duration)"
        }
        let nonEmptyCount = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        if nonEmptyCount > 1 {
            return "Thinking · \(nonEmptyCount) lines"
        }
        return "Thinking"
    }

    private static func stripThinkingContinuationIndent(_ line: String) -> String {
        if line.hasPrefix("  ") {
            return String(line.dropFirst(2))
        }
        if line.hasPrefix("\t") {
            return String(line.dropFirst())
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    private static func isCommandPreviewNoise(_ trimmed: String) -> Bool {
        if trimmed.hasPrefix("⎿")
            || trimmed.hasPrefix("↳")
            || trimmed.hasPrefix("+")
            || trimmed.hasPrefix("-")
            || trimmed.hasPrefix("@@")
            || trimmed.hasPrefix("index ")
            || trimmed.hasPrefix("... +")
            || trimmed.hasPrefix("… +")
            || trimmed.hasPrefix("Test Case ")
            || trimmed.hasPrefix("Test Suite ")
            || trimmed.hasPrefix("Executed ")
            || trimmed == "PASSED"
            || trimmed == "FAILED"
            || trimmed.hasPrefix("Build complete")
            || trimmed.hasPrefix("Build succeeded")
            || trimmed.hasPrefix("Build failed")
        {
            return true
        }
        let lower = trimmed.lowercased()
        if lower.contains("ctrl+o to expand") {
            return true
        }
        return false
    }

    private static func formatTopLevelCommand(from normalized: String) -> String? {
        if normalized.hasPrefix("$ ") {
            return normalized
        }

        if normalized.hasPrefix("Bash(") {
            if let arg = extractBalancedParenthesizedArg(from: normalized) {
                return arg.hasPrefix("$ ") ? arg : "$ \(arg)"
            }
            return nil
        }

        for prefix in toolCallPrefixes where prefix != "Bash(" && normalized.hasPrefix(prefix) {
            let toolName = String(prefix.dropLast())
            if let arg = extractBalancedParenthesizedArg(from: normalized) {
                return "\(toolName) \(arg)"
            }
            return toolName
        }

        if normalized.hasPrefix("diff --git") {
            if let path = extractDiffPath(from: normalized) {
                return "Edit \(path)"
            }
            return nil
        }

        for prefix in toolLinePrefixes where prefix != "$ " && prefix != "diff --git" && prefix != "@@ " {
            if normalized.hasPrefix(prefix) {
                return normalized
            }
        }

        return nil
    }

    private static func extractBalancedParenthesizedArg(from text: String) -> String? {
        guard let openIdx = text.firstIndex(of: "(") else { return nil }
        let afterOpen = text.index(after: openIdx)
        if text.hasSuffix(")"), let lastIdx = text.indices.last, lastIdx >= afterOpen {
            let inner = text[afterOpen..<lastIdx]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
            return inner.isEmpty ? nil : inner
        }
        return extractFirstParenthesizedArg(from: text)
    }

    private struct RawArtifactHint {
        let kind: ArtifactHintKind
        let title: String
        let subtitle: String
    }

    private static func extractUserPrompt(from trimmedLine: String) -> String? {
        // Explicit speaker prefixes: `You: ...` or `User: ...`
        for prefix in ["You:", "User:"] {
            if trimmedLine.hasPrefix(prefix) {
                let text = trimmedLine.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : text
            }
        }

        // Prompt markers: `❯ ...`, `› ...`, `> ...`
        guard let first = trimmedLine.first, first == "❯" || first == "›" || first == ">" else {
            return nil
        }

        let afterMarker = trimmedLine.dropFirst()
        guard afterMarker.first?.isWhitespace == true else { return nil }
        let remainder = afterMarker.trimmingCharacters(in: .whitespaces)
        guard !remainder.isEmpty else { return nil }

        // Exclude interactive menu options such as `❯ 1. Yes`, `› 2) No`, `❯ [x] 1. Auth`, or `> Yes, proceed`.
        if parseOptionNumber(from: remainder) != nil {
            return nil
        }
        if parseCheckboxPrefix(from: remainder) != nil {
            return nil
        }
        if isLikelyChoiceLabel(remainder) {
            return nil
        }

        return remainder
    }

    private static func rawVisualLineLength(_ rawLine: String) -> Int {
        var end = rawLine.endIndex
        while end > rawLine.startIndex {
            let prev = rawLine.index(before: end)
            if rawLine[prev] == " " || rawLine[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return rawLine[..<end].count
    }

    private static func isUserPromptContinuationLine(
        rawLine: String,
        trimmed: String,
        lineIndex: Int,
        in lines: [String],
        pendingUserLines: [String],
        lastRawLineLength: Int,
        usedIndentation: Bool
    ) -> Bool {
        guard !trimmed.isEmpty else { return false }
        guard !isDisallowedUserPromptContinuationLine(trimmed) else { return false }
        if isTableHorizontalRule(trimmed) && hasAdjacentPipeDelimitedLine(at: lineIndex, in: lines) {
            return false
        }

        // 1. Indented continuation matching a TUI prompt column (e.g. `> ` / `❯ ` / `› ` margin).
        if rawLine.hasPrefix(" ") || rawLine.hasPrefix("\t") {
            return true
        }

        // 2. Hard terminal-width soft wrap: unindented line immediately following a long user line
        //    (>= 55 visual columns) where either the continuation starts like wrapped prose/punctuation
        //    or the previous unindented prompt line did not end a complete sentence.
        if lastRawLineLength >= 55 {
            if startsLikeWrappedUserContinuation(trimmed) {
                return true
            }
            if !usedIndentation, let previousLine = pendingUserLines.last, !endsCompleteSentence(previousLine) {
                return true
            }
        }

        // 3. Pre-thought / pre-tool / pre-assistant-bullet lookahead safety net:
        //    a short contiguous run of non-empty lines immediately after `> user text`
        //    followed (after 0–1 blank lines) by a thinking header, tool activity line,
        //    live activity spinner, or explicit assistant turn prefix belongs to the user prompt.
        if isFollowedByTurnStartSignal(from: lineIndex, in: lines) {
            return true
        }

        return false
    }

    private static func isDisallowedUserPromptContinuationLine(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty else { return true }
        if trimmed.hasPrefix("```")
            || trimmed.hasPrefix(">")
            || isMarkdownHeading(trimmed)
            || isBarePromptMarker(trimmed)
            || extractUserPrompt(from: trimmed) != nil
            || parseThinkingHeader(from: trimmed) != nil
            || isToolActivityLine(trimmed)
            || isTUINoiseLine(trimmed)
            || isAssistantTurnSpeakerPrefix(trimmed)
        {
            return true
        }

        // Reject Markdown bullet items, numbered list items, and checkbox items.
        if trimmed.hasPrefix("- ")
            || trimmed.hasPrefix("* ")
            || trimmed.hasPrefix("• ")
            || trimmed.hasPrefix("◦ ")
            || trimmed.hasPrefix("▪ ")
            || trimmed.hasPrefix("+ ")
            || matchesWholeOrPrefix(numberedListPrefixRegex, in: trimmed)
            || parseCheckboxPrefix(from: trimmed) != nil
        {
            return true
        }

        return false
    }

    private static func isMarkdownHeading(_ trimmed: String) -> Bool {
        var hashCount = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx] == "#", hashCount < 6 {
            hashCount += 1
            idx = trimmed.index(after: idx)
        }
        guard hashCount > 0, idx < trimmed.endIndex else { return false }
        return trimmed[idx] == " " || trimmed[idx] == "\t"
    }

    private static func isAssistantTurnSpeakerPrefix(_ trimmed: String) -> Bool {
        let bulletPrefixes = ["● ", "✦ ", "◆ ", "⏺ ", "◈ ", "▸ ", "▹ ", "▶ "]
        if bulletPrefixes.contains(where: { trimmed.hasPrefix($0) }) {
            return true
        }
        let lower = trimmed.lowercased()
        let speakerLabels = [
            "assistant:",
            "claude:",
            "antigravity:",
            "codex:",
            "gemini:",
        ]
        return speakerLabels.contains(where: { lower.hasPrefix($0) })
    }

    private static func isTurnStartSignal(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty else { return false }
        if parseThinkingHeader(from: trimmed) != nil || isToolActivityLine(trimmed) {
            return true
        }
        if trimmed.hasPrefix("● ")
            || trimmed.hasPrefix("✦ ")
            || trimmed.hasPrefix("◆ ")
            || trimmed.hasPrefix("⏺ ")
        {
            return true
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("assistant:")
            || lower.hasPrefix("claude:")
            || lower.hasPrefix("antigravity:")
            || lower.hasPrefix("codex:")
        {
            return true
        }
        if extractLiveActivityLabel(fromSingleLine: trimmed) != nil {
            return true
        }
        return false
    }

    private static func isFollowedByTurnStartSignal(
        from startIndex: Int,
        in lines: [String],
        maxContiguousLines: Int = 8
    ) -> Bool {
        var idx = startIndex
        var contiguousCount = 0

        while idx < lines.count {
            let candidateTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if candidateTrimmed.isEmpty {
                break
            }
            if idx > startIndex && isTurnStartSignal(candidateTrimmed) {
                return true
            }
            if isDisallowedUserPromptContinuationLine(candidateTrimmed) {
                return false
            }
            contiguousCount += 1
            if contiguousCount > maxContiguousLines {
                return false
            }
            idx += 1
        }

        guard contiguousCount >= 1 else { return false }

        var blankLinesSkipped = 0
        while idx < lines.count {
            let candidateTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if candidateTrimmed.isEmpty {
                blankLinesSkipped += 1
                if blankLinesSkipped > 1 {
                    return false
                }
                idx += 1
                continue
            }
            return isTurnStartSignal(candidateTrimmed)
        }

        return false
    }

    private static func startsLikeWrappedUserContinuation(_ trimmed: String) -> Bool {
        guard let first = trimmed.first else { return false }
        if first.isLowercase {
            return true
        }
        let continuationLeadingPunctuation: Set<Character> = [
            ")", "]", "}", ",", ";", ":", ".", "/", "-", "_", "'", "\"", "`",
        ]
        return continuationLeadingPunctuation.contains(first)
    }

    private static func endsCompleteSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasSuffix("...") || trimmed.hasSuffix("…") {
            return false
        }
        if let last = trimmed.last, ["\"", "'", "”", "’", ")", "]", "}"].contains(last) {
            let withoutClosing = trimmed.dropLast()
            if let beforeClosing = withoutClosing.last, [".", "?", "!"].contains(beforeClosing) {
                return true
            }
        }
        guard let last = trimmed.last else { return false }
        return last == "." || last == "?" || last == "!"
    }

    private static func joinWrappedUserPromptLines(_ lines: [String]) -> String {
        var result = ""
        for rawPart in lines {
            let part = rawPart.trimmingCharacters(in: .whitespaces)
            guard !part.isEmpty else { continue }
            if result.isEmpty {
                result = part
                continue
            }
            if shouldJoinWrappedUserLineWithoutSpace(previous: result, next: part) {
                result += part
            } else {
                result += " " + part
            }
        }
        return result
    }

    private static func shouldJoinWrappedUserLineWithoutSpace(previous: String, next: String) -> Bool {
        guard previous.count >= 2, let firstNext = next.first else {
            return false
        }
        let beforeLast = previous[previous.index(previous.endIndex, offsetBy: -2)]
        if previous.hasSuffix("-"),
           (beforeLast.isLetter || beforeLast.isNumber),
           (firstNext.isLetter || firstNext.isNumber)
        {
            return true
        }
        if previous.hasSuffix("/"),
           !beforeLast.isWhitespace,
           (firstNext.isLetter || firstNext.isNumber || firstNext == "." || firstNext == "_")
        {
            return true
        }
        return false
    }

    /// Joins consecutive non-code-fence assistant lines when the previous line ends mid-path
    /// (e.g., ends with `/` or breaks inside a long `~/...` or `/Users/...` path token at >=65 cols)
    /// and the next line begins with path characters, keeping long wrapped file paths intact and clickable.
    static func joinWrappedAssistantPathLines(_ lines: [String]) -> [String] {
        guard lines.count > 1 else { return lines }

        var result: [String] = []
        result.reserveCapacity(lines.count)
        var inCodeFence = false

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                result.append(rawLine)
                continue
            }
            if inCodeFence || result.isEmpty || trimmed.isEmpty {
                result.append(rawLine)
                continue
            }

            let previous = result[result.count - 1]
            let prevTrimmedRight = previous.replacingOccurrences(
                of: #"[ \t]+$"#,
                with: "",
                options: .regularExpression
            )
            if shouldJoinWrappedPath(previous: prevTrimmedRight, next: trimmed) {
                result[result.count - 1] = prevTrimmedRight + trimmed
            } else {
                result.append(rawLine)
            }
        }

        return result
    }

    /// Returns `true` when `previous` ends mid-path and `next` continues that path without a space.
    static func shouldJoinWrappedPath(previous: String, next: String) -> Bool {
        guard !previous.isEmpty, let firstNext = next.first else { return false }

        // Never merge into a new markdown structural element (heading, bullet, blockquote, fence, table).
        if next.hasPrefix("# ") || next.hasPrefix("## ") || next.hasPrefix("### ") || next.hasPrefix("#### ")
            || next.hasPrefix("- ") || next.hasPrefix("* ") || next.hasPrefix("• ")
            || next.hasPrefix("> ") || next.hasPrefix("```") || next.hasPrefix("|")
        {
            return false
        }

        // Case 1: previous line ends directly with `/` inside a non-whitespace path token.
        if previous.hasSuffix("/"), previous.count >= 2 {
            let beforeSlash = previous[previous.index(previous.endIndex, offsetBy: -2)]
            if !beforeSlash.isWhitespace && isWrappedPathContinuationStart(firstNext) {
                return true
            }
        }

        // Case 2: line wrapped at >= 65 columns inside an unbroken ~/... or /Users/... (etc.) path token.
        guard previous.count >= 65 else { return false }
        guard isWrappedPathContinuationStart(firstNext) || firstNext == "/" else { return false }

        let rawLastToken: String
        if let lastSpace = previous.lastIndex(where: { $0.isWhitespace }) {
            rawLastToken = String(previous[previous.index(after: lastSpace)...])
        } else {
            rawLastToken = previous
        }
        guard !rawLastToken.isEmpty else { return false }

        let isUnclosedBacktick = rawLastToken.hasPrefix("`") && !rawLastToken.dropFirst().contains("`")
        let token = String(rawLastToken.drop(while: { "`([\"'".contains($0) }))
        guard !token.isEmpty else { return false }

        // Reject tokens that already ended cleanly with closing/sentence punctuation.
        if let lastChar = token.last, ")]\"'`,;!?".contains(lastChar) {
            return false
        }

        let slashCount = token.filter { $0 == "/" }.count
        let looksLikePathPrefix = token.hasPrefix("~/")
            || token.hasPrefix("/Users/")
            || token.hasPrefix("/home/")
            || token.hasPrefix("/root/")
            || token.hasPrefix("./")
            || token.hasPrefix("../")
            || (token.hasPrefix("/") && slashCount >= 2)
            || token.contains(".gemini/")
            || token.contains(".claude/")
            || (isUnclosedBacktick && slashCount >= 1)
        guard looksLikePathPrefix else { return false }

        let rawFirstNextToken: String
        if let firstSpace = next.firstIndex(where: { $0.isWhitespace }) {
            rawFirstNextToken = String(next[..<firstSpace])
        } else {
            rawFirstNextToken = next
        }
        guard !rawFirstNextToken.isEmpty else { return false }

        // Direct mid-path join cues: trailing separator on previous or leading separator on next.
        if let lastChar = token.last, "/-_.".contains(lastChar) {
            return true
        }
        if "/-_.".contains(firstNext) {
            return true
        }
        if isUnclosedBacktick && rawFirstNextToken.contains("`") {
            return true
        }

        // Avoid fusing a complete filename like `Foo.swift` with a following plain English word `and`.
        let lastComponent = token.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let alreadyHasCompleteExtension = hasCompleteFileExtension(lastComponent)
        if alreadyHasCompleteExtension {
            return false
        }

        let trimmedNextToken = rawFirstNextToken.trimmingCharacters(in: CharacterSet(charactersIn: "`)]\"',;:!?"))
        let nextLooksLikePathFragment = trimmedNextToken.contains(".")
            || trimmedNextToken.contains("/")
            || trimmedNextToken.contains("_")
            || trimmedNextToken.contains("-")
            || trimmedNextToken.contains(where: { $0.isNumber })
        return nextLooksLikePathFragment
    }

    private static func isWrappedPathContinuationStart(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-"
    }

    private static func hasCompleteFileExtension(_ component: String) -> Bool {
        guard let dot = component.lastIndex(of: "."), dot > component.startIndex else {
            return false
        }
        let ext = String(component[component.index(after: dot)...])
        guard ext.count >= 1 && ext.count <= 10 else { return false }
        return ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private static func isToolContinuationLine(
        rawLine: String,
        trimmed: String,
        afterBlankLine: Bool
    ) -> Bool {
        if rawLine.hasPrefix("  ") || rawLine.hasPrefix("\t") {
            return true
        }

        let lower = trimmed.lowercased()

        // Diff metadata & hunks.
        if trimmed.hasPrefix("index ")
            || trimmed.hasPrefix("--- a/")
            || trimmed.hasPrefix("+++ b/")
            || trimmed == "--- /dev/null"
            || trimmed == "+++ /dev/null"
        {
            return true
        }

        // Diff +/- lines directly inside a tool run (protect markdown bullets after a blank line).
        if !afterBlankLine && (trimmed.hasPrefix("+") || trimmed.hasPrefix("-")) {
            return true
        }

        // Build / test / compiler log lines.
        if trimmed.hasPrefix("Test Case ")
            || trimmed.hasPrefix("Test Suite ")
            || trimmed.hasPrefix("Executed ")
            || trimmed.hasPrefix("Build ")
            || trimmed.hasPrefix("Compiling ")
            || trimmed.hasPrefix("Linking ")
            || lower.hasPrefix("warning:")
            || lower.hasPrefix("note:")
            || lower.hasPrefix("error:")
            || trimmed == "PASSED"
            || trimmed == "FAILED"
            || trimmed.hasPrefix("PASSED")
            || trimmed.hasPrefix("FAILED")
            || trimmed.contains(" PASSED")
            || trimmed.contains(" FAILED")
        {
            return true
        }

        // Collapsed output indicators (e.g., `... +14 lines`, `ctrl+o to expand`).
        if (trimmed.hasPrefix("... +") || trimmed.hasPrefix("… +")) && lower.contains("line") {
            return true
        }
        if lower.contains("ctrl+o to expand") {
            return true
        }

        return false
    }

    static func deduplicateAdjacentAssistantBlocks(_ blocks: [AgentChatBlock]) -> [AgentChatBlock] {
        guard blocks.count > 1 else { return blocks }

        var result: [AgentChatBlock] = []
        result.reserveCapacity(blocks.count)

        for block in blocks {
            if case .assistantMessage(_, let newText) = block {
                let normalizedNew = normalizedAssistantTextForDedup(newText)
                guard !normalizedNew.isEmpty else { continue }

                if case .assistantMessage(let prevID, let prevText) = result.last {
                    let normalizedPrev = normalizedAssistantTextForDedup(prevText)

                    if normalizedPrev == normalizedNew {
                        let chosenText = newText.count >= prevText.count ? newText : prevText
                        result[result.count - 1] = .assistantMessage(id: prevID, text: chosenText)
                        continue
                    }

                    if normalizedPrev.count >= 8, normalizedNew.hasPrefix(normalizedPrev) {
                        result[result.count - 1] = .assistantMessage(id: prevID, text: newText)
                        continue
                    }

                    if normalizedNew.count >= 24, normalizedPrev.hasPrefix(normalizedNew) {
                        continue
                    }
                }
            }

            result.append(block)
        }

        return result
    }

    private static func normalizedAssistantTextForDedup(_ text: String) -> String {
        text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func coalesceAdjacentToolBlocks(_ blocks: [AgentChatBlock]) -> [AgentChatBlock] {
        guard blocks.count > 1 else { return blocks }

        var result: [AgentChatBlock] = []
        result.reserveCapacity(blocks.count)

        for block in blocks {
            if case .toolActivity(_, _, let newEntries) = block,
               case .toolActivity(let prevID, _, let prevEntries) = result.last
            {
                let mergedEntries = prevEntries + newEntries
                let mergedSummary = summarizeToolEntries(mergedEntries)
                result[result.count - 1] = .toolActivity(
                    id: prevID,
                    summary: mergedSummary,
                    entries: mergedEntries
                )
            } else {
                result.append(block)
            }
        }

        return result
    }

    private static func containsDurationBadge(_ text: String) -> Bool {
        let pattern = #"\(\s*\d+[smh](?:\s+\d+[smh])?\s*\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func isBareShellPrompt(_ trimmed: String) -> Bool {
        if trimmed == "%" || trimmed == "$" {
            return true
        }
        guard trimmed.count <= 80 else { return false }
        if trimmed.hasSuffix(" %") || trimmed.hasSuffix(" $") {
            return true
        }
        if trimmed.hasSuffix("$") && !trimmed.contains(". ") && (trimmed.contains("@") || trimmed.contains(":") || trimmed.contains("-")) {
            return true
        }
        if trimmed.hasSuffix("%") && !trimmed.contains(" ") && (trimmed.contains("@") || trimmed.contains(":") || trimmed.contains("~")) {
            return true
        }
        return false
    }

    private static func isTelemetryLine(_ trimmed: String, lower: String) -> Bool {
        guard trimmed.count <= 80 else { return false }
        if lower.hasPrefix("cost:")
            || lower.hasPrefix("total cost:")
            || lower.hasPrefix("session cost:")
            || lower.hasPrefix("tokens:")
        {
            return true
        }
        let pattern = #"^[↑↓·•\s]*[\d,.]+[kKmM]?\s+tokens(?:\s*[·•|,]\s*.*)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return regex.firstMatch(in: trimmed, range: range) != nil
    }

    private static func isBarePromptMarker(_ trimmedLine: String) -> Bool {
        trimmedLine == "❯" || trimmedLine == "›" || trimmedLine == ">"
    }

    private static func isBoxDrawingChrome(_ trimmedLine: String) -> Bool {
        guard !trimmedLine.isEmpty else { return false }
        // Preserve standard Markdown horizontal rules (`---`).
        if trimmedLine == "---" { return false }
        let chromeChars: Set<Character> = [
            "─", "━", "═", "╭", "╮", "╰", "╯", "│", "┃", "├", "┤", "┬", "┴", "┼", "-", "=", " "
        ]
        var hasBoxChar = false
        for ch in trimmedLine {
            if !chromeChars.contains(ch) {
                return false
            }
            if ch != " " {
                hasBoxChar = true
            }
        }
        // Require at least 3 separator characters so a single `-` isn't dropped.
        return hasBoxChar && trimmedLine.filter { $0 != " " }.count >= 3
    }

    private static func isLikelyChoiceLabel(_ text: String) -> Bool {
        let lower = text.lowercased()
        return choicePrefixes.contains { prefix in
            lower == prefix
                || lower.hasPrefix(prefix + " ")
                || lower.hasPrefix(prefix + ",")
                || lower.hasPrefix(prefix + ".")
                || lower.hasPrefix(prefix + "(")
        }
    }

    private static func stripLeadingToolSymbol(_ line: String) -> String {
        var result = line.trimmingCharacters(in: .whitespaces)
        while let first = result.first, toolLeadingSymbols.contains(first) {
            result = String(result.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return result
    }

    private static func extractFirstParenthesizedArg(from text: String) -> String? {
        guard let openIdx = text.firstIndex(of: "("),
              let closeIdx = text[text.index(after: openIdx)...].firstIndex(of: ")") else {
            return nil
        }
        let inner = text[text.index(after: openIdx)..<closeIdx]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
        return inner.isEmpty ? nil : inner
    }

    private static func extractDiffPath(from line: String) -> String? {
        let tokens = line.split(separator: " ")
        guard tokens.count >= 4 else { return nil }
        let bPath = String(tokens[3])
        if bPath.hasPrefix("b/") {
            return String(bPath.dropFirst(2))
        }
        return bPath
    }

    private static func extractArtifactHints(from lines: [String]) -> [RawArtifactHint] {
        var hints: [RawArtifactHint] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let stripped = stripLeadingToolSymbol(trimmed)

            // 1. Localhost dev server URLs (`http://localhost:NNNN`, `http://127.0.0.1:NNNN`)
            for url in extractLocalhostURLs(from: trimmed) {
                let title = url
                    .replacingOccurrences(of: "https://", with: "")
                    .replacingOccurrences(of: "http://", with: "")
                hints.append(RawArtifactHint(kind: .previewURL, title: title, subtitle: url))
            }

            // 2. File modification tool calls: Edit(...), Write(...), Update(...), diff --git
            if stripped.hasPrefix("Edit(")
                || stripped.hasPrefix("Write(")
                || stripped.hasPrefix("Update(")
                || stripped.hasPrefix("MultiEdit(")
            {
                if let path = extractFirstParenthesizedArg(from: stripped), isPlausibleFilePath(path) {
                    hints.append(makeFileOrPlanHint(path: path))
                }
            } else if stripped.hasPrefix("diff --git"), let path = extractDiffPath(from: stripped) {
                hints.append(makeFileOrPlanHint(path: path))
            } else {
                // 3. Inline `.md` plan files mentioned in prose or tool output
                for planPath in extractPlanFilePaths(from: trimmed) {
                    hints.append(makeFileOrPlanHint(path: planPath))
                }
            }
        }

        return hints
    }

    private static func makeFileOrPlanHint(path: String) -> RawArtifactHint {
        let basename = (path as NSString).lastPathComponent
        let isPlan = planFilenames.contains(basename.lowercased()) || basename.lowercased().hasSuffix("_plan.md")
        return RawArtifactHint(
            kind: isPlan ? .plan : .file,
            title: basename.isEmpty ? path : basename,
            subtitle: path
        )
    }

    private static func isPlausibleFilePath(_ candidate: String) -> Bool {
        guard !candidate.isEmpty, !candidate.contains(" "), !candidate.hasPrefix("http") else {
            return false
        }
        let basename = (candidate as NSString).lastPathComponent
        return basename.contains(".") || candidate.contains("/")
    }

    private static func extractLocalhostURLs(from line: String) -> [String] {
        let pattern = #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0):\d+(?:/[^\s\)\]`"'>,]*)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        return regex.matches(in: line, range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: line) else { return nil }
            var url = String(line[swiftRange])
            while let last = url.last, [".", ",", ";", ":"].contains(last) {
                url.removeLast()
            }
            return url
        }
    }

    private static func extractPlanFilePaths(from line: String) -> [String] {
        let pattern = #"(?:[A-Za-z0-9_.\-/~]+/)?(?:task|implementation_plan|walkthrough|plan|spec|design|todo)\.md\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        return regex.matches(in: line, range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: line) else { return nil }
            return String(line[swiftRange])
        }
    }

    private struct ParsedCheckboxPrefix {
        let isChecked: Bool
        let remainder: String
    }

    private static func parseCheckboxPrefix(from text: String) -> ParsedCheckboxPrefix? {
        let checkedPrefixes = ["[x] ", "[X] ", "☑ ", "◉ "]
        for prefix in checkedPrefixes where text.hasPrefix(prefix) {
            let remainder = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            guard !remainder.isEmpty else { return nil }
            return ParsedCheckboxPrefix(isChecked: true, remainder: remainder)
        }
        let uncheckedPrefixes = ["[ ] ", "☐ ", "◯ "]
        for prefix in uncheckedPrefixes where text.hasPrefix(prefix) {
            let remainder = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            guard !remainder.isEmpty else { return nil }
            return ParsedCheckboxPrefix(isChecked: false, remainder: remainder)
        }
        return nil
    }

    private static func parseChoiceOption(from trimmedLine: String) -> AgentChoiceOption? {
        parseChoiceOptionWithMeta(from: trimmedLine)?.option
    }

    private static func parseChoiceOptionWithMeta(
        from trimmedLine: String
    ) -> (option: AgentChoiceOption, hasCheckbox: Bool)? {
        var hasCursor = false
        var hasCheckbox = false
        var isChecked = false
        var working = trimmedLine

        if let first = working.first, first == "❯" || first == "›" || first == ">" {
            hasCursor = true
            working = working.dropFirst().trimmingCharacters(in: .whitespaces)
        } else if let first = working.first, first == "•" || first == "*" {
            working = working.dropFirst().trimmingCharacters(in: .whitespaces)
        }

        if let checkbox = parseCheckboxPrefix(from: working) {
            hasCheckbox = true
            isChecked = checkbox.isChecked
            working = checkbox.remainder
        }

        guard let (number, rawLabel) = parseOptionNumber(from: working) else {
            return nil
        }

        var label = rawLabel
        if !hasCheckbox, let checkbox = parseCheckboxPrefix(from: label) {
            hasCheckbox = true
            isChecked = checkbox.isChecked
            label = checkbox.remainder
        }

        let isSelected = isChecked || hasCursor
        return (
            option: AgentChoiceOption(number: number, label: label, isSelected: isSelected),
            hasCheckbox: hasCheckbox
        )
    }

    private static func parseOptionNumber(from text: String) -> (number: Int, label: String)? {
        var idx = text.startIndex
        while idx < text.endIndex, text[idx].isASCII, text[idx].isNumber {
            idx = text.index(after: idx)
        }
        guard idx > text.startIndex, idx < text.endIndex else { return nil }
        let delimiter = text[idx]
        guard delimiter == "." || delimiter == ")" else { return nil }

        let afterDelimiter = text.index(after: idx)
        guard afterDelimiter < text.endIndex, text[afterDelimiter].isWhitespace else { return nil }
        let label = text[afterDelimiter...].trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, let number = Int(text[..<idx]) else { return nil }
        return (number, label)
    }

    private static func isModeModelStatusFooter(_ trimmed: String, lower: String) -> Bool {
        guard trimmed.count <= 100 else { return false }
        if lower.hasPrefix("auto · ") || lower.contains("  auto · ") {
            return true
        }
        if lower.contains("auto · ") && (trimmed.hasSuffix("·") || effortTokens.contains(where: { lower.hasSuffix("· \($0)") })) {
            return true
        }
        let parts = trimmed
            .split(separator: "·", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard parts.count == 3 else { return false }
        guard parts.allSatisfy({ $0.count <= 36 && !$0.hasSuffix(".") && !$0.hasSuffix("?") && !$0.hasSuffix("!") }) else {
            return false
        }
        let firstLower = parts[0].lowercased()
        let thirdLower = parts[2].lowercased()
        let modeTokens: Set<String> = ["auto", "plan", "ask", "agent", "chat", "code", "edit", "fast", "manual", "yolo", "default", "review", "bypass"]
        return modeTokens.contains(firstLower) || effortTokens.contains(thirdLower)
    }

    private static func parseHorizontalTUIPicker(from tail: [String]) -> AgentInteractiveQuestion? {
        guard !tail.isEmpty else { return nil }

        let hasNavOrPaginationInTail = tail.contains {
            isNavigationHintLine($0) || containsPaginationFooter($0)
        }

        let scanFloor = max(0, tail.count - 15)
        for lineIndex in stride(from: tail.count - 1, through: scanFloor, by: -1) {
            let rawLine = tail[lineIndex]
            guard !rawLine.isEmpty,
                  !isPaginationFooterLine(rawLine),
                  !isSliderTrackLine(rawLine)
            else {
                continue
            }

            let (cleaned, hadLeadingTrack) = stripLeadingSliderTrackPrefix(from: rawLine)
            guard !cleaned.isEmpty,
                  parseThinkingHeader(from: cleaned) == nil,
                  !isToolActivityLine(cleaned),
                  !isNavigationHintLine(cleaned)
            else {
                continue
            }

            let aboveStart = max(0, lineIndex - 3)
            let hasSliderTrackAbove = (aboveStart..<lineIndex).contains { isSliderTrackLine(tail[$0]) }
            let hasImmediateSliderTrack = hadLeadingTrack
                || (lineIndex > 0 && isSliderTrackLine(tail[lineIndex - 1]))
            let headingAboveStart = max(0, lineIndex - 4)
            let hasFocusHeadingAbove = (headingAboveStart..<lineIndex).contains { focusHeadingText(from: tail[$0]) != nil }

            let hasInlineCursor = cleaned.contains(where: { horizontalTUICursorChars.contains($0) })
            let nextLineHasCursor = (lineIndex + 1 < tail.count)
                && tail[lineIndex + 1].first.map({ horizontalTUICursorChars.contains($0) }) == true

            guard hasInlineCursor || (hasImmediateSliderTrack && nextLineHasCursor) else {
                continue
            }

            guard var parsedOptions = parseHorizontalOptionTokens(
                from: cleaned,
                allowSingleSpaceFallback: hasImmediateSliderTrack
            ) else {
                continue
            }

            var lastOptionLineIndex = lineIndex
            if lineIndex + 1 < tail.count {
                let nextLine = tail[lineIndex + 1]
                if let wrappedOptions = extractWrappedHorizontalOptions(
                    from: nextLine,
                    existingOptions: parsedOptions
                ), !wrappedOptions.isEmpty {
                    let existingLower = Set(parsedOptions.map { $0.label.lowercased() })
                    let fresh = wrappedOptions.filter { !existingLower.contains($0.label.lowercased()) }
                    if !fresh.isEmpty {
                        parsedOptions.append(contentsOf: fresh)
                        lastOptionLineIndex = lineIndex + 1
                    }
                }
            }

            guard parsedOptions.count >= 2,
                  parsedOptions.contains(where: \.isSelected)
            else {
                continue
            }

            let hasStrongTUIEvidence = hadLeadingTrack
                || hasSliderTrackAbove
                || hasFocusHeadingAbove
                || hasNavOrPaginationInTail
            guard hasStrongTUIEvidence else {
                continue
            }

            let trailingLines = (lastOptionLineIndex + 1 < tail.count)
                ? Array(tail[(lastOptionLineIndex + 1)...])
                : []
            let nonEmptyTrailing = trailingLines.filter { !$0.isEmpty }
            guard nonEmptyTrailing.count <= 4 else {
                continue
            }
            let hasDisallowedTrailing = nonEmptyTrailing.contains { line in
                extractUserPrompt(from: line) != nil
                    || isToolActivityLine(line)
                    || parseThinkingHeader(from: line) != nil
            }
            guard !hasDisallowedTrailing else {
                continue
            }

            let options = parsedOptions.enumerated().map { offset, item in
                AgentChoiceOption(number: offset + 1, label: item.label, isSelected: item.isSelected)
            }
            let heading = findHorizontalPickerHeadingBefore(index: lineIndex, in: tail)

            return AgentInteractiveQuestion(
                prompt: heading,
                options: options,
                isApprovalPrompt: false,
                isNumbered: false,
                allowsMultipleSelection: false,
                usesCheckboxTUI: false,
                isHorizontalPicker: true,
                isInteractiveTUIPicker: true
            )
        }

        return nil
    }

    private static func stripLeadingSliderTrackPrefix(from line: String) -> (cleaned: String, strippedTrack: Bool) {
        let trackChars: Set<Character> = ["─", "━", "═", "-", "●", "◎", "○", "◉", "◯", "◌", " ", "\t"]
        let visibleTrackChars: Set<Character> = ["─", "━", "═", "-", "●", "◎", "○", "◉", "◯", "◌"]

        var idx = line.startIndex
        var visibleCount = 0
        var hasRuleChar = false
        while idx < line.endIndex, trackChars.contains(line[idx]) {
            let ch = line[idx]
            if visibleTrackChars.contains(ch) {
                visibleCount += 1
            }
            if ch == "─" || ch == "━" || ch == "═" || ch == "-" {
                hasRuleChar = true
            }
            idx = line.index(after: idx)
        }

        guard visibleCount >= 2, hasRuleChar, idx < line.endIndex else {
            return (line, false)
        }
        let cleaned = String(line[idx...]).trimmingCharacters(in: .whitespaces)
        return (cleaned, true)
    }

    private static func parseHorizontalOptionTokens(
        from cleanedLine: String,
        allowSingleSpaceFallback: Bool
    ) -> [(label: String, isSelected: Bool)]? {
        func parseSegments(_ rawSegments: [String]) -> [(label: String, isSelected: Bool)]? {
            var merged: [String] = []
            var pendingCursor = false
            for seg in rawSegments {
                let trimmed = seg.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                if trimmed.count == 1, let ch = trimmed.first, horizontalTUICursorChars.contains(ch) {
                    pendingCursor = true
                    continue
                }
                if pendingCursor {
                    merged.append("▸ \(trimmed)")
                    pendingCursor = false
                } else {
                    merged.append(trimmed)
                }
            }
            guard !merged.isEmpty else { return nil }

            var results: [(label: String, isSelected: Bool)] = []
            for segment in merged {
                var isSelected = false
                var label = segment
                if let first = label.first, horizontalTUICursorChars.contains(first) {
                    let afterCursor = label.dropFirst()
                    guard afterCursor.first?.isWhitespace == true else { return nil }
                    isSelected = true
                    label = afterCursor.trimmingCharacters(in: .whitespaces)
                }
                guard isValidHorizontalOptionLabel(label) else { return nil }
                results.append((label: label, isSelected: isSelected))
            }
            return results
        }

        let wideSplit = splitByWideWhitespace(cleanedLine)
        if wideSplit.count >= 2, let parsed = parseSegments(wideSplit) {
            return parsed
        }

        if allowSingleSpaceFallback {
            let tokens = cleanedLine.split(whereSeparator: \.isWhitespace).map(String.init)
            if tokens.count >= 2 && tokens.count <= 6, let parsed = parseSegments(tokens) {
                return parsed
            }
        }

        return nil
    }

    private static func splitByWideWhitespace(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var spaceRun = 0

        for ch in text {
            if ch == "\t" {
                if !current.trimmingCharacters(in: .whitespaces).isEmpty {
                    parts.append(current.trimmingCharacters(in: .whitespaces))
                }
                current = ""
                spaceRun = 0
            } else if ch == " " {
                spaceRun += 1
                current.append(ch)
            } else {
                if spaceRun >= 2 {
                    let trimmed = current.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty {
                        parts.append(trimmed)
                    }
                    current = String(ch)
                } else {
                    current.append(ch)
                }
                spaceRun = 0
            }
        }

        let trimmed = current.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            parts.append(trimmed)
        }
        return parts
    }

    private static func isValidHorizontalOptionLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.count <= 28 else { return false }
        guard !containsPaginationFooter(label), !isSliderTrackLine(label) else { return false }
        guard !label.contains(". "),
              !label.hasSuffix("."),
              !label.hasSuffix("?"),
              !label.hasSuffix("!"),
              !label.hasSuffix(":")
        else {
            return false
        }
        guard !looksLikeToolCallInvocation(label) else { return false }
        guard label.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        return true
    }

    private static func extractWrappedHorizontalOptions(
        from nextLine: String,
        existingOptions: [(label: String, isSelected: Bool)]
    ) -> [(label: String, isSelected: Bool)]? {
        let trimmed = nextLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              !isPaginationFooterLine(trimmed),
              !isSliderTrackLine(trimmed),
              !isNavigationHintLine(trimmed),
              !isTUINoiseLine(trimmed)
        else {
            return nil
        }

        // Case 1: Standalone wrapped option(s) on their own line (e.g. `xhigh`, `▸ xhigh`, `high   xhigh`).
        let wideParts = splitByWideWhitespace(trimmed)
        if wideParts.count <= 3 {
            let wordCount = trimmed.split(whereSeparator: \.isWhitespace).count
            if wordCount <= 4, let parsed = parseHorizontalOptionTokens(from: trimmed, allowSingleSpaceFallback: true) {
                if parsed.allSatisfy({ opt in
                    let isSingleToken = !opt.label.contains(" ")
                    return isSingleToken && (knownHorizontalOptionTokens.contains(opt.label.lowercased()) || existingOptions.allSatisfy { !$0.label.contains(" ") })
                }) {
                    return parsed
                }
            }
        }

        // Case 2: Wrapped single option token concatenated before a description sentence
        // (e.g. `xhigh Balanced speed and reasoning quality for most` or `▸ xhigh Balanced...`).
        var working = trimmed
        var isSelected = false
        if let first = working.first, horizontalTUICursorChars.contains(first) {
            let after = working.dropFirst()
            if after.first?.isWhitespace == true {
                isSelected = true
                working = after.trimmingCharacters(in: .whitespaces)
            }
        }

        let words = working.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count >= 2 else { return nil }
        let firstWord = words[0]
        let secondWord = words[1]

        guard isValidHorizontalOptionLabel(firstWord), firstWord.count <= 16 else {
            return nil
        }

        let isKnownOption = knownHorizontalOptionTokens.contains(firstWord.lowercased())
        let existingAreLowercaseSingleWords = existingOptions.allSatisfy { opt in
            !opt.label.contains(" ") && opt.label == opt.label.lowercased()
        }
        let firstIsLowercaseIdent = firstWord == firstWord.lowercased()
            && firstWord.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let secondStartsSentence = secondWord.first?.isUppercase == true

        guard secondStartsSentence else {
            return nil
        }
        if existingAreLowercaseSingleWords && !firstIsLowercaseIdent {
            return nil
        }
        if isKnownOption || (existingAreLowercaseSingleWords && firstIsLowercaseIdent) {
            return [(label: firstWord, isSelected: isSelected)]
        }

        return nil
    }

    private static func findHorizontalPickerHeadingBefore(index: Int, in tail: [String]) -> String {
        guard index > 0 else { return "Select Option" }
        let floor = max(0, index - 5)

        // First prefer an explicit focus-arrow heading (e.g. `Effort ◂`).
        for candidateIndex in stride(from: index - 1, through: floor, by: -1) {
            if let heading = focusHeadingText(from: tail[candidateIndex]) {
                return heading
            }
        }

        for candidateIndex in stride(from: index - 1, through: floor, by: -1) {
            let line = tail[candidateIndex]
            if line.isEmpty
                || isSliderTrackLine(line)
                || containsPaginationFooter(line)
                || isTUINoiseLine(line)
                || isBarePromptMarker(line)
                || line.count > 48
            {
                continue
            }
            if splitByWideWhitespace(line).count >= 2 {
                continue
            }
            return line
        }

        return "Select Option"
    }

    private static func focusHeadingText(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 48,
              let last = trimmed.last,
              last == "◂" || last == "◀"
        else {
            return nil
        }
        let cleaned = String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func looksLikeToolCallInvocation(_ text: String) -> Bool {
        matchesWholeOrPrefix(toolCallInvocationRegex, in: text)
    }

    private static func parseUnnumberedCursorQuestion(from transcript: String) -> AgentInteractiveQuestion? {
        let rawLines = transcript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !isBoxDrawingChrome($0) }

        let tail = Array(rawLines.suffix(30))
        guard !tail.isEmpty else { return nil }

        let hasNavHintInTail = tail.contains { isNavigationHintLine($0) }
        let hasMultiSelectNavHintInTail = tail.contains { isMultiSelectNavigationHintLine($0) }

        for cursorIndex in stride(from: tail.count - 1, through: 0, by: -1) {
            guard let cursorOption = extractUnnumberedCursorOption(from: tail[cursorIndex]) else {
                continue
            }

            // Collect contiguous short option lines immediately above cursorIndex.
            var aboveOptions: [(index: Int, label: String, isChecked: Bool, hasCheckbox: Bool)] = []
            var upIdx = cursorIndex - 1
            while upIdx >= 0 {
                let candidate = tail[upIdx]
                guard let parsed = parseUnnumberedAdjacentOption(from: candidate) else { break }
                aboveOptions.append((index: upIdx, label: parsed.label, isChecked: parsed.isChecked, hasCheckbox: parsed.hasCheckbox))
                upIdx -= 1
            }
            aboveOptions.reverse()

            // Collect contiguous short option lines immediately below cursorIndex.
            var belowOptions: [(index: Int, label: String, isChecked: Bool, hasCheckbox: Bool)] = []
            var downIdx = cursorIndex + 1
            while downIdx < tail.count {
                let candidate = tail[downIdx]
                guard let parsed = parseUnnumberedAdjacentOption(from: candidate) else { break }
                belowOptions.append((index: downIdx, label: parsed.label, isChecked: parsed.isChecked, hasCheckbox: parsed.hasCheckbox))
                downIdx += 1
            }

            let hasAdjacentOption = !aboveOptions.isEmpty || !belowOptions.isEmpty
            let hasNearbyNavHint = hasNavHintInTail
                && tail[cursorIndex..<tail.count].contains { isNavigationHintLine($0) }
            let startsWithChoiceWord = startsWithUnnumberedChoiceWord(cursorOption.label)
            let hasCheckboxMarkers = cursorOption.hasCheckbox
                || aboveOptions.contains(where: \.hasCheckbox)
                || belowOptions.contains(where: \.hasCheckbox)

            // Confirm this is a genuine interactive menu, not a bare user chat prompt.
            guard (hasNearbyNavHint && hasAdjacentOption)
                || (startsWithChoiceWord && hasAdjacentOption)
                || (hasCheckboxMarkers && hasAdjacentOption) else {
                continue
            }

            var rawOptions: [(index: Int, label: String, isSelected: Bool)] = []
            for item in aboveOptions {
                rawOptions.append((index: item.index, label: item.label, isSelected: item.isChecked))
            }
            rawOptions.append((index: cursorIndex, label: cursorOption.label, isSelected: true))
            for item in belowOptions {
                rawOptions.append((index: item.index, label: item.label, isSelected: item.isChecked))
            }

            guard rawOptions.count >= 2,
                  let firstOptionIndex = rawOptions.first?.index,
                  let lastOptionIndex = rawOptions.last?.index else {
                continue
            }

            // Ensure the unnumbered menu sits at the active end of `tail`:
            // only blank lines, navigation hints, TUI noise, bare prompt markers, or a secondary
            // TUI picker sub-section (e.g. an unfocused Effort slider + `[1-6 of 7 items]`) may follow.
            let trailingLines = (lastOptionIndex + 1 < tail.count)
                ? Array(tail[(lastOptionIndex + 1)...])
                : []
            let hasOnlyNoiseAfterMenu = trailingLines.allSatisfy { line in
                line.isEmpty
                    || isNavigationHintLine(line)
                    || isTUINoiseLine(line)
                    || isBarePromptMarker(line)
            }
            let hasTrailingTUISubsection: Bool = {
                let nonEmpty = trailingLines.filter { !$0.isEmpty }
                guard !nonEmpty.isEmpty, nonEmpty.count <= 8 else { return false }
                let hasPickerChrome = nonEmpty.contains { isSliderTrackLine($0) || containsPaginationFooter($0) }
                guard hasPickerChrome else { return false }
                return !nonEmpty.contains { line in
                    extractUserPrompt(from: line) != nil
                        || isToolActivityLine(line)
                        || parseThinkingHeader(from: line) != nil
                }
            }()
            guard hasOnlyNoiseAfterMenu || hasTrailingTUISubsection else {
                continue
            }

            let options = rawOptions.enumerated().map { offset, item in
                AgentChoiceOption(number: offset + 1, label: item.label, isSelected: item.isSelected)
            }
            let prompt = findPromptBefore(index: firstOptionIndex, in: tail)
            let isApproval = isApprovalContext(prompt: prompt, options: options)
            let usesCheckboxTUI = hasCheckboxMarkers || hasMultiSelectNavHintInTail
            let allowsMulti = usesCheckboxTUI || hasMultiSelectCue(prompt: prompt, trailingLines: trailingLines)

            return AgentInteractiveQuestion(
                prompt: prompt,
                options: options,
                isApprovalPrompt: isApproval,
                isNumbered: false,
                allowsMultipleSelection: allowsMulti,
                usesCheckboxTUI: usesCheckboxTUI,
                isHorizontalPicker: false,
                isInteractiveTUIPicker: !isApproval
            )
        }

        return nil
    }

    private static func parseUnnumberedCheckboxQuestion(from tail: [String]) -> AgentInteractiveQuestion? {
        var clusters: [[(index: Int, label: String, isChecked: Bool)]] = []
        var current: [(index: Int, label: String, isChecked: Bool)] = []

        for (index, line) in tail.enumerated() {
            var working = line
            if let first = working.first, first == "-" || first == "*" || first == "•" {
                let afterBullet = working.dropFirst()
                if afterBullet.first?.isWhitespace == true {
                    working = afterBullet.trimmingCharacters(in: .whitespaces)
                }
            }
            guard let checkbox = parseCheckboxPrefix(from: working),
                  parseOptionNumber(from: checkbox.remainder) == nil else {
                if !current.isEmpty {
                    clusters.append(current)
                    current = []
                }
                continue
            }
            current.append((index: index, label: checkbox.remainder, isChecked: checkbox.isChecked))
        }
        if !current.isEmpty {
            clusters.append(current)
        }

        guard let candidate = clusters.last,
              candidate.count >= 2,
              let firstIndex = candidate.first?.index,
              let lastIndex = candidate.last?.index else {
            return nil
        }

        let trailingLines = (lastIndex + 1 < tail.count)
            ? Array(tail[(lastIndex + 1)...])
            : []
        let hasOnlyNoiseAfterMenu = trailingLines.allSatisfy { line in
            line.isEmpty
                || isNavigationHintLine(line)
                || isTUINoiseLine(line)
                || isBarePromptMarker(line)
        }
        guard hasOnlyNoiseAfterMenu else { return nil }

        let options = candidate.enumerated().map { offset, item in
            AgentChoiceOption(number: offset + 1, label: item.label, isSelected: item.isChecked)
        }
        let prompt = findPromptBefore(index: firstIndex, in: tail)
        let isApproval = isApprovalContext(prompt: prompt, options: options)

        return AgentInteractiveQuestion(
            prompt: prompt,
            options: options,
            isApprovalPrompt: isApproval,
            isNumbered: false,
            allowsMultipleSelection: true,
            usesCheckboxTUI: true
        )
    }

    private static func extractUnnumberedCursorOption(
        from trimmedLine: String
    ) -> (label: String, isChecked: Bool, hasCheckbox: Bool)? {
        guard let first = trimmedLine.first, tuiCursorChars.contains(first) else {
            return nil
        }
        guard parseThinkingHeader(from: trimmedLine) == nil,
              !isToolActivityLine(trimmedLine),
              !isTUINoiseLine(trimmedLine),
              extractLiveActivityLabel(fromSingleLine: trimmedLine) == nil
        else {
            return nil
        }
        let afterMarker = trimmedLine.dropFirst()
        guard afterMarker.first?.isWhitespace == true else { return nil }
        var working = afterMarker.trimmingCharacters(in: .whitespaces)
        var hasCheckbox = false
        var isChecked = false
        if let checkbox = parseCheckboxPrefix(from: working) {
            hasCheckbox = true
            isChecked = checkbox.isChecked
            working = checkbox.remainder
        }
        guard !working.isEmpty, working.count <= 65 else { return nil }
        guard !working.contains(". ") else { return nil }
        guard !looksLikeToolCallInvocation(working) else { return nil }
        guard parseOptionNumber(from: working) == nil else { return nil }
        return (label: working, isChecked: isChecked, hasCheckbox: hasCheckbox)
    }

    private static func parseUnnumberedAdjacentOption(
        from trimmedLine: String
    ) -> (label: String, isChecked: Bool, hasCheckbox: Bool)? {
        if let checkbox = parseCheckboxPrefix(from: trimmedLine),
           parseOptionNumber(from: checkbox.remainder) == nil {
            guard checkbox.remainder.count <= 65, !checkbox.remainder.contains(". ") else {
                return nil
            }
            return (label: checkbox.remainder, isChecked: checkbox.isChecked, hasCheckbox: true)
        }
        guard isContiguousUnnumberedOptionLine(trimmedLine) else { return nil }
        return (label: trimmedLine, isChecked: false, hasCheckbox: false)
    }

    private static func isUnnumberedMenuHeadingLine(_ trimmedLine: String) -> Bool {
        if focusHeadingText(from: trimmedLine) != nil {
            return true
        }
        let lower = trimmedLine.lowercased()
        let headingPrefixes = [
            "select model",
            "choose model",
            "choose a model",
            "switch model",
            "pick a model",
            "available models",
            "select an option",
            "choose an option",
        ]
        if headingPrefixes.contains(where: { lower == $0 || lower.hasPrefix($0 + " ") }) {
            return true
        }
        return false
    }

    private static func isContiguousUnnumberedOptionLine(_ trimmedLine: String) -> Bool {
        guard !trimmedLine.isEmpty, trimmedLine.count <= 65 else { return false }
        if isTUINoiseLine(trimmedLine)
            || isNavigationHintLine(trimmedLine)
            || isBarePromptMarker(trimmedLine)
            || containsPaginationFooter(trimmedLine)
            || isSliderTrackLine(trimmedLine)
            || isUnnumberedMenuHeadingLine(trimmedLine)
        {
            return false
        }
        if isToolActivityLine(trimmedLine) {
            return false
        }
        if parseThinkingHeader(from: trimmedLine) != nil {
            return false
        }
        // Reject thinking headers, spinner glyphs, and disclosure/cursor indicators.
        if let first = trimmedLine.first,
           first == "▾" || first == "▸" || first == "▹" || first == "▶"
            || isBrailleSpinnerChar(first)
            || first == "✻" || first == "✶" || first == "✽" || first == "✢"
        {
            return false
        }
        let lower = trimmedLine.lowercased()
        if lower.contains("thought for ") || lower.contains("tokens") {
            return false
        }
        // Reject multi-sentence / mid-sentence prose lines.
        if trimmedLine.contains(". ") {
            return false
        }
        // Stop at another cursor line (likely a prior user message) or a question/header/sentence.
        if let first = trimmedLine.first, tuiCursorChars.contains(first) {
            return false
        }
        if trimmedLine.hasSuffix("?") || trimmedLine.hasSuffix(":") {
            return false
        }
        if trimmedLine.hasSuffix(".") && !trimmedLine.hasSuffix("...") && trimmedLine.contains(" ") {
            return false
        }
        return true
    }

    private static func isNavigationHintLine(_ trimmedLine: String) -> Bool {
        guard !trimmedLine.isEmpty else { return false }
        if containsPaginationFooter(trimmedLine) {
            return true
        }
        let lower = trimmedLine.lowercased()
        return navigationHintSubstrings.contains { lower.contains($0) }
    }

    private static func isMultiSelectNavigationHintLine(_ trimmedLine: String) -> Bool {
        guard !trimmedLine.isEmpty else { return false }
        let lower = trimmedLine.lowercased()
        return multiSelectNavHintSubstrings.contains { lower.contains($0) }
    }

    private static func hasMultiSelectCue(prompt: String?, trailingLines: [String]) -> Bool {
        if let prompt, containsMultiSelectCue(in: prompt) {
            return true
        }
        return trailingLines.contains { containsMultiSelectCue(in: $0) }
    }

    private static func containsMultiSelectCue(in text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let lower = text.lowercased()
        return multiSelectQuestionCues.contains { lower.contains($0) }
    }

    private static func isAllowedOptionContinuationLine(_ trimmedLine: String) -> Bool {
        guard !trimmedLine.isEmpty else { return false }
        if isTUINoiseLine(trimmedLine) || isNavigationHintLine(trimmedLine) || isBarePromptMarker(trimmedLine) {
            return false
        }
        if isToolActivityLine(trimmedLine) {
            return false
        }
        if trimmedLine.hasPrefix("#")
            || trimmedLine.hasPrefix("- ")
            || trimmedLine.hasPrefix("* ")
            || trimmedLine.hasPrefix("• ")
            || trimmedLine.hasPrefix("◦ ")
            || trimmedLine.hasPrefix("▪ ")
        {
            return false
        }
        if extractUserPrompt(from: trimmedLine) != nil {
            return false
        }
        return true
    }

    private static func isQuestionOrChoicePrompt(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasSuffix("?") {
            return true
        }
        let lower = trimmed.lowercased()
        return questionChoiceCues.contains { containsWordPrefixedCue($0, in: lower) }
    }

    private static func containsWordPrefixedCue(_ cue: String, in lowercasedText: String) -> Bool {
        var searchStart = lowercasedText.startIndex
        while let range = lowercasedText.range(of: cue, range: searchStart..<lowercasedText.endIndex) {
            if range.lowerBound == lowercasedText.startIndex {
                return true
            }
            let prevIndex = lowercasedText.index(before: range.lowerBound)
            if !lowercasedText[prevIndex].isLetter {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    private static func startsWithUnnumberedChoiceWord(_ label: String) -> Bool {
        let lower = label.lowercased()
        return unnumberedChoicePrefixes.contains { prefix in
            lower == prefix
                || lower.hasPrefix(prefix + " ")
                || lower.hasPrefix(prefix + ",")
                || lower.hasPrefix(prefix + ".")
                || lower.hasPrefix(prefix + "(")
        }
    }

    private static func findPromptBefore(index: Int, in lines: [String]) -> String? {
        guard index > 0 else { return nil }
        var fallbackCandidate: String?
        for candidateIndex in stride(from: index - 1, through: max(0, index - 5), by: -1) {
            let line = lines[candidateIndex]
            if line.isEmpty
                || parseChoiceOption(from: line) != nil
                || isBarePromptMarker(line)
                || isTUINoiseLine(line)
                || containsPaginationFooter(line)
                || isSliderTrackLine(line)
            {
                continue
            }
            if let heading = focusHeadingText(from: line) {
                return heading
            }
            if isToolActivityLine(line) {
                // Keep looking one step higher unless nothing else is found,
                // or return the tool line only if it asks a question.
                if line.hasSuffix("?") {
                    return stripLeadingToolSymbol(line)
                }
                continue
            }
            if line.hasSuffix("?") {
                return line
            }
            if fallbackCandidate == nil {
                if line.hasSuffix(":") {
                    return line
                }
                fallbackCandidate = line
            }
        }
        return fallbackCandidate
    }

    private static func isApprovalContext(prompt: String?, options: [AgentChoiceOption]) -> Bool {
        if let prompt {
            let lowered = prompt.lowercased()
            if approvalKeywords.contains(where: { lowered.contains($0) }) {
                return true
            }
        }
        let optionLabels = options.map { $0.label.lowercased() }
        let hasYes = optionLabels.contains { $0 == "yes" || $0.hasPrefix("yes,") || $0.hasPrefix("yes ") || $0.hasPrefix("allow") || $0.hasPrefix("approve") }
        let hasNo = optionLabels.contains { $0 == "no" || $0.hasPrefix("no,") || $0.hasPrefix("no ") || $0.hasPrefix("deny") || $0.hasPrefix("cancel") }
        return hasYes && hasNo
    }

    private static func isStandaloneApprovalPrompt(_ line: String) -> Bool {
        let lower = line.lowercased()
        if lower.contains("[y/n]") || lower.contains("(y/n)") || lower.contains("[y/n/a]") || lower.contains("yes/no") {
            return true
        }
        if line.hasSuffix("?") && (lower.contains("allow") || lower.contains("approve") || lower.contains("proceed")) {
            return true
        }
        return false
    }

    private static func trimBlankBoundaryLines(_ lines: [String]) -> [String] {
        var result = lines
        while let first = result.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            result.removeFirst()
        }
        while let last = result.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            result.removeLast()
        }
        return result
    }
}

// MARK: - Slash Command Catalog & Conversation Reconciler

/// Built-in slash command descriptor for AI agent CLI sessions.
struct AgentSlashCommand: Identifiable, Equatable, Sendable {
    let command: String
    let title: String
    let description: String
    let clearsConversation: Bool

    var id: String { command }

    init(
        command: String,
        title: String,
        description: String,
        clearsConversation: Bool = false
    ) {
        self.command = command
        self.title = title
        self.description = description
        self.clearsConversation = clearsConversation
    }
}

/// Pure, unit-testable catalog and prefix/keyword matcher for AI agent slash commands.
enum AgentSlashCommandCatalog {
    static let all: [AgentSlashCommand] = [
        AgentSlashCommand(
            command: "/compact",
            title: "Compact",
            description: "Summarize & free context window"
        ),
        AgentSlashCommand(
            command: "/status",
            title: "Status",
            description: "Show session & model status"
        ),
        AgentSlashCommand(
            command: "/model",
            title: "Model",
            description: "Switch active AI model"
        ),
        AgentSlashCommand(
            command: "/cost",
            title: "Cost",
            description: "Show token usage & cost"
        ),
        AgentSlashCommand(
            command: "/diff",
            title: "Diff",
            description: "Inspect current git diff"
        ),
        AgentSlashCommand(
            command: "/help",
            title: "Help",
            description: "List available agent commands"
        ),
        AgentSlashCommand(
            command: "/review",
            title: "Review",
            description: "Review recent changes"
        ),
        AgentSlashCommand(
            command: "/clear",
            title: "Clear",
            description: "Start a fresh conversation",
            clearsConversation: true
        ),
    ]

    /// Returns matching slash commands when `query` starts with `/` and contains no whitespace yet.
    static func matching(query: String) -> [AgentSlashCommand] {
        let trimmedLeading = query.drop(while: { $0 == " " || $0 == "\t" })
        guard trimmedLeading.hasPrefix("/") else { return [] }
        if trimmedLeading.contains(where: { $0.isWhitespace }) {
            return []
        }

        let normalized = trimmedLeading.lowercased()
        if normalized == "/" {
            return all
        }

        let prefixMatches = all.filter { $0.command.lowercased().hasPrefix(normalized) }
        if !prefixMatches.isEmpty {
            return prefixMatches
        }

        let suffix = String(normalized.dropFirst())
        return all.filter { cmd in
            cmd.title.lowercased().contains(suffix)
                || cmd.description.lowercased().contains(suffix)
        }
    }

    /// Returns `true` when `input` begins with a slash command token (e.g. `/status`, `/model sonnet`).
    static func isSlashCommand(_ input: String) -> Bool {
        commandToken(from: input) != nil
    }

    /// Extracts the leading `/command` token from `input`, or `nil` if `input` is not a slash command.
    static func commandToken(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let token = String(trimmed.prefix(while: { !$0.isWhitespace }))
        return token.count >= 2 ? token : nil
    }

    /// Returns `true` when the slash command is intended to wipe the conversation (e.g. `/clear`).
    static func clearsConversation(for input: String) -> Bool {
        guard let token = commandToken(from: input)?.lowercased() else { return false }
        if let matched = all.first(where: { $0.command.lowercased() == token }) {
            return matched.clearsConversation
        }
        return token == "/clear" || token == "/reset"
    }
}

/// Captured output or interactive overlay emitted by a slash command while preserving prior conversation history.
struct AgentSlashCommandResult: Equatable, Sendable {
    let command: String
    let output: String
    let isInteractiveOverlay: Bool
}

/// Output of `AgentSlashCommandReconciler.reconcile(...)`.
struct AgentSlashCommandReconciliation: Equatable, Sendable {
    let blocks: [AgentChatBlock]
    let slashCommandResult: AgentSlashCommandResult?
    let preservedConversation: Bool
}

/// Pure, unit-testable reconciler that keeps prior chat history intact when a slash command
/// (`/status`, `/model`, `/help`, `/cost`, `/compact`, etc.) redraws the terminal pane or opens an overlay.
enum AgentSlashCommandReconciler {
    private static let overlayHints: [String] = [
        "esc to cancel",
        "esc to close",
        "press esc",
        "↑/↓",
        "up/down",
        "enter to select",
        "select model",
        "choose a model",
        "space to toggle",
    ]

    static func reconcile(
        previousBlocks: [AgentChatBlock],
        previousTranscript: String,
        newTranscript: String,
        pendingSlashCommand: String?,
        clearsConversation: Bool
    ) -> AgentSlashCommandReconciliation {
        let newBlocks = AgentTranscriptParser.parse(newTranscript)

        // User explicitly ran /clear (or equivalent): accept the new transcript cleanly.
        if clearsConversation {
            return AgentSlashCommandReconciliation(
                blocks: newBlocks,
                slashCommandResult: nil,
                preservedConversation: false
            )
        }

        if let pendingSlashCommand {
            let trimmedCommand = pendingSlashCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedCommand.isEmpty, !previousBlocks.isEmpty {
                let formattedOutput = newTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasInteractiveMenu = AgentTranscriptParser.parseInteractiveQuestion(from: newTranscript) != nil
                    || looksLikeInteractiveOverlay(newTranscript)

                let shrankDramatically = !previousTranscript.isEmpty
                    && previousBlocks.count >= 2
                    && newTranscript.count < (previousTranscript.count * 6) / 10

                let lostPreviousUsers = didLosePreviousUserMessages(
                    previousBlocks: previousBlocks,
                    newBlocks: newBlocks
                )

                let lostBlocksInOverlay = previousBlocks.count >= 2
                    && newBlocks.count < previousBlocks.count
                    && hasInteractiveMenu

                if shrankDramatically || lostPreviousUsers || lostBlocksInOverlay {
                    let result: AgentSlashCommandResult? = formattedOutput.isEmpty
                        ? nil
                        : AgentSlashCommandResult(
                            command: trimmedCommand,
                            output: formattedOutput,
                            isInteractiveOverlay: hasInteractiveMenu
                        )
                    return AgentSlashCommandReconciliation(
                        blocks: previousBlocks,
                        slashCommandResult: result,
                        preservedConversation: true
                    )
                }
            }
        }

        return AgentSlashCommandReconciliation(
            blocks: newBlocks,
            slashCommandResult: nil,
            preservedConversation: false
        )
    }

    private static func didLosePreviousUserMessages(
        previousBlocks: [AgentChatBlock],
        newBlocks: [AgentChatBlock]
    ) -> Bool {
        let previousUsers = previousBlocks.compactMap { block -> String? in
            if case .userMessage(_, let text) = block {
                let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return normalized.isEmpty ? nil : normalized
            }
            return nil
        }
        guard !previousUsers.isEmpty else { return false }

        let newUsers = Set(newBlocks.compactMap { block -> String? in
            if case .userMessage(_, let text) = block {
                return text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            return nil
        })

        return !previousUsers.contains(where: { newUsers.contains($0) })
    }

    private static func looksLikeInteractiveOverlay(_ transcript: String) -> Bool {
        guard !transcript.isEmpty else { return false }
        let lower = transcript.lowercased()
        return overlayHints.contains(where: { lower.contains($0) })
    }
}

// MARK: - Live Context Meter Telemetry

/// Parsed context window usage telemetry extracted from the tail of an agent transcript.
struct AgentContextUsage: Equatable, Sendable {
    let percentUsed: Int?
    let tokensLabel: String?

    var isHighUsage: Bool {
        (percentUsed ?? 0) >= 80
    }

    var badgeText: String {
        if let percentUsed {
            return "\(percentUsed)% ctx"
        }
        if let tokensLabel, !tokensLabel.isEmpty {
            return tokensLabel
        }
        return ""
    }
}

/// Pure, unit-testable parser that inspects the tail of a raw or formatted agent transcript
/// before TUI noise lines are stripped to extract live context-window usage and token telemetry.
enum AgentContextMeterParser {
    private static let contextLeftRegex = try? NSRegularExpression(
        pattern: #"context\s+left(?:\s+until\s+auto-?compact)?\s*[:\-]?\s*(\d{1,3})\s*%"#,
        options: [.caseInsensitive]
    )

    private static let percentBeforeContextRegex = try? NSRegularExpression(
        pattern: #"\b(\d{1,3})\s*%\s*(?:ctx|context(?:\s+used)?)\b"#,
        options: [.caseInsensitive]
    )

    private static let contextBeforePercentRegex = try? NSRegularExpression(
        pattern: #"\b(?:ctx|context(?:\s+used)?)\s*[:\-]\s*(\d{1,3})\s*%"#,
        options: [.caseInsensitive]
    )

    private static let standaloneTokenTelemetryRegex = try? NSRegularExpression(
        pattern: #"^[↑↓·•|│┃\s]*([\d,.]+[kKmM]?)\s*(?:tokens?|tok)\b(?:\s*[·•|,]\s*.*)?$"#,
        options: [.caseInsensitive]
    )

    private static let prefixedTokenTelemetryRegex = try? NSRegularExpression(
        pattern: #"^tokens?\s*[:\-]\s*([\d,.]+[kKmM]?)\b"#,
        options: [.caseInsensitive]
    )

    private static let statusBarTokenTelemetryRegex = try? NSRegularExpression(
        pattern: #"(?:^|[·•|(\s])([\d,.]+[kKmM]?)\s*(?:tokens?|tok)\b"#,
        options: [.caseInsensitive]
    )

    /// Scans the last ~30 non-empty lines of `rawTranscript` for context percentage or token telemetry.
    static func parse(from rawTranscript: String) -> AgentContextUsage? {
        guard !rawTranscript.isEmpty else { return nil }

        let normalized = rawTranscript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let tailLines = normalized
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .suffix(30)

        guard !tailLines.isEmpty else { return nil }

        var percentUsed: Int?
        var tokensLabel: String?

        for line in tailLines.reversed() {
            if percentUsed == nil {
                if let left = firstCapturedInt(in: line, using: contextLeftRegex) {
                    percentUsed = max(0, min(100, 100 - left))
                } else if let used = firstCapturedInt(in: line, using: percentBeforeContextRegex) {
                    percentUsed = max(0, min(100, used))
                } else if let used = firstCapturedInt(in: line, using: contextBeforePercentRegex) {
                    percentUsed = max(0, min(100, used))
                }
            }

            if tokensLabel == nil {
                if let amount = firstCapturedString(in: line, using: standaloneTokenTelemetryRegex)
                    ?? firstCapturedString(in: line, using: prefixedTokenTelemetryRegex)
                {
                    tokensLabel = "\(amount) tok"
                } else if AgentTranscriptParser.isTUINoiseLine(line),
                          let amount = firstCapturedString(in: line, using: statusBarTokenTelemetryRegex)
                {
                    tokensLabel = "\(amount) tok"
                }
            }

            if percentUsed != nil && tokensLabel != nil {
                break
            }
        }

        guard percentUsed != nil || tokensLabel != nil else { return nil }
        return AgentContextUsage(percentUsed: percentUsed, tokensLabel: tokensLabel)
    }

    private static func firstCapturedInt(in text: String, using regex: NSRegularExpression?) -> Int? {
        guard let raw = firstCapturedString(in: text, using: regex) else { return nil }
        return Int(raw)
    }

    private static func firstCapturedString(in text: String, using regex: NSRegularExpression?) -> String? {
        guard let regex else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captureRange])
    }
}
