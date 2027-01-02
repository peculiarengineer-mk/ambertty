import Foundation
import os
import SSHKit
import Store
import SwiftUI
import TermUI
import UIKit
import XCTest
@testable import TermApp

private final class MockHalfOpenSession: Session, @unchecked Sendable {
    private struct State {
        var execError: Error
        var execCallCount = 0
        var probeCallCount = 0
    }

    private let lock: OSAllocatedUnfairLock<State>
    private let probeExpectation: XCTestExpectation?

    init(execError: Error, probeExpectation: XCTestExpectation? = nil) {
        self.lock = OSAllocatedUnfairLock(initialState: State(execError: execError))
        self.probeExpectation = probeExpectation
    }

    var execCallCount: Int {
        lock.withLock { $0.execCallCount }
    }

    var probeCallCount: Int {
        lock.withLock { $0.probeCallCount }
    }

    func connect(verifyHostKey: @Sendable (HostKey) async -> HostKeyDecision) async throws {}
    func write(_ data: Data) async throws {}
    func resize(cols: Int, rows: Int) async throws {}
    var output: AsyncStream<Data> { AsyncStream { $0.finish() } }
    var state: AsyncStream<SessionState> { AsyncStream { $0.finish() } }
    func close() async {}

    func probe(timeout: Duration) async -> Bool {
        lock.withLock { $0.probeCallCount += 1 }
        probeExpectation?.fulfill()
        return false
    }

    func exec(_ command: String, timeout: Duration) async throws -> SSHExecResult {
        let errorToThrow = lock.withLock { state -> Error in
            state.execCallCount += 1
            return state.execError
        }
        throw errorToThrow
    }
}

private final class MockMediaUploadTransport: AgentMediaUploadTransport, @unchecked Sendable {
    private struct State {
        var sftpError: Error?
        var failExecAtIndex: Int?
        var sftpUploads: [(path: String, bytes: Data, permissions: Int)] = []
        var executedCommands: [String] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(sftpError: Error? = nil, failExecAtIndex: Int? = nil) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(sftpError: sftpError, failExecAtIndex: failExecAtIndex)
        )
    }

    var sftpUploads: [(path: String, bytes: Data, permissions: Int)] {
        lock.withLock { $0.sftpUploads }
    }

    var executedCommands: [String] {
        lock.withLock { $0.executedCommands }
    }

    func uploadViaSFTP(data: Data, remotePath: String, permissions: Int) async throws {
        if let err = lock.withLock({ $0.sftpError }) {
            throw err
        }
        lock.withLock {
            $0.sftpUploads.append((remotePath, data, permissions))
        }
    }

    func execCommand(_ command: String, timeout: Duration) async throws -> SSHExecResult {
        let (index, failIndex) = lock.withLock { state -> (Int, Int?) in
            let current = state.executedCommands.count
            state.executedCommands.append(command)
            return (current, state.failExecAtIndex)
        }
        if let failIndex, index == failIndex {
            return SSHExecResult(stdout: "", stderr: "disk quota exceeded", exitCode: 1)
        }
        return SSHExecResult(stdout: "", stderr: "", exitCode: 0)
    }
}

@MainActor
final class QAUXBundle1Tests: XCTestCase {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "termapp.tests.qauxbundle1.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func makeInboxItem(
        hostID: UUID = UUID(),
        hostLabel: String = "studio-build-host",
        sessionName: String = "termapp-ai-claude-webapp",
        agentSlug: String = "claude",
        agentName: String = "Claude Code",
        status: AgentInboxStatus = .idle
    ) -> AgentInboxItem {
        AgentInboxItem(
            id: AgentInboxReducer.deduplicationKey(hostID: hostID, sessionName: sessionName),
            hostID: hostID,
            hostLabel: hostLabel,
            sessionName: sessionName,
            agentSlug: agentSlug,
            agentName: agentName,
            agentSymbol: "sparkles",
            agentColorToken: "amber",
            projectSlug: "webapp",
            currentPath: "/srv/projects/webapp",
            status: status,
            previewLines: ["Ready for next instruction"],
            blockedPrompt: nil,
            lastActivityAt: Date(timeIntervalSince1970: 1_760_000_000),
            source: .remote(isCached: false),
            isConnected: true
        )
    }

    // MARK: - P0-2: Zero Prompt Vaporization & Reliable Delivery

    func testFailedOptimisticMessageNeverVaporizesAfterTimeoutOrHistoricalTranscriptMatch() {
        let now = Date()
        let failed = OptimisticUserMessage(
            text: "yes",
            sentAt: now.addingTimeInterval(-45),
            isDelivered: false,
            failureMessage: "Host timed out."
        )
        let expiredDelivered = OptimisticUserMessage(
            text: "Old delivered prompt",
            sentAt: now.addingTimeInterval(-12),
            isDelivered: true
        )

        let remaining = AgentOptimisticReconciler.unconfirmedMessages(
            [failed, expiredDelivered],
            blocks: [.userMessage(id: "u1", text: "yes")],
            rawTranscript: "❯ yes\nCompleted previous step.",
            now: now
        )

        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.id, failed.id)
        XCTAssertTrue(remaining.first?.isFailed == true)
        XCTAssertEqual(remaining.first?.failureMessage, "Host timed out.")
    }

    func testFailedQueuedPromptReinsertsAtIndexZeroWithoutLoss() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = AgentComposerStateStore(defaults: defaults, storageKey: "test.composer")
        let sessionKey = "host-1::termapp-ai-claude-api"
        let first = QueuedAgentPrompt(text: "Run full test suite")
        let second = QueuedAgentPrompt(text: "Open draft pull request")

        store.enqueuePrompt(first, for: sessionKey)
        store.enqueuePrompt(second, for: sessionKey)

        let dequeued = store.dequeueNextPrompt(for: sessionKey)
        XCTAssertEqual(dequeued?.id, first.id)
        XCTAssertEqual(store.queuedPrompts(for: sessionKey).map(\.text), ["Open draft pull request"])

        // Simulated send failure re-inserts at index 0 ahead of subsequently queued work.
        store.reinsertPromptAtFront(first, for: sessionKey)
        XCTAssertEqual(
            store.queuedPrompts(for: sessionKey).map(\.text),
            ["Run full test suite", "Open draft pull request"]
        )
    }

    func testShouldUseLiveBridgeFastPathBypassesBlindBridgeSendForTmuxBackedSessions() {
        // tmux-backed sessions with a Host MUST go through verified AgentAuthHelper.exec(tmux send-keys), not blind bridge.send.
        XCTAssertFalse(
            AgentRemoteControlView.shouldUseLiveBridgeFastPath(
                allowLiveFastPath: true,
                hasHost: true,
                liveSessionIsTmuxBacked: true,
                selectedPaneID: nil
            )
        )

        // Multi-pane selection must never use blind bridge.send even for non-tmux sessions.
        XCTAssertFalse(
            AgentRemoteControlView.shouldUseLiveBridgeFastPath(
                allowLiveFastPath: true,
                hasHost: true,
                liveSessionIsTmuxBacked: false,
                selectedPaneID: "%2"
            )
        )

        // Non-tmux direct PTY sessions (tmux missing on remote host) may use probed live bridge path.
        XCTAssertTrue(
            AgentRemoteControlView.shouldUseLiveBridgeFastPath(
                allowLiveFastPath: true,
                hasHost: true,
                liveSessionIsTmuxBacked: false,
                selectedPaneID: nil
            )
        )
    }

    func testRestoreFailedPromptToComposerPreservesInProgressTyping() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = AgentComposerStateStore(defaults: defaults, storageKey: "test.restore")
        let key = "host-1::session-a"

        // Empty composer -> restores verbatim.
        let restoredEmpty = store.restoreFailedPromptToComposer("Refactor auth middleware", for: key)
        XCTAssertEqual(restoredEmpty, "Refactor auth middleware")
        XCTAssertEqual(store.draftPrompt(for: key), "Refactor auth middleware")

        // User already started typing something new -> preserves both without clobbering.
        store.setDraftPrompt("Also check rate limits", for: key)
        let restoredMerged = store.restoreFailedPromptToComposer("Refactor auth middleware", for: key)
        XCTAssertEqual(restoredMerged, "Refactor auth middleware\nAlso check rate limits")
    }

    // MARK: - P0-3: Session-Keyed Draft, Attachment & Queue Persistence Store

    func testComposerStateStoreIsolatesAndPersistsDraftsAttachmentsAndQueuesAcrossInstances() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let hostA = UUID()
        let hostB = UUID()
        let keyA = AgentComposerStateStore.sessionKey(hostID: hostA, sessionName: "termapp-ai-claude-alpha")
        let keyB = AgentComposerStateStore.sessionKey(hostID: hostB, sessionName: "termapp-ai-codex-beta")

        do {
            let store = AgentComposerStateStore(defaults: defaults, storageKey: "agents.composer.test")
            store.setDraftPrompt("Inspect layout constraints", for: keyA)
            store.addAttachmentPath("/tmp/ambertty-attach-100-abc.png", for: keyA)
            store.addAttachmentPath("/tmp/ambertty-attach-100-abc.png", for: keyA) // duplicate ignored
            store.enqueuePrompt(QueuedAgentPrompt(text: "Verify dark mode"), for: keyA)

            store.setDraftPrompt("Fix flaky migration", for: keyB)
        }

        // Reload in a brand-new store instance (simulating Back navigation / split-pane switch / app relaunch).
        let reloaded = AgentComposerStateStore(defaults: defaults, storageKey: "agents.composer.test")
        XCTAssertEqual(reloaded.draftPrompt(for: keyA), "Inspect layout constraints")
        XCTAssertEqual(reloaded.attachmentPaths(for: keyA), ["/tmp/ambertty-attach-100-abc.png"])
        XCTAssertEqual(reloaded.queuedPrompts(for: keyA).map(\.text), ["Verify dark mode"])
        XCTAssertEqual(reloaded.draftPrompt(for: keyB), "Fix flaky migration")
        XCTAssertTrue(reloaded.attachmentPaths(for: keyB).isEmpty)
        XCTAssertTrue(reloaded.queuedPrompts(for: keyB).isEmpty)

        // Composing outgoing prompt prepends attachment paths cleanly and avoids duplicating paths already in text.
        let outgoing = reloaded.consumeDraftAndAttachments(for: keyA)
        XCTAssertEqual(outgoing, "/tmp/ambertty-attach-100-abc.png Inspect layout constraints")
        XCTAssertEqual(reloaded.draftPrompt(for: keyA), "")
        XCTAssertTrue(reloaded.attachmentPaths(for: keyA).isEmpty)
        // Queue remains intact after sending current draft.
        XCTAssertEqual(reloaded.queuedPrompts(for: keyA).count, 1)

        reloaded.clearSession(keyA)
        reloaded.clearSession(keyB)
        XCTAssertNil(defaults.data(forKey: "agents.composer.test"))
    }

    // MARK: - P0-6: Half-Open SSH Fallback, Liveness Probe, Reconnect CTA & AppLock Pause

    func testAgentAuthHelperExecCatchesTimeoutAndConnectionFailedProbesDeadSessionAndFallsBack() async throws {
        let timeoutProbeExpectation = expectation(description: "Probes dead session on SSHError.timeout")
        let deadTimeoutSession = MockHalfOpenSession(
            execError: SSHError.timeout,
            probeExpectation: timeoutProbeExpectation
        )
        let target1 = AgentHostTarget(
            label: "Staging",
            hostname: "staging.example.test",
            authMethod: "key",
            activeSession: deadTimeoutSession
        )

        let fallbackResult1 = try await AgentAuthHelper.exec(
            "tmux capture-pane -p",
            on: target1,
            timeout: .seconds(5)
        ) { command, _, _ in
            SSHExecResult(stdout: "fallback-ok:\(command)", stderr: "", exitCode: 0)
        }

        XCTAssertEqual(fallbackResult1.exitCode, 0)
        XCTAssertEqual(fallbackResult1.stdout, "fallback-ok:tmux capture-pane -p")
        XCTAssertEqual(deadTimeoutSession.execCallCount, 1)
        await fulfillment(of: [timeoutProbeExpectation], timeout: 2.0)
        XCTAssertEqual(deadTimeoutSession.probeCallCount, 1)

        // Also verify SSHError.connectionFailed triggers background probe + ephemeral fallback.
        let connFailedProbeExpectation = expectation(description: "Probes dead session on SSHError.connectionFailed")
        let deadConnSession = MockHalfOpenSession(
            execError: SSHError.connectionFailed("broken pipe"),
            probeExpectation: connFailedProbeExpectation
        )
        let target2 = AgentHostTarget(
            label: "Prod",
            hostname: "prod.example.test",
            authMethod: "key",
            activeSession: deadConnSession
        )

        let fallbackResult2 = try await AgentAuthHelper.exec(
            "tmux list-sessions",
            on: target2,
            timeout: .seconds(5)
        ) { _, _, _ in
            SSHExecResult(stdout: "recovered", stderr: "", exitCode: 0)
        }
        XCTAssertEqual(fallbackResult2.stdout, "recovered")
        await fulfillment(of: [connFailedProbeExpectation], timeout: 2.0)
        XCTAssertEqual(deadConnSession.probeCallCount, 1)
    }

    func testRequiresInteractiveReconnectAndAppLockPollingGates() {
        XCTAssertTrue(
            AgentRemoteControlView.requiresInteractiveReconnect(
                for: AgentRemoteError.needsInteractiveAuth("2FA required")
            )
        )
        XCTAssertTrue(
            AgentRemoteControlView.requiresInteractiveReconnect(
                for: AgentRemoteError.untrustedHostKey("Untrusted key")
            )
        )
        XCTAssertTrue(
            AgentRemoteControlView.requiresInteractiveReconnect(
                for: SSHError.authenticationFailed("Public key rejected")
            )
        )
        XCTAssertTrue(
            AgentRemoteControlView.requiresInteractiveReconnect(
                for: SSHError.hostKeyRejected
            )
        )
        XCTAssertFalse(
            AgentRemoteControlView.requiresInteractiveReconnect(
                for: AgentRemoteError.commandFailed("Timed out")
            )
        )
        XCTAssertFalse(
            AgentRemoteControlView.requiresInteractiveReconnect(
                for: SSHError.timeout
            )
        )

        // AppLock pauses polling in both AgentRemoteControlView and AgentsDashboardView and resumes immediately on unlock.
        XCTAssertTrue(
            AgentPollCadence.shouldPoll(
                scenePhaseIsActive: true,
                isAppLocked: false,
                hasHost: true,
                isSessionEnded: false
            )
        )
        XCTAssertFalse(
            AgentPollCadence.shouldPoll(
                scenePhaseIsActive: true,
                isAppLocked: true,
                hasHost: true,
                isSessionEnded: false
            )
        )
        XCTAssertFalse(
            AgentPollCadence.shouldPoll(
                scenePhaseIsActive: true,
                isAppLocked: false,
                hasHost: true,
                isSessionEnded: true
            )
        )
        XCTAssertFalse(
            AgentsDashboardView.shouldRunAutoPoll(
                isProUnlocked: true,
                autoRefreshEnabled: true,
                scenePhaseIsActive: true,
                isAppLocked: true,
                hostCount: 2
            )
        )
        XCTAssertTrue(
            AgentsDashboardView.shouldRunAutoPoll(
                isProUnlocked: true,
                autoRefreshEnabled: true,
                scenePhaseIsActive: true,
                isAppLocked: false,
                hostCount: 2
            )
        )
    }

    // MARK: - P0-14 & P1-14: AgentDecisionCard, Landscape 844x390, 320pt & Dynamic Type

    func testDecisionCardAndLandscapeViewportBudgetsPreventTopCollisionAndComposerClipping() {
        // Portrait iPhone (844pt) & 320x568 compact portrait
        let portraitMetrics = AgentDecisionCard.LayoutMetrics.resolve(
            availableViewportHeight: 800,
            isCompactVertical: false
        )
        XCTAssertGreaterThanOrEqual(portraitMetrics.maxCardHeight / 800.0, 0.42)
        XCTAssertLessThanOrEqual(portraitMetrics.maxCardHeight / 800.0, 0.48)

        // iPhone Landscape 844x390 (~346pt below inline nav bar)
        let landscapeSafeHeight: CGFloat = 346
        let landscapeCardMetrics = AgentDecisionCard.LayoutMetrics.resolve(
            availableViewportHeight: landscapeSafeHeight,
            isCompactVertical: true
        )
        XCTAssertGreaterThanOrEqual(landscapeCardMetrics.maxCardHeight / landscapeSafeHeight, 0.42)
        XCTAssertLessThanOrEqual(landscapeCardMetrics.maxCardHeight / landscapeSafeHeight, 0.48)

        let minTranscriptH = AgentRemoteControlView.minimumTranscriptHeight(isCompactVertical: true)
        XCTAssertGreaterThanOrEqual(minTranscriptH, 90)

        let compactComposer = AgentComposerCompactMetrics.resolve(isCompactVertical: true)
        let regularComposer = AgentComposerCompactMetrics.resolve(isCompactVertical: false)
        XCTAssertLessThan(compactComposer.textFieldMinHeight, regularComposer.textFieldMinHeight)
        XCTAssertLessThan(compactComposer.sendButtonSize, regularComposer.sendButtonSize)

        let estimatedEmptyCompactComposerHeight =
            compactComposer.textFieldMinHeight
            + compactComposer.textFieldTopPadding
            + compactComposer.textFieldBottomPadding
            + compactComposer.sendButtonSize
            + compactComposer.actionRowTopPadding
            + compactComposer.actionRowBottomPadding
            + compactComposer.outerTopPadding
            + compactComposer.outerBottomPadding
        XCTAssertLessThanOrEqual(
            minTranscriptH + landscapeCardMetrics.maxCardHeight + estimatedEmptyCompactComposerHeight,
            landscapeSafeHeight
        )
    }

    func testDecisionCardMultiLineOptionsCapHeightIn320ptAndLandscapeHosting() {
        let question = AgentInteractiveQuestion(
            prompt: "Choose how the migration should handle existing user sessions and stale tokens:",
            options: [
                AgentChoiceOption(
                    number: 1,
                    label: "Preserve active refresh tokens with rolling 30-day expiration and zero downtime session rotation across workers",
                    isSelected: true
                ),
                AgentChoiceOption(
                    number: 2,
                    label: "Invalidate legacy tokens immediately and prompt active clients to re-authenticate via OAuth PKCE flow",
                    isSelected: false
                ),
                AgentChoiceOption(
                    number: 3,
                    label: "Run dual-read compatibility mode for 7 days while logging deprecated token formats to audit metrics",
                    isSelected: false
                ),
                AgentChoiceOption(
                    number: 4,
                    label: "Abort deployment and generate a dry-run schema diff report first",
                    isSelected: false
                ),
            ],
            isApprovalPrompt: false
        )
        let palette = ProDesign.Palette(theme: .appleProDark)

        // Render at narrow 320pt width with 346pt landscape viewport height cap.
        let card = AgentDecisionCard(
            question: question,
            fallbackPrompt: nil,
            isDisabled: false,
            palette: palette,
            availableViewportHeight: 346,
            onSelectOption: { _ in },
            onApprove: {},
            onDeny: {},
            onDismiss: {}
        )
        .environment(\.verticalSizeClass, .compact)

        let hostController = UIHostingController(rootView: card)
        let fitted = hostController.sizeThatFits(in: CGSize(width: 320, height: 346))
        let expectedCap = AgentDecisionCard.LayoutMetrics.resolve(
            availableViewportHeight: 346,
            isCompactVertical: true
        ).maxCardHeight + 16 // outer vertical padding allowance
        XCTAssertLessThanOrEqual(fitted.height, expectedCap)
        XCTAssertGreaterThan(fitted.height, 80)
    }

    func testSelectableRichTextViewScalesBoldAndItalicSpansWithDynamicTypeWithoutDoubleScaling() throws {
        let markdown = "Normal prose with **bold emphasis** and *italic detail*."
        let styled = AgentRichMarkdownStyler.styledInlineMarkdown(markdown, isDark: true)

        let largeTraits = UITraitCollection(preferredContentSizeCategory: .large)
        let axTraits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)

        let baseAtLarge = SelectableRichTextView.scaledFont(textStyle: .subheadline)
        let boldAtLarge = SelectableRichTextView.applyingSymbolicTraits(
            .traitBold,
            to: baseAtLarge,
            compatibleWith: largeTraits
        )
        let boldAtAX = SelectableRichTextView.applyingSymbolicTraits(
            .traitBold,
            to: baseAtLarge,
            compatibleWith: axTraits
        )
        XCTAssertTrue(boldAtAX.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertGreaterThan(boldAtAX.pointSize, boldAtLarge.pointSize + 10)

        // Also verify makeNSAttributedString scales plain, bold, and italic spans together with zero double-scaling!
        let axBase = SelectableRichTextView.scaledFont(textStyle: .subheadline, compatibleWith: axTraits)
        let ns = SelectableRichTextView.makeNSAttributedString(
            attributedString: styled,
            baseFont: axBase,
            baseColor: .white,
            compatibleWith: axTraits
        )
        let str = ns.string as NSString
        let plainFont = try XCTUnwrap(ns.attribute(.font, at: str.range(of: "Normal").location, effectiveRange: nil) as? UIFont)
        let boldFont = try XCTUnwrap(ns.attribute(.font, at: str.range(of: "bold emphasis").location, effectiveRange: nil) as? UIFont)
        let italicFont = try XCTUnwrap(ns.attribute(.font, at: str.range(of: "italic detail").location, effectiveRange: nil) as? UIFont)

        XCTAssertTrue(boldFont.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertTrue(italicFont.fontDescriptor.symbolicTraits.contains(.traitItalic))
        XCTAssertGreaterThan(plainFont.pointSize, boldAtLarge.pointSize + 10)
        // Bold and italic spans must match the AX plain body size closely (never stuck at 15pt and never 2x double-scaled!).
        XCTAssertEqual(boldFont.pointSize, plainFont.pointSize, accuracy: 2.5)
        XCTAssertEqual(italicFont.pointSize, plainFont.pointSize, accuracy: 2.5)
    }

    // MARK: - P1-3: Exited AI CLI & Killed tmux Session Detection + Relaunch

    func testSessionLifecycleDetectorIdentifiesExitedShellAndClearsAfterRelaunch() {
        // 1. Transcript exit marker triggers shell state immediately.
        let exitedTranscript = """
        Applied 3 edits cleanly.

        [agent exited (0) - starting shell]
        dev@host webapp %
        """
        XCTAssertTrue(
            AgentSessionLifecycleDetector.isExitedToShell(
                isManagedAISession: true,
                transcript: exitedTranscript,
                resolvedPaneCommand: "claude",
                hasLoadedPanes: false,
                liveStatus: .idle
            )
        )
        XCTAssertEqual(
            AgentSessionLifecycleDetector.composerPlaceholder(isExitedToShell: true),
            "Send shell command…"
        )

        // 2. Login shell pane commands trigger shell state on managed AI sessions even without marker.
        for shellCmd in ["zsh", "bash", "sh", "fish", "-zsh", "-bash", "/bin/zsh"] {
            XCTAssertTrue(AgentSessionLifecycleDetector.isLoginShellCommand(shellCmd))
            XCTAssertTrue(
                AgentSessionLifecycleDetector.isExitedToShell(
                    isManagedAISession: true,
                    transcript: "dev@host ~ %",
                    resolvedPaneCommand: shellCmd,
                    hasLoadedPanes: true,
                    liveStatus: .idle
                )
            )
        }

        // 3. Active working/blocked tool subshells or plain non-AI tmux sessions never false-positive.
        XCTAssertFalse(
            AgentSessionLifecycleDetector.isExitedToShell(
                isManagedAISession: true,
                transcript: "Running Bash(swift test)…",
                resolvedPaneCommand: "bash",
                hasLoadedPanes: true,
                liveStatus: .working
            )
        )
        XCTAssertFalse(
            AgentSessionLifecycleDetector.isExitedToShell(
                isManagedAISession: false,
                transcript: "dev@host ~ %",
                resolvedPaneCommand: "zsh",
                hasLoadedPanes: true,
                liveStatus: .idle
            )
        )

        // 4. Once relaunched agent owns the pane and prints output after the old exit marker, shell state clears.
        let relaunchedTranscript = exitedTranscript + "\nClaude Code v2.1\n❯ How can I help?\nReady."
        XCTAssertFalse(
            AgentSessionLifecycleDetector.isExitedToShell(
                isManagedAISession: true,
                transcript: relaunchedTranscript,
                resolvedPaneCommand: "claude",
                hasLoadedPanes: true,
                liveStatus: .idle
            )
        )

        // 5. Relaunch command changes directory and invokes the agent CLI safely under POSIX sh -lc.
        let descriptor = AIAgentDescriptor(builtIn: .claude)
        let relaunchCmd = TMuxSessionHelper.relaunchInShellCommand(
            agent: descriptor,
            workingDirectory: "~/projects/webapp"
        )
        XCTAssertTrue(relaunchCmd.hasPrefix("sh -lc "))
        XCTAssertTrue(relaunchCmd.contains("cd -- \"$HOME\"/"))
        XCTAssertTrue(relaunchCmd.contains("projects/webapp"))
        XCTAssertTrue(relaunchCmd.contains("&& claude"))
        XCTAssertTrue(relaunchCmd.contains("[agent exited (%s) - starting shell]"))

        // 6. Gone tmux session stderr detection.
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError("session not found: termapp-ai-claude-webapp"))
        XCTAssertTrue(TMuxSessionHelper.isSessionAlreadyGoneError("no server running on /tmp/tmux-501/default"))
    }

    // MARK: - P1-4 & Deep-Link Hook: Unread .done Sync, LiveSession Reconciliation & Deep-Link Target

    func testSyncCacheAndReadStateMarksVisibleDoneReadAndResetsOnActiveWork() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let item = makeInboxItem(status: .working)
        let doneTime = Date(timeIntervalSince1970: 1_760_005_000)

        // Transitioning to .done while visible writes .done + previewSnippet + read acknowledgment to cache.
        let previewLines = AgentRemoteControlView.syncCacheAndReadState(
            item: item,
            liveStatus: .done,
            transcript: "Build succeeded.\nAll 42 checks passed.",
            workingDirectory: "/srv/projects/webapp",
            markDoneAsRead: true,
            now: doneTime,
            defaults: defaults
        )
        XCTAssertEqual(previewLines, ["Build succeeded.", "All 42 checks passed."])

        let cachedDone = try XCTUnwrap(AISessionCacheStore.load(defaults: defaults).first)
        XCTAssertEqual(cachedDone.lastInboxStatus, .done)
        XCTAssertEqual(cachedDone.previewSnippet, "Build succeeded.\nAll 42 checks passed.")
        XCTAssertEqual(cachedDone.acknowledgedAt, doneTime)
        XCTAssertEqual(
            AgentInboxReducer.effectiveStatus(
                rawStatus: cachedDone.lastInboxStatus ?? .idle,
                acknowledgedAt: cachedDone.acknowledgedAt,
                previewSnippet: cachedDone.previewSnippet,
                lastPreviewHash: cachedDone.lastPreviewHash
            ),
            .idle
        )

        // Subsequent transition to .blocked clears acknowledgment so red badge increments immediately.
        AgentRemoteControlView.syncCacheAndReadState(
            item: item,
            liveStatus: .blocked,
            transcript: "Allow Bash(git push)? [y/n]",
            workingDirectory: "/srv/projects/webapp",
            markDoneAsRead: false,
            now: doneTime.addingTimeInterval(10),
            defaults: defaults
        )
        let cachedBlocked = try XCTUnwrap(AISessionCacheStore.load(defaults: defaults).first)
        XCTAssertEqual(cachedBlocked.lastInboxStatus, .blocked)
        XCTAssertNil(cachedBlocked.acknowledgedAt)
        XCTAssertNil(cachedBlocked.lastPreviewHash)
    }

    func testReconciledActivityStateClearsStuckWaitingForApprovalOnTmuxBackedLiveSession() {
        let stuckApproval = AgentActivityState.waitingForApproval(prompt: "Allow Bash? [y/n]")

        // Fresh non-cached tmux capture showing .working, .done, or .idle clears stuck .waitingForApproval.
        XCTAssertEqual(
            AgentInboxReducer.reconciledActivityState(
                liveState: stuckApproval,
                isTmuxBacked: true,
                remoteRawStatus: .working,
                isRemoteCached: false
            ),
            .running
        )
        XCTAssertEqual(
            AgentInboxReducer.reconciledActivityState(
                liveState: stuckApproval,
                isTmuxBacked: true,
                remoteRawStatus: .done,
                isRemoteCached: false
            ),
            .completed
        )
        XCTAssertEqual(
            AgentInboxReducer.reconciledActivityState(
                liveState: stuckApproval,
                isTmuxBacked: true,
                remoteRawStatus: .idle,
                isRemoteCached: false
            ),
            .idle
        )

        // Cached offline entries or non-tmux PTY sessions must NOT overwrite live state.
        XCTAssertEqual(
            AgentInboxReducer.reconciledActivityState(
                liveState: stuckApproval,
                isTmuxBacked: true,
                remoteRawStatus: .idle,
                isRemoteCached: true
            ),
            stuckApproval
        )
        XCTAssertEqual(
            AgentInboxReducer.reconciledActivityState(
                liveState: stuckApproval,
                isTmuxBacked: false,
                remoteRawStatus: .idle,
                isRemoteCached: false
            ),
            stuckApproval
        )
    }

    func testDeepLinkOpenAgentControlParsingRelayAndTargetResolution() throws {
        let center = NotificationCenter()
        let relay = AgentControlDeepLinkRelay(notificationCenter: center)
        let hostID = UUID()

        center.post(
            name: .termOpenAgentControl,
            object: nil,
            userInfo: [
                "hostID": hostID.uuidString,
                "sessionName": "  termapp-ai-codex-core  ",
                "agentSlug": "codex",
            ]
        )

        // Drain main queue hop used by relay observer.
        let exp = expectation(description: "Relay buffers deep link notification")
        DispatchQueue.main.async { exp.fulfill() }
        wait(for: [exp], timeout: 1.0)

        let request = try XCTUnwrap(relay.consumePendingRequest())
        XCTAssertEqual(request.hostID, hostID)
        XCTAssertEqual(request.sessionName, "termapp-ai-codex-core")
        XCTAssertEqual(request.agentSlug, "codex")
        XCTAssertNil(relay.consumePendingRequest())

        // Invalid payloads return nil safely.
        XCTAssertNil(AgentDeepLinkOpenRequest.parse(userInfo: ["hostID": "not-a-uuid", "sessionName": "s1"]))
        XCTAssertNil(AgentDeepLinkOpenRequest.parse(userInfo: ["hostID": hostID.uuidString, "sessionName": "   "]))

        // Resolves cold-launch cached session before live SSH scan completes.
        let cachedEntry = CachedAISession(
            hostID: hostID,
            hostLabel: "cloud-worker",
            sessionName: "termapp-ai-codex-core",
            agentSlug: "codex",
            projectSlug: "core",
            currentPath: "/workspace/core",
            lastInboxStatus: .blocked,
            previewSnippet: "Approve file write?"
        )
        let resolved = try XCTUnwrap(
            AgentsDashboardView.resolveDeepLinkTargetItem(
                request: request,
                allInboxItems: [],
                otherSessions: [],
                cachedSessions: [cachedEntry],
                hosts: []
            )
        )
        XCTAssertEqual(resolved.hostID, hostID)
        XCTAssertEqual(resolved.sessionName, "termapp-ai-codex-core")
        XCTAssertEqual(resolved.agentSlug, "codex")
        XCTAssertEqual(resolved.status, .blocked)
    }

    // MARK: - P2-2: Single-Connection Media Upload, Upload Send Guard & Voice Dictation Sync

    func testSingleConnectionUploadPrefersSFTPAndCleansUpB64StagingOnChunkFailure() async throws {
        let sampleBytes = Data(repeating: 0xAB, count: 4_096)

        // 1. Primary path: single SFTP binary upload, zero exec commands.
        let sftpTransport = MockMediaUploadTransport()
        let uploaded = try await AgentComposerMedia.uploadEncoded(
            data: sampleBytes,
            fileExtension: "png",
            remotePath: "/tmp/ambertty-attach-test1.png",
            using: sftpTransport
        )
        XCTAssertEqual(uploaded.remotePath, "/tmp/ambertty-attach-test1.png")
        XCTAssertEqual(uploaded.byteCount, 4_096)
        XCTAssertEqual(sftpTransport.sftpUploads.count, 1)
        XCTAssertEqual(sftpTransport.sftpUploads.first?.permissions, 0o600)
        XCTAssertTrue(sftpTransport.executedCommands.isEmpty)

        // 2. Fallback path when SFTP subsystem is disabled: streams chunks on SAME transport & cleans up .b64 on failure!
        let failingChunkTransport = MockMediaUploadTransport(
            sftpError: SFTPError.initFailed("SFTP subsystem disabled"),
            failExecAtIndex: 1
        )
        do {
            _ = try await AgentComposerMedia.uploadEncoded(
                data: sampleBytes,
                fileExtension: "png",
                remotePath: "/tmp/ambertty-attach-test2.png",
                chunkSize: 1024,
                using: failingChunkTransport
            )
            XCTFail("Expected uploadEncoded to throw on chunk #1 failure")
        } catch let error as AgentComposerMediaError {
            XCTAssertEqual(error, .uploadFailed("disk quota exceeded"))
        }

        // Executed chunk 0, failed chunk 1, and immediately ran rm -f cleanup for .b64 staging file!
        XCTAssertEqual(failingChunkTransport.executedCommands.count, 3)
        let cleanupCmd = try XCTUnwrap(failingChunkTransport.executedCommands.last)
        XCTAssertTrue(cleanupCmd.contains("rm -f '/tmp/ambertty-attach-test2.png.b64' '/tmp/ambertty-attach-test2.png'"))
    }

    func testUploadSendGuardBlocksSendWhileUploadingAndVoiceDictationSyncsBasePrefix() {
        // Upload send guard blocks Send while isUploadingAttachment == true.
        XCTAssertFalse(
            AgentChatComposerSection.canSendDraft(
                draftPrompt: "Check this screenshot",
                attachmentCount: 0,
                isSending: false,
                isUploadingAttachment: true,
                canDispatchRemote: true
            )
        )
        // Attachment-only send works once upload completes.
        XCTAssertTrue(
            AgentChatComposerSection.canSendDraft(
                draftPrompt: "",
                attachmentCount: 1,
                isSending: false,
                isUploadingAttachment: false,
                canDispatchRemote: true
            )
        )

        // Settings URL is valid for denied Mic/Speech CTA.
        XCTAssertNotNil(AgentVoiceDictationController.systemSettingsURL)

        // Voice dictation basePrefix stays synced when attachments or manual edits occur mid-recording.
        let dictation = AgentVoiceDictationController(locale: Locale(identifier: "en-US"))
        dictation.beginSimulatedRecordingForTesting(initialDraft: "Inspect")
        XCTAssertEqual(dictation.applyRecognizedSpokenText("the header"), "Inspect the header")

        // External attachment path appended mid-recording:
        dictation.syncExternalDraftChange("Inspect the header /tmp/ambertty-attach-9.png ")
        XCTAssertEqual(
            dictation.applyRecognizedSpokenText("the header alignment"),
            "Inspect /tmp/ambertty-attach-9.png the header alignment"
        )

        // User clears and replaces draft mid-recording: prior spoken prefix is not re-dumped!
        dictation.syncExternalDraftChange("Start fresh:")
        XCTAssertEqual(
            dictation.applyRecognizedSpokenText("the header alignment on mobile"),
            "Start fresh: on mobile"
        )
        dictation.stopRecording()
    }
}
