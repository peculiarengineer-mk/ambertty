import Foundation
import Store
import XCTest
@testable import TermApp

@MainActor
final class AgentRemoteControlTests: XCTestCase {
    private func makeItem(
        hostID: UUID = UUID(),
        hostLabel: String = "mac-mini-devbox",
        sessionName: String,
        status: AgentInboxStatus,
        isLive: Bool = false,
        isCached: Bool = false
    ) -> AgentInboxItem {
        AgentInboxItem(
            id: AgentInboxReducer.deduplicationKey(hostID: hostID, sessionName: sessionName),
            hostID: hostID,
            hostLabel: hostLabel,
            sessionName: sessionName,
            agentSlug: "claude",
            agentName: "Claude Code",
            agentSymbol: "sparkles",
            agentColorToken: "amber",
            projectSlug: "ambertty",
            currentPath: "~/projects/ambertty",
            status: status,
            previewLines: ["Line 1"],
            blockedPrompt: status == .blocked ? "Allow Bash? [y/n]" : nil,
            lastActivityAt: Date(timeIntervalSince1970: 1_700_000_000),
            source: isLive ? .live(sessionID: UUID()) : .remote(isCached: isCached),
            isConnected: !isCached
        )
    }

    // MARK: - AgentRemoteTranscriptFormatter

    func testTranscriptFormatterStripsANSIAndNormalizesCRLF() {
        let raw = "\u{1B}[32m● Edit(App.swift)\u{1B}[0m\r\n\u{1B}]0;claude\u{07}Applied patch   \r\nAllow Bash? [y/n]\t  \r\n"
        let formatted = AgentRemoteTranscriptFormatter.format(raw)
        XCTAssertEqual(
            formatted,
            "● Edit(App.swift)\nApplied patch\nAllow Bash? [y/n]"
        )
    }

    func testTranscriptFormatterTrimsLeadingTrailingAndExcessiveBlankLines() {
        let raw = "\n\n   \nFirst line  \n\n\n\nSecond line\n   \n\n\t\nThird line\n\n\n"
        let formatted = AgentRemoteTranscriptFormatter.format(raw)
        XCTAssertEqual(
            formatted,
            "First line\n\nSecond line\n\nThird line"
        )
    }

    func testTranscriptFormatterHandlesEmptyAndANSIOnlyInput() {
        XCTAssertEqual(AgentRemoteTranscriptFormatter.format(""), "")
        XCTAssertEqual(AgentRemoteTranscriptFormatter.format("   \r\n\t\n  "), "")
        XCTAssertEqual(AgentRemoteTranscriptFormatter.format("\u{1B}[2J\u{1B}[H\u{1B}[0m"), "")
    }

    func testTranscriptFormatterNormalizesStandaloneCarriageReturns() {
        let raw = "Step 1\rStep 2\r\nStep 3"
        let formatted = AgentRemoteTranscriptFormatter.format(raw)
        XCTAssertEqual(formatted, "Step 1\nStep 2\nStep 3")
    }

    func testTranscriptFormatterPreservesFullMultiHundredLineConversationHistory() {
        let lineCount = 360
        let rawLines = (1...lineCount).map { index in
            "\u{1B}[36m[turn-\(index)]\u{1B}[0m Message \(index) from conversation history   "
        }
        let raw = rawLines.joined(separator: "\r\n") + "\r\n"

        let formatted = AgentRemoteTranscriptFormatter.format(raw)
        let lines = formatted.split(separator: "\n", omittingEmptySubsequences: false)

        XCTAssertEqual(lines.count, lineCount)
        XCTAssertEqual(lines.first, "[turn-1] Message 1 from conversation history")
        XCTAssertEqual(lines[179], "[turn-180] Message 180 from conversation history")
        XCTAssertEqual(lines.last, "[turn-360] Message 360 from conversation history")
        XCTAssertFalse(formatted.contains("\u{1B}"))
    }

    // MARK: - LiveSession.chunkedLaunchPayloads

    func testChunkedLaunchPayloadsShortCommandReturnsSingleChunkEndingInCR() {
        let command = "tmux attach -t amber-claude"
        let chunks = LiveSession.chunkedLaunchPayloads(for: command)

        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks[0], Array((command + "\r").utf8))
        XCTAssertEqual(chunks[0].last, 0x0D)
    }

    func testChunkedLaunchPayloadsSplitsLongCommandIntoBoundedChunks() {
        let command = "cd '/Users/dev/projects/ambertty' && " + String(repeating: "echo 'payload-segment'; ", count: 30)
        XCTAssertGreaterThan(command.utf8.count, 700)

        let chunks = LiveSession.chunkedLaunchPayloads(for: command, chunkSize: 128)

        XCTAssertGreaterThan(chunks.count, 5)
        for chunk in chunks {
            XCTAssertFalse(chunk.isEmpty)
            XCTAssertLessThanOrEqual(chunk.count, 128)
            XCTAssertNotNil(String(bytes: chunk, encoding: .utf8))
        }
        XCTAssertEqual(chunks.flatMap { $0 }, Array((command + "\r").utf8))
        XCTAssertEqual(chunks.last?.last, 0x0D)
    }

    func testChunkedLaunchPayloadsNeverSplitsMultiByteUTF8Scalars() {
        let command = "cd ~/projects/café-日本語-🚀/αβγ && printf '✨héllo-世界-🔥'"
        let chunks = LiveSession.chunkedLaunchPayloads(for: command, chunkSize: 15)

        XCTAssertGreaterThan(chunks.count, 3)
        for chunk in chunks {
            XCTAssertFalse(chunk.isEmpty)
            XCTAssertLessThanOrEqual(chunk.count, 15)
            XCTAssertNotNil(
                String(bytes: chunk, encoding: .utf8),
                "Chunk must be valid UTF-8 and never split a multi-byte scalar"
            )
        }
        XCTAssertEqual(chunks.flatMap { $0 }, Array((command + "\r").utf8))
        XCTAssertEqual(chunks.last?.last, 0x0D)
    }

    // MARK: - AgentRemotePaneResolver

    func testPaneResolverHandlesEmptyPanes() {
        XCTAssertNil(
            AgentRemotePaneResolver.resolveSelectedPaneID(currentSelection: "%0", availablePanes: [])
        )
        XCTAssertNil(
            AgentRemotePaneResolver.resolveSelectedPaneID(currentSelection: nil, availablePanes: [])
        )
    }

    func testPaneResolverPreservesValidSelection() {
        let panes = [
            TMuxSessionHelper.TMuxPaneInfo(paneID: "%0", windowIndex: 0, paneIndex: 0, currentCommand: "claude", isActive: true),
            TMuxSessionHelper.TMuxPaneInfo(paneID: "%1", windowIndex: 0, paneIndex: 1, currentCommand: "zsh", isActive: false),
        ]

        XCTAssertEqual(
            AgentRemotePaneResolver.resolveSelectedPaneID(currentSelection: "%1", availablePanes: panes),
            "%1"
        )
    }

    func testPaneResolverFallsBackToActiveThenFirstPane() {
        let panesWithActive = [
            TMuxSessionHelper.TMuxPaneInfo(paneID: "%0", windowIndex: 0, paneIndex: 0, currentCommand: "zsh", isActive: false),
            TMuxSessionHelper.TMuxPaneInfo(paneID: "%2", windowIndex: 0, paneIndex: 1, currentCommand: "claude", isActive: true),
        ]

        XCTAssertEqual(
            AgentRemotePaneResolver.resolveSelectedPaneID(currentSelection: nil, availablePanes: panesWithActive),
            "%2"
        )
        XCTAssertEqual(
            AgentRemotePaneResolver.resolveSelectedPaneID(currentSelection: "%99", availablePanes: panesWithActive),
            "%2"
        )

        let panesWithoutActive = [
            TMuxSessionHelper.TMuxPaneInfo(paneID: "%5", windowIndex: 0, paneIndex: 0, currentCommand: "codex", isActive: false),
            TMuxSessionHelper.TMuxPaneInfo(paneID: "%6", windowIndex: 0, paneIndex: 1, currentCommand: "zsh", isActive: false),
        ]

        XCTAssertEqual(
            AgentRemotePaneResolver.resolveSelectedPaneID(currentSelection: "%99", availablePanes: panesWithoutActive),
            "%5"
        )
    }

    func testPaneResolverChipLabels() {
        let pane = TMuxSessionHelper.TMuxPaneInfo(
            paneID: "%1",
            windowIndex: 2,
            paneIndex: 1,
            currentCommand: "claude",
            isActive: true
        )
        XCTAssertEqual(AgentRemotePaneResolver.chipLabel(for: pane), "Pane 1 · claude")
        XCTAssertEqual(AgentRemotePaneResolver.chipLabel(for: pane, includeWindowIndex: true), "W2·P1 · claude")

        let emptyCommandPane = TMuxSessionHelper.TMuxPaneInfo(
            paneID: "%2",
            windowIndex: 0,
            paneIndex: 0,
            currentCommand: "   ",
            isActive: false
        )
        XCTAssertEqual(AgentRemotePaneResolver.chipLabel(for: emptyCommandPane), "Pane 0 · shell")
    }

    // MARK: - AgentWorkspaceBatchPlanner

    func testApproveBlockedTargetsFiltersCachedAndNonBlockedAndDeduplicates() {
        let hostA = UUID()
        let hostB = UUID()

        let items = [
            makeItem(hostID: hostA, sessionName: "s-blocked-remote", status: .blocked, isLive: false, isCached: false),
            // Duplicate (hostA, s-blocked-remote) as live should win over remote
            makeItem(hostID: hostA, sessionName: "s-blocked-remote", status: .blocked, isLive: true, isCached: false),
            // Cached blocked session must be excluded
            makeItem(hostID: hostA, sessionName: "s-blocked-cached", status: .blocked, isLive: false, isCached: true),
            // Non-blocked sessions must be excluded
            makeItem(hostID: hostA, sessionName: "s-working", status: .working, isLive: false, isCached: false),
            makeItem(hostID: hostB, sessionName: "s-done", status: .done, isLive: true, isCached: false),
            makeItem(hostID: hostB, sessionName: "s-blocked-host-b", status: .blocked, isLive: false, isCached: false),
        ]

        let targets = AgentWorkspaceBatchPlanner.approveBlockedTargets(in: items)
        XCTAssertEqual(targets.map(\.sessionName), ["s-blocked-remote", "s-blocked-host-b"])
        XCTAssertTrue(targets[0].isLive)
        XCTAssertEqual(AgentWorkspaceBatchPlanner.uniqueHostIDs(for: targets), [hostA, hostB])
    }

    func testBroadcastTargetsExcludesCachedAndDeduplicatesAcrossStatuses() {
        let hostA = UUID()
        let hostB = UUID()

        let items = [
            makeItem(hostID: hostA, sessionName: "s1", status: .working, isLive: false, isCached: false),
            makeItem(hostID: hostA, sessionName: "s1", status: .working, isLive: true, isCached: false),
            makeItem(hostID: hostA, sessionName: "s-cached", status: .idle, isLive: false, isCached: true),
            makeItem(hostID: hostB, sessionName: "s2", status: .done, isLive: false, isCached: false),
            makeItem(hostID: hostB, sessionName: "s3", status: .blocked, isLive: false, isCached: false),
        ]

        let targets = AgentWorkspaceBatchPlanner.broadcastTargets(in: items)
        XCTAssertEqual(targets.map(\.sessionName), ["s1", "s2", "s3"])
        XCTAssertTrue(targets[0].isLive)
        XCTAssertEqual(AgentWorkspaceBatchPlanner.uniqueHostIDs(for: targets), [hostA, hostB])
    }

    // MARK: - AgentQuestionNavigationDetector

    func testQuestionNavigationDetectorDetectsClaudeCodeMenu() {
        let transcript = """
        ● Bash(swift test)
        Do you want to proceed?
        ❯ 1. Yes
          2. Yes, and don't ask again for swift test commands
          3. No
        """
        XCTAssertTrue(AgentQuestionNavigationDetector.hasInteractiveMenu(in: transcript))
        XCTAssertEqual(AgentQuestionNavigationDetector.detectedOptionNumbers(in: transcript), [1, 2, 3])
    }

    func testQuestionNavigationDetectorDetectsCheckboxMenu() {
        let transcript = """
        Select features to enable:
        [x] Authentication
        [ ] Analytics
        [ ] Push notifications
        """
        XCTAssertTrue(AgentQuestionNavigationDetector.hasInteractiveMenu(in: transcript))
        XCTAssertEqual(AgentQuestionNavigationDetector.detectedOptionNumbers(in: transcript), [])
    }

    func testQuestionNavigationDetectorDetectsArrowNavigationHints() {
        let transcript = """
        Choose deployment environment:
        Staging
        Production
        Use ↑/↓ to navigate, Enter to select, Esc to cancel
        """
        XCTAssertTrue(AgentQuestionNavigationDetector.hasInteractiveMenu(in: transcript))
    }

    func testQuestionNavigationDetectorRejectsPlainProseAndEmptyInput() {
        XCTAssertFalse(AgentQuestionNavigationDetector.hasInteractiveMenu(in: ""))
        XCTAssertFalse(AgentQuestionNavigationDetector.hasInteractiveMenu(in: "   \n\t\n  "))

        let prose = """
        I have updated AgentRemoteControlView.swift and verified the layout.
        All unit tests are passing with zero warnings.
        Let me know if you want me to open a pull request.
        """
        XCTAssertFalse(AgentQuestionNavigationDetector.hasInteractiveMenu(in: prose))
        XCTAssertEqual(AgentQuestionNavigationDetector.detectedOptionNumbers(in: prose), [])
    }

    func testQuestionNavigationDetectorExtractsOptionNumbersCappedToOneThroughSix() {
        let transcript = """
        Choose an option:
        0. Zero should be ignored
        ❯ 1. First option
          2) Second option
          3. Third option
          7. Seventh should be ignored
          12. Twelfth should be ignored
        """
        XCTAssertEqual(AgentQuestionNavigationDetector.detectedOptionNumbers(in: transcript), [1, 2, 3])
    }

    // MARK: - AgentComposerPrimaryAction

    func testComposerPrimaryActionShowsStopWhenWorkingWithEmptyOrWhitespaceDraft() {
        XCTAssertEqual(
            AgentComposerPrimaryAction.resolve(liveStatus: .working, draftPrompt: ""),
            .stop
        )
        XCTAssertEqual(
            AgentComposerPrimaryAction.resolve(liveStatus: .working, draftPrompt: "   \n\t  "),
            .stop
        )
    }

    func testComposerPrimaryActionShowsSendWithQueueWhenWorkingWithDraft() {
        XCTAssertEqual(
            AgentComposerPrimaryAction.resolve(liveStatus: .working, draftPrompt: "Run tests next"),
            .sendWithQueue
        )
    }

    func testComposerPrimaryActionShowsSendWhenNotWorking() {
        for status: AgentInboxStatus in [.idle, .done, .blocked] {
            XCTAssertEqual(
                AgentComposerPrimaryAction.resolve(liveStatus: status, draftPrompt: ""),
                .send
            )
            XCTAssertEqual(
                AgentComposerPrimaryAction.resolve(liveStatus: status, draftPrompt: "Hello"),
                .send
            )
        }
    }

    func testInterruptTurnClearingTimestampsAllowsImmediateIdleResolution() {
        let now = Date()
        // While lastSentAt is fresh, resolver keeps `.working`.
        let workingStatus = AgentLiveStatusResolver.resolve(
            classifiedStatus: .idle,
            transcriptChanged: false,
            isInitialLoad: false,
            lastTranscriptChangedAt: now,
            lastSentAt: now,
            now: now
        )
        XCTAssertEqual(workingStatus, .working)

        // Once interruptActiveTurn clears lastSentAt and lastTranscriptChangedAt,
        // resolver immediately reflects `.idle` instead of holding `.working` for 4s.
        let interruptedStatus = AgentLiveStatusResolver.resolve(
            classifiedStatus: .idle,
            transcriptChanged: false,
            isInitialLoad: false,
            lastTranscriptChangedAt: nil,
            lastSentAt: nil,
            now: now
        )
        XCTAssertEqual(interruptedStatus, .idle)

        let escCmd = TMuxSessionHelper.sendSpecialKeyCommand(sessionName: "claude", paneID: nil, key: "Escape")
        let ctrlCCmd = TMuxSessionHelper.sendSpecialKeyCommand(sessionName: "claude", paneID: nil, key: "C-c")
        XCTAssertTrue(escCmd.contains("Escape"))
        XCTAssertTrue(ctrlCCmd.contains("C-c"))
    }

    // MARK: - AgentVoiceDictationController Generation Guard

    func testVoiceDictationGenerationGuardRejectsStaleOrStoppedCallbacks() {
        XCTAssertTrue(
            AgentVoiceDictationController.shouldAcceptRecognitionCallback(
                isRecording: true,
                currentGeneration: 3,
                callbackGeneration: 3
            )
        )
        XCTAssertFalse(
            AgentVoiceDictationController.shouldAcceptRecognitionCallback(
                isRecording: false,
                currentGeneration: 3,
                callbackGeneration: 3
            )
        )
        XCTAssertFalse(
            AgentVoiceDictationController.shouldAcceptRecognitionCallback(
                isRecording: true,
                currentGeneration: 4,
                callbackGeneration: 3
            )
        )
    }

    func testVoiceDictationStopRecordingInvalidatesGenerationToken() {
        let controller = AgentVoiceDictationController(locale: Locale(identifier: "en-US"))
        let initialGeneration = controller.recordingGeneration
        XCTAssertFalse(controller.isRecording)

        controller.stopRecording()

        XCTAssertFalse(controller.isRecording)
        XCTAssertEqual(controller.recordingGeneration, initialGeneration &+ 1)
        XCTAssertFalse(
            AgentVoiceDictationController.shouldAcceptRecognitionCallback(
                isRecording: controller.isRecording,
                currentGeneration: controller.recordingGeneration,
                callbackGeneration: initialGeneration
            )
        )
    }

    func testComposerPrimaryActionResetsCleanlyWhenDraftIsClearedAfterSendOrQueue() {
        // While working with non-empty draft, composer offers Send + Queue.
        XCTAssertEqual(
            AgentComposerPrimaryAction.resolve(liveStatus: .working, draftPrompt: "Deploy staging"),
            .sendWithQueue
        )
        // Once draftPrompt is cleared to "", composer immediately returns to Stop.
        XCTAssertEqual(
            AgentComposerPrimaryAction.resolve(liveStatus: .working, draftPrompt: ""),
            .stop
        )
        // When idle, clearing draftPrompt keeps Send mode cleanly.
        XCTAssertEqual(
            AgentComposerPrimaryAction.resolve(liveStatus: .idle, draftPrompt: ""),
            .send
        )
    }

    func testCompactHeaderSubtitleAvoidsDuplicatingAgentName() {
        let standardItem = makeItem(
            hostLabel: "Mac Studio M4 Max",
            sessionName: "termapp-ai-claude-ambertty",
            status: .working
        )
        // displayTitle is "Claude Code · ambertty", which already includes "Claude Code".
        XCTAssertEqual(
            AgentRemoteControlView.compactHeaderSubtitle(for: standardItem),
            "Mac Studio M4 Max"
        )

        let noHostItem = makeItem(
            hostLabel: "   ",
            sessionName: "termapp-ai-claude-ambertty",
            status: .idle
        )
        XCTAssertEqual(
            AgentRemoteControlView.compactHeaderSubtitle(for: noHostItem),
            "termapp-ai-claude-ambertty"
        )
    }

    func testComposerReturnKeyRoutingQueuesOnBareReturnWhenWorking() {
        XCTAssertEqual(
            AgentChatComposerSection.resolveReturnKeyRoute(
                primaryActionMode: .sendWithQueue,
                isBareReturn: true,
                canSend: true,
                canQueue: true
            ),
            .queue
        )
        XCTAssertEqual(
            AgentChatComposerSection.resolveReturnKeyRoute(
                primaryActionMode: .sendWithQueue,
                isBareReturn: false,
                canSend: true,
                canQueue: true
            ),
            .send
        )
        XCTAssertEqual(
            AgentChatComposerSection.resolveReturnKeyRoute(
                primaryActionMode: .send,
                isBareReturn: true,
                canSend: true,
                canQueue: false
            ),
            .send
        )
        XCTAssertEqual(
            AgentChatComposerSection.resolveReturnKeyRoute(
                primaryActionMode: .stop,
                isBareReturn: true,
                canSend: false,
                canQueue: false
            ),
            .ignore
        )
    }

    func testShouldSuppressActiveSessionPillCoversPushedAndSplitPane() {
        XCTAssertTrue(AgentRemoteControlView.shouldSuppressActiveSessionPill(for: .pushed))
        XCTAssertTrue(AgentRemoteControlView.shouldSuppressActiveSessionPill(for: .splitPane))
        XCTAssertFalse(AgentRemoteControlView.shouldSuppressActiveSessionPill(for: .sheet))
    }

    func testLaunchDetachedCommandForReattachUsesIdempotentHasSessionOrCreate() {
        let agent = AIAgentDescriptor(builtIn: .claude)

        let reattachCmd = LaunchAIAgentSheet.detachedLaunchCommand(
            agent: agent,
            workingDirectory: "~/projects/demo",
            extraArgs: "",
            sessionName: "termapp-ai-claude-demo",
            reattachExisting: true
        )
        XCTAssertTrue(reattachCmd.contains("if ! tmux has-session -t"))
        XCTAssertTrue(reattachCmd.contains("tmux new-session -d -s"))
        XCTAssertFalse(reattachCmd.contains("while tmux has-session"))

        let freshCmd = LaunchAIAgentSheet.detachedLaunchCommand(
            agent: agent,
            workingDirectory: "~/projects/demo",
            extraArgs: "",
            sessionName: "termapp-ai-claude-demo",
            reattachExisting: false
        )
        XCTAssertTrue(freshCmd.contains("while tmux has-session"))
        XCTAssertTrue(freshCmd.contains("tmux new-session -d -s"))
    }
}
