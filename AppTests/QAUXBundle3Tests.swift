import Foundation
import os
import Security
import SSHKit
import Store
import SwiftData
import SwiftUI
import TermUI
import UIKit
import UserNotifications
import XCTest
@testable import TermApp

final class QAUXBundle3Tests: XCTestCase {
    private func makeIsolatedDefaults(prefix: String) throws -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "com.peculiarengineer.termapp.tests.uxbundle3.\(prefix).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    // MARK: - 1. P0-1: Lock-Screen Notification Authentication Gate

    func testNeedsInputNotificationActionsRequireDeviceAuthentication() throws {
        let category = AgentNotificationManager.makeNeedsInputCategory()
        XCTAssertEqual(category.identifier, AgentNotificationManager.needsInputCategoryIdentifier)
        XCTAssertEqual(category.actions.count, 2)

        let approve = try XCTUnwrap(
            category.actions.first { $0.identifier == AgentNotificationManager.approveActionIdentifier }
        )
        XCTAssertTrue(
            approve.options.contains(.authenticationRequired),
            "AGENT_APPROVE_ACTION must require Face ID / Passcode before executing remote tmux send-keys"
        )

        let quickReply = try XCTUnwrap(
            category.actions.first { $0.identifier == AgentNotificationManager.quickReplyActionIdentifier }
                as? UNTextInputNotificationAction
        )
        XCTAssertTrue(
            quickReply.options.contains(.authenticationRequired),
            "AGENT_QUICK_REPLY_ACTION must require Face ID / Passcode before executing remote tmux send-keys"
        )
    }

    // MARK: - 2. P0-8: Notification Action Parsing, Detached Agent Taps & App-Lock Drain

    func testParseActionSupportsHostAndSessionOrSessionIDOnly() {
        let hostID = UUID()
        let sessionID = UUID()

        // 1. (hostID, sessionName) payload (inbox / detached agent notifications)
        let hostInfo: [AnyHashable: Any] = [
            AgentNotificationManager.hostIDKey: hostID.uuidString,
            AgentNotificationManager.sessionNameKey: "termapp-ai-claude-api",
        ]
        let hostApprove = AgentNotificationManager.parseAction(
            actionIdentifier: AgentNotificationManager.approveActionIdentifier,
            userInfo: hostInfo
        )
        XCTAssertEqual(
            hostApprove,
            AgentNotificationAction(
                hostID: hostID,
                sessionName: "termapp-ai-claude-api",
                sessionID: nil,
                kind: .approve
            )
        )
        XCTAssertEqual(hostApprove?.hasHostSessionTarget, true)

        // 2. sessionID-only payload (LiveSession terminal approval notifications)
        let sessionOnlyInfo: [AnyHashable: Any] = [
            AgentNotificationManager.sessionIDKey: sessionID.uuidString,
        ]
        let sessionApprove = AgentNotificationManager.parseAction(
            actionIdentifier: AgentNotificationManager.approveActionIdentifier,
            userInfo: sessionOnlyInfo
        )
        XCTAssertEqual(
            sessionApprove,
            AgentNotificationAction(
                sessionID: sessionID,
                kind: .approve
            )
        )
        XCTAssertEqual(sessionApprove?.hasHostSessionTarget, false)
        XCTAssertEqual(sessionApprove?.sessionID, sessionID)

        let sessionReply = AgentNotificationManager.parseAction(
            actionIdentifier: AgentNotificationManager.quickReplyActionIdentifier,
            userInfo: sessionOnlyInfo,
            userText: "  Ship the fix  "
        )
        XCTAssertEqual(
            sessionReply,
            AgentNotificationAction(
                sessionID: sessionID,
                kind: .reply("Ship the fix")
            )
        )

        // 3. Combined (hostID, sessionName, sessionID) payload preserves all identifiers
        let combinedInfo: [AnyHashable: Any] = [
            AgentNotificationManager.hostIDKey: hostID,
            AgentNotificationManager.sessionNameKey: "termapp-ai-codex-core",
            AgentNotificationManager.sessionIDKey: sessionID,
        ]
        let combinedReply = AgentNotificationManager.parseAction(
            actionIdentifier: AgentNotificationManager.quickReplyActionIdentifier,
            userInfo: combinedInfo,
            userText: "Proceed"
        )
        XCTAssertEqual(
            combinedReply,
            AgentNotificationAction(
                hostID: hostID,
                sessionName: "termapp-ai-codex-core",
                sessionID: sessionID,
                kind: .reply("Proceed")
            )
        )

        // 4. Rejects incomplete payloads lacking both (hostID + sessionName) and sessionID
        XCTAssertNil(
            AgentNotificationManager.parseAction(
                actionIdentifier: AgentNotificationManager.approveActionIdentifier,
                userInfo: [AgentNotificationManager.hostIDKey: hostID.uuidString]
            )
        )
        XCTAssertNil(
            AgentNotificationManager.parseAction(
                actionIdentifier: AgentNotificationManager.approveActionIdentifier,
                userInfo: [AgentNotificationManager.sessionNameKey: "termapp-ai-codex-core"]
            )
        )
        XCTAssertNil(
            AgentNotificationManager.parseAction(
                actionIdentifier: AgentNotificationManager.quickReplyActionIdentifier,
                userInfo: sessionOnlyInfo,
                userText: "   \n "
            )
        )
    }

    @MainActor
    func testDefaultNotificationTapEnqueuesAgentDeepLinkForDetachedAgentAndFallsBackToSessionFocus() {
        let center = NotificationCenter()
        let manager = AgentNotificationManager(notificationCenter: center)
        let router = DeepLinkRouter()

        let hostID = UUID()
        let detachedInfo: [AnyHashable: Any] = [
            AgentNotificationManager.hostIDKey: hostID.uuidString,
            AgentNotificationManager.sessionNameKey: "termapp-ai-claude-web",
            AgentNotificationManager.agentSlugKey: "claude",
        ]
        manager.handleDefaultNotificationTap(userInfo: detachedInfo, router: router)
        XCTAssertEqual(
            router.consumePendingLink(),
            .launchAgent(
                hostID: hostID,
                agentSlug: "claude",
                sessionName: "termapp-ai-claude-web"
            )
        )

        // Without agentSlug, still routes cleanly to the exact (hostID, sessionName) agent.
        let detachedNoSlug: [AnyHashable: Any] = [
            AgentNotificationManager.hostIDKey: hostID.uuidString,
            AgentNotificationManager.sessionNameKey: "termapp-ai-agy-infra",
        ]
        manager.handleDefaultNotificationTap(userInfo: detachedNoSlug, router: router)
        XCTAssertEqual(
            router.consumePendingLink(),
            .launchAgent(
                hostID: hostID,
                agentSlug: nil,
                sessionName: "termapp-ai-agy-infra"
            )
        )

        // Live-session-only notification tap falls back to handleNotificationTap(sessionID:).
        let liveID = UUID()
        var focusedID: UUID?
        let token = center.addObserver(forName: .termFocusAgentSession, object: nil, queue: nil) { note in
            focusedID = note.userInfo?[AgentNotificationManager.sessionIDKey] as? UUID
        }
        defer { center.removeObserver(token) }

        manager.handleDefaultNotificationTap(
            userInfo: [AgentNotificationManager.sessionIDKey: liveID.uuidString],
            router: router
        )
        XCTAssertNil(router.pendingLink)
        XCTAssertEqual(focusedID, liveID)
        XCTAssertEqual(manager.consumePendingFocusSessionID(), liveID)
    }

    @MainActor
    func testNotificationActionsHeldWhileAppLockedAndAtomicallyDrainedOnceAfterUnlock() {
        let center = NotificationCenter()
        let manager = AgentNotificationManager(notificationCenter: center)
        var isLocked = true
        manager.isAppLockedProvider = { isLocked }

        var postCount = 0
        let token = center.addObserver(forName: .termAgentNotificationAction, object: nil, queue: nil) { _ in
            postCount += 1
        }
        defer { center.removeObserver(token) }

        let hostAction = AgentNotificationAction(
            hostID: UUID(),
            sessionName: "termapp-ai-claude-backend",
            kind: .approve
        )
        let sessionOnlyAction = AgentNotificationAction(
            sessionID: UUID(),
            kind: .reply("Run tests")
        )

        manager.handleNotificationAction(hostAction)
        manager.handleNotificationAction(sessionOnlyAction)

        // While locked, no notification broadcast fires and neither drain method pops queued actions.
        XCTAssertEqual(postCount, 0)
        XCTAssertTrue(manager.drainPendingActions().isEmpty)
        XCTAssertTrue(manager.consumePendingNotificationActions().isEmpty)
        XCTAssertEqual(manager.pendingNotificationActions.count, 2)

        // Once unlocked, consumePendingNotificationActions pops only host+session actions, leaving sessionID-only for RootView.
        isLocked = false
        XCTAssertEqual(manager.consumePendingNotificationActions(), [hostAction])
        XCTAssertEqual(manager.pendingNotificationActions, [sessionOnlyAction])

        // RootView's drainPendingActions pops remaining actions atomically once; second caller sees empty [].
        XCTAssertEqual(manager.drainPendingActions(), [sessionOnlyAction])
        XCTAssertTrue(manager.drainPendingActions().isEmpty)
    }

    // MARK: - 3. P0-7 & P1-8: Cold-Launch Pro Race, Deep Links, Widgets & App Intents

    @MainActor
    func testProStoreColdLaunchSeedsFromLastKnownProUnlockedBeforeStoreKitResponds() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "pro-cold-launch")
        defer { cleanup() }

        // 1. Fresh install with no prior Pro unlock: Release build is locked before & after empty entitlements.
        let freshStore = ProStore(defaults: defaults, autoLoad: false)
        XCTAssertFalse(freshStore.hasLoadedInitialEntitlements)
        XCTAssertFalse(freshStore.lastKnownProUnlocked)
        XCTAssertFalse(
            ProStore.resolveIsProUnlocked(
                isPurchased: freshStore.isPurchased,
                isTestFlight: freshStore.isTestFlight,
                hasLoadedInitialEntitlements: freshStore.hasLoadedInitialEntitlements,
                lastKnownProUnlocked: freshStore.lastKnownProUnlocked,
                isDebugBuild: false
            )
        )

        // 2. StoreKit resolves an active Annual subscription -> persists lastKnownProUnlocked = true.
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        freshStore.applyResolvedEntitlements(
            candidates: [
                ProStore.EntitlementCandidate(
                    productID: ProStore.annualProductID,
                    revocationDate: nil,
                    expirationDate: now.addingTimeInterval(86_400 * 30)
                )
            ],
            isTestFlight: false,
            now: now
        )
        XCTAssertTrue(freshStore.hasLoadedInitialEntitlements)
        XCTAssertTrue(freshStore.lastKnownProUnlocked)
        XCTAssertTrue(defaults.bool(forKey: ProStore.lastKnownProUnlockedKey))

        // 3. Subsequent cold launch BEFORE StoreKit 2 responds: Release build trusts lastKnownProUnlocked!
        let coldLaunchStore = ProStore(defaults: defaults, autoLoad: false)
        XCTAssertFalse(coldLaunchStore.hasLoadedInitialEntitlements)
        XCTAssertTrue(coldLaunchStore.lastKnownProUnlocked)
        XCTAssertTrue(
            ProStore.resolveIsProUnlocked(
                isPurchased: coldLaunchStore.isPurchased,
                isTestFlight: coldLaunchStore.isTestFlight,
                hasLoadedInitialEntitlements: coldLaunchStore.hasLoadedInitialEntitlements,
                lastKnownProUnlocked: coldLaunchStore.lastKnownProUnlocked,
                isDebugBuild: false
            ),
            "Cold-launch Widget/Live Activity/Siri deep links must not be falsely rejected before StoreKit 2 responds"
        )

        // 4. If StoreKit later reports subscription expired and not TestFlight, unlock transitions to false and updates cache.
        coldLaunchStore.applyResolvedEntitlements(candidates: [], isTestFlight: false, now: now)
        XCTAssertTrue(coldLaunchStore.hasLoadedInitialEntitlements)
        XCTAssertFalse(coldLaunchStore.lastKnownProUnlocked)
        XCTAssertFalse(defaults.bool(forKey: ProStore.lastKnownProUnlockedKey))
        XCTAssertFalse(
            ProStore.resolveIsProUnlocked(
                isPurchased: coldLaunchStore.isPurchased,
                isTestFlight: coldLaunchStore.isTestFlight,
                hasLoadedInitialEntitlements: coldLaunchStore.hasLoadedInitialEntitlements,
                lastKnownProUnlocked: coldLaunchStore.lastKnownProUnlocked,
                isDebugBuild: false
            )
        )
    }

    func testDeepLinkAcceptsTermAppAndAmberTTYSchemesAndOpenHostsTab() throws {
        let hostID = UUID()
        let sessionID = UUID()

        XCTAssertEqual(TermAppDeepLink.openHostsTab.url.absoluteString, "termapp://hosts")
        XCTAssertEqual(TermAppDeepLink.parse(TermAppDeepLink.openHostsTab.url), .openHostsTab)

        let amberHosts = try XCTUnwrap(URL(string: "ambertty://hosts"))
        XCTAssertEqual(TermAppDeepLink.parse(amberHosts), .openHostsTab)

        let amberConnect = try XCTUnwrap(URL(string: "AMBERTTY://HOST/\(hostID.uuidString)"))
        XCTAssertEqual(TermAppDeepLink.parse(amberConnect), .connectHost(hostID: hostID))

        let amberAgent = try XCTUnwrap(
            URL(string: "ambertty://agent/\(hostID.uuidString)?agent=agy&session=termapp-ai-agy-app")
        )
        XCTAssertEqual(
            TermAppDeepLink.parse(amberAgent),
            .launchAgent(hostID: hostID, agentSlug: "agy", sessionName: "termapp-ai-agy-app")
        )

        let amberSession = try XCTUnwrap(URL(string: "ambertty://session/\(sessionID.uuidString)"))
        XCTAssertEqual(TermAppDeepLink.parse(amberSession), .focusSession(sessionID: sessionID))

        let amberAgentsTab = try XCTUnwrap(URL(string: "ambertty://agents"))
        XCTAssertEqual(TermAppDeepLink.parse(amberAgentsTab), .openAgentsTab)

        // Malformed / sentinel URLs must return nil.
        XCTAssertNil(TermAppDeepLink.parse(try XCTUnwrap(URL(string: "ambertty://hosts/extra"))))
        XCTAssertNil(
            TermAppDeepLink.parse(
                try XCTUnwrap(URL(string: "termapp://host/00000000-0000-0000-0000-000000000000"))
            )
        )

        // Verify CFBundleURLSchemes in app bundle Info.plist includes both schemes.
        let urlTypes = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        let schemes = Set(urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] })
        XCTAssertTrue(schemes.contains("termapp"))
        XCTAssertTrue(schemes.contains("ambertty"))
    }

    @MainActor
    func testLiveActivityURLIncludesAgentQueryParamsAndPromotesFallbackOnColdLaunchEviction() throws {
        let sessionID = UUID()
        let hostID = UUID()
        let url = TermAppDeepLink.liveActivityURL(
            sessionID: sessionID,
            hostID: hostID,
            agentSlug: "claude",
            sessionName: "termapp-ai-claude-service"
        )

        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let queryMap = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(queryMap["hostID"], hostID.uuidString)
        XCTAssertEqual(queryMap["agentSlug"], "claude")
        XCTAssertEqual(queryMap["sessionName"], "termapp-ai-claude-service")

        XCTAssertEqual(TermAppDeepLink.parse(url), .focusSession(sessionID: sessionID))
        XCTAssertEqual(
            TermAppDeepLink.parseAgentFallback(from: url),
            .launchAgent(hostID: hostID, agentSlug: "claude", sessionName: "termapp-ai-claude-service")
        )

        // Warm launch: live session exists -> keeps .focusSession(sessionID).
        let warmRouter = DeepLinkRouter()
        XCTAssertTrue(warmRouter.enqueue(url: url, hasLiveSession: { $0 == sessionID }))
        XCTAssertEqual(warmRouter.pendingLink, .focusSession(sessionID: sessionID))

        // Cold launch after process eviction: live session absent -> promotes to .launchAgent(...).
        let coldRouter = DeepLinkRouter()
        XCTAssertTrue(coldRouter.enqueue(url: url, hasLiveSession: { _ in false }))
        XCTAssertEqual(
            coldRouter.pendingLink,
            .launchAgent(hostID: hostID, agentSlug: "claude", sessionName: "termapp-ai-claude-service")
        )
    }

    @MainActor
    func testDeepLinkRouterHoldsWhileAppLockedAndProducesOpenAgentControlUserInfo() {
        XCTAssertEqual(
            Notification.Name.termDismissModalsForDeepLink.rawValue,
            "termapp.dismissModalsForDeepLink"
        )
        XCTAssertEqual(
            Notification.Name.termOpenAgentControl.rawValue,
            "termapp.openAgentControl"
        )

        let router = DeepLinkRouter()
        let hostID = UUID()
        let link = TermAppDeepLink.launchAgent(
            hostID: hostID,
            agentSlug: "codex",
            sessionName: "termapp-ai-codex-worker"
        )
        router.enqueue(link)

        // Held while locked:
        XCTAssertNil(router.consumePendingLink(isAppLocked: true))
        XCTAssertNil(router.consumePendingRootLink(isAppLocked: true))
        XCTAssertEqual(router.pendingLink, link)
        XCTAssertEqual(router.pendingRootLink, link)

        // Consumed cleanly once unlocked:
        let rootLink = router.consumePendingRootLink(isAppLocked: false)
        let tabLink = router.consumePendingLink(isAppLocked: false)
        XCTAssertEqual(rootLink, link)
        XCTAssertEqual(tabLink, link)
        XCTAssertNil(router.pendingLink)
        XCTAssertNil(router.pendingRootLink)

        let userInfo = router.openAgentControlUserInfo(for: link)
        XCTAssertEqual(userInfo?["hostID"] as? UUID, hostID)
        XCTAssertEqual(userInfo?["sessionName"] as? String, "termapp-ai-codex-worker")
        XCTAssertEqual(userInfo?["agentSlug"] as? String, "codex")

        XCTAssertNil(router.openAgentControlUserInfo(for: .openHostsTab))
        XCTAssertNil(router.openAgentControlUserInfo(for: .openAgentsTab))
        XCTAssertNil(router.openAgentControlUserInfo(for: .connectHost(hostID: hostID)))
    }

    @MainActor
    func testWidgetSyncBuildAgentSnapshotsMapsDetachedInboxStatusAndPreviewSnippet() {
        let hostID = UUID()
        let t0 = Date(timeIntervalSince1970: 1_770_000_000)

        let blockedDetached = CachedAISession(
            hostID: hostID,
            hostLabel: "Prod Mac",
            sessionName: "termapp-ai-claude-api",
            agentSlug: "claude",
            projectSlug: "api",
            lastSeenAt: t0,
            lastInboxStatus: .blocked,
            previewSnippet: "  Allow git push? [y/N]  "
        )
        let workingDetached = CachedAISession(
            hostID: hostID,
            hostLabel: "Prod Mac",
            sessionName: "termapp-ai-codex-ui",
            agentSlug: "codex",
            projectSlug: "ui",
            lastSeenAt: t0.addingTimeInterval(10),
            lastInboxStatus: .working,
            previewSnippet: "Running test suite"
        )
        let doneUnacknowledged = CachedAISession(
            hostID: hostID,
            hostLabel: "Prod Mac",
            sessionName: "termapp-ai-agy-docs",
            agentSlug: "agy",
            projectSlug: "docs",
            lastSeenAt: t0.addingTimeInterval(20),
            lastInboxStatus: .done,
            previewSnippet: "All checks passed."
        )
        let ackSnippet = "Earlier summary"
        let doneAcknowledged = CachedAISession(
            hostID: hostID,
            hostLabel: "Prod Mac",
            sessionName: "termapp-ai-aider-tools",
            agentSlug: "aider",
            projectSlug: "tools",
            lastSeenAt: t0.addingTimeInterval(30),
            lastInboxStatus: .done,
            previewSnippet: ackSnippet,
            acknowledgedAt: t0.addingTimeInterval(35),
            lastPreviewHash: AISessionCacheStore.previewHash(for: ackSnippet)
        )

        let snapshots = WidgetSyncCoordinator.buildAgentSnapshots(
            liveSessions: [],
            cachedSessions: [doneAcknowledged, doneUnacknowledged, workingDetached, blockedDetached],
            now: t0.addingTimeInterval(40)
        )

        XCTAssertEqual(snapshots.count, 4)
        XCTAssertEqual(snapshots.map(\.status), [.approval, .running, .done, .idle])
        XCTAssertEqual(snapshots[0].sessionName, "termapp-ai-claude-api")
        XCTAssertEqual(snapshots[0].promptSnippet, "Allow git push? [y/N]")
        XCTAssertEqual(snapshots[1].sessionName, "termapp-ai-codex-ui")
        XCTAssertEqual(snapshots[1].promptSnippet, "Running test suite")
        XCTAssertEqual(snapshots[2].sessionName, "termapp-ai-agy-docs")
        XCTAssertEqual(snapshots[2].promptSnippet, "All checks passed.")
        XCTAssertEqual(snapshots[3].sessionName, "termapp-ai-aider-tools")
    }

    @MainActor
    func testResumeAgentIntentFallsBackToMostRecentCachedAISessionWhenLastOpenIsNil() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "resume-intent")
        defer { cleanup() }

        let hostID = UUID()
        // Non-AI plain tmux session is newer, but must be skipped by `.first(where: \.isAISession)`.
        let plainShell = CachedAISession(
            hostID: hostID,
            hostLabel: "Build Server",
            sessionName: "plain-zsh",
            agentSlug: "",
            projectSlug: "plain-zsh",
            isTermAppManaged: false,
            lastSeenAt: Date(timeIntervalSince1970: 1_770_000_900),
            wasOpenInApp: false
        )
        let olderDetachedAI = CachedAISession(
            hostID: hostID,
            hostLabel: "Build Server",
            sessionName: "termapp-ai-aider-legacy",
            agentSlug: "aider",
            projectSlug: "legacy",
            lastSeenAt: Date(timeIntervalSince1970: 1_770_000_100),
            wasOpenInApp: false
        )
        let newestDetachedAI = CachedAISession(
            hostID: hostID,
            hostLabel: "Build Server",
            sessionName: "termapp-ai-claude-latest",
            agentSlug: "claude",
            projectSlug: "latest",
            lastSeenAt: Date(timeIntervalSince1970: 1_770_000_500),
            wasOpenInApp: false
        )

        AISessionCacheStore.upsert(plainShell, defaults: defaults)
        AISessionCacheStore.upsert(olderDetachedAI, defaults: defaults)
        AISessionCacheStore.upsert(newestDetachedAI, defaults: defaults)
        XCTAssertNil(AISessionCacheStore.lastOpenSession(defaults: defaults))

        let router = DeepLinkRouter()
        ResumeAgentIntent().enqueue(into: router, cacheDefaults: defaults)
        XCTAssertEqual(
            router.consumePendingLink(),
            .launchAgent(
                hostID: hostID,
                agentSlug: "claude",
                sessionName: "termapp-ai-claude-latest"
            )
        )
    }

    // MARK: - 4. P0-13, P1-5 & P2-6: Quick Switcher Safety, Free-Tier Consistency & Landscape

    @MainActor
    func testQuickSwitcherSnippetBadgeConfirmationFreeTierGatingAndLandscapeSpacer() {
        // 1. Snippet row badge displays "RUN IN <sessionTitle>" or "COPY" across all size classes.
        XCTAssertEqual(
            GlobalQuickSwitcherEngine.snippetActionBadgeTitle(targetSessionTitle: "Prod Bastion"),
            "RUN IN Prod Bastion"
        )
        XCTAssertEqual(
            GlobalQuickSwitcherEngine.snippetActionBadgeTitle(targetSessionTitle: "   "),
            "COPY"
        )
        XCTAssertEqual(
            GlobalQuickSwitcherEngine.snippetActionBadgeTitle(targetSessionTitle: nil),
            "COPY"
        )

        // 2. Snippet execution confirmation required when multi-line OR when no terminal tab is visible.
        let singleLine = CommandSnippet(name: "Status", command: "git status")
        let multiLine = CommandSnippet(name: "Deploy", command: "git pull\nsystemctl restart app")
        XCTAssertFalse(
            RootView.shouldConfirmQuickSwitcherSnippetExecution(
                snippet: singleLine,
                anyTerminalVisible: true
            )
        )
        XCTAssertTrue(
            RootView.shouldConfirmQuickSwitcherSnippetExecution(
                snippet: multiLine,
                anyTerminalVisible: true
            )
        )
        XCTAssertTrue(
            RootView.shouldConfirmQuickSwitcherSnippetExecution(
                snippet: singleLine,
                anyTerminalVisible: false
            )
        )

        // 3. RootView.effectiveBlockedAgentsCount returns 0 when Free/expired.
        let hostID = UUID()
        let blockedCached = CachedAISession(
            hostID: hostID,
            hostLabel: "Prod",
            sessionName: "termapp-ai-claude-api",
            agentSlug: "claude",
            projectSlug: "api",
            lastInboxStatus: .blocked,
            previewSnippet: "Approve?"
        )
        XCTAssertEqual(
            RootView.effectiveBlockedAgentsCount(
                isProUnlocked: false,
                liveSessions: [],
                cachedSessions: [blockedCached]
            ),
            0
        )
        XCTAssertEqual(
            RootView.effectiveBlockedAgentsCount(
                isProUnlocked: true,
                liveSessions: [],
                cachedSessions: [blockedCached]
            ),
            1
        )

        // 4. PRO pill shown only on AI Agent & VNC rows when !isProUnlocked.
        let agentEntry = GlobalQuickSwitcherAgentEntry(
            hostID: hostID,
            hostLabel: "Prod",
            sessionName: "termapp-ai-claude-api",
            agentSlug: "claude",
            agentName: "Claude Code"
        )
        let vncEntry = GlobalQuickSwitcherVNCEntry(
            connection: VNCSavedConnection(label: "Studio", hostname: "10.0.0.5", port: 5900)
        )
        let hostEntry = GlobalQuickSwitcherHostEntry(
            id: hostID,
            label: "Prod",
            hostname: "10.0.0.2"
        )
        XCTAssertTrue(GlobalQuickSwitcherView.showsProBadge(for: .agentSession(agentEntry), isProUnlocked: false))
        XCTAssertTrue(GlobalQuickSwitcherView.showsProBadge(for: .savedVNC(vncEntry), isProUnlocked: false))
        XCTAssertFalse(GlobalQuickSwitcherView.showsProBadge(for: .savedHost(hostEntry), isProUnlocked: false))
        XCTAssertFalse(GlobalQuickSwitcherView.showsProBadge(for: .snippet(singleLine), isProUnlocked: false))
        XCTAssertFalse(GlobalQuickSwitcherView.showsProBadge(for: .section(.agents), isProUnlocked: false))
        XCTAssertFalse(GlobalQuickSwitcherView.showsProBadge(for: .agentSession(agentEntry), isProUnlocked: true))
        XCTAssertFalse(GlobalQuickSwitcherView.showsProBadge(for: .savedVNC(vncEntry), isProUnlocked: true))

        // 5. Landscape top spacer shrinks to 12pt in .compact vertical size class.
        XCTAssertEqual(RootView.quickSwitcherTopSpacerMaxHeight(verticalSizeClass: .compact), 12)
        XCTAssertEqual(RootView.quickSwitcherTopSpacerMaxHeight(verticalSizeClass: .regular), 84)
        XCTAssertEqual(RootView.quickSwitcherTopSpacerMaxHeight(verticalSizeClass: nil), 84)
    }

    // MARK: - 5. P1-6: ScreenAwakeController Battery Drain Fix

    @MainActor
    func testScreenAwakePolicyAndControllerRequireActiveWork() {
        defer { UIApplication.shared.isIdleTimerDisabled = false }

        XCTAssertFalse(
            ScreenAwakePolicy.shouldKeepAwake(
                isEnabled: true,
                isSceneActive: true,
                isAppLocked: false,
                hasActiveWork: false
            )
        )
        XCTAssertTrue(
            ScreenAwakePolicy.shouldKeepAwake(
                isEnabled: true,
                isSceneActive: true,
                isAppLocked: false,
                hasActiveWork: true
            )
        )

        // Sitting on Hosts or Settings with 0 sessions (or only disconnected sessions) has no active work.
        XCTAssertFalse(
            RootView.hasActiveScreenAwakeWork(
                sessionStatuses: [],
                hasActiveVNC: false,
                isPresentingAgentControl: false
            )
        )
        XCTAssertFalse(
            RootView.hasActiveScreenAwakeWork(
                sessionStatuses: [.disconnected],
                hasActiveVNC: false,
                isPresentingAgentControl: false
            )
        )

        // Connected/reconnecting session, VNC desktop, pending VNC tunnel, or AgentRemoteControlView counts as active work.
        XCTAssertTrue(
            RootView.hasActiveScreenAwakeWork(
                sessionStatuses: [.disconnected, .connected],
                hasActiveVNC: false,
                isPresentingAgentControl: false
            )
        )
        XCTAssertTrue(
            RootView.hasActiveScreenAwakeWork(
                sessionStatuses: [.reconnecting],
                hasActiveVNC: false,
                isPresentingAgentControl: false
            )
        )
        XCTAssertTrue(
            RootView.hasActiveScreenAwakeWork(
                sessionStatuses: [],
                hasActiveVNC: true,
                isPresentingAgentControl: false
            )
        )
        XCTAssertTrue(
            RootView.hasActiveScreenAwakeWork(
                sessionStatuses: [],
                hasActiveVNC: false,
                hasPendingVNCTunnel: true,
                isPresentingAgentControl: false
            )
        )
        XCTAssertTrue(
            RootView.hasActiveScreenAwakeWork(
                sessionStatuses: [],
                hasActiveVNC: false,
                isPresentingAgentControl: true
            )
        )

        let controller = ScreenAwakeController()
        controller.update(isEnabled: true, isSceneActive: true, isAppLocked: false, hasActiveWork: false)
        XCTAssertFalse(controller.isAwakeActive)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)

        controller.update(isEnabled: true, isSceneActive: true, isAppLocked: false, hasActiveWork: true)
        XCTAssertTrue(controller.isAwakeActive)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)

        controller.update(isEnabled: true, isSceneActive: true, isAppLocked: false, hasActiveWork: false)
        XCTAssertFalse(controller.isAwakeActive)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
    }

    // MARK: - 6. P1-14: ProPaywallView Dynamic Type & Short-Window Unpin

    func testProPaywallUnpinsBottomDockAtXXLargeDynamicTypeOrShortContainerHeight() {
        // Standard size & >= 560pt height pins the bottom dock.
        XCTAssertTrue(
            ProPaywallView.shouldPinBottomDock(
                dynamicTypeSize: .large,
                verticalSizeClass: .regular,
                containerHeight: 560
            )
        )
        XCTAssertTrue(
            ProPaywallView.shouldPinBottomDock(
                dynamicTypeSize: .xLarge,
                verticalSizeClass: .regular,
                containerHeight: 780
            )
        )

        // >= .xxLarge unpins inline into ScrollView even on tall windows.
        for size: DynamicTypeSize in [.xxLarge, .xxxLarge, .accessibility1, .accessibility3, .accessibility5] {
            XCTAssertFalse(
                ProPaywallView.shouldPinBottomDock(
                    dynamicTypeSize: size,
                    verticalSizeClass: .regular,
                    containerHeight: 900
                ),
                "Expected bottom dock unpinned at DynamicTypeSize \(size)"
            )
        }

        // Container height < 560pt unpins inline even at default Dynamic Type.
        XCTAssertFalse(
            ProPaywallView.shouldPinBottomDock(
                dynamicTypeSize: .large,
                verticalSizeClass: .regular,
                containerHeight: 559
            )
        )
        XCTAssertFalse(
            ProPaywallView.shouldPinBottomDock(
                dynamicTypeSize: .medium,
                verticalSizeClass: nil,
                containerHeight: 420
            )
        )

        // Compact vertical size class (iPhone landscape) also unpins.
        XCTAssertFalse(
            ProPaywallView.shouldPinBottomDock(
                dynamicTypeSize: .large,
                verticalSizeClass: .compact,
                containerHeight: 700
            )
        )
    }

    // MARK: - 7. P1-15 & P2-5: App Lock Hardening, ReviewPrompter, Store Backup, Keychain & Settings

    @MainActor
    func testAppLockSceneTransitionLockingButtonContrastAndCoordinatorNilWindowPreservation() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "applock-hardening")
        defer { cleanup() }

        let center = NotificationCenter()
        let appLock = AppLockManager(defaults: defaults, notificationCenter: center)
        appLock.setEnabled(true)
        XCTAssertFalse(appLock.isLocked)

        // App-wide background notification locks immediately.
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertTrue(appLock.isLocked)

        // Pure scene-transition policy locks when no foregroundActive scenes remain (unless authenticating).
        XCTAssertTrue(
            AppLockManager.shouldLockForRemainingScenes(
                activationStates: [.background, .unattached],
                isAuthenticating: false
            )
        )
        XCTAssertTrue(
            AppLockManager.shouldLockForRemainingScenes(
                activationStates: [],
                isAuthenticating: false
            )
        )
        XCTAssertFalse(
            AppLockManager.shouldLockForRemainingScenes(
                activationStates: [.background, .foregroundActive],
                isAuthenticating: false
            )
        )
        XCTAssertFalse(
            AppLockManager.shouldLockForRemainingScenes(
                activationStates: [.background],
                isAuthenticating: true
            )
        )

        // Coordinator preserves currentScene when hostWindow becomes nil, only clearing on teardown or scene disconnect.
        let coordinator = PrivacyOverlayWindowPresenter.Coordinator(
            appLock: appLock,
            notificationCenter: center
        )
        if let activeScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let tempHostWindow = UIWindow(windowScene: activeScene)
            coordinator.updateHostWindow(tempHostWindow)
            XCTAssertTrue(coordinator.currentScene === activeScene)

            // Transient SwiftUI window detachment (nil window) MUST preserve currentScene!
            coordinator.updateHostWindow(nil)
            XCTAssertNil(coordinator.hostWindow)
            XCTAssertTrue(coordinator.currentScene === activeScene)

            // Scene disconnect notification tears down cleanly.
            center.post(name: UIScene.didDisconnectNotification, object: activeScene)
            XCTAssertNil(coordinator.currentScene)
            XCTAssertNil(coordinator.overlayWindow)
        } else {
            coordinator.updateHostWindow(nil)
            XCTAssertNil(coordinator.hostWindow)
            coordinator.teardown()
        }

        // Dark charcoal ink on amber Unlock button meets high WCAG AA/AAA contrast (> 9:1).
        let amberRGB = try rgbComponents(of: AppLockOverlayView.appleProAmber)
        let inkRGB = try rgbComponents(of: AppLockOverlayView.unlockButtonInk)
        XCTAssertGreaterThanOrEqual(amberRGB.contrastRatio(with: inkRGB), 9.0)
    }

    func testAppReviewPrompterCurrentAppVersionIsCallableFromNonisolatedContext() async {
        let version = await Task.detached {
            AppReviewPrompter.currentAppVersion()
        }.value
        XCTAssertFalse(version.isEmpty)
    }

    func testAppContainerBacksUpSQLiteStoreAndSidecarsBeforeReset() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uxbundle3-store-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURL = tempDir.appendingPathComponent("default.store")
        let walURL = URL(fileURLWithPath: storeURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: storeURL.path + "-shm")

        let storeBytes = Data("precious-user-hosts-sqlite".utf8)
        let walBytes = Data("precious-wal-frames".utf8)
        let shmBytes = Data("precious-shm-index".utf8)
        try storeBytes.write(to: storeURL)
        try walBytes.write(to: walURL)
        try shmBytes.write(to: shmURL)

        let fixedNow = Date(timeIntervalSince1970: 1_775_123_456)
        let backupURL = try XCTUnwrap(
            AppContainer.backupAndRemoveStoreFiles(at: storeURL, now: fixedNow)
        )

        XCTAssertTrue(backupURL.lastPathComponent.contains(".backup-1775123456"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: walURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shmURL.path))

        XCTAssertEqual(try Data(contentsOf: backupURL), storeBytes)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: backupURL.path + "-wal")), walBytes)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: backupURL.path + "-shm")), shmBytes)

        // When no store files exist on disk, backup returns nil without failing.
        XCTAssertNil(AppContainer.backupAndRemoveStoreFiles(at: storeURL, now: fixedNow))
    }

    @MainActor
    func testKeychainSetSynchronizableUpdatesExistingDuplicateTargetAndSyncCoordinatorIncludesVNCPassword() throws {
        // 1. SyncCoordinator promotes knownHosts, hostPassword, AND vncPassword (never SSH private keys).
        XCTAssertEqual(
            Set(SyncCoordinator.promotableKeychainServices),
            Set([KeychainService.knownHosts, KeychainService.hostPassword, KeychainService.vncPassword])
        )

        let mockKeychain = MockKeychainStore()
        try mockKeychain.save(
            Data("local-vnc-secret".utf8),
            service: KeychainService.vncPassword,
            account: "host-1",
            synchronizable: false
        )
        try mockKeychain.save(
            Data("already-synced-vnc".utf8),
            service: KeychainService.vncPassword,
            account: "host-2",
            synchronizable: true
        )
        SyncCoordinator.promoteKeychainItems(
            store: mockKeychain,
            logger: Logger(subsystem: "com.peculiarengineer.termapp.tests", category: "sync")
        )
        XCTAssertEqual(
            mockKeychain.promotedCalls,
            ["\(KeychainService.vncPassword):host-1"]
        )

        // 2. Real KeychainStore.setSynchronizable overwrites stale cloud item via SecItemUpdate on errSecDuplicateItem.
        let store = KeychainStore()
        let testService = "com.peculiarengineer.termapp.tests.uxbundle3.keychain.\(UUID().uuidString)"
        let testAccount = UUID().uuidString
        defer { try? store.delete(service: testService, account: testAccount) }

        do {
            // Seed a stale synchronizable item DIRECTLY in Keychain, plus a newer non-synchronizable local item.
            let staleSyncedAttrs: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: testService,
                kSecAttrAccount as String: testAccount,
                kSecValueData as String: Data("stale-cloud-secret".utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
                kSecAttrSynchronizable as String: kCFBooleanTrue!,
            ]
            let syncedAddStatus = SecItemAdd(staleSyncedAttrs as CFDictionary, nil)
            if syncedAddStatus == errSecMissingEntitlement || syncedAddStatus == errSecNotAvailable {
                throw XCTSkip("Synchronizable Keychain entitlement unavailable in this simulator configuration")
            }
            XCTAssertEqual(syncedAddStatus, errSecSuccess)

            let freshLocalAttrs: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: testService,
                kSecAttrAccount as String: testAccount,
                kSecValueData as String: Data("fresh-local-secret".utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecAttrSynchronizable as String: kCFBooleanFalse!,
            ]
            XCTAssertEqual(SecItemAdd(freshLocalAttrs as CFDictionary, nil), errSecSuccess)

            // Promoting local -> synchronizable must overwrite the stale cloud copy with "fresh-local-secret"
            // and delete the non-synchronizable copy.
            try store.setSynchronizable(true, service: testService, account: testAccount)

            XCTAssertEqual(
                try store.read(service: testService, account: testAccount, synchronizable: true),
                Data("fresh-local-secret".utf8)
            )
            XCTAssertNil(try store.read(service: testService, account: testAccount, synchronizable: false))
        } catch let error as KeychainError where error.status == errSecMissingEntitlement || error.status == errSecNotAvailable {
            throw XCTSkip("Synchronizable Keychain unavailable (\(error.status))")
        }
    }

    func testSettingsRequiresRestartForSyncChangeWhenToggleDiffersFromLaunchState() {
        XCTAssertFalse(SettingsView.requiresRestartForSyncChange(syncEnabled: false, syncEnabledAtLaunch: false))
        XCTAssertFalse(SettingsView.requiresRestartForSyncChange(syncEnabled: true, syncEnabledAtLaunch: true))
        XCTAssertTrue(SettingsView.requiresRestartForSyncChange(syncEnabled: true, syncEnabledAtLaunch: false))
        XCTAssertTrue(SettingsView.requiresRestartForSyncChange(syncEnabled: false, syncEnabledAtLaunch: true))
    }

    // MARK: - Helpers

    private func rgbComponents(of color: SwiftUI.Color) throws -> TerminalTheme.RGB {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        let resolved = UIColor(color)
        XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
        return TerminalTheme.RGB(
            UInt8((r * 255).rounded()),
            UInt8((g * 255).rounded()),
            UInt8((b * 255).rounded())
        )
    }
}

private final class MockKeychainStore: KeychainStoring, @unchecked Sendable {
    struct Entry {
        var data: Data
        var synchronizable: Bool
    }

    private let lock = OSAllocatedUnfairLock(initialState: [String: [Entry]]())
    private let promotedLock = OSAllocatedUnfairLock(initialState: [String]())

    var promotedCalls: [String] {
        promotedLock.withLock { $0 }
    }

    private func key(_ service: String, _ account: String) -> String {
        "\(service)::\(account)"
    }

    func save(_ data: Data, service: String, account: String, synchronizable: Bool) throws {
        lock.withLock { map in
            map[key(service, account)] = [Entry(data: data, synchronizable: synchronizable)]
        }
    }

    func read(service: String, account: String) throws -> Data? {
        if let synced = try read(service: service, account: account, synchronizable: true) {
            return synced
        }
        return try read(service: service, account: account, synchronizable: false)
    }

    func read(service: String, account: String, synchronizable: Bool) throws -> Data? {
        lock.withLock { map in
            map[key(service, account)]?.first(where: { $0.synchronizable == synchronizable })?.data
        }
    }

    func readAll(service: String) throws -> [(account: String, data: Data, synchronizable: Bool)] {
        lock.withLock { map in
            var results: [(account: String, data: Data, synchronizable: Bool)] = []
            let prefix = "\(service)::"
            for (compoundKey, entries) in map where compoundKey.hasPrefix(prefix) {
                let account = String(compoundKey.dropFirst(prefix.count))
                for entry in entries {
                    results.append((account: account, data: entry.data, synchronizable: entry.synchronizable))
                }
            }
            return results
        }
    }

    func accountExists(service: String, account: String, synchronizable: Bool?) throws -> Bool {
        lock.withLock { map in
            guard let entries = map[key(service, account)] else { return false }
            if let synchronizable {
                return entries.contains(where: { $0.synchronizable == synchronizable })
            }
            return !entries.isEmpty
        }
    }

    func listAccounts(service: String) throws -> Set<String> {
        let all = try readAll(service: service)
        return Set(all.map(\.account))
    }

    func delete(service: String, account: String) throws {
        lock.withLock { map in
            map.removeValue(forKey: key(service, account))
        }
    }

    func setSynchronizable(_ synchronizable: Bool, service: String, account: String) throws {
        promotedLock.withLock { $0.append("\(service):\(account)") }
        lock.withLock { map in
            guard var entries = map[key(service, account)],
                  let opposite = entries.first(where: { $0.synchronizable == !synchronizable }) else {
                return
            }
            entries = [Entry(data: opposite.data, synchronizable: synchronizable)]
            map[key(service, account)] = entries
        }
    }
}
