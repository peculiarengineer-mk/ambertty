import Foundation
import Store
import XCTest
@testable import TermApp

@MainActor
final class AgentArtifactsDiscoveryTests: XCTestCase {
    // MARK: - Antigravity Brain & Claude Plans Parsing & Ranking

    func testParseDiscoveredPlansParsesBrainAndClaudePlansAheadOfWorkspaceDocsAndRules() {
        let raw = """
        1700000100|512|./notes.md
        1700000200|820|./CLAUDE.md
        1700000250|640|./AGENTS.md
        1700000300|400|./GEMINI.md
        1700000350|1100|./PLAN.md
        1700000400|900|./implementation_plan.md
        BRAIN|1700000700|1400|~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/walkthrough.md
        CLAUDE_PLAN|1700000800|950|~/.claude/plans/refactor-auth.md
        BRAIN|1700000900|2100|~/.gemini/antigravity/brain/conv-42/implementation_plan.md
        BRAIN|1700000950|500|~/.gemini/antigravity-cli/brain/conv-42/.system_generated/secret.md
        BRAIN|1700000960|500|~/.gemini/antigravity-cli/brain/conv-42/implementation_plan.md.resolved
        CLAUDE_PLAN|1700000970|500|~/.claude/plans/../secrets.md
        """

        let plans = AgentArtifactsHelper.parseDiscoveredPlans(from: raw, agentSlug: "agy")
        XCTAssertEqual(
            plans.map(\.accessPath),
            [
                "~/.gemini/antigravity/brain/conv-42/implementation_plan.md",
                "~/.claude/plans/refactor-auth.md",
                "~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/walkthrough.md",
                "implementation_plan.md",
                "PLAN.md",
                "GEMINI.md",
                "AGENTS.md",
                "CLAUDE.md",
                "notes.md",
            ]
        )

        XCTAssertEqual(plans[0].source, .antigravityBrain)
        XCTAssertEqual(plans[0].externalAbsolutePath, "~/.gemini/antigravity/brain/conv-42/implementation_plan.md")
        XCTAssertTrue(plans[0].isExternalArtifact)
        XCTAssertFalse(plans[0].isAgentRulesFile)
        XCTAssertEqual(plans[0].displaySubtitle, "Antigravity · conv-42")

        XCTAssertEqual(plans[1].source, .claudePlans)
        XCTAssertEqual(plans[1].externalAbsolutePath, "~/.claude/plans/refactor-auth.md")
        XCTAssertEqual(plans[1].displaySubtitle, "~/.claude/plans")

        XCTAssertEqual(plans[2].source, .antigravityBrain)
        XCTAssertEqual(plans[2].displaySubtitle, "Antigravity · 31735e9d")

        XCTAssertEqual(plans[3].source, .workspace)
        XCTAssertNil(plans[3].externalAbsolutePath)
        XCTAssertTrue(plans[3].isKeyPlan)

        XCTAssertTrue(plans[5].isAgentRulesFile)
        XCTAssertEqual(plans[5].fileName, "GEMINI.md")
    }

    // MARK: - External Artifact Path Security Validator

    func testIsAllowedExternalArtifactPathAllowsOnlySafeBrainAndClaudePlanPaths() {
        // Allowed paths
        XCTAssertTrue(
            AgentArtifactsHelper.isAllowedExternalArtifactPath(
                "~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/implementation_plan.md"
            )
        )
        XCTAssertTrue(
            AgentArtifactsHelper.isAllowedExternalArtifactPath(
                "~/.gemini/antigravity/brain/session-1/mockup.png"
            )
        )
        XCTAssertTrue(
            AgentArtifactsHelper.isAllowedExternalArtifactPath(
                "~/.claude/plans/tidy-river-otter.md"
            )
        )
        XCTAssertTrue(
            AgentArtifactsHelper.isAllowedExternalArtifactPath(
                "~/.claude/plans/My Plan 2026.markdown"
            )
        )

        // Rejected: disallowed roots & traversal
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("/etc/passwd"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.ssh/id_rsa"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.gemini/settings.json"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/settings.json"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/plans/"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/plans/../settings.json"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.gemini/antigravity-cli/brain/conv-1/../../secrets.md"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("implementation_plan.md"))

        // Rejected: internal folders & resolved backups
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.gemini/antigravity-cli/brain/conv-1/.system_generated/logs/transcript.md"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.gemini/antigravity-cli/brain/conv-1/.user_uploaded/photo.png"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.gemini/antigravity-cli/brain/conv-1/scratch/notes.md"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.gemini/antigravity-cli/brain/conv-1/.resolved/plan.md"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.gemini/antigravity-cli/brain/conv-1/plan.md.resolved"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.gemini/antigravity-cli/brain/conv-1/plan.md.resolved.0"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/plans/.hidden.md"))

        // Rejected: shell injection & control characters
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/plans/plan.md;rm -rf /"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/plans/$(whoami).md"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/plans/`id`.md"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/plans/plan.md|cat /etc/passwd"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/plans/plan.md\nrm -rf /"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/plans/plan.md\0.txt"))
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.claude/plans/a'b.md"))
    }

    // MARK: - Read / Write / Image Commands for Workspace & External Artifacts

    func testReadWriteAndImageCommandsSupportWorkspaceAndAllowedExternalPaths() {
        let brainPlan = "~/.gemini/antigravity-cli/brain/conv-1/implementation_plan.md"
        let brainImage = "~/.gemini/antigravity/brain/conv-1/mockup.png"
        let claudePlan = "~/.claude/plans/deploy.md"

        let readBrain = AgentArtifactsHelper.readFileCommand(in: "~/repo", relativePath: brainPlan)
        XCTAssertNotNil(readBrain)
        XCTAssertTrue(readBrain?.contains("\"$HOME\"/'.gemini/antigravity-cli/brain/conv-1/implementation_plan.md'") == true)
        XCTAssertFalse(readBrain?.contains("cd --") == true)

        let readClaude = AgentArtifactsHelper.readFileCommand(in: "~/repo", relativePath: claudePlan)
        XCTAssertNotNil(readClaude)
        XCTAssertTrue(readClaude?.contains("\"$HOME\"/'.claude/plans/deploy.md'") == true)

        let readWorkspace = AgentArtifactsHelper.readFileCommand(in: "~/repo", relativePath: "docs/plan.md")
        XCTAssertNotNil(readWorkspace)
        XCTAssertTrue(readWorkspace?.contains("cd -- \"$HOME\"/'repo'") == true)
        XCTAssertTrue(readWorkspace?.contains("'docs/plan.md'") == true)

        let writeBrain = AgentArtifactsHelper.writeFileBase64Command(
            workingDirectory: "~/repo",
            relativePath: brainPlan,
            content: "# Updated Plan\n"
        )
        XCTAssertNotNil(writeBrain)
        XCTAssertTrue(writeBrain?.contains("> \"$HOME\"/'.gemini/antigravity-cli/brain/conv-1/implementation_plan.md'") == true)

        let imageBrain = AgentArtifactsHelper.readImageBase64Command(
            workingDirectory: "~/repo",
            relativePath: brainImage
        )
        XCTAssertNotNil(imageBrain)
        XCTAssertTrue(imageBrain?.contains("base64 < \"$HOME\"/'.gemini/antigravity/brain/conv-1/mockup.png'") == true)

        // Disallowed external paths are rejected across all three commands
        let evilPaths = [
            "~/.ssh/id_rsa",
            "~/.gemini/antigravity-cli/brain/conv-1/.system_generated/a.md",
            "~/.gemini/antigravity-cli/brain/conv-1/.user_uploaded/a.png",
            "~/.claude/plans/../secret.md",
            "~/.claude/plans/a.md;id",
        ]
        for bad in evilPaths {
            XCTAssertNil(AgentArtifactsHelper.readFileCommand(in: "~/repo", relativePath: bad), "readFile should reject \(bad)")
            XCTAssertNil(AgentArtifactsHelper.writeFileBase64Command(workingDirectory: "~/repo", relativePath: bad, content: "x"), "writeFile should reject \(bad)")
            XCTAssertNil(AgentArtifactsHelper.readImageBase64Command(workingDirectory: "~/repo", relativePath: bad), "readImage should reject \(bad)")
        }
    }

    // MARK: - Home Directory Pruning & Depth Capping

    func testDiscoverPlansAndRecentFilesPruneMacOSFoldersAndCapDepthOnHome() {
        let homePlansCmd = AgentArtifactsHelper.discoverPlansCommand(in: "~")
        let homeFilesCmd = AgentArtifactsHelper.listRecentFilesCommand(in: "/Users/keith")
        let projectPlansCmd = AgentArtifactsHelper.discoverPlansCommand(in: "~/projects/ambertty")
        let projectFilesCmd = AgentArtifactsHelper.listRecentFilesCommand(in: "/Users/keith/projects/ambertty")

        XCTAssertTrue(homePlansCmd.contains("find . -maxdepth 2 "))
        XCTAssertTrue(homeFilesCmd.contains("find . -maxdepth 2 "))
        XCTAssertTrue(projectPlansCmd.contains("find . -maxdepth 4 "))
        XCTAssertTrue(projectFilesCmd.contains("find . -maxdepth 4 "))

        let requiredMacPrunes = [
            "Library", "Applications", "Movies", "Music", "Pictures",
            "Public", "Downloads", ".Trash", "DerivedData", "Caches",
        ]
        for folder in requiredMacPrunes {
            XCTAssertTrue(homePlansCmd.contains("-name \(folder)"), "discoverPlansCommand missing prune for \(folder)")
            XCTAssertTrue(homeFilesCmd.contains("-name \(folder)"), "listRecentFilesCommand missing prune for \(folder)")
        }

        XCTAssertTrue(homePlansCmd.contains(".gemini/antigravity-cli/brain"))
        XCTAssertTrue(homePlansCmd.contains(".gemini/antigravity/brain"))
        XCTAssertTrue(homePlansCmd.contains(".claude/plans"))
        XCTAssertTrue(homeFilesCmd.contains(".gemini/antigravity-cli/brain"))
    }

    func testParseRecentFilesIncludesValidatedAntigravityBrainImages() {
        let output = """
        AMBER_FILES_GIT_BEGIN
         M App/Agents/AgentArtifactsModel.swift
        AMBER_FILES_GIT_END
        AMBER_FILES_FIND_BEGIN
        1700000100|2048|./App/Agents/AgentArtifactsModel.swift
        1700000200|1024|./README.md
        AMBER_FILES_FIND_END
        AMBER_FILES_BRAIN_BEGIN
        BRAIN|1700000900|48120|~/.gemini/antigravity-cli/brain/conv-99/mockup.png
        BRAIN|1700000950|1200|~/.gemini/antigravity-cli/brain/conv-99/.user_uploaded/raw.png
        BRAIN|1700000960|800|~/.gemini/antigravity-cli/brain/conv-99/notes.md
        AMBER_FILES_BRAIN_END
        """

        let files = AgentArtifactsHelper.parseRecentFiles(from: output)
        XCTAssertEqual(
            files.map(\.accessPath),
            [
                "App/Agents/AgentArtifactsModel.swift",
                "~/.gemini/antigravity-cli/brain/conv-99/mockup.png",
                "README.md",
            ]
        )

        XCTAssertEqual(files[1].source, .antigravityBrain)
        XCTAssertEqual(files[1].fileName, "mockup.png")
        XCTAssertTrue(files[1].isImage)
        XCTAssertTrue(files[1].isExternalArtifact)
        XCTAssertEqual(files[1].displaySubtitle, "Antigravity · conv-99")
    }

    // MARK: - Agent-Aware Priority & Document Creation Defaults

    func testAgentAwareRulesRankingAndCreationDefaults() {
        let rulesRaw = """
        1700000100|400|./CLAUDE.md
        1700000100|400|./AGENTS.md
        1700000100|400|./GEMINI.md
        1700000100|400|./.cursorrules
        """

        let agyOrder = AgentArtifactsHelper.parseDiscoveredPlans(from: rulesRaw, agentSlug: "agy").map(\.fileName)
        XCTAssertEqual(agyOrder, ["GEMINI.md", "AGENTS.md", "CLAUDE.md", ".cursorrules"])

        let claudeOrder = AgentArtifactsHelper.parseDiscoveredPlans(from: rulesRaw, agentSlug: "claude").map(\.fileName)
        XCTAssertEqual(claudeOrder, ["CLAUDE.md", "AGENTS.md", "GEMINI.md", ".cursorrules"])

        let codexOrder = AgentArtifactsHelper.parseDiscoveredPlans(from: rulesRaw, agentSlug: "codex").map(\.fileName)
        XCTAssertEqual(codexOrder, ["AGENTS.md", "GEMINI.md", "CLAUDE.md", ".cursorrules"])

        XCTAssertEqual(AgentArtifactsHelper.defaultRulesFileName(for: "agy"), "GEMINI.md")
        XCTAssertEqual(AgentArtifactsHelper.defaultRulesFileName(for: "antigravity"), "GEMINI.md")
        XCTAssertEqual(AgentArtifactsHelper.defaultRulesFileName(for: "claude"), "CLAUDE.md")
        XCTAssertEqual(AgentArtifactsHelper.defaultRulesFileName(for: "codex"), "AGENTS.md")
        XCTAssertEqual(AgentArtifactsHelper.defaultRulesFileName(for: nil), "AGENTS.md")

        XCTAssertEqual(
            AgentArtifactsHelper.newDocumentOptions(for: "agy").map(\.filename),
            ["PLAN.md", "GEMINI.md", "AGENTS.md", "CLAUDE.md"]
        )
        XCTAssertEqual(
            AgentArtifactsHelper.newDocumentOptions(for: "claude").map(\.filename),
            ["PLAN.md", "CLAUDE.md", "AGENTS.md", "GEMINI.md"]
        )
        XCTAssertEqual(
            AgentArtifactsHelper.newDocumentOptions(for: "codex").map(\.filename),
            ["PLAN.md", "AGENTS.md", "GEMINI.md", "CLAUDE.md"]
        )

        XCTAssertTrue(AgentArtifactsHelper.starterContent(for: "PLAN.md").contains("# Implementation Plan"))
        XCTAssertTrue(AgentArtifactsHelper.starterContent(for: "GEMINI.md").contains("Antigravity"))
        XCTAssertTrue(AgentArtifactsHelper.starterContent(for: "AGENTS.md").contains("# Agent Instructions"))
        XCTAssertTrue(AgentArtifactsHelper.starterContent(for: "CLAUDE.md").contains("# Claude Project Instructions"))
    }

    // MARK: - Live Tmux Pane Working Directory Resolution

    func testResolveLiveWorkingDirectoryPrefersConcretePanePathOverStaleHome() {
        let paneA = TMuxSessionHelper.TMuxPaneInfo(
            paneID: "%1",
            windowIndex: 0,
            paneIndex: 0,
            currentCommand: "agy",
            currentPath: "/Users/keith/projects/term-app",
            isActive: true
        )
        let paneB = TMuxSessionHelper.TMuxPaneInfo(
            paneID: "%2",
            windowIndex: 0,
            paneIndex: 1,
            currentCommand: "zsh",
            currentPath: "~",
            isActive: false
        )

        // Live active pane overrides stale "~" fallback
        XCTAssertEqual(
            AgentRemotePaneResolver.resolveLiveWorkingDirectory(
                selectedPaneID: "%1",
                availablePanes: [paneA, paneB],
                fallbackPath: "~"
            ),
            "/Users/keith/projects/term-app"
        )

        // When selected pane is at "~", falls back to active pane's concrete project path
        XCTAssertEqual(
            AgentRemotePaneResolver.resolveLiveWorkingDirectory(
                selectedPaneID: "%2",
                availablePanes: [paneA, paneB],
                fallbackPath: "~"
            ),
            "/Users/keith/projects/term-app"
        )

        // When panes have not loaded yet, keeps concrete item.currentPath
        XCTAssertEqual(
            AgentRemotePaneResolver.resolveLiveWorkingDirectory(
                selectedPaneID: nil,
                availablePanes: [],
                fallbackPath: "/Users/keith/projects/ambertty"
            ),
            "/Users/keith/projects/ambertty"
        )

        // When everything is empty, defaults cleanly to "~"
        XCTAssertEqual(
            AgentRemotePaneResolver.resolveLiveWorkingDirectory(
                selectedPaneID: nil,
                availablePanes: [],
                fallbackPath: nil
            ),
            "~"
        )
    }

    // MARK: - Flat Brain Discovery & Current-Session Pinning

    func testDiscoverPlansAndFilesUseFlatDepth2ScanWithoutDirectoryCapOrDotPathTrap() {
        let preferredID = "31735e9d-914d-4bfa-9b57-1e57a9338c84"
        let plansCmd = AgentArtifactsHelper.discoverPlansCommand(
            in: "~",
            preferredBrainConversationIDs: [preferredID, "../evil", "tempmediaStorage"]
        )
        let filesCmd = AgentArtifactsHelper.listRecentFilesCommand(
            in: "~",
            preferredBrainConversationIDs: [preferredID, "bad;id"]
        )

        // Must NOT use the old 3-directory / 2-directory cap or ! -path '*/.*/*' trap
        XCTAssertFalse(plansCmd.contains("[ \"$_n\" -le 3 ]"))
        XCTAssertFalse(filesCmd.contains("[ \"$_n\" -le 2 ]"))
        XCTAssertFalse(plansCmd.contains("! -path '*/.*/*'"))
        XCTAssertFalse(filesCmd.contains("! -path '*/.*/*'"))

        // Must use flat -mindepth 2 -maxdepth 2 with relative suffix filtering & mtime sort
        XCTAssertTrue(plansCmd.contains("-mindepth 2 -maxdepth 2"))
        XCTAssertTrue(plansCmd.contains("tempmediaStorage/*"))
        XCTAssertTrue(plansCmd.contains("sort -t'|' -k2,2nr | head -n 30"))
        XCTAssertTrue(filesCmd.contains("-mindepth 2 -maxdepth 2"))
        XCTAssertTrue(filesCmd.contains("tempmediaStorage/*"))
        XCTAssertTrue(filesCmd.contains("sort -t'|' -k2,2nr | head -n 30"))

        // Must explicitly probe sanitized preferred conversation IDs and reject unsafe ones
        XCTAssertTrue(plansCmd.contains("'\(preferredID)'"))
        XCTAssertFalse(plansCmd.contains("../evil"))
        XCTAssertTrue(filesCmd.contains("'\(preferredID)'"))
        XCTAssertFalse(filesCmd.contains("bad;id"))
    }

    func testPreferredBrainConversationIDsPinCurrentSessionArtifactsAtTop() {
        let currentSessionID = "31735e9d-914d-4bfa-9b57-1e57a9338c84"
        let raw = """
        BRAIN|1700009999|2400|~/.gemini/antigravity-cli/brain/aaaaaaaa-1111-2222-3333-444444444444/task_board.md
        CLAUDE_PLAN|1700009998|1200|~/.claude/plans/newer-plan.md
        BRAIN|1700000100|1500|~/.gemini/antigravity-cli/brain/\(currentSessionID)/trajectory_comparison.md
        BRAIN|1700000200|1800|~/.gemini/antigravity-cli/brain/\(currentSessionID)/walkthrough.md
        BRAIN|1700009999|900|~/.gemini/antigravity-cli/brain/tempmediaStorage/ignored.md
        """

        let plans = AgentArtifactsHelper.parseDiscoveredPlans(
            from: raw,
            agentSlug: "agy",
            preferredBrainConversationIDs: [currentSessionID]
        )

        XCTAssertEqual(
            plans.map(\.accessPath),
            [
                "~/.gemini/antigravity-cli/brain/\(currentSessionID)/walkthrough.md",
                "~/.gemini/antigravity-cli/brain/\(currentSessionID)/trajectory_comparison.md",
                "~/.gemini/antigravity-cli/brain/aaaaaaaa-1111-2222-3333-444444444444/task_board.md",
                "~/.claude/plans/newer-plan.md",
            ]
        )
        XCTAssertTrue(plans[0].isCurrentSession)
        XCTAssertTrue(plans[1].isCurrentSession)
        XCTAssertFalse(plans[2].isCurrentSession)
        XCTAssertFalse(plans[3].isCurrentSession)
        XCTAssertFalse(AgentArtifactsHelper.isAllowedExternalArtifactPath("~/.gemini/antigravity-cli/brain/tempmediaStorage/ignored.md"))
    }

    func testExtractBrainConversationIDsHandlesWrappedAndAbsolutePaths() {
        let transcript = """
        Wrote report to ~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-
        1e57a9338c84/trajectory_and_direction_comparison.md
        Also checked /Users/dev/.gemini/antigravity/brain/
          73ddbc67-ec49-4ad5-9f4c-1d292eabd1af/walkthrough.md
        Ignored ~/.gemini/antigravity-cli/brain/tempmediaStorage/preview.png
        """

        let ids = AgentArtifactsHelper.extractBrainConversationIDs(from: transcript)
        XCTAssertEqual(
            ids,
            Set([
                "31735e9d-914d-4bfa-9b57-1e57a9338c84",
                "73ddbc67-ec49-4ad5-9f4c-1d292eabd1af",
            ])
        )
    }

    // MARK: - Auto-Select Plans Tab When Diffs Are Empty

    func testShouldAutoSelectPlansTabSwitchesOnlyWhenDiffsEmptyAndPlansNonEmpty() {
        let plan = ArtifactPlanDocument(
            relativePath: "~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/report.md",
            fileName: "report.md",
            priorityRank: -20,
            modifiedEpoch: 1700000100,
            sizeBytes: 1200,
            source: .antigravityBrain,
            externalAbsolutePath: "~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/report.md",
            isCurrentSession: true
        )
        let emptySnapshot = GitRepoSnapshot(
            repoRoot: "/Users/dev/app",
            branch: "main",
            files: [],
            diffs: [],
            rawDiff: "",
            isGitRepo: true
        )
        let dirtySnapshot = GitRepoSnapshot(
            repoRoot: "/Users/dev/app",
            branch: "main",
            files: [GitChangedFile(path: "README.md", indexStatus: " ", workTreeStatus: "M")],
            diffs: [],
            rawDiff: "",
            isGitRepo: true
        )

        // Switches when clean repo (or non-git / nil snapshot) and plans exist
        XCTAssertTrue(
            AgentArtifactsHelper.shouldAutoSelectPlansTab(
                initialTab: .diffs,
                currentTab: .diffs,
                userDidSelectTab: false,
                focusFilePath: nil,
                gitSnapshot: emptySnapshot,
                plans: [plan]
            )
        )
        XCTAssertTrue(
            AgentArtifactsHelper.shouldAutoSelectPlansTab(
                initialTab: .diffs,
                currentTab: .diffs,
                userDidSelectTab: false,
                focusFilePath: nil,
                gitSnapshot: nil,
                plans: [plan]
            )
        )

        // Does NOT switch when diffs exist, user tapped a tab, focusFilePath is set, or plans are empty
        XCTAssertFalse(
            AgentArtifactsHelper.shouldAutoSelectPlansTab(
                initialTab: .diffs,
                currentTab: .diffs,
                userDidSelectTab: false,
                focusFilePath: nil,
                gitSnapshot: dirtySnapshot,
                plans: [plan]
            )
        )
        XCTAssertFalse(
            AgentArtifactsHelper.shouldAutoSelectPlansTab(
                initialTab: .diffs,
                currentTab: .diffs,
                userDidSelectTab: true,
                focusFilePath: nil,
                gitSnapshot: emptySnapshot,
                plans: [plan]
            )
        )
        XCTAssertFalse(
            AgentArtifactsHelper.shouldAutoSelectPlansTab(
                initialTab: .diffs,
                currentTab: .diffs,
                userDidSelectTab: false,
                focusFilePath: "README.md",
                gitSnapshot: emptySnapshot,
                plans: [plan]
            )
        )
        XCTAssertFalse(
            AgentArtifactsHelper.shouldAutoSelectPlansTab(
                initialTab: .diffs,
                currentTab: .diffs,
                userDidSelectTab: false,
                focusFilePath: nil,
                gitSnapshot: emptySnapshot,
                plans: []
            )
        )
    }

    // MARK: - Deep-Link Canonicalization, Clickable Links & Wrapped Path Joining

    func testNormalizeFocusPathCanonicalizesAbsoluteAndHomeExternalArtifactPaths() {
        let uuid = "31735e9d-914d-4bfa-9b57-1e57a9338c84"
        let expectedBrain = "~/.gemini/antigravity-cli/brain/\(uuid)/report.md"

        // Tilde path with cwd == "~" must NOT strip "~/"
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(expectedBrain, workingDirectory: "~"),
            expectedBrain
        )
        // Absolute macOS path with line suffix
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(
                "/Users/dev/.gemini/antigravity-cli/brain/\(uuid)/report.md:14-28",
                workingDirectory: "/Users/dev"
            ),
            expectedBrain
        )
        // Absolute Linux path
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(
                "/home/ubuntu/.gemini/antigravity/brain/\(uuid)/walkthrough.md",
                workingDirectory: "/home/ubuntu/repo"
            ),
            "~/.gemini/antigravity/brain/\(uuid)/walkthrough.md"
        )
        // Absolute Claude plans path
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(
                "/Users/dev/.claude/plans/refactor-auth.md:9",
                workingDirectory: "/Users/dev/projects/app"
            ),
            "~/.claude/plans/refactor-auth.md"
        )
        // file:// URI
        XCTAssertEqual(
            AgentArtifactsHelper.normalizeFocusPath(
                "file:///Users/dev/.gemini/antigravity-cli/brain/\(uuid)/report.md",
                workingDirectory: "~/projects/app"
            ),
            expectedBrain
        )
    }

    func testRichMarkdownStylerLinksTildeAndAbsoluteBrainPathsAndReflowsWrappedPaths() {
        let tildePath = "~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/trajectory_and_direction_comparison.md"
        let absPath = "/Users/dev/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/report.md"

        let styledTilde = AgentRichMarkdownStyler.styledInlineMarkdown(
            "Saved report to \(tildePath) for review.",
            isDark: true,
            enableFileLinks: true
        )
        let tildeLinks = styledTilde.runs.compactMap { run -> String? in
            guard let url = run.link else { return nil }
            return AgentRichMarkdownStyler.extractFilePath(from: url)
        }
        XCTAssertEqual(tildeLinks, [tildePath])

        let styledAbs = AgentRichMarkdownStyler.styledInlineMarkdown(
            "Opened \(absPath) directly.",
            isDark: true,
            enableFileLinks: true
        )
        let absLinks = styledAbs.runs.compactMap { run -> String? in
            guard let url = run.link else { return nil }
            return AgentRichMarkdownStyler.extractFilePath(from: url)
        }
        XCTAssertEqual(absLinks, [absPath])

        // Two tilde paths on one line must both remain intact clickable links
        let twoTildePaths = "Compare ~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/a.md and ~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/b.md"
        let styledTwo = AgentRichMarkdownStyler.styledInlineMarkdown(
            twoTildePaths,
            isDark: true,
            enableFileLinks: true
        )
        let twoLinks = styledTwo.runs.compactMap { run -> String? in
            guard let url = run.link else { return nil }
            return AgentRichMarkdownStyler.extractFilePath(from: url)
        }
        XCTAssertEqual(
            twoLinks,
            [
                "~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/a.md",
                "~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/b.md",
            ]
        )

        // Wrapped long path across terminal line break rejoins without a spurious space
        let wrappedProse = """
        Saved report to ~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/tr
        actory_and_direction_comparison.md
        """
        let reflowed = AgentRichMarkdownStyler.reflowLines(wrappedProse)
        XCTAssertEqual(
            reflowed,
            ["Saved report to ~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/tractory_and_direction_comparison.md"]
        )

        // Complete path followed by a regular English word still gets a space
        let completePathWrap = """
        I updated the discovery helpers inside ~/projects/ambertty/App/Agents/AgentArtifactsModel.swift
        and verified all tests pass.
        """
        let reflowedComplete = AgentRichMarkdownStyler.reflowLines(completePathWrap)
        XCTAssertEqual(
            reflowedComplete,
            ["I updated the discovery helpers inside ~/projects/ambertty/App/Agents/AgentArtifactsModel.swift and verified all tests pass."]
        )

        // Transcript parser keeps wrapped assistant paths intact too
        let rawTranscript = """
        ❯ compare trajectories
        Saved report to ~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/tr
        actory_and_direction_comparison.md
        """
        let blocks = AgentTranscriptParser.parse(rawTranscript)
        let assistantTexts = blocks.compactMap { block -> String? in
            if case .assistantMessage(_, let text) = block { return text }
            return nil
        }
        XCTAssertEqual(
            assistantTexts.first,
            "Saved report to ~/.gemini/antigravity-cli/brain/31735e9d-914d-4bfa-9b57-1e57a9338c84/tractory_and_direction_comparison.md"
        )
    }

    // MARK: - Project-Scoped Brain Discovery & Claude Plans Scoping

    func testProjectScopedDiscoveryUsesSQLiteAndHistoryFallbackInsteadOfGlobalScan() {
        let preferredID = "3e87d2b8-9bc3-42d3-9381-4a64bc41bb66"

        let scopedPlans = AgentArtifactsHelper.discoverPlansCommand(
            in: "~/projects/alpha-app",
            preferredBrainConversationIDs: [preferredID],
            agentSlug: "agy",
            includeAllProjects: false
        )
        let allProjectsPlans = AgentArtifactsHelper.discoverPlansCommand(
            in: "~/projects/alpha-app",
            preferredBrainConversationIDs: [preferredID],
            agentSlug: "agy",
            includeAllProjects: true
        )
        let claudePlans = AgentArtifactsHelper.discoverPlansCommand(
            in: "~/projects/alpha-app",
            preferredBrainConversationIDs: [],
            agentSlug: "claude",
            includeAllProjects: false
        )
        let scopedFiles = AgentArtifactsHelper.listRecentFilesCommand(
            in: "~/projects/alpha-app",
            preferredBrainConversationIDs: [preferredID],
            includeAllProjects: false
        )
        let allProjectsFiles = AgentArtifactsHelper.listRecentFilesCommand(
            in: "~/projects/alpha-app",
            preferredBrainConversationIDs: [preferredID],
            includeAllProjects: true
        )

        // Default project-scoped mode queries conversation_summaries.db and history.jsonl
        // and NEVER runs an unfiltered global -mindepth 2 -maxdepth 2 brain scan.
        XCTAssertTrue(scopedPlans.contains("conversation_summaries.db"))
        XCTAssertTrue(scopedPlans.contains("history.jsonl"))
        XCTAssertTrue(scopedPlans.contains("'\(preferredID)'"))
        XCTAssertFalse(scopedPlans.contains("-mindepth 2 -maxdepth 2"))
        XCTAssertFalse(scopedPlans.contains("-readonly"))
        // Antigravity project-scoped discovery omits ~/.claude/plans unless All Projects is toggled.
        XCTAssertFalse(scopedPlans.contains(".claude/plans"))

        // Claude sessions and All Projects mode include ~/.claude/plans.
        XCTAssertTrue(claudePlans.contains(".claude/plans"))
        XCTAssertTrue(allProjectsPlans.contains(".claude/plans"))
        XCTAssertTrue(allProjectsPlans.contains("-mindepth 2 -maxdepth 2"))

        // Files tab image discovery mirrors the same project-scoped vs All Projects behavior.
        XCTAssertTrue(scopedFiles.contains("conversation_summaries.db"))
        XCTAssertTrue(scopedFiles.contains("history.jsonl"))
        XCTAssertFalse(scopedFiles.contains("-mindepth 2 -maxdepth 2"))
        XCTAssertTrue(allProjectsFiles.contains("-mindepth 2 -maxdepth 2"))

        // Model defaults to strictly project-scoped discovery.
        let model = AgentArtifactsModel(workingDirectory: "~/projects/alpha-app", agentSlug: "agy")
        XCTAssertFalse(model.includeAllProjectsBrainArtifacts)
    }

    // MARK: - Immediate Focus Tab Selection, Direct External Open & Suffix/Filename Matching

    func testInitialTabAndDirectExternalOpenForBrainMarkdownDeepLink() {
        let brainPath = "~/.gemini/antigravity-cli/brain/3e87d2b8-9bc3-42d3-9381-4a64bc41bb66/market_scope_and_mechanics_deep_dive.md"
        let brainImagePath = "~/.gemini/antigravity-cli/brain/3e87d2b8-9bc3-42d3-9381-4a64bc41bb66/diagram.png"

        XCTAssertEqual(
            AgentArtifactsHelper.initialTab(
                forFocusFilePath: brainPath,
                workingDirectory: "~/projects/alpha-app"
            ),
            .plans
        )
        XCTAssertEqual(
            AgentArtifactsHelper.initialTab(
                forFocusFilePath: "/Users/dev/.gemini/antigravity-cli/brain/3e87d2b8-9bc3-42d3-9381-4a64bc41bb66/market_scope_and_mechanics_deep_dive.md",
                workingDirectory: "/Users/dev/projects/alpha-app"
            ),
            .plans
        )
        XCTAssertEqual(
            AgentArtifactsHelper.initialTab(
                forFocusFilePath: "docs/architecture.md",
                workingDirectory: "~/projects/alpha-app"
            ),
            .plans
        )
        XCTAssertEqual(
            AgentArtifactsHelper.initialTab(
                forFocusFilePath: "GEMINI.md",
                workingDirectory: "~/projects/alpha-app"
            ),
            .plans
        )
        XCTAssertEqual(
            AgentArtifactsHelper.initialTab(
                forFocusFilePath: brainImagePath,
                workingDirectory: "~/projects/alpha-app"
            ),
            .files
        )
        XCTAssertEqual(
            AgentArtifactsHelper.initialTab(
                forFocusFilePath: nil,
                workingDirectory: "~/projects/alpha-app",
                defaultTab: .diffs
            ),
            .diffs
        )

        // Direct external plan doc synthesizes cleanly before model.plans finishes loading.
        let normalized = AgentArtifactsHelper.normalizeFocusPath(brainPath, workingDirectory: "~/projects/alpha-app")
        let doc = AgentArtifactsHelper.directExternalPlanDocument(
            forNormalizedPath: normalized,
            agentSlug: "agy",
            preferredBrainConversationIDs: ["3e87d2b8-9bc3-42d3-9381-4a64bc41bb66"]
        )
        XCTAssertNotNil(doc)
        XCTAssertEqual(doc?.source, .antigravityBrain)
        XCTAssertEqual(doc?.fileName, "market_scope_and_mechanics_deep_dive.md")
        XCTAssertEqual(doc?.externalAbsolutePath, brainPath)
        XCTAssertEqual(doc?.accessPath, brainPath)
        XCTAssertEqual(doc?.isCurrentSession, true)

        let readCmd = AgentArtifactsHelper.readFileCommand(
            in: "~/projects/alpha-app",
            relativePath: doc?.accessPath ?? ""
        )
        XCTAssertNotNil(readCmd)
        XCTAssertTrue(readCmd?.contains("market_scope_and_mechanics_deep_dive.md") == true)
    }

    func testMatchingPlanSupportsExactSuffixAndFilenameWithoutCrossConversationCollisions() {
        let convA = "3e87d2b8-9bc3-42d3-9381-4a64bc41bb66"
        let convB = "aaaaaaaa-1111-2222-3333-444444444444"
        let planA = ArtifactPlanDocument(
            relativePath: "~/.gemini/antigravity-cli/brain/\(convA)/market_scope_and_mechanics_deep_dive.md",
            fileName: "market_scope_and_mechanics_deep_dive.md",
            priorityRank: -20,
            modifiedEpoch: 1700000200,
            sizeBytes: 4200,
            source: .antigravityBrain,
            externalAbsolutePath: "~/.gemini/antigravity-cli/brain/\(convA)/market_scope_and_mechanics_deep_dive.md",
            isCurrentSession: true
        )
        let planB = ArtifactPlanDocument(
            relativePath: "~/.gemini/antigravity-cli/brain/\(convB)/task_board.md",
            fileName: "task_board.md",
            priorityRank: -10,
            modifiedEpoch: 1700000300,
            sizeBytes: 1800,
            source: .antigravityBrain,
            externalAbsolutePath: "~/.gemini/antigravity-cli/brain/\(convB)/task_board.md",
            isCurrentSession: false
        )
        let workspaceDoc = ArtifactPlanDocument(
            relativePath: "docs/spec/overview.md",
            fileName: "overview.md",
            priorityRank: 21,
            modifiedEpoch: 1700000100,
            sizeBytes: 900,
            source: .workspace
        )
        let allPlans = [planA, planB, workspaceDoc]

        // 1. Exact external match
        XCTAssertEqual(
            AgentArtifactsHelper.matchingPlan(forNormalizedPath: planA.accessPath, in: allPlans),
            planA
        )
        // 2. Suffix match
        XCTAssertEqual(
            AgentArtifactsHelper.matchingPlan(forNormalizedPath: "spec/overview.md", in: allPlans),
            workspaceDoc
        )
        // 3. Bare filename match (case-insensitive)
        XCTAssertEqual(
            AgentArtifactsHelper.matchingPlan(forNormalizedPath: "MARKET_SCOPE_AND_MECHANICS_DEEP_DIVE.MD", in: allPlans),
            planA
        )
        // 4. Explicit external path to a DIFFERENT conversation must NOT falsely match convB's task_board.md
        XCTAssertNil(
            AgentArtifactsHelper.matchingPlan(
                forNormalizedPath: "~/.gemini/antigravity-cli/brain/\(convA)/task_board.md",
                in: allPlans
            )
        )
    }

    func testRichMarkdownStylerLinksMarkdownFileURLAndDeepDiveBrainPath() {
        let brainPath = "~/.gemini/antigravity-cli/brain/3e87d2b8-9bc3-42d3-9381-4a64bc41bb66/market_scope_and_mechanics_deep_dive.md"
        let styledBare = AgentRichMarkdownStyler.styledInlineMarkdown(
            "Full write-up saved to \(brainPath)",
            isDark: true,
            enableFileLinks: true
        )
        let bareLinks = styledBare.runs.compactMap { run -> String? in
            guard let url = run.link else { return nil }
            return AgentRichMarkdownStyler.extractFilePath(from: url)
        }
        XCTAssertEqual(bareLinks, [brainPath])

        let absPath = "/Users/dev/.gemini/antigravity-cli/brain/3e87d2b8-9bc3-42d3-9381-4a64bc41bb66/market_scope_and_mechanics_deep_dive.md"
        let styledMarkdownLink = AgentRichMarkdownStyler.styledInlineMarkdown(
            "See [market_scope_and_mechanics_deep_dive.md](file://\(absPath)) for details.",
            isDark: true,
            enableFileLinks: true
        )
        let mdLinks = styledMarkdownLink.runs.compactMap { run -> String? in
            guard let url = run.link else { return nil }
            return AgentRichMarkdownStyler.extractFilePath(from: url)
        }
        XCTAssertEqual(mdLinks, [absPath])
    }
}
