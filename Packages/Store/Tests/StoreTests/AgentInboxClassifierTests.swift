import XCTest
@testable import Store

final class AgentInboxClassifierTests: XCTestCase {
    // MARK: - Status Metadata

    func testAgentInboxStatusPrioritiesAndTitles() {
        XCTAssertEqual(AgentInboxStatus.allCases, [.blocked, .working, .done, .idle])
        XCTAssertEqual(AgentInboxStatus.blocked.sortPriority, 0)
        XCTAssertEqual(AgentInboxStatus.working.sortPriority, 1)
        XCTAssertEqual(AgentInboxStatus.done.sortPriority, 2)
        XCTAssertEqual(AgentInboxStatus.idle.sortPriority, 3)

        XCTAssertEqual(AgentInboxStatus.blocked.displayTitle, "Blocked")
        XCTAssertEqual(AgentInboxStatus.working.displayTitle, "Working")
        XCTAssertEqual(AgentInboxStatus.done.displayTitle, "Done")
        XCTAssertEqual(AgentInboxStatus.idle.displayTitle, "Idle")
    }

    // MARK: - ANSI Stripping

    func testStripANSIRemovesCSIOSCAndControlSequences() {
        let raw = "\u{1B}]0;claude — term-app\u{07}"
            + "\u{1B}[?25l\u{1B}[1;38;5;208m● Bash(\u{1B}[0mswift test\u{1B}[1;38;5;208m)\u{1B}[0m\r\n"
            + "\u{1B}]8;;https://example.com\u{1B}\\docs\u{1B}]8;;\u{1B}\\\u{1B}(B\u{07}\n"
            + "\u{1B}[32m⠋ Thinking…\u{1B}[0m"

        let cleaned = AgentInboxClassifier.stripANSI(raw)
        XCTAssertEqual(cleaned, "● Bash(swift test)\ndocs\n⠋ Thinking…")
    }

    // MARK: - Claude Code Classification

    func testClassifyClaudeCodeBlockedDialog() {
        let pane = """
        \u{1B}[90m────────────────────────────────────────────\u{1B}[0m
        │ \u{1B}[1m● Bash(git push origin feat/m12)\u{1B}[0m │
        │ Do you want to proceed? │
        │ ❯ 1. Yes │
        │   2. Yes, allow for this session │
        │   3. No │
        \u{1B}[90m────────────────────────────────────────────\u{1B}[0m
        [0] 0:zsh- 1:claude* "devbox" 14:32 15-Dec-26
        """

        let result = AgentInboxClassifier.classify(paneOutput: pane, detectedCommand: "claude")
        XCTAssertEqual(result.status, .blocked)
        XCTAssertEqual(result.blockedPrompt, "Do you want to proceed?")
        XCTAssertEqual(result.previewLines.count, 2)
        XCTAssertFalse(result.previewSnippet.contains("────"))
        XCTAssertFalse(result.previewSnippet.contains("[0] 0:zsh-"))
    }

    func testClassifyClaudeCodeWorkingSpinnerAndInterruptHint() {
        let pane = """
        ● Read(Packages/Store/Sources/Store/Agents/TMuxSessionHelper.swift)
        \u{1B}[33m⠹ Thinking…\u{1B}[0m
        esc to interrupt
        """

        let result = AgentInboxClassifier.classify(paneOutput: pane, detectedCommand: "claude")
        XCTAssertEqual(result.status, .working)
        XCTAssertNil(result.blockedPrompt)
        XCTAssertEqual(result.previewLines, ["⠹ Thinking…", "esc to interrupt"])
    }

    func testClassifyClaudeCodeActiveToolCallWithoutTrailingPromptIsWorking() {
        let pane = """
        Updating classifier tests.
        ● Bash(swift test --filter AgentInboxClassifierTests)
        """

        let result = AgentInboxClassifier.classify(paneOutput: pane, detectedCommand: "claude")
        XCTAssertEqual(result.status, .working)
        XCTAssertNil(result.blockedPrompt)
    }

    func testClassifyClaudeCodeDoneAfterToolCallsAndPrompt() {
        let pane = """
        ● Edit(Packages/Store/Sources/Store/Agents/AgentInboxClassifier.swift)
        All tests passed.
        ════════════════════════════════════════════
        ❯
        """

        let result = AgentInboxClassifier.classify(paneOutput: pane, detectedCommand: "claude")
        XCTAssertEqual(result.status, .done)
        XCTAssertNil(result.blockedPrompt)
        XCTAssertEqual(result.previewLines, ["All tests passed.", "❯"])
    }

    // MARK: - Antigravity (agy), Codex, Aider, OpenCode

    func testClassifyAntigravityBlockedWorkingDone() {
        let blockedPane = """
        Antigravity Agent
        Approve tool call `rm -rf build/`? [y/N]
        """
        let blocked = AgentInboxClassifier.classify(paneOutput: blockedPane, detectedCommand: "agy")
        XCTAssertEqual(blocked.status, .blocked)
        XCTAssertEqual(blocked.blockedPrompt, "Approve tool call `rm -rf build/`? [y/N]")

        let workingPane = """
        ⠋ Searching codebase...
        """
        let working = AgentInboxClassifier.classify(paneOutput: workingPane, detectedCommand: "agy")
        XCTAssertEqual(working.status, .working)

        let donePane = """
        Summary written to report.md
        agy>
        """
        let done = AgentInboxClassifier.classify(paneOutput: donePane, detectedCommand: "agy")
        XCTAssertEqual(done.status, .done)
    }

    func testClassifyCodexBlockedWorkingDone() {
        let blockedPane = """
        Run shell command: cargo test
        Allow once / Allow always / Deny
        """
        XCTAssertEqual(
            AgentInboxClassifier.classify(paneOutput: blockedPane, detectedCommand: "codex").status,
            .blocked
        )

        let workingPane = """
        Running cargo test
        ctrl+c to cancel
        """
        XCTAssertEqual(
            AgentInboxClassifier.classify(paneOutput: workingPane, detectedCommand: "codex").status,
            .working
        )

        let donePane = """
        Refactored parser cleanly.
        codex>
        """
        XCTAssertEqual(
            AgentInboxClassifier.classify(paneOutput: donePane, detectedCommand: "codex").status,
            .done
        )
    }

    func testClassifyAiderBlockedWorkingDone() {
        let blockedPane = """
        Add Packages/Store/Package.swift to the chat? (Y)es/(N)o
        """
        let blocked = AgentInboxClassifier.classify(paneOutput: blockedPane, detectedCommand: "aider")
        XCTAssertEqual(blocked.status, .blocked)
        XCTAssertEqual(blocked.blockedPrompt, blockedPane)

        let workingPane = """
        ⠸ Editing TMuxSessionHelper.swift...
        """
        XCTAssertEqual(
            AgentInboxClassifier.classify(paneOutput: workingPane, detectedCommand: "aider").status,
            .working
        )

        let donePane = """
        Applied edit to TMuxSessionHelper.swift
        aider>
        """
        XCTAssertEqual(
            AgentInboxClassifier.classify(paneOutput: donePane, detectedCommand: "aider").status,
            .done
        )
    }

    func testClassifyOpenCodeCompletionSummaryWithoutExplicitCommand() {
        let pane = """
        OpenCode v1.4
        Ready for next prompt
        """
        let result = AgentInboxClassifier.classify(paneOutput: pane, detectedCommand: nil)
        XCTAssertEqual(result.status, .done)
    }

    // MARK: - Plain Shell & Edge Cases

    func testClassifyPlainZshAndEmptyOutputAreIdle() {
        let empty = AgentInboxClassifier.classify(paneOutput: "   \n────────\n  ", detectedCommand: "zsh")
        XCTAssertEqual(empty.status, .idle)
        XCTAssertTrue(empty.previewLines.isEmpty)
        XCTAssertEqual(empty.previewSnippet, "")

        let zshPrompt = """
        Last login: Tue Dec 15 12:00:00 on ttys001
        user@macbook ~/projects/ambertty %
        """
        let zshResult = AgentInboxClassifier.classify(paneOutput: zshPrompt, detectedCommand: "zsh")
        XCTAssertEqual(zshResult.status, .idle)
        XCTAssertNil(zshResult.blockedPrompt)

        let starshipZsh = """
        ~/projects/ambertty main
        ❯
        """
        let starshipResult = AgentInboxClassifier.classify(paneOutput: starshipZsh, detectedCommand: "-zsh")
        XCTAssertEqual(starshipResult.status, .idle)
    }

    func testRecencyPrecedenceAndPreviewTruncation() {
        // Older blocked prompt superseded by active spinner -> .working
        let workingAfterBlocked = """
        Allow Bash(git status)? [y/N]
        y
        ⠼ Running git status...
        """
        XCTAssertEqual(
            AgentInboxClassifier.classify(paneOutput: workingAfterBlocked, detectedCommand: "claude").status,
            .working
        )

        // Very long preview line truncates cleanly to <= 140 characters
        let longLine = String(repeating: "a", count: 200)
        let result = AgentInboxClassifier.classify(paneOutput: longLine, detectedCommand: "zsh")
        XCTAssertEqual(result.previewLines.count, 1)
        XCTAssertLessThanOrEqual(result.previewLines[0].count, 140)
        XCTAssertTrue(result.previewLines[0].hasSuffix("…"))
    }

    // MARK: - TMuxSessionHelper List + Peek

    func testListAndPeekSessionsCommandStructure() throws {
        let cmd = TMuxSessionHelper.listAndPeekSessionsCommand(captureLines: 20)
        XCTAssertFalse(cmd.contains("\n"))
        XCTAssertFalse(cmd.contains("\r"))
        XCTAssertTrue(cmd.hasPrefix("sh -c '"))
        XCTAssertTrue(cmd.hasSuffix("'"))
        XCTAssertEqual(cmd.filter { $0 == "'" }.count, 2)
        XCTAssertTrue(cmd.contains("command -v tmux >/dev/null 2>&1 || exit 0"))
        XCTAssertTrue(cmd.contains(TMuxSessionHelper.peekSessionBeginMarker))
        XCTAssertTrue(cmd.contains(TMuxSessionHelper.peekSessionEndMarker))
        XCTAssertTrue(cmd.contains("capture-pane"))
        XCTAssertTrue(cmd.contains("-S -20"))
        XCTAssertTrue(cmd.contains("tmux -S \"$sock\" list-sessions -F"))
        XCTAssertTrue(cmd.contains("tmux -S \"$sock\" capture-pane -t \"=$_name\" -p -S -20"))
        XCTAssertTrue(cmd.contains("${TMPDIR:-/tmp}"))
        XCTAssertTrue(cmd.contains("${TMUX_TMPDIR:-}"))
        XCTAssertTrue(cmd.contains("DARWIN_USER_TEMP_DIR"))
        XCTAssertTrue(cmd.contains("/var/folders/*/*/T"))

        let clampedCmd = TMuxSessionHelper.listAndPeekSessionsCommand(captureLines: 0)
        XCTAssertTrue(clampedCmd.contains("-S -1"))
        XCTAssertTrue(clampedCmd.contains("tmux -S \"$sock\" capture-pane -t \"=$_name\" -p -S -1"))

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: shellPath)
            proc.arguments = ["-n", "-c", cmd]
            try proc.run()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0, "\(shellPath) -n failed on listAndPeekSessionsCommand")
        }
        #endif
    }

    func testParseListAndPeekOutputMultiSessionAndSpecialCharacters() {
        let raw = """
        noise before markers
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-claude-app\t/Users/dev/My App\tclaude
        \u{1B}[32m● Read(App.swift)\u{1B}[0m
        Do you want to proceed? [y/N]
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)dev-shell\t/tmp/dir with $pecial 'chars'\tzsh
        user@host:/tmp$ echo "hi; $HOME"
        hi; /Users/dev
        \(TMuxSessionHelper.peekSessionEndMarker)
        """

        let parsed = TMuxSessionHelper.parseListAndPeekOutput(raw)
        XCTAssertEqual(parsed.count, 2)

        XCTAssertEqual(parsed[0].sessionName, "termapp-ai-claude-app")
        XCTAssertEqual(parsed[0].currentPath, "/Users/dev/My App")
        XCTAssertEqual(parsed[0].currentCommand, "claude")
        XCTAssertTrue(parsed[0].paneOutput.contains("Do you want to proceed? [y/N]"))

        let classified = AgentInboxClassifier.classify(
            paneOutput: parsed[0].paneOutput,
            detectedCommand: parsed[0].currentCommand
        )
        XCTAssertEqual(classified.status, .blocked)

        XCTAssertEqual(parsed[1].sessionName, "dev-shell")
        XCTAssertEqual(parsed[1].currentPath, "/tmp/dir with $pecial 'chars'")
        XCTAssertEqual(parsed[1].currentCommand, "zsh")
        XCTAssertEqual(parsed[1].paneOutput, "user@host:/tmp$ echo \"hi; $HOME\"\nhi; /Users/dev")
    }

    func testParseListAndPeekOutputEmpty() {
        XCTAssertEqual(TMuxSessionHelper.parseListAndPeekOutput(""), [])
        XCTAssertEqual(TMuxSessionHelper.parseListAndPeekOutput("\n  \n"), [])
    }

    // MARK: - TMuxSessionHelper Safe send-keys

    func testSendKeysCommandQuotingAndEscaping() throws {
        let dangerousText = "it's $(rm -rf /); echo `id` | cat\nnext"
        let cmd = TMuxSessionHelper.sendKeysCommand(
            sessionName: "termapp-ai-claude-app",
            text: dangerousText,
            pressEnter: true
        )

        XCTAssertTrue(cmd.hasPrefix("sh -c '"))
        XCTAssertTrue(cmd.contains("tmux has-session -t \"$target\""))
        XCTAssertTrue(cmd.contains("tmux -S \"$sock\" has-session -t \"$target\""))
        XCTAssertTrue(cmd.contains("tmux send-keys -t \"$target\" -l -- \"$text\" && tmux send-keys -t \"$target\" Enter"))
        XCTAssertTrue(cmd.contains("tmux -S \"$sock\" send-keys -t \"$target\" -l -- \"$text\" && tmux -S \"$sock\" send-keys -t \"$target\" Enter"))
        XCTAssertTrue(cmd.contains("${TMPDIR:-/tmp}"))
        XCTAssertTrue(cmd.contains("DARWIN_USER_TEMP_DIR"))
        XCTAssertTrue(cmd.hasSuffix(" _ '=termapp-ai-claude-app' 'it'\\''s $(rm -rf /); echo `id` | cat\nnext'"))

        let noEnter = TMuxSessionHelper.sendKeysCommand(
            sessionName: "my'session",
            text: "y",
            pressEnter: false
        )
        XCTAssertTrue(noEnter.hasPrefix("sh -c '"))
        XCTAssertTrue(noEnter.contains("tmux send-keys -t \"$target\" -l -- \"$text\""))
        XCTAssertTrue(noEnter.contains("tmux -S \"$sock\" send-keys -t \"$target\" -l -- \"$text\""))
        XCTAssertTrue(noEnter.hasSuffix(" _ '=my'\\''session' 'y'"))
        XCTAssertFalse(noEnter.contains("Enter"))

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            for candidate in [cmd, noEnter] {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: shellPath)
                proc.arguments = ["-n", "-c", candidate]
                try proc.run()
                proc.waitUntilExit()
                XCTAssertEqual(proc.terminationStatus, 0, "\(shellPath) -n failed on sendKeysCommand")
            }
        }
        #endif
    }

    func testSendSpecialKeyCommand() throws {
        let ctrlC = TMuxSessionHelper.sendSpecialKeyCommand(sessionName: "work", key: "C-c")
        XCTAssertFalse(ctrlC.contains("\n"))
        XCTAssertFalse(ctrlC.contains("\r"))
        XCTAssertTrue(ctrlC.hasPrefix("sh -c '"))
        XCTAssertTrue(ctrlC.contains("tmux has-session -t \"$target\""))
        XCTAssertTrue(ctrlC.contains("tmux -S \"$sock\" has-session -t \"$target\""))
        XCTAssertTrue(ctrlC.contains("tmux send-keys -t \"$target\" \"$key\""))
        XCTAssertTrue(ctrlC.contains("tmux -S \"$sock\" send-keys -t \"$target\" \"$key\""))
        XCTAssertTrue(ctrlC.hasSuffix(" _ '=work' 'C-c'"))

        let esc = TMuxSessionHelper.sendSpecialKeyCommand(sessionName: "work", key: "Escape\n;rm")
        XCTAssertTrue(esc.hasSuffix(" _ '=work' 'Escape;rm'"))
        XCTAssertFalse(esc.contains("\n"))

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            for candidate in [ctrlC, esc] {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: shellPath)
                proc.arguments = ["-n", "-c", candidate]
                try proc.run()
                proc.waitUntilExit()
                XCTAssertEqual(proc.terminationStatus, 0, "\(shellPath) -n failed on sendSpecialKeyCommand")
            }
        }
        #endif
    }

    // MARK: - CachedAISession Backwards-Compatible Codable

    func testCachedAISessionBackwardsCompatibleDecodingAndRoundTrip() throws {
        let hostID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_765_800_000)

        // Legacy JSON without `lastInboxStatus` and `previewSnippet`.
        let legacyJSON = """
        {
            "hostID": "\(hostID.uuidString)",
            "hostLabel": "devbox",
            "sessionName": "termapp-ai-claude-repo",
            "agentSlug": "claude",
            "projectSlug": "repo",
            "currentPath": "/Users/dev/repo",
            "isTermAppManaged": true,
            "detectedCommand": "claude",
            "lastSeenAt": \(timestamp.timeIntervalSinceReferenceDate),
            "wasOpenInApp": true
        }
        """

        let decodedLegacy = try JSONDecoder().decode(CachedAISession.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.hostID, hostID)
        XCTAssertEqual(decodedLegacy.sessionName, "termapp-ai-claude-repo")
        XCTAssertNil(decodedLegacy.lastInboxStatus)
        XCTAssertNil(decodedLegacy.previewSnippet)

        // Round-trip with new fields populated.
        let enriched = CachedAISession(
            hostID: hostID,
            hostLabel: "devbox",
            sessionName: "termapp-ai-claude-repo",
            agentSlug: "claude",
            projectSlug: "repo",
            currentPath: "/Users/dev/repo",
            isTermAppManaged: true,
            detectedCommand: "claude",
            lastSeenAt: timestamp,
            wasOpenInApp: true,
            lastInboxStatus: .blocked,
            previewSnippet: "Do you want to proceed?\n❯ 1. Yes"
        )

        let encoded = try JSONEncoder().encode(enriched)
        let decoded = try JSONDecoder().decode(CachedAISession.self, from: encoded)
        XCTAssertEqual(decoded, enriched)
        XCTAssertEqual(decoded.lastInboxStatus, .blocked)
        XCTAssertEqual(decoded.previewSnippet, "Do you want to proceed?\n❯ 1. Yes")
    }
}
