import Foundation
import XCTest
@testable import TermApp

final class AgentSkillsAndModelsTests: XCTestCase {
    // MARK: - RemoteAgentSkillScope & RemoteAgentSkill

    func testSkillScopeDisplayNamesAndPriorities() {
        XCTAssertEqual(RemoteAgentSkillScope.project.displayName, "Project")
        XCTAssertEqual(RemoteAgentSkillScope.user.displayName, "User")
        XCTAssertEqual(RemoteAgentSkillScope.shared.displayName, "Global")

        XCTAssertGreaterThan(RemoteAgentSkillScope.project.priority, RemoteAgentSkillScope.user.priority)
        XCTAssertGreaterThan(RemoteAgentSkillScope.user.priority, RemoteAgentSkillScope.shared.priority)
    }

    func testRemoteAgentSkillIDAndSlashTrigger() {
        let skill = RemoteAgentSkill(
            name: "iOS-Release",
            description: "Ship TestFlight builds",
            scope: .user,
            path: "/Users/dev/.gemini/config/skills/ios-release/SKILL.md"
        )
        XCTAssertEqual(skill.id, "ios-release")
        XCTAssertEqual(skill.slashTrigger, "/iOS-Release")
    }

    // MARK: - AgentSkillDiscovery.listSkillsCommand

    func testListSkillsCommandIncludesExpectedPathsAndUsesPOSIXSh() {
        let cmd = AgentSkillDiscovery.listSkillsCommand(workingDirectory: "~/projects/ambertty")
        XCTAssertTrue(cmd.hasPrefix("LC_ALL=C sh -c "))
        XCTAssertTrue(cmd.contains(".agents/skills/*/SKILL.md"))
        XCTAssertTrue(cmd.contains(".claude/skills/*/SKILL.md"))
        XCTAssertTrue(cmd.contains(".claude/commands/*.md"))
        XCTAssertTrue(cmd.contains(".gemini/config/skills/*/SKILL.md"))
        XCTAssertTrue(cmd.contains(".codex/skills/*/SKILL.md"))
        XCTAssertTrue(cmd.contains(AgentSkillDiscovery.fieldDelimiter))
        XCTAssertTrue(cmd.contains("'~/projects/ambertty'"))
    }

    func testListSkillsCommandHandlesNilWorkingDirectory() {
        let cmd = AgentSkillDiscovery.listSkillsCommand(workingDirectory: nil)
        XCTAssertTrue(cmd.hasPrefix("LC_ALL=C sh -c "))
        XCTAssertTrue(cmd.hasSuffix(" _ ''"))
    }

    // MARK: - AgentSkillDiscovery.parseSkills

    func testParseSkillsExtractsFrontmatterAndStripsQuotes() {
        let stdout = [
            "project|@|/repo/.agents/skills/ios-release/SKILL.md|@|\"ios-release\"|@|'End-to-end iOS TestFlight pipeline'",
            "user|@|/Users/dev/.claude/commands/review-pr.md|@|review-pr|@|\"Review open pull requests\"",
            "shared|@|/Users/dev/.agents/skills/aws-cdk/SKILL.md|@|aws-cdk|@|Authors AWS CDK stacks",
        ].joined(separator: "\n")

        let skills = AgentSkillDiscovery.parseSkills(from: stdout)
        XCTAssertEqual(skills.count, 3)

        // Alphabetical order: aws-cdk, ios-release, review-pr
        XCTAssertEqual(skills.map(\.name), ["aws-cdk", "ios-release", "review-pr"])
        XCTAssertEqual(skills[0].scope, .shared)
        XCTAssertEqual(skills[0].description, "Authors AWS CDK stacks")

        XCTAssertEqual(skills[1].scope, .project)
        XCTAssertEqual(skills[1].description, "End-to-end iOS TestFlight pipeline")
        XCTAssertEqual(skills[1].slashTrigger, "/ios-release")

        XCTAssertEqual(skills[2].scope, .user)
        XCTAssertEqual(skills[2].description, "Review open pull requests")
    }

    func testParseSkillsFallsBackToParentDirectoryOrFilenameStemWhenNameMissing() {
        let stdout = [
            "project|@|/repo/.claude/skills/subagent-worktrees/SKILL.md|@||@|Parallel git worktree workflow",
            "user|@|/Users/dev/.claude/commands/deploy-staging.md|@|   |@|Deploy current branch to staging",
        ].joined(separator: "\n")

        let skills = AgentSkillDiscovery.parseSkills(from: stdout)
        XCTAssertEqual(skills.count, 2)
        XCTAssertEqual(skills[0].name, "deploy-staging")
        XCTAssertEqual(skills[0].slashTrigger, "/deploy-staging")
        XCTAssertEqual(skills[1].name, "subagent-worktrees")
        XCTAssertEqual(skills[1].slashTrigger, "/subagent-worktrees")
    }

    func testParseSkillsDeduplicatesByLowercasedNameKeepingHighestPriorityScope() {
        let stdout = [
            "shared|@|/Users/dev/.agents/skills/ios-release/SKILL.md|@|ios-release|@|Shared version",
            "user|@|/Users/dev/.gemini/config/skills/ios-release/SKILL.md|@|iOS-Release|@|User version",
            "project|@|/repo/.agents/skills/ios-release/SKILL.md|@|ios-release|@|Project override",
            "shared|@|/Users/dev/.agents/skills/worktree-ops/SKILL.md|@|worktree-ops|@|Global worktree helper",
            "user|@|/Users/dev/.claude/skills/worktree-ops/SKILL.md|@|WORKTREE-OPS|@|User worktree helper",
        ].joined(separator: "\n")

        let skills = AgentSkillDiscovery.parseSkills(from: stdout)
        XCTAssertEqual(skills.count, 2)

        XCTAssertEqual(skills[0].id, "ios-release")
        XCTAssertEqual(skills[0].scope, .project)
        XCTAssertEqual(skills[0].description, "Project override")

        XCTAssertEqual(skills[1].id, "worktree-ops")
        XCTAssertEqual(skills[1].scope, .user)
        XCTAssertEqual(skills[1].description, "User worktree helper")
    }

    func testParseSkillsIgnoresEmptyAndMalformedLines() {
        let stdout = [
            "",
            "   ",
            "not-enough-fields|@|/some/path",
            "unknown_scope|@|/some/path/SKILL.md|@|bad|@|Bad scope",
            "project|@||@|empty-path|@|Missing path",
            "user|@|/Users/dev/.codex/skills/valid-skill/SKILL.md|@|valid-skill|@|Works with |@| inside description",
        ].joined(separator: "\n")

        let skills = AgentSkillDiscovery.parseSkills(from: stdout)
        XCTAssertEqual(skills.count, 1)
        XCTAssertEqual(skills[0].name, "valid-skill")
        XCTAssertEqual(skills[0].description, "Works with |@| inside description")
    }

    // MARK: - AgentSkillDiscovery.matching

    func testMatchingSkillsFiltersByQuery() {
        let skills = [
            RemoteAgentSkill(
                name: "ios-release",
                description: "TestFlight and App Store Connect release pipeline",
                scope: .user,
                path: "/a/ios-release/SKILL.md"
            ),
            RemoteAgentSkill(
                name: "subagent-worktrees",
                description: "Parallel git worktree subagent workflow",
                scope: .project,
                path: "/b/subagent-worktrees/SKILL.md"
            ),
            RemoteAgentSkill(
                name: "game-art-qa",
                description: "3D model and texture QA contact sheets",
                scope: .shared,
                path: "/c/game-art-qa/SKILL.md"
            ),
        ]

        // "/" returns all skills
        XCTAssertEqual(AgentSkillDiscovery.matching(skills: skills, query: "/").count, 3)

        // Name match
        let iosMatches = AgentSkillDiscovery.matching(skills: skills, query: "/ios")
        XCTAssertEqual(iosMatches.map(\.name), ["ios-release"])

        // Name / description match
        let worktreeMatches = AgentSkillDiscovery.matching(skills: skills, query: "/worktree")
        XCTAssertEqual(worktreeMatches.map(\.name), ["subagent-worktrees"])

        // Description-only match
        let testflightMatches = AgentSkillDiscovery.matching(skills: skills, query: "/testflight")
        XCTAssertEqual(testflightMatches.map(\.name), ["ios-release"])

        // Leading whitespace before slash is tolerated
        let leadingSpaceMatches = AgentSkillDiscovery.matching(skills: skills, query: "  /art")
        XCTAssertEqual(leadingSpaceMatches.map(\.name), ["game-art-qa"])

        // Non-slash or queries containing whitespace return empty
        XCTAssertTrue(AgentSkillDiscovery.matching(skills: skills, query: "ios").isEmpty)
        XCTAssertTrue(AgentSkillDiscovery.matching(skills: skills, query: "").isEmpty)
        XCTAssertTrue(AgentSkillDiscovery.matching(skills: skills, query: "/ios-release extra").isEmpty)
    }

    // MARK: - AgentModelCatalog

    func testModelPresetsForEachAgentFamily() {
        let claude = AgentModelCatalog.presets(forSlug: "claude")
        XCTAssertEqual(claude.map(\.displayName), ["Opus", "Sonnet", "Haiku", "Interactive Picker"])
        XCTAssertEqual(claude.map(\.modelArgument), ["opus", "sonnet", "haiku", nil])

        let agy = AgentModelCatalog.presets(forSlug: "agy")
        XCTAssertEqual(
            agy.map(\.displayName),
            [
                "Gemini Neon (High)",
                "Gemini Neon (Medium)",
                "Gemini Carbon (Medium)",
                "Gemini Hydrogen (High)",
                "Claude Opus 5.5 (High)",
                "Claude Sonnet 5.5 (High)",
                "Interactive Picker",
            ]
        )
        XCTAssertEqual(
            agy.map(\.modelArgument),
            [
                "gemini-4-neon-high",
                "gemini-4-neon-medium",
                "gemini-4-carbon-medium",
                "gemini-4-hydrogen-high",
                "claude-opus-5-5-high",
                "claude-sonnet-5-5-high",
                nil,
            ]
        )

        let antigravityByFallback = AgentModelCatalog.presets(forSlug: "custom", fallbackName: "Antigravity CLI")
        XCTAssertEqual(antigravityByFallback.map(\.modelArgument), agy.map(\.modelArgument))

        let codex = AgentModelCatalog.presets(forSlug: "codex")
        XCTAssertEqual(codex.map(\.displayName), ["o3", "o4-mini", "gpt-5", "Interactive Picker"])
        XCTAssertEqual(codex.map(\.modelArgument), ["o3", "o4-mini", "gpt-5", nil])

        let aider = AgentModelCatalog.presets(forSlug: "aider")
        XCTAssertEqual(aider.map(\.displayName), ["Sonnet", "Opus", "o3", "Interactive Picker"])
        XCTAssertEqual(aider.map(\.modelArgument), ["sonnet", "opus", "o3", nil])

        let opencode = AgentModelCatalog.presets(forSlug: "opencode")
        XCTAssertEqual(opencode.map(\.modelArgument), ["sonnet", "opus", "o3", nil])
    }

    func testSwitchCommandAndCustomSwitchCommand() {
        let claude = AgentModelCatalog.presets(forSlug: "claude")
        XCTAssertEqual(AgentModelCatalog.switchCommand(for: claude[0]), "/model opus")
        XCTAssertEqual(AgentModelCatalog.switchCommand(for: claude[3]), "/model")

        XCTAssertEqual(
            AgentModelCatalog.customSwitchCommand(modelID: "  claude-opus-4-6  "),
            "/model claude-opus-4-6"
        )
        XCTAssertNil(AgentModelCatalog.customSwitchCommand(modelID: ""))
        XCTAssertNil(AgentModelCatalog.customSwitchCommand(modelID: "   \n\t  "))
    }

    func testLaunchFlagArgumentsAndCombinedExtraArgs() {
        XCTAssertEqual(
            AgentModelCatalog.launchFlagArguments(modelID: "sonnet", agentSlug: "claude"),
            "--model sonnet"
        )
        XCTAssertEqual(
            AgentModelCatalog.launchFlagArguments(modelID: "o4-mini", agentSlug: "codex"),
            "--model o4-mini"
        )
        XCTAssertEqual(
            AgentModelCatalog.launchFlagArguments(modelID: "flash_lite", agentSlug: "agy"),
            "--model flash_lite"
        )
        XCTAssertEqual(
            AgentModelCatalog.launchFlagArguments(modelID: "my custom model", agentSlug: "aider"),
            "--model 'my custom model'"
        )
        XCTAssertNil(AgentModelCatalog.launchFlagArguments(modelID: nil, agentSlug: "claude"))
        XCTAssertNil(AgentModelCatalog.launchFlagArguments(modelID: "   ", agentSlug: "claude"))

        XCTAssertEqual(
            AgentModelCatalog.combinedLaunchExtraArgs(extraArgs: "", modelID: "opus", agentSlug: "claude"),
            "--model opus"
        )
        XCTAssertEqual(
            AgentModelCatalog.combinedLaunchExtraArgs(extraArgs: "--verbose", modelID: "opus", agentSlug: "claude"),
            "--verbose --model opus"
        )
        XCTAssertEqual(
            AgentModelCatalog.combinedLaunchExtraArgs(extraArgs: "--verbose", modelID: nil, agentSlug: "claude"),
            "--verbose"
        )
    }

    // MARK: - AgentModelDiscovery

    func testListModelsCommandBuildersAndPathSetup() {
        let agyCmd = AgentModelDiscovery.listModelsCommand(forSlug: "agy")
        XCTAssertNotNil(agyCmd)
        XCTAssertTrue(agyCmd?.hasPrefix("LC_ALL=C sh -c ") == true)
        XCTAssertTrue(agyCmd?.contains("$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin") == true)
        XCTAssertTrue(agyCmd?.contains(".nvm/versions/node/*/bin") == true)
        XCTAssertTrue(agyCmd?.contains("agy models 2>/dev/null") == true)

        let opencodeCmd = AgentModelDiscovery.listModelsCommand(forSlug: "opencode")
        XCTAssertNotNil(opencodeCmd)
        XCTAssertTrue(opencodeCmd?.contains("opencode models 2>/dev/null | head -n 60") == true)

        let codexCmd = AgentModelDiscovery.listModelsCommand(forSlug: "codex")
        XCTAssertNotNil(codexCmd)
        XCTAssertTrue(codexCmd?.contains(".codex/config.toml") == true)
        XCTAssertTrue(codexCmd?.contains(".codex/models_cache.json") == true)

        let claudeCmd = AgentModelDiscovery.listModelsCommand(forSlug: "claude")
        XCTAssertNotNil(claudeCmd)
        XCTAssertTrue(claudeCmd?.contains(".claude/settings.json") == true)

        let aiderCmd = AgentModelDiscovery.listModelsCommand(forSlug: "aider")
        XCTAssertNotNil(aiderCmd)
        XCTAssertTrue(aiderCmd?.contains(".aider.conf.yml") == true)

        XCTAssertNil(AgentModelDiscovery.listModelsCommand(forSlug: "custom-shell"))
        XCTAssertNotNil(AgentModelDiscovery.listModelsCommand(forSlug: "custom", fallbackName: "Antigravity"))
    }

    func testParseModelsHandlesRealAgyOutputWithHeaderAndANSI() {
        let stdout = [
            "\u{001B}[2mFetching available models...\u{001B}[0m",
            "",
            "\u{001B}[32mgemini-4-neon-high\u{001B}[0m\tGemini Neon (High)",
            "claude-opus-5-5-high\tClaude Opus 5.5 (High)",
            "gemini-4-carbon-medium\tGemini Carbon (Medium)",
        ].joined(separator: "\n")

        let models = AgentModelDiscovery.parseModels(from: stdout, forSlug: "agy")
        XCTAssertEqual(models.count, 3)

        XCTAssertEqual(models[0].modelArgument, "gemini-4-neon-high")
        XCTAssertEqual(models[0].displayName, "Gemini Neon (High)")
        XCTAssertEqual(models[0].subtitle, "gemini-4-neon-high")

        XCTAssertEqual(models[1].modelArgument, "claude-opus-5-5-high")
        XCTAssertEqual(models[1].displayName, "Claude Opus 5.5 (High)")
        XCTAssertEqual(models[1].subtitle, "claude-opus-5-5-high")

        XCTAssertEqual(models[2].modelArgument, "gemini-4-carbon-medium")
        XCTAssertEqual(models[2].displayName, "Gemini Carbon (Medium)")
    }

    func testParseModelsHandlesOpenCodeProviderSlashModelLines() {
        let stdout = [
            "Loading models...",
            "openai/gpt-5.6-luna",
            "anthropic/claude-sonnet-4-5",
            "google/gemini-3-pro",
        ].joined(separator: "\n")

        let models = AgentModelDiscovery.parseModels(from: stdout, forSlug: "opencode")
        XCTAssertEqual(models.count, 3)

        XCTAssertEqual(models[0].displayName, "gpt-5.6-luna")
        XCTAssertEqual(models[0].subtitle, "openai")
        XCTAssertEqual(models[0].modelArgument, "openai/gpt-5.6-luna")

        XCTAssertEqual(models[1].displayName, "claude-sonnet-4-5")
        XCTAssertEqual(models[1].subtitle, "anthropic")
        XCTAssertEqual(models[1].modelArgument, "anthropic/claude-sonnet-4-5")

        XCTAssertEqual(models[2].displayName, "gemini-3-pro")
        XCTAssertEqual(models[2].subtitle, "google")
        XCTAssertEqual(models[2].modelArgument, "google/gemini-3-pro")
    }

    func testParseModelsHandlesCodexConfigAndCacheWithDeduplication() {
        let stdout = [
            "gpt-5.4-codex",
            "o3",
            "GPT-5.4-CODEX",
            "o4-mini\to4 Mini Fast",
            "o3",
        ].joined(separator: "\n")

        let models = AgentModelDiscovery.parseModels(from: stdout, forSlug: "codex")
        XCTAssertEqual(models.map(\.modelArgument), ["gpt-5.4-codex", "o3", "o4-mini"])
        XCTAssertEqual(models[0].displayName, "gpt-5.4-codex")
        XCTAssertEqual(models[0].subtitle, "Configured default")
        XCTAssertEqual(models[2].displayName, "o4 Mini Fast")
        XCTAssertEqual(models[2].subtitle, "o4-mini")
    }

    func testParseModelsHandlesClaudeConfiguredDefaultPlusCanonicalAliases() {
        let stdout = "claude-opus-4-6\n"
        let models = AgentModelDiscovery.parseModels(from: stdout, forSlug: "claude")
        XCTAssertEqual(models.map(\.modelArgument), ["claude-opus-4-6", "opus", "sonnet", "haiku"])
        XCTAssertEqual(models[0].subtitle, "Configured default")

        // When configured default is already one of the canonical aliases, it stays at the top without duplication
        let aliasStdout = "sonnet\n"
        let aliasModels = AgentModelDiscovery.parseModels(from: aliasStdout, forSlug: "claude")
        XCTAssertEqual(aliasModels.map(\.modelArgument), ["sonnet", "opus", "haiku"])
        XCTAssertEqual(aliasModels[0].displayName, "Sonnet")
    }

    func testParseModelsFallsBackToCatalogWhenStdoutYieldsZeroModels() {
        let emptyFallback = AgentModelDiscovery.parseModels(from: "", forSlug: "agy")
        let expectedAgy = AgentModelCatalog.presets(forSlug: "agy").filter { $0.modelArgument != nil }
        XCTAssertEqual(emptyFallback, expectedAgy)

        let noiseOnly = [
            "Fetching available models...",
            "Warning: not authenticated",
            "Error: token expired",
            "---",
        ].joined(separator: "\n")
        let noiseFallback = AgentModelDiscovery.parseModels(from: noiseOnly, forSlug: "agy")
        XCTAssertEqual(noiseFallback, expectedAgy)
        XCTAssertTrue(AgentModelDiscovery.parseLiveModels(from: noiseOnly, forSlug: "agy").isEmpty)
    }

    @MainActor
    func testModelDiscoveryCacheStoresExpiresAndInvalidates() {
        let cache = AgentModelDiscoveryCache(ttl: 60)
        let hostID = UUID()
        let otherHostID = UUID()
        let baseDate = Date(timeIntervalSince1970: 1_000_000)
        let sample = [
            AgentModelPreset(
                id: "m1",
                displayName: "Gemini Neon (High)",
                modelArgument: "gemini-4-neon-high",
                subtitle: "gemini-4-neon-high"
            ),
        ]

        XCTAssertNil(cache.models(forHostID: hostID, agentSlug: "agy", now: baseDate))

        cache.store(sample, forHostID: hostID, agentSlug: "AGY", now: baseDate)
        XCTAssertEqual(cache.models(forHostID: hostID, agentSlug: "agy", now: baseDate.addingTimeInterval(30)), sample)
        XCTAssertNil(cache.models(forHostID: otherHostID, agentSlug: "agy", now: baseDate.addingTimeInterval(30)))

        // Expires after TTL
        XCTAssertNil(cache.models(forHostID: hostID, agentSlug: "agy", now: baseDate.addingTimeInterval(61)))

        // Invalidate by hostID
        cache.store(sample, forHostID: hostID, agentSlug: "agy", now: baseDate)
        cache.store(sample, forHostID: otherHostID, agentSlug: "agy", now: baseDate)
        cache.invalidate(forHostID: hostID)
        XCTAssertNil(cache.models(forHostID: hostID, agentSlug: "agy", now: baseDate))
        XCTAssertEqual(cache.models(forHostID: otherHostID, agentSlug: "agy", now: baseDate), sample)
    }
}
