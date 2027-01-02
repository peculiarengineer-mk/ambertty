import Foundation
import Store
import UserNotifications
import XCTest
@testable import TermApp

@MainActor
final class AgentPowerBundleTests: XCTestCase {
    // MARK: - Actionable Notifications

    func testNeedsInputCategoryContainsApproveAndQuickReplyActions() throws {
        let category = AgentNotificationManager.makeNeedsInputCategory()
        XCTAssertEqual(category.identifier, "AGENT_NEEDS_INPUT")
        XCTAssertEqual(category.actions.count, 2)

        let approve = try XCTUnwrap(category.actions.first { $0.identifier == "AGENT_APPROVE_ACTION" })
        XCTAssertEqual(approve.title, "Approve")
        XCTAssertEqual(approve.options, [.authenticationRequired])

        let reply = try XCTUnwrap(
            category.actions.first { $0.identifier == "AGENT_QUICK_REPLY_ACTION" } as? UNTextInputNotificationAction
        )
        XCTAssertEqual(reply.title, "Reply")
        XCTAssertEqual(reply.options, [.authenticationRequired])
        XCTAssertEqual(reply.textInputButtonTitle, "Send")
        XCTAssertEqual(reply.textInputPlaceholder, "Message agent…")
    }

    func testParseActionHandlesApproveAndQuickReplyPayloads() {
        let hostID = UUID()
        let userInfo: [AnyHashable: Any] = [
            AgentNotificationManager.hostIDKey: hostID.uuidString,
            AgentNotificationManager.sessionNameKey: "termapp-ai-claude-ambertty",
        ]

        let approveAction = AgentNotificationManager.parseAction(
            actionIdentifier: AgentNotificationManager.approveActionIdentifier,
            userInfo: userInfo
        )
        XCTAssertEqual(
            approveAction,
            AgentNotificationAction(
                hostID: hostID,
                sessionName: "termapp-ai-claude-ambertty",
                kind: .approve
            )
        )

        let replyAction = AgentNotificationManager.parseAction(
            actionIdentifier: AgentNotificationManager.quickReplyActionIdentifier,
            userInfo: userInfo,
            userText: "  Continue and run tests  "
        )
        XCTAssertEqual(
            replyAction,
            AgentNotificationAction(
                hostID: hostID,
                sessionName: "termapp-ai-claude-ambertty",
                kind: .reply("Continue and run tests")
            )
        )
    }

    func testParseActionRejectsInvalidOrEmptyPayloads() {
        let hostID = UUID()
        let validUserInfo: [AnyHashable: Any] = [
            AgentNotificationManager.hostIDKey: hostID.uuidString,
            AgentNotificationManager.sessionNameKey: "termapp-ai-codex-api",
        ]

        // Whitespace-only quick reply is ignored
        XCTAssertNil(
            AgentNotificationManager.parseAction(
                actionIdentifier: AgentNotificationManager.quickReplyActionIdentifier,
                userInfo: validUserInfo,
                userText: "   \n  "
            )
        )

        // Unknown action identifier is ignored
        XCTAssertNil(
            AgentNotificationManager.parseAction(
                actionIdentifier: UNNotificationDefaultActionIdentifier,
                userInfo: validUserInfo
            )
        )

        // Missing hostID or sessionName is ignored
        XCTAssertNil(
            AgentNotificationManager.parseAction(
                actionIdentifier: AgentNotificationManager.approveActionIdentifier,
                userInfo: [AgentNotificationManager.sessionNameKey: "termapp-ai-codex-api"]
            )
        )
        XCTAssertNil(
            AgentNotificationManager.parseAction(
                actionIdentifier: AgentNotificationManager.approveActionIdentifier,
                userInfo: [AgentNotificationManager.hostIDKey: hostID.uuidString]
            )
        )
    }

    func testHandleNotificationActionPostsNotificationAndQueuesPendingActions() {
        let center = NotificationCenter()
        let manager = AgentNotificationManager(notificationCenter: center)
        let action = AgentNotificationAction(
            hostID: UUID(),
            sessionName: "termapp-ai-claude-demo",
            kind: .reply("Looks good, proceed")
        )

        let expectation = XCTNSNotificationExpectation(
            name: .termAgentNotificationAction,
            object: nil,
            notificationCenter: center
        )
        expectation.handler = { note in
            (note.userInfo?[AgentNotificationManager.actionPayloadKey] as? AgentNotificationAction) == action
        }

        manager.handleNotificationAction(action)
        wait(for: [expectation], timeout: 1.0)

        XCTAssertEqual(manager.pendingNotificationActions, [action])
        XCTAssertEqual(manager.consumePendingNotificationActions(), [action])
        XCTAssertTrue(manager.pendingNotificationActions.isEmpty)
    }

    func testNotifyInboxTransitionAttachesNeedsInputCategoryAndHostMetadata() {
        let hostID = UUID()
        var captured: [AgentNotificationManager.DispatchedNotification] = []
        let manager = AgentNotificationManager(
            notificationCenter: NotificationCenter(),
            deliveryHandler: { captured.append($0) }
        )

        let blockedItem = makeInboxItem(
            hostID: hostID,
            hostLabel: "mac-studio",
            sessionName: "termapp-ai-claude-core",
            agentSlug: "claude",
            agentName: "Claude Code",
            projectSlug: "core",
            status: .blocked,
            blockedPrompt: "Allow bash tool?"
        )
        manager.notifyInboxTransition(AgentInboxTransition(item: blockedItem, kind: .becameBlocked))

        XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(captured[0].categoryIdentifier, AgentNotificationManager.needsInputCategoryIdentifier)
        XCTAssertEqual(captured[0].hostID, hostID)
        XCTAssertEqual(captured[0].sessionName, "termapp-ai-claude-core")

        let doneItem = makeInboxItem(
            hostID: hostID,
            hostLabel: "mac-studio",
            sessionName: "termapp-ai-claude-core",
            agentSlug: "claude",
            agentName: "Claude Code",
            projectSlug: "core",
            status: .done
        )
        manager.notifyInboxTransition(AgentInboxTransition(item: doneItem, kind: .becameDone))

        XCTAssertEqual(captured.count, 2)
        XCTAssertNil(captured[1].categoryIdentifier)
        XCTAssertEqual(captured[1].hostID, hostID)
        XCTAssertEqual(captured[1].sessionName, "termapp-ai-claude-core")
    }

    // MARK: - Prompt Macro Store

    func testPromptMacroStoreBuiltInDefaults() throws {
        let (defaults, cleanup) = try makeTestDefaults()
        defer { cleanup() }

        let store = AgentPromptMacroStore(defaults: defaults, enableCloudSync: false)
        XCTAssertEqual(store.customMacros.count, 0)
        XCTAssertEqual(store.allMacros.count, 4)

        let titles = store.allMacros.map(\.title)
        XCTAssertEqual(
            titles,
            [
                "Run tests & fix failures",
                "Review my diff",
                "Summarize what's left",
                "Check build & lint",
            ]
        )
        XCTAssertTrue(store.allMacros.allSatisfy(\.isBuiltIn))
    }

    func testPromptMacroStoreAddDeleteAndPersistence() throws {
        let (defaults, cleanup) = try makeTestDefaults()
        defer { cleanup() }

        let store = AgentPromptMacroStore(defaults: defaults, enableCloudSync: false)

        // Blank inputs are rejected
        XCTAssertNil(store.addMacro(title: "   ", prompt: "Valid prompt"))
        XCTAssertNil(store.addMacro(title: "Valid title", prompt: "   "))

        let created = try XCTUnwrap(
            store.addMacro(
                title: "  Prepare release notes  ",
                prompt: "  Draft changelog entries from commits since the last tag.  "
            )
        )
        XCTAssertEqual(created.title, "Prepare release notes")
        XCTAssertEqual(created.prompt, "Draft changelog entries from commits since the last tag.")
        XCTAssertFalse(created.isBuiltIn)
        XCTAssertEqual(store.customMacros.count, 1)
        XCTAssertEqual(store.allMacros.count, 5)

        // Re-instantiate against the same UserDefaults suite to verify persistence
        let reloaded = AgentPromptMacroStore(defaults: defaults, enableCloudSync: false)
        XCTAssertEqual(reloaded.customMacros, [created])

        // Built-in macros cannot be deleted
        let builtInID = try XCTUnwrap(AgentPromptMacro.builtInDefaults.first?.id)
        reloaded.deleteMacro(id: builtInID)
        XCTAssertEqual(reloaded.allMacros.count, 5)

        // Custom macro deletion persists
        reloaded.deleteMacro(id: created.id)
        XCTAssertTrue(reloaded.customMacros.isEmpty)

        let reloadedAfterDelete = AgentPromptMacroStore(defaults: defaults, enableCloudSync: false)
        XCTAssertTrue(reloadedAfterDelete.customMacros.isEmpty)
        XCTAssertEqual(reloadedAfterDelete.allMacros.count, 4)
    }

    func testPromptMacroStoreMatchingFiltersCaseInsensitivelyAndStripsLeadingSlash() throws {
        let (defaults, cleanup) = try makeTestDefaults()
        defer { cleanup() }

        let store = AgentPromptMacroStore(defaults: defaults, enableCloudSync: false)
        store.addMacro(title: "Benchmark latency", prompt: "Profile p99 SSH round-trip latency.")

        XCTAssertEqual(store.matching(query: "").count, 5)
        XCTAssertEqual(store.matching(query: "/").count, 5)

        let diffMatches = store.matching(query: "/DIFF")
        XCTAssertEqual(diffMatches.map(\.title), ["Review my diff"])

        let promptMatches = store.matching(query: "p99 ssh")
        XCTAssertEqual(promptMatches.map(\.title), ["Benchmark latency"])

        XCTAssertTrue(store.matching(query: "nonexistent-macro-xyz").isEmpty)
    }

    // MARK: - Command Palette Filter

    func testCommandPaletteFilterEmptyQueryReturnsAllSections() {
        let agents = [
            makeInboxItem(
                hostID: UUID(),
                hostLabel: "dev-box",
                sessionName: "termapp-ai-claude-web",
                agentSlug: "claude",
                agentName: "Claude Code",
                projectSlug: "web",
                status: .blocked
            ),
        ]
        let hosts = [
            AgentCommandPaletteHostEntry(
                id: UUID(),
                label: "Mac Studio",
                hostname: "studio.local",
                username: "keith"
            ),
        ]
        let macros = AgentPromptMacro.builtInDefaults

        let results = AgentCommandPaletteFilter.filter(
            query: "   ",
            agents: agents,
            macros: macros,
            hosts: hosts
        )

        XCTAssertEqual(results.agents, agents)
        XCTAssertEqual(results.actions, AgentCommandPaletteQuickAction.allCases)
        XCTAssertEqual(results.macros, macros)
        XCTAssertEqual(results.hosts, hosts)
        XCTAssertFalse(results.isEmpty)
    }

    func testCommandPaletteFilterMatchesAcrossAgentsActionsMacrosAndHosts() {
        let claude = makeInboxItem(
            hostID: UUID(),
            hostLabel: "prod-bastion",
            sessionName: "termapp-ai-claude-billing",
            agentSlug: "claude",
            agentName: "Claude Code",
            projectSlug: "billing",
            status: .working
        )
        let codex = makeInboxItem(
            hostID: UUID(),
            hostLabel: "gpu-rig",
            sessionName: "termapp-ai-codex-trainer",
            agentSlug: "codex",
            agentName: "Codex",
            projectSlug: "trainer",
            status: .done
        )
        let hosts = [
            AgentCommandPaletteHostEntry(id: UUID(), label: "Prod Bastion", hostname: "10.0.0.12", username: "ops"),
            AgentCommandPaletteHostEntry(id: UUID(), label: "GPU Rig", hostname: "gpu.tailnet.ts.net", username: "ml"),
        ]
        let macros = AgentPromptMacro.builtInDefaults

        // Match agent + host by label
        let bastionResults = AgentCommandPaletteFilter.filter(
            query: "bastion",
            agents: [claude, codex],
            macros: macros,
            hosts: hosts
        )
        XCTAssertEqual(bastionResults.agents, [claude])
        XCTAssertEqual(bastionResults.hosts.map(\.label), ["Prod Bastion"])
        XCTAssertTrue(bastionResults.actions.isEmpty)
        XCTAssertTrue(bastionResults.macros.isEmpty)

        // Match quick action by title
        let inspectorResults = AgentCommandPaletteFilter.filter(
            query: "artifacts",
            agents: [claude, codex],
            macros: macros,
            hosts: hosts
        )
        XCTAssertEqual(inspectorResults.actions, [.toggleArtifactsInspector])

        // Match macro by prompt text
        let lintResults = AgentCommandPaletteFilter.filter(
            query: "compiler warnings",
            agents: [claude, codex],
            macros: macros,
            hosts: hosts
        )
        XCTAssertEqual(lintResults.macros.map(\.title), ["Check build & lint"])

        // No matches anywhere
        let emptyResults = AgentCommandPaletteFilter.filter(
            query: "zzzz-no-match-999",
            agents: [claude, codex],
            macros: macros,
            hosts: hosts
        )
        XCTAssertTrue(emptyResults.isEmpty)
        XCTAssertEqual(emptyResults.totalCount, 0)
    }

    // MARK: - Helpers

    private func makeTestDefaults() throws -> (UserDefaults, () -> Void) {
        let suiteName = "com.peculiarengineer.termapp.tests.powerbundle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    private func makeInboxItem(
        hostID: UUID,
        hostLabel: String,
        sessionName: String,
        agentSlug: String,
        agentName: String,
        projectSlug: String,
        status: AgentInboxStatus,
        blockedPrompt: String? = nil
    ) -> AgentInboxItem {
        AgentInboxItem(
            id: "\(hostID.uuidString)::\(sessionName)",
            hostID: hostID,
            hostLabel: hostLabel,
            sessionName: sessionName,
            agentSlug: agentSlug,
            agentName: agentName,
            agentSymbol: "sparkles",
            agentColorToken: "amber",
            projectSlug: projectSlug,
            currentPath: "/tmp/\(projectSlug)",
            status: status,
            previewLines: [],
            blockedPrompt: blockedPrompt,
            lastActivityAt: Date(),
            source: .remote(isCached: false),
            isConnected: true
        )
    }
}
