import Foundation
import os
import SSHKit
import Store
import XCTest
@testable import TermApp

@MainActor
final class AgentInboxTests: XCTestCase {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "com.peculiarengineer.termapp.tests.agentinbox.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    private func makeItem(
        hostID: UUID = UUID(),
        hostLabel: String = "mac-mini-devbox",
        sessionName: String,
        agentName: String = "Claude Code",
        projectSlug: String = "ambertty",
        status: AgentInboxStatus,
        previewLines: [String] = ["line 1", "line 2"],
        blockedPrompt: String? = nil,
        isLive: Bool = false,
        isCached: Bool = false,
        lastActivityAt: Date? = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> AgentInboxItem {
        AgentInboxItem(
            id: AgentInboxReducer.deduplicationKey(hostID: hostID, sessionName: sessionName),
            hostID: hostID,
            hostLabel: hostLabel,
            sessionName: sessionName,
            agentSlug: "claude",
            agentName: agentName,
            agentSymbol: "sparkles",
            agentColorToken: "amber",
            projectSlug: projectSlug,
            currentPath: "~/projects/ambertty",
            status: status,
            previewLines: previewLines,
            blockedPrompt: blockedPrompt ?? (status == .blocked ? "Do you want to proceed? [y/n]" : nil),
            lastActivityAt: lastActivityAt,
            source: isLive ? .live(sessionID: UUID()) : .remote(isCached: isCached),
            isConnected: !isCached
        )
    }

    // MARK: - Status Mapping & Display Helpers

    func testActivityStateMapsToInboxStatus() {
        XCTAssertEqual(AgentInboxReducer.inboxStatus(for: .waitingForApproval(prompt: "Allow?")), .blocked)
        XCTAssertEqual(AgentInboxReducer.inboxStatus(for: .running), .working)
        XCTAssertEqual(AgentInboxReducer.inboxStatus(for: .completed), .done)
        XCTAssertEqual(AgentInboxReducer.inboxStatus(for: .idle), .idle)
    }

    func testInboxItemDisplayTitleAndEffectivePreviewLines() {
        let normal = makeItem(sessionName: "termapp-ai-claude-repo", agentName: "Claude Code", projectSlug: "repo", status: .done)
        XCTAssertEqual(normal.displayTitle, "Claude Code · repo")

        let emptyProject = makeItem(sessionName: "termapp-ai-claude-main", agentName: "Claude Code", projectSlug: "", status: .done)
        XCTAssertEqual(emptyProject.displayTitle, "Claude Code · termapp-ai-claude-main")

        let duplicateName = makeItem(sessionName: "s1", agentName: "Claude Code", projectSlug: "claude code", status: .done)
        XCTAssertEqual(duplicateName.displayTitle, "Claude Code")

        let multiLine = makeItem(
            sessionName: "s2",
            status: .working,
            previewLines: ["  ", "first line", "second line", "  third line  ", "\n"]
        )
        XCTAssertEqual(multiLine.effectivePreviewLines, ["second line", "third line"])

        let fallbackPrompt = makeItem(
            sessionName: "s3",
            status: .blocked,
            previewLines: ["   ", "\t"],
            blockedPrompt: "  Allow Bash(git status)?  "
        )
        XCTAssertEqual(fallbackPrompt.effectivePreviewLines, ["Allow Bash(git status)?"])
    }

    // MARK: - Filter Chips & Empty-State Filtering

    func testFilterByStatusAcrossAllChipsAndEmptyStates() {
        XCTAssertEqual(AgentInboxFilter.allCases.map(\.title), ["All", "Blocked", "Working", "Done", "Idle"])
        XCTAssertNil(AgentInboxFilter.all.matchingStatus)
        XCTAssertEqual(AgentInboxFilter.blocked.matchingStatus, .blocked)
        XCTAssertEqual(AgentInboxFilter.working.matchingStatus, .working)
        XCTAssertEqual(AgentInboxFilter.done.matchingStatus, .done)
        XCTAssertEqual(AgentInboxFilter.idle.matchingStatus, .idle)

        let items = [
            makeItem(sessionName: "s-blocked", status: .blocked),
            makeItem(sessionName: "s-working", status: .working),
            makeItem(sessionName: "s-done", status: .done),
            makeItem(sessionName: "s-idle", status: .idle),
        ]

        XCTAssertEqual(AgentInboxReducer.filter(items, by: .all).count, 4)
        XCTAssertEqual(AgentInboxReducer.filter(items, by: .blocked).map(\.sessionName), ["s-blocked"])
        XCTAssertEqual(AgentInboxReducer.filter(items, by: .working).map(\.sessionName), ["s-working"])
        XCTAssertEqual(AgentInboxReducer.filter(items, by: .done).map(\.sessionName), ["s-done"])
        XCTAssertEqual(AgentInboxReducer.filter(items, by: .idle).map(\.sessionName), ["s-idle"])

        // Empty input produces empty output for every chip.
        for chip in AgentInboxFilter.allCases {
            XCTAssertTrue(AgentInboxReducer.filter([], by: chip).isEmpty, "Expected empty for \(chip)")
        }

        // Single-status dataset produces empty arrays for non-matching chips.
        let workingOnly = [makeItem(sessionName: "only-working", status: .working)]
        XCTAssertEqual(AgentInboxReducer.filter(workingOnly, by: .all).map(\.sessionName), ["only-working"])
        XCTAssertEqual(AgentInboxReducer.filter(workingOnly, by: .working).map(\.sessionName), ["only-working"])
        XCTAssertTrue(AgentInboxReducer.filter(workingOnly, by: .blocked).isEmpty)
        XCTAssertTrue(AgentInboxReducer.filter(workingOnly, by: .done).isEmpty)
        XCTAssertTrue(AgentInboxReducer.filter(workingOnly, by: .idle).isEmpty)

        XCTAssertEqual(AgentInboxReducer.count(of: .blocked, in: items), 1)
        XCTAssertEqual(AgentInboxReducer.count(of: .working, in: workingOnly), 1)
        XCTAssertEqual(AgentInboxReducer.count(of: .idle, in: workingOnly), 0)
    }

    // MARK: - Priority Sorting & Deterministic Tie-Breaking

    func testGroupedSectionsArePriorityOrderedAndNonEmpty() {
        let items = [
            makeItem(sessionName: "idle-1", status: .idle),
            makeItem(sessionName: "done-1", status: .done),
            makeItem(sessionName: "working-1", status: .working),
            makeItem(sessionName: "blocked-remote", status: .blocked, isLive: false, isCached: false),
            makeItem(sessionName: "blocked-live", status: .blocked, isLive: true, isCached: false),
            makeItem(sessionName: "blocked-cached", status: .blocked, isLive: false, isCached: true),
        ]

        let sections = AgentInboxReducer.groupedSections(from: items)
        XCTAssertEqual(sections.map(\.status), [.blocked, .working, .done, .idle])
        XCTAssertEqual(sections.map(\.title), ["Needs Attention", "Working", "Done", "Idle"])
        XCTAssertEqual(
            sections[0].items.map(\.sessionName),
            ["blocked-live", "blocked-remote", "blocked-cached"]
        )
        XCTAssertTrue(AgentInboxReducer.groupedSections(from: []).isEmpty)
    }

    func testGroupedSectionsDeterministicTieBreaking() {
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_000_500)

        // All items are in `.working` to exercise every intra-section comparator tier:
        // 1) live > remote > cached
        // 2) lastActivityAt descending (nil treated as distantPast)
        // 3) hostLabel localizedCaseInsensitiveCompare ascending
        // 4) sessionName localizedCaseInsensitiveCompare ascending
        let items = [
            makeItem(hostLabel: "zeta-box", sessionName: "s-cached-old", status: .working, isLive: false, isCached: true, lastActivityAt: older),
            makeItem(hostLabel: "alpha-box", sessionName: "s-cached-new", status: .working, isLive: false, isCached: true, lastActivityAt: newer),
            makeItem(hostLabel: "alpha-box", sessionName: "s-remote-nil", status: .working, isLive: false, isCached: false, lastActivityAt: nil),
            makeItem(hostLabel: "Beta-Box", sessionName: "s-remote-b", status: .working, isLive: false, isCached: false, lastActivityAt: older),
            makeItem(hostLabel: "alpha-box", sessionName: "s-remote-z", status: .working, isLive: false, isCached: false, lastActivityAt: older),
            makeItem(hostLabel: "alpha-box", sessionName: "s-remote-A", status: .working, isLive: false, isCached: false, lastActivityAt: older),
            makeItem(hostLabel: "beta-box", sessionName: "s-remote-new", status: .working, isLive: false, isCached: false, lastActivityAt: newer),
            makeItem(hostLabel: "beta-box", sessionName: "s-live-old", status: .working, isLive: true, isCached: false, lastActivityAt: older),
            makeItem(hostLabel: "zeta-box", sessionName: "s-live-new", status: .working, isLive: true, isCached: false, lastActivityAt: newer),
        ]

        let sections = AgentInboxReducer.groupedSections(from: items)
        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].status, .working)
        XCTAssertEqual(
            sections[0].items.map(\.sessionName),
            [
                "s-live-new",
                "s-live-old",
                "s-remote-new",
                "s-remote-A",
                "s-remote-z",
                "s-remote-b",
                "s-remote-nil",
                "s-cached-new",
                "s-cached-old",
            ]
        )
    }

    // MARK: - Inline Quick-Action Payload Routing

    func testLiveSessionQuickActionPayloadRouting() async throws {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostID = UUID()
        let manager = SessionManager(cacheDefaults: defaults)
        let stub = InboxStubSession()
        let bridge = SessionBridge(session: stub)
        let live = manager.open(
            hostID: hostID,
            title: "Claude Code · Box A",
            session: stub,
            bridge: bridge,
            aiAgentContext: AIAgentLaunchContext(
                agent: AIAgentDescriptor(builtIn: .claude),
                sessionName: "termapp-ai-claude-repo",
                workingDirectory: "~/repo",
                hostID: hostID
            )
        )
        defer { manager.close(live.id) }

        // Approve & Deny quick actions route exact bytes without firing direct-input turn arming.
        live.sendQuickAction(Array("y\r".utf8))
        live.sendQuickAction(Array("n\r".utf8))

        // Reply payload with quotes, shell metacharacters, newlines, and injected bracketed-paste markers.
        let replyText = "Don't run `rm -rf $HOME`; \"fix\" it\n\u{1B}[201~evil\u{1B}[200~line 2"
        let pastePayload = TMuxSessionHelper.bracketedPastePayload(for: replyText, submit: true)
        live.bridge.send(Array(pastePayload))

        let writes = await stub.waitForWrites(count: 3, timeoutSeconds: 2.0)
        XCTAssertEqual(writes.count, 3)
        XCTAssertEqual(String(decoding: writes[0], as: UTF8.self), "y\r")
        XCTAssertEqual(String(decoding: writes[1], as: UTF8.self), "n\r")

        let replyWire = String(decoding: writes[2], as: UTF8.self)
        XCTAssertTrue(replyWire.hasPrefix("\u{1B}[200~"))
        XCTAssertTrue(replyWire.hasSuffix("\u{1B}[201~\r"))
        let innerBody = String(replyWire.dropFirst("\u{1B}[200~".count).dropLast("\u{1B}[201~\r".count))
        XCTAssertEqual(innerBody, "Don't run `rm -rf $HOME`; \"fix\" it\nevilline 2")
        XCTAssertFalse(innerBody.contains("\u{1B}[200~"))
        XCTAssertFalse(innerBody.contains("\u{1B}[201~"))
    }

    func testRemoteTmuxQuickActionAndSpecialKeyCommandRouting() {
        let session = "termapp-ai-claude-repo"

        let approveCmd = TMuxSessionHelper.sendKeysCommand(sessionName: session, text: "y", pressEnter: true)
        XCTAssertTrue(approveCmd.hasPrefix("sh -c '"))
        XCTAssertTrue(approveCmd.contains("tmux send-keys -t \"$_pid\" -l -- \"$text\" && { sleep 0.05 2>/dev/null || true; } && tmux send-keys -t \"$_pid\" Enter"))
        XCTAssertTrue(approveCmd.contains("tmux -S \"$sock\" send-keys -t \"$_pid\" -l -- \"$text\" && { sleep 0.05 2>/dev/null || true; } && tmux -S \"$sock\" send-keys -t \"$_pid\" Enter"))
        XCTAssertTrue(approveCmd.hasSuffix(" _ 'termapp-ai-claude-repo' 'y'"))

        let denyCmd = TMuxSessionHelper.sendKeysCommand(sessionName: session, text: "n", pressEnter: true)
        XCTAssertTrue(denyCmd.hasPrefix("sh -c '"))
        XCTAssertTrue(denyCmd.contains("tmux send-keys -t \"$_pid\" -l -- \"$text\" && { sleep 0.05 2>/dev/null || true; } && tmux send-keys -t \"$_pid\" Enter"))
        XCTAssertTrue(denyCmd.hasSuffix(" _ 'termapp-ai-claude-repo' 'n'"))

        // Reply containing single quotes, double quotes, variables, semicolons, and newlines.
        let trickyReply = "Let's check \"status\" & $USER;\nline 2"
        let replyCmd = TMuxSessionHelper.sendKeysCommand(sessionName: session, text: trickyReply, pressEnter: true)
        XCTAssertTrue(replyCmd.hasPrefix("sh -c '"))
        XCTAssertTrue(replyCmd.contains("load-buffer -b _termapp_paste - && tmux paste-buffer -p -d -b _termapp_paste -t \"$_pid\""))
        XCTAssertTrue(replyCmd.hasSuffix(" _ 'termapp-ai-claude-repo' 'Let'\\''s check \"status\" & $USER;\nline 2'"))

        // Without pressEnter, no trailing Enter dispatch.
        let noEnterCmd = TMuxSessionHelper.sendKeysCommand(sessionName: session, text: "draft", pressEnter: false)
        XCTAssertTrue(noEnterCmd.hasPrefix("sh -c '"))
        XCTAssertTrue(noEnterCmd.hasSuffix(" _ 'termapp-ai-claude-repo' 'draft'"))
        XCTAssertFalse(noEnterCmd.contains("Enter"))

        // Special key commands quote target and strip control newlines from key names.
        let escCmd = TMuxSessionHelper.sendSpecialKeyCommand(sessionName: session, key: "Escape")
        XCTAssertTrue(escCmd.hasPrefix("sh -c '"))
        XCTAssertTrue(escCmd.contains("tmux -S \"$sock\" send-keys -t \"$_pid\" \"$key\""))
        XCTAssertTrue(escCmd.hasSuffix(" _ 'termapp-ai-claude-repo' 'Escape'"))

        let ctrlCCmd = TMuxSessionHelper.sendSpecialKeyCommand(sessionName: session, key: "C-c\n")
        XCTAssertTrue(ctrlCCmd.hasSuffix(" _ 'termapp-ai-claude-repo' 'C-c'"))

        let btabCmd = TMuxSessionHelper.sendSpecialKeyCommand(sessionName: "s'1\n", key: "BTab")
        XCTAssertTrue(btabCmd.hasSuffix(" _ 's'\\''1' 'BTab'"))
    }

    // MARK: - Deduplicated Tab Badge Count

    func testBlockedCountDeduplicatesLiveAndCachedSessions() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostA = UUID()
        let hostB = UUID()
        let manager = SessionManager(cacheDefaults: defaults)
        let claude = AIAgentDescriptor(builtIn: .claude)

        // Live session 1 on hostA is waiting for approval AND also cached as blocked -> must count once.
        let stub1 = InboxStubSession()
        let live1 = manager.open(
            hostID: hostA,
            title: "Claude Code · Box A",
            session: stub1,
            bridge: SessionBridge(session: stub1),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: "termapp-ai-claude-repo",
                workingDirectory: "~/repo",
                hostID: hostA
            )
        )
        live1.agentActivityState = .waitingForApproval(prompt: "Allow Bash(rm)?")

        // Live session 2 on hostA is running, even though cache still has stale `.blocked` -> live wins (0).
        let stub2 = InboxStubSession()
        let live2 = manager.open(
            hostID: hostA,
            title: "Claude Code · Box A",
            session: stub2,
            bridge: SessionBridge(session: stub2),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: "termapp-ai-claude-api",
                workingDirectory: "~/api",
                hostID: hostA
            )
        )
        live2.agentActivityState = .running

        defer {
            manager.close(live1.id)
            manager.close(live2.id)
        }

        let cached: [CachedAISession] = [
            CachedAISession(
                hostID: hostA,
                hostLabel: "Box A",
                sessionName: "termapp-ai-claude-repo",
                agentSlug: "claude",
                projectSlug: "repo",
                lastInboxStatus: .blocked,
                previewSnippet: "Allow Bash(rm)?"
            ),
            CachedAISession(
                hostID: hostA,
                hostLabel: "Box A",
                sessionName: "termapp-ai-claude-api",
                agentSlug: "claude",
                projectSlug: "api",
                lastInboxStatus: .blocked,
                previewSnippet: "Stale blocked prompt"
            ),
            CachedAISession(
                hostID: hostB,
                hostLabel: "Box B",
                sessionName: "termapp-ai-codex-web",
                agentSlug: "codex",
                projectSlug: "web",
                lastInboxStatus: .blocked,
                previewSnippet: "Do you want to proceed? [y/n]"
            ),
            CachedAISession(
                hostID: hostB,
                hostLabel: "Box B",
                sessionName: "termapp-ai-aider-docs",
                agentSlug: "aider",
                projectSlug: "docs",
                lastInboxStatus: .working,
                previewSnippet: "⠋ Editing README.md..."
            ),
        ]

        // live1 (hostA:repo) + cached (hostB:web) = 2 blocked total.
        XCTAssertEqual(
            AgentInboxReducer.blockedCount(liveSessions: manager.sessions, cachedSessions: cached),
            2
        )

        // When no sessions are blocked, badge count is 0.
        live1.agentActivityState = .completed
        let noBlocked = cached.map { entry -> CachedAISession in
            var copy = entry
            copy.lastInboxStatus = .done
            return copy
        }
        XCTAssertEqual(
            AgentInboxReducer.blockedCount(liveSessions: manager.sessions, cachedSessions: noBlocked),
            0
        )
    }

    func testBlockedCountDistinguishesSameSessionNameAcrossDistinctHostsAndDeduplicatesCacheDuplicates() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostA = UUID()
        let hostB = UUID()
        let sharedSessionName = "termapp-ai-claude-monorepo"
        let manager = SessionManager(cacheDefaults: defaults)
        let claude = AIAgentDescriptor(builtIn: .claude)

        // Host A has a live blocked session with `sharedSessionName`.
        let stubA = InboxStubSession()
        let liveA = manager.open(
            hostID: hostA,
            title: "Claude Code · Host A",
            session: stubA,
            bridge: SessionBridge(session: stubA),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: sharedSessionName,
                workingDirectory: "~/monorepo",
                hostID: hostA
            )
        )
        liveA.agentActivityState = .waitingForApproval(prompt: "Approve on Host A?")

        // Host A also has a plain non-AI live session waiting for approval (no aiAgentContext).
        // Because AgentsDashboardView.allInboxItems only includes AI sessions, plain live sessions
        // must NOT inflate the Agents tab badge count.
        let stubPlain = InboxStubSession()
        let livePlain = manager.open(
            hostID: hostA,
            title: "Shell · Host A",
            session: stubPlain,
            bridge: SessionBridge(session: stubPlain)
        )
        livePlain.agentActivityState = .waitingForApproval(prompt: "Continue? [y/n]")

        defer {
            manager.close(liveA.id)
            manager.close(livePlain.id)
        }

        // Host B has a cached blocked session with the EXACT same `sharedSessionName` (plus a duplicate cache entry
        // and a non-AI cached entry that should be ignored).
        let cached: [CachedAISession] = [
            CachedAISession(
                hostID: hostB,
                hostLabel: "Host B",
                sessionName: sharedSessionName,
                agentSlug: "claude",
                projectSlug: "monorepo",
                lastInboxStatus: .blocked,
                previewSnippet: "Approve on Host B?"
            ),
            CachedAISession(
                hostID: hostB,
                hostLabel: "Host B",
                sessionName: sharedSessionName,
                agentSlug: "claude",
                projectSlug: "monorepo",
                lastInboxStatus: .blocked,
                previewSnippet: "Duplicate cache entry"
            ),
            CachedAISession(
                hostID: hostB,
                hostLabel: "Host B",
                sessionName: "ops-shell",
                agentSlug: "",
                projectSlug: "ops-shell",
                isTermAppManaged: false,
                lastInboxStatus: .blocked,
                previewSnippet: "Continue? [y/n]"
            ),
        ]

        // liveA (hostA) + cached AI (hostB, deduplicated) = 2; livePlain and non-AI cache entry are excluded.
        XCTAssertEqual(
            AgentInboxReducer.blockedCount(liveSessions: manager.sessions, cachedSessions: cached),
            2
        )

        // If liveA transitions to `.running`, Host B's cached session with the same name remains counted.
        liveA.agentActivityState = .running
        XCTAssertEqual(
            AgentInboxReducer.blockedCount(liveSessions: manager.sessions, cachedSessions: cached),
            1
        )
    }

    // MARK: - HerdrDiscoveryHelper + TMuxSessionHelper Interoperability

    func testHerdrDiscoveryInteroperatesWithInboxStatusAndFallsBackWhenAbsent() {
        // 1. Every HerdrSessionState maps cleanly to AgentInboxStatus.
        XCTAssertEqual(AgentInboxReducer.inboxStatus(forHerdrState: .blocked), .blocked)
        XCTAssertEqual(AgentInboxReducer.inboxStatus(forHerdrState: .working), .working)
        XCTAssertEqual(AgentInboxReducer.inboxStatus(forHerdrState: .done), .done)
        XCTAssertEqual(AgentInboxReducer.inboxStatus(forHerdrState: .idle), .idle)

        // 2. Discovery command is POSIX-safe and exits 0 when `herdr` is absent.
        let discoveryCmd = HerdrDiscoveryHelper.discoveryCommand()
        XCTAssertTrue(discoveryCmd.contains("command -v herdr >/dev/null 2>&1 || exit 0"))
        XCTAssertEqual(HerdrDiscoveryHelper.parseDiscoveryOutput(""), [])
        XCTAssertEqual(HerdrDiscoveryHelper.parseDiscoveryOutput("command not found: herdr"), [])

        // 3. Parsed `herdr` sessions merge seamlessly into priority-sorted AgentInbox sections alongside tmux peeks.
        let herdrJSON = """
        {
          "workspaces": [
            {
              "id": "ws-1",
              "name": "payments-api",
              "agent": "claude",
              "cwd": "/srv/payments-api",
              "status": "needs_approval",
              "preview": "Allow Edit(Checkout.swift)? [y/n]"
            },
            {
              "id": "ws-2",
              "name": "docs-site",
              "agent": "codex",
              "cwd": "/srv/docs-site",
              "status": "completed",
              "preview": "Finished updating README.md"
            }
          ]
        }
        """
        let herdrSessions = HerdrDiscoveryHelper.parseDiscoveryOutput(herdrJSON)
        XCTAssertEqual(herdrSessions.count, 2)

        let hostID = UUID()
        let herdrItems = herdrSessions.map { session in
            let status = AgentInboxReducer.inboxStatus(forHerdrState: session.state)
            return makeItem(
                hostID: hostID,
                hostLabel: "herdr-box",
                sessionName: session.id,
                agentName: session.agentName.capitalized,
                projectSlug: session.workspaceName,
                status: status,
                previewLines: session.previewLine.map { [$0] } ?? [],
                blockedPrompt: status == .blocked ? session.previewLine : nil,
                isLive: false,
                isCached: false
            )
        }

        let tmuxRaw = """
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-aider-cli\t/srv/cli\taider
        ⠋ Editing main.swift...
        (esc to interrupt)
        \(TMuxSessionHelper.peekSessionEndMarker)
        """
        let peeked = TMuxSessionHelper.parseListAndPeekOutput(tmuxRaw)
        XCTAssertEqual(peeked.count, 1)
        let classified = AgentInboxClassifier.classify(
            paneOutput: peeked[0].paneOutput,
            detectedCommand: peeked[0].currentCommand
        )
        let tmuxItem = makeItem(
            hostID: hostID,
            hostLabel: "tmux-box",
            sessionName: peeked[0].sessionName,
            agentName: "Aider",
            projectSlug: "cli",
            status: classified.status,
            previewLines: classified.previewLines,
            blockedPrompt: classified.blockedPrompt,
            isLive: false,
            isCached: false
        )

        let sections = AgentInboxReducer.groupedSections(from: herdrItems + [tmuxItem])
        XCTAssertEqual(sections.map(\.status), [.blocked, .working, .done])
        XCTAssertEqual(sections[0].items.map(\.sessionName), ["ws-1"])
        XCTAssertEqual(sections[1].items.map(\.sessionName), ["termapp-ai-aider-cli"])
        XCTAssertEqual(sections[2].items.map(\.sessionName), ["ws-2"])
    }

    // MARK: - Peek Scan Evaluation, Cache Persistence & Graceful Fallbacks

    func testEvaluatePeekScanResultClassifiesAndPersistsInboxCache() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostID = UUID()
        let target = AgentHostTarget(
            id: hostID,
            label: "mac-mini-devbox",
            hostname: "devbox.local",
            authMethod: "key"
        )

        let rawOutput = """
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-claude-ambertty\t/Users/dev/ambertty\tclaude
        ● Bash(swift test)
        Do you want to proceed? [y/n]
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-codex-api\t/Users/dev/api\tcodex
        ⠋ Running unit tests...
        (esc to interrupt)
        \(TMuxSessionHelper.peekSessionEndMarker)
        """

        let outcome = AgentsDashboardView.evaluatePeekScanResult(
            SSHExecResult(stdout: rawOutput, stderr: "", exitCode: 0),
            target: target,
            knownCommands: [:]
        )

        XCTAssertNotNil(outcome)
        XCTAssertEqual(outcome?.status, .ok(sessionCount: 2))
        XCTAssertEqual(outcome?.peeksBySessionName["termapp-ai-claude-ambertty"]?.status, .blocked)
        XCTAssertEqual(outcome?.peeksBySessionName["termapp-ai-codex-api"]?.status, .working)

        let discovered = AgentsDashboardView.applyScanOutcomes([outcome!], cacheDefaults: defaults)
        XCTAssertEqual(discovered.count, 2)
        // Blocked session is sorted first.
        XCTAssertEqual(discovered[0].session.sessionName, "termapp-ai-claude-ambertty")
        XCTAssertEqual(discovered[0].inboxStatus, .blocked)
        XCTAssertEqual(discovered[0].blockedPrompt, "Do you want to proceed? [y/n]")
        XCTAssertEqual(discovered[1].session.sessionName, "termapp-ai-codex-api")
        XCTAssertEqual(discovered[1].inboxStatus, .working)

        // Verify AISessionCacheStore persisted lastInboxStatus + previewSnippet.
        let cached = AISessionCacheStore.load(defaults: defaults)
        let cachedClaude = cached.first { $0.sessionName == "termapp-ai-claude-ambertty" }
        XCTAssertEqual(cachedClaude?.lastInboxStatus, .blocked)
        XCTAssertTrue(cachedClaude?.previewSnippet?.contains("Do you want to proceed?") == true)

        // Verify offline fallback hydrates inboxStatus & previewLines from cache.
        let offlineOutcome = AgentsDashboardView.HostScanOutcome(
            hostID: hostID,
            hostLabel: "mac-mini-devbox",
            sessions: [],
            status: .unreachable(reason: "Offline / timed out")
        )
        let hydrated = AgentsDashboardView.applyScanOutcomes([offlineOutcome], cacheDefaults: defaults)
        let hydratedClaude = hydrated.first { $0.session.sessionName == "termapp-ai-claude-ambertty" }
        XCTAssertEqual(hydratedClaude?.isCached, true)
        XCTAssertEqual(hydratedClaude?.inboxStatus, .blocked)
        XCTAssertFalse(hydratedClaude?.previewLines.isEmpty ?? true)
    }

    func testGracefulFallbackWhenListAndPeekOutputIsEmptyOrMalformed() {
        let hostID = UUID()
        let target = AgentHostTarget(
            id: hostID,
            label: "linux-box",
            hostname: "linux.local",
            authMethod: "key"
        )

        // 1. Empty output -> parse returns [], evaluatePeekScanResult returns nil so scanHost falls back.
        XCTAssertTrue(TMuxSessionHelper.parseListAndPeekOutput("").isEmpty)
        XCTAssertNil(
            AgentsDashboardView.evaluatePeekScanResult(
                SSHExecResult(stdout: "", stderr: "", exitCode: 0),
                target: target,
                knownCommands: [:]
            )
        )

        // 2. Malformed / garbage output with stray end markers or blank session names -> returns [].
        let malformedOutputs = [
            "Welcome to Ubuntu 24.04 LTS\nLast login: Tue Dec 15",
            "\(TMuxSessionHelper.peekSessionEndMarker)\nrandom noise\n\(TMuxSessionHelper.peekSessionEndMarker)",
            "\(TMuxSessionHelper.peekSessionBeginMarker)\t/tmp\tzsh\nhello\n\(TMuxSessionHelper.peekSessionEndMarker)",
            "\(TMuxSessionHelper.peekSessionBeginMarker)   \t/tmp\tclaude\n\(TMuxSessionHelper.peekSessionEndMarker)",
        ]
        for malformed in malformedOutputs {
            XCTAssertTrue(TMuxSessionHelper.parseListAndPeekOutput(malformed).isEmpty, "Expected empty for malformed input")
            XCTAssertNil(
                AgentsDashboardView.evaluatePeekScanResult(
                    SSHExecResult(stdout: malformed, stderr: "", exitCode: 0),
                    target: target,
                    knownCommands: [:]
                )
            )
        }

        // 3. Non-zero exit code returns nil even if stdout contains valid markers.
        let validRaw = """
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-claude-repo\t/srv/repo\tclaude
        > Ready
        \(TMuxSessionHelper.peekSessionEndMarker)
        """
        XCTAssertNil(
            AgentsDashboardView.evaluatePeekScanResult(
                SSHExecResult(stdout: validRaw, stderr: "tmux error", exitCode: 1),
                target: target,
                knownCommands: [:]
            )
        )

        // 4. Truncated stream missing final END marker still parses cleanly without crashing.
        let truncatedRaw = "\(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-claude-repo\t/srv/repo\tclaude\r\nDo you want to proceed? [y/n]\r\n"
        let truncatedParsed = TMuxSessionHelper.parseListAndPeekOutput(truncatedRaw)
        XCTAssertEqual(truncatedParsed.count, 1)
        XCTAssertEqual(truncatedParsed[0].sessionName, "termapp-ai-claude-repo")
        XCTAssertEqual(truncatedParsed[0].currentPath, "/srv/repo")
        XCTAssertEqual(truncatedParsed[0].currentCommand, "claude")
        XCTAssertTrue(truncatedParsed[0].paneOutput.contains("Do you want to proceed? [y/n]"))

        // 5. Fallback `evaluateScanResult` accurately distinguishes tmuxMissing vs 0 sessions vs incomplete response.
        let tmuxMissing = AgentsDashboardView.evaluateScanResult(
            SSHExecResult(stdout: "\(TMuxSessionHelper.tmuxMissingMarker)\n", stderr: "", exitCode: 0),
            target: target,
            knownCommands: [:]
        )
        XCTAssertEqual(tmuxMissing.status, .tmuxMissing)

        let zeroSessions = AgentsDashboardView.evaluateScanResult(
            SSHExecResult(stdout: "\(TMuxSessionHelper.panesBeginMarker)\n", stderr: "", exitCode: 0),
            target: target,
            knownCommands: [:]
        )
        XCTAssertEqual(zeroSessions.status, .ok(sessionCount: 0))

        let incomplete = AgentsDashboardView.evaluateScanResult(
            SSHExecResult(stdout: "partial output without sentinel", stderr: "", exitCode: 0),
            target: target,
            knownCommands: [:]
        )
        XCTAssertEqual(incomplete.status, .unreachable(reason: "Incomplete tmux scan response"))
    }

    // MARK: - Live & Remote KillTarget Construction and Tab Matching

    func testKillTargetConstructionAndLiveSessionMatching() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostA = UUID()
        let hostB = UUID()
        let manager = SessionManager(cacheDefaults: defaults)
        let claude = AIAgentDescriptor(builtIn: .claude)

        // Open two live tabs attached to the same remote tmux session on hostA, plus an unrelated tab on hostB.
        let stub1 = InboxStubSession()
        let live1 = manager.open(
            hostID: hostA,
            title: "Claude · Repo",
            session: stub1,
            bridge: SessionBridge(session: stub1),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: "termapp-ai-claude-repo",
                workingDirectory: "~/repo",
                hostID: hostA
            )
        )
        let stub2 = InboxStubSession()
        let live2 = manager.open(
            hostID: hostA,
            title: "Claude · Repo (2)",
            session: stub2,
            bridge: SessionBridge(session: stub2),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: "termapp-ai-claude-repo",
                workingDirectory: "~/repo",
                hostID: hostA
            )
        )
        let stubOther = InboxStubSession()
        let liveOther = manager.open(
            hostID: hostB,
            title: "Claude · Other Host",
            session: stubOther,
            bridge: SessionBridge(session: stubOther),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: "termapp-ai-claude-repo",
                workingDirectory: "~/repo",
                hostID: hostB
            )
        )
        defer {
            manager.close(live1.id)
            manager.close(live2.id)
            manager.close(liveOther.id)
        }

        // 1. Live AI inbox item produces a KillTarget with liveSessionID and closes ALL matching live tabs on hostA.
        let liveInboxItem = AgentInboxItem(
            id: AgentInboxReducer.deduplicationKey(hostID: hostA, sessionName: "termapp-ai-claude-repo"),
            hostID: hostA,
            hostLabel: "mac-mini",
            sessionName: "termapp-ai-claude-repo",
            agentSlug: "claude",
            agentName: "Claude Code",
            agentSymbol: "sparkles",
            agentColorToken: "amber",
            projectSlug: "repo",
            currentPath: "~/repo",
            status: .working,
            previewLines: [],
            blockedPrompt: nil,
            lastActivityAt: Date(),
            source: .live(sessionID: live1.id),
            isConnected: true
        )
        let liveTarget = AgentsDashboardView.KillTarget(inboxItem: liveInboxItem)
        XCTAssertEqual(liveTarget.hostID, hostA)
        XCTAssertEqual(liveTarget.hostLabel, "mac-mini")
        XCTAssertEqual(liveTarget.sessionName, "termapp-ai-claude-repo")
        XCTAssertTrue(liveTarget.isAISession)
        XCTAssertEqual(liveTarget.liveSessionID, live1.id)
        XCTAssertEqual(liveTarget.discoveredID, liveInboxItem.id)
        XCTAssertEqual(liveTarget.id, liveInboxItem.id)

        let matchedFromLive = AgentsDashboardView.matchingLiveSessionIDs(for: liveTarget, in: manager.sessions)
        XCTAssertEqual(Set(matchedFromLive), Set([live1.id, live2.id]))
        XCTAssertFalse(matchedFromLive.contains(liveOther.id))

        // 2. Remote (non-cached) AI inbox item produces a KillTarget with nil liveSessionID, yet still matches live tabs by hostID + sessionName.
        let remoteInboxItem = makeItem(
            hostID: hostA,
            hostLabel: "mac-mini",
            sessionName: "termapp-ai-claude-repo",
            status: .idle,
            isLive: false,
            isCached: false
        )
        let remoteTarget = AgentsDashboardView.KillTarget(inboxItem: remoteInboxItem)
        XCTAssertNil(remoteTarget.liveSessionID)
        XCTAssertTrue(remoteTarget.isAISession)
        XCTAssertEqual(remoteTarget.id, remoteInboxItem.id)
        let matchedFromRemote = AgentsDashboardView.matchingLiveSessionIDs(for: remoteTarget, in: manager.sessions)
        XCTAssertEqual(Set(matchedFromRemote), Set([live1.id, live2.id]))

        // 3. Discovered non-AI tmux session preserves isAISession == false.
        let generalRemote = TMuxSessionHelper.RemoteAISession(
            sessionName: "ops-shell",
            agentSlug: "",
            projectSlug: "ops-shell",
            isAttached: false,
            windowCount: 1,
            isTermAppManaged: false,
            detectedCommand: "zsh"
        )
        let discovered = AgentsDashboardView.DiscoveredSession(
            hostID: hostA,
            hostLabel: "mac-mini",
            session: generalRemote,
            isCached: false
        )
        let generalTarget = AgentsDashboardView.KillTarget(discovered: discovered)
        XCTAssertEqual(generalTarget.hostID, hostA)
        XCTAssertEqual(generalTarget.sessionName, "ops-shell")
        XCTAssertFalse(generalTarget.isAISession)
        XCTAssertNil(generalTarget.liveSessionID)
        XCTAssertEqual(generalTarget.discoveredID, discovered.id)
        XCTAssertTrue(AgentsDashboardView.matchingLiveSessionIDs(for: generalTarget, in: manager.sessions).isEmpty)
    }

    func testShouldSkipRemoteTmuxKillForNonTmuxBackedLiveSessions() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostA = UUID()
        let manager = SessionManager(cacheDefaults: defaults)
        let claude = AIAgentDescriptor(builtIn: .claude)

        // 1. Single non-tmux-backed live AI session -> skip remote tmux kill.
        let stubNoTmux1 = InboxStubSession()
        let liveNoTmux1 = manager.open(
            hostID: hostA,
            title: "Claude · Direct",
            session: stubNoTmux1,
            bridge: SessionBridge(session: stubNoTmux1),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: "termapp-ai-claude-direct",
                workingDirectory: "~/direct",
                hostID: hostA,
                isTmuxBacked: false
            ),
            isTmuxBacked: false
        )

        // 2. Second tab matching the same non-tmux-backed session -> still skip remote tmux kill.
        let stubNoTmux2 = InboxStubSession()
        let liveNoTmux2 = manager.open(
            hostID: hostA,
            title: "Claude · Direct (2)",
            session: stubNoTmux2,
            bridge: SessionBridge(session: stubNoTmux2),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: "termapp-ai-claude-direct",
                workingDirectory: "~/direct",
                hostID: hostA,
                isTmuxBacked: false
            ),
            isTmuxBacked: false
        )

        // 3. Standard tmux-backed live AI session -> do NOT skip remote tmux kill.
        let stubTmux = InboxStubSession()
        let liveTmux = manager.open(
            hostID: hostA,
            title: "Claude · Tmux",
            session: stubTmux,
            bridge: SessionBridge(session: stubTmux),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: "termapp-ai-claude-tmux",
                workingDirectory: "~/tmux",
                hostID: hostA,
                isTmuxBacked: true
            ),
            isTmuxBacked: true
        )

        defer {
            manager.close(liveNoTmux1.id)
            manager.close(liveNoTmux2.id)
            manager.close(liveTmux.id)
        }

        let directTarget = AgentsDashboardView.KillTarget(
            hostID: hostA,
            hostLabel: "linux-no-tmux",
            sessionName: "termapp-ai-claude-direct",
            isAISession: true,
            liveSessionID: liveNoTmux1.id
        )
        XCTAssertTrue(AgentsDashboardView.shouldSkipRemoteTmuxKill(for: directTarget, in: manager.sessions))

        let tmuxTarget = AgentsDashboardView.KillTarget(
            hostID: hostA,
            hostLabel: "mac-mini",
            sessionName: "termapp-ai-claude-tmux",
            isAISession: true,
            liveSessionID: liveTmux.id
        )
        XCTAssertFalse(AgentsDashboardView.shouldSkipRemoteTmuxKill(for: tmuxTarget, in: manager.sessions))

        // Remote-only target with no matching live sessions -> must execute remote tmux kill.
        let remoteOnlyTarget = AgentsDashboardView.KillTarget(
            hostID: hostA,
            hostLabel: "mac-mini",
            sessionName: "termapp-ai-claude-detached",
            isAISession: true
        )
        XCTAssertFalse(AgentsDashboardView.shouldSkipRemoteTmuxKill(for: remoteOnlyTarget, in: manager.sessions))

        // Mixed matching sessions (one tmux-backed, one not) -> must NOT skip remote tmux kill.
        let stubMixed = InboxStubSession()
        let liveMixed = manager.open(
            hostID: hostA,
            title: "Claude · Direct (tmux)",
            session: stubMixed,
            bridge: SessionBridge(session: stubMixed),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: "termapp-ai-claude-direct",
                workingDirectory: "~/direct",
                hostID: hostA,
                isTmuxBacked: true
            ),
            isTmuxBacked: true
        )
        defer { manager.close(liveMixed.id) }
        XCTAssertFalse(AgentsDashboardView.shouldSkipRemoteTmuxKill(for: directTarget, in: manager.sessions))
    }

    func testEvaluatePeekScanResultPreservesRealTmuxMetadataAndNilActivity() {
        let hostID = UUID()
        let target = AgentHostTarget(
            id: hostID,
            label: "mac-mini-devbox",
            hostname: "devbox.local",
            authMethod: "key"
        )
        let createdEpoch = 1_700_000_100
        let activityEpoch = 1_700_000_900

        // Session 1 has full 8-field tmux metadata; session 2 uses legacy 3-field header (nil timestamps).
        let rawOutput = """
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-claude-ambertty\t/Users/dev/ambertty\tclaude\t2\t1\t3\t\(createdEpoch)\t\(activityEpoch)
        ⠋ Implementing fixes...
        (esc to interrupt)
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-codex-legacy\t/Users/dev/legacy\tcodex
        > Ready
        \(TMuxSessionHelper.peekSessionEndMarker)
        """

        let outcome = AgentsDashboardView.evaluatePeekScanResult(
            SSHExecResult(stdout: rawOutput, stderr: "", exitCode: 0),
            target: target,
            knownCommands: [:]
        )

        XCTAssertNotNil(outcome)
        XCTAssertEqual(outcome?.sessions.count, 2)

        let rich = outcome?.sessions.first { $0.sessionName == "termapp-ai-claude-ambertty" }
        XCTAssertEqual(rich?.isAttached, true)
        XCTAssertEqual(rich?.windowCount, 3)
        XCTAssertEqual(rich?.paneCount, 2)
        XCTAssertEqual(rich?.createdAt, Date(timeIntervalSince1970: TimeInterval(createdEpoch)))
        XCTAssertEqual(rich?.lastActivityAt, Date(timeIntervalSince1970: TimeInterval(activityEpoch)))

        let legacy = outcome?.sessions.first { $0.sessionName == "termapp-ai-codex-legacy" }
        XCTAssertEqual(legacy?.isAttached, false)
        XCTAssertEqual(legacy?.windowCount, 1)
        XCTAssertEqual(legacy?.paneCount, 1)
        XCTAssertNil(legacy?.createdAt)
        XCTAssertNil(legacy?.lastActivityAt, "evaluatePeekScanResult must not substitute Date() when entry.lastActivityAt is nil")
    }

    func testEvaluatePeekScanResultSmartDetectsNonManagedAISessionsAndIgnoresPlainShells() {
        let hostID = UUID()
        let target = AgentHostTarget(
            id: hostID,
            label: "mac-mini-devbox",
            hostname: "devbox.local",
            authMethod: "key"
        )
        let createdEpoch = 1_700_000_100
        let activityEpoch = 1_700_000_900

        let rawOutput = """
        \(TMuxSessionHelper.peekSessionBeginMarker)dev-work\t/Users/dev/ambertty\tnode\t1\t1\t1\t\(createdEpoch)\t\(activityEpoch)\t✳ Claude Code
        > Ready for your next prompt
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)sprint-2\t/Users/dev/api\t2.1.45\t1\t0\t1\t\(createdEpoch)\t\(activityEpoch)\t
        Claude Code v2.1.45 · shift+tab to cycle
        > Ready
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)ops-shell\t/Users/dev/infra\tzsh\t1\t0\t1\t\(createdEpoch)\t\(activityEpoch)\tdev@mac-mini: ~/infra
        dev@mac-mini ~/infra % ls -la
        total 16
        \(TMuxSessionHelper.peekSessionEndMarker)
        """

        let outcome = AgentsDashboardView.evaluatePeekScanResult(
            SSHExecResult(stdout: rawOutput, stderr: "", exitCode: 0),
            target: target,
            knownCommands: [:]
        )

        XCTAssertNotNil(outcome)
        XCTAssertEqual(outcome?.sessions.count, 3)

        let nodeClaude = outcome?.sessions.first { $0.sessionName == "dev-work" }
        XCTAssertEqual(nodeClaude?.agentSlug, "claude")
        XCTAssertEqual(nodeClaude?.isAISession, true)
        XCTAssertEqual(nodeClaude?.isTermAppManaged, false)

        let semverClaude = outcome?.sessions.first { $0.sessionName == "sprint-2" }
        XCTAssertEqual(semverClaude?.agentSlug, "claude")
        XCTAssertEqual(semverClaude?.isAISession, true)
        XCTAssertEqual(semverClaude?.isTermAppManaged, false)

        let plainShell = outcome?.sessions.first { $0.sessionName == "ops-shell" }
        XCTAssertEqual(plainShell?.agentSlug, "")
        XCTAssertEqual(plainShell?.isAISession, false)
        XCTAssertEqual(plainShell?.isTermAppManaged, false)
    }

    func testEmptyPreviewReadAcknowledgmentDoesNotSuppressFutureDoneAfterWorkingOrBlocked() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        XCTAssertTrue(AgentInboxReducer.shouldClearReadState(for: .working))
        XCTAssertTrue(AgentInboxReducer.shouldClearReadState(for: .blocked))
        XCTAssertFalse(AgentInboxReducer.shouldClearReadState(for: .done))
        XCTAssertFalse(AgentInboxReducer.shouldClearReadState(for: .idle))

        let hostID = UUID()
        let sessionName = "termapp-ai-claude-repo"
        let ackDate = Date(timeIntervalSince1970: 1_700_005_000)

        // Seed cache with a `.done` session that was open in-app and acknowledged while preview was empty (lastPreviewHash == nil).
        let initialCached = CachedAISession(
            hostID: hostID,
            hostLabel: "devbox",
            sessionName: sessionName,
            agentSlug: "claude",
            projectSlug: "repo",
            lastSeenAt: ackDate,
            wasOpenInApp: true,
            lastInboxStatus: .done,
            previewSnippet: nil,
            acknowledgedAt: ackDate,
            lastPreviewHash: nil
        )
        AISessionCacheStore.upsert(initialCached, defaults: defaults)

        let remoteSession = TMuxSessionHelper.RemoteAISession(
            sessionName: sessionName,
            agentSlug: "claude",
            projectSlug: "repo",
            isAttached: true,
            windowCount: 1,
            createdAt: ackDate,
            lastActivityAt: ackDate,
            currentPath: "/Users/dev/repo",
            isTermAppManaged: true,
            detectedCommand: "claude"
        )

        // 1. While still on the same `.done` turn with empty preview, acknowledgment demotes it to `.idle`.
        let sameDoneOutcome = AgentsDashboardView.HostScanOutcome(
            hostID: hostID,
            hostLabel: "devbox",
            sessions: [remoteSession],
            status: .ok(sessionCount: 1),
            peeksBySessionName: [
                sessionName: AgentPanePeekResult(status: .done, previewLines: [], blockedPrompt: nil)
            ]
        )
        let firstPass = AgentsDashboardView.applyScanOutcomes([sameDoneOutcome], cacheDefaults: defaults)
        XCTAssertEqual(firstPass.first?.inboxStatus, .idle)
        XCTAssertEqual(firstPass.first?.acknowledgedAt, ackDate)

        // 2. Session starts new work (`.working`) -> read state must be cleared in both DiscoveredSession and AISessionCacheStore,
        //    while preserving `wasOpenInApp == true`.
        let workingOutcome = AgentsDashboardView.HostScanOutcome(
            hostID: hostID,
            hostLabel: "devbox",
            sessions: [remoteSession],
            status: .ok(sessionCount: 1),
            peeksBySessionName: [
                sessionName: AgentPanePeekResult(status: .working, previewLines: ["⠋ Working..."], blockedPrompt: nil)
            ]
        )
        let workingPass = AgentsDashboardView.applyScanOutcomes([workingOutcome], cacheDefaults: defaults)
        XCTAssertEqual(workingPass.first?.inboxStatus, .working)
        XCTAssertNil(workingPass.first?.acknowledgedAt)
        XCTAssertNil(workingPass.first?.lastPreviewHash)

        let cachedAfterWorking = AISessionCacheStore.load(defaults: defaults).first { $0.sessionName == sessionName }
        XCTAssertNil(cachedAfterWorking?.acknowledgedAt)
        XCTAssertNil(cachedAfterWorking?.lastPreviewHash)
        XCTAssertEqual(cachedAfterWorking?.wasOpenInApp, true)

        // 3. Subsequent `.done` with empty preview must show `.done` (NOT suppressed to `.idle`).
        let nextDonePass = AgentsDashboardView.applyScanOutcomes([sameDoneOutcome], cacheDefaults: defaults)
        XCTAssertEqual(nextDonePass.first?.inboxStatus, .done)
        XCTAssertNil(nextDonePass.first?.acknowledgedAt)

        // 4. Repeat with `.blocked` transition after an empty-preview acknowledgment.
        AISessionCacheStore.markAcknowledged(
            hostID: hostID,
            sessionName: sessionName,
            previewSnippet: nil,
            at: ackDate,
            defaults: defaults
        )
        let blockedOutcome = AgentsDashboardView.HostScanOutcome(
            hostID: hostID,
            hostLabel: "devbox",
            sessions: [remoteSession],
            status: .ok(sessionCount: 1),
            peeksBySessionName: [
                sessionName: AgentPanePeekResult(
                    status: .blocked,
                    previewLines: ["Do you want to proceed? [y/n]"],
                    blockedPrompt: "Do you want to proceed? [y/n]"
                )
            ]
        )
        let blockedPass = AgentsDashboardView.applyScanOutcomes([blockedOutcome], cacheDefaults: defaults)
        XCTAssertEqual(blockedPass.first?.inboxStatus, .blocked)
        XCTAssertNil(blockedPass.first?.acknowledgedAt)

        let doneAfterBlocked = AgentsDashboardView.applyScanOutcomes([sameDoneOutcome], cacheDefaults: defaults)
        XCTAssertEqual(doneAfterBlocked.first?.inboxStatus, .done)
    }

    // MARK: - Post-Kill Verification

    func testSurvivingKillErrorMessageDetectsLiveSurvivorAndIgnoresGoneOrCached() {
        let hostA = UUID()
        let hostB = UUID()
        let sessionName = "termapp-ai-claude-repo"
        let target = AgentsDashboardView.KillTarget(
            hostID: hostA,
            hostLabel: "mac-mini",
            sessionName: sessionName,
            isAISession: true
        )

        let matchingRemote = TMuxSessionHelper.RemoteAISession(
            sessionName: sessionName,
            agentSlug: "claude",
            projectSlug: "repo",
            isAttached: false,
            windowCount: 1,
            isTermAppManaged: true,
            detectedCommand: "claude"
        )
        let otherRemote = TMuxSessionHelper.RemoteAISession(
            sessionName: "termapp-ai-codex-other",
            agentSlug: "codex",
            projectSlug: "other",
            isAttached: false,
            windowCount: 1,
            isTermAppManaged: true,
            detectedCommand: "codex"
        )

        // 1. Session gone (empty list or only unrelated sessions / different host) -> nil.
        XCTAssertNil(
            AgentsDashboardView.survivingKillErrorMessage(
                for: target,
                in: [],
                remoteOutput: ""
            )
        )
        let unrelatedSessions = [
            AgentsDashboardView.DiscoveredSession(
                hostID: hostA,
                hostLabel: "mac-mini",
                session: otherRemote,
                isCached: false
            ),
            AgentsDashboardView.DiscoveredSession(
                hostID: hostB,
                hostLabel: "linux-box",
                session: matchingRemote,
                isCached: false
            ),
        ]
        XCTAssertNil(
            AgentsDashboardView.survivingKillErrorMessage(
                for: target,
                in: unrelatedSessions,
                remoteOutput: "can't find session"
            )
        )

        // 2. Matching session is only cached -> nil.
        let cachedOnly = [
            AgentsDashboardView.DiscoveredSession(
                hostID: hostA,
                hostLabel: "mac-mini",
                session: matchingRemote,
                isCached: true
            ),
        ]
        XCTAssertNil(
            AgentsDashboardView.survivingKillErrorMessage(
                for: target,
                in: cachedOnly,
                remoteOutput: ""
            )
        )

        // 3. Non-cached matching session survives rescan without remoteOutput.
        let liveSurvivor = [
            AgentsDashboardView.DiscoveredSession(
                hostID: hostA,
                hostLabel: "mac-mini",
                session: matchingRemote,
                isCached: false
            ),
        ]
        XCTAssertEqual(
            AgentsDashboardView.survivingKillErrorMessage(
                for: target,
                in: liveSurvivor,
                remoteOutput: "   \n  "
            ),
            "Session \"termapp-ai-claude-repo\" is still running on mac-mini."
        )

        // 4. Non-cached matching session survives rescan with remoteOutput.
        XCTAssertEqual(
            AgentsDashboardView.survivingKillErrorMessage(
                for: target,
                in: liveSurvivor,
                remoteOutput: "  can't find session: termapp-ai-claude-repo\n"
            ),
            "Session \"termapp-ai-claude-repo\" is still running on mac-mini: can't find session: termapp-ai-claude-repo"
        )
    }
}

private final class InboxStubSession: Session, Sendable {
    let output: AsyncStream<Data> = AsyncStream { _ in }
    let state: AsyncStream<SessionState> = AsyncStream { _ in }

    private let recorded = OSAllocatedUnfairLock(initialState: [Data]())

    func connect(verifyHostKey: @Sendable (HostKey) async -> HostKeyDecision) async throws {}

    func write(_ data: Data) async throws {
        recorded.withLock { $0.append(data) }
    }

    func resize(cols: Int, rows: Int) async throws {}
    func close() async {}

    func waitForWrites(count expectedCount: Int, timeoutSeconds: TimeInterval) async -> [Data] {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let snapshot = recorded.withLock { $0 }
            if snapshot.count >= expectedCount {
                return snapshot
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return recorded.withLock { $0 }
    }
}
