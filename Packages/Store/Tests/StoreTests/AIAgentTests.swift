import XCTest
@testable import Store

final class AIAgentTests: XCTestCase {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "termapp.tests.agents.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    // MARK: - Presets & Descriptors

    func testBuiltInAgentsAndDescriptors() {
        XCTAssertEqual(BuiltInAIAgent.allCases, [.claude, .agy, .codex, .aider, .opencode])

        XCTAssertEqual(BuiltInAIAgent.claude.displayName, "Claude Code")
        XCTAssertEqual(BuiltInAIAgent.claude.command, "claude")
        XCTAssertEqual(BuiltInAIAgent.claude.symbolName, "sparkles")
        XCTAssertEqual(BuiltInAIAgent.claude.colorToken, "amber")

        XCTAssertEqual(BuiltInAIAgent.agy.displayName, "Antigravity")
        XCTAssertEqual(BuiltInAIAgent.agy.command, "agy")
        XCTAssertEqual(BuiltInAIAgent.agy.symbolName, "wand.and.stars")
        XCTAssertEqual(BuiltInAIAgent.agy.colorToken, "cyan")

        XCTAssertEqual(BuiltInAIAgent.codex.displayName, "Codex")
        XCTAssertEqual(BuiltInAIAgent.codex.command, "codex")
        XCTAssertEqual(BuiltInAIAgent.codex.symbolName, "cpu")
        XCTAssertEqual(BuiltInAIAgent.codex.colorToken, "green")

        XCTAssertEqual(BuiltInAIAgent.aider.displayName, "Aider")
        XCTAssertEqual(BuiltInAIAgent.aider.command, "aider")
        XCTAssertEqual(BuiltInAIAgent.aider.symbolName, "wrench.and.screwdriver")
        XCTAssertEqual(BuiltInAIAgent.aider.colorToken, "blue")

        XCTAssertEqual(BuiltInAIAgent.opencode.displayName, "OpenCode")
        XCTAssertEqual(BuiltInAIAgent.opencode.command, "opencode")
        XCTAssertEqual(BuiltInAIAgent.opencode.symbolName, "chevron.left.forwardslash.chevron.right")
        XCTAssertEqual(BuiltInAIAgent.opencode.colorToken, "purple")

        let builtIns = AIAgentDescriptor.builtIns
        XCTAssertEqual(builtIns.count, 5)
        XCTAssertTrue(builtIns.allSatisfy(\.isBuiltIn))
        XCTAssertEqual(builtIns.map(\.id), ["claude", "agy", "codex", "aider", "opencode"])
        XCTAssertEqual(builtIns.map(\.builtIn), BuiltInAIAgent.allCases)

        let custom = CustomAIAgentPreset(
            name: "Goose Agent",
            command: "goose",
            defaultArgs: "session --resume",
            symbolName: "bird"
        )
        let customDesc = AIAgentDescriptor(custom: custom)
        XCTAssertEqual(customDesc.id, custom.id.uuidString)
        XCTAssertEqual(customDesc.slug, "goose-agent")
        XCTAssertEqual(customDesc.name, "Goose Agent")
        XCTAssertEqual(customDesc.command, "goose")
        XCTAssertEqual(customDesc.defaultArgs, "session --resume")
        XCTAssertEqual(customDesc.symbolName, "bird")
        XCTAssertFalse(customDesc.isBuiltIn)
        XCTAssertNil(customDesc.builtIn)

        let hostID = UUID()
        let launchCtx = AIAgentLaunchContext(
            agent: builtIns[0],
            sessionName: "termapp-ai-claude-repo",
            workingDirectory: "~/repo",
            hostID: hostID
        )
        XCTAssertEqual(launchCtx.agent, builtIns[0])
        XCTAssertEqual(launchCtx.sessionName, "termapp-ai-claude-repo")
        XCTAssertEqual(launchCtx.workingDirectory, "~/repo")
        XCTAssertEqual(launchCtx.hostID, hostID)
        XCTAssertTrue(launchCtx.isTmuxBacked)

        let directCtx = AIAgentLaunchContext(
            agent: builtIns[0],
            sessionName: "termapp-ai-claude-repo",
            workingDirectory: "~/repo",
            hostID: hostID,
            isTmuxBacked: false
        )
        XCTAssertFalse(directCtx.isTmuxBacked)
    }

    func testLaunchContextDecodingDefaultsIsTmuxBackedToTrue() throws {
        let builtIn = AIAgentDescriptor(builtIn: .claude)
        let original = AIAgentLaunchContext(
            agent: builtIn,
            sessionName: "termapp-ai-claude-repo",
            workingDirectory: "~/repo",
            hostID: UUID(),
            isTmuxBacked: false
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AIAgentLaunchContext.self, from: encoded)
        XCTAssertEqual(decoded, original)
        XCTAssertFalse(decoded.isTmuxBacked)

        let legacyPayload: [String: Any] = [
            "agent": try JSONSerialization.jsonObject(with: JSONEncoder().encode(builtIn)),
            "sessionName": "termapp-ai-claude-repo",
            "workingDirectory": "~/repo",
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyPayload)
        let legacyDecoded = try JSONDecoder().decode(AIAgentLaunchContext.self, from: legacyData)
        XCTAssertTrue(legacyDecoded.isTmuxBacked)
    }

    func testCustomPresetDecodingDefaultsMissingOptionalFields() throws {
        let id = UUID()
        let minimalJSON = """
        {"id":"\(id.uuidString)","name":"My Tool","command":"mytool"}
        """
        let decoded = try JSONDecoder().decode(CustomAIAgentPreset.self, from: Data(minimalJSON.utf8))
        XCTAssertEqual(decoded.id, id)
        XCTAssertEqual(decoded.name, "My Tool")
        XCTAssertEqual(decoded.command, "mytool")
        XCTAssertEqual(decoded.defaultArgs, "")
        XCTAssertEqual(decoded.symbolName, "terminal")
    }

    // MARK: - Shell Quoting & Path Expansion

    func testShellQuoteAndTildeExpansion() {
        XCTAssertEqual(TMuxSessionHelper.shellQuote(""), "''")
        XCTAssertEqual(TMuxSessionHelper.shellQuote("simple"), "'simple'")
        XCTAssertEqual(TMuxSessionHelper.shellQuote("path with spaces"), "'path with spaces'")
        XCTAssertEqual(TMuxSessionHelper.shellQuote("it's"), "'it'\\''s'")
        XCTAssertEqual(TMuxSessionHelper.shellQuote("$(rm -rf /)"), "'$(rm -rf /)'")
        XCTAssertEqual(TMuxSessionHelper.shellQuote("`whoami`; ls"), "'`whoami`; ls'")

        XCTAssertEqual(TMuxSessionHelper.shellPathExpression(for: ""), "\"$HOME\"")
        XCTAssertEqual(TMuxSessionHelper.shellPathExpression(for: "~"), "\"$HOME\"")
        XCTAssertEqual(TMuxSessionHelper.shellPathExpression(for: "~/"), "\"$HOME\"")
        XCTAssertEqual(TMuxSessionHelper.shellPathExpression(for: "  ~/  "), "\"$HOME\"")
        XCTAssertEqual(TMuxSessionHelper.shellPathExpression(for: "  ~/projects/app"), "\"$HOME\"/'projects/app'")
        XCTAssertEqual(TMuxSessionHelper.shellPathExpression(for: "~/my projects/term's"), "\"$HOME\"/'my projects/term'\\''s'")
        XCTAssertEqual(TMuxSessionHelper.shellPathExpression(for: "/srv/app $(evil)"), "'/srv/app $(evil)'")
        XCTAssertEqual(TMuxSessionHelper.shellPathExpression(for: "/srv/app\nrm -rf /"), "'/srv/apprm -rf /'")
        XCTAssertEqual(TMuxSessionHelper.shellPathExpression(for: "~/dir\r\nid"), "\"$HOME\"/'dirid'")
    }

    // MARK: - Session Naming

    func testDeterministicSessionNaming() {
        XCTAssertEqual(
            TMuxSessionHelper.sessionName(agentSlug: "claude", workingDirectory: "~/projects/term-app"),
            "termapp-ai-claude-term-app"
        )
        XCTAssertEqual(
            TMuxSessionHelper.sessionName(agentSlug: "claude", workingDirectory: "/Users/me/term-app/"),
            "termapp-ai-claude-term-app"
        )
        XCTAssertEqual(
            TMuxSessionHelper.sessionName(agentSlug: "claude", workingDirectory: "~"),
            "termapp-ai-claude-home"
        )
        XCTAssertEqual(
            TMuxSessionHelper.sessionName(agentSlug: "claude", workingDirectory: "~/"),
            "termapp-ai-claude-home"
        )
        XCTAssertEqual(
            TMuxSessionHelper.sessionName(agentSlug: "claude", workingDirectory: ""),
            "termapp-ai-claude-home"
        )
        XCTAssertEqual(
            TMuxSessionHelper.sessionName(agentSlug: "codex", workingDirectory: "/"),
            "termapp-ai-codex-root"
        )
        XCTAssertEqual(
            TMuxSessionHelper.sessionName(agentSlug: "agy", workingDirectory: "/srv/My Cool_Project.v2!"),
            "termapp-ai-agy-my-cool-project-v2"
        )

        let longDir = "/workspace/" + String(repeating: "a", count: 80)
        let capped = TMuxSessionHelper.sessionName(agentSlug: "opencode", workingDirectory: longDir)
        XCTAssertTrue(capped.hasPrefix("termapp-ai-opencode-"))
        XCTAssertLessThanOrEqual(capped.count, 50)
        XCTAssertFalse(capped.hasSuffix("-"))
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        XCTAssertTrue(capped.unicodeScalars.allSatisfy { allowed.contains($0) })
    }

    func testNextUniqueSessionName() {
        // No collision returns base session name.
        XCTAssertEqual(
            TMuxSessionHelper.nextUniqueSessionName(
                agentSlug: "claude",
                workingDirectory: "~/projects/term-app",
                existingNames: []
            ),
            "termapp-ai-claude-term-app"
        )

        // Unrelated sessions do not trigger numbering.
        XCTAssertEqual(
            TMuxSessionHelper.nextUniqueSessionName(
                agentSlug: "claude",
                workingDirectory: "~/projects/term-app",
                existingNames: ["termapp-ai-agy-term-app", "termapp-ai-claude-other"]
            ),
            "termapp-ai-claude-term-app"
        )

        // Collisions increment -2, -3, ... and fill first unused slot.
        XCTAssertEqual(
            TMuxSessionHelper.nextUniqueSessionName(
                agentSlug: "claude",
                workingDirectory: "~/projects/term-app",
                existingNames: ["termapp-ai-claude-term-app"]
            ),
            "termapp-ai-claude-term-app-2"
        )
        XCTAssertEqual(
            TMuxSessionHelper.nextUniqueSessionName(
                agentSlug: "claude",
                workingDirectory: "~/projects/term-app",
                existingNames: [
                    "termapp-ai-claude-term-app",
                    "termapp-ai-claude-term-app-2",
                ]
            ),
            "termapp-ai-claude-term-app-3"
        )
        XCTAssertEqual(
            TMuxSessionHelper.nextUniqueSessionName(
                agentSlug: "claude",
                workingDirectory: "~/projects/term-app",
                existingNames: [
                    "termapp-ai-claude-term-app",
                    "termapp-ai-claude-term-app-3",
                ]
            ),
            "termapp-ai-claude-term-app-2"
        )

        // Custom suffix is sanitized (lowercased, punctuation collapsed, maxLength 16) and incremented on collision.
        XCTAssertEqual(
            TMuxSessionHelper.nextUniqueSessionName(
                agentSlug: "claude",
                workingDirectory: "~/projects/term-app",
                existingNames: ["termapp-ai-claude-term-app"],
                customSuffix: "  Bug Fix #1! "
            ),
            "termapp-ai-claude-term-app-bug-fix-1"
        )
        XCTAssertEqual(
            TMuxSessionHelper.nextUniqueSessionName(
                agentSlug: "claude",
                workingDirectory: "~/projects/term-app",
                existingNames: [
                    "termapp-ai-claude-term-app",
                    "termapp-ai-claude-term-app-bugfix",
                ],
                customSuffix: "bugfix"
            ),
            "termapp-ai-claude-term-app-bugfix-2"
        )

        // Blank or punctuation-only custom suffix falls back to base naming.
        XCTAssertEqual(
            TMuxSessionHelper.nextUniqueSessionName(
                agentSlug: "claude",
                workingDirectory: "~/projects/term-app",
                existingNames: ["termapp-ai-claude-term-app"],
                customSuffix: "   ---!!!  "
            ),
            "termapp-ai-claude-term-app-2"
        )

        // Overlong custom suffix is capped at 16 characters without trailing hyphen.
        let longSuffixName = TMuxSessionHelper.nextUniqueSessionName(
            agentSlug: "agy",
            workingDirectory: "~/repo",
            existingNames: [],
            customSuffix: "abcdefghijklmno-pqrstuv"
        )
        XCTAssertEqual(longSuffixName, "termapp-ai-agy-repo-abcdefghijklmno")
    }

    // MARK: - Command Generation

    func testLaunchOrAttachCommand() {
        let claude = AIAgentDescriptor(builtIn: .claude)
        let cmd = TMuxSessionHelper.launchOrAttachCommand(
            agent: claude,
            workingDirectory: "~/projects/my app",
            extraArgs: "--resume 'latest'"
        )

        XCTAssertFalse(cmd.contains("\n"))
        XCTAssertFalse(cmd.contains("\r"))
        XCTAssertTrue(cmd.contains("export PATH=\"$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\""))
        XCTAssertTrue(cmd.contains("command -v tmux >/dev/null 2>&1"))
        XCTAssertTrue(cmd.contains("tmux is not installed on this host"))
        XCTAssertTrue(cmd.contains("tmux new-session -A -s 'termapp-ai-claude-my-app' -c \"$HOME\"/'projects/my app'"))
        XCTAssertTrue(cmd.contains("\\; set-option mouse on \\; set-option history-limit 50000"))
        XCTAssertTrue(cmd.contains("sh -lc"))
        XCTAssertTrue(cmd.contains("claude --resume"))
        XCTAssertTrue(cmd.contains("${SHELL:-sh}"))

        let overridden = TMuxSessionHelper.launchOrAttachCommand(
            agent: AIAgentDescriptor(custom: CustomAIAgentPreset(
                name: "Goose",
                command: "goose",
                defaultArgs: "session"
            )),
            workingDirectory: "/opt/$(evil)",
            extraArgs: "--debug",
            sessionName: "custom-session-1"
        )
        XCTAssertTrue(overridden.contains("tmux new-session -A -s 'custom-session-1' -c '/opt/$(evil)'"))
        XCTAssertTrue(overridden.contains("\\; set-option mouse on \\; set-option history-limit 50000"))
        XCTAssertTrue(overridden.contains("goose session --debug"))

        // Non-tmux fallback wraps agentCmd in `sh -lc '...'` so breakout tokens cannot escape `if ... fi`.
        let breakoutAttempt = TMuxSessionHelper.launchOrAttachCommand(
            agent: AIAgentDescriptor(custom: CustomAIAgentPreset(
                name: "Breakout",
                command: "echo hi; }; touch /tmp/pwned; if true; then :",
                defaultArgs: "'"
            )),
            workingDirectory: "~/projects/test"
        )
        XCTAssertFalse(breakoutAttempt.contains("\n"))
        XCTAssertFalse(breakoutAttempt.contains("\r"))
        XCTAssertFalse(breakoutAttempt.contains("&& { "))
        XCTAssertTrue(breakoutAttempt.contains("&& sh -lc '"))

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            for candidate in [cmd, overridden, breakoutAttempt] {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: shellPath)
                process.arguments = ["-n", "-c", candidate]
                try process.run()
                process.waitUntilExit()
                XCTAssertEqual(process.terminationStatus, 0, "\(shellPath) -n failed on launchOrAttachCommand")
            }
        }
        #endif
    }

    func testLaunchOrAttachCommandForceNewSession() throws {
        let claude = AIAgentDescriptor(builtIn: .claude)
        let cmd = TMuxSessionHelper.launchOrAttachCommand(
            agent: claude,
            workingDirectory: "~/projects/my app",
            extraArgs: "--model sonnet",
            sessionName: "termapp-ai-claude-my-app",
            forceNewSession: true
        )

        XCTAssertFalse(cmd.contains("\n"))
        XCTAssertFalse(cmd.contains("\r"))
        XCTAssertFalse(cmd.contains("tmux new-session -A"))
        XCTAssertTrue(cmd.contains("_base='termapp-ai-claude-my-app'; _target=\"$_base\"; _n=2;"))
        XCTAssertTrue(cmd.contains("while tmux has-session -t \"=$_target\" 2>/dev/null; do _target=\"${_base}-${_n}\"; _n=$((_n + 1)); done;"))
        XCTAssertTrue(cmd.contains("tmux new-session -s \"$_target\" -c \"$HOME\"/'projects/my app'"))
        XCTAssertTrue(cmd.contains("\\; set-option mouse on \\; set-option history-limit 50000"))
        XCTAssertTrue(cmd.contains("claude --model sonnet"))

        // Special characters and quote breakouts stay safely single-quoted in _base.
        let special = TMuxSessionHelper.launchOrAttachCommand(
            agent: claude,
            workingDirectory: "/opt/$(evil)",
            sessionName: "odd'name$(id)",
            forceNewSession: true
        )
        XCTAssertFalse(special.contains("\n"))
        XCTAssertFalse(special.contains("\r"))
        XCTAssertFalse(special.contains("tmux new-session -A"))
        XCTAssertTrue(special.contains("_base='odd'\\''name$(id)';"))
        XCTAssertTrue(special.contains("tmux new-session -s \"$_target\" -c '/opt/$(evil)'"))

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            for candidateCmd in [cmd, special] {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: shellPath)
                process.arguments = ["-n", "-c", candidateCmd]
                try process.run()
                process.waitUntilExit()
                XCTAssertEqual(process.terminationStatus, 0, "\(shellPath) -n failed on forceNewSession command")
            }
        }
        #endif
    }

    func testLaunchDetachedCommandAndParseLaunchedSessionName() throws {
        let claude = AIAgentDescriptor(builtIn: .claude)

        // Default forceNewSession == true probes for unique name and launches detached.
        let forceNewCmd = TMuxSessionHelper.launchDetachedCommand(
            agent: claude,
            workingDirectory: "~/projects/my app",
            extraArgs: "--model sonnet"
        )
        XCTAssertFalse(forceNewCmd.contains("\n"))
        XCTAssertFalse(forceNewCmd.contains("\r"))
        XCTAssertTrue(forceNewCmd.hasPrefix("sh -c '"))
        XCTAssertTrue(forceNewCmd.contains("command -v tmux >/dev/null 2>&1"))
        XCTAssertTrue(forceNewCmd.contains(TMuxSessionHelper.tmuxMissingMarker))
        XCTAssertTrue(forceNewCmd.contains("while tmux has-session -t \"=$_target\" 2>/dev/null; do _target=\"${_base}-${_n}\"; _n=$((_n + 1)); done;"))
        XCTAssertTrue(forceNewCmd.contains("tmux new-session -d -s \"$_target\" -c \"$_dir\" \"$_cmd\" \\; set-option -t \"=${_target}:\" mouse on \\; set-option -t \"=${_target}:\" history-limit 50000"))
        XCTAssertTrue(forceNewCmd.contains(TMuxSessionHelper.launchedSessionNameMarker))
        XCTAssertTrue(forceNewCmd.contains("'termapp-ai-claude-my-app'"))
        XCTAssertTrue(forceNewCmd.contains("\"$HOME\"/'projects/my app'"))
        XCTAssertTrue(forceNewCmd.contains("claude --model sonnet"))

        // Inner script must contain ZERO single quotes so fish/sh/bash/zsh parse it cleanly.
        let forceInnerEnd = try XCTUnwrap(forceNewCmd.range(of: "' _ '"))
        let forceInner = String(forceNewCmd[forceNewCmd.index(forceNewCmd.startIndex, offsetBy: 7)..<forceInnerEnd.lowerBound])
        XCTAssertFalse(forceInner.contains("'"), "launchDetachedCommand inner script must not contain single quotes")

        // forceNewSession == false reuses an existing session instead of incrementing.
        let reuseCmd = TMuxSessionHelper.launchDetachedCommand(
            agent: AIAgentDescriptor(custom: CustomAIAgentPreset(
                name: "Goose",
                command: "goose",
                defaultArgs: "session"
            )),
            workingDirectory: "/opt/$(evil)",
            extraArgs: "--debug",
            sessionName: "custom-detached-1",
            forceNewSession: false
        )
        XCTAssertFalse(reuseCmd.contains("\n"))
        XCTAssertFalse(reuseCmd.contains("\r"))
        XCTAssertTrue(reuseCmd.hasPrefix("sh -c '"))
        XCTAssertFalse(reuseCmd.contains("while tmux has-session"))
        XCTAssertTrue(reuseCmd.contains("if ! tmux has-session -t \"=$_target\" 2>/dev/null; then tmux new-session -d -s \"$_target\" -c \"$_dir\" \"$_cmd\" \\; set-option -t \"=${_target}:\" mouse on \\; set-option -t \"=${_target}:\" history-limit 50000 || exit $?; fi"))
        XCTAssertTrue(reuseCmd.contains("printf \"\(TMuxSessionHelper.launchedSessionNameMarker)%s\\n\" \"$_target\""))
        XCTAssertTrue(reuseCmd.contains("'custom-detached-1'"))
        XCTAssertTrue(reuseCmd.contains("'/opt/$(evil)'"))
        XCTAssertTrue(reuseCmd.contains("goose session --debug"))

        // Quote breakout and control-character safety.
        let trickyCmd = TMuxSessionHelper.launchDetachedCommand(
            agent: claude,
            workingDirectory: "~/dir'with spaces",
            extraArgs: "arg'1\nrm -rf /",
            sessionName: "odd'name$(id)\r\nnext",
            forceNewSession: true
        )
        XCTAssertFalse(trickyCmd.contains("\n"))
        XCTAssertFalse(trickyCmd.contains("\r"))
        XCTAssertTrue(trickyCmd.contains("'odd'\\''name$(id)next'"))

        // parseLaunchedSessionName extracts trimmed session name across MOTD noise and CRLF.
        XCTAssertEqual(
            TMuxSessionHelper.parseLaunchedSessionName(from: "TERMAPP_SESSION_NAME:termapp-ai-claude-repo\n"),
            "termapp-ai-claude-repo"
        )
        XCTAssertEqual(
            TMuxSessionHelper.parseLaunchedSessionName(from: "Welcome to host\r\n  TERMAPP_SESSION_NAME: termapp-ai-claude-repo-2  \r\n"),
            "termapp-ai-claude-repo-2"
        )
        XCTAssertNil(TMuxSessionHelper.parseLaunchedSessionName(from: "TERMAPP_SESSION_NAME:   \n"))
        XCTAssertNil(TMuxSessionHelper.parseLaunchedSessionName(from: "TERMAPP_TMUX_MISSING\n"))
        XCTAssertNil(TMuxSessionHelper.parseLaunchedSessionName(from: ""))

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            for candidate in [forceNewCmd, reuseCmd, trickyCmd] {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: shellPath)
                proc.arguments = ["-n", "-c", candidate]
                try proc.run()
                proc.waitUntilExit()
                XCTAssertEqual(proc.terminationStatus, 0, "\(shellPath) -n failed on launchDetachedCommand")
            }
        }
        #endif
    }

    func testAttachKillAndListCommands() throws {
        let attachCmd = TMuxSessionHelper.attachCommand(sessionName: "termapp-ai-claude-app")
        XCTAssertFalse(attachCmd.contains("\n"))
        XCTAssertFalse(attachCmd.contains("\r"))
        XCTAssertTrue(attachCmd.hasPrefix("sh -c '"))
        XCTAssertTrue(attachCmd.hasSuffix(" _ '=termapp-ai-claude-app'"))
        XCTAssertTrue(attachCmd.contains("tmux has-session -t \"$target\""))
        XCTAssertTrue(attachCmd.contains("exec tmux attach-session -t \"$target\""))
        XCTAssertTrue(attachCmd.contains("exec tmux -S \"$sock\" attach-session -t \"$target\""))
        let attachInnerEnd = attachCmd.range(of: "' _ '", options: .backwards)!
        let attachInner = String(attachCmd[attachCmd.index(attachCmd.startIndex, offsetBy: 7)..<attachInnerEnd.lowerBound])
        XCTAssertFalse(attachInner.contains("'\\''"), "attachCommand inner script must not contain escaped single quotes")
        XCTAssertFalse(attachInner.contains("'"), "attachCommand inner script must not contain any single quotes")

        let oddAttach = TMuxSessionHelper.attachCommand(sessionName: "odd'name")
        XCTAssertTrue(oddAttach.hasSuffix(" _ '=odd'\\''name'"))

        let killCmd = TMuxSessionHelper.killSessionCommand(sessionName: "termapp-ai-agy-repo")
        XCTAssertFalse(killCmd.contains("\n"))
        XCTAssertFalse(killCmd.contains("\r"))
        XCTAssertTrue(killCmd.hasPrefix("sh -c '"))
        XCTAssertTrue(killCmd.hasSuffix(" _ 'termapp-ai-agy-repo'"))
        // The inner script must contain ZERO single quotes (no `'\''`) so fish/sh/bash/zsh parse it cleanly.
        let killInnerEnd = killCmd.range(of: "' _ '", options: .backwards)!
        let killInner = String(killCmd[killCmd.index(killCmd.startIndex, offsetBy: 7)..<killInnerEnd.lowerBound])
        XCTAssertFalse(killInner.contains("'\\''"), "killSessionCommand inner script must not contain escaped single quotes")
        XCTAssertFalse(killInner.contains("'"), "killSessionCommand inner script must not contain any single quotes")
        XCTAssertFalse(killCmd.contains("kill-session -t \"=$name\""))
        XCTAssertTrue(killCmd.contains("#{session_name}|@|#{session_id}"))
        XCTAssertTrue(killCmd.contains("kill-session -t \"$_found_sid\""))
        XCTAssertTrue(killCmd.contains("session not found: $name"))
        XCTAssertTrue(killCmd.contains("_kill_on -S \"$sock\""))
        XCTAssertTrue(killCmd.contains("if [ \"$_killed\" = \"1\" ]; then exit 0; fi"))
        XCTAssertFalse(killCmd.contains("$2"))
        XCTAssertTrue(killCmd.contains("err=\"$_e\""))
        XCTAssertTrue(killCmd.contains("/private/tmp"))
        XCTAssertTrue(killCmd.contains("${TMPDIR:-/tmp}"))
        XCTAssertTrue(killCmd.contains("${TMUX_TMPDIR:-}"))
        XCTAssertTrue(killCmd.contains("${XDG_RUNTIME_DIR:-}"))
        XCTAssertTrue(killCmd.contains("/run/user/$uid"))
        XCTAssertTrue(killCmd.contains("DARWIN_USER_TEMP_DIR"))
        XCTAssertTrue(killCmd.contains("/var/folders/*/*/T"))
        XCTAssertTrue(killCmd.contains("/var/tmp"))

        let injectedAttach = TMuxSessionHelper.attachCommand(sessionName: "sess\r\nrm -rf /")
        XCTAssertFalse(injectedAttach.contains("\n"))
        XCTAssertFalse(injectedAttach.contains("\r"))
        XCTAssertTrue(injectedAttach.hasSuffix(" _ '=sessrm -rf /'"))

        let injectedKill = TMuxSessionHelper.killSessionCommand(sessionName: "sess'1\nkillall tmux")
        XCTAssertFalse(injectedKill.contains("\n"))
        XCTAssertFalse(injectedKill.contains("\r"))
        XCTAssertTrue(injectedKill.hasPrefix("sh -c '"))
        XCTAssertTrue(injectedKill.hasSuffix(" _ 'sess'\\''1killall tmux'"))

        let metacharKill = TMuxSessionHelper.killSessionCommand(sessionName: "my \"agent\" $HOME `id`; rm -rf /")
        XCTAssertFalse(metacharKill.contains("\n"))
        XCTAssertFalse(metacharKill.contains("\r"))
        XCTAssertTrue(metacharKill.hasPrefix("sh -c '"))
        XCTAssertTrue(metacharKill.hasSuffix(" _ 'my \"agent\" $HOME `id`; rm -rf /'"))

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            for candidate in [attachCmd, oddAttach, injectedAttach, killCmd, injectedKill, metacharKill] {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: shellPath)
                proc.arguments = ["-n", "-c", candidate]
                try proc.run()
                proc.waitUntilExit()
                XCTAssertEqual(proc.terminationStatus, 0, "\(shellPath) -n failed on attach/kill command")
            }
        }
        #endif

        // Verify all socket-probing commands include the full cross-OS directory list.
        let crossOSTokens = [
            "/tmp",
            "/private/tmp",
            "${TMPDIR:-/tmp}",
            "${TMUX_TMPDIR:-}",
            "${XDG_RUNTIME_DIR:-}",
            "/run/user/$uid",
            "DARWIN_USER_TEMP_DIR",
            "/var/folders/*/*/T",
            "/var/tmp",
        ]
        let probedCommands = [
            ("attachCommand", attachCmd),
            ("safeAttachCommand", TMuxSessionHelper.safeAttachCommand(sessionName: "s1")),
            ("killSessionCommand", killCmd),
            ("sendKeysCommand", TMuxSessionHelper.sendKeysCommand(sessionName: "s1", text: "y")),
            ("sendSpecialKeyCommand", TMuxSessionHelper.sendSpecialKeyCommand(sessionName: "s1", key: "Escape")),
            ("splitPaneCommand", TMuxSessionHelper.splitPaneCommand(sessionName: "s1")),
            ("selectNextPaneCommand", TMuxSessionHelper.selectNextPaneCommand(sessionName: "s1")),
            ("listSessionsCommand", TMuxSessionHelper.listSessionsCommand()),
            ("listAndPeekSessionsCommand", TMuxSessionHelper.listAndPeekSessionsCommand()),
        ]
        for (label, cmd) in probedCommands {
            for token in crossOSTokens {
                XCTAssertTrue(cmd.contains(token), "\(label) missing cross-OS socket token: \(token)")
            }
        }

        let listCmd = TMuxSessionHelper.listSessionsCommand()
        XCTAssertFalse(listCmd.contains("\n"))
        XCTAssertFalse(listCmd.contains("\r"))
        XCTAssertTrue(listCmd.contains("command -v tmux >/dev/null 2>&1"))
        XCTAssertTrue(listCmd.contains("TERMAPP_TMUX_MISSING"))
        XCTAssertTrue(listCmd.contains("TERMAPP_PANES_BEGIN"))
        XCTAssertTrue(listCmd.contains("tmux list-sessions -F"))
        XCTAssertTrue(listCmd.contains("#{session_name}"))
        XCTAssertTrue(listCmd.contains("#{session_attached}"))
        XCTAssertTrue(listCmd.contains("#{session_windows}"))
        XCTAssertTrue(listCmd.contains("#{session_created}"))
        XCTAssertTrue(listCmd.contains("#{session_activity}"))
        XCTAssertTrue(listCmd.contains("#{pane_current_path}"))
        XCTAssertTrue(listCmd.contains("#{pane_current_command}"))
        XCTAssertTrue(listCmd.contains("tmux list-panes -a -F"))
        XCTAssertTrue(listCmd.contains("2>/dev/null || true"))
    }

    func testIsSessionAlreadyGoneError() {
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError("can't find session: foo"))
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError("CAN'T FIND SESSION: termapp-ai-claude-repo"))
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError("can't find window: windows"))
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError("can't find pane: %9"))
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError("no server running on /tmp/tmux-501/default"))
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError("error connecting to /tmp/tmux-501/default (No such file or directory)\nno server running"))
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError("session not found: dev"))
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError("Session Not Found"))

        XCTAssertFalse(TMuxSessionHelper.isSessionAlreadyGoneError("Permission denied"))
        XCTAssertFalse(TMuxSessionHelper.isSessionAlreadyGoneError("Connection refused"))
        XCTAssertFalse(TMuxSessionHelper.isSessionAlreadyGoneError("ssh: connect to host example.com port 22: Operation timed out"))
        XCTAssertFalse(TMuxSessionHelper.isSessionAlreadyGoneError("sh: tmux: command not found"))
        XCTAssertFalse(TMuxSessionHelper.isSessionAlreadyGoneError(""))
    }

    func testRemotePackageManagerDisplayNames() {
        XCTAssertEqual(
            TMuxSessionHelper.RemotePackageManager.allCases,
            [.brew, .apt, .dnf, .yum, .pacman, .apk, .zypper, .pkg, .unknown]
        )
        XCTAssertEqual(TMuxSessionHelper.RemotePackageManager.brew.displayName, "Homebrew")
        XCTAssertEqual(TMuxSessionHelper.RemotePackageManager.apt.displayName, "APT")
        XCTAssertEqual(TMuxSessionHelper.RemotePackageManager.dnf.displayName, "DNF")
        XCTAssertEqual(TMuxSessionHelper.RemotePackageManager.yum.displayName, "YUM")
        XCTAssertEqual(TMuxSessionHelper.RemotePackageManager.pacman.displayName, "Pacman")
        XCTAssertEqual(TMuxSessionHelper.RemotePackageManager.apk.displayName, "APK")
        XCTAssertEqual(TMuxSessionHelper.RemotePackageManager.zypper.displayName, "Zypper")
        XCTAssertEqual(TMuxSessionHelper.RemotePackageManager.pkg.displayName, "pkg")
        XCTAssertEqual(TMuxSessionHelper.RemotePackageManager.unknown.displayName, "Unknown")
    }

    func testCheckTmuxCommandAndParseTmuxAvailability() throws {
        let cmd = TMuxSessionHelper.checkTmuxCommand()
        XCTAssertFalse(cmd.contains("\n"))
        XCTAssertFalse(cmd.contains("\r"))
        XCTAssertTrue(cmd.contains("export PATH=\"$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\""))
        XCTAssertTrue(cmd.contains("command -v tmux >/dev/null 2>&1"))
        XCTAssertTrue(cmd.contains("TMUX:INSTALLED"))
        XCTAssertTrue(cmd.contains("TMUX:MISSING"))
        XCTAssertTrue(cmd.contains("id -u"))
        XCTAssertTrue(cmd.contains("ROOT:1"))
        XCTAssertTrue(cmd.contains("ROOT:0"))
        for token in ["brew", "apt-get", "PM:apt", "dnf", "yum", "pacman", "apk", "zypper", "pkg", "PM:unknown"] {
            XCTAssertTrue(cmd.contains(token), "Missing expected token \(token) in checkTmuxCommand")
        }

        let macParsed = TMuxSessionHelper.parseTmuxAvailability(from: "TMUX:INSTALLED\nROOT:0\nPM:brew\n")
        XCTAssertEqual(
            macParsed,
            TMuxSessionHelper.TMuxAvailability(isInstalled: true, packageManager: .brew, isRoot: false)
        )

        let linuxMotd = """
        Welcome to Ubuntu 24.04.1 LTS\r
        Last login: Tue Nov 25 09:00:00 2026\r
        TMUX:MISSING\r
        ROOT:1\r
        PM:apt\r
        """
        XCTAssertEqual(
            TMuxSessionHelper.parseTmuxAvailability(from: linuxMotd),
            TMuxSessionHelper.TMuxAvailability(isInstalled: false, packageManager: .apt, isRoot: true)
        )

        for pm in TMuxSessionHelper.RemotePackageManager.allCases {
            let parsed = TMuxSessionHelper.parseTmuxAvailability(from: "TMUX:MISSING\nROOT:0\nPM:\(pm.rawValue)\n")
            XCTAssertEqual(parsed.packageManager, pm)
            XCTAssertFalse(parsed.isInstalled)
            XCTAssertFalse(parsed.isRoot)
        }

        let unrecognizedPM = TMuxSessionHelper.parseTmuxAvailability(from: "TMUX:MISSING\nROOT:0\nPM:nix\n")
        XCTAssertEqual(
            unrecognizedPM,
            TMuxSessionHelper.TMuxAvailability(isInstalled: false, packageManager: .unknown, isRoot: false)
        )

        XCTAssertEqual(
            TMuxSessionHelper.parseTmuxAvailability(from: ""),
            TMuxSessionHelper.TMuxAvailability(isInstalled: false, packageManager: .unknown, isRoot: false)
        )

        let encoded = try JSONEncoder().encode(macParsed)
        let decoded = try JSONDecoder().decode(TMuxSessionHelper.TMuxAvailability.self, from: encoded)
        XCTAssertEqual(decoded, macParsed)
    }

    func testInstallTmuxCommand() {
        let standardPATHPrefix = "export PATH=\"$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"; "

        // Unknown always returns nil.
        for isRoot in [false, true] {
            for interactive in [false, true] {
                XCTAssertNil(
                    TMuxSessionHelper.installTmuxCommand(packageManager: .unknown, isRoot: isRoot, interactive: interactive)
                )
            }
        }

        // Brew never uses sudo.
        for isRoot in [false, true] {
            for interactive in [false, true] {
                let cmd = TMuxSessionHelper.installTmuxCommand(packageManager: .brew, isRoot: isRoot, interactive: interactive)
                XCTAssertEqual(cmd, standardPATHPrefix + "brew install tmux")
                XCTAssertFalse(cmd?.contains("sudo") ?? true)
            }
        }

        // APT variants.
        XCTAssertEqual(
            TMuxSessionHelper.installTmuxCommand(packageManager: .apt, isRoot: true, interactive: false),
            standardPATHPrefix + "DEBIAN_FRONTEND=noninteractive apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y tmux"
        )
        XCTAssertEqual(
            TMuxSessionHelper.installTmuxCommand(packageManager: .apt, isRoot: true, interactive: true),
            standardPATHPrefix + "DEBIAN_FRONTEND=noninteractive apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y tmux"
        )
        XCTAssertEqual(
            TMuxSessionHelper.installTmuxCommand(packageManager: .apt, isRoot: false, interactive: false),
            standardPATHPrefix + "sudo -n sh -c 'DEBIAN_FRONTEND=noninteractive apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y tmux'"
        )
        XCTAssertEqual(
            TMuxSessionHelper.installTmuxCommand(packageManager: .apt, isRoot: false, interactive: true),
            standardPATHPrefix + "sudo apt-get update && sudo apt-get install -y tmux"
        )

        // Other Linux / BSD package managers.
        let expectations: [(TMuxSessionHelper.RemotePackageManager, String)] = [
            (.dnf, "dnf install -y tmux"),
            (.yum, "yum install -y tmux"),
            (.pacman, "pacman -Sy --noconfirm tmux"),
            (.apk, "apk add --no-cache tmux"),
            (.zypper, "zypper --non-interactive install tmux"),
            (.pkg, "pkg install -y tmux"),
        ]

        for (pm, baseCmd) in expectations {
            XCTAssertEqual(
                TMuxSessionHelper.installTmuxCommand(packageManager: pm, isRoot: true, interactive: false),
                standardPATHPrefix + baseCmd
            )
            XCTAssertEqual(
                TMuxSessionHelper.installTmuxCommand(packageManager: pm, isRoot: false, interactive: false),
                standardPATHPrefix + "sudo -n " + baseCmd
            )
            XCTAssertEqual(
                TMuxSessionHelper.installTmuxCommand(packageManager: pm, isRoot: false, interactive: true),
                standardPATHPrefix + "sudo " + baseCmd
            )
        }
    }

    func testSafeAttachCommand() throws {
        let cmd = TMuxSessionHelper.safeAttachCommand(sessionName: "termapp-ai-claude-app")
        XCTAssertFalse(cmd.contains("\n"))
        XCTAssertFalse(cmd.contains("\r"))
        XCTAssertTrue(cmd.hasPrefix("sh -c '"))
        XCTAssertTrue(cmd.hasSuffix(" _ '=termapp-ai-claude-app'"))
        XCTAssertTrue(cmd.contains("command -v tmux >/dev/null 2>&1 || exit 0"))
        XCTAssertTrue(cmd.contains("tmux has-session -t \"$target\""))
        XCTAssertTrue(cmd.contains("exec tmux attach-session -t \"$target\""))
        XCTAssertTrue(cmd.contains("exec tmux -S \"$sock\" attach-session -t \"$target\""))
        let safeAttachInnerEnd = cmd.range(of: "' _ '", options: .backwards)!
        let safeAttachInner = String(cmd[cmd.index(cmd.startIndex, offsetBy: 7)..<safeAttachInnerEnd.lowerBound])
        XCTAssertFalse(safeAttachInner.contains("'\\''"), "safeAttachCommand inner script must not contain escaped single quotes")
        XCTAssertFalse(safeAttachInner.contains("'"), "safeAttachCommand inner script must not contain any single quotes")

        let odd = TMuxSessionHelper.safeAttachCommand(sessionName: "odd'name$(id)\r\nid")
        XCTAssertFalse(odd.contains("\n"))
        XCTAssertFalse(odd.contains("\r"))
        XCTAssertTrue(odd.hasSuffix(" _ '=odd'\\''name$(id)id'"))

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            for candidate in [cmd, odd] {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: shellPath)
                proc.arguments = ["-n", "-c", candidate]
                try proc.run()
                proc.waitUntilExit()
                XCTAssertEqual(proc.terminationStatus, 0, "\(shellPath) -n failed on safeAttachCommand")
            }
        }
        #endif
    }

    func testParseListAndPeekOutputMetadataAndCompatibility() {
        let peekCmd = TMuxSessionHelper.listAndPeekSessionsCommand(captureLines: 12)
        XCTAssertTrue(peekCmd.contains("#{session_attached}"))
        XCTAssertTrue(peekCmd.contains("#{session_windows}"))
        XCTAssertTrue(peekCmd.contains("#{session_created}"))
        XCTAssertTrue(peekCmd.contains("#{session_activity}"))
        XCTAssertTrue(peekCmd.contains("#{pane_title}"))
        XCTAssertTrue(peekCmd.contains("tmux capture-pane -t \"=${_name}:\" -p -S -12"))
        XCTAssertTrue(peekCmd.contains("tmux -S \"$sock\" capture-pane -t \"=${_name}:\" -p -S -12"))

        let defaultSession = TMuxSessionHelper.TMuxPeekedSession(
            sessionName: "compat",
            currentPath: "/tmp",
            currentCommand: "zsh",
            paneOutput: "$ "
        )
        XCTAssertEqual(defaultSession.paneCount, 1)
        XCTAssertFalse(defaultSession.isAttached)
        XCTAssertEqual(defaultSession.windowCount, 1)
        XCTAssertNil(defaultSession.createdAt)
        XCTAssertNil(defaultSession.lastActivityAt)
        XCTAssertEqual(defaultSession.paneCommands, [])
        XCTAssertNil(defaultSession.paneTitle)

        let raw = """
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-claude-app\t/Users/dev/app\tclaude\t2\t1\t3\t1700000000\t1700000500\t✳ Claude Code
        Waiting for approval
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)tabbed-title\t/srv/api\tnode\t1\t0\t1\t1700000000\t1700000500\tClaude Code\tfeature/auth
        Working
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)detached-session\t/srv/api\tcodex\t1\t0\t0\t\t
        Idle prompt
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)four-col\t/tmp\tzsh\t4
        $
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)three-col\t/var/tmp\tbash
        $
        \(TMuxSessionHelper.peekSessionEndMarker)
        """

        let parsed = TMuxSessionHelper.parseListAndPeekOutput(raw)
        XCTAssertEqual(parsed.count, 5)

        XCTAssertEqual(parsed[0].sessionName, "termapp-ai-claude-app")
        XCTAssertEqual(parsed[0].currentPath, "/Users/dev/app")
        XCTAssertEqual(parsed[0].currentCommand, "claude")
        XCTAssertEqual(parsed[0].paneCount, 2)
        XCTAssertTrue(parsed[0].isAttached)
        XCTAssertEqual(parsed[0].windowCount, 3)
        XCTAssertEqual(parsed[0].createdAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(parsed[0].lastActivityAt, Date(timeIntervalSince1970: 1_700_000_500))
        XCTAssertEqual(parsed[0].paneCommands, [])
        XCTAssertEqual(parsed[0].paneTitle, "✳ Claude Code")
        XCTAssertEqual(parsed[0].paneOutput, "Waiting for approval")

        XCTAssertEqual(parsed[1].sessionName, "tabbed-title")
        XCTAssertEqual(parsed[1].paneTitle, "Claude Code\tfeature/auth")

        XCTAssertEqual(parsed[2].sessionName, "detached-session")
        XCTAssertFalse(parsed[2].isAttached)
        XCTAssertEqual(parsed[2].windowCount, 1)
        XCTAssertNil(parsed[2].createdAt)
        XCTAssertNil(parsed[2].lastActivityAt)
        XCTAssertNil(parsed[2].paneTitle)

        XCTAssertEqual(parsed[3].sessionName, "four-col")
        XCTAssertEqual(parsed[3].paneCount, 4)
        XCTAssertFalse(parsed[3].isAttached)
        XCTAssertEqual(parsed[3].windowCount, 1)
        XCTAssertNil(parsed[3].createdAt)
        XCTAssertNil(parsed[3].lastActivityAt)
        XCTAssertNil(parsed[3].paneTitle)

        XCTAssertEqual(parsed[4].sessionName, "three-col")
        XCTAssertEqual(parsed[4].paneCount, 1)
        XCTAssertFalse(parsed[4].isAttached)
        XCTAssertEqual(parsed[4].windowCount, 1)
        XCTAssertNil(parsed[4].createdAt)
        XCTAssertNil(parsed[4].lastActivityAt)
        XCTAssertNil(parsed[4].paneTitle)
    }

    #if os(macOS)
    func testKillSessionCommandPreservesAlternateSocketErrorAndAvoidsPrefixKill() throws {
        let tempDir = URL(fileURLWithPath: "/tmp/ta-k-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let uid = getuid()
        let sockDir = tempDir.appendingPathComponent("tmux-\(uid)")
        try FileManager.default.createDirectory(at: sockDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        // Create a real UNIX domain socket file so `[ -S "$sock" ]` matches in socketProbeLoop.
        let fakeSockPath = sockDir.appendingPathComponent("alt-sock").path
        let sockFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(sockFD, 0)
        defer { close(sockFD) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        fakeSockPath.withCString { cstr in
            withUnsafeMutableBytes(of: &addr.sun_path) { buf in
                let maxLen = buf.count - 1
                let len = min(strlen(cstr), maxLen)
                memcpy(buf.baseAddress!, cstr, len)
                buf[len] = 0
            }
        }
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sockFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindResult, 0, "Failed to bind temp UNIX socket at \(fakeSockPath)")

        // Mock tmux binary that returns `no server running` on default socket and `Permission denied` on alt-sock.
        let mockBinDir = tempDir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: mockBinDir, withIntermediateDirectories: true)
        let mockTmux = mockBinDir.appendingPathComponent("tmux")
        let mockScript = """
        #!/bin/sh
        if [ "$1" = "-S" ]; then
            case "$2" in
            *"alt-sock")
                printf 'error connecting to %s (Permission denied)\\n' "$2" >&2
                exit 1
                ;;
            esac
        fi
        printf 'no server running on /tmp/tmux-\(uid)/default\\n' >&2
        exit 1
        """
        try mockScript.write(to: mockTmux, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockTmux.path)

        let killCmd = TMuxSessionHelper.killSessionCommand(sessionName: "termapp-ai-claude-app")
        // Replace scanPATH export prefix so our mock tmux is resolved first.
        let envCmd = "PATH=\(TMuxSessionHelper.shellQuote(mockBinDir.path)):\"$PATH\"; " + killCmd.replacingOccurrences(
            of: "export PATH=\"$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin:/home/linuxbrew/.linuxbrew/bin:$PATH\"",
            with: "export PATH=\"\(mockBinDir.path):$PATH\""
        )
        let proc = Process()
        let errPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", envCmd]
        var env = ProcessInfo.processInfo.environment
        env["TMUX_TMPDIR"] = tempDir.path
        proc.environment = env
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(proc.terminationStatus, 1)
        XCTAssertTrue(stderr.contains("Permission denied"), "Expected alternate socket error to be preserved, got: \(stderr)")
        XCTAssertFalse(TMuxSessionHelper.isSessionAlreadyGoneError(stderr))
    }

    func testMultiSocketListAndPeekDeduplicationWithRealTmux() throws {
        // Locate real tmux if installed on the test machine.
        let whichProc = Process()
        let whichOut = Pipe()
        whichProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        whichProc.arguments = ["-c", "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"; command -v tmux"]
        whichProc.standardOutput = whichOut
        try whichProc.run()
        whichProc.waitUntilExit()
        let tmuxPath = (String(data: whichOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard whichProc.terminationStatus == 0, !tmuxPath.isEmpty else {
            throw XCTSkip("tmux not installed on test host")
        }

        let tempDir = URL(fileURLWithPath: "/tmp/ta-m-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let uid = getuid()
        let sockDir = tempDir.appendingPathComponent("tmux-\(uid)")
        try FileManager.default.createDirectory(at: sockDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let defaultSession = "termapp-ai-claude-def-\(UUID().uuidString.prefix(6).lowercased())"
        let prefixSurvivor = "\(defaultSession)-2"
        let altSession = "termapp-ai-codex-alt-\(UUID().uuidString.prefix(6).lowercased())"
        let altSocket = sockDir.appendingPathComponent("alt-\(UUID().uuidString.prefix(6).lowercased())").path

        var env = ProcessInfo.processInfo.environment
        env["TMUX_TMPDIR"] = tempDir.path
        env["LC_CTYPE"] = "UTF-8"
        env.removeValue(forKey: "TMUX")

        func runSh(_ command: String) throws -> (status: Int32, stdout: String, stderr: String) {
            let p = Process()
            let outP = Pipe()
            let errP = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command]
            p.environment = env
            p.standardOutput = outP
            p.standardError = errP
            try p.run()
            p.waitUntilExit()
            let out = String(data: outP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (p.terminationStatus, out, err)
        }

        defer {
            _ = try? runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) kill-server 2>/dev/null || true")
            _ = try? runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) -S \(TMuxSessionHelper.shellQuote(altSocket)) kill-server 2>/dev/null || true")
        }

        // Start one session on the default socket (under TMUX_TMPDIR) and one on an alternate socket.
        let r1 = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) new-session -d -s \(TMuxSessionHelper.shellQuote(prefixSurvivor)) 'sleep 60'")
        XCTAssertEqual(r1.status, 0, "Failed to start default tmux session: \(r1.stderr)")
        let r2 = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) -S \(TMuxSessionHelper.shellQuote(altSocket)) new-session -d -s \(TMuxSessionHelper.shellQuote(altSession)) 'sleep 60'")
        XCTAssertEqual(r2.status, 0, "Failed to start alt-socket tmux session: \(r2.stderr)")

        // 1. listSessionsCommand discovers both default and alternate sockets without duplicating default sessions.
        let listRes = try runSh(TMuxSessionHelper.listSessionsCommand())
        XCTAssertEqual(listRes.status, 0, "listSessionsCommand failed: \(listRes.stderr)")
        let listed = TMuxSessionHelper.parseSessions(from: listRes.stdout, onlyTermAppManaged: false)
        XCTAssertEqual(listed.filter { $0.sessionName == prefixSurvivor }.count, 1)
        XCTAssertEqual(listed.filter { $0.sessionName == altSession }.count, 1)

        // 2. listAndPeekSessionsCommand discovers both sockets, deduplicates, and populates metadata.
        let peekRes = try runSh(TMuxSessionHelper.listAndPeekSessionsCommand(captureLines: 5))
        XCTAssertEqual(peekRes.status, 0, "listAndPeekSessionsCommand failed: \(peekRes.stderr)")
        let peeked = TMuxSessionHelper.parseListAndPeekOutput(peekRes.stdout)
        let defPeeks = peeked.filter { $0.sessionName == prefixSurvivor }
        let altPeeks = peeked.filter { $0.sessionName == altSession }
        XCTAssertEqual(defPeeks.count, 1)
        XCTAssertEqual(altPeeks.count, 1)
        XCTAssertEqual(defPeeks.first?.windowCount, 1)
        XCTAssertNotNil(defPeeks.first?.createdAt)
        XCTAssertNotNil(defPeeks.first?.lastActivityAt)

        // 3. killSessionCommand with prefix name must NOT kill `<name>-2`.
        let killPrefixRes = try runSh(TMuxSessionHelper.killSessionCommand(sessionName: defaultSession))
        XCTAssertNotEqual(killPrefixRes.status, 0)
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError(killPrefixRes.stderr))

        let afterPrefixKill = try runSh(TMuxSessionHelper.listSessionsCommand())
        let remainingAfterPrefix = TMuxSessionHelper.parseSessions(from: afterPrefixKill.stdout, onlyTermAppManaged: false)
        XCTAssertEqual(remainingAfterPrefix.filter { $0.sessionName == prefixSurvivor }.count, 1, "Prefix kill must not kill \(prefixSurvivor)")

        // 4. killSessionCommand kills the alternate-socket session by exact name.
        let killAltRes = try runSh(TMuxSessionHelper.killSessionCommand(sessionName: altSession))
        XCTAssertEqual(killAltRes.status, 0, "Failed to kill alt-socket session: \(killAltRes.stderr)")

        let afterAltKill = try runSh(TMuxSessionHelper.listSessionsCommand())
        let remainingAfterAlt = TMuxSessionHelper.parseSessions(from: afterAltKill.stdout, onlyTermAppManaged: false)
        XCTAssertEqual(remainingAfterAlt.filter { $0.sessionName == altSession }.count, 0, "Alt-socket session should be gone after kill")

        // 5. killSessionCommand kills a numeric session name (e.g. "0") cleanly without harming other sessions.
        let rNum = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) new-session -d -s 0 'sleep 60'")
        XCTAssertEqual(rNum.status, 0, "Failed to start numeric tmux session '0': \(rNum.stderr)")
        let killNumRes = try runSh(TMuxSessionHelper.killSessionCommand(sessionName: "0"))
        XCTAssertEqual(killNumRes.status, 0, "Failed to kill numeric session '0': \(killNumRes.stderr)")
        let afterNumKill = try runSh(TMuxSessionHelper.listSessionsCommand())
        let remainingAfterNum = TMuxSessionHelper.parseSessions(from: afterNumKill.stdout, onlyTermAppManaged: false)
        XCTAssertEqual(remainingAfterNum.filter { $0.sessionName == "0" }.count, 0, "Numeric session '0' should be gone")
        XCTAssertEqual(remainingAfterNum.filter { $0.sessionName == prefixSurvivor }.count, 1, "Other sessions must remain intact")

        // 6. Same session name on BOTH default and alternate sockets kills BOTH copies.
        let dupSession = "termapp-ai-dup-\(UUID().uuidString.prefix(6).lowercased())"
        let rDupDef = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) new-session -d -s \(TMuxSessionHelper.shellQuote(dupSession)) 'sleep 60'")
        XCTAssertEqual(rDupDef.status, 0, "Failed to start dup session on default socket: \(rDupDef.stderr)")
        let rDupAlt = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) -S \(TMuxSessionHelper.shellQuote(altSocket)) new-session -d -s \(TMuxSessionHelper.shellQuote(dupSession)) 'sleep 60'")
        XCTAssertEqual(rDupAlt.status, 0, "Failed to start dup session on alt socket: \(rDupAlt.stderr)")

        let killDupRes = try runSh(TMuxSessionHelper.killSessionCommand(sessionName: dupSession))
        XCTAssertEqual(killDupRes.status, 0, "Failed to kill duplicate session across sockets: \(killDupRes.stderr)")

        // Verify neither default socket nor alt socket still has dupSession.
        let checkDef = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) has-session -t \(TMuxSessionHelper.shellQuote("=" + dupSession)) 2>/dev/null")
        XCTAssertNotEqual(checkDef.status, 0, "Default socket copy of \(dupSession) must be killed")
        let checkAlt = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) -S \(TMuxSessionHelper.shellQuote(altSocket)) has-session -t \(TMuxSessionHelper.shellQuote("=" + dupSession)) 2>/dev/null")
        XCTAssertNotEqual(checkAlt.status, 0, "Alternate socket copy of \(dupSession) must be killed")
    }

    func testKillSessionCommandDottedNameWithRealTmux() throws {
        let whichProc = Process()
        let whichOut = Pipe()
        whichProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        whichProc.arguments = ["-c", "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"; command -v tmux"]
        whichProc.standardOutput = whichOut
        try whichProc.run()
        whichProc.waitUntilExit()
        let tmuxPath = (String(data: whichOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard whichProc.terminationStatus == 0, !tmuxPath.isEmpty else {
            throw XCTSkip("tmux not installed on test host")
        }

        let tempDir = URL(fileURLWithPath: "/tmp/ta-dot-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var env = ProcessInfo.processInfo.environment
        env["TMUX_TMPDIR"] = tempDir.path
        env["LC_CTYPE"] = "UTF-8"
        env.removeValue(forKey: "TMUX")

        func runSh(_ command: String) throws -> (status: Int32, stdout: String, stderr: String) {
            let p = Process()
            let outP = Pipe()
            let errP = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command]
            p.environment = env
            p.standardOutput = outP
            p.standardError = errP
            try p.run()
            p.waitUntilExit()
            let out = String(data: outP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (p.terminationStatus, out, err)
        }

        defer {
            _ = try? runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) kill-server 2>/dev/null || true")
        }

        // Start a live server with an unrelated session so `list-sessions` succeeds.
        let keeperSession = "termapp-ai-keeper-\(UUID().uuidString.prefix(6).lowercased())"
        let startRes = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) new-session -d -s \(TMuxSessionHelper.shellQuote(keeperSession)) 'sleep 60'")
        XCTAssertEqual(startRes.status, 0, "Failed to start keeper tmux session: \(startRes.stderr)")

        // Killing a non-existent dotted name must exit 1 with "session not found: windows.tmux" and never "can't find window".
        let killDotted = try runSh(TMuxSessionHelper.killSessionCommand(sessionName: "windows.tmux"))
        XCTAssertEqual(killDotted.status, 1)
        XCTAssertEqual(killDotted.stderr.trimmingCharacters(in: .whitespacesAndNewlines), "session not found: windows.tmux")
        XCTAssertFalse(killDotted.stderr.lowercased().contains("can't find window"), "Unexpected window error: \(killDotted.stderr)")
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError(killDotted.stderr))

        // Keeper session must remain intact.
        let checkKeeper = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) has-session -t \(TMuxSessionHelper.shellQuote("=" + keeperSession)) 2>/dev/null")
        XCTAssertEqual(checkKeeper.status, 0, "Keeper session should remain alive")
    }

    func testKillSessionCommandFallsBackToExactSessionID() throws {
        let tempDir = URL(fileURLWithPath: "/tmp/ta-fb-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logFile = tempDir.appendingPathComponent("killed.log")
        let mockBinDir = tempDir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: mockBinDir, withIntermediateDirectories: true)
        let mockTmux = mockBinDir.appendingPathComponent("tmux")

        // Simulate older tmux (< 2.1) that rejects `=name` syntax, forcing fallback to `list-sessions` + `$id`.
        let mockScript = """
        #!/bin/sh
        if [ "$1" = "-S" ]; then shift 2; fi
        if [ "$1" = "kill-session" ] && [ "$2" = "-t" ]; then
            case "$3" in
            =*)
                printf "can't find session: %s\\n" "$3" >&2
                exit 1
                ;;
            '$7')
                printf '%s\\n' "$3" >> \(TMuxSessionHelper.shellQuote(logFile.path))
                exit 0
                ;;
            *)
                printf "can't find session: %s\\n" "$3" >&2
                exit 1
                ;;
            esac
        fi
        if [ "$1" = "list-sessions" ]; then
            printf 'foo-2|@|$6\\nfoo|@|$7\\n'
            exit 0
        fi
        exit 1
        """
        try mockScript.write(to: mockTmux, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockTmux.path)

        let killCmd = TMuxSessionHelper.killSessionCommand(sessionName: "foo")
        let envCmd = "PATH=\(TMuxSessionHelper.shellQuote(mockBinDir.path)):\"$PATH\"; " + killCmd.replacingOccurrences(
            of: "export PATH=\"$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin:/home/linuxbrew/.linuxbrew/bin:$PATH\"",
            with: "export PATH=\"\(mockBinDir.path):$PATH\""
        )
        let proc = Process()
        let errPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", envCmd]
        var env = ProcessInfo.processInfo.environment
        env["TMUX_TMPDIR"] = tempDir.path
        proc.environment = env
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        XCTAssertEqual(proc.terminationStatus, 0)
        let killedLines = ((try? String(contentsOf: logFile, encoding: .utf8)) ?? "")
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        XCTAssertFalse(killedLines.isEmpty, "Expected fallback to kill exact session ID $7 for 'foo'")
        XCTAssertTrue(killedLines.allSatisfy { $0 == "$7" }, "Expected fallback to kill only $7 ('foo'), never $6 ('foo-2'), got: \(killedLines)")
    }
    #endif

    // MARK: - Output Parsing

    func testParseSessions() {
        XCTAssertEqual(TMuxSessionHelper.parseSessions(from: ""), [])
        XCTAssertEqual(TMuxSessionHelper.parseSessions(from: "\n   \n"), [])

        let sample = [
            "termapp-ai-claude-term-app\t1\t2\t1700000000\t1700000500\t/Users/me/term-app",
            "termapp-ai-agy-backend-api\t0\t1\t1700000100\t\t~/backend api",
            "dev-shell\t2\t3\t1700000200\t1700000600\t/tmp",
            "malformed-single-column",
            "termapp-ai-codex-broken\tnotanint\t1\t1700000000\t1700000000\t/tmp",
            "termapp-ai-aider-missingwindows\t0\tabc\t1700000000\t1700000000\t/tmp",
            "\t0\t1\t1700000000\t1700000000\t/tmp",
            "termapp-ai-opencode-minimal\t0\t1"
        ].joined(separator: "\n")

        let managedOnly = TMuxSessionHelper.parseSessions(from: sample, onlyTermAppManaged: true)
        XCTAssertEqual(managedOnly.count, 3)

        XCTAssertEqual(managedOnly[0].id, "termapp-ai-claude-term-app")
        XCTAssertEqual(managedOnly[0].sessionName, "termapp-ai-claude-term-app")
        XCTAssertEqual(managedOnly[0].agentSlug, "claude")
        XCTAssertEqual(managedOnly[0].projectSlug, "term-app")
        XCTAssertTrue(managedOnly[0].isAttached)
        XCTAssertEqual(managedOnly[0].windowCount, 2)
        XCTAssertEqual(managedOnly[0].createdAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(managedOnly[0].lastActivityAt, Date(timeIntervalSince1970: 1_700_000_500))
        XCTAssertEqual(managedOnly[0].currentPath, "/Users/me/term-app")

        XCTAssertEqual(managedOnly[1].agentSlug, "agy")
        XCTAssertEqual(managedOnly[1].projectSlug, "backend-api")
        XCTAssertFalse(managedOnly[1].isAttached)
        XCTAssertNil(managedOnly[1].lastActivityAt)
        XCTAssertEqual(managedOnly[1].currentPath, "~/backend api")

        XCTAssertEqual(managedOnly[2].agentSlug, "opencode")
        XCTAssertEqual(managedOnly[2].projectSlug, "minimal")
        XCTAssertNil(managedOnly[2].createdAt)
        XCTAssertNil(managedOnly[2].currentPath)

        let allSessions = TMuxSessionHelper.parseSessions(from: sample, onlyTermAppManaged: false)
        XCTAssertEqual(allSessions.count, 4)
        XCTAssertEqual(allSessions[2].sessionName, "dev-shell")
        XCTAssertEqual(allSessions[2].agentSlug, "")
        XCTAssertEqual(allSessions[2].projectSlug, "")
        XCTAssertFalse(allSessions[2].isTermAppManaged)
        XCTAssertNil(allSessions[2].detectedCommand)
        XCTAssertFalse(allSessions[2].isAISession)
        XCTAssertTrue(allSessions[2].isAttached)
        XCTAssertEqual(allSessions[2].windowCount, 3)
        XCTAssertEqual(allSessions[2].currentPath, "/tmp")
    }

    func testDiscoverArbitrarySessionsAndAutoDetectAgents() throws {
        let output = [
            "termapp-ai-claude-term-app\t1\t1\t1700000000\t1700000900\t/Users/me/term-app\tclaude",
            "dev\t1\t2\t1700000100\t1700000800\t/Users/me/my-service\tclaude",
            "0\t0\t1\t1700000200\t1700000700\t/srv/Api_V2\t/opt/homebrew/bin/CODEX",
            "ops\t0\t3\t1700000300\t1700000600\t/home/ubuntu\tzsh",
            "main\t0\t1\t1700000400\t1700000500\t/Users/me\t-zsh",
            "scratch\t1\t1\t1700000450\t1700000480\t/tmp\tnode",
            "custom-run\t0\t1\t1700000460\t1700000470\t/Users/me/goose-repo\tgoose",
            TMuxSessionHelper.panesBeginMarker,
            "ops\tzsh\t/home/ubuntu",
            "ops\t/usr/local/bin/agy\t/home/ubuntu/agent-workspace",
            "main\tbash\t/Users/me",
            "main\tvim\t/Users/me",
            "scratch\tnode\t/tmp",
        ].joined(separator: "\n")

        // Managed-only filter excludes non-termapp-ai sessions even if they run AI CLIs.
        let managedOnly = TMuxSessionHelper.parseSessions(from: output, onlyTermAppManaged: true)
        XCTAssertEqual(managedOnly.map(\.sessionName), ["termapp-ai-claude-term-app"])
        XCTAssertTrue(managedOnly[0].isTermAppManaged)
        XCTAssertEqual(managedOnly[0].detectedCommand, "claude")
        XCTAssertTrue(managedOnly[0].isAISession)

        // All sessions discovery + built-in and custom command detection.
        let sessions = TMuxSessionHelper.parseSessions(
            from: output,
            onlyTermAppManaged: false,
            knownCommands: ["goose": "goose-agent"]
        )
        XCTAssertEqual(sessions.count, 7)

        // 0: TermApp-managed session
        XCTAssertTrue(sessions[0].isTermAppManaged)
        XCTAssertTrue(sessions[0].isAISession)
        XCTAssertEqual(sessions[0].agentSlug, "claude")
        XCTAssertEqual(sessions[0].projectSlug, "term-app")
        XCTAssertEqual(sessions[0].detectedCommand, "claude")

        // 1: Arbitrary session "dev" running claude in 7th column
        XCTAssertEqual(sessions[1].sessionName, "dev")
        XCTAssertFalse(sessions[1].isTermAppManaged)
        XCTAssertTrue(sessions[1].isAISession)
        XCTAssertEqual(sessions[1].agentSlug, "claude")
        XCTAssertEqual(sessions[1].projectSlug, "my-service")
        XCTAssertEqual(sessions[1].detectedCommand, "claude")
        XCTAssertEqual(sessions[1].currentPath, "/Users/me/my-service")

        // 2: Numeric session "0" running /opt/homebrew/bin/CODEX (case-insensitive basename)
        XCTAssertEqual(sessions[2].sessionName, "0")
        XCTAssertFalse(sessions[2].isTermAppManaged)
        XCTAssertTrue(sessions[2].isAISession)
        XCTAssertEqual(sessions[2].agentSlug, "codex")
        XCTAssertEqual(sessions[2].projectSlug, "api-v2")
        XCTAssertEqual(sessions[2].detectedCommand, "codex")

        // 3: Multi-pane session "ops" where active pane is zsh but secondary pane runs agy
        XCTAssertEqual(sessions[3].sessionName, "ops")
        XCTAssertFalse(sessions[3].isTermAppManaged)
        XCTAssertTrue(sessions[3].isAISession)
        XCTAssertEqual(sessions[3].agentSlug, "agy")
        XCTAssertEqual(sessions[3].projectSlug, "agent-workspace")
        XCTAssertEqual(sessions[3].detectedCommand, "agy")
        XCTAssertEqual(sessions[3].currentPath, "/home/ubuntu/agent-workspace")

        // 4: General session "main" running -zsh / bash / vim (not AI)
        XCTAssertEqual(sessions[4].sessionName, "main")
        XCTAssertFalse(sessions[4].isTermAppManaged)
        XCTAssertFalse(sessions[4].isAISession)
        XCTAssertEqual(sessions[4].agentSlug, "")
        XCTAssertEqual(sessions[4].projectSlug, "main")
        XCTAssertEqual(sessions[4].detectedCommand, "zsh")

        // 5: General session "scratch" running node (not AI)
        XCTAssertEqual(sessions[5].sessionName, "scratch")
        XCTAssertFalse(sessions[5].isTermAppManaged)
        XCTAssertFalse(sessions[5].isAISession)
        XCTAssertEqual(sessions[5].agentSlug, "")
        XCTAssertEqual(sessions[5].projectSlug, "scratch")
        XCTAssertEqual(sessions[5].detectedCommand, "node")

        // 6: Custom preset CLI detected via knownCommands
        XCTAssertEqual(sessions[6].sessionName, "custom-run")
        XCTAssertFalse(sessions[6].isTermAppManaged)
        XCTAssertTrue(sessions[6].isAISession)
        XCTAssertEqual(sessions[6].agentSlug, "goose-agent")
        XCTAssertEqual(sessions[6].projectSlug, "goose-repo")
        XCTAssertEqual(sessions[6].detectedCommand, "goose")
    }

    func testAutoDetectAiderOpenCodeAndPathFallbacks() throws {
        let output = [
            "work\t0\t2\t1700000000\t1700000100\t\tzsh",
            "assist\t1\t1\t1700000000\t1700000200\t\topencode",
            TMuxSessionHelper.panesBeginMarker,
            "work\tzsh\t",
            "work\taider\t/srv/billing",
        ].joined(separator: "\n")

        let sessions = TMuxSessionHelper.parseSessions(from: output, onlyTermAppManaged: false)
        XCTAssertEqual(sessions.count, 2)

        XCTAssertEqual(sessions[0].sessionName, "work")
        XCTAssertEqual(sessions[0].agentSlug, "aider")
        XCTAssertEqual(sessions[0].projectSlug, "billing")
        XCTAssertEqual(sessions[0].currentPath, "/srv/billing")
        XCTAssertTrue(sessions[0].isAISession)

        XCTAssertEqual(sessions[1].sessionName, "assist")
        XCTAssertEqual(sessions[1].agentSlug, "opencode")
        XCTAssertEqual(sessions[1].projectSlug, "assist")
        XCTAssertNil(sessions[1].currentPath)
        XCTAssertTrue(sessions[1].isAISession)
    }

    func testRemoteAISessionDefaultsAndCodableBackwardCompatibility() throws {
        // Existing initializer defaults remain backward compatible.
        let defaultInitSession = TMuxSessionHelper.RemoteAISession(
            sessionName: "termapp-ai-claude-app",
            agentSlug: "claude",
            projectSlug: "app",
            isAttached: true,
            windowCount: 1
        )
        XCTAssertTrue(defaultInitSession.isTermAppManaged)
        XCTAssertNil(defaultInitSession.detectedCommand)
        XCTAssertTrue(defaultInitSession.isAISession)

        // Managed session whose agent exited to shell remains an AI session.
        let managedExited = TMuxSessionHelper.RemoteAISession(
            sessionName: "termapp-ai-codex-api",
            agentSlug: "codex",
            projectSlug: "api",
            isAttached: false,
            windowCount: 1,
            isTermAppManaged: true,
            detectedCommand: "zsh"
        )
        XCTAssertTrue(managedExited.isAISession)

        let encoded = try JSONEncoder().encode(managedExited)
        let decoded = try JSONDecoder().decode(TMuxSessionHelper.RemoteAISession.self, from: encoded)
        XCTAssertEqual(decoded, managedExited)

        // Legacy encoded payload lacking isTermAppManaged / detectedCommand decodes cleanly.
        let legacyJSON = """
        {"id":"dev","sessionName":"dev","agentSlug":"","projectSlug":"","isAttached":false,"windowCount":1}
        """
        let legacyDecoded = try JSONDecoder().decode(
            TMuxSessionHelper.RemoteAISession.self,
            from: Data(legacyJSON.utf8)
        )
        XCTAssertFalse(legacyDecoded.isTermAppManaged)
        XCTAssertNil(legacyDecoded.detectedCommand)
        XCTAssertFalse(legacyDecoded.isAISession)
    }

    func testIsTmuxMissingAndListSessionsShellSyntax() throws {
        XCTAssertTrue(TMuxSessionHelper.isTmuxMissing(in: "TERMAPP_TMUX_MISSING\n"))
        XCTAssertTrue(TMuxSessionHelper.isTmuxMissing(in: "Welcome\r\nTERMAPP_TMUX_MISSING\r\n"))
        XCTAssertFalse(TMuxSessionHelper.isTmuxMissing(in: ""))
        XCTAssertFalse(TMuxSessionHelper.isTmuxMissing(in: "TERMAPP_PANES_BEGIN\n"))
        XCTAssertFalse(
            TMuxSessionHelper.isTmuxMissing(
                in: "TERMAPP_TMUX_MISSING\t0\t1\t1700000000\t1700000000\t/tmp\tzsh\nTERMAPP_PANES_BEGIN\n"
            )
        )
        XCTAssertTrue(TMuxSessionHelper.hasPanesBeginMarker(in: "TERMAPP_PANES_BEGIN\n"))
        XCTAssertTrue(TMuxSessionHelper.hasPanesBeginMarker(in: "sess\t0\t1\r\nTERMAPP_PANES_BEGIN\r\n"))
        XCTAssertFalse(TMuxSessionHelper.hasPanesBeginMarker(in: ""))
        XCTAssertFalse(TMuxSessionHelper.hasPanesBeginMarker(in: "sh -c '... TERMAPP_PANES_BEGIN ...'"))
        XCTAssertFalse(TMuxSessionHelper.hasPanesBeginMarker(in: "TERMAPP_TMUX_MISSING\n"))
        XCTAssertEqual(TMuxSessionHelper.parseSessions(from: "TERMAPP_TMUX_MISSING\n", onlyTermAppManaged: false), [])

        let cmd = TMuxSessionHelper.listSessionsCommand()
        XCTAssertFalse(cmd.contains("\n"))
        XCTAssertFalse(cmd.contains("\r"))
        XCTAssertTrue(cmd.hasPrefix("sh -c '"))
        XCTAssertTrue(cmd.hasSuffix("'"))
        XCTAssertEqual(cmd.filter { $0 == "'" }.count, 2)
        XCTAssertEqual(cmd.filter { $0 == "\"" }.count % 2, 0)
        XCTAssertTrue(cmd.contains("/opt/local/bin:/home/linuxbrew/.linuxbrew/bin:$PATH"))
        XCTAssertTrue(cmd.contains("${TMPDIR:-/tmp}"))
        XCTAssertTrue(cmd.contains("${TMUX_TMPDIR:-}"))
        XCTAssertTrue(cmd.contains("tmux -S \"$sock\" list-sessions -F"))
        XCTAssertTrue(cmd.contains("tmux -S \"$sock\" list-panes -a -F"))
        XCTAssertTrue(cmd.contains("if command -v tmux >/dev/null 2>&1; then "))
        XCTAssertTrue(cmd.contains("else printf \"TERMAPP_TMUX_MISSING\\n\"; fi"))

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            let syntaxProc = Process()
            syntaxProc.executableURL = URL(fileURLWithPath: shellPath)
            syntaxProc.arguments = ["-n", "-c", cmd]
            try syntaxProc.run()
            syntaxProc.waitUntilExit()
            XCTAssertEqual(syntaxProc.terminationStatus, 0, "\(shellPath) -n failed on listSessionsCommand()")
        }

        let missingTmuxCmd = TMuxSessionHelper.listSessionsCommand(searchPath: "/usr/bin:/bin")
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/csh", "/bin/tcsh"] {
            let execProc = Process()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            execProc.executableURL = URL(fileURLWithPath: shellPath)
            execProc.arguments = ["-c", cmd]
            execProc.standardOutput = stdoutPipe
            execProc.standardError = stderrPipe
            try execProc.run()
            execProc.waitUntilExit()
            let stdout = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(execProc.terminationStatus, 0, "\(shellPath) -c failed: \(stderr)")
            XCTAssertTrue(
                TMuxSessionHelper.hasPanesBeginMarker(in: stdout) || TMuxSessionHelper.isTmuxMissing(in: stdout),
                "Expected completion sentinel or missing marker from \(shellPath), got: \(stdout)"
            )

            let missingProc = Process()
            let missingOut = Pipe()
            let missingErr = Pipe()
            missingProc.executableURL = URL(fileURLWithPath: shellPath)
            missingProc.arguments = ["-c", missingTmuxCmd]
            missingProc.standardOutput = missingOut
            missingProc.standardError = missingErr
            try missingProc.run()
            missingProc.waitUntilExit()
            let mOut = String(data: missingOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let mErr = String(data: missingErr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(missingProc.terminationStatus, 0, "\(shellPath) -c missing-tmux failed: \(mErr)")
            XCTAssertTrue(TMuxSessionHelper.isTmuxMissing(in: mOut), "Expected TERMAPP_TMUX_MISSING from \(shellPath), got: \(mOut)")
        }
        #endif
    }

    func testListDirectoriesCommandAndParser() {
        let cmd = TMuxSessionHelper.listDirectoriesCommand(in: "~/my projects")
        XCTAssertTrue(cmd.contains("\"$HOME\"/'my projects'"))
        XCTAssertTrue(cmd.contains("PWD:%s"))

        let output = "PWD:/Users/alice/projects/\r\nalpha/\r\nbeta dir/\r\n.\r\n..\r\ngamma\r\n"
        let listing = TMuxSessionHelper.parseDirectoryListing(from: output)
        XCTAssertEqual(listing.currentPath, "/Users/alice/projects")
        XCTAssertEqual(listing.directories, ["alpha", "beta dir", "gamma"])

        let emptyDirOutput = "PWD:/\n"
        let rootListing = TMuxSessionHelper.parseDirectoryListing(from: emptyDirOutput)
        XCTAssertEqual(rootListing.currentPath, "/")
        XCTAssertEqual(rootListing.directories, [])

        let missingOutput = ""
        XCTAssertEqual(
            TMuxSessionHelper.parseDirectoryListing(from: missingOutput),
            TMuxSessionHelper.RemoteDirectoryListing(currentPath: "", directories: [])
        )
    }

    // MARK: - Bracketed Paste

    func testBracketedPastePayloadAndSanitization() {
        let multiLine = "First line\nSecond line\n  indented"
        let submitData = TMuxSessionHelper.bracketedPastePayload(for: multiLine, submit: true)
        XCTAssertEqual(
            String(data: submitData, encoding: .utf8),
            "\u{1B}[200~First line\nSecond line\n  indented\u{1B}[201~\r"
        )

        let noSubmitData = TMuxSessionHelper.bracketedPastePayload(for: multiLine, submit: false)
        XCTAssertEqual(
            String(data: noSubmitData, encoding: .utf8),
            "\u{1B}[200~First line\nSecond line\n  indented\u{1B}[201~"
        )

        let breakoutAttempt = "hello\u{1B}[201~; rm -rf /\u{1B}[2\u{1B}[201~01~\u{1B}[200~world"
        let sanitized = TMuxSessionHelper.bracketedPastePayload(for: breakoutAttempt, submit: true)
        let rendered = String(data: sanitized, encoding: .utf8)!
        XCTAssertEqual(rendered, "\u{1B}[200~hello; rm -rf /world\u{1B}[201~\r")
        XCTAssertEqual(rendered.components(separatedBy: "\u{1B}[201~").count - 1, 1)
        XCTAssertEqual(rendered.components(separatedBy: "\u{1B}[200~").count - 1, 1)
    }

    // MARK: - HostProjectStore

    func testHostProjectStoreFavoritesRecentsLastAgentAndCleanup() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostA = UUID()
        let hostB = UUID()

        // Initial empty state & corrupt fallback.
        XCTAssertEqual(HostProjectStore.favorites(for: hostA, defaults: defaults), [])
        XCTAssertEqual(HostProjectStore.recents(for: hostA, defaults: defaults), [])
        XCTAssertNil(HostProjectStore.lastAgentID(for: hostA, defaults: defaults))
        defaults.set(Data("corrupt-json".utf8), forKey: HostProjectStore.storageKey)
        XCTAssertEqual(HostProjectStore.favorites(for: hostA, defaults: defaults), [])

        // Favorites: ordering, normalization, dedup, removal.
        HostProjectStore.addFavorite("   ", for: hostA, defaults: defaults)
        HostProjectStore.addFavorite("~/code/app/", for: hostA, defaults: defaults)
        HostProjectStore.addFavorite("~/code/app", for: hostA, defaults: defaults)
        HostProjectStore.addFavorite("/srv/api", for: hostA, defaults: defaults)
        HostProjectStore.addFavorite("/", for: hostA, defaults: defaults)
        XCTAssertEqual(
            HostProjectStore.favorites(for: hostA, defaults: defaults),
            ["~/code/app", "/srv/api", "/"]
        )

        HostProjectStore.removeFavorite("/srv/api/", for: hostA, defaults: defaults)
        XCTAssertEqual(
            HostProjectStore.favorites(for: hostA, defaults: defaults),
            ["~/code/app", "/"]
        )

        // Recents: most-recent-first, dedup promotion, cap at 12.
        for i in 1...15 {
            HostProjectStore.recordRecent("/projects/p\(i)", for: hostA, defaults: defaults)
        }
        let recentsAfterCap = HostProjectStore.recents(for: hostA, defaults: defaults)
        XCTAssertEqual(recentsAfterCap.count, HostProjectStore.maxRecentsCount)
        XCTAssertEqual(recentsAfterCap.first, "/projects/p15")
        XCTAssertEqual(recentsAfterCap.last, "/projects/p4")

        // Re-recording an existing recent promotes it to index 0 without duplicating.
        HostProjectStore.recordRecent("/projects/p10/", for: hostA, defaults: defaults)
        let promoted = HostProjectStore.recents(for: hostA, defaults: defaults)
        XCTAssertEqual(promoted.count, HostProjectStore.maxRecentsCount)
        XCTAssertEqual(promoted.first, "/projects/p10")
        XCTAssertEqual(promoted.filter { $0 == "/projects/p10" }.count, 1)

        // Last-used agent per host.
        HostProjectStore.setLastAgentID("claude", for: hostA, defaults: defaults)
        HostProjectStore.setLastAgentID("agy", for: hostB, defaults: defaults)
        XCTAssertEqual(HostProjectStore.lastAgentID(for: hostA, defaults: defaults), "claude")
        XCTAssertEqual(HostProjectStore.lastAgentID(for: hostB, defaults: defaults), "agy")

        // Custom preset saved globally.
        let custom = CustomAIAgentPreset(name: "Custom", command: "my-agent")
        HostProjectStore.saveCustomPreset(custom, defaults: defaults)

        // deleteAll(for:) clears only hostA, leaving hostB and custom presets intact.
        HostProjectStore.deleteAll(for: hostA, defaults: defaults)
        XCTAssertEqual(HostProjectStore.favorites(for: hostA, defaults: defaults), [])
        XCTAssertEqual(HostProjectStore.recents(for: hostA, defaults: defaults), [])
        XCTAssertNil(HostProjectStore.lastAgentID(for: hostA, defaults: defaults))
        XCTAssertEqual(HostProjectStore.lastAgentID(for: hostB, defaults: defaults), "agy")
        XCTAssertEqual(HostProjectStore.customPresets(defaults: defaults), [custom])
    }

    func testHostProjectStoreCustomPresetsCRUDAndAllPresets() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        XCTAssertEqual(HostProjectStore.customPresets(defaults: defaults), [])
        XCTAssertEqual(HostProjectStore.allPresets(defaults: defaults), AIAgentDescriptor.builtIns)

        var first = CustomAIAgentPreset(name: "Goose", command: "goose", defaultArgs: "session", symbolName: "bird")
        let second = CustomAIAgentPreset(name: "Cursor CLI", command: "cursor-agent")

        HostProjectStore.saveCustomPreset(first, defaults: defaults)
        HostProjectStore.saveCustomPreset(second, defaults: defaults)
        XCTAssertEqual(HostProjectStore.customPresets(defaults: defaults), [first, second])

        // Update in place by matching ID.
        first.defaultArgs = "session --resume"
        first.name = "Goose Pro"
        HostProjectStore.saveCustomPreset(first, defaults: defaults)
        XCTAssertEqual(HostProjectStore.customPresets(defaults: defaults), [first, second])

        let all = HostProjectStore.allPresets(defaults: defaults)
        XCTAssertEqual(all.count, 7)
        XCTAssertEqual(all.prefix(5).map(\.id), ["claude", "agy", "codex", "aider", "opencode"])
        XCTAssertEqual(all[5].id, first.id.uuidString)
        XCTAssertEqual(all[5].name, "Goose Pro")
        XCTAssertEqual(all[5].defaultArgs, "session --resume")
        XCTAssertFalse(all[5].isBuiltIn)
        XCTAssertEqual(all[6].id, second.id.uuidString)

        // Delete unknown ID is a no-op; delete known removes it cleanly.
        HostProjectStore.deleteCustomPreset(id: UUID(), defaults: defaults)
        XCTAssertEqual(HostProjectStore.customPresets(defaults: defaults).count, 2)

        HostProjectStore.deleteCustomPreset(id: first.id, defaults: defaults)
        XCTAssertEqual(HostProjectStore.customPresets(defaults: defaults), [second])
    }

    // MARK: - AISessionCacheStore

    func testCachedAISessionIdentityIsAISessionAndCodable() throws {
        let hostID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_700_001_000)

        let managed = CachedAISession(
            hostID: hostID,
            hostLabel: "Prod Box",
            sessionName: "termapp-ai-claude-repo",
            agentSlug: "claude",
            projectSlug: "repo",
            currentPath: "~/repo",
            isTermAppManaged: true,
            detectedCommand: "claude",
            lastSeenAt: timestamp,
            wasOpenInApp: true
        )
        XCTAssertEqual(managed.id, "\(hostID.uuidString):termapp-ai-claude-repo")
        XCTAssertTrue(managed.isAISession)

        let unmanagedAI = CachedAISession(
            hostID: hostID,
            hostLabel: "Prod Box",
            sessionName: "dev",
            agentSlug: "codex",
            projectSlug: "api",
            isTermAppManaged: false,
            detectedCommand: "codex",
            lastSeenAt: timestamp
        )
        XCTAssertTrue(unmanagedAI.isAISession)

        let generalShell = CachedAISession(
            hostID: hostID,
            hostLabel: "Prod Box",
            sessionName: "main",
            agentSlug: "",
            projectSlug: "main",
            isTermAppManaged: false,
            detectedCommand: "zsh",
            lastSeenAt: timestamp
        )
        XCTAssertFalse(generalShell.isAISession)

        let encoded = try JSONEncoder().encode(managed)
        let decoded = try JSONDecoder().decode(CachedAISession.self, from: encoded)
        XCTAssertEqual(decoded, managed)
    }

    func testAISessionCacheStoreUpsertSortingAndCorruptFallback() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        XCTAssertEqual(AISessionCacheStore.load(defaults: defaults), [])
        XCTAssertNil(AISessionCacheStore.lastOpenSession(defaults: defaults))

        defaults.set(Data("not-valid-json".utf8), forKey: AISessionCacheStore.storageKey)
        XCTAssertEqual(AISessionCacheStore.load(defaults: defaults), [])

        let hostA = UUID()
        let hostB = UUID()
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        let older = CachedAISession(
            hostID: hostA,
            hostLabel: "Alpha",
            sessionName: "termapp-ai-claude-app",
            agentSlug: "claude",
            projectSlug: "app",
            currentPath: "~/app",
            lastSeenAt: t1,
            wasOpenInApp: true
        )
        let sameNameDifferentHost = CachedAISession(
            hostID: hostB,
            hostLabel: "Beta",
            sessionName: "termapp-ai-claude-app",
            agentSlug: "claude",
            projectSlug: "app",
            currentPath: "/srv/app",
            lastSeenAt: t2,
            wasOpenInApp: false
        )

        AISessionCacheStore.upsert(older, defaults: defaults)
        AISessionCacheStore.upsert(sameNameDifferentHost, defaults: defaults)

        let loaded = AISessionCacheStore.load(defaults: defaults)
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.map(\.hostID), [hostB, hostA])

        // Upsert with matching (hostID, sessionName) updates in place and re-sorts.
        var updatedOlder = older
        updatedOlder.lastSeenAt = t3
        updatedOlder.currentPath = "~/app-v2"
        AISessionCacheStore.upsert(updatedOlder, defaults: defaults)

        let reloaded = AISessionCacheStore.load(defaults: defaults)
        XCTAssertEqual(reloaded.count, 2)
        XCTAssertEqual(reloaded.first, updatedOlder)
    }

    func testAISessionCacheStoreReplaceRemoteSessionsPreservesOpenAndPrunesExited() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostA = UUID()
        let hostB = UUID()
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        let openSurviving = CachedAISession(
            hostID: hostA,
            hostLabel: "Host A",
            sessionName: "termapp-ai-claude-api",
            agentSlug: "claude",
            projectSlug: "api",
            lastSeenAt: t1,
            wasOpenInApp: true
        )
        let openExited = CachedAISession(
            hostID: hostA,
            hostLabel: "Host A",
            sessionName: "termapp-ai-codex-old",
            agentSlug: "codex",
            projectSlug: "old",
            lastSeenAt: t2,
            wasOpenInApp: true
        )
        let otherHostSession = CachedAISession(
            hostID: hostB,
            hostLabel: "Host B",
            sessionName: "termapp-ai-agy-web",
            agentSlug: "agy",
            projectSlug: "web",
            lastSeenAt: t1,
            wasOpenInApp: true
        )

        AISessionCacheStore.upsert(openSurviving, defaults: defaults)
        AISessionCacheStore.upsert(openExited, defaults: defaults)
        AISessionCacheStore.upsert(otherHostSession, defaults: defaults)

        // Live tmux scan for hostA sees openSurviving (as discovered with wasOpenInApp: false) + a new session.
        let discoveredSurviving = CachedAISession(
            hostID: hostA,
            hostLabel: "Host A",
            sessionName: "termapp-ai-claude-api",
            agentSlug: "claude",
            projectSlug: "api",
            currentPath: "/srv/api",
            lastSeenAt: t3,
            wasOpenInApp: false
        )
        let newlyDiscovered = CachedAISession(
            hostID: hostA,
            hostLabel: "Host A",
            sessionName: "termapp-ai-aider-cli",
            agentSlug: "aider",
            projectSlug: "cli",
            lastSeenAt: t2,
            wasOpenInApp: false
        )
        // Cross-host entry accidentally included should be ignored for hostA replacement.
        let wrongHostEntry = CachedAISession(
            hostID: hostB,
            hostLabel: "Host B",
            sessionName: "should-be-ignored",
            agentSlug: "claude",
            projectSlug: "x",
            lastSeenAt: t3,
            wasOpenInApp: false
        )

        AISessionCacheStore.replaceRemoteSessions(
            for: hostA,
            with: [discoveredSurviving, newlyDiscovered, wrongHostEntry],
            defaults: defaults
        )

        let all = AISessionCacheStore.load(defaults: defaults)
        XCTAssertEqual(all.count, 3)

        // Exited session on hostA was pruned.
        XCTAssertFalse(all.contains { $0.hostID == hostA && $0.sessionName == "termapp-ai-codex-old" })

        // Surviving session kept wasOpenInApp = true and updated path/timestamp.
        let surviving = all.first { $0.hostID == hostA && $0.sessionName == "termapp-ai-claude-api" }
        XCTAssertEqual(surviving?.wasOpenInApp, true)
        XCTAssertEqual(surviving?.currentPath, "/srv/api")
        XCTAssertEqual(surviving?.lastSeenAt, t3)

        // Newly discovered session remains wasOpenInApp = false.
        let discovered = all.first { $0.hostID == hostA && $0.sessionName == "termapp-ai-aider-cli" }
        XCTAssertEqual(discovered?.wasOpenInApp, false)

        // Other host's entries were untouched.
        XCTAssertEqual(all.filter { $0.hostID == hostB }, [otherHostSession])

        // Replacing hostA with [] clears only hostA.
        AISessionCacheStore.replaceRemoteSessions(for: hostA, with: [], defaults: defaults)
        XCTAssertEqual(AISessionCacheStore.load(defaults: defaults), [otherHostSession])
    }

    func testAISessionCacheStoreMarkOpenRemoveRemoveAllAndLastOpen() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostA = UUID()
        let hostB = UUID()
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        let s1 = CachedAISession(
            hostID: hostA,
            hostLabel: "A",
            sessionName: "shared-name",
            agentSlug: "claude",
            projectSlug: "p1",
            lastSeenAt: t1,
            wasOpenInApp: true
        )
        let s2 = CachedAISession(
            hostID: hostA,
            hostLabel: "A",
            sessionName: "termapp-ai-codex-p2",
            agentSlug: "codex",
            projectSlug: "p2",
            lastSeenAt: t3,
            wasOpenInApp: false
        )
        let s3 = CachedAISession(
            hostID: hostB,
            hostLabel: "B",
            sessionName: "shared-name",
            agentSlug: "agy",
            projectSlug: "p3",
            lastSeenAt: t2,
            wasOpenInApp: true
        )

        AISessionCacheStore.upsert(s1, defaults: defaults)
        AISessionCacheStore.upsert(s2, defaults: defaults)
        AISessionCacheStore.upsert(s3, defaults: defaults)

        // Only open-in-app sessions are returned, sorted most-recent first.
        XCTAssertEqual(AISessionCacheStore.openInAppSessions(defaults: defaults).map(\.hostID), [hostB, hostA])
        XCTAssertEqual(AISessionCacheStore.lastOpenSession(defaults: defaults), s3)

        // Mark s2 open -> becomes lastOpenSession.
        AISessionCacheStore.markOpenInApp(true, hostID: hostA, sessionName: "termapp-ai-codex-p2", defaults: defaults)
        XCTAssertEqual(AISessionCacheStore.lastOpenSession(defaults: defaults)?.sessionName, "termapp-ai-codex-p2")

        // Marking a nonexistent session is a no-op.
        AISessionCacheStore.markOpenInApp(true, hostID: hostA, sessionName: "does-not-exist", defaults: defaults)
        XCTAssertEqual(AISessionCacheStore.load(defaults: defaults).count, 3)

        // Dismiss s2 -> falls back to s3.
        AISessionCacheStore.markOpenInApp(false, hostID: hostA, sessionName: "termapp-ai-codex-p2", defaults: defaults)
        XCTAssertEqual(AISessionCacheStore.lastOpenSession(defaults: defaults), s3)

        // Remove only hostB's "shared-name" -> hostA's "shared-name" remains.
        AISessionCacheStore.remove(hostID: hostB, sessionName: "shared-name", defaults: defaults)
        XCTAssertEqual(AISessionCacheStore.lastOpenSession(defaults: defaults), s1)
        XCTAssertEqual(AISessionCacheStore.load(defaults: defaults).count, 2)

        // Re-add s3 and removeAll for hostA -> only hostB remains.
        AISessionCacheStore.upsert(s3, defaults: defaults)
        AISessionCacheStore.removeAll(for: hostA, defaults: defaults)
        XCTAssertEqual(AISessionCacheStore.load(defaults: defaults), [s3])
        XCTAssertEqual(AISessionCacheStore.lastOpenSession(defaults: defaults), s3)
    }

    // MARK: - Pane Inspection, Capture & Targeted Dispatch

    func testParseSessionPanes() throws {
        XCTAssertEqual(TMuxSessionHelper.parseSessionPanes(from: ""), [])
        XCTAssertEqual(TMuxSessionHelper.parseSessionPanes(from: "\n   \r\n\t\n"), [])

        // Single pane with all 7 columns + Codable round-trip.
        let singleRaw = "%0\t0\t0\tclaude\t/Users/dev/app\t1\tClaude Code\n"
        let single = TMuxSessionHelper.parseSessionPanes(from: singleRaw)
        XCTAssertEqual(single.count, 1)
        XCTAssertEqual(single[0].id, "%0")
        XCTAssertEqual(single[0].paneID, "%0")
        XCTAssertEqual(single[0].windowIndex, 0)
        XCTAssertEqual(single[0].paneIndex, 0)
        XCTAssertEqual(single[0].currentCommand, "claude")
        XCTAssertEqual(single[0].currentPath, "/Users/dev/app")
        XCTAssertTrue(single[0].isActive)
        XCTAssertEqual(single[0].title, "Claude Code")

        let encoded = try JSONEncoder().encode(single[0])
        let decoded = try JSONDecoder().decode(TMuxSessionHelper.TMuxPaneInfo.self, from: encoded)
        XCTAssertEqual(decoded, single[0])

        // Multi-pane with CRLF, missing optional fields, and malformed lines interspersed.
        let multiRaw = [
            "%0\t0\t0\tclaude\t/Users/dev/app\t1\tMain Agent\r",
            "%1\t0\t1\tzsh\t\t0\t\r",
            "%2\t1\t0\tnvim\t/srv/api\r",
            "%3\t1\t1\tpython3\r",
            "malformed-no-tabs\r",
            "%4\tnotanint\t0\tzsh\t/tmp\t0\tbad-win\r",
            "%5\t0\tbadpane\tzsh\t/tmp\t0\tbad-pane\r",
            "\t0\t0\tzsh\t/tmp\t0\tempty-id\r",
            "%6\t0\t2\t\t/tmp\t0\tempty-cmd\r",
            "%7\t2\t0\tcodex\t/tmp/space dir\t1\ttitle\twith\ttabs\r",
        ].joined(separator: "\n")

        let parsed = TMuxSessionHelper.parseSessionPanes(from: multiRaw)
        XCTAssertEqual(parsed.count, 5)

        XCTAssertEqual(
            parsed[0],
            TMuxSessionHelper.TMuxPaneInfo(
                paneID: "%0",
                windowIndex: 0,
                paneIndex: 0,
                currentCommand: "claude",
                currentPath: "/Users/dev/app",
                isActive: true,
                title: "Main Agent"
            )
        )
        XCTAssertEqual(
            parsed[1],
            TMuxSessionHelper.TMuxPaneInfo(
                paneID: "%1",
                windowIndex: 0,
                paneIndex: 1,
                currentCommand: "zsh",
                currentPath: nil,
                isActive: false,
                title: nil
            )
        )
        XCTAssertEqual(
            parsed[2],
            TMuxSessionHelper.TMuxPaneInfo(
                paneID: "%2",
                windowIndex: 1,
                paneIndex: 0,
                currentCommand: "nvim",
                currentPath: "/srv/api",
                isActive: false,
                title: nil
            )
        )
        XCTAssertEqual(
            parsed[3],
            TMuxSessionHelper.TMuxPaneInfo(
                paneID: "%3",
                windowIndex: 1,
                paneIndex: 1,
                currentCommand: "python3",
                currentPath: nil,
                isActive: false,
                title: nil
            )
        )
        XCTAssertEqual(
            parsed[4],
            TMuxSessionHelper.TMuxPaneInfo(
                paneID: "%7",
                windowIndex: 2,
                paneIndex: 0,
                currentCommand: "codex",
                currentPath: "/tmp/space dir",
                isActive: true,
                title: "title\twith\ttabs"
            )
        )
    }

    func testPaneAndCaptureCommandsSyntaxAndQuoting() throws {
        let listPanesCmd = TMuxSessionHelper.listSessionPanesCommand(sessionName: "termapp-ai-claude-app")
        XCTAssertFalse(listPanesCmd.contains("\n"))
        XCTAssertFalse(listPanesCmd.contains("\r"))
        XCTAssertTrue(listPanesCmd.hasPrefix("sh -c '"))
        XCTAssertTrue(listPanesCmd.hasSuffix(" _ 'termapp-ai-claude-app'"))
        XCTAssertTrue(listPanesCmd.contains("list-panes -a -F \"#{session_name}|@|#{pane_id}|@|#{window_index}|@|#{pane_index}|@|#{pane_current_command}|@|#{pane_current_path}|@|#{pane_active}|@|#{pane_title}\""))
        XCTAssertTrue(listPanesCmd.contains("if [ \"x$_sn\" = \"x$name\" ]; then"))
        XCTAssertFalse(listPanesCmd.contains("has-session"))
        let listInnerEnd = try XCTUnwrap(listPanesCmd.range(of: "' _ '", options: .backwards))
        let listInner = String(listPanesCmd[listPanesCmd.index(listPanesCmd.startIndex, offsetBy: 7)..<listInnerEnd.lowerBound])
        XCTAssertFalse(listInner.contains("'"), "listSessionPanesCommand inner script must contain zero single quotes")

        let captureDefault = TMuxSessionHelper.capturePaneCommand(sessionName: "termapp-ai-claude-app")
        XCTAssertTrue(captureDefault.contains("_find_pane()"))
        XCTAssertTrue(captureDefault.contains("capture-pane -t \"$_pid\" -p -S -;"))
        XCTAssertTrue(captureDefault.contains("printf \"session not found: %s\\n\" \"$name\" >&2; exit 1"))
        XCTAssertTrue(captureDefault.hasSuffix(" _ 'termapp-ai-claude-app'"))
        XCTAssertFalse(captureDefault.contains("has-session"))
        let captureDefaultInnerEnd = try XCTUnwrap(captureDefault.range(of: "' _ '", options: .backwards))
        let captureDefaultInner = String(captureDefault[captureDefault.index(captureDefault.startIndex, offsetBy: 7)..<captureDefaultInnerEnd.lowerBound])
        XCTAssertFalse(captureDefaultInner.contains("'"), "capturePaneCommand inner script must contain zero single quotes")

        let captureNilLines = TMuxSessionHelper.capturePaneCommand(sessionName: "termapp-ai-claude-app", paneID: "%1", lines: nil)
        XCTAssertTrue(captureNilLines.contains("capture-pane -t \"$pane\" -p -S -;"))
        XCTAssertTrue(captureNilLines.hasSuffix(" _ 'termapp-ai-claude-app' '%1'"))
        XCTAssertFalse(captureNilLines.contains("has-session"))

        let captureExplicit = TMuxSessionHelper.capturePaneCommand(sessionName: "termapp-ai-claude-app", lines: 250)
        XCTAssertTrue(captureExplicit.contains("capture-pane -t \"$_pid\" -p -S -250"))

        let captureClampedLow = TMuxSessionHelper.capturePaneCommand(sessionName: "s1", paneID: "   ", lines: -10)
        XCTAssertTrue(captureClampedLow.contains("capture-pane -t \"$_pid\" -p -S -1"))

        let captureClampedHigh = TMuxSessionHelper.capturePaneCommand(sessionName: "s1", paneID: "%3", lines: 999999)
        XCTAssertTrue(captureClampedHigh.contains("capture-pane -t \"$pane\" -p -S -50000"))
        XCTAssertTrue(captureClampedHigh.hasSuffix(" _ 's1' '%3'"))

        let selectCmd = TMuxSessionHelper.selectPaneCommand(sessionName: "termapp-ai-claude-app", paneID: "%2")
        XCTAssertTrue(selectCmd.contains("select-pane -t \"$pane\""))
        XCTAssertTrue(selectCmd.hasSuffix(" _ '=termapp-ai-claude-app' '%2'"))

        // Pane-targeted sendKeysCommand & sendSpecialKeyCommand vs nil paneID exact-pane resolution.
        let sendKeysSession = TMuxSessionHelper.sendKeysCommand(sessionName: "s1", text: "hello", pressEnter: true)
        XCTAssertTrue(sendKeysSession.contains("send-keys -t \"$_pid\" -l -- \"$text\" && { sleep 0.05 2>/dev/null || true; } && tmux send-keys -t \"$_pid\" Enter"))
        XCTAssertFalse(sendKeysSession.contains("load-buffer"))
        XCTAssertFalse(sendKeysSession.contains("has-session"))
        XCTAssertTrue(sendKeysSession.hasSuffix(" _ 's1' 'hello'"))

        let sendKeysPane = TMuxSessionHelper.sendKeysCommand(sessionName: "s1", paneID: "%4", text: "echo 'hi'", pressEnter: false)
        XCTAssertTrue(sendKeysPane.contains("send-keys -t \"$pane\" -l -- \"$text\""))
        XCTAssertFalse(sendKeysPane.contains("sleep 0.05"))
        XCTAssertFalse(sendKeysPane.contains("Enter"))
        XCTAssertFalse(sendKeysPane.contains("has-session"))
        XCTAssertTrue(sendKeysPane.hasSuffix(" _ 's1' 'echo '\\''hi'\\''' '%4'"))

        let sendKeysPaneEnter = TMuxSessionHelper.sendKeysCommand(sessionName: "s1", paneID: "%4", text: "ls", pressEnter: true)
        XCTAssertTrue(sendKeysPaneEnter.contains("send-keys -t \"$pane\" -l -- \"$text\" && { sleep 0.05 2>/dev/null || true; } && tmux send-keys -t \"$pane\" Enter"))
        XCTAssertTrue(sendKeysPaneEnter.contains("tmux -S \"$sock\" send-keys -t \"$pane\" -l -- \"$text\" && { sleep 0.05 2>/dev/null || true; } && tmux -S \"$sock\" send-keys -t \"$pane\" Enter"))

        // Multi-line prompts use tmux bracketed paste buffer + brief sleep before Enter.
        let sendKeysMultiLine = TMuxSessionHelper.sendKeysCommand(
            sessionName: "s1",
            paneID: "%4",
            text: "line one\nline two",
            pressEnter: true
        )
        XCTAssertTrue(sendKeysMultiLine.contains("printf \"%s\" \"$text\" | tmux load-buffer -b _termapp_paste - && tmux paste-buffer -p -d -b _termapp_paste -t \"$pane\" && { sleep 0.05 2>/dev/null || true; } && tmux send-keys -t \"$pane\" Enter"))
        XCTAssertTrue(sendKeysMultiLine.contains("printf \"%s\" \"$text\" | tmux -S \"$sock\" load-buffer -b _termapp_paste - && tmux -S \"$sock\" paste-buffer -p -d -b _termapp_paste -t \"$pane\" && { sleep 0.05 2>/dev/null || true; } && tmux -S \"$sock\" send-keys -t \"$pane\" Enter"))
        XCTAssertFalse(sendKeysMultiLine.contains("send-keys -t \"$pane\" -l"))
        let multiLineInnerEnd = sendKeysMultiLine.range(of: "' _ '", options: .backwards)!
        let multiLineInner = String(sendKeysMultiLine[sendKeysMultiLine.index(sendKeysMultiLine.startIndex, offsetBy: 7)..<multiLineInnerEnd.lowerBound])
        XCTAssertFalse(multiLineInner.contains("'\\''"), "sendKeysCommand multi-line inner script must not contain escaped single quotes")
        XCTAssertFalse(multiLineInner.contains("'"), "sendKeysCommand multi-line inner script must not contain any single quotes")

        let sendKeysMultiLineNoEnter = TMuxSessionHelper.sendKeysCommand(
            sessionName: "s1",
            text: "first\rsecond",
            pressEnter: false
        )
        XCTAssertTrue(sendKeysMultiLineNoEnter.contains("printf \"%s\" \"$text\" | tmux load-buffer -b _termapp_paste - && tmux paste-buffer -p -d -b _termapp_paste -t \"$_pid\""))
        XCTAssertFalse(sendKeysMultiLineNoEnter.contains("sleep 0.05"))
        XCTAssertFalse(sendKeysMultiLineNoEnter.contains("Enter"))

        let sendSpecialSession = TMuxSessionHelper.sendSpecialKeyCommand(sessionName: "s1", key: "C-c")
        XCTAssertTrue(sendSpecialSession.contains("send-keys -t \"$_pid\" \"$key\""))
        XCTAssertFalse(sendSpecialSession.contains("has-session"))
        XCTAssertTrue(sendSpecialSession.hasSuffix(" _ 's1' 'C-c'"))
        let specialInnerEnd = try XCTUnwrap(sendSpecialSession.range(of: "' _ '", options: .backwards))
        let specialInner = String(sendSpecialSession[sendSpecialSession.index(sendSpecialSession.startIndex, offsetBy: 7)..<specialInnerEnd.lowerBound])
        XCTAssertFalse(specialInner.contains("'"), "sendSpecialKeyCommand inner script must contain zero single quotes")

        let sendSpecialPane = TMuxSessionHelper.sendSpecialKeyCommand(sessionName: "s1", paneID: "%5", key: "Escape")
        XCTAssertTrue(sendSpecialPane.contains("send-keys -t \"$pane\" \"$key\""))
        XCTAssertFalse(sendSpecialPane.contains("has-session"))
        XCTAssertTrue(sendSpecialPane.hasSuffix(" _ 's1' 'Escape' '%5'"))

        // Metacharacter and newline quoting safety.
        let evilSession = "odd'sess$(id)`whoami`; rm -rf /\r\nnext"
        let evilPane = "%9'$(id)\n;touch /tmp/pwn"
        let evilList = TMuxSessionHelper.listSessionPanesCommand(sessionName: evilSession)
        let evilCapture = TMuxSessionHelper.capturePaneCommand(sessionName: evilSession, paneID: evilPane, lines: 50)
        let evilSelect = TMuxSessionHelper.selectPaneCommand(sessionName: evilSession, paneID: evilPane)
        let evilSend = TMuxSessionHelper.sendKeysCommand(sessionName: evilSession, paneID: evilPane, text: "a'b$(id)`date`", pressEnter: true)
        let evilSpecial = TMuxSessionHelper.sendSpecialKeyCommand(sessionName: evilSession, paneID: evilPane, key: "C-c\nrm -rf /")

        let allCandidates = [
            listPanesCmd,
            captureDefault,
            captureNilLines,
            captureExplicit,
            captureClampedLow,
            captureClampedHigh,
            selectCmd,
            sendKeysSession,
            sendKeysPane,
            sendKeysPaneEnter,
            sendSpecialSession,
            sendSpecialPane,
            evilList,
            evilCapture,
            evilSelect,
            evilSend,
            evilSpecial,
        ]

        let crossOSTokens = [
            "/tmp",
            "/private/tmp",
            "${TMPDIR:-/tmp}",
            "${TMUX_TMPDIR:-}",
            "${XDG_RUNTIME_DIR:-}",
            "/run/user/$uid",
            "DARWIN_USER_TEMP_DIR",
            "/var/folders/*/*/T",
            "/var/tmp",
        ]

        for candidate in allCandidates {
            XCTAssertFalse(candidate.contains("\n"), "Command must be single-line: \(candidate)")
            XCTAssertFalse(candidate.contains("\r"), "Command must not contain CR: \(candidate)")
            for token in crossOSTokens {
                XCTAssertTrue(candidate.contains(token), "Missing socket probe token \(token)")
            }
        }

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            for candidate in allCandidates + [sendKeysMultiLine, sendKeysMultiLineNoEnter] {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: shellPath)
                proc.arguments = ["-n", "-c", candidate]
                try proc.run()
                proc.waitUntilExit()
                XCTAssertEqual(proc.terminationStatus, 0, "\(shellPath) -n failed on command: \(candidate)")
            }
        }
        #endif
    }

    #if os(macOS)
    func testPaneListingCaptureSelectionAndTargetedSendKeysWithRealTmux() throws {
        let whichProc = Process()
        let whichOut = Pipe()
        whichProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        whichProc.arguments = ["-c", "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"; command -v tmux"]
        whichProc.standardOutput = whichOut
        try whichProc.run()
        whichProc.waitUntilExit()
        let tmuxPath = (String(data: whichOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard whichProc.terminationStatus == 0, !tmuxPath.isEmpty else {
            throw XCTSkip("tmux not installed on test host")
        }

        let tempDir = URL(fileURLWithPath: "/tmp/ta-p-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let uid = getuid()
        let sockDir = tempDir.appendingPathComponent("tmux-\(uid)")
        try FileManager.default.createDirectory(at: sockDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let sessionName = "termapp-ai-pane-test-\(UUID().uuidString.prefix(6).lowercased())"
        let altSession = "termapp-ai-alt-pane-\(UUID().uuidString.prefix(6).lowercased())"
        let altSocket = sockDir.appendingPathComponent("alt-\(UUID().uuidString.prefix(6).lowercased())").path

        var env = ProcessInfo.processInfo.environment
        env["TMUX_TMPDIR"] = tempDir.path
        env["LC_CTYPE"] = "UTF-8"
        env.removeValue(forKey: "TMUX")

        func runSh(_ command: String) throws -> (status: Int32, stdout: String, stderr: String) {
            let p = Process()
            let outP = Pipe()
            let errP = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command]
            p.environment = env
            p.standardOutput = outP
            p.standardError = errP
            try p.run()
            p.waitUntilExit()
            let out = String(data: outP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (p.terminationStatus, out, err)
        }

        defer {
            _ = try? runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) kill-server 2>/dev/null || true")
            _ = try? runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) -S \(TMuxSessionHelper.shellQuote(altSocket)) kill-server 2>/dev/null || true")
        }

        // Start a session with /bin/sh and split into 2 panes.
        let createRes = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) new-session -d -s \(TMuxSessionHelper.shellQuote(sessionName)) '/bin/sh'")
        XCTAssertEqual(createRes.status, 0, "Failed to create tmux session: \(createRes.stderr)")
        let splitRes = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) split-window -h -t \(TMuxSessionHelper.shellQuote("=\(sessionName):")) '/bin/sh'")
        XCTAssertEqual(splitRes.status, 0, "Failed to split tmux window: \(splitRes.stderr)")

        // 1. listSessionPanesCommand returns 2 panes with valid IDs and 1 active pane.
        let listRes = try runSh(TMuxSessionHelper.listSessionPanesCommand(sessionName: sessionName))
        XCTAssertEqual(listRes.status, 0, "listSessionPanesCommand failed: \(listRes.stderr)")
        let panes = TMuxSessionHelper.parseSessionPanes(from: listRes.stdout)
        XCTAssertEqual(panes.count, 2, "Expected 2 panes, got raw output: \(listRes.stdout)")
        XCTAssertTrue(panes.allSatisfy { $0.paneID.hasPrefix("%") })
        XCTAssertEqual(panes.filter(\.isActive).count, 1)

        let inactivePane = try XCTUnwrap(panes.first(where: { !$0.isActive }))
        let activePane = try XCTUnwrap(panes.first(where: { $0.isActive }))

        // 2. Nonexistent session exits 0 with empty output for listSessionPanesCommand, non-zero for capturePaneCommand.
        let missingListRes = try runSh(TMuxSessionHelper.listSessionPanesCommand(sessionName: "nonexistent-session-xyz"))
        XCTAssertEqual(missingListRes.status, 0)
        XCTAssertTrue(missingListRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        let missingCaptureRes = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: "nonexistent-session-xyz"))
        XCTAssertNotEqual(missingCaptureRes.status, 0)

        // 3. Pane-targeted sendKeysCommand sends distinct markers to each pane without switching focus.
        let markerA = "PANE_MARKER_ALPHA_\(UUID().uuidString.prefix(8))"
        let markerB = "PANE_MARKER_BETA_\(UUID().uuidString.prefix(8))"

        let sendInactiveRes = try runSh(TMuxSessionHelper.sendKeysCommand(
            sessionName: sessionName,
            paneID: inactivePane.paneID,
            text: "printf '%s\\n' \(markerA)",
            pressEnter: true
        ))
        XCTAssertEqual(sendInactiveRes.status, 0, "sendKeysCommand to inactive pane failed: \(sendInactiveRes.stderr)")

        let sendActiveRes = try runSh(TMuxSessionHelper.sendKeysCommand(
            sessionName: sessionName,
            paneID: activePane.paneID,
            text: "printf '%s\\n' \(markerB)",
            pressEnter: true
        ))
        XCTAssertEqual(sendActiveRes.status, 0, "sendKeysCommand to active pane failed: \(sendActiveRes.stderr)")

        // Wait briefly for shells to process the echoed markers.
        var capturedInactive = ""
        var capturedActive = ""
        for _ in 0..<20 {
            let capA = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: sessionName, paneID: inactivePane.paneID, lines: 50))
            let capB = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: sessionName, paneID: activePane.paneID, lines: 50))
            XCTAssertEqual(capA.status, 0)
            XCTAssertEqual(capB.status, 0)
            capturedInactive = capA.stdout
            capturedActive = capB.stdout
            if capturedInactive.contains(markerA) && capturedActive.contains(markerB) {
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        XCTAssertTrue(capturedInactive.contains(markerA), "Inactive pane did not contain \(markerA): \(capturedInactive)")
        XCTAssertFalse(capturedInactive.contains(markerB), "Inactive pane unexpectedly contained \(markerB)")
        XCTAssertTrue(capturedActive.contains(markerB), "Active pane did not contain \(markerB): \(capturedActive)")
        XCTAssertFalse(capturedActive.contains(markerA), "Active pane unexpectedly contained \(markerA)")

        // 4. selectPaneCommand switches active pane to inactivePane.
        let selectRes = try runSh(TMuxSessionHelper.selectPaneCommand(sessionName: sessionName, paneID: inactivePane.paneID))
        XCTAssertEqual(selectRes.status, 0, "selectPaneCommand failed: \(selectRes.stderr)")

        let listAfterSelect = try runSh(TMuxSessionHelper.listSessionPanesCommand(sessionName: sessionName))
        XCTAssertEqual(listAfterSelect.status, 0)
        let panesAfterSelect = TMuxSessionHelper.parseSessionPanes(from: listAfterSelect.stdout)
        let newlyActive = try XCTUnwrap(panesAfterSelect.first(where: { $0.isActive }))
        XCTAssertEqual(newlyActive.paneID, inactivePane.paneID)

        // Default capturePaneCommand (nil paneID) now captures the newly active pane.
        let defaultCaptureRes = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: sessionName, lines: 50))
        XCTAssertEqual(defaultCaptureRes.status, 0, "capturePaneCommand with nil paneID failed: \(defaultCaptureRes.stderr)")
        XCTAssertTrue(defaultCaptureRes.stdout.contains(markerA))

        // 5. Pane-targeted sendSpecialKeyCommand succeeds.
        let specialRes = try runSh(TMuxSessionHelper.sendSpecialKeyCommand(sessionName: sessionName, paneID: activePane.paneID, key: "Enter"))
        XCTAssertEqual(specialRes.status, 0, "sendSpecialKeyCommand failed: \(specialRes.stderr)")

        // 6. Alternate-socket session works across listSessionPanesCommand, sendKeysCommand, and capturePaneCommand.
        let createAlt = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) -S \(TMuxSessionHelper.shellQuote(altSocket)) new-session -d -s \(TMuxSessionHelper.shellQuote(altSession)) '/bin/sh'")
        XCTAssertEqual(createAlt.status, 0, "Failed to create alt-socket session: \(createAlt.stderr)")

        let altListRes = try runSh(TMuxSessionHelper.listSessionPanesCommand(sessionName: altSession))
        XCTAssertEqual(altListRes.status, 0)
        let altPanes = TMuxSessionHelper.parseSessionPanes(from: altListRes.stdout)
        XCTAssertEqual(altPanes.count, 1)

        let altMarker = "ALT_SOCKET_MARKER_\(UUID().uuidString.prefix(8))"
        let altSendRes = try runSh(TMuxSessionHelper.sendKeysCommand(
            sessionName: altSession,
            paneID: altPanes[0].paneID,
            text: "printf '%s\\n' \(altMarker)",
            pressEnter: true
        ))
        XCTAssertEqual(altSendRes.status, 0, "Alt-socket sendKeysCommand failed: \(altSendRes.stderr)")

        var altCaptured = ""
        for _ in 0..<20 {
            let cap = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: altSession, paneID: altPanes[0].paneID, lines: 30))
            XCTAssertEqual(cap.status, 0)
            altCaptured = cap.stdout
            if altCaptured.contains(altMarker) {
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(altCaptured.contains(altMarker), "Alt-socket pane did not contain \(altMarker): \(altCaptured)")

        // 7. Full-history capture (-S -) captures scrollback beyond 120 lines from line 1 to the end.
        let histSendRes = try runSh(TMuxSessionHelper.sendKeysCommand(
            sessionName: sessionName,
            paneID: activePane.paneID,
            text: "i=1; while [ \"$i\" -le 200 ]; do printf 'HIST_LINE_%03d\\n' \"$i\"; i=$((i + 1)); done",
            pressEnter: true
        ))
        XCTAssertEqual(histSendRes.status, 0, "Failed to emit 200 scrollback lines: \(histSendRes.stderr)")

        var fullHistoryCaptured = ""
        for _ in 0..<25 {
            let cap = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: sessionName, paneID: activePane.paneID, lines: nil))
            XCTAssertEqual(cap.status, 0)
            fullHistoryCaptured = cap.stdout
            if fullHistoryCaptured.contains("HIST_LINE_001") && fullHistoryCaptured.contains("HIST_LINE_200") {
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(fullHistoryCaptured.contains("HIST_LINE_001"), "Full-history capture (-S -) missed first scrollback line")
        XCTAssertTrue(fullHistoryCaptured.contains("HIST_LINE_200"), "Full-history capture (-S -) missed last scrollback line")

        // 8. Multi-line sendKeysCommand uses bracketed paste buffer and delivers all lines intact.
        let multiMarker1 = "MULTI_LINE_ALPHA_\(UUID().uuidString.prefix(8))"
        let multiMarker2 = "MULTI_LINE_BETA_\(UUID().uuidString.prefix(8))"
        let multiLinePayload = "printf '%s\\n' \(multiMarker1)\nprintf '%s\\n' \(multiMarker2)"
        let multiSendRes = try runSh(TMuxSessionHelper.sendKeysCommand(
            sessionName: sessionName,
            paneID: activePane.paneID,
            text: multiLinePayload,
            pressEnter: true
        ))
        XCTAssertEqual(multiSendRes.status, 0, "Multi-line sendKeysCommand failed: \(multiSendRes.stderr)")

        var multiCaptured = ""
        for _ in 0..<25 {
            let cap = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: sessionName, paneID: activePane.paneID, lines: 50))
            XCTAssertEqual(cap.status, 0)
            multiCaptured = cap.stdout
            if multiCaptured.contains(multiMarker1) && multiCaptured.contains(multiMarker2) {
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(multiCaptured.contains(multiMarker1), "Multi-line paste did not deliver first line: \(multiCaptured)")
        XCTAssertTrue(multiCaptured.contains(multiMarker2), "Multi-line paste did not deliver second line: \(multiCaptured)")
    }

    func testLiveTmuxDetachedLaunchAndNilPaneSendKeys() throws {
        let whichProc = Process()
        let whichOut = Pipe()
        whichProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        whichProc.arguments = ["-c", "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"; command -v tmux"]
        whichProc.standardOutput = whichOut
        try whichProc.run()
        whichProc.waitUntilExit()
        let tmuxPath = (String(data: whichOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard whichProc.terminationStatus == 0, !tmuxPath.isEmpty else {
            throw XCTSkip("tmux not installed on test host")
        }

        let tempDir = URL(fileURLWithPath: "/tmp/ta-d-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var env = ProcessInfo.processInfo.environment
        env["TMUX_TMPDIR"] = tempDir.path
        env["LC_CTYPE"] = "UTF-8"
        env["SHELL"] = "/bin/sh"
        env.removeValue(forKey: "TMUX")

        func runSh(_ command: String) throws -> (status: Int32, stdout: String, stderr: String) {
            let p = Process()
            let outP = Pipe()
            let errP = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command]
            p.environment = env
            p.standardOutput = outP
            p.standardError = errP
            try p.run()
            p.waitUntilExit()
            let out = String(data: outP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (p.terminationStatus, out, err)
        }

        defer {
            _ = try? runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) kill-server 2>/dev/null || true")
        }

        let shellAgent = AIAgentDescriptor(custom: CustomAIAgentPreset(
            name: "Shell",
            command: "/bin/sh",
            defaultArgs: ""
        ))
        let baseSession = "termapp-ai-detached-\(UUID().uuidString.prefix(6).lowercased())"

        // 1. launchDetachedCommand starts a detached session, prints TERMAPP_SESSION_NAME, and sets mouse=on & history-limit=50000.
        let launch1 = try runSh(TMuxSessionHelper.launchDetachedCommand(
            agent: shellAgent,
            workingDirectory: tempDir.path,
            sessionName: baseSession,
            forceNewSession: true
        ))
        XCTAssertEqual(launch1.status, 0, "launchDetachedCommand failed: \(launch1.stderr)")
        XCTAssertEqual(TMuxSessionHelper.parseLaunchedSessionName(from: launch1.stdout), baseSession)

        let mouseOpt = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) show-options -v -t \(TMuxSessionHelper.shellQuote("=\(baseSession):")) mouse")
        XCTAssertEqual(mouseOpt.status, 0, "Failed to read mouse option: \(mouseOpt.stderr)")
        XCTAssertEqual(mouseOpt.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "on")

        let historyOpt = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) show-options -v -t \(TMuxSessionHelper.shellQuote("=\(baseSession):")) history-limit")
        XCTAssertEqual(historyOpt.status, 0, "Failed to read history-limit option: \(historyOpt.stderr)")
        XCTAssertEqual(historyOpt.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "50000")

        // 2. Second launch with forceNewSession: true increments to -2.
        let launch2 = try runSh(TMuxSessionHelper.launchDetachedCommand(
            agent: shellAgent,
            workingDirectory: tempDir.path,
            sessionName: baseSession,
            forceNewSession: true
        ))
        XCTAssertEqual(launch2.status, 0, "Second forceNewSession launch failed: \(launch2.stderr)")
        XCTAssertEqual(TMuxSessionHelper.parseLaunchedSessionName(from: launch2.stdout), "\(baseSession)-2")

        // 3. Launch with forceNewSession: false reuses existing session without error.
        let launchReuse = try runSh(TMuxSessionHelper.launchDetachedCommand(
            agent: shellAgent,
            workingDirectory: tempDir.path,
            sessionName: baseSession,
            forceNewSession: false
        ))
        XCTAssertEqual(launchReuse.status, 0, "forceNewSession: false reuse failed: \(launchReuse.stderr)")
        XCTAssertEqual(TMuxSessionHelper.parseLaunchedSessionName(from: launchReuse.stdout), baseSession)

        // 4. sendKeysCommand with paneID: nil (single-line & multi-line) and sendSpecialKeyCommand with paneID: nil succeed on tmux 3.8+.
        let singleMarker = "NIL_PANE_SINGLE_\(UUID().uuidString.prefix(8))"
        let sendSingle = try runSh(TMuxSessionHelper.sendKeysCommand(
            sessionName: baseSession,
            paneID: nil,
            text: "printf '%s\\n' \(singleMarker)",
            pressEnter: true
        ))
        XCTAssertEqual(sendSingle.status, 0, "sendKeysCommand(paneID: nil) failed: \(sendSingle.stderr)")

        let multiMarkerA = "NIL_PANE_MULTI_A_\(UUID().uuidString.prefix(8))"
        let multiMarkerB = "NIL_PANE_MULTI_B_\(UUID().uuidString.prefix(8))"
        let sendMulti = try runSh(TMuxSessionHelper.sendKeysCommand(
            sessionName: baseSession,
            paneID: nil,
            text: "printf '%s\\n' \(multiMarkerA)\nprintf '%s\\n' \(multiMarkerB)",
            pressEnter: true
        ))
        XCTAssertEqual(sendMulti.status, 0, "Multi-line sendKeysCommand(paneID: nil) failed: \(sendMulti.stderr)")

        let sendUp = try runSh(TMuxSessionHelper.sendSpecialKeyCommand(
            sessionName: baseSession,
            paneID: nil,
            key: "Up"
        ))
        XCTAssertEqual(sendUp.status, 0, "sendSpecialKeyCommand(paneID: nil, key: Up) failed: \(sendUp.stderr)")

        var captured = ""
        for _ in 0..<25 {
            let cap = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: baseSession, paneID: nil, lines: 50))
            XCTAssertEqual(cap.status, 0, "capturePaneCommand failed: \(cap.stderr)")
            captured = cap.stdout
            if captured.contains(singleMarker) && captured.contains(multiMarkerA) && captured.contains(multiMarkerB) {
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(captured.contains(singleMarker), "Pane did not receive single-line marker: \(captured)")
        XCTAssertTrue(captured.contains(multiMarkerA), "Pane did not receive multi-line marker A: \(captured)")
        XCTAssertTrue(captured.contains(multiMarkerB), "Pane did not receive multi-line marker B: \(captured)")
    }

    func testLiveTmuxListAndPeekCapturesPaneOutputAndTitle() throws {
        let whichProc = Process()
        let whichOut = Pipe()
        whichProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        whichProc.arguments = ["-c", "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"; command -v tmux"]
        whichProc.standardOutput = whichOut
        try whichProc.run()
        whichProc.waitUntilExit()
        let tmuxPath = (String(data: whichOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard whichProc.terminationStatus == 0, !tmuxPath.isEmpty else {
            throw XCTSkip("tmux not installed on test host")
        }

        let tempDir = URL(fileURLWithPath: "/tmp/ta-pk-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var env = ProcessInfo.processInfo.environment
        env["TMUX_TMPDIR"] = tempDir.path
        env["LC_CTYPE"] = "UTF-8"
        env["SHELL"] = "/bin/sh"
        env.removeValue(forKey: "TMUX")

        func runSh(_ command: String) throws -> (status: Int32, stdout: String, stderr: String) {
            let p = Process()
            let outP = Pipe()
            let errP = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command]
            p.environment = env
            p.standardOutput = outP
            p.standardError = errP
            try p.run()
            p.waitUntilExit()
            let out = String(data: outP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (p.terminationStatus, out, err)
        }

        defer {
            _ = try? runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) kill-server 2>/dev/null || true")
        }

        let sessionName = "manual-dev-\(UUID().uuidString.prefix(6).lowercased())"
        let marker = "PEEK_LIVE_MARKER_\(UUID().uuidString.prefix(8))"
        let expectedTitle = "Claude Code"
        let innerCmd = "printf '\\033]2;\(expectedTitle)\\007%s\\n' '\(marker)'; sleep 60"
        let start = try runSh(
            "\(TMuxSessionHelper.shellQuote(tmuxPath)) new-session -d -s \(TMuxSessionHelper.shellQuote(sessionName)) \(TMuxSessionHelper.shellQuote(innerCmd))"
        )
        XCTAssertEqual(start.status, 0, "Failed to start live tmux session: \(start.stderr)")

        var matchedSession: TMuxSessionHelper.TMuxPeekedSession?
        for _ in 0..<25 {
            let peek = try runSh(TMuxSessionHelper.listAndPeekSessionsCommand(captureLines: 20))
            XCTAssertEqual(peek.status, 0, "listAndPeekSessionsCommand failed: \(peek.stderr)")
            let parsed = TMuxSessionHelper.parseListAndPeekOutput(peek.stdout)
            if let found = parsed.first(where: { $0.sessionName == sessionName }),
               found.paneOutput.contains(marker)
            {
                matchedSession = found
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        let session = try XCTUnwrap(matchedSession, "listAndPeekSessionsCommand did not capture non-empty pane output with marker")
        XCTAssertFalse(session.paneOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertTrue(session.paneOutput.contains(marker))
        XCTAssertEqual(session.paneTitle, expectedTitle)
    }

    func testExactPaneIDTargetingAcrossDefaultAndAlternateSocketsWithoutPrefixCrossTarget() throws {
        let whichProc = Process()
        let whichOut = Pipe()
        whichProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        whichProc.arguments = ["-c", "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"; command -v tmux"]
        whichProc.standardOutput = whichOut
        try whichProc.run()
        whichProc.waitUntilExit()
        let tmuxPath = (String(data: whichOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard whichProc.terminationStatus == 0, !tmuxPath.isEmpty else {
            throw XCTSkip("tmux not installed on test host")
        }

        let tempDir = URL(fileURLWithPath: "/tmp/ta-xp-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let uid = getuid()
        let sockDir = tempDir.appendingPathComponent("tmux-\(uid)")
        try FileManager.default.createDirectory(at: sockDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let baseName = "termapp-ai-exact-\(UUID().uuidString.prefix(6).lowercased())"
        let siblingName = "\(baseName)-2"
        let altBaseName = "termapp-ai-altexact-\(UUID().uuidString.prefix(6).lowercased())"
        let altSiblingName = "\(altBaseName)-2"
        let altSocket = sockDir.appendingPathComponent("alt-\(UUID().uuidString.prefix(6).lowercased())").path

        var env = ProcessInfo.processInfo.environment
        env["TMUX_TMPDIR"] = tempDir.path
        env["LC_CTYPE"] = "UTF-8"
        env["SHELL"] = "/bin/sh"
        env.removeValue(forKey: "TMUX")

        func runSh(_ command: String) throws -> (status: Int32, stdout: String, stderr: String) {
            let p = Process()
            let outP = Pipe()
            let errP = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command]
            p.environment = env
            p.standardOutput = outP
            p.standardError = errP
            try p.run()
            p.waitUntilExit()
            let out = String(data: outP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (p.terminationStatus, out, err)
        }

        defer {
            _ = try? runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) kill-server 2>/dev/null || true")
            _ = try? runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) -S \(TMuxSessionHelper.shellQuote(altSocket)) kill-server 2>/dev/null || true")
        }

        // Start ONLY `<baseName>-2` on default socket and `<altBaseName>-2` on alt socket first.
        let rSibDef = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) new-session -d -s \(TMuxSessionHelper.shellQuote(siblingName)) '/bin/sh'")
        XCTAssertEqual(rSibDef.status, 0, "Failed to start default sibling session: \(rSibDef.stderr)")
        let rSibAlt = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) -S \(TMuxSessionHelper.shellQuote(altSocket)) new-session -d -s \(TMuxSessionHelper.shellQuote(altSiblingName)) '/bin/sh'")
        XCTAssertEqual(rSibAlt.status, 0, "Failed to start alt sibling session: \(rSibAlt.stderr)")

        // 1. Targeting `<baseName>` when only `<baseName>-2` exists must NOT cross-target `<baseName>-2`.
        let missingListDef = try runSh(TMuxSessionHelper.listSessionPanesCommand(sessionName: baseName))
        XCTAssertEqual(missingListDef.status, 0)
        XCTAssertTrue(TMuxSessionHelper.parseSessionPanes(from: missingListDef.stdout).isEmpty)

        let missingCapDef = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: baseName, paneID: nil, lines: 20))
        XCTAssertNotEqual(missingCapDef.status, 0)
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError(missingCapDef.stderr), "Expected session-not-found stderr, got: \(missingCapDef.stderr)")

        let poisonedMarker = "MUST_NOT_LEAK_\(UUID().uuidString.prefix(8))"
        let missingSendDef = try runSh(TMuxSessionHelper.sendKeysCommand(sessionName: baseName, paneID: nil, text: "printf '%s\\n' \(poisonedMarker)", pressEnter: true))
        XCTAssertNotEqual(missingSendDef.status, 0)
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError(missingSendDef.stderr), "Expected session-not-found stderr, got: \(missingSendDef.stderr)")

        let missingSpecialDef = try runSh(TMuxSessionHelper.sendSpecialKeyCommand(sessionName: baseName, paneID: nil, key: "Enter"))
        XCTAssertNotEqual(missingSpecialDef.status, 0)
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError(missingSpecialDef.stderr), "Expected session-not-found stderr, got: \(missingSpecialDef.stderr)")

        // Same negative prefix-isolation check for alternate socket.
        let missingCapAlt = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: altBaseName, paneID: nil, lines: 20))
        XCTAssertNotEqual(missingCapAlt.status, 0)
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError(missingCapAlt.stderr))

        let missingSendAlt = try runSh(TMuxSessionHelper.sendKeysCommand(sessionName: altBaseName, paneID: nil, text: "printf '%s\\n' \(poisonedMarker)", pressEnter: true))
        XCTAssertNotEqual(missingSendAlt.status, 0)
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError(missingSendAlt.stderr))

        // Verify sibling panes were untouched.
        let sibDefCap = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: siblingName, paneID: nil, lines: 20))
        XCTAssertEqual(sibDefCap.status, 0, "Sibling default capture failed: \(sibDefCap.stderr)")
        XCTAssertFalse(sibDefCap.stdout.contains(poisonedMarker))

        let sibAltCap = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: altSiblingName, paneID: nil, lines: 20))
        XCTAssertEqual(sibAltCap.status, 0, "Sibling alt capture failed: \(sibAltCap.stderr)")
        XCTAssertFalse(sibAltCap.stdout.contains(poisonedMarker))

        // 2. Now create `<baseName>` on default socket and `<altBaseName>` on alt socket alongside their `-2` siblings.
        let rDef = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) new-session -d -s \(TMuxSessionHelper.shellQuote(baseName)) '/bin/sh'")
        XCTAssertEqual(rDef.status, 0, "Failed to start default base session: \(rDef.stderr)")
        let rAlt = try runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) -S \(TMuxSessionHelper.shellQuote(altSocket)) new-session -d -s \(TMuxSessionHelper.shellQuote(altBaseName)) '/bin/sh'")
        XCTAssertEqual(rAlt.status, 0, "Failed to start alt base session: \(rAlt.stderr)")

        // Exercise listSessionPanesCommand, sendKeysCommand(nil) single + multi-line, sendSpecialKeyCommand(nil), and capturePaneCommand(nil) on BOTH sockets.
        for (label, targetSession, siblingSession) in [
            ("default", baseName, siblingName),
            ("alternate", altBaseName, altSiblingName),
        ] {
            let panesRes = try runSh(TMuxSessionHelper.listSessionPanesCommand(sessionName: targetSession))
            XCTAssertEqual(panesRes.status, 0, "\(label) listSessionPanesCommand failed: \(panesRes.stderr)")
            let panes = TMuxSessionHelper.parseSessionPanes(from: panesRes.stdout)
            XCTAssertEqual(panes.count, 1, "\(label) listSessionPanesCommand should return only exact session panes, got: \(panesRes.stdout)")

            let singleMarker = "EXACT_SINGLE_\(label.uppercased())_\(UUID().uuidString.prefix(8))"
            let multiMarker1 = "EXACT_MULTI1_\(label.uppercased())_\(UUID().uuidString.prefix(8))"
            let multiMarker2 = "EXACT_MULTI2_\(label.uppercased())_\(UUID().uuidString.prefix(8))"

            let sendSingle = try runSh(TMuxSessionHelper.sendKeysCommand(
                sessionName: targetSession,
                paneID: nil,
                text: "printf '%s\\n' \(singleMarker)",
                pressEnter: true
            ))
            XCTAssertEqual(sendSingle.status, 0, "\(label) single-line sendKeysCommand(nil) failed: \(sendSingle.stderr)")

            let sendMulti = try runSh(TMuxSessionHelper.sendKeysCommand(
                sessionName: targetSession,
                paneID: nil,
                text: "printf '%s\\n' \(multiMarker1)\nprintf '%s\\n' \(multiMarker2)",
                pressEnter: true
            ))
            XCTAssertEqual(sendMulti.status, 0, "\(label) multi-line sendKeysCommand(nil) failed: \(sendMulti.stderr)")

            let sendSpecial = try runSh(TMuxSessionHelper.sendSpecialKeyCommand(
                sessionName: targetSession,
                paneID: nil,
                key: "Enter"
            ))
            XCTAssertEqual(sendSpecial.status, 0, "\(label) sendSpecialKeyCommand(nil) failed: \(sendSpecial.stderr)")

            var captured = ""
            for _ in 0..<25 {
                let cap = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: targetSession, paneID: nil, lines: 50))
                XCTAssertEqual(cap.status, 0, "\(label) capturePaneCommand(nil) failed: \(cap.stderr)")
                captured = cap.stdout
                if captured.contains(singleMarker) && captured.contains(multiMarker1) && captured.contains(multiMarker2) {
                    break
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            XCTAssertTrue(captured.contains(singleMarker), "\(label) capture missing single marker: \(captured)")
            XCTAssertTrue(captured.contains(multiMarker1), "\(label) capture missing multi marker 1: \(captured)")
            XCTAssertTrue(captured.contains(multiMarker2), "\(label) capture missing multi marker 2: \(captured)")

            // Confirm the `-2` sibling never received any of the markers.
            let sibCap = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: siblingSession, paneID: nil, lines: 50))
            XCTAssertEqual(sibCap.status, 0)
            XCTAssertFalse(sibCap.stdout.contains(singleMarker), "\(label) sibling unexpectedly received single marker")
            XCTAssertFalse(sibCap.stdout.contains(multiMarker1), "\(label) sibling unexpectedly received multi marker 1")
            XCTAssertFalse(sibCap.stdout.contains(multiMarker2), "\(label) sibling unexpectedly received multi marker 2")
        }
    }

    func testLiveTmuxUnderCLocaleParsesAllCommandsWithoutTabMangling() throws {
        let whichProc = Process()
        let whichOut = Pipe()
        whichProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        whichProc.arguments = ["-c", "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"; command -v tmux"]
        whichProc.standardOutput = whichOut
        try whichProc.run()
        whichProc.waitUntilExit()
        let tmuxPath = (String(data: whichOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard whichProc.terminationStatus == 0, !tmuxPath.isEmpty else {
            throw XCTSkip("tmux not installed on test host")
        }

        let tempDir = URL(fileURLWithPath: "/tmp/ta-cloc-\(UUID().uuidString.prefix(8))")
        let workDir = tempDir.appendingPathComponent("work-project")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var env = ProcessInfo.processInfo.environment
        env["TMUX_TMPDIR"] = tempDir.path
        env["LC_ALL"] = "C"
        env["LC_CTYPE"] = "C"
        env["LANG"] = "C"
        env["SHELL"] = "/bin/sh"
        env.removeValue(forKey: "TMUX")

        func runSh(_ command: String) throws -> (status: Int32, stdout: String, stderr: String) {
            let p = Process()
            let outP = Pipe()
            let errP = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command]
            p.environment = env
            p.standardOutput = outP
            p.standardError = errP
            try p.run()
            p.waitUntilExit()
            let out = String(data: outP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errP.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (p.terminationStatus, out, err)
        }

        defer {
            _ = try? runSh("\(TMuxSessionHelper.shellQuote(tmuxPath)) kill-server 2>/dev/null || true")
        }

        let sessionName = "termapp-ai-agy-clocale-\(UUID().uuidString.prefix(6).lowercased())"
        let expectedTitle = "Claude Code |@| C-locale"
        let start = try runSh(
            "\(TMuxSessionHelper.shellQuote(tmuxPath)) new-session -d -s \(TMuxSessionHelper.shellQuote(sessionName)) -c \(TMuxSessionHelper.shellQuote(workDir.path)) '/bin/sh'"
        )
        XCTAssertEqual(start.status, 0, "Failed to start tmux session under LC_ALL=C: \(start.stderr)")

        // Set pane title and emit an initial marker using sendKeysCommand(paneID: nil) and sendSpecialKeyCommand(paneID: nil).
        let initMarker = "CLOCALE_INIT_\(UUID().uuidString.prefix(8))"
        let sendInit = try runSh(TMuxSessionHelper.sendKeysCommand(
            sessionName: sessionName,
            paneID: nil,
            text: "printf '\\033]2;\(expectedTitle)\\007%s\\n' \(initMarker)",
            pressEnter: true
        ))
        XCTAssertEqual(sendInit.status, 0, "sendKeysCommand(paneID: nil) failed under LC_ALL=C: \(sendInit.stderr)")

        let sendEnter = try runSh(TMuxSessionHelper.sendSpecialKeyCommand(
            sessionName: sessionName,
            paneID: nil,
            key: "Enter"
        ))
        XCTAssertEqual(sendEnter.status, 0, "sendSpecialKeyCommand(paneID: nil) failed under LC_ALL=C: \(sendEnter.stderr)")

        // 1. capturePaneCommand(paneID: nil) captures real pane output under LC_ALL=C.
        var capturedOutput = ""
        for _ in 0..<25 {
            let cap = try runSh(TMuxSessionHelper.capturePaneCommand(sessionName: sessionName, paneID: nil, lines: 50))
            XCTAssertEqual(cap.status, 0, "capturePaneCommand(paneID: nil) failed under LC_ALL=C: \(cap.stderr)")
            capturedOutput = cap.stdout
            if capturedOutput.contains(initMarker) {
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(capturedOutput.contains(initMarker), "capturePaneCommand(paneID: nil) missing marker: \(capturedOutput)")

        // 2. listSessionsCommand -> parseSessions returns exact metadata (no `_` mangling).
        let listRes = try runSh(TMuxSessionHelper.listSessionsCommand())
        XCTAssertEqual(listRes.status, 0, "listSessionsCommand failed under LC_ALL=C: \(listRes.stderr)")
        let sessions = TMuxSessionHelper.parseSessions(from: listRes.stdout, onlyTermAppManaged: false)
        let listed = try XCTUnwrap(
            sessions.first(where: { $0.sessionName == sessionName }),
            "parseSessions did not find exact sessionName '\(sessionName)' in output: \(listRes.stdout)"
        )
        XCTAssertEqual(listed.sessionName, sessionName)
        XCTAssertEqual(listed.agentSlug, "agy")
        XCTAssertTrue(listed.currentPath?.hasSuffix("/work-project") == true, "Unexpected currentPath: \(String(describing: listed.currentPath))")
        XCTAssertNotNil(listed.detectedCommand)
        XCTAssertFalse(listed.detectedCommand?.isEmpty ?? true)
        XCTAssertEqual(listed.paneCount, 1)

        // 3. listAndPeekSessionsCommand -> parseListAndPeekOutput returns exact fields, paneOutput, and paneTitle.
        var peekedSession: TMuxSessionHelper.TMuxPeekedSession?
        for _ in 0..<25 {
            let peekRes = try runSh(TMuxSessionHelper.listAndPeekSessionsCommand(captureLines: 30))
            XCTAssertEqual(peekRes.status, 0, "listAndPeekSessionsCommand failed under LC_ALL=C: \(peekRes.stderr)")
            let peeked = TMuxSessionHelper.parseListAndPeekOutput(peekRes.stdout)
            if let found = peeked.first(where: { $0.sessionName == sessionName }),
               found.paneOutput.contains(initMarker),
               found.paneTitle == expectedTitle
            {
                peekedSession = found
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let peeked = try XCTUnwrap(peekedSession, "listAndPeekSessionsCommand did not parse exact session under LC_ALL=C")
        XCTAssertEqual(peeked.sessionName, sessionName)
        XCTAssertTrue(peeked.currentPath.hasSuffix("/work-project"), "Unexpected peek currentPath: \(peeked.currentPath)")
        XCTAssertFalse(peeked.currentCommand.isEmpty)
        XCTAssertTrue(peeked.paneOutput.contains(initMarker))
        XCTAssertEqual(peeked.paneTitle, expectedTitle)

        // 4. listSessionPanesCommand -> parseSessionPanes returns %N pane with intact title.
        let panesRes = try runSh(TMuxSessionHelper.listSessionPanesCommand(sessionName: sessionName))
        XCTAssertEqual(panesRes.status, 0, "listSessionPanesCommand failed under LC_ALL=C: \(panesRes.stderr)")
        let panes = TMuxSessionHelper.parseSessionPanes(from: panesRes.stdout)
        XCTAssertEqual(panes.count, 1, "Expected 1 pane, got: \(panesRes.stdout)")
        let pane = try XCTUnwrap(panes.first)
        XCTAssertTrue(pane.paneID.hasPrefix("%"), "Expected %N paneID, got: \(pane.paneID)")
        XCTAssertEqual(pane.windowIndex, 0)
        XCTAssertEqual(pane.paneIndex, 0)
        XCTAssertTrue(pane.isActive)
        XCTAssertEqual(pane.title, expectedTitle)

        // 5. killSessionCommand kills the session cleanly under LC_ALL=C.
        let killRes = try runSh(TMuxSessionHelper.killSessionCommand(sessionName: sessionName))
        XCTAssertEqual(killRes.status, 0, "killSessionCommand failed under LC_ALL=C: \(killRes.stderr)")

        let afterList = try runSh(TMuxSessionHelper.listSessionsCommand())
        let remaining = TMuxSessionHelper.parseSessions(from: afterList.stdout, onlyTermAppManaged: false)
        XCTAssertFalse(remaining.contains(where: { $0.sessionName == sessionName }), "Session should be gone after killSessionCommand")
    }
    #endif
}
