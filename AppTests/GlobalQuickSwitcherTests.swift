import Foundation
import SSHKit
import Store
import SwiftUI
import TermUI
import UIKit
import XCTest
@testable import TermApp

@MainActor
final class GlobalQuickSwitcherTests: XCTestCase {
    private func makeIsolatedDefaults(prefix: String) -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "com.peculiarengineer.termapp.tests.quickswitcher.\(prefix).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    // MARK: - Style Tokens, Notification & Presentation Gating

    func testSmokedCarbonStyleTokensNotificationAndPresentationGate() throws {
        let darkStyle = GlobalQuickSwitcherStyle(theme: .appleProDark)
        XCTAssertTrue(darkStyle.isDark)
        XCTAssertEqual(try hexRGB(of: darkStyle.canvasBackground), "#0C0E11")
        XCTAssertEqual(try hexRGB(of: darkStyle.cardSurface), "#13161B")
        XCTAssertEqual(try hexRGB(of: darkStyle.hairlineBorder), "#242933")

        let lightStyle = GlobalQuickSwitcherStyle(theme: .light)
        XCTAssertFalse(lightStyle.isDark)
        XCTAssertNotEqual(try hexRGB(of: lightStyle.canvasBackground), "#0C0E11")
        XCTAssertEqual(try alphaChannel(of: lightStyle.cardSurface, style: .light), 1.0, accuracy: 0.001)
        XCTAssertNotEqual(try hexRGB(of: lightStyle.cardSurface, style: .light), "#0C0E11")

        // Working uses green (mintSignal) and Done uses blue (blueSignal) to match AgentsDashboardView.
        XCTAssertEqual(
            try hexRGB(of: GlobalQuickSwitcherView.agentStatusColor(for: .working, style: darkStyle)),
            try hexRGB(of: darkStyle.mintSignal)
        )
        XCTAssertEqual(
            try hexRGB(of: GlobalQuickSwitcherView.agentStatusColor(for: .done, style: darkStyle)),
            try hexRGB(of: darkStyle.blueSignal)
        )

        XCTAssertEqual(
            Notification.Name.termPresentGlobalQuickSwitcher.rawValue,
            "TermAppPresentGlobalQuickSwitcher"
        )

        XCTAssertTrue(RootView.canPresentQuickSwitcher(showingWelcome: false, isAppLocked: false))
        XCTAssertFalse(RootView.canPresentQuickSwitcher(showingWelcome: true, isAppLocked: false))
        XCTAssertFalse(RootView.canPresentQuickSwitcher(showingWelcome: false, isAppLocked: true))
        XCTAssertFalse(RootView.canPresentQuickSwitcher(showingWelcome: true, isAppLocked: true))
    }

    // MARK: - Empty Query Aggregation & Ordering

    func testEmptyQueryAggregatesAllSixCategoriesWithPriorityOrdering() {
        let hostA = UUID()
        let hostB = UUID()
        let hostC = UUID()
        let sessionBg = GlobalQuickSwitcherSessionEntry(
            id: UUID(),
            hostID: hostA,
            title: "Alpha Shell",
            subtitle: "ops@alpha · ssh",
            connectionStatus: .connected,
            isVisible: false,
            focusRank: 2
        )
        let sessionVisible = GlobalQuickSwitcherSessionEntry(
            id: UUID(),
            hostID: hostB,
            title: "Zulu Shell",
            subtitle: "ops@zulu · ssh",
            connectionStatus: .connected,
            isVisible: true,
            focusRank: 1
        )

        let idleAgent = GlobalQuickSwitcherAgentEntry(
            hostID: hostA,
            hostLabel: "Alpha",
            sessionName: "termapp-ai-aider-docs",
            agentSlug: "aider",
            agentName: "Aider",
            projectSlug: "docs",
            status: .idle
        )
        let workingCachedAgent = GlobalQuickSwitcherAgentEntry(
            hostID: hostB,
            hostLabel: "Beta",
            sessionName: "termapp-ai-codex-core",
            agentSlug: "codex",
            agentName: "Codex",
            projectSlug: "core",
            status: .working
        )
        let waitingLiveAgent = GlobalQuickSwitcherAgentEntry(
            hostID: hostC,
            hostLabel: "Gamma",
            sessionName: "termapp-ai-claude-app",
            agentSlug: "claude",
            agentName: "Claude Code",
            projectSlug: "app",
            status: .blocked,
            blockedPrompt: "Allow bash command? [y/n]",
            liveSessionID: UUID()
        )

        let unpinnedHost = GlobalQuickSwitcherHostEntry(
            id: hostC,
            label: "Charlie Server",
            hostname: "charlie.internal",
            username: "deploy"
        )
        let pinnedHost = GlobalQuickSwitcherHostEntry(
            id: hostB,
            label: "Pinned Bastion",
            hostname: "bastion.internal",
            username: "ops",
            isPinned: true
        )
        let openHost = GlobalQuickSwitcherHostEntry(
            id: hostA,
            label: "Zeta Active",
            hostname: "zeta.internal",
            username: "ops",
            openSessionID: sessionBg.id,
            connectionStatus: .connected
        )

        let vnc = GlobalQuickSwitcherVNCEntry(
            connection: VNCSavedConnection(
                label: "Mac Studio",
                hostname: "127.0.0.1",
                port: 5900,
                sshTunnelHostID: hostB
            ),
            tunnelHostLabel: "Pinned Bastion"
        )

        let snippet = CommandSnippet(name: "Git Status", command: "git status")

        let inputs = GlobalQuickSwitcherInputs(
            openSessions: [sessionBg, sessionVisible],
            agentSessions: [idleAgent, workingCachedAgent, waitingLiveAgent],
            savedHosts: [unpinnedHost, pinnedHost, openHost],
            savedVNCs: [vnc],
            snippets: [snippet]
        )

        let results = GlobalQuickSwitcherEngine.reduce(query: "   ", inputs: inputs)
        XCTAssertNil(results.quickConnect)
        XCTAssertEqual(
            results.groups.map(\.category),
            [.openSessions, .agentSessions, .savedHosts, .savedVNCs, .snippets, .sections]
        )

        // Visible terminal session ranks ahead of background terminal session.
        XCTAssertEqual(results.openSessions.map(\.id), [sessionVisible.id, sessionBg.id])

        // Waiting (blocked) ranks first, then Working, then Idle.
        XCTAssertEqual(
            results.agentSessions.map(\.sessionName),
            ["termapp-ai-claude-app", "termapp-ai-codex-core", "termapp-ai-aider-docs"]
        )

        // Open host ranks first, then pinned host, then alphabetical unpinned host.
        XCTAssertEqual(results.savedHosts.map(\.id), [openHost.id, pinnedHost.id, unpinnedHost.id])

        XCTAssertEqual(results.savedVNCs.first?.subtitle, "127.0.0.1:5900 · via Pinned Bastion")
        XCTAssertEqual(results.snippets, [snippet])
        XCTAssertEqual(
            results.sections.map(\.title),
            ["Go to Hosts", "Go to Agents", "Go to Cloud", "Go to Keys", "Go to Settings"]
        )
        XCTAssertEqual(results.totalCount, 2 + 3 + 3 + 1 + 1 + 5)
    }

    // MARK: - LiveSession & AISessionCacheStore Snapshot Integration

    func testMakeInputsDeduplicatesLiveAndCachedAgentsAndBuildsDeepLinks() {
        let (cacheDefaults, cleanupCache) = makeIsolatedDefaults(prefix: "cache")
        let (widgetDefaults, cleanupWidget) = makeIsolatedDefaults(prefix: "widget")
        defer {
            cleanupCache()
            cleanupWidget()
        }

        let prodHost = Host(
            label: "Prod Box",
            hostname: "prod.example.com",
            port: 2222,
            username: "ubuntu",
            tags: ["prod"]
        )
        let devHost = Host(
            label: "Dev Mac",
            hostname: "dev.tailnet.ts.net",
            username: "keith",
            tags: ["homelab"]
        )

        // Stale cached entry for the same (hostID, sessionName) as the live session below (should be deduplicated).
        AISessionCacheStore.upsert(
            CachedAISession(
                hostID: prodHost.id,
                hostLabel: "Prod Box",
                sessionName: "termapp-ai-claude-ambertty",
                agentSlug: "claude",
                projectSlug: "ambertty",
                currentPath: "~/ambertty",
                lastInboxStatus: .idle
            ),
            defaults: cacheDefaults
        )

        // Cached detached working session on Dev Mac.
        AISessionCacheStore.upsert(
            CachedAISession(
                hostID: devHost.id,
                hostLabel: "Dev Mac",
                sessionName: "termapp-ai-codex-backend",
                agentSlug: "codex",
                projectSlug: "backend",
                currentPath: "~/backend",
                wasOpenInApp: true,
                lastInboxStatus: .working
            ),
            defaults: cacheDefaults
        )

        // Cached acknowledged `.done` session (should demote effective status to `.idle`).
        let doneSnippet = "All 42 tests passed."
        let ackDate = Date(timeIntervalSince1970: 1_760_000_000)
        AISessionCacheStore.upsert(
            CachedAISession(
                hostID: devHost.id,
                hostLabel: "Dev Mac",
                sessionName: "termapp-ai-aider-scripts",
                agentSlug: "aider",
                projectSlug: "scripts",
                currentPath: "~/scripts",
                lastSeenAt: ackDate,
                lastInboxStatus: .done,
                previewSnippet: doneSnippet,
                acknowledgedAt: ackDate,
                lastPreviewHash: AISessionCacheStore.previewHash(for: doneSnippet)
            ),
            defaults: cacheDefaults
        )

        let manager = SessionManager(cacheDefaults: cacheDefaults, widgetDefaults: widgetDefaults)

        let plainStub = QuickSwitcherStubSession()
        let plainLive = manager.open(
            hostID: prodHost.id,
            title: "Prod Box",
            session: plainStub,
            bridge: SessionBridge(session: plainStub)
        )

        let aiStub = QuickSwitcherStubSession()
        let claudeDescriptor = AIAgentDescriptor(builtIn: .claude)
        let aiLive = manager.open(
            hostID: prodHost.id,
            title: "Claude Code · Prod Box",
            session: aiStub,
            bridge: SessionBridge(session: aiStub),
            aiAgentContext: AIAgentLaunchContext(
                agent: claudeDescriptor,
                sessionName: "termapp-ai-claude-ambertty",
                workingDirectory: "~/ambertty",
                hostID: prodHost.id
            )
        )
        aiLive.agentActivityState = .waitingForApproval(prompt: "Run migration? (y/n)")

        let vnc = VNCSavedConnection(label: "Studio Screen", hostname: "10.0.0.15", port: 5900)
        let snippets = SnippetStore.starterSnippets

        let inputs = GlobalQuickSwitcherEngine.makeInputs(
            liveSessions: manager.sessions,
            cachedAISessions: AISessionCacheStore.load(defaults: cacheDefaults),
            hosts: [prodHost, devHost],
            pinnedHostIDs: [devHost.id],
            vncConnections: [vnc],
            snippets: snippets
        )

        // Plain terminal session appears in openSessions; live AI session is in agentSessions (not duplicated).
        XCTAssertEqual(inputs.openSessions.map(\.id), [plainLive.id])
        XCTAssertEqual(inputs.allSessionsForSnippets.count, 2)
        XCTAssertEqual(inputs.agentSessions.count, 3)

        let results = GlobalQuickSwitcherEngine.reduce(query: "", inputs: inputs)
        XCTAssertEqual(results.agentSessions.map(\.status), [.blocked, .working, .idle])

        // Live AI session routes via .focusSession; cached resumable AI session routes via .launchAgent.
        XCTAssertEqual(results.agentSessions[0].deepLink, .focusSession(sessionID: aiLive.id))
        XCTAssertEqual(
            results.agentSessions[1].deepLink,
            .launchAgent(
                hostID: devHost.id,
                agentSlug: "codex",
                sessionName: "termapp-ai-codex-backend"
            )
        )

        // Saved host with an open session exposes openSessionID & endpoint port formatting.
        let prodEntry = try? XCTUnwrap(results.savedHosts.first(where: { $0.id == prodHost.id }))
        XCTAssertEqual(prodEntry?.openSessionID, plainLive.id)
        XCTAssertEqual(prodEntry?.endpointSummary, "ubuntu@prod.example.com:2222")
    }

    // MARK: - Ad-Hoc `user@host` Quick Connect

    func testAdHocQuickConnectParsesAndPinsAtTopOfResults() {
        let inputs = GlobalQuickSwitcherInputs(
            savedHosts: [
                GlobalQuickSwitcherHostEntry(
                    id: UUID(),
                    label: "Prod",
                    hostname: "192.168.1.10",
                    username: "ubuntu"
                )
            ]
        )

        let simple = GlobalQuickSwitcherEngine.reduce(query: "ubuntu@192.168.1.42", inputs: inputs)
        XCTAssertEqual(
            simple.quickConnect,
            QuickConnectTarget(user: "ubuntu", host: "192.168.1.42", port: 22)
        )
        XCTAssertEqual(
            simple.flattenedItems.first,
            .quickConnect(QuickConnectTarget(user: "ubuntu", host: "192.168.1.42", port: 22))
        )

        let sshFlag = GlobalQuickSwitcherEngine.reduce(query: "ssh root@10.0.1.9 -p 2202", inputs: inputs)
        XCTAssertEqual(
            sshFlag.quickConnect,
            QuickConnectTarget(user: "root", host: "10.0.1.9", port: 2202)
        )
        XCTAssertEqual(
            sshFlag.flattenedItems.first,
            .quickConnect(QuickConnectTarget(user: "root", host: "10.0.1.9", port: 2202))
        )
    }

    // MARK: - Real-Time Fuzzy & Substring Search Ranking

    func testFuzzyAndSubstringSearchRanksRelevantItemsToTop() {
        let hostID = UUID()
        let openSession = GlobalQuickSwitcherSessionEntry(
            id: UUID(),
            hostID: hostID,
            title: "Staging Logs",
            subtitle: "ops@staging.internal · ssh"
        )
        let waitingAgent = GlobalQuickSwitcherAgentEntry(
            hostID: hostID,
            hostLabel: "Build Box",
            sessionName: "termapp-ai-claude-payments",
            agentSlug: "claude",
            agentName: "Claude Code",
            projectSlug: "payments",
            status: .blocked,
            blockedPrompt: "Approve Stripe webhook test?"
        )
        let idleAgent = GlobalQuickSwitcherAgentEntry(
            hostID: hostID,
            hostLabel: "Build Box",
            sessionName: "termapp-ai-claude-archive",
            agentSlug: "claude",
            agentName: "Claude Code",
            projectSlug: "archive",
            status: .idle
        )
        let savedHost = GlobalQuickSwitcherHostEntry(
            id: hostID,
            label: "Prod Bastion",
            hostname: "bastion.prod.acme.io",
            username: "ops",
            tags: ["production", "k8s"]
        )
        let savedVNC = GlobalQuickSwitcherVNCEntry(
            connection: VNCSavedConnection(
                label: "Mini Desktop",
                hostname: "mini.local",
                port: 5900
            )
        )

        let inputs = GlobalQuickSwitcherInputs(
            openSessions: [openSession],
            agentSessions: [idleAgent, waitingAgent],
            savedHosts: [savedHost],
            savedVNCs: [savedVNC],
            snippets: SnippetStore.starterSnippets
        )

        // App section exact/phrase search promotes `Go to Keys` to index 0.
        let keysResults = GlobalQuickSwitcherEngine.reduce(query: "Go to Keys", inputs: inputs)
        XCTAssertEqual(keysResults.flattenedItems.first, .section(.keys))

        // Word-initial fuzzy acronym "gth" matches "Go to Hosts".
        let acronymResults = GlobalQuickSwitcherEngine.reduce(query: "gth", inputs: inputs)
        XCTAssertTrue(acronymResults.sections.contains(.hosts))

        // Command snippet query promotes Docker PS to index 0.
        let snippetResults = GlobalQuickSwitcherEngine.reduce(query: "docker ps", inputs: inputs)
        if case .snippet(let topSnippet)? = snippetResults.flattenedItems.first {
            XCTAssertEqual(topSnippet.command, "docker ps")
        } else {
            XCTFail("Expected Docker PS snippet at top, got \(String(describing: snippetResults.flattenedItems.first))")
        }

        // Status keyword "waiting" surfaces blocked AI agent first.
        let waitingResults = GlobalQuickSwitcherEngine.reduce(query: "waiting", inputs: inputs)
        XCTAssertEqual(waitingResults.agentSessions.first?.sessionName, "termapp-ai-claude-payments")
        XCTAssertEqual(waitingResults.flattenedItems.first, .agentSession(waitingAgent))

        // Querying "claude" ranks the Waiting Claude agent ahead of the Idle Claude agent.
        let claudeResults = GlobalQuickSwitcherEngine.reduce(query: "claude", inputs: inputs)
        XCTAssertEqual(
            claudeResults.agentSessions.map(\.sessionName),
            ["termapp-ai-claude-payments", "termapp-ai-claude-archive"]
        )

        // Tag search finds saved SSH host.
        let tagResults = GlobalQuickSwitcherEngine.reduce(query: "k8s", inputs: inputs)
        XCTAssertEqual(tagResults.savedHosts.map(\.id), [savedHost.id])

        // VNC search promotes Mini Desktop.
        let vncResults = GlobalQuickSwitcherEngine.reduce(query: "mini.local", inputs: inputs)
        XCTAssertEqual(vncResults.flattenedItems.first, .savedVNC(savedVNC))

        // Unmatched query yields clean empty results.
        let noMatch = GlobalQuickSwitcherEngine.reduce(query: "zzzz-no-such-target-999", inputs: inputs)
        XCTAssertTrue(noMatch.isEmpty)
        XCTAssertEqual(noMatch.totalCount, 0)
    }

    // MARK: - Keyboard Arrow Navigation & Snippet Routing

    func testKeyboardSelectionSteppingWrapsAroundAndHandlesEmptyList() {
        XCTAssertEqual(GlobalQuickSwitcherEngine.moveSelection(currentIndex: 0, delta: 1, itemCount: 0), 0)
        XCTAssertEqual(GlobalQuickSwitcherEngine.moveSelection(currentIndex: 0, delta: -1, itemCount: 0), 0)

        XCTAssertEqual(GlobalQuickSwitcherEngine.moveSelection(currentIndex: 0, delta: 1, itemCount: 4), 1)
        XCTAssertEqual(GlobalQuickSwitcherEngine.moveSelection(currentIndex: 3, delta: 1, itemCount: 4), 0)
        XCTAssertEqual(GlobalQuickSwitcherEngine.moveSelection(currentIndex: 0, delta: -1, itemCount: 4), 3)
        XCTAssertEqual(GlobalQuickSwitcherEngine.moveSelection(currentIndex: 99, delta: -1, itemCount: 4), 2)
    }

    func testSnippetDispositionPrefersVisibleOrLastFocusedConnectedSessionAndFallsBackToClipboard() {
        let hostID = UUID()
        let snippet = CommandSnippet(name: "Disk Usage", command: "df -h", appendNewline: true)

        let disconnected = GlobalQuickSwitcherSessionEntry(
            id: UUID(),
            hostID: hostID,
            title: "Offline Box",
            subtitle: "ops@offline · ssh",
            connectionStatus: .disconnected,
            isVisible: true,
            focusRank: 50
        )

        // When no session is connected, copies command to clipboard.
        XCTAssertEqual(
            GlobalQuickSwitcherEngine.snippetDisposition(for: snippet, sessions: []),
            .copyToClipboard(command: "df -h")
        )
        XCTAssertEqual(
            GlobalQuickSwitcherEngine.snippetDisposition(for: snippet, sessions: [disconnected]),
            .copyToClipboard(command: "df -h")
        )

        let backgroundA = GlobalQuickSwitcherSessionEntry(
            id: UUID(),
            hostID: hostID,
            title: "Background A",
            subtitle: "ops@a · ssh",
            connectionStatus: .connected,
            isVisible: false,
            focusRank: 3
        )
        let backgroundB = GlobalQuickSwitcherSessionEntry(
            id: UUID(),
            hostID: hostID,
            title: "Background B",
            subtitle: "ops@b · ssh",
            connectionStatus: .connected,
            isVisible: false,
            focusRank: 8
        )

        // Explicit lastFocusedSessionID wins when both connected sessions are in background.
        XCTAssertEqual(
            GlobalQuickSwitcherEngine.snippetDisposition(
                for: snippet,
                sessions: [backgroundA, backgroundB],
                lastFocusedSessionID: backgroundA.id
            ),
            .runInSession(
                sessionID: backgroundA.id,
                sessionTitle: "Background A",
                payloadBytes: Array("df -h\r".utf8)
            )
        )

        // Without lastFocusedSessionID, higher focusRank wins.
        XCTAssertEqual(
            GlobalQuickSwitcherEngine.snippetDisposition(
                for: snippet,
                sessions: [backgroundA, backgroundB],
                lastFocusedSessionID: nil
            ),
            .runInSession(
                sessionID: backgroundB.id,
                sessionTitle: "Background B",
                payloadBytes: Array("df -h\r".utf8)
            )
        )

        // Visible connected terminal always wins over background sessions.
        let visibleSession = GlobalQuickSwitcherSessionEntry(
            id: UUID(),
            hostID: hostID,
            title: "Active Pane",
            subtitle: "ops@active · ssh",
            connectionStatus: .connected,
            isVisible: true,
            focusRank: 1
        )
        XCTAssertEqual(
            GlobalQuickSwitcherEngine.snippetDisposition(
                for: snippet,
                sessions: [backgroundA, backgroundB, visibleSession],
                lastFocusedSessionID: backgroundA.id
            ),
            .runInSession(
                sessionID: visibleSession.id,
                sessionTitle: "Active Pane",
                payloadBytes: Array("df -h\r".utf8)
            )
        )
    }

    // MARK: - Helpers

    private func hexRGB(of color: Color, style: UIUserInterfaceStyle = .dark) throws -> String {
        let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
        return String(
            format: "#%02X%02X%02X",
            Int((r * 255.0).rounded()),
            Int((g * 255.0).rounded()),
            Int((b * 255.0).rounded())
        )
    }

    private func alphaChannel(of color: Color, style: UIUserInterfaceStyle) throws -> CGFloat {
        let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
        return a
    }
}

private final class QuickSwitcherStubSession: Session, @unchecked Sendable {
    let output: AsyncStream<Data> = AsyncStream { _ in }
    let state: AsyncStream<SessionState> = AsyncStream { _ in }

    func connect(verifyHostKey: @Sendable (HostKey) async -> HostKeyDecision) async throws {}
    func write(_ data: Data) async throws {}
    func resize(cols: Int, rows: Int) async throws {}
    func close() async {}
}
