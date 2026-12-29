import Foundation
import SSHKit
import Store
import XCTest
@testable import TermApp

@MainActor
final class AgentWorkspaceTests: XCTestCase {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "com.peculiarengineer.termapp.tests.agentworkspace.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }
    private func makeItem(
        hostID: UUID = UUID(),
        hostLabel: String = "mac-mini-devbox",
        sessionName: String,
        agentName: String = "Claude Code",
        projectSlug: String = "ambertty",
        currentPath: String? = "~/projects/ambertty",
        status: AgentInboxStatus,
        previewLines: [String] = ["Done."],
        isLive: Bool = false,
        isCached: Bool = false,
        lastActivityAt: Date? = Date(timeIntervalSince1970: 1_700_000_000),
        acknowledgedAt: Date? = nil,
        lastPreviewHash: String? = nil,
        workspaceNameOverride: String? = nil,
        paneCount: Int = 1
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
            currentPath: currentPath,
            status: status,
            previewLines: previewLines,
            blockedPrompt: status == .blocked ? "Allow Bash? [y/n]" : nil,
            lastActivityAt: lastActivityAt,
            source: isLive ? .live(sessionID: UUID()) : .remote(isCached: isCached),
            isConnected: !isCached,
            acknowledgedAt: acknowledgedAt,
            lastPreviewHash: lastPreviewHash,
            workspaceNameOverride: workspaceNameOverride,
            paneCount: paneCount
        )
    }

    // MARK: - Grouping Mode & Item Defaults

    func testGroupingModeCasesAndTitles() {
        XCTAssertEqual(AgentInboxGroupingMode.allCases, [.byPriority, .byWorkspace])
        XCTAssertEqual(AgentInboxGroupingMode.byPriority.id, "byPriority")
        XCTAssertEqual(AgentInboxGroupingMode.byWorkspace.id, "byWorkspace")
        XCTAssertEqual(AgentInboxGroupingMode.byPriority.title, "Priority")
        XCTAssertEqual(AgentInboxGroupingMode.byWorkspace.title, "Workspaces")
    }

    func testAgentInboxItemDefaultOptionalFields() {
        let item = AgentInboxItem(
            id: "id-1",
            hostID: UUID(),
            hostLabel: "devbox",
            sessionName: "s1",
            agentSlug: "claude",
            agentName: "Claude Code",
            agentSymbol: "sparkles",
            agentColorToken: "amber",
            projectSlug: "repo",
            currentPath: "/srv/repo",
            status: .done,
            previewLines: [],
            blockedPrompt: nil,
            lastActivityAt: nil,
            source: .remote(isCached: false),
            isConnected: true
        )
        XCTAssertNil(item.acknowledgedAt)
        XCTAssertNil(item.lastPreviewHash)
        XCTAssertNil(item.workspaceNameOverride)
        XCTAssertEqual(item.paneCount, 1)
    }

    // MARK: - Effective Read-State (Done -> Idle)

    func testEffectiveStatusDemotesDoneOnlyWhenAcknowledgedAndHashMatches() {
        let ackDate = Date(timeIntervalSince1970: 1_700_000_500)
        let snippet = "Implemented workspace grouping.\nAll 42 tests passed."
        let matchingHash = AISessionCacheStore.previewHash(for: snippet)

        // 1. Acknowledged .done with matching preview hash -> demoted to .idle
        XCTAssertEqual(
            AgentInboxReducer.effectiveStatus(
                rawStatus: .done,
                acknowledgedAt: ackDate,
                previewSnippet: snippet,
                lastPreviewHash: matchingHash
            ),
            .idle
        )

        // 2. Normalized whitespace/CRLF match still demotes to .idle
        XCTAssertEqual(
            AgentInboxReducer.effectiveStatus(
                rawStatus: .done,
                acknowledgedAt: ackDate,
                previewSnippet: "  Implemented workspace grouping.\r\nAll 42 tests passed.  \n",
                lastPreviewHash: matchingHash
            ),
            .idle
        )

        // 3. New output arrives (hash mismatch) -> bounces back to .done
        XCTAssertEqual(
            AgentInboxReducer.effectiveStatus(
                rawStatus: .done,
                acknowledgedAt: ackDate,
                previewSnippet: "Finished second task.",
                lastPreviewHash: matchingHash
            ),
            .done
        )

        // 4. Nil preview when acknowledged with nil hash -> demoted to .idle
        XCTAssertEqual(
            AgentInboxReducer.effectiveStatus(
                rawStatus: .done,
                acknowledgedAt: ackDate,
                previewSnippet: nil,
                lastPreviewHash: nil
            ),
            .idle
        )

        // 5. Unacknowledged .done stays .done even if hash happens to match
        XCTAssertEqual(
            AgentInboxReducer.effectiveStatus(
                rawStatus: .done,
                acknowledgedAt: nil,
                previewSnippet: snippet,
                lastPreviewHash: matchingHash
            ),
            .done
        )

        // 6. .blocked and .working are NEVER suppressed by acknowledgment
        XCTAssertEqual(
            AgentInboxReducer.effectiveStatus(
                rawStatus: .blocked,
                acknowledgedAt: ackDate,
                previewSnippet: snippet,
                lastPreviewHash: matchingHash
            ),
            .blocked
        )
        XCTAssertEqual(
            AgentInboxReducer.effectiveStatus(
                rawStatus: .working,
                acknowledgedAt: ackDate,
                previewSnippet: snippet,
                lastPreviewHash: matchingHash
            ),
            .working
        )

        // 7. .idle stays .idle
        XCTAssertEqual(
            AgentInboxReducer.effectiveStatus(
                rawStatus: .idle,
                acknowledgedAt: nil,
                previewSnippet: snippet,
                lastPreviewHash: nil
            ),
            .idle
        )
    }

    // MARK: - Workspace Grouping & Sorting

    func testGroupedWorkspacesTitlePrecedenceAndCaseInsensitiveMerge() {
        XCTAssertTrue(AgentInboxReducer.groupedWorkspaces(from: []).isEmpty)

        let items = [
            // workspaceNameOverride wins over currentPath and projectSlug
            makeItem(
                hostLabel: "host-a",
                sessionName: "s-override",
                projectSlug: "ignored-slug",
                currentPath: "/srv/ignored-path",
                status: .working,
                workspaceNameOverride: "Payments-API"
            ),
            // Case-insensitive match merges into same workspace group
            makeItem(
                hostLabel: "host-b",
                sessionName: "s-override-2",
                projectSlug: "payments-api",
                currentPath: "/home/dev/payments-api/",
                status: .done
            ),
            // Root "/" and home "~" fall back to projectSlug
            makeItem(
                hostLabel: "host-a",
                sessionName: "s-root-path",
                projectSlug: "cli-tools",
                currentPath: "/",
                status: .idle
            ),
            makeItem(
                hostLabel: "host-a",
                sessionName: "s-home-path",
                projectSlug: "cli-tools",
                currentPath: "~/",
                status: .done
            ),
            // Empty path and empty projectSlug fall back to hostLabel
            makeItem(
                hostLabel: "gpu-worker-1",
                sessionName: "s-host-fallback",
                projectSlug: "",
                currentPath: nil,
                status: .idle
            ),
        ]

        let groups = AgentInboxReducer.groupedWorkspaces(from: items)
        XCTAssertEqual(groups.count, 3)

        // Sorted by highestPriorityStatus: Payments-API (.working) > cli-tools (.done) > gpu-worker-1 (.idle)
        XCTAssertEqual(groups.map(\.id), ["payments-api", "cli-tools", "gpu-worker-1"])
        XCTAssertEqual(groups[0].title, "Payments-API")
        XCTAssertEqual(groups[0].subtitle, "host-a, host-b")
        XCTAssertEqual(groups[0].workingCount, 1)
        XCTAssertEqual(groups[0].doneCount, 1)
        XCTAssertEqual(groups[0].blockedCount, 0)
        XCTAssertEqual(groups[0].idleCount, 0)
        XCTAssertEqual(groups[0].highestPriorityStatus, .working)
        XCTAssertEqual(groups[0].items.map(\.sessionName), ["s-override", "s-override-2"])

        XCTAssertEqual(groups[1].title, "cli-tools")
        XCTAssertEqual(groups[1].subtitle, "host-a")
        XCTAssertEqual(groups[1].doneCount, 1)
        XCTAssertEqual(groups[1].idleCount, 1)
        XCTAssertEqual(groups[1].highestPriorityStatus, .done)
        XCTAssertEqual(groups[1].items.map(\.sessionName), ["s-home-path", "s-root-path"])

        XCTAssertEqual(groups[2].title, "gpu-worker-1")
        XCTAssertNil(groups[2].subtitle)
        XCTAssertEqual(groups[2].idleCount, 1)
        XCTAssertEqual(groups[2].highestPriorityStatus, .idle)
    }

    func testGroupedWorkspacesSortingByPriorityCountsAndTitle() {
        let items = [
            // Workspace "zeta": 2 blocked
            makeItem(sessionName: "z-b1", currentPath: "/srv/zeta", status: .blocked),
            makeItem(sessionName: "z-b2", currentPath: "/srv/zeta", status: .blocked),
            // Workspace "alpha": 1 blocked, 1 working
            makeItem(sessionName: "a-b1", currentPath: "/srv/alpha", status: .blocked),
            makeItem(sessionName: "a-w1", currentPath: "/srv/alpha", status: .working),
            // Workspace "beta": 1 blocked, 0 working
            makeItem(sessionName: "b-b1", currentPath: "/srv/beta", status: .blocked),
            // Workspace "gamma": 1 working, 2 done
            makeItem(sessionName: "g-w1", currentPath: "/srv/gamma", status: .working),
            makeItem(sessionName: "g-d1", currentPath: "/srv/gamma", status: .done),
            makeItem(sessionName: "g-d2", currentPath: "/srv/gamma", status: .done),
            // Workspace "delta": 1 working, 1 done
            makeItem(sessionName: "d-w1", currentPath: "/srv/delta", status: .working),
            makeItem(sessionName: "d-d1", currentPath: "/srv/delta", status: .done),
            // Workspace "epsilon": 1 idle
            makeItem(sessionName: "e-i1", currentPath: "/srv/epsilon", status: .idle),
            // Workspace "aardvark": 1 idle (ties with epsilon, sorted alphabetically)
            makeItem(sessionName: "aa-i1", currentPath: "/srv/aardvark", status: .idle),
        ]

        let groups = AgentInboxReducer.groupedWorkspaces(from: items)
        XCTAssertEqual(
            groups.map(\.id),
            ["zeta", "alpha", "beta", "gamma", "delta", "aardvark", "epsilon"]
        )
    }

    // MARK: - Anti-Spam Transition Detector

    func testTransitionDetectorNeverFiresOnInitialColdScan() {
        let hostID = UUID()
        let current = [
            makeItem(hostID: hostID, sessionName: "s-blocked", status: .blocked),
            makeItem(hostID: hostID, sessionName: "s-done", status: .done),
            makeItem(hostID: hostID, sessionName: "s-working", status: .working),
            makeItem(hostID: hostID, sessionName: "s-idle", status: .idle),
        ]

        let transitions = AgentInboxTransitionDetector.detectTransitions(previous: [], current: current)
        XCTAssertTrue(transitions.isEmpty)
    }

    func testTransitionDetectorEmitsOnlyActionableTransitions() {
        let hostA = UUID()
        let hostB = UUID()

        let previous = [
            makeItem(hostID: hostA, sessionName: "s-working-to-blocked", status: .working),
            makeItem(hostID: hostA, sessionName: "s-done-to-blocked", status: .done),
            makeItem(hostID: hostA, sessionName: "s-idle-to-blocked", status: .idle),
            makeItem(hostID: hostA, sessionName: "s-stays-blocked", status: .blocked),
            makeItem(hostID: hostA, sessionName: "s-working-to-done", status: .working),
            makeItem(hostID: hostA, sessionName: "s-blocked-to-done", status: .blocked),
            makeItem(hostID: hostA, sessionName: "s-idle-to-done", status: .idle),
            makeItem(hostID: hostA, sessionName: "s-stays-done", status: .done),
            makeItem(hostID: hostA, sessionName: "s-stays-idle", status: .idle),
            // Same session name on hostA is already blocked; hostB has a newly discovered blocked one
            makeItem(hostID: hostA, sessionName: "shared-name", status: .blocked),
        ]

        let current = [
            makeItem(hostID: hostA, sessionName: "s-working-to-blocked", status: .blocked),
            makeItem(hostID: hostA, sessionName: "s-done-to-blocked", status: .blocked),
            makeItem(hostID: hostA, sessionName: "s-idle-to-blocked", status: .blocked),
            makeItem(hostID: hostA, sessionName: "s-stays-blocked", status: .blocked),
            makeItem(hostID: hostA, sessionName: "s-working-to-done", status: .done),
            makeItem(hostID: hostA, sessionName: "s-blocked-to-done", status: .done),
            makeItem(hostID: hostA, sessionName: "s-idle-to-done", status: .done),
            makeItem(hostID: hostA, sessionName: "s-stays-done", status: .done),
            makeItem(hostID: hostA, sessionName: "s-stays-idle", status: .idle),
            makeItem(hostID: hostA, sessionName: "shared-name", status: .blocked),
            // Newly discovered sessions after non-empty previous scan:
            makeItem(hostID: hostB, sessionName: "shared-name", status: .blocked),
            makeItem(hostID: hostB, sessionName: "s-new-done", status: .done),
            makeItem(hostID: hostB, sessionName: "s-new-working", status: .working),
            // Duplicate of an already-emitted transition in current must not double-fire:
            makeItem(hostID: hostA, sessionName: "s-working-to-blocked", status: .blocked),
        ]

        let transitions = AgentInboxTransitionDetector.detectTransitions(previous: previous, current: current)
        let summary = transitions.map { "\($0.item.hostID == hostA ? "A" : "B")|\($0.item.sessionName)|\($0.kind.rawValue)" }

        XCTAssertEqual(
            summary,
            [
                "A|s-working-to-blocked|becameBlocked",
                "A|s-done-to-blocked|becameBlocked",
                "A|s-idle-to-blocked|becameBlocked",
                "A|s-working-to-done|becameDone",
                "A|s-blocked-to-done|becameDone",
                "B|shared-name|becameBlocked",
            ]
        )
    }

    func testTransitionDetectorDoesNotEmitBecameDoneForAcknowledgedDoneSession() {
        let hostID = UUID()
        let ackDate = Date(timeIntervalSince1970: 1_700_020_000)
        let snippet = "All 42 tests passed."
        let hash = AISessionCacheStore.previewHash(for: snippet)

        let effective = AgentInboxReducer.effectiveStatus(
            rawStatus: .done,
            acknowledgedAt: ackDate,
            previewSnippet: snippet,
            lastPreviewHash: hash
        )
        XCTAssertEqual(effective, .idle)

        // Transition from .working -> acknowledged .done (effective .idle) must NOT emit .becameDone
        let workingPrev = [
            makeItem(hostID: hostID, sessionName: "s-ack-done", status: .working, previewLines: ["Running tests..."]),
        ]
        let ackedCurrent = [
            makeItem(
                hostID: hostID,
                sessionName: "s-ack-done",
                status: effective,
                previewLines: [snippet],
                acknowledgedAt: ackDate,
                lastPreviewHash: hash
            ),
        ]
        XCTAssertTrue(
            AgentInboxTransitionDetector.detectTransitions(previous: workingPrev, current: ackedCurrent).isEmpty
        )

        // Steady acknowledged .done (effective .idle) -> acknowledged .done (effective .idle) emits 0 transitions
        XCTAssertTrue(
            AgentInboxTransitionDetector.detectTransitions(previous: ackedCurrent, current: ackedCurrent).isEmpty
        )
    }

    // MARK: - End-to-End M13 Flows

    func testEndToEndFourColumnPeekHerdrEnrichmentAndWorkspaceRollUp() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        // 1. Verify 4-column listAndPeekSessionsCommand includes #{window_panes}
        let cmd = TMuxSessionHelper.listAndPeekSessionsCommand(captureLines: 15)
        XCTAssertTrue(cmd.contains("#{window_panes}"))

        let hostID = UUID()
        let target = AgentHostTarget(
            id: hostID,
            label: "mac-studio",
            hostname: "studio.local",
            authMethod: "key"
        )

        // 2. Simulate 4-column listAndPeekSessionsCommand stdout (with paneCount = 3)
        let rawPeekStdout = """
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-claude-checkout\t/Users/dev/checkout\tclaude\t3
        ● Bash(swift test)
        Do you want to proceed? [y/n]
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-codex-checkout\t/Users/dev/checkout\tcodex\t2
        ⠋ Refactoring PaymentService.swift...
        (esc to interrupt)
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-claude-docs\t/Users/dev/docs\tclaude\t1
        Implemented README updates.
        ❯ 
        \(TMuxSessionHelper.peekSessionEndMarker)
        """

        guard var outcome = AgentsDashboardView.evaluatePeekScanResult(
            SSHExecResult(stdout: rawPeekStdout, stderr: "", exitCode: 0),
            target: target,
            knownCommands: [:]
        ) else {
            return XCTFail("Expected non-nil peek scan outcome")
        }

        XCTAssertEqual(outcome.status, .ok(sessionCount: 3))
        XCTAssertEqual(outcome.sessions.first { $0.sessionName == "termapp-ai-claude-checkout" }?.paneCount, 3)
        XCTAssertEqual(outcome.sessions.first { $0.sessionName == "termapp-ai-codex-checkout" }?.paneCount, 2)
        XCTAssertEqual(outcome.sessions.first { $0.sessionName == "termapp-ai-claude-docs" }?.paneCount, 1)

        // 3. Parse herdr discovery output and match enrichment workspace overrides
        let herdrJSON = """
        {
          "workspaces": [
            {
              "id": "ws-pay-claude",
              "name": "Payments-Core",
              "agent": "claude",
              "cwd": "/Users/dev/checkout",
              "status": "blocked"
            },
            {
              "id": "ws-pay-codex",
              "name": "payments-core",
              "agent": "codex",
              "cwd": "/Users/dev/checkout",
              "status": "working"
            }
          ]
        }
        """
        let herdrSessions = HerdrDiscoveryHelper.parseDiscoveryOutput(herdrJSON)
        XCTAssertEqual(herdrSessions.count, 2)

        var enrichments: [String: HerdrEnrichment] = [:]
        for session in outcome.sessions {
            if let match = HerdrDiscoveryHelper.matchEnrichment(for: session, herdrSessions: herdrSessions) {
                enrichments[session.sessionName] = match
            }
        }
        XCTAssertEqual(enrichments["termapp-ai-claude-checkout"]?.workspaceName, "Payments-Core")
        XCTAssertEqual(enrichments["termapp-ai-codex-checkout"]?.workspaceName, "payments-core")
        XCTAssertNil(enrichments["termapp-ai-claude-docs"])
        outcome.herdrEnrichmentsBySessionName = enrichments

        // 4. Apply scan outcomes and build AgentInboxItems
        let discovered = AgentsDashboardView.applyScanOutcomes([outcome], cacheDefaults: defaults)
        XCTAssertEqual(discovered.count, 3)

        let items: [AgentInboxItem] = discovered.map { entry in
            AgentInboxItem(
                id: AgentInboxReducer.deduplicationKey(hostID: entry.hostID, sessionName: entry.session.sessionName),
                hostID: entry.hostID,
                hostLabel: entry.hostLabel,
                sessionName: entry.session.sessionName,
                agentSlug: entry.session.agentSlug,
                agentName: entry.session.agentSlug.capitalized,
                agentSymbol: "sparkles",
                agentColorToken: "amber",
                projectSlug: entry.session.projectSlug,
                currentPath: entry.session.currentPath,
                status: entry.inboxStatus,
                previewLines: entry.previewLines,
                blockedPrompt: entry.blockedPrompt,
                lastActivityAt: entry.session.lastActivityAt,
                source: .remote(isCached: entry.isCached),
                isConnected: !entry.isCached,
                acknowledgedAt: entry.acknowledgedAt,
                lastPreviewHash: entry.lastPreviewHash,
                workspaceNameOverride: entry.workspaceNameOverride,
                paneCount: entry.session.paneCount
            )
        }

        // 5. Verify groupedWorkspaces roll-up counts, workspace override merge, paneCount, and urgency ordering
        let groups = AgentInboxReducer.groupedWorkspaces(from: items)
        XCTAssertEqual(groups.count, 2)

        // Payments-Core (.blocked + .working) ranks ahead of docs (.done)
        XCTAssertEqual(groups.map(\.id), ["payments-core", "docs"])
        XCTAssertEqual(groups[0].title, "Payments-Core")
        XCTAssertEqual(groups[0].highestPriorityStatus, .blocked)
        XCTAssertEqual(groups[0].blockedCount, 1)
        XCTAssertEqual(groups[0].workingCount, 1)
        XCTAssertEqual(groups[0].doneCount, 0)
        XCTAssertEqual(groups[0].idleCount, 0)
        XCTAssertEqual(groups[0].items.map(\.sessionName), ["termapp-ai-claude-checkout", "termapp-ai-codex-checkout"])
        XCTAssertEqual(groups[0].items[0].paneCount, 3)
        XCTAssertEqual(groups[0].items[1].paneCount, 2)

        XCTAssertEqual(groups[1].title, "docs")
        XCTAssertEqual(groups[1].highestPriorityStatus, .done)
        XCTAssertEqual(groups[1].doneCount, 1)
        XCTAssertEqual(groups[1].items[0].paneCount, 1)
    }

    func testEndToEndDoneAcknowledgeDemotesToIdleRearmsOnNewOutputAndNeverSuppressesBlocked() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostID = UUID()
        let target = AgentHostTarget(
            id: hostID,
            label: "devbox",
            hostname: "devbox.local",
            authMethod: "key"
        )

        // Scan 1: One .done session and one .blocked session
        let scan1Stdout = """
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-claude-app\t/srv/app\tclaude\t1
        Finished task 1.
        ❯ 
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-codex-infra\t/srv/infra\tcodex\t1
        ● Bash(terraform apply)
        Do you want to proceed? [y/n]
        \(TMuxSessionHelper.peekSessionEndMarker)
        """
        guard let outcome1 = AgentsDashboardView.evaluatePeekScanResult(
            SSHExecResult(stdout: scan1Stdout, stderr: "", exitCode: 0),
            target: target,
            knownCommands: [:]
        ) else {
            return XCTFail("Expected scan 1 outcome")
        }

        let discovered1 = AgentsDashboardView.applyScanOutcomes([outcome1], cacheDefaults: defaults)
        let doneSession1 = discovered1.first { $0.session.sessionName == "termapp-ai-claude-app" }
        let blockedSession1 = discovered1.first { $0.session.sessionName == "termapp-ai-codex-infra" }
        XCTAssertEqual(doneSession1?.inboxStatus, .done)
        XCTAssertEqual(blockedSession1?.inboxStatus, .blocked)

        // Mark both sessions acknowledged in AISessionCacheStore
        let ackDate = Date(timeIntervalSince1970: 1_700_050_000)
        let doneSnippet1 = AgentsDashboardView.previewSnippet(from: doneSession1?.previewLines ?? [])
        let blockedSnippet1 = AgentsDashboardView.previewSnippet(from: blockedSession1?.previewLines ?? [])
        AISessionCacheStore.markAcknowledged(
            hostID: hostID,
            sessionName: "termapp-ai-claude-app",
            previewSnippet: doneSnippet1,
            at: ackDate,
            defaults: defaults
        )
        AISessionCacheStore.markAcknowledged(
            hostID: hostID,
            sessionName: "termapp-ai-codex-infra",
            previewSnippet: blockedSnippet1,
            at: ackDate,
            defaults: defaults
        )

        // Scan 2: Identical pane output arrives -> .done is demoted to .idle; .blocked stays .blocked
        let discovered2 = AgentsDashboardView.applyScanOutcomes([outcome1], cacheDefaults: defaults)
        let doneSession2 = discovered2.first { $0.session.sessionName == "termapp-ai-claude-app" }
        let blockedSession2 = discovered2.first { $0.session.sessionName == "termapp-ai-codex-infra" }
        XCTAssertEqual(doneSession2?.inboxStatus, .idle)
        XCTAssertEqual(doneSession2?.acknowledgedAt, ackDate)
        XCTAssertEqual(blockedSession2?.inboxStatus, .blocked)

        // Scan 3: New pane output arrives for the acknowledged session (different preview hash) -> re-arms to .done
        let scan3Stdout = """
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-claude-app\t/srv/app\tclaude\t1
        Finished task 2 with 15 new unit tests.
        ❯ 
        \(TMuxSessionHelper.peekSessionEndMarker)
        \(TMuxSessionHelper.peekSessionBeginMarker)termapp-ai-codex-infra\t/srv/infra\tcodex\t1
        ● Bash(terraform apply)
        Do you want to proceed? [y/n]
        \(TMuxSessionHelper.peekSessionEndMarker)
        """
        guard let outcome3 = AgentsDashboardView.evaluatePeekScanResult(
            SSHExecResult(stdout: scan3Stdout, stderr: "", exitCode: 0),
            target: target,
            knownCommands: [:]
        ) else {
            return XCTFail("Expected scan 3 outcome")
        }

        let discovered3 = AgentsDashboardView.applyScanOutcomes([outcome3], cacheDefaults: defaults)
        let doneSession3 = discovered3.first { $0.session.sessionName == "termapp-ai-claude-app" }
        let blockedSession3 = discovered3.first { $0.session.sessionName == "termapp-ai-codex-infra" }
        XCTAssertEqual(doneSession3?.inboxStatus, .done)
        XCTAssertEqual(blockedSession3?.inboxStatus, .blocked)
    }

    func testRegularSplitLayoutMetricsPreservesCenterPaneAndGatesInlineInspectorAt1040pt() {
        // Below 1040pt (iPad portrait, Split View, default 1024px Mac Catalyst): inline inspector must not crush center chat.
        for width in [CGFloat(768), CGFloat(900), CGFloat(1024), CGFloat(1039)] {
            let metrics = AgentsDashboardView.RegularSplitLayoutMetrics.resolve(
                availableWidth: width,
                wantsInspector: true
            )
            XCTAssertFalse(metrics.showsInlineInspector, "Width \(width) should present inspector as sheet")
            XCTAssertEqual(metrics.inspectorWidth, 0)
            XCTAssertGreaterThanOrEqual(metrics.sidebarWidth, 260)
            XCTAssertLessThanOrEqual(metrics.sidebarWidth, 300)
            XCTAssertGreaterThanOrEqual(metrics.centerWidth, 420)
        }

        // At and above 1040pt: inline inspector is shown with tighter sidebar & inspector while center stays >= 420pt.
        for width in [CGFloat(1040), CGFloat(1100), CGFloat(1280), CGFloat(1440)] {
            let metrics = AgentsDashboardView.RegularSplitLayoutMetrics.resolve(
                availableWidth: width,
                wantsInspector: true
            )
            XCTAssertTrue(metrics.showsInlineInspector, "Width \(width) should show inline inspector")
            XCTAssertGreaterThanOrEqual(metrics.sidebarWidth, 260)
            XCTAssertLessThanOrEqual(metrics.sidebarWidth, 300)
            XCTAssertGreaterThanOrEqual(metrics.inspectorWidth, 320)
            XCTAssertLessThanOrEqual(metrics.inspectorWidth, 356)
            XCTAssertGreaterThanOrEqual(metrics.centerWidth, 420)
        }

        // When user toggles inspector off on wide screen, inspector hides cleanly.
        let hidden = AgentsDashboardView.RegularSplitLayoutMetrics.resolve(
            availableWidth: 1440,
            wantsInspector: false
        )
        XCTAssertFalse(hidden.showsInlineInspector)
        XCTAssertEqual(hidden.inspectorWidth, 0)
        XCTAssertGreaterThanOrEqual(hidden.centerWidth, 420)
    }

    func testHostScanFooterTextUsesPlatformAppropriateRefreshCopy() {
        let macCopy = AgentsDashboardView.hostScanFooterText(isMacCatalyst: true)
        XCTAssertFalse(macCopy.localizedCaseInsensitiveContains("pull down"))
        XCTAssertTrue(macCopy.localizedCaseInsensitiveContains("refresh"))

        let iosCopy = AgentsDashboardView.hostScanFooterText(isMacCatalyst: false)
        XCTAssertTrue(iosCopy.localizedCaseInsensitiveContains("pull down to refresh"))
    }
}
