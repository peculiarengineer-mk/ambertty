import Foundation
import Store
import XCTest
@testable import TermApp

@MainActor
final class AgentComposerAndTUIChoicesTests: XCTestCase {

    // MARK: - SessionManager ActiveSessionPill Suppression

    func testSessionManagerAgentControlPresentationRefCountingAndClamping() {
        let suiteName = "AgentComposerAndTUIChoicesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = SessionManager(cacheDefaults: defaults)
        XCTAssertEqual(manager.agentControlPresentationCount, 0)
        XCTAssertFalse(manager.isPresentingAgentControl)
        XCTAssertTrue(
            RootView.shouldShowActiveSessionPill(
                hasPill: true,
                isPresentingAgentControl: manager.isPresentingAgentControl
            )
        )

        // End when already zero clamps cleanly at 0.
        manager.endAgentControlPresentation()
        XCTAssertEqual(manager.agentControlPresentationCount, 0)
        XCTAssertFalse(manager.isPresentingAgentControl)

        // Entering pushed AgentRemoteControlView hides ActiveSessionPill.
        manager.beginAgentControlPresentation()
        XCTAssertEqual(manager.agentControlPresentationCount, 1)
        XCTAssertTrue(manager.isPresentingAgentControl)
        XCTAssertFalse(
            RootView.shouldShowActiveSessionPill(
                hasPill: true,
                isPresentingAgentControl: manager.isPresentingAgentControl
            )
        )

        // Nested push increments cleanly without losing suppression when inner pops.
        manager.beginAgentControlPresentation()
        XCTAssertEqual(manager.agentControlPresentationCount, 2)
        XCTAssertTrue(manager.isPresentingAgentControl)

        manager.endAgentControlPresentation()
        XCTAssertEqual(manager.agentControlPresentationCount, 1)
        XCTAssertTrue(manager.isPresentingAgentControl)

        // Popping back to AgentsDashboardView restores ActiveSessionPill immediately.
        manager.endAgentControlPresentation()
        XCTAssertEqual(manager.agentControlPresentationCount, 0)
        XCTAssertFalse(manager.isPresentingAgentControl)
        XCTAssertTrue(
            RootView.shouldShowActiveSessionPill(
                hasPill: true,
                isPresentingAgentControl: manager.isPresentingAgentControl
            )
        )
        XCTAssertFalse(
            RootView.shouldShowActiveSessionPill(
                hasPill: false,
                isPresentingAgentControl: manager.isPresentingAgentControl
            )
        )
    }

    // MARK: - Screenshot Exact Horizontal Effort Picker Transcript

    func testParseInteractiveQuestionExtractsExactScreenshotEffortSlider() throws {
        let screenshotTranscript = """
        Gemini Carbon Gemini Helium Gemini Hydrogen
        Orchestrator Claude Opus 5.5

        Effort ◂
        ●──────────◎──────────○
        ──────○  ▸ low   medium   high
        xhigh Balanced speed and reasoning quality for most
        tasks [1-6 of 7 items]
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: screenshotTranscript))
        XCTAssertEqual(question.prompt, "Effort")
        XCTAssertNotEqual(question.prompt, "[1-6 of 7 items]")
        XCTAssertFalse(question.isApprovalPrompt)
        XCTAssertFalse(question.isNumbered)
        XCTAssertTrue(question.isHorizontalPicker)
        XCTAssertTrue(question.isInteractiveTUIPicker)
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "low", isSelected: true),
            AgentChoiceOption(number: 2, label: "medium", isSelected: false),
            AgentChoiceOption(number: 3, label: "high", isSelected: false),
            AgentChoiceOption(number: 4, label: "xhigh", isSelected: false),
        ])

        let snapshot = CachedTranscriptSnapshot.build(transcript: screenshotTranscript)
        XCTAssertEqual(snapshot.interactiveQuestion, question)
        XCTAssertTrue(snapshot.hasInteractiveTUIPickerCue)
        XCTAssertTrue(
            AgentRemoteControlView.shouldShowDecisionCard(
                liveStatus: .blocked,
                interactiveQuestion: snapshot.interactiveQuestion,
                isDismissed: false
            )
        )

        // Inbox classifier must also never surface "[1-6 of 7 items]" as the blockedPrompt title.
        let classified = AgentInboxClassifier.classify(paneOutput: screenshotTranscript, detectedCommand: "agy")
        XCTAssertEqual(classified.status, .blocked)
        XCTAssertEqual(classified.blockedPrompt, "Effort")
        XCTAssertFalse(classified.blockedPrompt?.contains("[1-6 of 7 items]") == true)
    }

    func testParseInteractiveQuestionExtractsHorizontalEffortSliderWithWrappedSelectedXhigh() throws {
        let transcript = """
        Effort ◂
        ○──────────○──────────○
        ──────●  low   medium   high
        ▸ xhigh Maximum reasoning effort for complex tasks
        [1-6 of 7 items]
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertEqual(question.prompt, "Effort")
        XCTAssertFalse(question.isApprovalPrompt)
        XCTAssertTrue(question.isHorizontalPicker)
        XCTAssertTrue(question.isInteractiveTUIPicker)
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "low", isSelected: false),
            AgentChoiceOption(number: 2, label: "medium", isSelected: false),
            AgentChoiceOption(number: 3, label: "high", isSelected: false),
            AgentChoiceOption(number: 4, label: "xhigh", isSelected: true),
        ])
    }

    func testParseInteractiveQuestionExtractsUnwrappedHorizontalSliderWithMiddleSelection() throws {
        let transcript = """
        Effort ◂
        ○──────────●──────────○──────────○
          low   ▸ medium   high   xhigh
        Balanced speed and reasoning quality for most tasks
        [1-6 of 7 items]
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertEqual(question.prompt, "Effort")
        XCTAssertTrue(question.isHorizontalPicker)
        XCTAssertTrue(question.isInteractiveTUIPicker)
        XCTAssertFalse(question.isApprovalPrompt)
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "low", isSelected: false),
            AgentChoiceOption(number: 2, label: "medium", isSelected: true),
            AgentChoiceOption(number: 3, label: "high", isSelected: false),
            AgentChoiceOption(number: 4, label: "xhigh", isSelected: false),
        ])
    }

    // MARK: - Vertical Paginated /model Picker

    func testParseInteractiveQuestionExtractsVerticalPaginatedAgyModelList() throws {
        let transcript = """
        Select Model
        ▸ Gemini Neon
          Gemini Carbon
          Gemini Helium
          Gemini Hydrogen
          Orchestrator
          Claude Opus 5.5
        [1-6 of 7 items]
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertEqual(question.prompt, "Select Model")
        XCTAssertFalse(question.isApprovalPrompt)
        XCTAssertFalse(question.isNumbered)
        XCTAssertFalse(question.isHorizontalPicker)
        XCTAssertTrue(question.isInteractiveTUIPicker)
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "Gemini Neon", isSelected: true),
            AgentChoiceOption(number: 2, label: "Gemini Carbon", isSelected: false),
            AgentChoiceOption(number: 3, label: "Gemini Helium", isSelected: false),
            AgentChoiceOption(number: 4, label: "Gemini Hydrogen", isSelected: false),
            AgentChoiceOption(number: 5, label: "Orchestrator", isSelected: false),
            AgentChoiceOption(number: 6, label: "Claude Opus 5.5", isSelected: false),
        ])
    }

    func testParseInteractiveQuestionExtractsVerticalPaginatedModelListWithEffortSectionBelow() throws {
        let transcript = """
        Select Model ◂
          Gemini Neon
        ▸ Gemini Carbon
          Gemini Helium
          Gemini Hydrogen
          Orchestrator
          Claude Opus 5.5

        Effort
        ●──────────◎──────────○──────────○
          low   medium   high   xhigh
        Balanced speed and reasoning quality for most tasks
        [1-6 of 7 items]
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertEqual(question.prompt, "Select Model")
        XCTAssertFalse(question.isApprovalPrompt)
        XCTAssertFalse(question.isHorizontalPicker)
        XCTAssertTrue(question.isInteractiveTUIPicker)
        XCTAssertEqual(question.options.count, 6)
        XCTAssertEqual(question.options[1], AgentChoiceOption(number: 2, label: "Gemini Carbon", isSelected: true))
    }

    func testTriangleCursorDoesNotMisclassifyCollapsedThoughtOrToolCallAsTUIMenu() {
        let thoughtTranscript = """
        ▸ Thought for 5s
        Updated the parser cleanly.
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: thoughtTranscript))

        let toolCallTranscript = """
        ▸ ReadFile(App/RootView.swift)
        ▸ SearchFiles(SessionManager)
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: toolCallTranscript))
    }

    // MARK: - Pagination & Slider Chrome Filtering

    func testPaginationFootersAndSliderTracksAreRecognizedAsTUINoise() {
        XCTAssertTrue(AgentTranscriptParser.isPaginationFooterLine("[1-6 of 7 items]"))
        XCTAssertTrue(AgentTranscriptParser.isPaginationFooterLine("[7-7 of 7 items]"))
        XCTAssertTrue(AgentTranscriptParser.isPaginationFooterLine("(1/7)"))
        XCTAssertTrue(AgentTranscriptParser.containsPaginationFooter("tasks [1-6 of 7 items]"))
        XCTAssertFalse(AgentTranscriptParser.isPaginationFooterLine("tasks [1-6 of 7 items]"))

        XCTAssertTrue(AgentTranscriptParser.isTUINoiseLine("[1-6 of 7 items]"))
        XCTAssertTrue(AgentTranscriptParser.isTUINoiseLine("[7-7 of 7 items]"))
        XCTAssertTrue(AgentTranscriptParser.isTUINoiseLine("(1/7)"))
        XCTAssertTrue(AgentTranscriptParser.isTUINoiseLine("●──────────◎──────────○"))
        XCTAssertFalse(AgentTranscriptParser.isTUINoiseLine("● Edit(App/RootView.swift)"))

        XCTAssertTrue(AgentTranscriptParser.hasInteractiveTUIPickerCue(in: "Effort ◂\n[1-6 of 7 items]"))
        XCTAssertFalse(AgentTranscriptParser.hasInteractiveTUIPickerCue(in: "All unit tests passed cleanly."))
    }

    // MARK: - Horizontal & Vertical Arrow-Delta Navigation Dispatch

    func testHorizontalAndVerticalArrowDeltaNavigationCalculation() {
        let horizontalQuestion = AgentInteractiveQuestion(
            prompt: "Effort",
            options: [
                AgentChoiceOption(number: 1, label: "low", isSelected: true),
                AgentChoiceOption(number: 2, label: "medium", isSelected: false),
                AgentChoiceOption(number: 3, label: "high", isSelected: false),
                AgentChoiceOption(number: 4, label: "xhigh", isSelected: false),
            ],
            isApprovalPrompt: false,
            isNumbered: false,
            isHorizontalPicker: true,
            isInteractiveTUIPicker: true
        )

        // low (0) -> high (2): 2x Right + Enter
        XCTAssertEqual(
            AgentQuestionNavigationDetector.navigationKeys(
                selecting: horizontalQuestion.options[2],
                in: horizontalQuestion
            ),
            ["Right", "Right", "Enter"]
        )

        // low (0) -> low (0): Enter only
        XCTAssertEqual(
            AgentQuestionNavigationDetector.navigationKeys(
                selecting: horizontalQuestion.options[0],
                in: horizontalQuestion
            ),
            ["Enter"]
        )

        // Horizontal reverse delta: xhigh (3) -> medium (1): 2x Left + Enter
        XCTAssertEqual(
            AgentQuestionNavigationDetector.navigationKeys(
                fromSelectedIndex: 3,
                toTargetIndex: 1,
                isHorizontal: true
            ),
            ["Left", "Left", "Enter"]
        )

        // Stepping horizontally without confirming
        XCTAssertEqual(
            AgentQuestionNavigationDetector.navigationKeys(
                fromSelectedIndex: 0,
                toTargetIndex: 2,
                isHorizontal: true,
                pressEnter: false
            ),
            ["Right", "Right"]
        )

        // Vertical unnumbered menu: Gemini Neon (0) -> Orchestrator (4): 4x Down + Enter
        let verticalQuestion = AgentInteractiveQuestion(
            prompt: "Select Model",
            options: [
                AgentChoiceOption(number: 1, label: "Gemini Neon", isSelected: true),
                AgentChoiceOption(number: 2, label: "Gemini Carbon", isSelected: false),
                AgentChoiceOption(number: 3, label: "Gemini Helium", isSelected: false),
                AgentChoiceOption(number: 4, label: "Gemini Hydrogen", isSelected: false),
                AgentChoiceOption(number: 5, label: "Orchestrator", isSelected: false),
            ],
            isApprovalPrompt: false,
            isNumbered: false,
            isHorizontalPicker: false,
            isInteractiveTUIPicker: true
        )
        XCTAssertEqual(
            AgentQuestionNavigationDetector.navigationKeys(
                selecting: verticalQuestion.options[4],
                in: verticalQuestion
            ),
            ["Down", "Down", "Down", "Down", "Enter"]
        )

        // Navigation key tmux mapping
        XCTAssertEqual(
            AgentRemoteNavigationKey.allCases.map(\.tmuxKeyName),
            ["Up", "Down", "Left", "Right", "Escape", "Enter"]
        )
    }
}
