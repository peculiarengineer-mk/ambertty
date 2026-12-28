import Foundation
import Store
import XCTest
@testable import TermApp

final class AgentConversationHelpersTests: XCTestCase {
    // MARK: - AgentPollCadence

    func testPollCadenceReturns500msWhenWorking() {
        XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: .working, secondsSinceLastSend: nil), 500)
        XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: .working, secondsSinceLastSend: 0.5), 500)
        XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: .working, secondsSinceLastSend: 45.0), 500)
    }

    func testPollCadenceReturns500msWithinEightSecondsOfSendForAnyStatus() {
        for status in [AgentInboxStatus.working, .blocked, .done, .idle] {
            XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: status, secondsSinceLastSend: 0.0), 500)
            XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: status, secondsSinceLastSend: 4.2), 500)
            XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: status, secondsSinceLastSend: 7.99), 500)
        }
    }

    func testPollCadenceSlowsDownAfterEightSecondsForNonWorkingStatuses() {
        XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: .blocked, secondsSinceLastSend: nil), 2500)
        XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: .blocked, secondsSinceLastSend: 8.0), 2500)
        XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: .done, secondsSinceLastSend: nil), 2500)
        XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: .done, secondsSinceLastSend: 12.0), 2500)
        XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: .idle, secondsSinceLastSend: nil), 3500)
        XCTAssertEqual(AgentPollCadence.intervalMilliseconds(status: .idle, secondsSinceLastSend: 8.0), 3500)
    }

    // MARK: - AgentOptimisticReconciler

    func testOptimisticReconcilerKeepsFreshUnmatchedMessages() {
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let pending = [
            OptimisticUserMessage(text: "Run the unit tests", sentAt: now.addingTimeInterval(-3)),
            OptimisticUserMessage(text: "Then summarize failures", sentAt: now.addingTimeInterval(-1)),
        ]
        let blocks: [AgentChatBlock] = [
            .userMessage(id: "u1", text: "Earlier prompt"),
            .assistantMessage(id: "a1", text: "Earlier reply"),
        ]

        let remaining = AgentOptimisticReconciler.unconfirmedMessages(
            pending,
            blocks: blocks,
            rawTranscript: "Earlier prompt\nEarlier reply",
            now: now
        )

        XCTAssertEqual(remaining, pending)
    }

    func testOptimisticReconcilerRemovesMessageFoundInLastThreeUserBlocksCaseInsensitively() {
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let echoed = OptimisticUserMessage(text: "  Fix the flaky test  ", sentAt: now.addingTimeInterval(-2))
        let stillPending = OptimisticUserMessage(text: "Open a PR next", sentAt: now.addingTimeInterval(-1))
        let blocks: [AgentChatBlock] = [
            .userMessage(id: "u1", text: "Turn one"),
            .userMessage(id: "u2", text: "Turn two"),
            .userMessage(id: "u3", text: "FIX THE FLAKY TEST"),
            .assistantMessage(id: "a1", text: "On it!"),
        ]

        let remaining = AgentOptimisticReconciler.unconfirmedMessages(
            [echoed, stillPending],
            blocks: blocks,
            rawTranscript: "",
            now: now
        )

        XCTAssertEqual(remaining, [stillPending])
    }

    func testOptimisticReconcilerOnlyChecksLastThreeUserBlocks() {
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let repeated = OptimisticUserMessage(text: "status", sentAt: now.addingTimeInterval(-1))
        let blocks: [AgentChatBlock] = [
            .userMessage(id: "u1", text: "status"),
            .userMessage(id: "u2", text: "second"),
            .userMessage(id: "u3", text: "third"),
            .userMessage(id: "u4", text: "fourth"),
        ]

        let remaining = AgentOptimisticReconciler.unconfirmedMessages(
            [repeated],
            blocks: blocks,
            rawTranscript: "second\nthird\nfourth",
            now: now
        )

        XCTAssertEqual(remaining, [repeated])
    }

    func testOptimisticReconcilerRemovesMessageFoundInRawTranscriptTail() {
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let msg = OptimisticUserMessage(text: "Deploy staging build", sentAt: now.addingTimeInterval(-2))

        let remaining = AgentOptimisticReconciler.unconfirmedMessages(
            [msg],
            blocks: [],
            rawTranscript: "❯ deploy staging build\nWorking...",
            now: now
        )

        XCTAssertTrue(remaining.isEmpty)
    }

    func testOptimisticUserMessageIsDeliveredDefaultsToFalse() {
        let message = OptimisticUserMessage(text: "Hello agent")
        XCTAssertFalse(message.isDelivered)
        XCTAssertFalse(message.isConfirmed)
    }

    func testOptimisticReconcilerConfirmsWrappedMultiLineAndSmartQuoteEchoes() {
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let smartQuoteMessage = OptimisticUserMessage(
            text: "Don’t break “quoted” strings — keep ‘em\tintact",
            sentAt: now.addingTimeInterval(-2)
        )
        let wrappedLongMessage = OptimisticUserMessage(
            text: "Please inspect every single file in App/Agents and summarize all edge cases we need to fix",
            sentAt: now.addingTimeInterval(-2)
        )

        let blocks: [AgentChatBlock] = [
            .userMessage(id: "u1", text: "Don't break \"quoted\" strings -\n  keep 'em intact"),
        ]
        // Simulated tmux hard-wrap & truncation after the first 35 chars
        let wrappedTranscript = "❯ Please inspect every single\n  file in App/Agents..."

        let remaining = AgentOptimisticReconciler.unconfirmedMessages(
            [smartQuoteMessage, wrappedLongMessage],
            blocks: blocks,
            rawTranscript: wrappedTranscript,
            now: now
        )

        XCTAssertTrue(remaining.isEmpty)
    }

    func testOptimisticReconcilerExpiresMessagesOlderThanEightSeconds() {
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let expired = OptimisticUserMessage(text: "Old message", sentAt: now.addingTimeInterval(-8.1))
        let boundary = OptimisticUserMessage(text: "Boundary message", sentAt: now.addingTimeInterval(-8.0))
        let confirmed = OptimisticUserMessage(text: "Already confirmed", sentAt: now.addingTimeInterval(-1), isConfirmed: true)

        let remaining = AgentOptimisticReconciler.unconfirmedMessages(
            [expired, boundary, confirmed],
            blocks: [],
            rawTranscript: "",
            now: now
        )

        XCTAssertEqual(remaining, [boundary])
    }

    // MARK: - AgentQueuePolicy

    func testQueuePolicyAutoDispatchesOnWorkingToDoneOrIdle() {
        XCTAssertTrue(
            AgentQueuePolicy.shouldAutoDispatch(
                previousStatus: .working,
                newStatus: .done,
                queueCount: 1,
                isSending: false
            )
        )
        XCTAssertTrue(
            AgentQueuePolicy.shouldAutoDispatch(
                previousStatus: .working,
                newStatus: .idle,
                queueCount: 3,
                isSending: false
            )
        )
    }

    func testQueuePolicyBlocksAutoDispatchWhenConditionsNotMet() {
        // Empty queue
        XCTAssertFalse(
            AgentQueuePolicy.shouldAutoDispatch(
                previousStatus: .working,
                newStatus: .done,
                queueCount: 0,
                isSending: false
            )
        )
        // Currently sending
        XCTAssertFalse(
            AgentQueuePolicy.shouldAutoDispatch(
                previousStatus: .working,
                newStatus: .done,
                queueCount: 1,
                isSending: true
            )
        )
        // Still working or blocked
        XCTAssertFalse(
            AgentQueuePolicy.shouldAutoDispatch(
                previousStatus: .working,
                newStatus: .working,
                queueCount: 1,
                isSending: false
            )
        )
        XCTAssertFalse(
            AgentQueuePolicy.shouldAutoDispatch(
                previousStatus: .working,
                newStatus: .blocked,
                queueCount: 1,
                isSending: false
            )
        )
        // Previous status was not working
        XCTAssertFalse(
            AgentQueuePolicy.shouldAutoDispatch(
                previousStatus: .done,
                newStatus: .idle,
                queueCount: 1,
                isSending: false
            )
        )
        XCTAssertFalse(
            AgentQueuePolicy.shouldAutoDispatch(
                previousStatus: .blocked,
                newStatus: .done,
                queueCount: 1,
                isSending: false
            )
        )
    }

    // MARK: - AgentChatSearchHelper

    func testMatchingBlockIDsSearchesAllBlockKindsCaseInsensitively() {
        let blocks: [AgentChatBlock] = [
            .userMessage(id: "u1", text: "Refactor Phosphor palette"),
            .thinking(id: "t1", summary: "Analyzing colors", text: "Checking phosphor hex values"),
            .toolActivity(id: "tool1", summary: "Read 2 files", entries: ["Read(P3PhosphorPalette.swift)", "Bash(swift test)"]),
            .artifactHint(id: "art1", kind: .file, title: "Theme.swift", subtitle: "Updated phosphor tokens"),
            .assistantMessage(id: "a1", text: "Done updating the palette."),
            .assistantMessage(id: "a2", text: "All PHOSPHOR accents are aligned."),
        ]

        XCTAssertEqual(
            AgentChatSearchHelper.matchingBlockIDs(in: blocks, query: "phosphor"),
            ["u1", "t1", "tool1", "art1", "a2"]
        )
        XCTAssertEqual(
            AgentChatSearchHelper.matchingBlockIDs(in: blocks, query: "  swift test  "),
            ["tool1"]
        )
        XCTAssertEqual(
            AgentChatSearchHelper.matchingBlockIDs(in: blocks, query: "Theme.swift"),
            ["art1"]
        )
        XCTAssertEqual(
            AgentChatSearchHelper.matchingBlockIDs(in: blocks, query: "   \n "),
            []
        )
    }

    func testUserPromptOutlineNumbersUserTurnsAndBuildsSingleLinePreviews() {
        let longPrompt = "Please inspect every single file in App/Agents and verify that the keyboard shortcuts work properly on both iPadOS and Mac Catalyst"
        let blocks: [AgentChatBlock] = [
            .assistantMessage(id: "a0", text: "Welcome"),
            .userMessage(id: "u1", text: "First\n   multi-line\tprompt"),
            .toolActivity(id: "tool1", summary: "Ran grep", entries: ["Grep(foo)"]),
            .userMessage(id: "u2", text: longPrompt),
            .assistantMessage(id: "a1", text: "Done"),
        ]

        let outline = AgentChatSearchHelper.userPromptOutline(from: blocks)
        XCTAssertEqual(outline.count, 2)

        XCTAssertEqual(outline[0].id, "u1")
        XCTAssertEqual(outline[0].index, 1)
        XCTAssertEqual(outline[0].preview, "First multi-line prompt")

        XCTAssertEqual(outline[1].id, "u2")
        XCTAssertEqual(outline[1].index, 2)
        XCTAssertTrue(outline[1].preview.hasSuffix("…"))
        XCTAssertLessThanOrEqual(outline[1].preview.count, 64)
    }

    // MARK: - CachedTranscriptSnapshot

    func testCachedTranscriptSnapshotMatchesDirectParserCalls() {
        let transcript = """
        ❯ Inspect App/Agents/AgentRemoteControlView.swift
        I reviewed the composer state and found why typing lags.
        ❯ Apply the optimization and verify tests
        Done! Context left until auto-compact: 32%
        Do you want to proceed?
        ❯ 1. Yes, run tests
          2. No, stop here
        """

        let snapshot = CachedTranscriptSnapshot.build(transcript: transcript)

        let expectedReconciliation = AgentSlashCommandReconciler.reconcile(
            previousBlocks: [],
            previousTranscript: "",
            newTranscript: transcript,
            pendingSlashCommand: nil,
            clearsConversation: false
        )
        let expectedQuestion = AgentTranscriptParser.parseInteractiveQuestion(from: transcript)
        let expectedContext = AgentContextMeterParser.parse(from: transcript)
        let expectedOutline = AgentChatSearchHelper.userPromptOutline(from: expectedReconciliation.blocks).map {
            AgentPromptOutlineItem(id: $0.id, index: $0.index, preview: $0.preview)
        }
        let expectedMenuOptions = AgentQuestionNavigationDetector.detectedOptionNumbers(in: transcript)

        XCTAssertEqual(snapshot.reconciliation, expectedReconciliation)
        XCTAssertEqual(snapshot.interactiveQuestion, expectedQuestion)
        XCTAssertEqual(snapshot.contextUsage, expectedContext)
        XCTAssertTrue(snapshot.hasScrollableTranscript)
        XCTAssertEqual(snapshot.promptOutlineItems, expectedOutline)
        XCTAssertEqual(snapshot.detectedMenuOptions, expectedMenuOptions)
        XCTAssertEqual(snapshot.detectedMenuOptions, [1, 2])
    }

    func testCachedTranscriptSnapshotScrollableThreshold() {
        let fiveLines = "1\n2\n3\n4\n5"
        let sixLines = "1\n2\n3\n4\n5\n6"

        XCTAssertFalse(CachedTranscriptSnapshot.build(transcript: fiveLines).hasScrollableTranscript)
        XCTAssertTrue(CachedTranscriptSnapshot.build(transcript: sixLines).hasScrollableTranscript)
    }

    // MARK: - Memoized Styling Consistency

    func testMemoizedStyledInlineMarkdownReturnsConsistentResults() {
        let sample = "Updated App/Agents/AgentRemoteControlView.swift:42 with #F2A93B and `CachedTranscriptSnapshot`."

        let darkFirst = AgentRichMarkdownStyler.styledInlineMarkdown(
            sample,
            isDark: true,
            highlightLeadIn: true,
            enableFileLinks: true
        )
        let darkSecond = AgentRichMarkdownStyler.styledInlineMarkdown(
            sample,
            isDark: true,
            highlightLeadIn: true,
            enableFileLinks: true
        )
        let lightFirst = AgentRichMarkdownStyler.styledInlineMarkdown(
            sample,
            isDark: false,
            highlightLeadIn: true,
            enableFileLinks: true
        )
        let withoutLinks = AgentRichMarkdownStyler.styledInlineMarkdown(
            sample,
            isDark: true,
            highlightLeadIn: true,
            enableFileLinks: false
        )

        XCTAssertEqual(darkFirst, darkSecond)
        XCTAssertNotEqual(darkFirst, lightFirst)
        XCTAssertNotEqual(darkFirst, withoutLinks)
        XCTAssertEqual(String(darkFirst.characters), String(lightFirst.characters))
    }

    func testMemoizedCodeSyntaxHighlighterReturnsConsistentResults() {
        let swiftCode = """
        struct Snapshot: Equatable {
            let count: Int = 42 // cached
        }
        """
        let diffCode = """
        @@ -1,2 +1,2 @@
        -let oldValue = 1
        +let newValue = 2
        """

        let firstDark = AgentCodeSyntaxHighlighter.highlight(swiftCode, language: "swift", isDark: true)
        let secondDark = AgentCodeSyntaxHighlighter.highlight(swiftCode, language: "swift", isDark: true)
        let firstLight = AgentCodeSyntaxHighlighter.highlight(swiftCode, language: "swift", isDark: false)
        let diffFirst = AgentCodeSyntaxHighlighter.highlight(diffCode, language: "diff", isDark: true)
        let diffSecond = AgentCodeSyntaxHighlighter.highlight(diffCode, language: "diff", isDark: true)

        XCTAssertEqual(firstDark, secondDark)
        XCTAssertNotEqual(firstDark, firstLight)
        XCTAssertEqual(diffFirst, diffSecond)
        XCTAssertEqual(String(firstDark.characters), swiftCode)
        XCTAssertEqual(String(diffFirst.characters), diffCode)
    }

    // MARK: - AgentLiveStatusResolver

    func testLiveStatusResolverInitialLoadDoesNotFalselyPromoteIdleOrDone() {
        let now = Date(timeIntervalSince1970: 1_700_000_200)

        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .idle,
                transcriptChanged: true,
                isInitialLoad: true,
                lastTranscriptChangedAt: nil,
                lastSentAt: nil,
                now: now
            ),
            .idle
        )
        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .done,
                transcriptChanged: true,
                isInitialLoad: true,
                lastTranscriptChangedAt: nil,
                lastSentAt: nil,
                now: now
            ),
            .done
        )
    }

    func testLiveStatusResolverPromotesRecentSendAndStreamingThenSettles() {
        let now = Date(timeIntervalSince1970: 1_700_000_200)

        // Prompt just sent (within 4.0s) promotes .idle / .done to .working
        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .done,
                transcriptChanged: false,
                isInitialLoad: false,
                lastTranscriptChangedAt: nil,
                lastSentAt: now.addingTimeInterval(-2.5),
                now: now
            ),
            .working
        )

        // Transcript changed on non-initial poll promotes to .working
        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .idle,
                transcriptChanged: true,
                isInitialLoad: false,
                lastTranscriptChangedAt: now,
                lastSentAt: nil,
                now: now
            ),
            .working
        )

        // Recent transcript change within 3.5s keeps .working even if this poll had no diff
        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .done,
                transcriptChanged: false,
                isInitialLoad: false,
                lastTranscriptChangedAt: now.addingTimeInterval(-3.4),
                lastSentAt: nil,
                now: now
            ),
            .working
        )

        // After quiet window (> 3.5s since transcript change, > 4.0s since send), settles back
        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .done,
                transcriptChanged: false,
                isInitialLoad: false,
                lastTranscriptChangedAt: now.addingTimeInterval(-3.6),
                lastSentAt: now.addingTimeInterval(-4.1),
                now: now
            ),
            .done
        )
        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .idle,
                transcriptChanged: false,
                isInitialLoad: false,
                lastTranscriptChangedAt: now.addingTimeInterval(-5.0),
                lastSentAt: now.addingTimeInterval(-6.0),
                now: now
            ),
            .idle
        )
    }

    func testLiveStatusResolverAlwaysPreservesBlockedAndWorking() {
        let now = Date(timeIntervalSince1970: 1_700_000_200)

        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .blocked,
                transcriptChanged: true,
                isInitialLoad: false,
                lastTranscriptChangedAt: now,
                lastSentAt: now,
                now: now
            ),
            .blocked
        )
        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .working,
                transcriptChanged: false,
                isInitialLoad: true,
                lastTranscriptChangedAt: nil,
                lastSentAt: nil,
                now: now
            ),
            .working
        )
    }

    func testLiveStatusResolverPromotesDoneAndIdleToBlockedWhenInteractiveQuestionPresent() {
        let now = Date(timeIntervalSince1970: 1_700_000_200)

        // When settled (.done / .idle) and an interactive question is parsed, promote to .blocked
        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .done,
                transcriptChanged: false,
                isInitialLoad: false,
                lastTranscriptChangedAt: now.addingTimeInterval(-5.0),
                lastSentAt: now.addingTimeInterval(-6.0),
                hasInteractiveQuestion: true,
                now: now
            ),
            .blocked
        )
        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .idle,
                transcriptChanged: true,
                isInitialLoad: true,
                lastTranscriptChangedAt: nil,
                lastSentAt: nil,
                hasInteractiveQuestion: true,
                now: now
            ),
            .blocked
        )

        // Right after sending a prompt, still shows .working even if the previous question is visible
        XCTAssertEqual(
            AgentLiveStatusResolver.resolve(
                classifiedStatus: .done,
                transcriptChanged: false,
                isInitialLoad: false,
                lastTranscriptChangedAt: nil,
                lastSentAt: now.addingTimeInterval(-1.5),
                hasInteractiveQuestion: true,
                now: now
            ),
            .working
        )
    }

    // MARK: - Dashboard Pane Activity Promotion

    @MainActor
    func testDashboardPaneActivityPromotionTracksChangesAndPreservesBlocked() {
        let hostID = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_300)
        var previousOutputs: [String: String] = [:]
        var lastChangedAt: [String: Date] = [:]

        func makeOutcome(status: AgentInboxStatus, paneOutput: String) -> AgentsDashboardView.HostScanOutcome {
            AgentsDashboardView.HostScanOutcome(
                hostID: hostID,
                hostLabel: "devbox",
                sessions: [],
                status: .ok(sessionCount: 1),
                peeksBySessionName: [
                    "claude-main": AgentPanePeekResult(status: status, previewLines: ["line"]),
                ],
                paneOutputsBySessionName: [
                    "claude-main": paneOutput,
                ]
            )
        }

        // First scan establishes baseline without falsely promoting .done to .working
        let first = AgentsDashboardView.applyPaneActivityPromotion(
            to: makeOutcome(status: .done, paneOutput: "initial output"),
            previousPaneOutputByKey: &previousOutputs,
            lastPaneChangedAtByKey: &lastChangedAt,
            now: base
        )
        XCTAssertEqual(first.peeksBySessionName["claude-main"]?.status, .done)

        // Second scan with changed pane output promotes .done to .working
        let second = AgentsDashboardView.applyPaneActivityPromotion(
            to: makeOutcome(status: .done, paneOutput: "streaming token 1"),
            previousPaneOutputByKey: &previousOutputs,
            lastPaneChangedAtByKey: &lastChangedAt,
            now: base.addingTimeInterval(2)
        )
        XCTAssertEqual(second.peeksBySessionName["claude-main"]?.status, .working)

        // Within 8s window, unchanged pane output retains .working
        let third = AgentsDashboardView.applyPaneActivityPromotion(
            to: makeOutcome(status: .idle, paneOutput: "streaming token 1"),
            previousPaneOutputByKey: &previousOutputs,
            lastPaneChangedAtByKey: &lastChangedAt,
            now: base.addingTimeInterval(9)
        )
        XCTAssertEqual(third.peeksBySessionName["claude-main"]?.status, .working)

        // Blocked status is never overwritten even when pane output changes
        let blocked = AgentsDashboardView.applyPaneActivityPromotion(
            to: makeOutcome(status: .blocked, paneOutput: "Allow Bash? [y/N]"),
            previousPaneOutputByKey: &previousOutputs,
            lastPaneChangedAtByKey: &lastChangedAt,
            now: base.addingTimeInterval(10)
        )
        XCTAssertEqual(blocked.peeksBySessionName["claude-main"]?.status, .blocked)

        // After > 8s with no further changes, settles back to .done
        let settled = AgentsDashboardView.applyPaneActivityPromotion(
            to: makeOutcome(status: .done, paneOutput: "Allow Bash? [y/N]"),
            previousPaneOutputByKey: &previousOutputs,
            lastPaneChangedAtByKey: &lastChangedAt,
            now: base.addingTimeInterval(19)
        )
        XCTAssertEqual(settled.peeksBySessionName["claude-main"]?.status, .done)
    }
}
