import Foundation
import SSHKit
import Store
import XCTest
@testable import TermApp

@MainActor
final class LaunchAIAgentWorktreeTests: XCTestCase {

    // MARK: - Branch Sanitization & Path Preview

    func testResolvedWorktreeBranchSanitizesUserInput() {
        XCTAssertEqual(
            LaunchAIAgentSheet.resolvedWorktreeBranch(from: "  feat/auth_fix  "),
            "feat/auth-fix"
        )
        XCTAssertEqual(
            LaunchAIAgentSheet.resolvedWorktreeBranch(from: "feature my branch"),
            "feature-my-branch"
        )
        XCTAssertEqual(
            LaunchAIAgentSheet.resolvedWorktreeBranch(from: "../..///---"),
            ""
        )
    }

    func testResolvedWorktreePathPreviewForStandardAndHomeRepos() {
        XCTAssertEqual(
            LaunchAIAgentSheet.resolvedWorktreePath(
                repoPath: "~/projects/ambertty",
                rawBranch: "feat/auth fix"
            ),
            "~/projects/ambertty-wt-feat-auth-fix"
        )
        XCTAssertEqual(
            LaunchAIAgentSheet.resolvedWorktreePath(
                repoPath: "~",
                rawBranch: "hotfix/login"
            ),
            "~/worktrees/hotfix-login"
        )
        XCTAssertNil(
            LaunchAIAgentSheet.resolvedWorktreePath(
                repoPath: "~/projects/ambertty",
                rawBranch: "   ///   "
            )
        )
    }

    func testNormalizedWorktreeBaseRefTrimsAndReturnsNilWhenEmpty() {
        XCTAssertNil(LaunchAIAgentSheet.normalizedWorktreeBaseRef(""))
        XCTAssertNil(LaunchAIAgentSheet.normalizedWorktreeBaseRef("   \n\t  "))
        XCTAssertEqual(
            LaunchAIAgentSheet.normalizedWorktreeBaseRef("  origin/main  "),
            "origin/main"
        )
    }

    // MARK: - Launch Gating

    func testCanLaunchWithWorktreeDisabledRequiresHostAndIdleState() {
        XCTAssertTrue(
            LaunchAIAgentSheet.canLaunchWithWorktree(
                hasHost: true,
                useGitWorktree: false,
                rawBranch: "",
                isCreatingWorktree: false
            )
        )
        XCTAssertFalse(
            LaunchAIAgentSheet.canLaunchWithWorktree(
                hasHost: false,
                useGitWorktree: false,
                rawBranch: "feat/valid",
                isCreatingWorktree: false
            )
        )
        XCTAssertFalse(
            LaunchAIAgentSheet.canLaunchWithWorktree(
                hasHost: true,
                useGitWorktree: false,
                rawBranch: "feat/valid",
                isCreatingWorktree: true
            )
        )
    }

    func testCanLaunchWithWorktreeEnabledRequiresValidSanitizedBranch() {
        XCTAssertFalse(
            LaunchAIAgentSheet.canLaunchWithWorktree(
                hasHost: true,
                useGitWorktree: true,
                rawBranch: "",
                isCreatingWorktree: false
            )
        )
        XCTAssertFalse(
            LaunchAIAgentSheet.canLaunchWithWorktree(
                hasHost: true,
                useGitWorktree: true,
                rawBranch: "  ...///@{  ",
                isCreatingWorktree: false
            )
        )
        XCTAssertTrue(
            LaunchAIAgentSheet.canLaunchWithWorktree(
                hasHost: true,
                useGitWorktree: true,
                rawBranch: "feat/auth-fix",
                isCreatingWorktree: false
            )
        )
        XCTAssertFalse(
            LaunchAIAgentSheet.canLaunchWithWorktree(
                hasHost: true,
                useGitWorktree: true,
                rawBranch: "feat/auth-fix",
                isCreatingWorktree: true
            )
        )
    }

    // MARK: - Session Name Resolution

    func testEffectiveSessionNameUsesCustomLabelWhenProvided() {
        let sessionName = LaunchAIAgentSheet.effectiveSessionNameForWorktree(
            agentSlug: "claude",
            worktreePath: "/Users/dev/app-wt-auth",
            branchName: "feat/auth",
            sessionLabel: "ui-polish",
            existingNames: []
        )

        XCTAssertEqual(sessionName, "termapp-ai-claude-app-wt-auth-ui-polish")
    }

    func testEffectiveSessionNameFallsBackToBranchSlugAndAvoidsCollisions() {
        let first = LaunchAIAgentSheet.effectiveSessionNameForWorktree(
            agentSlug: "claude",
            worktreePath: "/Users/dev/app-wt-auth",
            branchName: "feat/auth",
            sessionLabel: "   ",
            existingNames: []
        )
        XCTAssertEqual(first, "termapp-ai-claude-app-wt-auth-feat-auth")

        let second = LaunchAIAgentSheet.effectiveSessionNameForWorktree(
            agentSlug: "claude",
            worktreePath: "/Users/dev/app-wt-auth",
            branchName: "feat/auth",
            sessionLabel: "",
            existingNames: [first]
        )
        XCTAssertEqual(second, "\(first)-2")

        let third = LaunchAIAgentSheet.effectiveSessionNameForWorktree(
            agentSlug: "claude",
            worktreePath: "/Users/dev/app-wt-auth",
            branchName: "feat/auth",
            sessionLabel: "",
            existingNames: [first, second]
        )
        XCTAssertEqual(third, "\(first)-3")
    }

    // MARK: - Created Path Parsing & Error Extraction

    func testResolveCreatedWorktreePathPrefersMarkerAndFallsBackToDefault() {
        let parsed = LaunchAIAgentSheet.resolveCreatedWorktreePath(
            stdout: "Preparing worktree (new branch 'feat/auth')\n\(GitWorktreeHelper.createdPathMarker)/Users/dev/projects/app-wt-feat-auth\n",
            fallbackRepoPath: "~/projects/app",
            sanitizedBranch: "feat/auth"
        )
        XCTAssertEqual(parsed, "/Users/dev/projects/app-wt-feat-auth")

        let fallback = LaunchAIAgentSheet.resolveCreatedWorktreePath(
            stdout: "Preparing worktree without marker\n",
            fallbackRepoPath: "~/projects/app",
            sanitizedBranch: "feat/auth"
        )
        XCTAssertEqual(fallback, "~/projects/app-wt-feat-auth")
    }

    func testWorktreeErrorMessageExtractsStderrStdoutOrExitCodeFallback() {
        let stderrResult = SSHExecResult(
            stdout: "ignored stdout",
            stderr: "Preparing worktree\nfatal: 'feat/auth' is already used by worktree at '/tmp/wt'\n",
            exitCode: 128
        )
        XCTAssertEqual(
            LaunchAIAgentSheet.worktreeErrorMessage(from: stderrResult),
            "fatal: 'feat/auth' is already used by worktree at '/tmp/wt'"
        )

        let stdoutOnlyResult = SSHExecResult(
            stdout: "Not a git repository: /tmp/foo\n",
            stderr: "   \n",
            exitCode: 1
        )
        XCTAssertEqual(
            LaunchAIAgentSheet.worktreeErrorMessage(from: stdoutOnlyResult),
            "Not a git repository: /tmp/foo"
        )

        let emptyOutputResult = SSHExecResult(
            stdout: "",
            stderr: "",
            exitCode: 2
        )
        XCTAssertEqual(
            LaunchAIAgentSheet.worktreeErrorMessage(from: emptyOutputResult),
            "Failed to create Git worktree (exit code 2)."
        )
    }
}
