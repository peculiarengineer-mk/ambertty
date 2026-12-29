import Foundation
import Store
import XCTest
@testable import TermApp

@MainActor
final class AgentReviewLoopTests: XCTestCase {
    // MARK: - 1. Inline Diff Comment -> Send to Agent

    func testFormatDiffCommentPromptFileOnlyAndWithHunkContext() {
        let fileOnly = AgentArtifactsHelper.formatDiffCommentPrompt(
            filePath: "  App/Agents/AgentArtifactsView.swift  ",
            hunkContext: nil,
            comment: "  Handle the nil case here  "
        )
        XCTAssertEqual(
            fileOnly,
            "Regarding `App/Agents/AgentArtifactsView.swift`:\nHandle the nil case here"
        )

        let withHunk = AgentArtifactsHelper.formatDiffCommentPrompt(
            filePath: "App/Agents/AgentArtifactsModel.swift",
            hunkContext: "  @@ -42,7 +42,9 @@ func loadDiffs()  ",
            comment: "Guard against cancelled load generation before mutating snapshot."
        )
        XCTAssertEqual(
            withHunk,
            "Regarding `App/Agents/AgentArtifactsModel.swift` (@@ -42,7 +42,9 @@ func loadDiffs()):\nGuard against cancelled load generation before mutating snapshot."
        )

        // Blank hunk context falls back cleanly to file-only format without empty parentheses.
        let blankHunk = AgentArtifactsHelper.formatDiffCommentPrompt(
            filePath: "App/RootView.swift",
            hunkContext: "   \n  ",
            comment: "Check spacing on compact width"
        )
        XCTAssertEqual(
            blankHunk,
            "Regarding `App/RootView.swift`:\nCheck spacing on compact width"
        )
    }

    func testFormatDiffCommentPromptRejectsEmptyFilePathOrEmptyComment() {
        XCTAssertNil(
            AgentArtifactsHelper.formatDiffCommentPrompt(
                filePath: "   ",
                hunkContext: "@@ -1,3 +1,4 @@",
                comment: "Valid comment"
            )
        )
        XCTAssertNil(
            AgentArtifactsHelper.formatDiffCommentPrompt(
                filePath: "App/Agents/AgentArtifactsView.swift",
                hunkContext: nil,
                comment: "  \n\t  "
            )
        )
    }

    func testCompactHunkContextTrimsStrayTrailingOpenDelimitersWithoutBreakingSignatures() {
        XCTAssertEqual(
            AgentArtifactsHelper.compactHunkContext("@@ -12,4 +12,8 @@ final class ReconnectCoordinator {"),
            "@@ -12,4 +12,8 @@ final class ReconnectCoordinator"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.compactHunkContext("@@ -12,4 +12,8 @@ func connect(host: Host) async throws {  "),
            "@@ -12,4 +12,8 @@ func connect(host: Host) async throws"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.compactHunkContext("@@ -42,7 +42,9 @@ func loadDiffs()"),
            "@@ -42,7 +42,9 @@ func loadDiffs()"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.compactHunkContext("@@ -10,4 +10,6 @@   {  "),
            "@@ -10,4 +10,6 @@"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.compactHunkContext("@@ -10,4 +10,6 @@ func foo(bar: Int, "),
            "@@ -10,4 +10,6 @@ func foo(bar: Int"
        )

        let prompt = AgentArtifactsHelper.formatDiffCommentPrompt(
            filePath: "App/Networking/ReconnectCoordinator.swift",
            hunkContext: "@@ -12,4 +12,8 @@ final class ReconnectCoordinator {",
            comment: "Cap exponential backoff at 30 seconds."
        )
        XCTAssertEqual(
            prompt,
            "Regarding `App/Networking/ReconnectCoordinator.swift` (@@ -12,4 +12,8 @@ final class ReconnectCoordinator):\nCap exponential backoff at 30 seconds."
        )
    }

    func testPostDraftPromptNotificationMatchesRemoteControlContract() {
        let center = NotificationCenter()
        let hostID = UUID()
        let expectedItemID = "\(hostID.uuidString)::termapp-ai-claude-ambertty"
        let expectedPrompt = "Regarding `App/Foo.swift` (@@ -10,4 +10,6 @@):\nHandle the nil case here"

        let expectation = XCTNSNotificationExpectation(
            name: .termInsertAgentDraftPrompt,
            object: nil,
            notificationCenter: center
        )
        expectation.handler = { note in
            let itemID = note.userInfo?["itemID"] as? String
            let prompt = note.userInfo?["prompt"] as? String
            return itemID == expectedItemID && prompt == expectedPrompt
        }

        AgentArtifactsHelper.postDraftPromptNotification(
            prompt: expectedPrompt,
            itemID: expectedItemID,
            notificationCenter: center
        )
        wait(for: [expectation], timeout: 1.0)

        // Empty prompt should never post a notification.
        final class PostCounter: @unchecked Sendable {
            var count = 0
        }
        let counter = PostCounter()
        let token = center.addObserver(
            forName: .termInsertAgentDraftPrompt,
            object: nil,
            queue: nil
        ) { _ in
            counter.count += 1
        }
        defer { center.removeObserver(token) }

        AgentArtifactsHelper.postDraftPromptNotification(
            prompt: "   \n  ",
            itemID: expectedItemID,
            notificationCenter: center
        )
        XCTAssertEqual(counter.count, 0)
    }

    // MARK: - 2. Linked Git Worktree Detection & 1-Tap Cleanup

    func testStatusAndDiffCommandEmitsWorktreeGitDirMarkers() {
        let cmd = AgentArtifactsHelper.statusAndDiffCommand(in: "~/projects/ambertty-wt-feat")
        XCTAssertTrue(cmd.contains("git rev-parse --git-dir"))
        XCTAssertTrue(cmd.contains("git rev-parse --git-common-dir"))
        XCTAssertTrue(cmd.contains("TERMAPP_GIT_DIR:"))
        XCTAssertTrue(cmd.contains("TERMAPP_GIT_COMMON_DIR:"))
    }

    func testParseWorktreeMetadataDetectsLinkedWorktreeAndIgnoresNormalRepoOrDiffContents() {
        // Linked worktree -> isLinkedWorktree == true, mainRepositoryPath == parent repo root
        let linkedOutput = """
        TERMAPP_GIT_ROOT:/Users/dev/projects/ambertty-wt-review
        TERMAPP_GIT_BRANCH:feat/agent-review-loop
        TERMAPP_GIT_STATUS_BEGIN
         M App/Agents/AgentArtifactsModel.swift
        TERMAPP_GIT_STATUS_END
        TERMAPP_GIT_DIFF_BEGIN
        diff --git a/App/Agents/AgentArtifactsModel.swift b/App/Agents/AgentArtifactsModel.swift
        @@ -1,3 +1,5 @@
        +TERMAPP_GIT_DIR:/fake/inside/diff/.git/worktrees/should-be-ignored
        +TERMAPP_GIT_COMMON_DIR:/fake/inside/diff/.git
        TERMAPP_GIT_DIFF_END
        TERMAPP_GIT_DIR:/Users/dev/projects/ambertty/.git/worktrees/ambertty-wt-review
        TERMAPP_GIT_COMMON_DIR:/Users/dev/projects/ambertty/.git
        """

        let linked = AgentArtifactsHelper.parseWorktreeMetadata(from: linkedOutput)
        XCTAssertTrue(linked.isLinkedWorktree)
        XCTAssertEqual(linked.mainRepositoryPath, "/Users/dev/projects/ambertty")

        // Main working tree -> gitDir == commonDir -> isLinkedWorktree == false
        let mainRepoOutput = """
        TERMAPP_GIT_ROOT:/Users/dev/projects/ambertty
        TERMAPP_GIT_BRANCH:main
        TERMAPP_GIT_STATUS_BEGIN
        TERMAPP_GIT_STATUS_END
        TERMAPP_GIT_DIFF_BEGIN
        TERMAPP_GIT_DIFF_END
        TERMAPP_GIT_DIR:/Users/dev/projects/ambertty/.git
        TERMAPP_GIT_COMMON_DIR:/Users/dev/projects/ambertty/.git
        """

        let mainMeta = AgentArtifactsHelper.parseWorktreeMetadata(from: mainRepoOutput)
        XCTAssertFalse(mainMeta.isLinkedWorktree)
        XCTAssertNil(mainMeta.mainRepositoryPath)

        // Bare parent repo worktree -> keeps bare repo path
        let bareMeta = AgentArtifactsHelper.resolveWorktreeMetadata(
            gitDir: "/srv/git/ambertty.git/worktrees/feat-1",
            commonDir: "/srv/git/ambertty.git"
        )
        XCTAssertTrue(bareMeta.isLinkedWorktree)
        XCTAssertEqual(bareMeta.mainRepositoryPath, "/srv/git/ambertty.git")

        // Non-git directory -> not linked
        let nonGit = AgentArtifactsHelper.parseWorktreeMetadata(from: "NOT_A_GIT_REPO\n")
        XCTAssertFalse(nonGit.isLinkedWorktree)
        XCTAssertNil(nonGit.mainRepositoryPath)
    }

    func testArtifactsModelInitializesWorktreeStateCleanly() {
        let model = AgentArtifactsModel(workingDirectory: "~/projects/ambertty")
        XCTAssertFalse(model.isLinkedWorktree)
        XCTAssertNil(model.mainRepositoryPath)
        XCTAssertFalse(model.isRemovingWorktree)
        XCTAssertNil(model.removeWorktreeError)
    }

    func testRemoveWorktreeCommandEscapesPathsSupportsForceAndRejectsUnsafeInputs() {
        let cleanCmd = AgentArtifactsHelper.removeWorktreeCommand(
            mainRepositoryPath: "/Users/dev/My Projects/amber's repo",
            worktreePath: "/Users/dev/My Projects/amber's repo-wt-feat",
            force: false
        )
        XCTAssertNotNil(cleanCmd)
        XCTAssertTrue(
            cleanCmd?.contains(
                "git -C '/Users/dev/My Projects/amber'\\''s repo' worktree remove '/Users/dev/My Projects/amber'\\''s repo-wt-feat'"
            ) == true
        )
        XCTAssertFalse(cleanCmd?.contains("--force") == true)

        let forceCmd = AgentArtifactsHelper.removeWorktreeCommand(
            mainRepositoryPath: "~/projects/ambertty",
            worktreePath: "~/worktrees/feat-pin",
            force: true
        )
        XCTAssertNotNil(forceCmd)
        XCTAssertTrue(
            forceCmd?.contains(
                "git -C \"$HOME\"/'projects/ambertty' worktree remove --force \"$HOME\"/'worktrees/feat-pin'"
            ) == true
        )

        // Rejects identical paths, relative/option-like paths, empty strings, and control chars.
        XCTAssertNil(
            AgentArtifactsHelper.removeWorktreeCommand(
                mainRepositoryPath: "/Users/dev/repo",
                worktreePath: "/Users/dev/repo/",
                force: false
            )
        )
        XCTAssertNil(
            AgentArtifactsHelper.removeWorktreeCommand(
                mainRepositoryPath: "relative/repo",
                worktreePath: "/Users/dev/wt",
                force: false
            )
        )
        XCTAssertNil(
            AgentArtifactsHelper.removeWorktreeCommand(
                mainRepositoryPath: "/Users/dev/repo",
                worktreePath: "--force",
                force: false
            )
        )
        XCTAssertNil(
            AgentArtifactsHelper.removeWorktreeCommand(
                mainRepositoryPath: "/Users/dev/repo",
                worktreePath: "/Users/dev/wt\nrm -rf /",
                force: false
            )
        )
    }

    // MARK: - 3. Pin / Star Agent Sessions Persistence & Section Partitioning

    func testPinnedSessionsStorePersistsKeysInUserDefaults() throws {
        let (defaults, cleanup) = try makeTestDefaults()
        defer { cleanup() }

        XCTAssertEqual(AgentPinnedSessionsStore.pinnedKeysDefaultsKey, "agents.inbox.pinnedKeys")
        XCTAssertTrue(AgentPinnedSessionsStore.loadPinnedKeys(defaults: defaults).isEmpty)

        let hostA = UUID()
        let hostB = UUID()
        let keyA = AgentPinnedSessionsStore.sessionKey(hostID: hostA, sessionName: "termapp-ai-claude-api")
        let keyB = AgentPinnedSessionsStore.sessionKey(hostID: hostB, sessionName: "termapp-ai-codex-ios")

        XCTAssertEqual(keyA, "\(hostA.uuidString)::termapp-ai-claude-api")

        // Pin session A and session B
        let afterPinA = AgentPinnedSessionsStore.togglePin(key: keyA, defaults: defaults)
        XCTAssertEqual(afterPinA, [keyA])

        let afterPinB = AgentPinnedSessionsStore.togglePin(key: keyB, defaults: defaults)
        XCTAssertEqual(afterPinB, [keyA, keyB])

        // Verify persistence from UserDefaults under exact key `agents.inbox.pinnedKeys`
        XCTAssertEqual(
            Set(defaults.stringArray(forKey: "agents.inbox.pinnedKeys") ?? []),
            [keyA, keyB]
        )
        XCTAssertEqual(AgentPinnedSessionsStore.loadPinnedKeys(defaults: defaults), [keyA, keyB])

        // Unpin session A
        let afterUnpinA = AgentPinnedSessionsStore.togglePin(key: keyA, defaults: defaults)
        XCTAssertEqual(afterUnpinA, [keyB])
        XCTAssertEqual(AgentPinnedSessionsStore.loadPinnedKeys(defaults: defaults), [keyB])
    }

    func testPartitionPinnedItemsOrdersPinnedByPriorityAndAvoidsDuplicatesInUnpinned() {
        let hostID = UUID()
        let idlePinned = makeInboxItem(
            hostID: hostID,
            sessionName: "termapp-ai-claude-docs",
            projectSlug: "docs",
            status: .idle
        )
        let blockedPinned = makeInboxItem(
            hostID: hostID,
            sessionName: "termapp-ai-claude-auth",
            projectSlug: "auth",
            status: .blocked
        )
        let workingUnpinned = makeInboxItem(
            hostID: hostID,
            sessionName: "termapp-ai-codex-core",
            projectSlug: "core",
            status: .working
        )
        let doneUnpinned = makeInboxItem(
            hostID: hostID,
            sessionName: "termapp-ai-aider-ui",
            projectSlug: "ui",
            status: .done
        )

        let pinnedKeys: Set<String> = [
            AgentPinnedSessionsStore.sessionKey(for: idlePinned),
            AgentPinnedSessionsStore.sessionKey(for: blockedPinned),
        ]

        let partition = AgentPinnedSessionsStore.partitionPinnedItems(
            [idlePinned, workingUnpinned, blockedPinned, doneUnpinned],
            pinnedKeys: pinnedKeys
        )

        // Blocked sorts ahead of Idle inside the PINNED section
        XCTAssertEqual(partition.pinned.map(\.id), [blockedPinned.id, idlePinned.id])
        // Pinned items do not duplicate in unpinned sections below
        XCTAssertEqual(partition.unpinned.map(\.id), [workingUnpinned.id, doneUnpinned.id])
    }

    // MARK: - 4. 1-Tap Share AI Response as Clean Markdown

    func testAssistantMarkdownExporterNormalizesNewlinesTrimsTrailingSpacesAndPreservesStructure() {
        let raw = "\r\n\r\n## Review Summary   \r\n\r\n- Fixed `nil` crash in `AgentArtifactsModel.swift`  \t\r\n\r\n```swift  \r\nif let value {\r\n    print(value)   \r\n}\r\n```\r\n\r\n| File | Status |  \r\n| --- | --- |\r\n| `Foo.swift` | Done |\r\n\r\n   \r\n"

        let exported = AgentAssistantMarkdownExporter.cleanMarkdown(from: raw)
        let expected = """
        ## Review Summary

        - Fixed `nil` crash in `AgentArtifactsModel.swift`

        ```swift
        if let value {
            print(value)
        }
        ```

        | File | Status |
        | --- | --- |
        | `Foo.swift` | Done |
        """

        XCTAssertEqual(exported, expected)
        XCTAssertEqual(AgentAssistantMarkdownExporter.cleanMarkdown(from: "   \n\r\n\t "), "")
    }

    // MARK: - Helpers

    private func makeTestDefaults() throws -> (UserDefaults, () -> Void) {
        let suiteName = "com.peculiarengineer.termapp.tests.reviewloop.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    private func makeInboxItem(
        hostID: UUID,
        sessionName: String,
        projectSlug: String,
        status: AgentInboxStatus
    ) -> AgentInboxItem {
        AgentInboxItem(
            id: "\(hostID.uuidString)::\(sessionName)",
            hostID: hostID,
            hostLabel: "mac-studio",
            sessionName: sessionName,
            agentSlug: "claude",
            agentName: "Claude Code",
            agentSymbol: "sparkles",
            agentColorToken: "amber",
            projectSlug: projectSlug,
            currentPath: "/Users/dev/\(projectSlug)",
            status: status,
            previewLines: [],
            blockedPrompt: status == .blocked ? "Approve edit?" : nil,
            lastActivityAt: Date(),
            source: .remote(isCached: false),
            isConnected: true
        )
    }
}
