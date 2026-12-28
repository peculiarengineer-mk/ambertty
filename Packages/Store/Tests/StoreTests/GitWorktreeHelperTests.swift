import XCTest
@testable import Store

final class GitWorktreeHelperTests: XCTestCase {
    // MARK: - sanitizeBranchName

    func testSanitizeBranchNameNormalAndFormatting() {
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("feat/remote-ui"), "feat/remote-ui")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("  feat/my_branch name  "), "feat/my-branch-name")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("release/v1.2.3"), "release/v1.2.3")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("Fix_Scroll   Bug"), "Fix-Scroll-Bug")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("feat///sub//branch"), "feat/sub/branch")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("feat---multi--dash"), "feat-multi-dash")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("///---...feat/clean...---///"), "feat/clean")
    }

    func testSanitizeBranchNameStripsDangerousSequencesAndInjections() {
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("../escape"), "escape")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("a..b"), "ab")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("a...b"), "a.b")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("feat@{0}"), "feat0")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("@{-1}"), "1")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("feat; rm -rf /"), "feat-rm-rf")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("$(whoami)`id`'quoted'\"dbl\""), "whoamiidquoteddbl")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("line1\nline2\0end"), "line1-line2end")
    }

    func testSanitizeBranchNameEmptyAndInvalidInputs() {
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName(""), "")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("   \t\n  "), "")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName(".."), "")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("..."), "")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("@{}"), "")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("///---..."), "")
        XCTAssertEqual(GitWorktreeHelper.sanitizeBranchName("!!!@@@###$$$"), "")
    }

    // MARK: - defaultWorktreePath

    func testDefaultWorktreePathStandardRepos() {
        XCTAssertEqual(
            GitWorktreeHelper.defaultWorktreePath(repoPath: "/Users/dev/term-app", branchName: "feat/remote-ui"),
            "/Users/dev/term-app-wt-feat-remote-ui"
        )
        XCTAssertEqual(
            GitWorktreeHelper.defaultWorktreePath(repoPath: "~/projects/app", branchName: "fix/scroll"),
            "~/projects/app-wt-fix-scroll"
        )
        XCTAssertEqual(
            GitWorktreeHelper.defaultWorktreePath(repoPath: "/Users/dev/term-app///", branchName: "feat/ui/panel"),
            "/Users/dev/term-app-wt-feat-ui-panel"
        )
        XCTAssertEqual(
            GitWorktreeHelper.defaultWorktreePath(repoPath: "  ~/projects/app/  ", branchName: "fix_auth_flow"),
            "~/projects/app-wt-fix-auth-flow"
        )
    }

    func testDefaultWorktreePathFallbacksAndLengthBound() {
        XCTAssertEqual(
            GitWorktreeHelper.defaultWorktreePath(repoPath: "", branchName: "feat/test"),
            "~/worktrees/feat-test"
        )
        XCTAssertEqual(
            GitWorktreeHelper.defaultWorktreePath(repoPath: "~", branchName: "feat/test"),
            "~/worktrees/feat-test"
        )
        XCTAssertEqual(
            GitWorktreeHelper.defaultWorktreePath(repoPath: "~/", branchName: "feat/test"),
            "~/worktrees/feat-test"
        )
        XCTAssertEqual(
            GitWorktreeHelper.defaultWorktreePath(repoPath: "/", branchName: "feat/test"),
            "~/worktrees/feat-test"
        )
        XCTAssertEqual(
            GitWorktreeHelper.defaultWorktreePath(repoPath: "/Users/dev/app", branchName: "!!!"),
            "/Users/dev/app-wt-worktree"
        )

        let longBranch = "feat/" + String(repeating: "a", count: 60)
        let bounded = GitWorktreeHelper.defaultWorktreePath(repoPath: "/Users/dev/app", branchName: longBranch)
        let suffix = String(bounded.dropFirst("/Users/dev/app-wt-".count))
        XCTAssertLessThanOrEqual(suffix.count, 40)
        XCTAssertFalse(suffix.hasSuffix("-"))
        XCTAssertTrue(suffix.hasPrefix("feat-"))
    }

    // MARK: - Output Parsers

    func testParseCreatedWorktreePath() {
        let normalOutput = """
        Preparing worktree (new branch 'feat/remote-ui')
        HEAD is now at 1234567 Initial commit
        TERMAPP_WORKTREE_PATH:/Users/dev/term-app-wt-feat-remote-ui
        """
        XCTAssertEqual(
            GitWorktreeHelper.parseCreatedWorktreePath(from: normalOutput),
            "/Users/dev/term-app-wt-feat-remote-ui"
        )

        let crlfWithSpaces = "Preparing worktree\r\nTERMAPP_WORKTREE_PATH:/Users/dev/my repo-wt-feat  \r\n"
        XCTAssertEqual(
            GitWorktreeHelper.parseCreatedWorktreePath(from: crlfWithSpaces),
            "/Users/dev/my repo-wt-feat"
        )

        XCTAssertNil(GitWorktreeHelper.parseCreatedWorktreePath(from: ""))
        XCTAssertNil(GitWorktreeHelper.parseCreatedWorktreePath(from: "fatal: invalid reference"))
        XCTAssertNil(GitWorktreeHelper.parseCreatedWorktreePath(from: "TERMAPP_WORKTREE_PATH:   \n"))
    }

    func testParseWorktreesPorcelain() {
        let porcelain = """
        worktree /Users/dev/bare-repo.git
        bare

        worktree /Users/dev/term-app
        HEAD aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
        branch refs/heads/main

        worktree /Users/dev/term-app-wt-feat-ui
        HEAD bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
        branch refs/heads/feat/ui
        locked reason: active agent

        worktree /Users/dev/term-app-wt-detached
        HEAD cccccccccccccccccccccccccccccccccccccccc
        detached
        """

        let worktrees = GitWorktreeHelper.parseWorktrees(from: porcelain)
        XCTAssertEqual(worktrees.count, 4)

        XCTAssertEqual(
            worktrees[0],
            GitWorktreeInfo(
                path: "/Users/dev/bare-repo.git",
                head: nil,
                branch: nil,
                isBare: true,
                isDetached: false
            )
        )
        XCTAssertEqual(worktrees[0].id, "/Users/dev/bare-repo.git")

        XCTAssertEqual(
            worktrees[1],
            GitWorktreeInfo(
                path: "/Users/dev/term-app",
                head: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                branch: "main",
                isBare: false,
                isDetached: false
            )
        )

        XCTAssertEqual(
            worktrees[2],
            GitWorktreeInfo(
                path: "/Users/dev/term-app-wt-feat-ui",
                head: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                branch: "feat/ui",
                isBare: false,
                isDetached: false
            )
        )

        XCTAssertEqual(
            worktrees[3],
            GitWorktreeInfo(
                path: "/Users/dev/term-app-wt-detached",
                head: "cccccccccccccccccccccccccccccccccccccccc",
                branch: nil,
                isBare: false,
                isDetached: true
            )
        )
    }

    func testParseWorktreesEmptyAndCRLF() {
        XCTAssertEqual(GitWorktreeHelper.parseWorktrees(from: ""), [])
        XCTAssertEqual(GitWorktreeHelper.parseWorktrees(from: "   \r\n\n  "), [])

        let crlf = "worktree /tmp/my repo\r\nHEAD 12345678\r\nbranch refs/heads/dev\r\n"
        XCTAssertEqual(
            GitWorktreeHelper.parseWorktrees(from: crlf),
            [GitWorktreeInfo(path: "/tmp/my repo", head: "12345678", branch: "dev")]
        )
    }

    func testGitWorktreeInfoCodableRoundTrip() throws {
        let info = GitWorktreeInfo(
            path: "/Users/dev/repo-wt-feat",
            head: "deadbeef",
            branch: "feat/codable",
            isBare: false,
            isDetached: false
        )
        let data = try JSONEncoder().encode(info)
        let decoded = try JSONDecoder().decode(GitWorktreeInfo.self, from: data)
        XCTAssertEqual(decoded, info)
        XCTAssertEqual(decoded.id, info.path)
    }

    // MARK: - Shell Syntax & End-to-End Git Execution

    func testCommandShellSyntaxAcrossPOSIXShells() throws {
        let commands = [
            GitWorktreeHelper.createWorktreeCommand(
                repoPath: "~/projects/my app",
                branchName: "feat/remote-ui"
            ),
            GitWorktreeHelper.createWorktreeCommand(
                repoPath: "/tmp/it's a repo",
                branchName: "fix/quote's",
                worktreePath: "/tmp/it's a worktree",
                baseRef: "origin/main"
            ),
            GitWorktreeHelper.listWorktreesCommand(repoPath: "~/projects/my app"),
            GitWorktreeHelper.listWorktreesCommand(repoPath: "/tmp/it's a repo"),
        ]

        for cmd in commands {
            XCTAssertTrue(cmd.hasPrefix("sh -c '"), "Expected POSIX sh -c wrapper: \(cmd)")
            XCTAssertTrue(cmd.contains("$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"))
        }

        #if os(macOS)
        for shellPath in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
            for cmd in commands {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: shellPath)
                proc.arguments = ["-n", "-c", cmd]
                try proc.run()
                proc.waitUntilExit()
                XCTAssertEqual(proc.terminationStatus, 0, "\(shellPath) -n failed on command: \(cmd)")
            }
        }
        #endif
    }

    #if os(macOS)
    func testEndToEndCreateAndListWorktreesWithRealGit() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("termapp-git-wt-tests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let repoDir = tempRoot.appendingPathComponent("demo-repo", isDirectory: true)
        try fm.createDirectory(at: repoDir, withIntermediateDirectories: true)

        // Initialize a real git repository with one commit.
        let initResult = try runShell(
            "cd -- \(TMuxSessionHelper.shellQuote(repoDir.path)) && git init && git config user.email test@example.com && git config user.name 'Test User' && echo hello > README.md && git add README.md && git commit -m 'Initial commit'"
        )
        XCTAssertEqual(initResult.status, 0, "git init failed: \(initResult.stderr)")

        // 1. Create a worktree for a brand-new branch using default sibling path.
        let createNewCmd = GitWorktreeHelper.createWorktreeCommand(
            repoPath: repoDir.path,
            branchName: "feat/new-wt"
        )
        let newResult = try runShell(createNewCmd)
        XCTAssertEqual(newResult.status, 0, "createWorktreeCommand (new branch) failed: \(newResult.stderr)")
        let newWorktreePath = try XCTUnwrap(GitWorktreeHelper.parseCreatedWorktreePath(from: newResult.stdout))
        XCTAssertTrue(fm.fileExists(atPath: newWorktreePath))
        XCTAssertTrue(newWorktreePath.hasSuffix("demo-repo-wt-feat-new-wt"))

        // 2. Create an existing branch without checking it out, then add a worktree for it.
        let branchResult = try runShell(
            "cd -- \(TMuxSessionHelper.shellQuote(repoDir.path)) && git branch existing-wt"
        )
        XCTAssertEqual(branchResult.status, 0, "git branch failed: \(branchResult.stderr)")

        let createExistingCmd = GitWorktreeHelper.createWorktreeCommand(
            repoPath: repoDir.path,
            branchName: "existing-wt"
        )
        let existingResult = try runShell(createExistingCmd)
        XCTAssertEqual(existingResult.status, 0, "createWorktreeCommand (existing branch) failed: \(existingResult.stderr)")
        let existingWorktreePath = try XCTUnwrap(GitWorktreeHelper.parseCreatedWorktreePath(from: existingResult.stdout))
        XCTAssertTrue(fm.fileExists(atPath: existingWorktreePath))
        XCTAssertTrue(existingWorktreePath.hasSuffix("demo-repo-wt-existing-wt"))

        // 3. Create a worktree with an explicit custom path and baseRef.
        let customPath = tempRoot.appendingPathComponent("custom-wt-dir", isDirectory: true).path
        let createCustomCmd = GitWorktreeHelper.createWorktreeCommand(
            repoPath: repoDir.path,
            branchName: "feat/from-head",
            worktreePath: customPath,
            baseRef: "HEAD"
        )
        let customResult = try runShell(createCustomCmd)
        XCTAssertEqual(customResult.status, 0, "createWorktreeCommand (custom + baseRef) failed: \(customResult.stderr)")
        let resolvedCustomPath = try XCTUnwrap(GitWorktreeHelper.parseCreatedWorktreePath(from: customResult.stdout))
        XCTAssertTrue(fm.fileExists(atPath: resolvedCustomPath))
        XCTAssertTrue(resolvedCustomPath.hasSuffix("custom-wt-dir"))

        // 4. List all worktrees and verify parsed metadata.
        let listCmd = GitWorktreeHelper.listWorktreesCommand(repoPath: repoDir.path)
        let listResult = try runShell(listCmd)
        XCTAssertEqual(listResult.status, 0, "listWorktreesCommand failed: \(listResult.stderr)")
        let listed = GitWorktreeHelper.parseWorktrees(from: listResult.stdout)
        XCTAssertEqual(listed.count, 4)

        let byPath = Dictionary(uniqueKeysWithValues: listed.map { ($0.path, $0) })
        XCTAssertEqual(byPath[newWorktreePath]?.branch, "feat/new-wt")
        XCTAssertEqual(byPath[existingWorktreePath]?.branch, "existing-wt")
        XCTAssertEqual(byPath[resolvedCustomPath]?.branch, "feat/from-head")
        XCTAssertNotNil(byPath[newWorktreePath]?.head)

        // 5. Verify non-git directory handling.
        let nonGitDir = tempRoot.appendingPathComponent("not-a-repo", isDirectory: true)
        try fm.createDirectory(at: nonGitDir, withIntermediateDirectories: true)

        let badCreate = try runShell(
            GitWorktreeHelper.createWorktreeCommand(repoPath: nonGitDir.path, branchName: "feat/fail")
        )
        XCTAssertNotEqual(badCreate.status, 0)
        XCTAssertTrue(badCreate.stderr.contains("Not a git repository"))

        let emptyList = try runShell(GitWorktreeHelper.listWorktreesCommand(repoPath: nonGitDir.path))
        XCTAssertEqual(emptyList.status, 0)
        XCTAssertEqual(GitWorktreeHelper.parseWorktrees(from: emptyList.stdout), [])
    }

    private func runShell(_ command: String) throws -> (status: Int32, stdout: String, stderr: String) {
        let proc = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", command]
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        try proc.run()
        proc.waitUntilExit()

        let stdout = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (proc.terminationStatus, stdout, stderr)
    }
    #endif
}
