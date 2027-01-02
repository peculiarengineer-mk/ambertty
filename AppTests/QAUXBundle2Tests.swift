import Foundation
import SSHKit
import Store
import XCTest
@testable import TermApp

@MainActor
final class QAUXBundle2Tests: XCTestCase {
    // MARK: - P0-5: ListeningPortsHelper (+c 0, System Daemon Denylist & Ephemeral Port Filtering)

    func testListListeningPortsCommandPassesFullProcessNameFlagToLsof() {
        let cmd = ListeningPortsHelper.listListeningPortsCommand()
        XCTAssertTrue(cmd.contains("lsof +c 0 -nP -iTCP -sTCP:LISTEN"))
        XCTAssertTrue(cmd.contains("ss -tlnp"))
        XCTAssertTrue(cmd.contains("netstat -tln"))
    }

    func testListeningPortsHelperExcludesMacOSDesktopAndDatabaseDaemonsAndEphemeralPorts() {
        // macOS ControlCenter / AirPlay on :5000 & :7000 (both full +c 0 and legacy 9-char lsof names)
        XCTAssertFalse(ListeningPortsHelper.isLikelyDevServer(port: 5000, processName: "ControlCenter"))
        XCTAssertFalse(ListeningPortsHelper.isLikelyDevServer(port: 5000, processName: "ControlCe"))
        XCTAssertFalse(ListeningPortsHelper.isLikelyDevServer(port: 7000, processName: "ControlCenter"))
        XCTAssertFalse(ListeningPortsHelper.isLikelyDevServer(port: 7000, processName: "ControlCe"))

        // Continuity / AirPlay / System / Audio / Desktop / DB daemons even on common dev ports
        let deniedDaemons = [
            "rapportd",
            "sharingd",
            "airplayxpchelper",
            "mDNSResponder",
            "SteelSeries",
            "SteelSeriesGG",
            "SteelSeri",
            "gg",
            "sonar",
            "Raycast",
            "Figma",
            "Spotify",
            "Dropbox",
            "Syncthing",
            "postgres",
            "postgresd",
            "mysqld",
            "mariadbd",
            "redis-server",
            "memcached",
            "mongod",
            "sshd",
            "cupsd",
            "tailscaled",
            "ollama",
            "bluetoothd",
            "WiFiAgent",
        ]
        for daemon in deniedDaemons {
            XCTAssertFalse(
                ListeningPortsHelper.isLikelyDevServer(port: 5000, processName: daemon),
                "Expected \(daemon) on :5000 to be excluded from likely dev servers"
            )
            XCTAssertFalse(
                ListeningPortsHelper.isLikelyDevServer(port: 8080, processName: daemon),
                "Expected \(daemon) on :8080 to be excluded from likely dev servers"
            )
        }

        // Ephemeral ports (>= 49152) must never be flagged as dev servers, even for node/python/rapportd
        XCTAssertFalse(ListeningPortsHelper.isLikelyDevServer(port: 49152, processName: "node"))
        XCTAssertFalse(ListeningPortsHelper.isLikelyDevServer(port: 49174, processName: "rapportd"))
        XCTAssertFalse(ListeningPortsHelper.isLikelyDevServer(port: 55120, processName: "python3"))
        XCTAssertFalse(ListeningPortsHelper.isLikelyDevServer(port: 61000, processName: "vite"))

        // Electron "stable" / "Code Helper" / "Cursor Helper": excluded on random IPC ports, allowed on standard web dev ports
        for helper in ["stable", "Code Helper", "Code Helper (Plugin)", "Cursor Helper"] {
            XCTAssertFalse(
                ListeningPortsHelper.isLikelyDevServer(port: 9277, processName: helper),
                "Expected \(helper) on non-dev port :9277 to be excluded"
            )
            XCTAssertFalse(
                ListeningPortsHelper.isLikelyDevServer(port: 49174, processName: helper),
                "Expected \(helper) on ephemeral port :49174 to be excluded"
            )
            XCTAssertTrue(
                ListeningPortsHelper.isLikelyDevServer(port: 3000, processName: helper),
                "Expected \(helper) on standard web dev port :3000 to be allowed"
            )
            XCTAssertTrue(
                ListeningPortsHelper.isLikelyDevServer(port: 5173, processName: helper),
                "Expected \(helper) on standard web dev port :5173 to be allowed"
            )
        }

        // Real dev servers remain detected
        XCTAssertTrue(ListeningPortsHelper.isLikelyDevServer(port: 3000, processName: "node"))
        XCTAssertTrue(ListeningPortsHelper.isLikelyDevServer(port: 5173, processName: "vite"))
        XCTAssertTrue(ListeningPortsHelper.isLikelyDevServer(port: 5000, processName: "python3"))
        XCTAssertTrue(ListeningPortsHelper.isLikelyDevServer(port: 8000, processName: "uvicorn"))
    }

    func testModelPreviewPartitioningSeparatesDevServersFromOtherListeningPortsAndBadgeCount() {
        let lsofPlusC0Output = """
        COMMAND                   PID   USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
        ControlCenter             412  alice   10u  IPv4 0x1111      0t0  TCP *:5000 (LISTEN)
        ControlCenter             412  alice   11u  IPv4 0x1112      0t0  TCP *:7000 (LISTEN)
        rapportd                  558  alice   12u  IPv4 0x1113      0t0  TCP *:49174 (LISTEN)
        SteelSeriesGG            6961  alice   17u  IPv4 0x1114      0t0  TCP 127.0.0.1:6327 (LISTEN)
        Code\\x20Helper\\x20(Plugin) 7100 alice 20u IPv4 0x1115      0t0  TCP 127.0.0.1:38123 (LISTEN)
        stable                    569  alice   44u  IPv4 0x1116      0t0  TCP 127.0.0.1:9277 (LISTEN)
        postgres                 1200  alice   10u  IPv4 0x1117      0t0  TCP 127.0.0.1:5432 (LISTEN)
        node                     8200  alice   22u  IPv4 0x1118      0t0  TCP 127.0.0.1:3000 (LISTEN)
        vite                     8205  alice   23u  IPv4 0x1119      0t0  TCP 127.0.0.1:4173 (LISTEN)
        """

        let model = AgentArtifactsModel(workingDirectory: "~/projects/ambertty")
        model.applyListeningPortsOutput(lsofPlusC0Output)

        XCTAssertEqual(model.devServers.map(\.port), [3000, 4173])
        XCTAssertTrue(model.devServers.allSatisfy(\.isLikelyDevServer))
        XCTAssertEqual(model.badgeCount(for: .preview), 2)

        XCTAssertEqual(model.otherListeningPorts.map(\.port), [5000, 5432, 6327, 7000, 9277, 38123, 49174])
        XCTAssertTrue(model.otherListeningPorts.allSatisfy { !$0.isLikelyDevServer })
        XCTAssertEqual(
            model.otherListeningPorts.first(where: { $0.port == 38123 })?.processName,
            "Code Helper (Plugin)"
        )
        XCTAssertEqual(
            model.otherListeningPorts.first(where: { $0.port == 5000 })?.processName,
            "ControlCenter"
        )

        // When only system daemons are listening, primary devServers and Preview badge count are 0
        let daemonsOnly = """
        COMMAND        PID  USER  FD  TYPE DEVICE SIZE/OFF NODE NAME
        ControlCenter  412 alice 10u  IPv4 0x1111      0t0  TCP *:5000 (LISTEN)
        rapportd       558 alice 12u  IPv4 0x1113      0t0  TCP *:49174 (LISTEN)
        """
        model.applyListeningPortsOutput(daemonsOnly)
        XCTAssertTrue(model.devServers.isEmpty)
        XCTAssertEqual(model.badgeCount(for: .preview), 0)
        XCTAssertEqual(model.otherListeningPorts.map(\.port), [5000, 49174])
    }

    func testPortFormattingAndActivePortForwardReuse() {
        XCTAssertEqual(ListeningPortsHelper.formatPort(5000), "5000")
        XCTAssertEqual(ListeningPortsHelper.formatPort(49174), "49174")
        XCTAssertEqual(ListeningPortsHelper.formatPortBadge(5000), ":5000")
        XCTAssertEqual(ListeningPortsHelper.formatPortBadge(49174), ":49174")
        XCTAssertEqual(AgentArtifactsHelper.formatPortBadge(5000), ":5000")
        XCTAssertEqual(AgentArtifactsHelper.formatPortBadge(49174), ":49174")
        XCTAssertFalse(AgentArtifactsHelper.formatPortBadge(49174).contains(","))

        let server = DetectedDevServer(port: 49174, processName: "Custom")
        XCTAssertEqual(server.urlString, "http://127.0.0.1:49174")
        XCTAssertFalse(server.urlString.contains(","))

        let nonLoopbackForward = ActivePortForward(
            rule: PortForwardRule(name: "Remote DB", localPort: 0, remoteHost: "10.0.0.12", remotePort: 5173),
            boundLocalPort: 52100
        )
        let loopbackForward = ActivePortForward(
            rule: PortForwardRule(name: "Vite :5173", localPort: 0, remoteHost: "127.0.0.1", remotePort: 5173),
            boundLocalPort: 52101
        )
        let ipv6LoopbackForward = ActivePortForward(
            rule: PortForwardRule(name: "Next :3000", localPort: 0, remoteHost: "::1", remotePort: 3000),
            boundLocalPort: 52102
        )

        let forwards = [nonLoopbackForward, loopbackForward, ipv6LoopbackForward]
        XCTAssertEqual(
            AgentArtifactsHelper.matchingActiveLocalForward(forRemotePort: 5173, in: forwards)?.boundLocalPort,
            52101
        )
        XCTAssertEqual(
            AgentArtifactsHelper.matchingActiveLocalForward(forRemotePort: 3000, in: forwards)?.boundLocalPort,
            52102
        )
        XCTAssertNil(
            AgentArtifactsHelper.matchingActiveLocalForward(forRemotePort: 8080, in: forwards)
        )
    }

    // MARK: - P0-4: Safe Rules/Markdown Creation Guard & 128 KB Truncation Corruption Protection

    func testSafeMarkdownCreationGuardsExistingFilesAndNormalizesCustomPaths() {
        let rootCmd = AgentArtifactsHelper.createFileIfMissingBase64Command(
            workingDirectory: "~/projects/ambertty",
            relativePath: "CLAUDE.md",
            content: "# Rules\n"
        )
        XCTAssertNotNil(rootCmd)
        XCTAssertTrue(rootCmd?.contains("if [ -e 'CLAUDE.md' ]; then exit 42; fi") == true)
        XCTAssertFalse(rootCmd?.contains("mkdir -p") == true)

        // Nested custom markdown path auto-appends .md and creates parent directory only after [ -e ] check
        XCTAssertEqual(AgentArtifactsHelper.normalizeNewMarkdownPath("docs/architecture"), "docs/architecture.md")
        XCTAssertEqual(AgentArtifactsHelper.normalizeNewMarkdownPath("./docs/spec.markdown"), "docs/spec.markdown")
        XCTAssertEqual(AgentArtifactsHelper.normalizeNewMarkdownPath(".cursorrules"), ".cursorrules")

        let nestedCmd = AgentArtifactsHelper.createFileIfMissingBase64Command(
            workingDirectory: "~/projects/ambertty",
            relativePath: "docs/architecture",
            content: "# Architecture\n"
        )
        XCTAssertNotNil(nestedCmd)
        XCTAssertTrue(nestedCmd?.contains("if [ -e 'docs/architecture.md' ]; then exit 42; fi") == true)
        XCTAssertTrue(nestedCmd?.contains("mkdir -p -- 'docs'") == true)

        // Unsafe custom paths are rejected
        for unsafe in ["", "../CLAUDE.md", "/etc/passwd", "~/CLAUDE.md", ".git/config.md", "node_modules/a.md", "bad;rm -rf /"] {
            XCTAssertNil(AgentArtifactsHelper.normalizeNewMarkdownPath(unsafe), "Expected \(unsafe) to be rejected")
            XCTAssertNil(
                AgentArtifactsHelper.createFileIfMissingBase64Command(
                    workingDirectory: "~/repo",
                    relativePath: unsafe,
                    content: "x"
                )
            )
        }

        // Menu options switch between "Open ..." and "Create ..." based on discovered workspace plans
        let existingClaude = ArtifactPlanDocument(
            relativePath: "CLAUDE.md",
            fileName: "CLAUDE.md",
            priorityRank: 10,
            modifiedEpoch: 1700000100,
            sizeBytes: 1200,
            source: .workspace
        )
        let options = AgentArtifactsHelper.newDocumentOptions(for: "claude", existingPlans: [existingClaude])
        let claudeOption = options.first(where: { $0.filename == "CLAUDE.md" })
        let planOption = options.first(where: { $0.filename == "PLAN.md" })
        XCTAssertEqual(claudeOption?.existsInWorkspace, true)
        XCTAssertEqual(claudeOption?.title, "Open Claude Rules (CLAUDE.md)")
        XCTAssertEqual(planOption?.existsInWorkspace, false)
        XCTAssertEqual(planOption?.title, "Create Plan (PLAN.md)")
    }

    func testTruncationDetectionAt128KBCapBlocksCorruptingSave() async {
        let underCap = String(repeating: "a", count: 131_071)
        let exactCap = String(repeating: "a", count: 131_072)

        XCTAssertFalse(AgentArtifactsHelper.isPreviewTruncated(content: underCap, reportedSizeBytes: 131_071))
        XCTAssertTrue(AgentArtifactsHelper.isPreviewTruncated(content: exactCap, reportedSizeBytes: 0))
        XCTAssertTrue(AgentArtifactsHelper.isPreviewTruncated(content: "short preview", reportedSizeBytes: 200_000))

        let largeDoc = ArtifactPlanDocument(
            relativePath: "docs/huge-spec.md",
            fileName: "huge-spec.md",
            priorityRank: 21,
            modifiedEpoch: 1700000500,
            sizeBytes: 250_000,
            source: .workspace
        )
        let model = AgentArtifactsModel(workingDirectory: "~/projects/ambertty")
        model.selectedPlan = largeDoc
        model.isSelectedPlanTruncated = true

        let host = Host(label: "Test", hostname: "127.0.0.1", port: 22, username: "alice")
        let sessionManager = SessionManager()
        let target = AgentHostTarget(host: host, sessionManager: sessionManager, allHosts: [host])

        let didSave = await model.savePlan(largeDoc, content: "truncated edit", using: target)
        XCTAssertFalse(didSave)
        XCTAssertNotNil(model.savePlanError)
        XCTAssertTrue(model.savePlanError?.contains("128 KB") == true)
    }

    // MARK: - P1-1: Partial Git Commit Pathspecs & Staged File Discard

    func testCommitSelectedCommandPassesPathspecsToGitCommitSoPreStagedFilesAreExcluded() {
        let partial = AgentArtifactsHelper.commitSelectedCommand(
            workingDirectory: "~/projects/ambertty",
            paths: ["App/A.swift", "App/Sub Dir/B.swift"],
            message: "Fix selected files only",
            push: false,
            stageAll: false
        )
        XCTAssertNotNil(partial)
        XCTAssertTrue(
            partial?.contains(
                "git add -- 'App/A.swift' 'App/Sub Dir/B.swift' && git commit -m 'Fix selected files only' -- 'App/A.swift' 'App/Sub Dir/B.swift'"
            ) == true
        )

        let partialWithPush = AgentArtifactsHelper.commitSelectedCommand(
            workingDirectory: "~/projects/ambertty",
            paths: ["App/A.swift"],
            message: "Fix & push",
            push: true,
            stageAll: false
        )
        XCTAssertTrue(
            partialWithPush?.hasSuffix("git commit -m 'Fix & push' -- 'App/A.swift' && git push") == true
        )

        let fullCommit = AgentArtifactsHelper.commitSelectedCommand(
            workingDirectory: "~/projects/ambertty",
            paths: ["App/A.swift"],
            message: "Commit all",
            push: false,
            stageAll: true
        )
        XCTAssertTrue(fullCommit?.contains("git add -A && git commit -m 'Commit all'") == true)
        XCTAssertFalse(fullCommit?.contains("-- 'App/A.swift'") == true)
    }

    func testDiscardFileCommandDelegatesToGitDiffHelperForStagedModificationsNewFilesAndUntrackedDirs() {
        let stagedTracked = AgentArtifactsHelper.discardFileCommand(
            workingDirectory: "~/projects/ambertty",
            path: "App/StagedFile.swift",
            isUntracked: false
        )
        XCTAssertNotNil(stagedTracked)
        // Must reset index first, checkout if tracked in HEAD, or rm -rf if newly staged ('A ')
        XCTAssertTrue(stagedTracked?.contains("git reset -q HEAD -- 'App/StagedFile.swift'") == true)
        XCTAssertTrue(stagedTracked?.contains("git ls-files --error-unmatch -- 'App/StagedFile.swift'") == true)
        XCTAssertTrue(stagedTracked?.contains("git checkout -- 'App/StagedFile.swift'") == true)
        XCTAssertTrue(stagedTracked?.contains("rm -rf -- 'App/StagedFile.swift'") == true)
        XCTAssertTrue(stagedTracked?.contains("git rm --cached -q -f -- 'App/StagedFile.swift'") == true)

        let untrackedDir = AgentArtifactsHelper.discardFileCommand(
            workingDirectory: "~/projects/ambertty",
            path: "scratch_dir/",
            isUntracked: true
        )
        XCTAssertNotNil(untrackedDir)
        XCTAssertTrue(untrackedDir?.contains("git clean -fd -- 'scratch_dir/'") == true)

        XCTAssertNil(AgentArtifactsHelper.discardFileCommand(workingDirectory: "~/repo", path: "../escape", isUntracked: false))
        XCTAssertNil(AgentArtifactsHelper.discardFileCommand(workingDirectory: "~/repo", path: "/etc/passwd", isUntracked: true))
        XCTAssertNil(AgentArtifactsHelper.discardFileCommand(workingDirectory: "~/repo", path: "", isUntracked: false))
    }

    // MARK: - P1-2: Create PR Auto-Push, gh Pre-Flight & Agent Fallback Prompt

    func testCreatePRCommandSupportsPushBranchFirstAndPreflightParsing() {
        let pushAndCreate = AgentArtifactsHelper.createPRCommand(
            workingDirectory: "~/projects/ambertty",
            title: "Fix preview filtering",
            body: "Removes system daemon noise",
            isDraft: true,
            pushBranchFirst: true
        )
        XCTAssertNotNil(pushAndCreate)
        XCTAssertTrue(
            pushAndCreate?.contains(
                "git push -u origin HEAD && gh pr create --title 'Fix preview filtering' --body 'Removes system daemon noise' --draft"
            ) == true
        )

        let withoutPush = AgentArtifactsHelper.createPRCommand(
            workingDirectory: "~/projects/ambertty",
            title: "Already pushed",
            body: "",
            isDraft: false,
            pushBranchFirst: false
        )
        XCTAssertNotNil(withoutPush)
        XCTAssertFalse(withoutPush?.contains("git push -u origin HEAD") == true)
        XCTAssertTrue(withoutPush?.contains("gh pr create --title 'Already pushed' --body ''") == true)

        let preflightCmd = AgentArtifactsHelper.prPreflightCommand(in: "~/projects/ambertty")
        XCTAssertTrue(preflightCmd.contains("command -v gh"))
        XCTAssertTrue(preflightCmd.contains("gh auth status"))
        XCTAssertTrue(preflightCmd.contains("git status --porcelain=v1"))

        let authedDirty = AgentArtifactsHelper.parsePRPreflight(
            from: """
            AMBER_PR_GH:1
            AMBER_PR_AUTH:1
            AMBER_PR_BRANCH:fix/ux-bundle-2
            AMBER_PR_DIRTY:3
            """
        )
        XCTAssertTrue(authedDirty.isGhInstalled)
        XCTAssertTrue(authedDirty.isGhAuthenticated)
        XCTAssertTrue(authedDirty.canCreatePRDirectly)
        XCTAssertFalse(authedDirty.needsAgentFallback)
        XCTAssertEqual(authedDirty.branchName, "fix/ux-bundle-2")
        XCTAssertEqual(authedDirty.uncommittedFileCount, 3)

        let missingGh = AgentArtifactsHelper.parsePRPreflight(
            from: """
            AMBER_PR_GH:0
            AMBER_PR_AUTH:0
            AMBER_PR_BRANCH:feat/demo
            AMBER_PR_DIRTY:0
            """
        )
        XCTAssertFalse(missingGh.isGhInstalled)
        XCTAssertFalse(missingGh.canCreatePRDirectly)
        XCTAssertTrue(missingGh.needsAgentFallback)

        let fallbackPrompt = AgentArtifactsHelper.formatCreatePRFallbackPrompt(
            branch: "feat/demo",
            title: "Add demo flow",
            body: "Summary of changes",
            isDraft: true,
            uncommittedFileCount: 2
        )
        XCTAssertTrue(fallbackPrompt.contains("`feat/demo`"))
        XCTAssertTrue(fallbackPrompt.contains("draft pull request"))
        XCTAssertTrue(fallbackPrompt.contains("2 uncommitted files"))
        XCTAssertTrue(fallbackPrompt.contains("PR Title: Add demo flow"))
    }

    // MARK: - P2-1: Ranked 80-File Discovery & Plans/Files Filtering

    func testListRecentFilesRanksBefore80ItemCapAndFiltersPlansAndFiles() {
        let cmd = AgentArtifactsHelper.listRecentFilesCommand(in: "~/projects/ambertty")
        XCTAssertTrue(cmd.contains("git -c core.quotepath=false log -n 5 --name-only"))
        XCTAssertTrue(cmd.contains("sort -t'|' -k1,1nr"))
        XCTAssertTrue(cmd.contains("head -n 80"))
        XCTAssertFalse(cmd.contains("-print 2>/dev/null | head -n 60"))

        let plans = [
            ArtifactPlanDocument(
                relativePath: "CLAUDE.md",
                fileName: "CLAUDE.md",
                priorityRank: 10,
                modifiedEpoch: 100,
                sizeBytes: 400
            ),
            ArtifactPlanDocument(
                relativePath: "docs/architecture.md",
                fileName: "architecture.md",
                priorityRank: 21,
                modifiedEpoch: 200,
                sizeBytes: 1200
            ),
        ]
        XCTAssertEqual(AgentArtifactsHelper.filterPlans(plans, query: "  ").count, 2)
        XCTAssertEqual(AgentArtifactsHelper.filterPlans(plans, query: "ARCH").map(\.relativePath), ["docs/architecture.md"])

        let files = [
            ArtifactModifiedFile(
                relativePath: "App/Vibe/DevServerPreviewSheet.swift",
                fileName: "DevServerPreviewSheet.swift",
                sizeBytes: 4000,
                gitStatusBadge: "M",
                modifiedEpoch: 300
            ),
            ArtifactModifiedFile(
                relativePath: "Packages/Store/Sources/Store/Vibe/ListeningPortsHelper.swift",
                fileName: "ListeningPortsHelper.swift",
                sizeBytes: 5000,
                gitStatusBadge: nil,
                modifiedEpoch: 250
            ),
        ]
        XCTAssertEqual(AgentArtifactsHelper.filterFiles(files, query: "").count, 2)
        XCTAssertEqual(
            AgentArtifactsHelper.filterFiles(files, query: "listening").map(\.fileName),
            ["ListeningPortsHelper.swift"]
        )
    }
}
