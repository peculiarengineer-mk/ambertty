import Foundation
import XCTest
@testable import TermApp

@MainActor
final class AgentTranscriptParserTests: XCTestCase {

    // MARK: - User Prompt Extraction

    func testParseExtractsUserPromptsFromAllSupportedPrefixes() {
        let transcript = """
        ❯ Fix the login button layout
        I'll inspect the login view now.
        › Also add a dark mode test
        Sure, adding the test.
        > Run the test suite
        All tests passed.
        You: Ship it
        Done!
        User: Thanks
        ❯
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        let userMessages = blocks.compactMap { block -> String? in
            if case .userMessage(_, let text) = block { return text }
            return nil
        }

        XCTAssertEqual(userMessages, [
            "Fix the login button layout",
            "Also add a dark mode test",
            "Run the test suite",
            "Ship it",
            "Thanks",
        ])
    }

    func testParseDoesNotTreatInteractiveChoiceLinesAsUserMessages() {
        let transcript = """
        Do you want to proceed?
        ❯ 1. Yes
          2. Yes, and don't ask again
          3. No
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        let userMessages = blocks.compactMap { block -> String? in
            if case .userMessage(_, let text) = block { return text }
            return nil
        }

        XCTAssertTrue(userMessages.isEmpty)
    }

    func testParseHandlesEmptyAndWhitespaceTranscript() {
        XCTAssertEqual(AgentTranscriptParser.parse(""), [])
        XCTAssertEqual(AgentTranscriptParser.parse("   \n\n\t\r\n  "), [])
    }

    // MARK: - Assistant Markdown & Fenced Code Block Splitting

    func testSplitMarkdownSegmentsSeparatesProseAndFencedCodeBlocks() {
        let text = """
        Here is the fix for **SwiftUI**:

        ```swift
        struct DemoView: View {
            var body: some View { Text("Hello") }
        }
        ```

        And run this command:

        ```
        $ swift test
        ```

        Let me know if you want changes.
        """

        let segments = AgentTranscriptParser.splitMarkdownSegments(text)
        XCTAssertEqual(segments, [
            .prose("Here is the fix for **SwiftUI**:"),
            .codeBlock(
                language: "swift",
                code: "struct DemoView: View {\n    var body: some View { Text(\"Hello\") }\n}"
            ),
            .prose("And run this command:"),
            .codeBlock(language: nil, code: "$ swift test"),
            .prose("Let me know if you want changes."),
        ])
    }

    func testSplitMarkdownSegmentsHandlesUnclosedStreamingCodeFence() {
        let text = """
        Streaming snippet:
        ```python
        print("hello")
        """

        let segments = AgentTranscriptParser.splitMarkdownSegments(text)
        XCTAssertEqual(segments, [
            .prose("Streaming snippet:"),
            .codeBlock(language: "python", code: "print(\"hello\")"),
        ])
    }

    func testParsePreservesFencedCodeBlocksInsideAssistantMessage() {
        let transcript = """
        ❯ Show me a shell snippet
        Here is the snippet:
        ```bash
        $ echo "hello"
        > not a user prompt
        ```
        Hope that helps!
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        XCTAssertEqual(blocks.count, 2)

        guard case .userMessage(_, let userText) = blocks[0] else {
            return XCTFail("Expected userMessage at index 0")
        }
        XCTAssertEqual(userText, "Show me a shell snippet")

        guard case .assistantMessage(_, let assistantText) = blocks[1] else {
            return XCTFail("Expected assistantMessage at index 1")
        }
        let segments = AgentTranscriptParser.splitMarkdownSegments(assistantText)
        XCTAssertEqual(segments, [
            .prose("Here is the snippet:"),
            .codeBlock(language: "bash", code: "$ echo \"hello\"\n> not a user prompt"),
            .prose("Hope that helps!"),
        ])
    }

    // MARK: - Tool Activity Collapsing & Summaries

    func testParseCollapsesConsecutiveToolLinesIntoSummaryPill() {
        let transcript = """
        ❯ Refactor auth and run tests
        ● Edit(App/Auth/LoginView.swift)
        ⎿  Updated 18 lines
        ● Write(App/Auth/SessionStore.swift)
        ● Bash(swift build)
        $ swift test
        Running unit tests...
        All tests are green now!
        """

        let blocks = AgentTranscriptParser.parse(transcript)

        let toolBlocks = blocks.compactMap { block -> (summary: String, entries: [String])? in
            if case .toolActivity(_, let summary, let entries) = block {
                return (summary, entries)
            }
            return nil
        }

        XCTAssertEqual(toolBlocks.count, 1)
        XCTAssertEqual(toolBlocks[0].summary, "Edited 2 files · Ran 3 commands")
        XCTAssertEqual(toolBlocks[0].entries.count, 6)
    }

    func testSummarizeToolEntriesHandlesReadsSearchesAndGenericFallback() {
        let mixed = [
            "● Read(App/App.swift)",
            "● Grep(ProDesign)",
            "● Glob(**/*.swift)",
        ]
        XCTAssertEqual(
            AgentTranscriptParser.summarizeToolEntries(mixed),
            "Read 1 file · 2 searches"
        )

        let generic = [
            "✓ Connected to host",
            "⏺ Syncing state",
            "✔ Ready",
            "✗ Ignored stale cache",
        ]
        XCTAssertEqual(
            AgentTranscriptParser.summarizeToolEntries(generic),
            "4 tool actions"
        )

        XCTAssertEqual(
            AgentTranscriptParser.summarizeToolEntries(["✓ Done"]),
            "1 tool action"
        )
    }

    // MARK: - Artifact Hint Extraction

    func testParseExtractsFilesPlansAndLocalhostURLsWithDeduplication() {
        let transcript = """
        ● Edit(App/Agents/AgentRemoteControlView.swift)
        ● Write(docs/implementation_plan.md)
        ● Edit(App/Agents/AgentRemoteControlView.swift)
        ❯ Check the preview server
        Dev server running at http://localhost:3000/dashboard and also check task.md for remaining items.
        Preview mirror: http://localhost:3000/dashboard
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        let hints = blocks.compactMap { block -> (ArtifactHintKind, String, String)? in
            if case .artifactHint(_, let kind, let title, let subtitle) = block {
                return (kind, title, subtitle)
            }
            return nil
        }

        XCTAssertEqual(hints.count, 4)
        XCTAssertEqual(hints[0].0, .file)
        XCTAssertEqual(hints[0].1, "AgentRemoteControlView.swift")
        XCTAssertEqual(hints[0].2, "App/Agents/AgentRemoteControlView.swift")

        XCTAssertEqual(hints[1].0, .plan)
        XCTAssertEqual(hints[1].1, "implementation_plan.md")
        XCTAssertEqual(hints[1].2, "docs/implementation_plan.md")

        XCTAssertEqual(hints[2].0, .previewURL)
        XCTAssertEqual(hints[2].1, "localhost:3000/dashboard")
        XCTAssertEqual(hints[2].2, "http://localhost:3000/dashboard")

        XCTAssertEqual(hints[3].0, .plan)
        XCTAssertEqual(hints[3].1, "task.md")
        XCTAssertEqual(hints[3].2, "task.md")
    }

    // MARK: - Interactive Decision Card Parser

    func testParseInteractiveQuestionExtractsClaudeCodeApprovalMenu() {
        let transcript = """
        ● Bash(swift test)
        Do you want to proceed?
        ❯ 1. Yes
          2. Yes, and don't ask again for swift test commands
          3. No
        """

        let question = AgentTranscriptParser.parseInteractiveQuestion(from: transcript)
        XCTAssertNotNil(question)
        XCTAssertEqual(question?.prompt, "Do you want to proceed?")
        XCTAssertEqual(question?.isApprovalPrompt, true)
        XCTAssertEqual(question?.options, [
            AgentChoiceOption(number: 1, label: "Yes", isSelected: true),
            AgentChoiceOption(number: 2, label: "Yes, and don't ask again for swift test commands", isSelected: false),
            AgentChoiceOption(number: 3, label: "No", isSelected: false),
        ])
    }

    func testParseInteractiveQuestionExtractsCodexInquirerMenu() {
        let transcript = """
        Which database driver should we configure?
        › 1. PostgreSQL
          2. SQLite
          3. DuckDB
        """

        let question = AgentTranscriptParser.parseInteractiveQuestion(from: transcript)
        XCTAssertNotNil(question)
        XCTAssertEqual(question?.prompt, "Which database driver should we configure?")
        XCTAssertEqual(question?.isApprovalPrompt, false)
        XCTAssertEqual(question?.options, [
            AgentChoiceOption(number: 1, label: "PostgreSQL", isSelected: true),
            AgentChoiceOption(number: 2, label: "SQLite", isSelected: false),
            AgentChoiceOption(number: 3, label: "DuckDB", isSelected: false),
        ])
    }

    func testParseInteractiveQuestionExtractsPlainNumberedList() {
        let transcript = """
        Pick a release track:
        1. TestFlight Internal
        2) App Store Production
        """

        let question = AgentTranscriptParser.parseInteractiveQuestion(from: transcript)
        XCTAssertNotNil(question)
        XCTAssertEqual(question?.prompt, "Pick a release track:")
        XCTAssertEqual(question?.isApprovalPrompt, false)
        XCTAssertEqual(question?.options, [
            AgentChoiceOption(number: 1, label: "TestFlight Internal", isSelected: false),
            AgentChoiceOption(number: 2, label: "App Store Production", isSelected: false),
        ])
    }

    func testParseInteractiveQuestionExtractsStandaloneYesNoApprovalPrompt() {
        let transcript = """
        ● Bash(rm -rf .build)
        Allow Bash(rm -rf .build)? [y/n]
        """

        let question = AgentTranscriptParser.parseInteractiveQuestion(from: transcript)
        XCTAssertNotNil(question)
        XCTAssertEqual(question?.prompt, "Allow Bash(rm -rf .build)? [y/n]")
        XCTAssertEqual(question?.options, [])
        XCTAssertEqual(question?.isApprovalPrompt, true)
    }

    func testParseInteractiveQuestionExtractsAntigravityWorkspaceTrustMenu() throws {
        let transcript = """
        Accessing workspace:
        /Users/dev/projects/demo-app
        Do you trust the contents of this project?
        Antigravity CLI requires permission to read, edit, and execute files here.
        > Yes, I trust this folder
        No, exit
        ↑/↓ Navigate · enter Confirm
        auto · Gemini 4 Neon · medium
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertFalse(question.isNumbered)
        XCTAssertTrue(question.isApprovalPrompt)
        XCTAssertTrue(question.prompt?.contains("Do you trust the contents of this project?") == true)
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "Yes, I trust this folder", isSelected: true),
            AgentChoiceOption(number: 2, label: "No, exit", isSelected: false),
        ])

        XCTAssertEqual(
            AgentQuestionNavigationDetector.navigationKeys(selecting: question.options[0], in: question),
            ["Enter"]
        )
        XCTAssertEqual(
            AgentQuestionNavigationDetector.navigationKeys(selecting: question.options[1], in: question),
            ["Down", "Enter"]
        )
        XCTAssertEqual(
            AgentQuestionNavigationDetector.navigationKeys(fromSelectedIndex: 2, toTargetIndex: 0),
            ["Up", "Up", "Enter"]
        )

        XCTAssertTrue(AgentTranscriptParser.isTUINoiseLine("↑/↓ Navigate · enter Confirm"))
        XCTAssertTrue(AgentTranscriptParser.isTUINoiseLine("auto · Gemini 4 Neon · medium"))
    }

    func testParseInteractiveQuestionUnnumberedMenuWithSecondOptionSelectedAndNoFalsePositives() throws {
        let secondSelected = """
        Do you trust the contents of this project?
        Antigravity CLI requires permission to read, edit, and execute files here.
        Yes, I trust this folder
        > No, exit
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: secondSelected))
        XCTAssertFalse(question.isNumbered)
        XCTAssertTrue(question.isApprovalPrompt)
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "Yes, I trust this folder", isSelected: false),
            AgentChoiceOption(number: 2, label: "No, exit", isSelected: true),
        ])
        XCTAssertEqual(
            AgentQuestionNavigationDetector.navigationKeys(selecting: question.options[0], in: question),
            ["Up", "Enter"]
        )
        XCTAssertEqual(
            AgentQuestionNavigationDetector.navigationKeys(selecting: question.options[1], in: question),
            ["Enter"]
        )

        // Regular user chat prompt followed by prose must NOT trigger an unnumbered menu.
        let chatTranscript = """
        > Run the test suite
        All tests passed.
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: chatTranscript))
    }

    func testParseInteractiveQuestionReturnsNilForUserPromptFollowedByThinkingAndWorkingHint() {
        let transcript = """
        Want me to run npm install and deploy it to Cloudflare now?
        > Ok now let's update the dns and move...
        ▾ Thought for 5s, 402 tokens
        Dependencies require local installation to...
        available. Authentication status and existing...
        esc to cancel
        auto · Gemini 4 Neon · medium
        """

        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))

        // Unnumbered menu buried above normal AI reply prose must also be rejected.
        let buriedUnnumberedMenu = """
        Do you trust the contents of this project?
        > Yes, I trust this folder
        No, exit
        Great, I'll start inspecting the repository now.
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: buriedUnnumberedMenu))
    }

    func testParseInteractiveQuestionReturnsNilForRegularProse() {
        let transcript = """
        I updated the layout and verified that all tests pass.
        Let me know if you want me to open a pull request.
        """

        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: ""))
    }

    func testParseInteractiveQuestionReturnsNilForNumberedSummaryOfChanges() {
        let summaryTranscript = """
        Summary of changes:
        1. Updated auth
        2. Added tests
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: summaryTranscript))

        let filesModifiedTranscript = """
        Files modified:
        1. App/Agents/AgentTranscriptParser.swift
        2. App/Agents/AgentRemoteControlView.swift
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: filesModifiedTranscript))

        let nextStepsTranscript = """
        Next steps:
        1. Run the test suite
        2. Deploy to staging
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: nextStepsTranscript))
    }

    func testParseInteractiveQuestionReturnsNilForNumberedAuditSections() {
        let auditTranscript = """
        Here are the issues found:
        3. CSS & Structure Issues
        - detail
        4. Content Issues
        - detail
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: auditTranscript))

        let wrappedAuditTranscript = """
        3. CSS & Structure Issues
        • Leftover purple color accents in public/styles.css
        • Duplicated inline styles & scripts
        4. Content, Branding & SEO Issues
        • Navbar brand KM instead of MK on all 5 subpages
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: wrappedAuditTranscript))
    }

    func testParseInteractiveQuestionReturnsNilForNumberedListFollowedByConcludingProse() {
        let stepsTranscript = """
        Steps taken:
        1. Built app
        2. Ran tests
        Everything is green.
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: stepsTranscript))

        let buriedQuestionListTranscript = """
        Which database driver should we configure?
        1. PostgreSQL
        2. SQLite
        I went ahead and configured PostgreSQL. All tests passed.
        """
        XCTAssertNil(AgentTranscriptParser.parseInteractiveQuestion(from: buriedQuestionListTranscript))
    }

    func testParseInteractiveQuestionExtractsNumberedListWithTrailingQuestion() throws {
        let transcript = """
        Options:
        1. Refactor now
        2. Defer to later
        Which one do you prefer?
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertEqual(question.prompt, "Which one do you prefer?")
        XCTAssertFalse(question.isApprovalPrompt)
        XCTAssertTrue(question.isNumbered)
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "Refactor now", isSelected: false),
            AgentChoiceOption(number: 2, label: "Defer to later", isSelected: false),
        ])
    }

    func testShouldShowDecisionCardSuppressesStreamingPlainOptionsWhileWorking() {
        let plainSuggestedOptions = AgentInteractiveQuestion(
            prompt: "Which approach would you like?",
            options: [
                AgentChoiceOption(number: 1, label: "Refactor now", isSelected: false),
                AgentChoiceOption(number: 2, label: "Defer to later", isSelected: false),
            ],
            isApprovalPrompt: false,
            isNumbered: true
        )
        let cursorSelectedOptions = AgentInteractiveQuestion(
            prompt: "Which database driver should we configure?",
            options: [
                AgentChoiceOption(number: 1, label: "PostgreSQL", isSelected: true),
                AgentChoiceOption(number: 2, label: "SQLite", isSelected: false),
            ],
            isApprovalPrompt: false,
            isNumbered: true
        )
        let approvalQuestion = AgentInteractiveQuestion(
            prompt: "Do you want to proceed?",
            options: [
                AgentChoiceOption(number: 1, label: "Yes", isSelected: false),
                AgentChoiceOption(number: 2, label: "No", isSelected: false),
            ],
            isApprovalPrompt: true,
            isNumbered: true
        )

        // While working, suppress non-approval, non-cursor-selected Suggested Options cards.
        XCTAssertFalse(
            AgentRemoteControlView.shouldShowDecisionCard(
                liveStatus: .working,
                interactiveQuestion: plainSuggestedOptions,
                isDismissed: false
            )
        )

        // Still show immediately while working for approval prompts or cursor-selected TUI menus.
        XCTAssertTrue(
            AgentRemoteControlView.shouldShowDecisionCard(
                liveStatus: .working,
                interactiveQuestion: cursorSelectedOptions,
                isDismissed: false
            )
        )
        XCTAssertTrue(
            AgentRemoteControlView.shouldShowDecisionCard(
                liveStatus: .working,
                interactiveQuestion: approvalQuestion,
                isDismissed: false
            )
        )

        // Show when idle/done or blocked, unless dismissed.
        XCTAssertTrue(
            AgentRemoteControlView.shouldShowDecisionCard(
                liveStatus: .idle,
                interactiveQuestion: plainSuggestedOptions,
                isDismissed: false
            )
        )
        XCTAssertTrue(
            AgentRemoteControlView.shouldShowDecisionCard(
                liveStatus: .blocked,
                interactiveQuestion: nil,
                isDismissed: false
            )
        )
        XCTAssertFalse(
            AgentRemoteControlView.shouldShowDecisionCard(
                liveStatus: .blocked,
                interactiveQuestion: approvalQuestion,
                isDismissed: true
            )
        )
    }

    // MARK: - Non-Destructive Decision Deny Action Planner

    func testPlanDenyActionConversationalNumberedOptionsSendsNoText() throws {
        let transcript = """
        If you'd like me to work on this, let me know which direction you want:
        1. Clone the repository into a new folder
        2. Migrate the Node.js service to Swift
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertFalse(question.isApprovalPrompt)
        XCTAssertTrue(question.isNumbered)
        XCTAssertEqual(
            AgentTranscriptParser.planDenyAction(for: question),
            .sendText("No")
        )

        // Ensure an option starting with "Node.js" is not mistaken for a "No" decline option.
        let nodeQuestion = AgentInteractiveQuestion(
            prompt: "Which runtime should we target?",
            options: [
                AgentChoiceOption(number: 1, label: "Node.js 22", isSelected: false),
                AgentChoiceOption(number: 2, label: "Swift 6", isSelected: false),
            ],
            isApprovalPrompt: false,
            isNumbered: true
        )
        XCTAssertEqual(
            AgentTranscriptParser.planDenyAction(for: nodeQuestion),
            .sendText("No")
        )
    }

    func testPlanDenyActionSelectsExplicitNoOrDeclineOption() {
        let noExitOption = AgentChoiceOption(number: 2, label: "No, exit", isSelected: false)
        let trustQuestion = AgentInteractiveQuestion(
            prompt: "Do you trust the contents of this project?",
            options: [
                AgentChoiceOption(number: 1, label: "Yes, I trust this folder", isSelected: true),
                noExitOption,
            ],
            isApprovalPrompt: true,
            isNumbered: false
        )
        XCTAssertEqual(
            AgentTranscriptParser.planDenyAction(for: trustQuestion),
            .selectOption(noExitOption)
        )

        for label in ["Deny", "Reject changes", "Cancel", "Skip for now"] {
            let declineOption = AgentChoiceOption(number: 2, label: label, isSelected: false)
            let question = AgentInteractiveQuestion(
                prompt: "Approve tool call?",
                options: [
                    AgentChoiceOption(number: 1, label: "Allow once", isSelected: true),
                    declineOption,
                ],
                isApprovalPrompt: true,
                isNumbered: true
            )
            XCTAssertEqual(
                AgentTranscriptParser.planDenyAction(for: question),
                .selectOption(declineOption),
                "Expected explicit decline option '\(label)' to be selected"
            )
        }
    }

    func testPlanDenyActionApprovalPromptWithoutOptionsSendsLowercaseN() {
        XCTAssertEqual(
            AgentTranscriptParser.planDenyAction(for: nil),
            .sendText("n")
        )

        let standaloneApproval = AgentInteractiveQuestion(
            prompt: "Allow Bash(rm -rf .build)? [y/n]",
            options: [],
            isApprovalPrompt: true,
            isNumbered: true
        )
        XCTAssertEqual(
            AgentTranscriptParser.planDenyAction(for: standaloneApproval),
            .sendText("n")
        )
    }

    func testPlanDenyActionUnnumberedApprovalWithoutNoOptionSendsEscape() {
        let unnumberedApproval = AgentInteractiveQuestion(
            prompt: "Grant permission to edit files?",
            options: [
                AgentChoiceOption(number: 1, label: "Allow once", isSelected: true),
                AgentChoiceOption(number: 2, label: "Allow always", isSelected: false),
            ],
            isApprovalPrompt: true,
            isNumbered: false
        )
        XCTAssertEqual(
            AgentTranscriptParser.planDenyAction(for: unnumberedApproval),
            .sendEscape
        )
    }

    // MARK: - Syntax Highlighting

    func testCodeSyntaxHighlighterReturnsEmptyForEmptyInput() {
        let darkResult = AgentCodeSyntaxHighlighter.highlight("", language: "swift", isDark: true)
        let lightResult = AgentCodeSyntaxHighlighter.highlight("", language: nil, isDark: false)
        XCTAssertTrue(darkResult.characters.isEmpty)
        XCTAssertTrue(lightResult.characters.isEmpty)
    }

    func testCodeSyntaxHighlighterStylesSwiftTokensAndPreservesText() {
        let swiftCode = """
        // Greeting helper
        struct Greeter {
            let count = 42
            func greet() -> String {
                return "Hello"
            }
        }
        """

        for isDark in [true, false] {
            let attributed = AgentCodeSyntaxHighlighter.highlight(swiftCode, language: "swift", isDark: isDark)
            XCTAssertFalse(attributed.characters.isEmpty)
            XCTAssertEqual(String(attributed.characters), swiftCode)

            let foregroundColors = attributed.runs.compactMap(\.foregroundColor)
            XCTAssertGreaterThanOrEqual(Set(foregroundColors).count, 4)
        }
    }

    func testCodeSyntaxHighlighterStylesExplicitAndDetectedDiffs() {
        let diffCode = """
        @@ -1,3 +1,3 @@
         let unchanged = true
        -let oldColor = "brown"
        +let newColor = "amber"
        """

        let explicitDiff = AgentCodeSyntaxHighlighter.highlight(diffCode, language: "diff", isDark: true)
        XCTAssertEqual(String(explicitDiff.characters), diffCode)
        let explicitRunsWithBg = explicitDiff.runs.filter { $0.backgroundColor != nil }
        XCTAssertGreaterThanOrEqual(explicitRunsWithBg.count, 2)

        let autoDetectedDiff = AgentCodeSyntaxHighlighter.highlight(diffCode, language: nil, isDark: false)
        XCTAssertEqual(String(autoDetectedDiff.characters), diffCode)
        let autoRunsWithBg = autoDetectedDiff.runs.filter { $0.backgroundColor != nil }
        XCTAssertGreaterThanOrEqual(autoRunsWithBg.count, 2)
    }

    // MARK: - Semantic Tool Activity Classification

    func testToolActivityClassifierMapsSemanticCategories() {
        XCTAssertEqual(
            AgentToolActivityClassifier.classify(
                summary: "Ran 1 command",
                entries: ["$ swift test", "✗ Test failed with error"]
            ),
            .error
        )
        XCTAssertEqual(
            AgentToolActivityClassifier.classify(
                summary: "Edited 2 files",
                entries: ["● Edit(App/Agents/AgentChatComponents.swift)"]
            ),
            .edit
        )
        XCTAssertEqual(
            AgentToolActivityClassifier.classify(
                summary: "Ran 2 commands",
                entries: ["$ swift test", "✓ All tests passed"]
            ),
            .execution
        )
        XCTAssertEqual(
            AgentToolActivityClassifier.classify(
                summary: "Read 1 file · 2 searches",
                entries: ["● Read(App/App.swift)", "● Grep(ProDesign)"]
            ),
            .inspect
        )
        XCTAssertEqual(
            AgentToolActivityClassifier.classify(
                summary: "1 tool action",
                entries: ["⏺ Waiting for worker"]
            ),
            .neutral
        )
    }

    func testToolActivityEntryToneClassifiesIndividualLines() {
        XCTAssertEqual(AgentToolActivityClassifier.entryTone(for: "+ added line"), .addition)
        XCTAssertEqual(AgentToolActivityClassifier.entryTone(for: "- removed line"), .deletion)
        XCTAssertEqual(AgentToolActivityClassifier.entryTone(for: "✓ Build succeeded"), .success)
        XCTAssertEqual(AgentToolActivityClassifier.entryTone(for: "✗ Build failed"), .error)
        XCTAssertEqual(AgentToolActivityClassifier.entryTone(for: "$ swift test"), .command)
        XCTAssertEqual(AgentToolActivityClassifier.entryTone(for: "⏺ Syncing state"), .neutral)
    }

    // MARK: - Rich Markdown Styler

    func testRichMarkdownStylerClassifiesHeadingsListsAndStatusLines() {
        let prose = """
        # Summary
        - Updated `AgentUserMessageBubble`
        1. Verified tests
        ✓ All checks passed
        ✗ Error: missing token
        ⚠ Warning: stale cache
        """

        let parsed = AgentRichMarkdownStyler.parseLines(prose)
        XCTAssertEqual(parsed, [
            .heading(level: 1, text: "Summary"),
            .bullet(indent: 0, text: "Updated `AgentUserMessageBubble`"),
            .numbered(indent: 0, number: "1", text: "Verified tests"),
            .statusSuccess("✓ All checks passed"),
            .statusError("✗ Error: missing token"),
            .statusWarning("⚠ Warning: stale cache"),
        ])

        let inlineStyled = AgentRichMarkdownStyler.styledInlineMarkdown(
            "Updated `AgentUserMessageBubble` cleanly",
            isDark: true
        )
        XCTAssertTrue(inlineStyled.runs.contains { $0.backgroundColor != nil && $0.foregroundColor != nil })
    }

    func testRichMarkdownStylerReflowsHardWrappedBulletsAndPreservesSectionHeadings() {
        let wrappedProse = """
        • Unguarded DOM listeners: public/script.js:8-284 calls .addEventListener /
        .style on hamburger, cartBtnMobile, closeModal, .checkout-btn, and navbar
        without null checks.
        3. CSS & Structure Issues
        • Leftover purple color accents: --primary-color was updated to #03adfc
        (public/styles.css:8), but .btn-primary shadows (L230-L236), .floating-
        element (L276), and .update-policy (L342) still hardcode old indigo rgba(79,
        70, 229, ...).
        • Duplicated inline styles & scripts: ~115 lines of identical <style> are
        duplicated in tools/portcleaner.html and tools/dockermac.html.
        4. Content, Branding & SEO Issues
        • Navbar brand KM instead of MK on all 5 subpages
        (public/tools/portcleaner.html:131, public/privacy-policy.html:51).
        """

        let reflowed = AgentRichMarkdownStyler.reflowLines(wrappedProse)
        XCTAssertEqual(reflowed.count, 6)
        XCTAssertEqual(
            reflowed[0],
            "• Unguarded DOM listeners: public/script.js:8-284 calls .addEventListener / .style on hamburger, cartBtnMobile, closeModal, .checkout-btn, and navbar without null checks."
        )
        XCTAssertEqual(reflowed[1], "3. CSS & Structure Issues")
        XCTAssertEqual(
            reflowed[2],
            "• Leftover purple color accents: --primary-color was updated to #03adfc (public/styles.css:8), but .btn-primary shadows (L230-L236), .floating-element (L276), and .update-policy (L342) still hardcode old indigo rgba(79, 70, 229, ...)."
        )
        XCTAssertEqual(
            reflowed[3],
            "• Duplicated inline styles & scripts: ~115 lines of identical <style> are duplicated in tools/portcleaner.html and tools/dockermac.html."
        )
        XCTAssertEqual(reflowed[4], "4. Content, Branding & SEO Issues")
        XCTAssertEqual(
            reflowed[5],
            "• Navbar brand KM instead of MK on all 5 subpages (public/tools/portcleaner.html:131, public/privacy-policy.html:51)."
        )

        let parsed = AgentRichMarkdownStyler.parseLines(wrappedProse)
        XCTAssertEqual(parsed.count, 6)
        XCTAssertEqual(parsed[1], .sectionHeading(number: "3", title: "CSS & Structure Issues"))
        XCTAssertEqual(parsed[4], .sectionHeading(number: "4", title: "Content, Branding & SEO Issues"))
        if case .bullet(let indent, let text) = parsed[2] {
            XCTAssertEqual(indent, 0)
            XCTAssertTrue(text.contains(".floating-element (L276)"))
        } else {
            XCTFail("Expected reflowed bullet at index 2, got \(parsed[2])")
        }
    }

    func testRichMarkdownStylerClassifiesSectionHeadingsVsNumberedItems() {
        XCTAssertEqual(
            AgentRichMarkdownStyler.classifyLine("3. CSS & Structure Issues"),
            .sectionHeading(number: "3", title: "CSS & Structure Issues")
        )
        XCTAssertEqual(
            AgentRichMarkdownStyler.classifyLine("4. Content, Branding & SEO Issues"),
            .sectionHeading(number: "4", title: "Content, Branding & SEO Issues")
        )
        XCTAssertEqual(
            AgentRichMarkdownStyler.classifyLine("1. Clone the repo and run tests."),
            .numbered(indent: 0, number: "1", text: "Clone the repo and run tests.")
        )
        XCTAssertEqual(
            AgentRichMarkdownStyler.classifyLine("2. Verified tests"),
            .numbered(indent: 0, number: "2", text: "Verified tests")
        )
        XCTAssertEqual(
            AgentRichMarkdownStyler.classifyLine("  3. Indented Section Title"),
            .numbered(indent: 1, number: "3", text: "Indented Section Title")
        )
    }

    func testRichMarkdownStylerHighlightsDeveloperTokensAndBulletLeadIns() {
        let sample = "Policy mismatch: --primary-color is #03adfc in public/styles.css:8 while <script> calls addToCartFromDetail() on .btn-primary (L230-L236)."

        for isDark in [true, false] {
            let p3 = P3PhosphorPalette(isDark: isDark)
            let styled = AgentRichMarkdownStyler.styledInlineMarkdown(
                sample,
                isDark: isDark,
                highlightLeadIn: true
            )

            XCTAssertEqual(String(styled.characters), sample)

            func run(containing substring: String) -> AttributedString.Runs.Run? {
                styled.runs.first { run in
                    String(styled[run.range].characters) == substring
                }
            }

            let leadInRun = run(containing: "Policy mismatch:")
            XCTAssertNotNil(leadInRun, "Expected bold lead-in run")
            XCTAssertEqual(leadInRun?.foregroundColor, p3.leadInIvory)

            let filePathRun = run(containing: "public/styles.css:8")
            XCTAssertNotNil(filePathRun, "Expected file path run")
            XCTAssertEqual(filePathRun?.foregroundColor, p3.schematicBlue)
            XCTAssertNotNil(filePathRun?.backgroundColor)

            let lineRangeRun = run(containing: "L230-L236")
            XCTAssertNotNil(lineRangeRun, "Expected line range run")
            XCTAssertEqual(lineRangeRun?.foregroundColor, p3.schematicBlue)
            XCTAssertNotNil(lineRangeRun?.backgroundColor)

            let htmlTagRun = run(containing: "<script>")
            XCTAssertNotNil(htmlTagRun, "Expected HTML tag run")
            XCTAssertEqual(htmlTagRun?.foregroundColor, p3.lavenderKeyword)

            let cssVarRun = run(containing: "--primary-color")
            XCTAssertNotNil(cssVarRun, "Expected CSS custom property run")
            XCTAssertEqual(cssVarRun?.foregroundColor, p3.p31Mint)

            let selectorRun = run(containing: ".btn-primary")
            XCTAssertNotNil(selectorRun, "Expected CSS class selector run")
            XCTAssertEqual(selectorRun?.foregroundColor, p3.p31Mint)

            let functionRun = run(containing: "addToCartFromDetail()")
            XCTAssertNotNil(functionRun, "Expected function call run")
            XCTAssertEqual(functionRun?.foregroundColor, p3.p31Mint)

            let hexColorRun = run(containing: "#03adfc")
            XCTAssertNotNil(hexColorRun, "Expected hex color run")
            XCTAssertEqual(hexColorRun?.foregroundColor, p3.p3Phosphor)

            let distinctColors = Set(styled.runs.compactMap(\.foregroundColor))
            XCTAssertGreaterThanOrEqual(distinctColors.count, 5)
        }
    }

    // MARK: - Concise Transcript Filtering, Tool Absorption & Artifact Capping

    func testIsTUINoiseLineFiltersBannersFootersSpinnersPreamblesAndTelemetry() {
        let noiseLines = [
            // Boxed / bordered TUI banners
            "╭──────────────────────────────────────────╮",
            "│ ✻ Welcome to Claude Code v2.1.0          │",
            "│   cwd: /Users/dev/ambertty               │",
            "╰──────────────────────────────────────────╯",
            "┃ Codex CLI — Ready                        ┃",
            // Shortcut & status footers
            "? for shortcuts",
            "shift+tab to cycle · accept edits on",
            "esc to interrupt",
            "ctrl+c to exit",
            "ctrl+r to search history",
            "ctrl+o to expand",
            "tab to autocomplete",
            "enter to confirm",
            "bypass permissions on",
            "plan mode on",
            "Context left until auto-compact: 18%",
            "press enter to continue",
            "type /help for commands",
            "cwd: /Users/dev/project",
            "model: claude-sonnet-4",
            // Braille spinners & thinking status glyphs
            "⠋ Reading workspace files...",
            "⠙ Running tests...",
            "⠹ Compiling TermApp",
            "✻ Thinking… (12s · esc to interrupt)",
            "✶ Churning… (1m 23s)",
            "✽ Brewing… (450 tokens)",
            "✢ Pondering…",
            "· Working (5s)",
            // Shell login & bare prompt preambles
            "Last login: Thu Dec 17 14:22:01 on ttys003",
            "Restored session: Thu Dec 17 14:20:00 PST 2026",
            "dev@MacBook-Pro term-app %",
            "user@server:~/app$",
            "~ %",
            "bash-3.2$",
            // Cost / token telemetry
            "12.4k tokens · $0.08",
            "Cost: $0.14",
            "Total cost: $1.23",
        ]

        for line in noiseLines {
            XCTAssertTrue(
                AgentTranscriptParser.isTUINoiseLine(line),
                "Expected TUI noise line to be filtered: \(line)"
            )
        }

        let validProseLines = [
            "I updated the parser and verified all tests pass.",
            "Coverage is now 95% across the agent module.",
            "We saved 12k tokens by caching the system prompt.",
            "Here is the summary of changes:",
            "- Added collapsible assistant cards",
            "1. Run swift test",
        ]

        for line in validProseLines {
            XCTAssertFalse(
                AgentTranscriptParser.isTUINoiseLine(line),
                "Expected valid prose line NOT to be filtered: \(line)"
            )
        }
    }

    func testParseStripsTUIChromeAndSpinnersFromTranscript() {
        let transcript = """
        Last login: Thu Dec 17 14:22:01 on ttys003
        dev@MacBook-Pro term-app %
        ╭────────────────────────────────────╮
        │ ✻ Welcome to Claude Code           │
        │   cwd: /Users/dev/term-app         │
        ╰────────────────────────────────────╯
        ❯ Explain the retry logic
        ⠋ Searching codebase...
        ✻ Thinking… (8s · esc to interrupt)
        The client retries transient SSH failures up to 3 times with exponential backoff.
        ```text
        ? for shortcuts
        Last login: example inside code block
        ```
        12.4k tokens · $0.08
        ? for shortcuts · shift+tab to cycle · Context left until auto-compact: 72%
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        XCTAssertEqual(blocks.count, 2)

        guard case .userMessage(_, let userText) = blocks[0] else {
            return XCTFail("Expected userMessage at index 0, got \(blocks[0])")
        }
        XCTAssertEqual(userText, "Explain the retry logic")

        guard case .assistantMessage(_, let assistantText) = blocks[1] else {
            return XCTFail("Expected assistantMessage at index 1, got \(blocks[1])")
        }
        XCTAssertTrue(assistantText.contains("exponential backoff"))
        // Fenced code blocks must NOT be stripped by TUI noise filtering.
        XCTAssertTrue(assistantText.contains("? for shortcuts"))
        XCTAssertTrue(assistantText.contains("Last login: example inside code block"))
        // Outer TUI chrome & footers must be stripped.
        XCTAssertFalse(assistantText.contains("Welcome to Claude Code"))
        XCTAssertFalse(assistantText.contains("12.4k tokens"))
        XCTAssertFalse(assistantText.contains("auto-compact"))
    }

    func testParseAbsorbsIndentedToolOutputAndTestLogsIntoSingleToolPill() {
        let transcript = """
        ❯ Run the unit tests and inspect the diff
        ● Bash(xcodebuild test)
          Test Suite 'TermAppTests' started at 2026-12-17 22:00:00
          Test Case '-[AgentTranscriptParserTests testParse]' passed (0.002 seconds).
        Test Suite 'All tests' passed at 2026-12-17 22:00:02.
        Executed 172 tests, with 0 failures (0 unexpected) in 1.842 seconds
        Build complete!
        diff --git a/App/Foo.swift b/App/Foo.swift
        index 1234567..89abcdef 100644
        --- a/App/Foo.swift
        +++ b/App/Foo.swift
        @@ -1,2 +1,2 @@
        -let oldVal = 1
        +let newVal = 2
        ... +14 lines
        All 172 unit tests passed cleanly.
        """

        let blocks = AgentTranscriptParser.parse(transcript)

        let toolBlocks = blocks.compactMap { block -> (String, [String])? in
            if case .toolActivity(_, let summary, let entries) = block {
                return (summary, entries)
            }
            return nil
        }
        let assistantBlocks = blocks.compactMap { block -> String? in
            if case .assistantMessage(_, let text) = block { return text }
            return nil
        }

        XCTAssertEqual(toolBlocks.count, 1)
        XCTAssertTrue(toolBlocks[0].1.contains(where: { $0.contains("Executed 172 tests") }))
        XCTAssertTrue(toolBlocks[0].1.contains(where: { $0.contains("+let newVal = 2") }))
        XCTAssertTrue(toolBlocks[0].1.contains(where: { $0.contains("... +14 lines") }))

        XCTAssertEqual(assistantBlocks, ["All 172 unit tests passed cleanly."])
    }

    func testParseCoalescesAdjacentToolBurstsAcrossBlankLinesAndNoise() {
        let transcript = """
        ❯ Update parser and test
        ● Read(App/Agents/AgentTranscriptParser.swift)
          Read 240 lines

        ✻ Thinking… (4s)

        ● Edit(App/Agents/AgentTranscriptParser.swift)
        ⎿  Updated 32 lines

        ● Bash(swift test)
          Executed 42 tests, with 0 failures

        - Stripped TUI chrome lines
        - Collapsed tool output into one pill
        """

        let blocks = AgentTranscriptParser.parse(transcript)

        let toolBlocks = blocks.compactMap { block -> (String, [String])? in
            if case .toolActivity(_, let summary, let entries) = block {
                return (summary, entries)
            }
            return nil
        }
        let assistantBlocks = blocks.compactMap { block -> String? in
            if case .assistantMessage(_, let text) = block { return text }
            return nil
        }

        XCTAssertEqual(toolBlocks.count, 1)
        XCTAssertEqual(toolBlocks[0].0, "Edited 1 file · Read 1 file · Ran 1 command")
        XCTAssertEqual(assistantBlocks, [
            "- Stripped TUI chrome lines\n- Collapsed tool output into one pill",
        ])
    }

    func testParseCapsInlineArtifactHintsToThreePerTurn() {
        let transcript = """
        ❯ Refactor all views
        ● Edit(App/Views/View1.swift)
        ● Edit(App/Views/View2.swift)
        ● Edit(App/Views/View3.swift)
        ● Edit(App/Views/View4.swift)
        ● Edit(App/Views/View5.swift)
        ● Edit(App/Views/View6.swift)
        Done refactoring 6 views.
        ❯ Now update two more
        ● Edit(App/Views/View7.swift)
        ● Edit(App/Views/View8.swift)
        Updated the remaining two views.
        """

        let blocks = AgentTranscriptParser.parse(transcript)

        // Split blocks by user messages to verify per-turn cap (<= 3 per turn).
        var hintsPerTurn: [Int] = []
        var currentTurnHints = 0
        for block in blocks {
            switch block {
            case .userMessage:
                if !hintsPerTurn.isEmpty || currentTurnHints > 0 {
                    hintsPerTurn.append(currentTurnHints)
                }
                currentTurnHints = 0
            case .artifactHint:
                currentTurnHints += 1
            default:
                break
            }
        }
        hintsPerTurn.append(currentTurnHints)

        XCTAssertEqual(hintsPerTurn, [3, 2])
    }

    // MARK: - Custom Replicate Icon Asset Mapping

    func testCustomIconsAssetNameMapsKnownAgentSlugs() {
        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "claude"), "AgentIconClaude")
        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "Claude-Code"), "AgentIconClaude")
        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "  claude  "), "AgentIconClaude")

        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "codex"), "AgentIconCodex")
        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "CODEX-CLI"), "AgentIconCodex")

        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "agy"), "AgentIconAntigravity")
        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "antigravity"), "AgentIconAntigravity")
        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "Antigravity-Agent"), "AgentIconAntigravity")

        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "aider"), "AgentIconAider")
        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "Aider-Chat"), "AgentIconAider")

        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "opencode"), "AgentIconOpenCode")
        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "Open-Code"), "AgentIconOpenCode")
        XCTAssertEqual(AgentCustomIcons.assetName(forSlug: "Open Code"), "AgentIconOpenCode")

        XCTAssertNil(AgentCustomIcons.assetName(forSlug: ""))
        XCTAssertNil(AgentCustomIcons.assetName(forSlug: "   "))
        XCTAssertNil(AgentCustomIcons.assetName(forSlug: "zsh"))
        XCTAssertNil(AgentCustomIcons.assetName(forSlug: "shaggy"))
    }

    func testCustomIconsAssetNameFallsBackToNameAndSessionName() {
        // Fallback to display name when slug is empty
        XCTAssertEqual(
            AgentCustomIcons.assetName(forSlug: "", fallbackName: "Claude Code", sessionName: nil),
            "AgentIconClaude"
        )
        XCTAssertEqual(
            AgentCustomIcons.assetName(forSlug: "", fallbackName: "Antigravity", sessionName: nil),
            "AgentIconAntigravity"
        )
        XCTAssertEqual(
            AgentCustomIcons.assetName(forSlug: "", fallbackName: "Aider", sessionName: nil),
            "AgentIconAider"
        )
        XCTAssertEqual(
            AgentCustomIcons.assetName(forSlug: "", fallbackName: "OpenCode", sessionName: nil),
            "AgentIconOpenCode"
        )

        // Fallback to tmux sessionName when both slug and name are generic/empty
        XCTAssertEqual(
            AgentCustomIcons.assetName(forSlug: "", fallbackName: "AI Agent", sessionName: "termapp-ai-claude-myapp"),
            "AgentIconClaude"
        )
        XCTAssertEqual(
            AgentCustomIcons.assetName(forSlug: "", fallbackName: "AI Agent", sessionName: "termapp-ai-codex-api"),
            "AgentIconCodex"
        )
        XCTAssertEqual(
            AgentCustomIcons.assetName(forSlug: "", fallbackName: "AI Agent", sessionName: "termapp-ai-agy-web"),
            "AgentIconAntigravity"
        )
        XCTAssertEqual(
            AgentCustomIcons.assetName(forSlug: "", fallbackName: "AI Agent", sessionName: "termapp-ai-aider-repo"),
            "AgentIconAider"
        )
        XCTAssertEqual(
            AgentCustomIcons.assetName(forSlug: "", fallbackName: "AI Agent", sessionName: "termapp-ai-opencode-repo"),
            "AgentIconOpenCode"
        )
        XCTAssertNil(
            AgentCustomIcons.assetName(forSlug: "", fallbackName: "Shell", sessionName: "dev-shell-1")
        )
    }

    func testCustomIconsArtifactAssetNameMapsArtifactKinds() {
        XCTAssertEqual(AgentCustomIcons.artifactAssetName(for: .file), "ArtifactIconDiff")
        XCTAssertEqual(AgentCustomIcons.artifactAssetName(for: .plan), "ArtifactIconPlan")
        XCTAssertNil(AgentCustomIcons.artifactAssetName(for: .previewURL))
    }

    // MARK: - Slash Command Catalog & Reconciler

    func testSlashCommandCatalogMatchingFiltersByPrefixAndIgnoresNonSlashOrArgs() {
        // Bare slash returns full built-in catalog
        XCTAssertEqual(AgentSlashCommandCatalog.matching(query: "/").count, AgentSlashCommandCatalog.all.count)

        // Prefix filtering
        let compactMatches = AgentSlashCommandCatalog.matching(query: "/comp")
        XCTAssertEqual(compactMatches.map(\.command), ["/compact"])

        let statusMatches = AgentSlashCommandCatalog.matching(query: "/st")
        XCTAssertEqual(statusMatches.map(\.command), ["/status"])

        let clearMatches = AgentSlashCommandCatalog.matching(query: "/cl")
        XCTAssertEqual(clearMatches.map(\.command), ["/clear"])
        XCTAssertEqual(clearMatches.first?.clearsConversation, true)

        // Once a space is typed (arguments), picker dismisses
        XCTAssertTrue(AgentSlashCommandCatalog.matching(query: "/model sonnet").isEmpty)
        XCTAssertTrue(AgentSlashCommandCatalog.matching(query: "/compact ").isEmpty)

        // Non-slash text returns empty
        XCTAssertTrue(AgentSlashCommandCatalog.matching(query: "").isEmpty)
        XCTAssertTrue(AgentSlashCommandCatalog.matching(query: "compact").isEmpty)
        XCTAssertTrue(AgentSlashCommandCatalog.matching(query: "hello /status").isEmpty)
    }

    func testSlashCommandReconcilerPreservesConversationOnStatusRedraw() {
        let previousTranscript = """
        ❯ Fix the login layout and add unit tests
        I updated `LoginView.swift` to fix the vertical spacing and added 3 unit tests covering compact and regular layouts.
        ❯ Can you also verify dark mode contrast?
        Yes! I checked the contrast ratios across dark and light palettes and everything meets WCAG AA.
        """
        let previousBlocks = AgentTranscriptParser.parse(previousTranscript)
        XCTAssertEqual(previousBlocks.count, 4)

        let statusRedraw = """
        Session: termapp-ai-claude-ambertty
        Model: claude-sonnet-4-5
        Context: 42% used (84k / 200k tokens)
        Press Esc to close
        """

        let reconciliation = AgentSlashCommandReconciler.reconcile(
            previousBlocks: previousBlocks,
            previousTranscript: previousTranscript,
            newTranscript: statusRedraw,
            pendingSlashCommand: "/status",
            clearsConversation: false
        )

        XCTAssertTrue(reconciliation.preservedConversation)
        XCTAssertEqual(reconciliation.blocks, previousBlocks)
        XCTAssertEqual(reconciliation.slashCommandResult?.command, "/status")
        XCTAssertEqual(reconciliation.slashCommandResult?.output, statusRedraw)
        XCTAssertEqual(reconciliation.slashCommandResult?.isInteractiveOverlay, true)
    }

    func testSlashCommandReconcilerPreservesConversationOnModelOverlay() {
        let previousTranscript = """
        ❯ Explain the reconnect backoff logic
        The SSH client uses exponential backoff starting at 1s and capping at 30s with jitter.
        """
        let previousBlocks = AgentTranscriptParser.parse(previousTranscript)
        XCTAssertEqual(previousBlocks.count, 2)

        let modelOverlay = """
        Select model:
        ❯ 1. claude-sonnet-4-5 (default)
          2. claude-opus-4-1
          3. claude-haiku-3-5
        ↑/↓ to navigate · Enter to select · Esc to cancel
        """

        let reconciliation = AgentSlashCommandReconciler.reconcile(
            previousBlocks: previousBlocks,
            previousTranscript: previousTranscript,
            newTranscript: modelOverlay,
            pendingSlashCommand: "/model",
            clearsConversation: false
        )

        XCTAssertTrue(reconciliation.preservedConversation)
        XCTAssertEqual(reconciliation.blocks, previousBlocks)
        XCTAssertEqual(reconciliation.slashCommandResult?.command, "/model")
        XCTAssertEqual(reconciliation.slashCommandResult?.isInteractiveOverlay, true)
    }

    func testSlashCommandReconcilerClearsHistoryWhenClearCommandRequested() {
        let previousTranscript = """
        ❯ Draft a release note
        Here is the draft release note for v2.0.
        """
        let previousBlocks = AgentTranscriptParser.parse(previousTranscript)
        XCTAssertEqual(previousBlocks.count, 2)

        let clearedTranscript = "Conversation cleared."

        let reconciliation = AgentSlashCommandReconciler.reconcile(
            previousBlocks: previousBlocks,
            previousTranscript: previousTranscript,
            newTranscript: clearedTranscript,
            pendingSlashCommand: "/clear",
            clearsConversation: true
        )

        XCTAssertFalse(reconciliation.preservedConversation)
        XCTAssertNil(reconciliation.slashCommandResult)
        XCTAssertEqual(reconciliation.blocks, AgentTranscriptParser.parse(clearedTranscript))
    }

    func testSlashCommandReconcilerNormalMessagesBehaveNormally() {
        let previousTranscript = """
        ❯ Hello
        Hi there!
        """
        let previousBlocks = AgentTranscriptParser.parse(previousTranscript)

        let nextTranscript = """
        ❯ Hello
        Hi there!
        ❯ Run swift test
        All tests passed.
        """

        let reconciliation = AgentSlashCommandReconciler.reconcile(
            previousBlocks: previousBlocks,
            previousTranscript: previousTranscript,
            newTranscript: nextTranscript,
            pendingSlashCommand: nil,
            clearsConversation: false
        )

        XCTAssertFalse(reconciliation.preservedConversation)
        XCTAssertNil(reconciliation.slashCommandResult)
        XCTAssertEqual(reconciliation.blocks, AgentTranscriptParser.parse(nextTranscript))
    }

    // MARK: - Live Context Meter Parser

    func testContextMeterParserComputesUsedPercentFromAutoCompactRemaining() {
        let transcript = """
        ❯ Refactor the composer
        I updated the composer view and verified all checks.
        ? for shortcuts · shift+tab to cycle · Context left until auto-compact: 18%
        """

        let usage = AgentContextMeterParser.parse(from: transcript)
        XCTAssertEqual(usage?.percentUsed, 82)
        XCTAssertEqual(usage?.isHighUsage, true)
        XCTAssertEqual(usage?.badgeText, "82% ctx")
    }

    func testContextMeterParserExtractsDirectContextPercentages() {
        let shortBadge = AgentContextMeterParser.parse(from: "status: 42% ctx")
        XCTAssertEqual(shortBadge?.percentUsed, 42)
        XCTAssertEqual(shortBadge?.isHighUsage, false)
        XCTAssertEqual(shortBadge?.badgeText, "42% ctx")

        let verboseUsed = AgentContextMeterParser.parse(from: "Context: 64% used (128k / 200k tokens)")
        XCTAssertEqual(verboseUsed?.percentUsed, 64)
        XCTAssertEqual(verboseUsed?.isHighUsage, false)
        XCTAssertEqual(verboseUsed?.badgeText, "64% ctx")

        let suffixUsed = AgentContextMeterParser.parse(from: "85% context used")
        XCTAssertEqual(suffixUsed?.percentUsed, 85)
        XCTAssertEqual(suffixUsed?.isHighUsage, true)
        XCTAssertEqual(suffixUsed?.badgeText, "85% ctx")
    }

    func testContextMeterParserExtractsStandaloneTokenTelemetry() {
        let transcript = """
        ❯ Run tests
        All tests passed.
        12.4k tokens · $0.08
        """

        let usage = AgentContextMeterParser.parse(from: transcript)
        XCTAssertNil(usage?.percentUsed)
        XCTAssertEqual(usage?.tokensLabel, "12.4k tok")
        XCTAssertEqual(usage?.isHighUsage, false)
        XCTAssertEqual(usage?.badgeText, "12.4k tok")
    }

    func testContextMeterParserReturnsNilForPlainTranscripts() {
        let plain = """
        ❯ Summarize the release
        Coverage is now 95% across the agent module.
        We saved 12k tokens by caching the system prompt.
        All checks are green.
        """

        XCTAssertNil(AgentContextMeterParser.parse(from: plain))
        XCTAssertNil(AgentContextMeterParser.parse(from: ""))
    }

    // MARK: - Composer Media Upload Helpers

    func testComposerMediaRemotePathGenerationAndSanitization() {
        let path = AgentComposerMedia.makeRemotePath(
            timestamp: 1_765_999_200,
            suffix: "Ab12!@#",
            fileExtension: ".PNG"
        )
        XCTAssertEqual(path, "/tmp/ambertty-attach-1765999200-Ab12.png")

        let noSuffix = AgentComposerMedia.makeRemotePath(
            timestamp: 1_765_999_200,
            suffix: "",
            fileExtension: "jpg"
        )
        XCTAssertEqual(noSuffix, "/tmp/ambertty-attach-1765999200.jpg")
    }

    func testComposerMediaShellQuotingAndUploadCommands() {
        XCTAssertEqual(
            AgentComposerMedia.shellQuote("/tmp/it's a file.png"),
            "'/tmp/it'\\''s a file.png'"
        )

        let singleCmd = AgentComposerMedia.uploadCommand(
            base64Payload: "iVBORw0KGgo=",
            remotePath: "/tmp/ambertty-attach-123.png"
        )
        XCTAssertTrue(singleCmd.contains("umask 077"))
        XCTAssertTrue(singleCmd.contains("'iVBORw0KGgo='"))
        XCTAssertTrue(singleCmd.contains("base64 -d"))
        XCTAssertTrue(singleCmd.contains("base64 -D"))
        XCTAssertTrue(singleCmd.contains("'/tmp/ambertty-attach-123.png'"))

        let largePayload = String(repeating: "A", count: 3000)
        let chunked = AgentComposerMedia.uploadCommands(
            base64Payload: largePayload,
            remotePath: "/tmp/ambertty-attach-999.png",
            chunkSize: 1024
        )
        XCTAssertEqual(chunked.count, 4) // 3 write chunks + 1 decode/cleanup command
        XCTAssertTrue(chunked[0].contains("> '/tmp/ambertty-attach-999.png.b64'"))
        XCTAssertTrue(chunked[1].contains(">> '/tmp/ambertty-attach-999.png.b64'"))
        XCTAssertTrue(chunked[2].contains(">> '/tmp/ambertty-attach-999.png.b64'"))
        XCTAssertTrue(chunked[3].contains("rm -f '/tmp/ambertty-attach-999.png.b64'"))
    }

    func testComposerMediaAppendRemotePathSpacing() {
        XCTAssertEqual(
            AgentComposerMedia.appendRemotePath("/tmp/ambertty-attach-1.png", to: ""),
            "/tmp/ambertty-attach-1.png "
        )
        XCTAssertEqual(
            AgentComposerMedia.appendRemotePath("/tmp/ambertty-attach-1.png", to: "Check this bug"),
            "Check this bug /tmp/ambertty-attach-1.png "
        )
        XCTAssertEqual(
            AgentComposerMedia.appendRemotePath("/tmp/ambertty-attach-1.png", to: "Check this bug "),
            "Check this bug /tmp/ambertty-attach-1.png "
        )
    }

    func testVoiceDictationMergeTranscriptPreservesExistingPrefix() {
        XCTAssertEqual(
            AgentVoiceDictationController.mergeTranscript(existingPrefix: "", spokenText: "fix the build"),
            "fix the build"
        )
        XCTAssertEqual(
            AgentVoiceDictationController.mergeTranscript(existingPrefix: "/tmp/ambertty-attach-1.png ", spokenText: "inspect this screenshot"),
            "/tmp/ambertty-attach-1.png inspect this screenshot"
        )
        XCTAssertEqual(
            AgentVoiceDictationController.mergeTranscript(existingPrefix: "Please", spokenText: "run unit tests"),
            "Please run unit tests"
        )
    }

    // MARK: - Collapsible Thinking Blocks & Displayable Command Feed

    func testParseExtractsThinkingColonAndReasoningBlocksWithCleanSummaries() {
        let transcript = """
        ❯ Diagnose the crash
        Thinking:
        First I should inspect the parser state.
        Then verify the view wiring in AgentRemoteControlView.

        I found the issue in the parser loop.
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        XCTAssertEqual(blocks.count, 3)

        guard case .userMessage(_, let userText) = blocks[0] else {
            return XCTFail("Expected userMessage at index 0, got \(blocks[0])")
        }
        XCTAssertEqual(userText, "Diagnose the crash")

        guard case .thinking(_, let summary, let thinkingText) = blocks[1] else {
            return XCTFail("Expected thinking block at index 1, got \(blocks[1])")
        }
        XCTAssertEqual(summary, "Thinking · 2 lines")
        XCTAssertEqual(
            thinkingText,
            "First I should inspect the parser state.\nThen verify the view wiring in AgentRemoteControlView."
        )

        guard case .assistantMessage(_, let assistantText) = blocks[2] else {
            return XCTFail("Expected assistantMessage at index 2, got \(blocks[2])")
        }
        XCTAssertEqual(assistantText, "I found the issue in the parser loop.")
    }

    func testParseExtractsThoughtForDurationAndReasoningGlyphBlocks() {
        let transcript = """
        ❯ Fix the navigation bar
        ▾ Thought for 4s
          Inspecting NavigationSplitView bindings.
          Checking compact vs regular size classes.
        ● Read(App/RootView.swift)
        ∴ Checking if any tests assert the old title
        Updated the navigation bar layout.
        """

        let blocks = AgentTranscriptParser.parse(transcript)

        let thinkingBlocks = blocks.compactMap { block -> (summary: String, text: String)? in
            if case .thinking(_, let summary, let text) = block {
                return (summary, text)
            }
            return nil
        }
        let assistantBlocks = blocks.compactMap { block -> String? in
            if case .assistantMessage(_, let text) = block { return text }
            return nil
        }

        XCTAssertEqual(thinkingBlocks.count, 2)
        XCTAssertEqual(thinkingBlocks[0].summary, "Thought for 4s")
        XCTAssertEqual(
            thinkingBlocks[0].text,
            "Inspecting NavigationSplitView bindings.\nChecking compact vs regular size classes."
        )
        XCTAssertEqual(thinkingBlocks[1].summary, "Thinking")
        XCTAssertEqual(thinkingBlocks[1].text, "Checking if any tests assert the old title")
        XCTAssertEqual(assistantBlocks, ["Updated the navigation bar layout."])
    }

    func testParseExtractsXMLThinkingTagsAndPreservesSpinnerNoiseStripping() {
        let transcript = """
        ❯ Refactor the cache
        ⠋ Thinking…
        <thinking>
        Need to preserve thread safety.
        Should avoid holding the lock across awaits.
        </thinking>
        Refactored the cache safely.
        <thinking>Double-checked edge case.</thinking>
        All done.
        """

        let blocks = AgentTranscriptParser.parse(transcript)

        let thinkingBlocks = blocks.compactMap { block -> (summary: String, text: String)? in
            if case .thinking(_, let summary, let text) = block {
                return (summary, text)
            }
            return nil
        }
        let assistantBlocks = blocks.compactMap { block -> String? in
            if case .assistantMessage(_, let text) = block { return text }
            return nil
        }

        XCTAssertEqual(thinkingBlocks.count, 2)
        XCTAssertEqual(thinkingBlocks[0].summary, "Thinking · 2 lines")
        XCTAssertEqual(
            thinkingBlocks[0].text,
            "Need to preserve thread safety.\nShould avoid holding the lock across awaits."
        )
        XCTAssertEqual(thinkingBlocks[1].summary, "Thinking")
        XCTAssertEqual(thinkingBlocks[1].text, "Double-checked edge case.")
        XCTAssertEqual(assistantBlocks, ["Refactored the cache safely.", "All done."])
    }

    func testDisplayableCommandsExtractsTopLevelCommandsAndOmitsNoise() {
        let entries = [
            "● Bash(xcodebuild test)",
            "  Test Suite 'TermAppTests' started at 2026-12-18",
            "Test Case '-[AgentTranscriptParserTests testParse]' passed (0.002s)",
            "● Edit(App/RootView.swift)",
            "⎿  Updated 12 lines",
            "@@ -10,2 +10,4 @@",
            "-let old = 1",
            "+let new = 2",
            "● Read(Foo.swift)",
            "$ git status",
            "Running tests...",
        ]

        let commands = AgentTranscriptParser.displayableCommands(from: entries)
        XCTAssertEqual(commands, [
            "$ xcodebuild test",
            "Edit App/RootView.swift",
            "Read Foo.swift",
            "$ git status",
            "Running tests...",
        ])

        // Fallback when no explicit tool/command prefixes match.
        let genericFallback = AgentTranscriptParser.displayableCommands(from: [
            "✓ Connected to host",
            "⎿  ignored continuation",
            "  indented detail",
            "⏺ Syncing workspace",
        ])
        XCTAssertEqual(genericFallback, [
            "Connected to host",
            "Syncing workspace",
        ])
    }

    // MARK: - Unfenced Code Block Detection & Status Line Guard

    func testSplitMarkdownSegmentsExtractsUnfencedJavaScriptSnippetAndHighlightsIt() {
        let text = """
        Here is the Cloudflare Worker handler:

        export default {
          async fetch(request, env) {
            const url = new URL(request.url);
            if (url.pathname === "/api/contact" && request.method === "POST") {
              return handleContact(request, env);
            }
            return env.ASSETS.fetch(request);
          },
        };

        async function handleContact(request, env) {
          const payload = {
            from: { email: fromEmail },
            reply_to: { email },
            subject,
          };

          if (!res.ok) {
            return Response.json(
              {
                error: "Direct form email delivery is temporarily unavailable.",
                fallbackEmail: toEmail,
              },
              { status: 503 }
            );
          }
        }

        Let me know if you'd like to deploy this next.
        """

        let segments = AgentTranscriptParser.splitMarkdownSegments(text)
        XCTAssertEqual(segments.count, 3)
        XCTAssertEqual(segments[0], .prose("Here is the Cloudflare Worker handler:"))

        guard case .codeBlock(let language, let code) = segments[1] else {
            return XCTFail("Expected .codeBlock at index 1, got \(segments[1])")
        }
        XCTAssertEqual(language, "javascript")
        XCTAssertTrue(code.contains("  async fetch(request, env) {"))
        XCTAssertTrue(code.contains("    const url = new URL(request.url);"))
        XCTAssertTrue(code.contains(#"error: "Direct form email delivery is temporarily unavailable.","#))
        XCTAssertTrue(code.contains("fallbackEmail: toEmail,"))

        // Verify syntax highlighting produces multiple distinct P3 colors.
        let highlighted = AgentCodeSyntaxHighlighter.highlight(code, language: language, isDark: true)
        let distinctColors = Set(highlighted.runs.compactMap(\.foregroundColor))
        XCTAssertGreaterThanOrEqual(distinctColors.count, 3)

        XCTAssertEqual(segments[2], .prose("Let me know if you'd like to deploy this next."))
    }

    func testSplitMarkdownSegmentsDoesNotMisclassifyEnglishProseAsCodeBlock() {
        let prose = """
        Summary of findings:
        - Policy mismatch: the contact form points to the legacy endpoint.
        - Error handling: surface a clear message when delivery fails.

        if you'd like to verify locally,
        return to the app and tap Refresh.
        let me know once you have tested it.
        """

        let segments = AgentTranscriptParser.splitMarkdownSegments(prose)
        XCTAssertEqual(segments.count, 1)
        guard case .prose = segments[0] else {
            return XCTFail("Expected normal English prose to stay .prose, got \(segments)")
        }
    }

    func testInferCodeLanguageDetectsJavaScriptTypeScriptSwiftPythonJSONAndFallback() {
        XCTAssertEqual(
            AgentTranscriptParser.inferCodeLanguage(from: [
                "export default {",
                "  async fetch(request, env) {",
                "    const url = new URL(request.url);",
                "  }",
                "};",
            ]),
            "javascript"
        )

        XCTAssertEqual(
            AgentTranscriptParser.inferCodeLanguage(from: [
                "interface ContactPayload {",
                "  email: string;",
                "}",
            ]),
            "typescript"
        )

        XCTAssertEqual(
            AgentTranscriptParser.inferCodeLanguage(from: [
                "struct AgentRow: View {",
                "    var body: some View {",
                "        Text(\"Hi\")",
                "    }",
                "}",
            ]),
            "swift"
        )

        XCTAssertEqual(
            AgentTranscriptParser.inferCodeLanguage(from: [
                "def normalize(value):",
                "    return value.strip()",
            ]),
            "python"
        )

        XCTAssertEqual(
            AgentTranscriptParser.inferCodeLanguage(from: [
                "{",
                #"  "error": "Unavailable","#,
                #"  "status": 503"#,
                "}",
            ]),
            "json"
        )

        XCTAssertEqual(
            AgentTranscriptParser.inferCodeLanguage(from: [
                "{",
                "  status: 503,",
                "}",
            ]),
            "code"
        )
    }

    func testRichMarkdownStylerDoesNotClassifyJSJSONErrorPropertyAsStatusError() {
        let jsErrorProp = #"error: "Direct form email delivery is temporarily unavailable.","#
        let kind = AgentRichMarkdownStyler.classifyLine(jsErrorProp)
        XCTAssertNotEqual(kind, .statusError(jsErrorProp))
        XCTAssertEqual(kind, .paragraph(jsErrorProp))

        let jsonWarningProp = #"warning: "Deprecated endpoint","#
        XCTAssertEqual(AgentRichMarkdownStyler.classifyLine(jsonWarningProp), .paragraph(jsonWarningProp))

        // Genuine CLI error/warning lines must still classify as statusError / statusWarning.
        XCTAssertEqual(
            AgentRichMarkdownStyler.classifyLine("Error: build failed with exit code 1"),
            .statusError("Error: build failed with exit code 1")
        )
        XCTAssertEqual(
            AgentRichMarkdownStyler.classifyLine("Warning: unused variable 'x'"),
            .statusWarning("Warning: unused variable 'x'")
        )
    }

    // MARK: - Multi-Select Question Parsing & Reply Formatting

    func testParseInteractiveQuestionDetectsConversationalMultiSelectPrompt() throws {
        let transcript = """
        Which areas should we clean? (select all that apply)
        1. DerivedData
        2. Docker images
        3. Old simulators
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertTrue(question.allowsMultipleSelection)
        XCTAssertFalse(question.usesCheckboxTUI)
        XCTAssertTrue(question.isNumbered)
        XCTAssertEqual(question.prompt, "Which areas should we clean? (select all that apply)")
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "DerivedData", isSelected: false),
            AgentChoiceOption(number: 2, label: "Docker images", isSelected: false),
            AgentChoiceOption(number: 3, label: "Old simulators", isSelected: false),
        ])
    }

    func testParseInteractiveQuestionDetectsCheckboxTUIMultiSelectPrompt() throws {
        let transcript = """
        Select features to enable:
        ❯ [x] 1. Auth
          [ ] 2. Billing
          [x] 3. Analytics
        space to toggle · enter to confirm
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertTrue(question.allowsMultipleSelection)
        XCTAssertTrue(question.usesCheckboxTUI)
        XCTAssertTrue(question.isNumbered)
        XCTAssertEqual(question.prompt, "Select features to enable:")
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "Auth", isSelected: true),
            AgentChoiceOption(number: 2, label: "Billing", isSelected: false),
            AgentChoiceOption(number: 3, label: "Analytics", isSelected: true),
        ])
    }

    func testParseInteractiveQuestionDetectsUnnumberedCheckboxTUIPrompt() throws {
        let transcript = """
        Choose plugins to install:
        ❯ ☑ Lint
          ☐ Format
          ◉ Metrics
        space to select · enter to confirm
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertTrue(question.allowsMultipleSelection)
        XCTAssertTrue(question.usesCheckboxTUI)
        XCTAssertFalse(question.isNumbered)
        XCTAssertEqual(question.prompt, "Choose plugins to install:")
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "Lint", isSelected: true),
            AgentChoiceOption(number: 2, label: "Format", isSelected: false),
            AgentChoiceOption(number: 3, label: "Metrics", isSelected: true),
        ])
    }

    func testParseInteractiveQuestionSingleSelectRemainsAllowsMultipleSelectionFalse() throws {
        let transcript = """
        Which database driver should we configure?
        1. PostgreSQL
        2. SQLite
        """

        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        XCTAssertFalse(question.allowsMultipleSelection)
        XCTAssertFalse(question.usesCheckboxTUI)
        XCTAssertEqual(question.options, [
            AgentChoiceOption(number: 1, label: "PostgreSQL", isSelected: false),
            AgentChoiceOption(number: 2, label: "SQLite", isSelected: false),
        ])
    }

    func testFormatMultiSelectReplyFormatsOptionsAndCustomText() {
        let opt1 = AgentChoiceOption(number: 1, label: "DerivedData", isSelected: true)
        let opt2 = AgentChoiceOption(number: 2, label: "Docker images", isSelected: true)
        let emptyLabelOpt = AgentChoiceOption(number: 3, label: "", isSelected: true)

        XCTAssertEqual(
            AgentTranscriptParser.formatMultiSelectReply(options: [opt1], customText: ""),
            "1. DerivedData"
        )
        XCTAssertEqual(
            AgentTranscriptParser.formatMultiSelectReply(options: [emptyLabelOpt], customText: ""),
            "3"
        )
        XCTAssertEqual(
            AgentTranscriptParser.formatMultiSelectReply(options: [opt1, opt2], customText: ""),
            "1. DerivedData, 2. Docker images"
        )
        XCTAssertEqual(
            AgentTranscriptParser.formatMultiSelectReply(options: [opt1, opt2], customText: "  also prune brew cache  "),
            "1. DerivedData, 2. Docker images; also prune brew cache"
        )
        XCTAssertEqual(
            AgentTranscriptParser.formatMultiSelectReply(options: [], customText: "  just clean logs  "),
            "just clean logs"
        )
    }

    // MARK: - Antigravity Thinking Collapse, Live TUI Chrome Filtering & Assistant Dedup

    func testParseCollapsesAntigravityThinkingAndStripsLiveTUIChrome() {
        let transcript = """
        ▾ Thought for 9s, 446 tokens
        Multi-select option parsing failed due to embedded commas within the descriptive label text.

        $ brew cleanup && brew autoremove
        $ npm cache clean --force

        ⣿ Running command... 7s  └ Tip: Press ctrl+g to open an external editor for long prompts.
        esc to cancel                                              auto · Gemini Neon ·
        medium
        """

        let blocks = AgentTranscriptParser.parse(transcript)

        let thinkingBlocks = blocks.compactMap { block -> (summary: String, text: String)? in
            if case .thinking(_, let summary, let text) = block {
                return (summary, text)
            }
            return nil
        }
        let toolBlocks = blocks.compactMap { block -> (summary: String, entries: [String])? in
            if case .toolActivity(_, let summary, let entries) = block {
                return (summary, entries)
            }
            return nil
        }
        let assistantBlocks = blocks.compactMap { block -> String? in
            if case .assistantMessage(_, let text) = block { return text }
            return nil
        }

        XCTAssertEqual(thinkingBlocks.count, 1)
        XCTAssertEqual(thinkingBlocks[0].summary, "Thought for 9s")
        XCTAssertEqual(
            thinkingBlocks[0].text,
            "Multi-select option parsing failed due to embedded commas within the descriptive label text."
        )

        XCTAssertEqual(toolBlocks.count, 1)
        XCTAssertEqual(toolBlocks[0].entries, [
            "$ brew cleanup && brew autoremove",
            "$ npm cache clean --force",
        ])

        XCTAssertTrue(
            assistantBlocks.isEmpty,
            "Expected zero fake assistantMessage blocks from thinking or live TUI chrome, got: \(assistantBlocks)"
        )
    }

    func testParseHandlesDisclosureTriangleThinkingVariantsAndTUIChromeLines() {
        let transcript = """
        ❯ Clean up the build cache
        ▼ Thought for 12s · 402 tokens
        Checking Homebrew and npm cache locations first.

        All caches are clean now.
        ctrl+c to cancel
        ctrl+c to interrupt
        ⎿ Tip: Press ctrl+g to open an external editor for long prompts.
        Running command... 4s
        """

        let blocks = AgentTranscriptParser.parse(transcript)

        let thinkingBlocks = blocks.compactMap { block -> (summary: String, text: String)? in
            if case .thinking(_, let summary, let text) = block {
                return (summary, text)
            }
            return nil
        }
        let assistantBlocks = blocks.compactMap { block -> String? in
            if case .assistantMessage(_, let text) = block { return text }
            return nil
        }

        XCTAssertEqual(thinkingBlocks.count, 1)
        XCTAssertEqual(thinkingBlocks[0].summary, "Thought for 12s")
        XCTAssertEqual(thinkingBlocks[0].text, "Checking Homebrew and npm cache locations first.")
        XCTAssertEqual(assistantBlocks, ["All caches are clean now."])

        XCTAssertTrue(AgentTranscriptParser.isTUINoiseLine("⣿ Running command... 7s"))
        XCTAssertTrue(AgentTranscriptParser.isTUINoiseLine("└ Tip: Press ctrl+g to open an external editor for long prompts."))
        XCTAssertTrue(AgentTranscriptParser.isTUINoiseLine("esc to cancel"))
        XCTAssertTrue(AgentTranscriptParser.isTUINoiseLine("esc to cancel                                              auto · Gemini Neon ·"))
        XCTAssertFalse(AgentTranscriptParser.isTUINoiseLine("✻ Thought for 9s, 446 tokens"))
    }

    func testParseDoesNotSwallowAssistantReplyAfterCollapsedOrBareThoughtHeaders() {
        // 1. Collapsed disclosure triangle (`▸`) followed immediately by an unindented reply.
        let collapsedTriangleBlocks = AgentTranscriptParser.parse("""
        ▸ Thought for 4s
        I don't need any more data — everything is ready.
        """)
        XCTAssertEqual(collapsedTriangleBlocks.count, 2)
        guard case .thinking(_, let s1, let t1) = collapsedTriangleBlocks[0],
              case .assistantMessage(_, let a1) = collapsedTriangleBlocks[1] else {
            return XCTFail("Expected .thinking + .assistantMessage, got \(collapsedTriangleBlocks)")
        }
        XCTAssertEqual(s1, "Thought for 4s")
        XCTAssertEqual(t1, "Thought for 4s")
        XCTAssertEqual(a1, "I don't need any more data — everything is ready.")

        // 2. Bare `Thought for <duration>` followed immediately by an unindented reply.
        let bareThoughtBlocks = AgentTranscriptParser.parse("""
        Thought for 4s
        No additional data is needed.
        """)
        XCTAssertEqual(bareThoughtBlocks.count, 2)
        guard case .thinking(_, let s2, let t2) = bareThoughtBlocks[0],
              case .assistantMessage(_, let a2) = bareThoughtBlocks[1] else {
            return XCTFail("Expected .thinking + .assistantMessage, got \(bareThoughtBlocks)")
        }
        XCTAssertEqual(s2, "Thought for 4s")
        XCTAssertEqual(t2, "Thought for 4s")
        XCTAssertEqual(a2, "No additional data is needed.")

        // 3. Decorative glyph (`✻`) followed immediately by an unindented reply.
        let decorativeGlyphBlocks = AgentTranscriptParser.parse("""
        ✻ Thought for 6s
        Here is what I found.
        """)
        XCTAssertEqual(decorativeGlyphBlocks.count, 2)
        guard case .thinking(_, let s3, let t3) = decorativeGlyphBlocks[0],
              case .assistantMessage(_, let a3) = decorativeGlyphBlocks[1] else {
            return XCTFail("Expected .thinking + .assistantMessage, got \(decorativeGlyphBlocks)")
        }
        XCTAssertEqual(s3, "Thought for 6s")
        XCTAssertEqual(t3, "Thought for 6s")
        XCTAssertEqual(a3, "Here is what I found.")

        // 4. Expanded disclosure triangle (`▾`) absorbs unindented reasoning until blank line,
        // then renders the visible reply after the blank line as `.assistantMessage`.
        let expandedTriangleBlocks = AgentTranscriptParser.parse("""
        ▾ Thought for 9s, 446 tokens
        Internal reasoning line.

        Visible reply after blank line.
        """)
        XCTAssertEqual(expandedTriangleBlocks.count, 2)
        guard case .thinking(_, let s4, let t4) = expandedTriangleBlocks[0],
              case .assistantMessage(_, let a4) = expandedTriangleBlocks[1] else {
            return XCTFail("Expected .thinking + .assistantMessage, got \(expandedTriangleBlocks)")
        }
        XCTAssertEqual(s4, "Thought for 9s")
        XCTAssertEqual(t4, "Internal reasoning line.")
        XCTAssertEqual(a4, "Visible reply after blank line.")

        // 5. Collapsed `▸ Thought for 4s` followed by a 2-space-indented `agy` reply
        // (including blank lines) flushes immediately and renders the full reply as `.assistantMessage`.
        let indentedAgyReplyBlocks = AgentTranscriptParser.parse("""
        ▸ Thought for 4s
          • Recorded data (data/): ~747 MB across 12 files

          Want me to run cargo test to verify everything?
        """)
        XCTAssertEqual(indentedAgyReplyBlocks.count, 2)
        guard case .thinking(_, let s5, let t5) = indentedAgyReplyBlocks[0],
              case .assistantMessage(_, let a5) = indentedAgyReplyBlocks[1] else {
            return XCTFail("Expected .thinking + .assistantMessage, got \(indentedAgyReplyBlocks)")
        }
        XCTAssertEqual(s5, "Thought for 4s")
        XCTAssertEqual(t5, "Thought for 4s")
        XCTAssertEqual(
            a5,
            "  • Recorded data (data/): ~747 MB across 12 files\n\n  Want me to run cargo test to verify everything?"
        )

        // 6. Bare `Thought for 5s` followed by a 2-space-indented reply also flushes immediately.
        let bareIndentedReplyBlocks = AgentTranscriptParser.parse("""
        Thought for 5s
          Indented assistant reply.
        """)
        XCTAssertEqual(bareIndentedReplyBlocks.count, 2)
        guard case .thinking(_, let s6, let t6) = bareIndentedReplyBlocks[0],
              case .assistantMessage(_, let a6) = bareIndentedReplyBlocks[1] else {
            return XCTFail("Expected .thinking + .assistantMessage, got \(bareIndentedReplyBlocks)")
        }
        XCTAssertEqual(s6, "Thought for 5s")
        XCTAssertEqual(t6, "Thought for 5s")
        XCTAssertEqual(a6, "  Indented assistant reply.")

        // 7. Expanded `▾ Thought for 9s, 446 tokens` absorbs indented reasoning before a blank line,
        // then flushes on the blank line even when the visible reply below is 2-space-indented.
        let expandedIndentedReplyBlocks = AgentTranscriptParser.parse("""
        ▾ Thought for 9s, 446 tokens
          Internal reasoning

          Visible indented reply.
        """)
        XCTAssertEqual(expandedIndentedReplyBlocks.count, 2)
        guard case .thinking(_, let s7, let t7) = expandedIndentedReplyBlocks[0],
              case .assistantMessage(_, let a7) = expandedIndentedReplyBlocks[1] else {
            return XCTFail("Expected .thinking + .assistantMessage, got \(expandedIndentedReplyBlocks)")
        }
        XCTAssertEqual(s7, "Thought for 9s")
        XCTAssertEqual(t7, "Internal reasoning")
        XCTAssertEqual(a7, "  Visible indented reply.")
    }

    func testDeduplicateAdjacentAssistantBlocksRemovesIdenticalAndPrefixRedraws() {
        let blocks: [AgentChatBlock] = [
            .userMessage(id: "u1", text: "Status?"),
            .assistantMessage(id: "a1", text: "Cleaning Homebrew   and npm caches."),
            .assistantMessage(id: "a2", text: "Cleaning Homebrew and\nnpm caches."),
            .assistantMessage(id: "a3", text: "Cleaning Homebrew and npm caches. Freed 2.4 GB total."),
            .toolActivity(id: "t1", summary: "Ran 1 command", entries: ["$ df -h"]),
            .assistantMessage(id: "a4", text: "Disk usage looks healthy now."),
            .assistantMessage(id: "a5", text: "Let me know if you want anything else cleaned."),
        ]

        let deduped = AgentTranscriptParser.deduplicateAdjacentAssistantBlocks(blocks)
        let assistantTexts = deduped.compactMap { block -> String? in
            if case .assistantMessage(_, let text) = block { return text }
            return nil
        }

        XCTAssertEqual(assistantTexts, [
            "Cleaning Homebrew and npm caches. Freed 2.4 GB total.",
            "Disk usage looks healthy now.",
            "Let me know if you want anything else cleaned.",
        ])
    }

    func testShouldShowAssistantHeaderOnlyOncePerTurn() {
        let blocks: [AgentChatBlock] = [
            .userMessage(id: "u1", text: "Run cleanup"),
            .assistantMessage(id: "a1", text: "Starting cleanup."),
            .toolActivity(id: "t1", summary: "Ran 1 command", entries: ["$ brew cleanup"]),
            .assistantMessage(id: "a2", text: "Cleanup complete."),
            .assistantMessage(id: "a3", text: "Freed 1.2 GB."),
            .userMessage(id: "u2", text: "Thanks"),
            .thinking(id: "th1", summary: "Thought for 2s", text: "Wrapping up."),
            .assistantMessage(id: "a4", text: "You're welcome!"),
        ]

        XCTAssertTrue(AgentRemoteControlView.shouldShowAssistantHeader(at: 1, in: blocks))
        XCTAssertFalse(AgentRemoteControlView.shouldShowAssistantHeader(at: 3, in: blocks))
        XCTAssertFalse(AgentRemoteControlView.shouldShowAssistantHeader(at: 4, in: blocks))
        XCTAssertFalse(AgentRemoteControlView.shouldShowAssistantHeader(at: 7, in: blocks))
    }

    // MARK: - Markdown Tables & Rich Prose Rendering

    func testSplitMarkdownSegmentsExtractsTerminalWrappedLanguageVerdictTable() {
        let transcript = """
        ❯ Compare languages for this trading bot
        Here is the breakdown:

        Language | Verdict for This Bot
        ─────────┼─────────────────────────────────────────────────────
        Rust     | Best overall. Low latency, native async
                 | WebSockets (tokio), strong EIP-
                 | 712 signing crates (alloy/ethers-rs).
        Go       | Great concurrency & simple deployment,
                 | slightly higher GC tail latency.
        Python   | Fastest to prototype with web3.py,
                 | slower execution for hot paths.

        Let me know which stack you prefer.
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        let assistantTexts = blocks.compactMap { block -> String? in
            if case .assistantMessage(_, let text) = block { return text }
            return nil
        }
        XCTAssertEqual(assistantTexts.count, 1)

        let segments = AgentTranscriptParser.splitMarkdownSegments(assistantTexts[0])
        XCTAssertEqual(segments, [
            .prose("Here is the breakdown:"),
            .table(
                headers: ["Language", "Verdict for This Bot"],
                rows: [
                    [
                        "Rust",
                        "Best overall. Low latency, native async WebSockets (tokio), strong EIP-712 signing crates (alloy/ethers-rs).",
                    ],
                    [
                        "Go",
                        "Great concurrency & simple deployment, slightly higher GC tail latency.",
                    ],
                    [
                        "Python",
                        "Fastest to prototype with web3.py, slower execution for hot paths.",
                    ],
                ]
            ),
            .prose("Let me know which stack you prefer."),
        ])
    }

    func testSplitMarkdownSegmentsExtractsStandardGFMMarkdownTable() {
        let markdown = """
        ## Connectivity Matrix

        | Feature | Status | Type |
        | --- | :---: | ---: |
        | SSH | Ready | `tcp | unix` |
        | SFTP | Ready | Streaming |
        """

        let segments = AgentTranscriptParser.splitMarkdownSegments(markdown)
        XCTAssertEqual(segments, [
            .prose("## Connectivity Matrix"),
            .table(
                headers: ["Feature", "Status", "Type"],
                rows: [
                    ["SSH", "Ready", "`tcp | unix`"],
                    ["SFTP", "Ready", "Streaming"],
                ]
            ),
        ])
    }

    func testSplitMarkdownSegmentsDoesNotMisclassifyShellPipeCommandsAsTable() {
        let singleShellPipe = "Run this command to filter logs:\ncat foo.txt | grep bar"
        let singleSegments = AgentTranscriptParser.splitMarkdownSegments(singleShellPipe)
        XCTAssertEqual(singleSegments, [.prose(singleShellPipe)])

        let shellCommandsWithPrompt = """
        $ cat foo.txt | grep bar
        $ ls -la | wc -l
        """
        let promptSegments = AgentTranscriptParser.splitMarkdownSegments(shellCommandsWithPrompt)
        XCTAssertFalse(promptSegments.contains {
            if case .table = $0 { return true }
            return false
        })

        let logicalOrProse = """
        Check whether a || b is true.
        Also check whether c || d is true.
        """
        let orSegments = AgentTranscriptParser.splitMarkdownSegments(logicalOrProse)
        XCTAssertEqual(orSegments, [.prose(logicalOrProse)])
    }

    func testRichMarkdownStylerClassifiesAndPreservesHeadingsBlockquotesRulesAndTaskItems() {
        let prose = """
        # Top Heading
        ## Section Heading
        ### Subsection
        #### Detail Heading
        > Important note about `EIP-712` signing.
        ---
        - [x] Parse Markdown tables
        - [ ] Ship release build
        Language | Verdict
        Rust | Fast
        """

        let parsed = AgentRichMarkdownStyler.parseLines(prose)
        XCTAssertEqual(parsed, [
            .heading(level: 1, text: "Top Heading"),
            .heading(level: 2, text: "Section Heading"),
            .heading(level: 3, text: "Subsection"),
            .heading(level: 4, text: "Detail Heading"),
            .blockquote("Important note about `EIP-712` signing."),
            .horizontalRule,
            .taskItem(indent: 0, isChecked: true, text: "Parse Markdown tables"),
            .taskItem(indent: 0, isChecked: false, text: "Ship release build"),
            .paragraph("Language | Verdict"),
            .paragraph("Rust | Fast"),
        ])
    }

    // MARK: - Live Activity Label Extraction

    func testExtractLiveActivityLabelFromRunningCommandThinkingAndChurningLines() {
        let runningTranscript = """
        ○ Bash(./target/debug/market-worker)
        ⣿ Running command... 7s  └ Tip: Press ctrl+g to open an external editor for long prompts.
        >
        auto · Gemini Neon · medium
        """
        XCTAssertEqual(
            AgentTranscriptParser.extractLiveActivityLabel(from: runningTranscript),
            "Running command… 7s"
        )

        let thinkingTranscript = """
        ❯ Refactor the parser
        ⠋ Thinking... 4s
        >
        """
        XCTAssertEqual(
            AgentTranscriptParser.extractLiveActivityLabel(from: thinkingTranscript),
            "Thinking… 4s"
        )

        let churningTranscript = """
        ● Read(App/Agents/AgentRemoteControlView.swift)
        ✻ Churning… (12s · esc to interrupt)
        ❯
        """
        XCTAssertEqual(
            AgentTranscriptParser.extractLiveActivityLabel(from: churningTranscript),
            "Churning… (12s)"
        )

        let snapshot = CachedTranscriptSnapshot.build(transcript: runningTranscript)
        XCTAssertEqual(snapshot.liveActivityLabel, "Running command… 7s")
    }

    func testExtractLiveActivityLabelReturnsNilForIdleAndCompletedTranscripts() {
        let completedTranscript = """
        ❯ Run tests
        ▾ Thought for 9s, 446 tokens
        Checking test output now.

        All tests passed.
        ❯
        ? for shortcuts
        auto · Gemini Neon · medium
        """
        XCTAssertNil(AgentTranscriptParser.extractLiveActivityLabel(from: completedTranscript))
        XCTAssertNil(AgentTranscriptParser.extractLiveActivityLabel(from: ""))
        XCTAssertNil(AgentTranscriptParser.extractLiveActivityLabel(from: "   \n\n  "))
    }

    func testStrippingTrailingInteractiveQuestionRemovesDuplicatePromptAndOptions() throws {
        let transcript = """
        ❯ Run the migration script
        I inspected the schema and found two safe migration strategies.

        How would you like to proceed?
        ❯ 1. Apply the incremental migration now
          2. Generate a dry-run SQL preview first
          3. Cancel
        """
        let question = try XCTUnwrap(AgentTranscriptParser.parseInteractiveQuestion(from: transcript))
        let parsedBlocks = AgentTranscriptParser.parse(transcript)
        let displayed = AgentTranscriptParser.blocksForDisplay(
            parsedBlocks,
            activeDecisionQuestion: question
        )

        let lastAssistantText = displayed.compactMap { block -> String? in
            if case .assistantMessage(_, let text) = block { return text }
            return nil
        }.last

        XCTAssertEqual(
            lastAssistantText,
            "I inspected the schema and found two safe migration strategies."
        )

        // When the decision card is dismissed (activeDecisionQuestion == nil), original blocks remain intact.
        let unstripped = AgentTranscriptParser.blocksForDisplay(
            parsedBlocks,
            activeDecisionQuestion: nil
        )
        XCTAssertEqual(unstripped, parsedBlocks)

        // When the last assistant message contains ONLY the question + options, omit the empty block.
        let promptOnlyBlocks: [AgentChatBlock] = [
            .userMessage(id: "u-0", text: "Deploy"),
            .assistantMessage(
                id: "a-1",
                text: """
                How would you like to proceed?
                ❯ 1. Apply the incremental migration now
                  2. Generate a dry-run SQL preview first
                  3. Cancel
                """
            ),
        ]
        let promptOnlyDisplayed = AgentTranscriptParser.blocksForDisplay(
            promptOnlyBlocks,
            activeDecisionQuestion: question
        )
        XCTAssertEqual(promptOnlyDisplayed.count, 1)
        if case .userMessage(_, let text) = promptOnlyDisplayed[0] {
            XCTAssertEqual(text, "Deploy")
        } else {
            XCTFail("Expected only the user message to remain")
        }
    }

    func testRichMarkdownStylerParsesCursorPrefixedNumberedChoicesWithoutGluingOntoParagraph() {
        let text = """
        Which approach do you prefer?
        ❯ 1. Incremental refactor
          2. Full rewrite
        › 3. Skip for now
        > 4. Ask later
        > Regular blockquote line
        """

        let reflowed = AgentRichMarkdownStyler.reflowLines(text)
        XCTAssertEqual(reflowed.count, 6)
        XCTAssertEqual(reflowed[0], "Which approach do you prefer?")
        XCTAssertEqual(reflowed[1], "❯ 1. Incremental refactor")

        let parsed = AgentRichMarkdownStyler.parseLines(text)
        XCTAssertEqual(parsed, [
            .paragraph("Which approach do you prefer?"),
            .numbered(indent: 0, number: "1", text: "Incremental refactor"),
            .numbered(indent: 1, number: "2", text: "Full rewrite"),
            .numbered(indent: 0, number: "3", text: "Skip for now"),
            .numbered(indent: 0, number: "4", text: "Ask later"),
            .blockquote("Regular blockquote line"),
        ])
    }
}
