import Foundation
import Store
import XCTest
@testable import TermApp

@MainActor
final class AgentArtifactsTests: XCTestCase {
    // MARK: - Markdown Plans Discovery & Priority Sorting

    func testDiscoverPlansCommandExcludesNoiseDirectoriesAndTargetsWorkingDir() {
        let cmd = AgentArtifactsHelper.discoverPlansCommand(in: "~/projects/ambertty")
        XCTAssertTrue(cmd.contains("node_modules"))
        XCTAssertTrue(cmd.contains(".git"))
        XCTAssertTrue(cmd.contains(".build"))
        XCTAssertTrue(cmd.contains("-iname '*.md'"))
        XCTAssertTrue(cmd.contains("projects/ambertty"))
    }

    func testParseDiscoveredPlansSortsByPriorityAndIgnoresExcludedDirs() {
        let raw = """
        1700000010|512|./notes.md
        1700000020|2048|./README.md
        1700000030|1024|./node_modules/pkg/README.md
        1700000040|4096|./.git/hooks/README.md
        1700000050|800|./.build/checkouts/foo/README.md
        1700000060|1500|./docs/architecture.md
        1700000070|900|./implementation_plan.md
        1700000080|700|./task.md
        1700000090|1100|./PLAN.md
        1700000100|1200|./walkthrough.md
        1700000080|700|./task.md
        """

        let plans = AgentArtifactsHelper.parseDiscoveredPlans(from: raw)
        let paths = plans.map(\.relativePath)

        XCTAssertEqual(
            paths,
            [
                "task.md",
                "implementation_plan.md",
                "walkthrough.md",
                "PLAN.md",
                "README.md",
                "docs/architecture.md",
                "notes.md",
            ]
        )
        XCTAssertTrue(plans[0].isKeyPlan)
        XCTAssertTrue(plans[4].isKeyPlan)
        XCTAssertFalse(plans[5].isKeyPlan)
        XCTAssertEqual(plans[0].sizeBytes, 700)
        XCTAssertEqual(plans[1].formattedSize, "900 B")
        XCTAssertEqual(plans[4].formattedSize, "2.0 KB")
    }

    func testParseDiscoveredPlansHandlesPlainPathsWithoutMetadata() {
        let raw = """
        ./docs/guide.md
        ./README.md
        ./task.md
        ../escape.md
        /etc/README.md
        """

        let plans = AgentArtifactsHelper.parseDiscoveredPlans(from: raw)
        XCTAssertEqual(plans.map(\.relativePath), ["task.md", "README.md", "docs/guide.md"])
    }

    func testReadFileCommandRejectsUnsafeRelativePaths() {
        XCTAssertNil(AgentArtifactsHelper.readFileCommand(in: "~/app", relativePath: "../secrets.md"))
        XCTAssertNil(AgentArtifactsHelper.readFileCommand(in: "~/app", relativePath: "/etc/passwd"))
        XCTAssertNil(AgentArtifactsHelper.readFileCommand(in: "~/app", relativePath: ""))

        let safe = AgentArtifactsHelper.readFileCommand(in: "~/app", relativePath: "docs/plan.md")
        XCTAssertNotNil(safe)
        XCTAssertTrue(safe?.contains("head -c") == true)
        XCTAssertTrue(safe?.contains("docs/plan.md") == true)
    }

    // MARK: - Listening Ports / Dev Server Parser

    func testParseDevServersFromLsofOutputDeduplicatesAndSorts() {
        let lsofOutput = """
        COMMAND   PID   USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
        sshd      101   root    3u  IPv4 0x1234      0t0  TCP *:22 (LISTEN)
        node     4210   dev    22u  IPv4 0x5678      0t0  TCP 127.0.0.1:5173 (LISTEN)
        node     4210   dev    23u  IPv6 0x5679      0t0  TCP [::1]:5173 (LISTEN)
        vite     4299   dev    24u  IPv4 0x5680      0t0  TCP 127.0.0.1:4173 (LISTEN)
        next-ser 4310   dev    25u  IPv4 0x5681      0t0  TCP *:3000 (LISTEN)
        postgres 1200   dev    10u  IPv4 0x5682      0t0  TCP 127.0.0.1:5432 (LISTEN)
        """

        let servers = AgentArtifactsHelper.parseDevServers(from: lsofOutput)

        XCTAssertEqual(servers.map(\.port), [3000, 4173, 5173, 5432])
        XCTAssertEqual(servers[0].urlString, "http://127.0.0.1:3000")
        XCTAssertEqual(servers[1].processName, "vite")
        XCTAssertTrue(servers[1].isLikelyDevServer)
        XCTAssertEqual(servers[2].processName, "node")
        XCTAssertFalse(servers[3].isLikelyDevServer)
    }

    func testParseDevServersFromSSOutputDeduplicatesAndSorts() {
        let ssOutput = """
        State   Recv-Q Send-Q Local Address:Port  Peer Address:Port Process
        LISTEN  0      128    0.0.0.0:22          0.0.0.0:*         users:(("sshd",pid=900,fd=3))
        LISTEN  0      511    127.0.0.1:8080      0.0.0.0:*         users:(("go",pid=2100,fd=7))
        LISTEN  0      511    [::1]:8080          [::]:*            users:(("go",pid=2100,fd=8))
        LISTEN  0      128    127.0.0.1:8000      0.0.0.0:*         users:(("uvicorn",pid=2200,fd=5))
        LISTEN  0      511    127.0.0.1:3000      0.0.0.0:*         users:(("node",pid=2300,fd=9))
        """

        let servers = AgentArtifactsHelper.parseDevServers(from: ssOutput)

        XCTAssertEqual(servers.map(\.port), [3000, 8000, 8080])
        XCTAssertEqual(servers.map(\.processName), ["node", "uvicorn", "go"])
        XCTAssertTrue(servers.allSatisfy(\.isLikelyDevServer))
    }

    // MARK: - Unified Diff Line Classification & Commit Builder

    func testClassifyDiffLineDistinguishesAdditionsDeletionsHunksHeadersAndContext() {
        XCTAssertEqual(AgentArtifactsHelper.classifyDiffLine("+let x = 42"), .added)
        XCTAssertEqual(AgentArtifactsHelper.classifyDiffLine("-let x = 41"), .removed)
        XCTAssertEqual(AgentArtifactsHelper.classifyDiffLine("@@ -12,4 +12,5 @@ func demo()"), .hunk)
        XCTAssertEqual(AgentArtifactsHelper.classifyDiffLine("+++ b/App/Foo.swift"), .header)
        XCTAssertEqual(AgentArtifactsHelper.classifyDiffLine("--- a/App/Foo.swift"), .header)
        XCTAssertEqual(AgentArtifactsHelper.classifyDiffLine("diff --git a/App/Foo.swift b/App/Foo.swift"), .header)
        XCTAssertEqual(AgentArtifactsHelper.classifyDiffLine("index 1234567..89abcdef 100644"), .header)
        XCTAssertEqual(AgentArtifactsHelper.classifyDiffLine(" let unchanged = true"), .context)
        XCTAssertEqual(AgentArtifactsHelper.classifyDiffLine(""), .context)
    }

    func testCommitCommandAppendsPushOnlyWhenRequested() {
        let commitOnly = AgentArtifactsHelper.commitCommand(in: "~/repo", message: "Update docs", push: false)
        XCTAssertTrue(commitOnly.contains("git add -A && git commit -m"))
        XCTAssertFalse(commitOnly.contains("git push"))

        let commitAndPush = AgentArtifactsHelper.commitCommand(in: "~/repo", message: "Update docs", push: true)
        XCTAssertTrue(commitAndPush.contains("git add -A && git commit -m"))
        XCTAssertTrue(commitAndPush.hasSuffix("&& git push"))
    }

    // MARK: - Recent Modified Files Parser

    func testParseRecentFilesMergesGitStatusWithFindMetadataAndFiltersHidden() {
        let output = """
        AMBER_FILES_GIT_BEGIN
         M App/Agents/AgentArtifactsView.swift
        ?? App/Agents/AgentArtifactsModel.swift
        ?? .env.local
        AMBER_FILES_GIT_END
        AMBER_FILES_FIND_BEGIN
        1700000500|4096|./App/Agents/AgentArtifactsView.swift
        1700000400|1024|./App/RootView.swift
        1700000600|256|./.hidden/secret.txt
        1700000700|2048|./node_modules/foo/index.js
        AMBER_FILES_FIND_END
        """

        let files = AgentArtifactsHelper.parseRecentFiles(from: output)

        XCTAssertEqual(
            files.map(\.relativePath),
            [
                "App/Agents/AgentArtifactsView.swift",
                "App/Agents/AgentArtifactsModel.swift",
                "App/RootView.swift",
            ]
        )
        XCTAssertEqual(files[0].gitStatusBadge, "M")
        XCTAssertEqual(files[0].sizeBytes, 4096)
        XCTAssertEqual(files[1].gitStatusBadge, "??")
        XCTAssertNil(files[2].gitStatusBadge)
    }

    // MARK: - Inline Image Preview Helpers

    func testIsImagePathMatchesSupportedExtensionsCaseInsensitively() {
        XCTAssertTrue(AgentArtifactsHelper.isImagePath("screenshots/home.png"))
        XCTAssertTrue(AgentArtifactsHelper.isImagePath("ASSETS/HERO.PNG"))
        XCTAssertTrue(AgentArtifactsHelper.isImagePath("photo.jpg"))
        XCTAssertTrue(AgentArtifactsHelper.isImagePath("photo.JpEg"))
        XCTAssertTrue(AgentArtifactsHelper.isImagePath("banner.webp"))
        XCTAssertTrue(AgentArtifactsHelper.isImagePath("demo.GIF"))
        XCTAssertTrue(AgentArtifactsHelper.isImagePath("capture.heic"))

        XCTAssertFalse(AgentArtifactsHelper.isImagePath("App/RootView.swift"))
        XCTAssertFalse(AgentArtifactsHelper.isImagePath("README.md"))
        XCTAssertFalse(AgentArtifactsHelper.isImagePath("icon.svg"))
        XCTAssertFalse(AgentArtifactsHelper.isImagePath("png"))
        XCTAssertFalse(AgentArtifactsHelper.isImagePath(""))
    }

    func testReadImageBase64CommandValidatesPathAndChecksMaxBytes() {
        XCTAssertNil(AgentArtifactsHelper.readImageBase64Command(workingDirectory: "~/app", relativePath: "../secret.png"))
        XCTAssertNil(AgentArtifactsHelper.readImageBase64Command(workingDirectory: "~/app", relativePath: "a/../../etc/passwd.png"))
        XCTAssertNil(AgentArtifactsHelper.readImageBase64Command(workingDirectory: "~/app", relativePath: "/tmp/image.png"))
        XCTAssertNil(AgentArtifactsHelper.readImageBase64Command(workingDirectory: "~/app", relativePath: ""))
        XCTAssertNil(AgentArtifactsHelper.readImageBase64Command(workingDirectory: "~/app", relativePath: "img.png\nrm -rf /"))

        let cmd = AgentArtifactsHelper.readImageBase64Command(
            workingDirectory: "~/projects/ambertty",
            relativePath: "docs/screenshot.png",
            maxBytes: 2_097_152
        )
        XCTAssertNotNil(cmd)
        XCTAssertTrue(cmd?.contains("2097152") == true)
        XCTAssertTrue(cmd?.contains("base64 < 'docs/screenshot.png'") == true)
        XCTAssertTrue(cmd?.contains("tr -d '\\r\\n'") == true)
    }

    // MARK: - Per-File Stage / Discard Command Builders

    func testCommitSelectedCommandStagesOnlySelectedPathsOrFallsBackToAll() {
        let subset = AgentArtifactsHelper.commitSelectedCommand(
            workingDirectory: "~/repo",
            paths: ["App/A.swift", "App/B.swift"],
            message: "Fix artifacts",
            push: false
        )
        XCTAssertNotNil(subset)
        XCTAssertTrue(subset?.contains("git add -- 'App/A.swift' 'App/B.swift' && git commit -m 'Fix artifacts'") == true)
        XCTAssertFalse(subset?.contains("git add -A") == true)
        XCTAssertFalse(subset?.contains("git push") == true)

        let subsetAndPush = AgentArtifactsHelper.commitSelectedCommand(
            workingDirectory: "~/repo",
            paths: ["App/A.swift"],
            message: "Ship fix",
            push: true
        )
        XCTAssertTrue(subsetAndPush?.hasSuffix("&& git push") == true)

        let stageAll = AgentArtifactsHelper.commitSelectedCommand(
            workingDirectory: "~/repo",
            paths: ["App/A.swift"],
            message: "All files",
            push: false,
            stageAll: true
        )
        XCTAssertTrue(stageAll?.contains("git add -A && git commit -m 'All files'") == true)

        XCTAssertNil(AgentArtifactsHelper.commitSelectedCommand(workingDirectory: "~/repo", paths: [], message: "Empty", push: false))
        XCTAssertNil(AgentArtifactsHelper.commitSelectedCommand(workingDirectory: "~/repo", paths: ["App/A.swift"], message: "   ", push: false))
        XCTAssertNil(AgentArtifactsHelper.commitSelectedCommand(workingDirectory: "~/repo", paths: ["../escape.swift"], message: "Bad", push: false))
    }

    func testDiscardFileCommandHandlesTrackedUntrackedAndRejectsUnsafePaths() {
        let tracked = AgentArtifactsHelper.discardFileCommand(
            workingDirectory: "~/repo",
            path: "App/Agents/AgentArtifactsView.swift",
            isUntracked: false
        )
        XCTAssertNotNil(tracked)
        XCTAssertTrue(tracked?.contains("git reset -q HEAD -- 'App/Agents/AgentArtifactsView.swift'") == true)
        XCTAssertTrue(tracked?.contains("git checkout -- 'App/Agents/AgentArtifactsView.swift'") == true)
        XCTAssertFalse(tracked?.contains("git clean") == true)

        let untracked = AgentArtifactsHelper.discardFileCommand(
            workingDirectory: "~/repo",
            path: "tmp/scratch.txt",
            isUntracked: true
        )
        XCTAssertNotNil(untracked)
        XCTAssertTrue(untracked?.contains("git clean -fd -- 'tmp/scratch.txt'") == true)
        XCTAssertFalse(untracked?.contains("git checkout") == true)

        XCTAssertNil(AgentArtifactsHelper.discardFileCommand(workingDirectory: "~/repo", path: "../outside.txt", isUntracked: true))
        XCTAssertNil(AgentArtifactsHelper.discardFileCommand(workingDirectory: "~/repo", path: "/etc/hosts", isUntracked: false))
        XCTAssertNil(AgentArtifactsHelper.discardFileCommand(workingDirectory: "~/repo", path: "", isUntracked: false))
    }

    // MARK: - Create PR Command & URL Parser

    func testCreatePRCommandBuildsQuotedGhCommandWithOptionalDraft() {
        let standard = AgentArtifactsHelper.createPRCommand(
            workingDirectory: "~/repo",
            title: "Add rich artifacts",
            body: "Supports inline images & PRs",
            isDraft: false
        )
        XCTAssertNotNil(standard)
        XCTAssertTrue(standard?.contains("gh pr create --title 'Add rich artifacts' --body 'Supports inline images & PRs'") == true)
        XCTAssertFalse(standard?.contains("--draft") == true)

        let draft = AgentArtifactsHelper.createPRCommand(
            workingDirectory: "~/repo",
            title: "WIP: Don't merge",
            body: "",
            isDraft: true
        )
        XCTAssertNotNil(draft)
        XCTAssertTrue(draft?.contains("gh pr create --title 'WIP: Don'\\''t merge' --body '' --draft") == true)

        XCTAssertNil(AgentArtifactsHelper.createPRCommand(workingDirectory: "~/repo", title: "   ", body: "body", isDraft: false))
    }

    func testParsePRURLExtractsGitHubPullRequestLink() {
        let clean = "https://github.com/peculiarengineer-mk/ambertty-private/pull/42\n"
        XCTAssertEqual(
            AgentArtifactsHelper.parsePRURL(from: clean),
            "https://github.com/peculiarengineer-mk/ambertty-private/pull/42"
        )

        let noisy = """
        Creating pull request for feat/rich-artifacts into main in owner/repo-name
        Warning: branch is ahead of origin
        https://github.com/owner/repo-name/pull/1234
        """
        XCTAssertEqual(
            AgentArtifactsHelper.parsePRURL(from: noisy),
            "https://github.com/owner/repo-name/pull/1234"
        )

        XCTAssertNil(AgentArtifactsHelper.parsePRURL(from: "https://github.com/owner/repo/issues/12"))
        XCTAssertNil(AgentArtifactsHelper.parsePRURL(from: "No PR created"))
    }

    // MARK: - Workspace Rules Discovery, Base64 Write & Deep-Link Focus Path

    func testParseDiscoveredPlansPinsAgentRulesFilesAboveRegularPlans() {
        let raw = """
        1700000100|512|./notes.md
        1700000200|2048|./README.md
        1700000300|700|./task.md
        1700000400|900|./implementation_plan.md
        1700000050|640|./AGENTS.md
        1700000040|820|./CLAUDE.md
        1700000030|400|./GEMINI.md
        1700000020|300|./.cursorrules
        """

        let plans = AgentArtifactsHelper.parseDiscoveredPlans(from: raw)
        XCTAssertEqual(
            plans.map(\.relativePath),
            [
                "task.md",
                "implementation_plan.md",
                "AGENTS.md",
                "GEMINI.md",
                "CLAUDE.md",
                ".cursorrules",
                "README.md",
                "notes.md",
            ]
        )

        XCTAssertFalse(plans[0].isAgentRulesFile)
        XCTAssertTrue(plans[0].isKeyPlan)
        XCTAssertFalse(plans[1].isAgentRulesFile)
        XCTAssertTrue(plans[1].isKeyPlan)
        XCTAssertTrue(plans[2].isAgentRulesFile)
        XCTAssertTrue(plans[3].isAgentRulesFile)
        XCTAssertTrue(plans[4].isAgentRulesFile)
        XCTAssertTrue(plans[5].isAgentRulesFile)
        XCTAssertFalse(plans[7].isAgentRulesFile)
        XCTAssertFalse(plans[7].isKeyPlan)
    }

    func testWriteFileBase64CommandEncodesUTF8RoundTripAndRejectsUnsafePaths() {
        let content = "# Rules\nUse `swift test` & never echo $SECRET or 'quotes'.\n"
        let cmd = AgentArtifactsHelper.writeFileBase64Command(
            workingDirectory: "~/projects/ambertty",
            relativePath: "CLAUDE.md",
            content: content
        )
        XCTAssertNotNil(cmd)
        let unwrapped = cmd ?? ""
        XCTAssertTrue(unwrapped.contains("(base64 -d 2>/dev/null || base64 -D) > 'CLAUDE.md'"))

        let expectedBase64 = Data(content.utf8).base64EncodedString()
        XCTAssertTrue(unwrapped.contains("printf %s '\(expectedBase64)'"))
        let decodedData = Data(base64Encoded: expectedBase64)
        XCTAssertEqual(decodedData.flatMap { String(data: $0, encoding: .utf8) }, content)

        // Subdirectory relative path is allowed
        XCTAssertNotNil(
            AgentArtifactsHelper.writeFileBase64Command(
                workingDirectory: "~/projects/ambertty",
                relativePath: "docs/agent-rules.md",
                content: "ok"
            )
        )

        // Unsafe paths are rejected
        XCTAssertNil(AgentArtifactsHelper.writeFileBase64Command(workingDirectory: "~/repo", relativePath: "../CLAUDE.md", content: "x"))
        XCTAssertNil(AgentArtifactsHelper.writeFileBase64Command(workingDirectory: "~/repo", relativePath: "docs/../../etc/passwd", content: "x"))
        XCTAssertNil(AgentArtifactsHelper.writeFileBase64Command(workingDirectory: "~/repo", relativePath: "/etc/passwd", content: "x"))
        XCTAssertNil(AgentArtifactsHelper.writeFileBase64Command(workingDirectory: "~/repo", relativePath: "", content: "x"))
        XCTAssertNil(AgentArtifactsHelper.writeFileBase64Command(workingDirectory: "~/repo", relativePath: "CLAUDE.md\0.txt", content: "x"))
        XCTAssertNil(AgentArtifactsHelper.writeFileBase64Command(workingDirectory: "~/repo", relativePath: "CLAUDE.md;rm -rf /", content: "x"))
        XCTAssertNil(AgentArtifactsHelper.writeFileBase64Command(workingDirectory: "~/repo", relativePath: "$(whoami).md", content: "x"))
    }

    func testNormalizeFocusPathStripsLineSuffixesAndWorkingDirectoryPrefix() {
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath("public/styles.css:8", workingDirectory: "/Users/dev/app"),
            "public/styles.css"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath("public/index.html:30-38", workingDirectory: "/Users/dev/app"),
            "public/index.html"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath("App/Agents/AgentArtifactsView.swift:42:10", workingDirectory: "~/repo"),
            "App/Agents/AgentArtifactsView.swift"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath("/Users/dev/app/public/styles.css:8", workingDirectory: "/Users/dev/app"),
            "public/styles.css"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath("/Users/dev/app/public/index.html:30-38", workingDirectory: "/Users/dev/app/"),
            "public/index.html"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath("~/repo/CLAUDE.md:1-12", workingDirectory: "~/repo"),
            "CLAUDE.md"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath("./src/main.ts:15", workingDirectory: "~/repo"),
            "src/main.ts"
        )
    }

    func testNormalizeFocusPathCrossMatchesTildeAndAbsoluteHomeDirectories() {
        // ~/ workingDirectory matching /Users/<any>/... and /home/<any>/...
        let macResolved = AgentArtifactsHelper.normalizeFocusPath(
            "/Users/alice/projects/term-app/App/Foo.swift",
            workingDirectory: "~/projects/term-app"
        )
        XCTAssertEqual(macResolved, "App/Foo.swift")
        XCTAssertNotNil(
            AgentArtifactsHelper.readFileCommand(in: "~/projects/term-app", relativePath: macResolved)
        )

        let linuxResolved = AgentArtifactsHelper.normalizeFocusPath(
            "/home/ubuntu/projects/term-app/App/Networking/ReconnectCoordinator.swift:42:10",
            workingDirectory: "~/projects/term-app/"
        )
        XCTAssertEqual(linuxResolved, "App/Networking/ReconnectCoordinator.swift")
        XCTAssertNotNil(
            AgentArtifactsHelper.readFileCommand(in: "~/projects/term-app", relativePath: linuxResolved)
        )

        // file:// URI with tilde workingDirectory
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(
                "file:///Users/alice/projects/term-app/AppTests/ReconnectCoordinatorTests.swift:12-28",
                workingDirectory: "~/projects/term-app"
            ),
            "AppTests/ReconnectCoordinatorTests.swift"
        )

        // Absolute workingDirectory matching ~/... paths
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(
                "~/projects/term-app/App/Foo.swift",
                workingDirectory: "/Users/alice/projects/term-app"
            ),
            "App/Foo.swift"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(
                "~/projects/term-app/src/main.rs:8",
                workingDirectory: "/home/ubuntu/projects/term-app/"
            ),
            "src/main.rs"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(
                "~/projects/term-app/Makefile",
                workingDirectory: "/root/projects/term-app"
            ),
            "Makefile"
        )

        // $HOME workingDirectory matching /Users/<any>/...
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(
                "/Users/alice/projects/term-app/App/Foo.swift",
                workingDirectory: "$HOME/projects/term-app"
            ),
            "App/Foo.swift"
        )

        // Home root equivalence (~ <-> /Users/<any>)
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath("/Users/alice/notes.md", workingDirectory: "~"),
            "notes.md"
        )
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath("~/notes.md", workingDirectory: "/Users/alice"),
            "notes.md"
        )

        // Must NOT match partial sibling directory names or unrelated directories
        let siblingMismatch = AgentArtifactsHelper.normalizeFocusPath(
            "/Users/alice/projects/term-app-v2/App/Foo.swift",
            workingDirectory: "~/projects/term-app"
        )
        XCTAssertEqual(siblingMismatch, "/Users/alice/projects/term-app-v2/App/Foo.swift")
        XCTAssertNil(
            AgentArtifactsHelper.readFileCommand(in: "~/projects/term-app", relativePath: siblingMismatch)
        )

        // Must NOT conflate two different concrete users when neither side is ~/ or $HOME
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(
                "/Users/bob/projects/term-app/App/Foo.swift",
                workingDirectory: "/Users/alice/projects/term-app"
            ),
            "/Users/bob/projects/term-app/App/Foo.swift"
        )

        // Unrelated system absolute paths remain untouched and rejected by readFileCommand
        let etcPath = AgentArtifactsHelper.normalizeFocusPath("/etc/passwd", workingDirectory: "~/projects/term-app")
        XCTAssertEqual(etcPath, "/etc/passwd")
        XCTAssertNil(AgentArtifactsHelper.readFileCommand(in: "~/projects/term-app", relativePath: etcPath))
    }

    func testShouldWaitForDiffsBeforeFocusDistinguishesWorkspaceFilesFromExternalArtifacts() {
        // Workspace paths wait for loadDiffs so modified Git files open on the Diffs tab
        XCTAssertTrue(
            AgentArtifactsHelper.shouldWaitForDiffsBeforeFocus(
                rawPath: "App/Networking/ReconnectCoordinator.swift",
                workingDirectory: "~/projects/term-app"
            )
        )
        XCTAssertTrue(
            AgentArtifactsHelper.shouldWaitForDiffsBeforeFocus(
                rawPath: "/Users/alice/projects/term-app/App/Foo.swift:12",
                workingDirectory: "~/projects/term-app"
            )
        )
        XCTAssertTrue(
            AgentArtifactsHelper.shouldWaitForDiffsBeforeFocus(
                rawPath: "README.md",
                workingDirectory: "~/projects/term-app"
            )
        )

        // External brain and Claude plan artifacts open immediately without waiting for Git diffs
        XCTAssertFalse(
            AgentArtifactsHelper.shouldWaitForDiffsBeforeFocus(
                rawPath: "~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/plan.md",
                workingDirectory: "~/projects/term-app"
            )
        )
        XCTAssertFalse(
            AgentArtifactsHelper.shouldWaitForDiffsBeforeFocus(
                rawPath: "/Users/alice/.gemini/antigravity/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/mockup.png",
                workingDirectory: "~/projects/term-app"
            )
        )
        XCTAssertFalse(
            AgentArtifactsHelper.shouldWaitForDiffsBeforeFocus(
                rawPath: "~/.claude/plans/refactor-auth.md",
                workingDirectory: "~/projects/term-app"
            )
        )
        XCTAssertFalse(
            AgentArtifactsHelper.shouldWaitForDiffsBeforeFocus(
                rawPath: "   ",
                workingDirectory: "~/projects/term-app"
            )
        )
    }
}
