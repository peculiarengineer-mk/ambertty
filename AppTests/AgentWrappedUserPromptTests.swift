import Foundation
import XCTest
@testable import TermApp

@MainActor
final class AgentWrappedUserPromptTests: XCTestCase {

    // MARK: - Screenshot Exact Scenarios (Indented & Unindented 80-Col Wrap)

    func testParseCombinesIndentedWrappedUserPromptBeforeThinkingAndToolActivity() {
        let transcript = """
        > And if I wanted to test animations like in a sandbox env like I'm currently
          doing for my godot game (you can view it if need in the directory root demo-game

        ▾ Thought for 4s
        ● Running command...
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        XCTAssertEqual(blocks.count, 3)

        guard case .userMessage(_, let userText) = blocks[0] else {
            return XCTFail("Expected .userMessage at index 0, got \(blocks)")
        }
        XCTAssertEqual(
            userText,
            "And if I wanted to test animations like in a sandbox env like I'm currently doing for my godot game (you can view it if need in the directory root demo-game"
        )

        guard case .thinking(_, let summary, _) = blocks[1] else {
            return XCTFail("Expected .thinking at index 1, got \(blocks)")
        }
        XCTAssertEqual(summary, "Thought for 4s")

        guard case .toolActivity(_, _, let entries) = blocks[2] else {
            return XCTFail("Expected .toolActivity at index 2, got \(blocks)")
        }
        XCTAssertEqual(entries, ["● Running command..."])

        let strayAssistantBlocks = blocks.filter {
            if case .assistantMessage = $0 { return true }
            return false
        }
        XCTAssertTrue(strayAssistantBlocks.isEmpty, "Expected zero stray assistant blocks, got \(strayAssistantBlocks)")
    }

    func testParseCombinesUnindentedHardWrappedUserPromptBeforeThinkingAndToolActivity() {
        let transcript = """
        > And if I wanted to test animations like in a sandbox env like I'm currently
        doing for my godot game (you can view it if need in the directory root demo-game

        ▾ Thought for 4s
        ● Running command...
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        XCTAssertEqual(blocks.count, 3)

        guard case .userMessage(_, let userText) = blocks[0] else {
            return XCTFail("Expected .userMessage at index 0, got \(blocks)")
        }
        XCTAssertEqual(
            userText,
            "And if I wanted to test animations like in a sandbox env like I'm currently doing for my godot game (you can view it if need in the directory root demo-game"
        )

        guard case .thinking(_, let summary, _) = blocks[1] else {
            return XCTFail("Expected .thinking at index 1, got \(blocks)")
        }
        XCTAssertEqual(summary, "Thought for 4s")

        guard case .toolActivity = blocks[2] else {
            return XCTFail("Expected .toolActivity at index 2, got \(blocks)")
        }
    }

    // MARK: - Multi-Line (3+) Wrapped User Prompts Across Prompt Styles

    func testParseCombinesThreeLineWrappedPromptsWithClaudeAndCodexPrefixes() {
        let claudeTranscript = """
        ❯ Can you inspect the character rig and animation player inside demo-
          game/scenes/sandbox.tscn and add a quick preview harness so I can
          cycle idle, walk, and jump clips interactively?

        ▾ Thought for 6s
          Checking the demo-game directory structure.

        I added an interactive animation sandbox scene.
        """

        let claudeBlocks = AgentTranscriptParser.parse(claudeTranscript)
        XCTAssertEqual(claudeBlocks.count, 3)

        guard case .userMessage(_, let claudeUser) = claudeBlocks[0] else {
            return XCTFail("Expected .userMessage at index 0, got \(claudeBlocks)")
        }
        XCTAssertEqual(
            claudeUser,
            "Can you inspect the character rig and animation player inside demo-game/scenes/sandbox.tscn and add a quick preview harness so I can cycle idle, walk, and jump clips interactively?"
        )
        guard case .thinking = claudeBlocks[1] else {
            return XCTFail("Expected .thinking at index 1, got \(claudeBlocks)")
        }
        guard case .assistantMessage(_, let claudeReply) = claudeBlocks[2] else {
            return XCTFail("Expected .assistantMessage at index 2, got \(claudeBlocks)")
        }
        XCTAssertEqual(claudeReply, "I added an interactive animation sandbox scene.")

        let codexTranscript = """
        › Check the shader pipeline for demo-game/
        shaders/cel.gdshader and tell me if we need to prewarm
        materials before spawning enemies

        ● Read(demo-game/shaders/cel.gdshader)
        Everything looks clean—no prewarm needed.
        """

        let codexBlocks = AgentTranscriptParser.parse(codexTranscript)
        XCTAssertEqual(codexBlocks.count, 3)

        guard case .userMessage(_, let codexUser) = codexBlocks[0] else {
            return XCTFail("Expected .userMessage at index 0, got \(codexBlocks)")
        }
        XCTAssertEqual(
            codexUser,
            "Check the shader pipeline for demo-game/shaders/cel.gdshader and tell me if we need to prewarm materials before spawning enemies"
        )
        guard case .toolActivity = codexBlocks[1] else {
            return XCTFail("Expected .toolActivity at index 1, got \(codexBlocks)")
        }
        guard case .assistantMessage(_, let codexReply) = codexBlocks[2] else {
            return XCTFail("Expected .assistantMessage at index 2, got \(codexBlocks)")
        }
        XCTAssertEqual(codexReply, "Everything looks clean—no prewarm needed.")
    }

    func testParseCombinesNarrowPaneUnindentedShortWrappedPromptBeforeThinkingOrExplicitAssistantBullet() {
        let narrowBeforeThought = """
        > Check animations in sandbox
        for my godot game
        in demo-game

        ▾ Thought for 3s
        ● Read(demo-game/project.godot)
        """

        let thoughtBlocks = AgentTranscriptParser.parse(narrowBeforeThought)
        XCTAssertEqual(thoughtBlocks.count, 3)
        guard case .userMessage(_, let user1) = thoughtBlocks[0] else {
            return XCTFail("Expected .userMessage at index 0, got \(thoughtBlocks)")
        }
        XCTAssertEqual(user1, "Check animations in sandbox for my godot game in demo-game")

        let narrowBeforeAssistantBullet = """
        > Check animations in sandbox
        for my godot game

        ✦ I found the sandbox scene in demo-game.
        """

        let bulletBlocks = AgentTranscriptParser.parse(narrowBeforeAssistantBullet)
        XCTAssertEqual(bulletBlocks.count, 2)
        guard case .userMessage(_, let user2) = bulletBlocks[0],
              case .assistantMessage(_, let reply2) = bulletBlocks[1] else {
            return XCTFail("Expected .userMessage + .assistantMessage, got \(bulletBlocks)")
        }
        XCTAssertEqual(user2, "Check animations in sandbox for my godot game")
        XCTAssertEqual(reply2, "✦ I found the sandbox scene in demo-game.")
    }

    // MARK: - Non-Regression Guards

    func testParseKeepsShortPromptAndImmediateUnindentedAssistantReplySeparate() {
        let transcript = """
        > Hi
        Hello! How can I help?
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        XCTAssertEqual(blocks.count, 2)

        guard case .userMessage(_, let userText) = blocks[0],
              case .assistantMessage(_, let assistantText) = blocks[1] else {
            return XCTFail("Expected .userMessage + .assistantMessage, got \(blocks)")
        }
        XCTAssertEqual(userText, "Hi")
        XCTAssertEqual(assistantText, "Hello! How can I help?")
    }

    func testParseKeepsPromptAndReplyAfterBlankLineSeparateEvenWhenLowercaseOrIndented() {
        let lowercaseAfterBlank = """
        > Explain the build step

        swift build compiles every target in debug mode.
        """

        let blocks1 = AgentTranscriptParser.parse(lowercaseAfterBlank)
        XCTAssertEqual(blocks1.count, 2)
        guard case .userMessage(_, let u1) = blocks1[0],
              case .assistantMessage(_, let a1) = blocks1[1] else {
            return XCTFail("Expected .userMessage + .assistantMessage, got \(blocks1)")
        }
        XCTAssertEqual(u1, "Explain the build step")
        XCTAssertEqual(a1, "swift build compiles every target in debug mode.")

        let indentedAfterBlank = """
        > Show an example function

          func greet() -> String { "hi" }
        """

        let blocks2 = AgentTranscriptParser.parse(indentedAfterBlank)
        XCTAssertEqual(blocks2.count, 2)
        guard case .userMessage(_, let u2) = blocks2[0],
              case .assistantMessage(_, let a2) = blocks2[1] else {
            return XCTFail("Expected .userMessage + .assistantMessage, got \(blocks2)")
        }
        XCTAssertEqual(u2, "Show an example function")
        XCTAssertEqual(a2, "  func greet() -> String { \"hi\" }")
    }

    func testParseDoesNotMergeAssistantSpeakerPrefixOrMarkdownStructureIntoUserPrompt() {
        let speakerPrefixTranscript = """
        > Check the animation sandbox scene in demo-game right now please
        Assistant: Sure, checking it now.
        """
        let speakerBlocks = AgentTranscriptParser.parse(speakerPrefixTranscript)
        XCTAssertEqual(speakerBlocks.count, 2)
        guard case .userMessage(_, let su) = speakerBlocks[0],
              case .assistantMessage(_, let sa) = speakerBlocks[1] else {
            return XCTFail("Expected .userMessage + .assistantMessage, got \(speakerBlocks)")
        }
        XCTAssertEqual(su, "Check the animation sandbox scene in demo-game right now please")
        XCTAssertEqual(sa, "Assistant: Sure, checking it now.")

        let headingTranscript = """
        > Summarize all the animation files in the demo-game directory right now
        ## Summary
        - Found 3 animation players
        """
        let headingBlocks = AgentTranscriptParser.parse(headingTranscript)
        XCTAssertEqual(headingBlocks.count, 2)
        guard case .userMessage(_, let hu) = headingBlocks[0],
              case .assistantMessage(_, let ha) = headingBlocks[1] else {
            return XCTFail("Expected .userMessage + .assistantMessage, got \(headingBlocks)")
        }
        XCTAssertEqual(hu, "Summarize all the animation files in the demo-game directory right now")
        XCTAssertEqual(ha, "## Summary\n- Found 3 animation players")
    }

    func testOptimisticReconcilerConfirmsJoinedWrappedUserMessageBlock() {
        let fullPrompt = "And if I wanted to test animations like in a sandbox env like I'm currently doing for my godot game (you can view it if need in the directory root demo-game"
        let transcript = """
        > And if I wanted to test animations like in a sandbox env like I'm currently
          doing for my godot game (you can view it if need in the directory root demo-game

        ▾ Thought for 4s
        ● Running command...
        """

        let blocks = AgentTranscriptParser.parse(transcript)
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let optimistic = OptimisticUserMessage(
            text: fullPrompt,
            sentAt: now.addingTimeInterval(-1),
            isDelivered: true
        )

        let unconfirmed = AgentOptimisticReconciler.unconfirmedMessages(
            [optimistic],
            blocks: blocks,
            rawTranscript: "",
            now: now
        )
        XCTAssertTrue(unconfirmed.isEmpty, "Joined .userMessage block should confirm the optimistic message cleanly")
    }
}
