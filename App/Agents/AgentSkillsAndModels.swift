import Foundation

// MARK: - Remote Skills Discovery

/// Scope where a remote agent skill or slash command definition was discovered.
enum RemoteAgentSkillScope: String, CaseIterable, Equatable, Hashable, Sendable {
    case project
    case user
    case shared

    /// Human-readable scope badge shown in the `/` picker.
    var displayName: String {
        switch self {
        case .project: "Project"
        case .user: "User"
        case .shared: "Global"
        }
    }

    /// Priority used when deduplicating skills with the same lowercased name (`.project` > `.user` > `.shared`).
    var priority: Int {
        switch self {
        case .project: 3
        case .user: 2
        case .shared: 1
        }
    }

    init?(wireValue: String) {
        switch wireValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "project":
            self = .project
        case "user":
            self = .user
        case "shared", "global":
            self = .shared
        default:
            return nil
        }
    }
}

/// Discovered remote skill or command file (`SKILL.md` or `commands/*.md`) on an SSH host.
struct RemoteAgentSkill: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let description: String
    let scope: RemoteAgentSkillScope
    let path: String

    /// Slash trigger inserted into the chat composer when tapped.
    var slashTrigger: String {
        "/\(name)"
    }

    init(
        name: String,
        description: String,
        scope: RemoteAgentSkillScope,
        path: String
    ) {
        self.id = name.lowercased()
        self.name = name
        self.description = description
        self.scope = scope
        self.path = path
    }
}

/// Pure, POSIX-shell-safe remote skill discovery command builder, parser, and matcher.
enum AgentSkillDiscovery {
    /// Printable ASCII delimiter safe under `LC_ALL=C`.
    static let fieldDelimiter = "|@|"

    /// Builds a fast, single-shot POSIX-safe `sh` command that scans project, user, and shared
    /// skill/command directories, extracts YAML frontmatter `name:` and `description:` from the
    /// first ~25 lines, and emits `scope|@|path|@|name|@|description` lines.
    static func listSkillsCommand(workingDirectory: String?) -> String {
        let trimmedWD = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let quotedWD = shellSingleQuote(trimmedWD)

        let awkProgram = "NR>25{exit} /^[[:space:]]*name:[[:space:]]*/&&n==\"\"{sub(/^[[:space:]]*name:[[:space:]]*/,\"\");n=$0;next} /^[[:space:]]*description:[[:space:]]*/&&d==\"\"{sub(/^[[:space:]]*description:[[:space:]]*/,\"\");if($0~/^[>|][-+]?[[:space:]]*$/){ind=1}else{d=$0};next} ind{if(/^[[:space:]]+/){sub(/^[[:space:]]+/,\"\");d=(d==\"\"?$0:d\" \"$0)}else{ind=0}} END{gsub(/[\\r\\n\\t]/,\" \",n);gsub(/[\\r\\n\\t]/,\" \",d);printf \"%s\(fieldDelimiter)%s\(fieldDelimiter)%s\(fieldDelimiter)%s\\n\",s,f,n,d}"

        let script = [
            "emit() {",
            "  [ -f \"$2\" ] && [ -r \"$2\" ] || return 0;",
            "  awk -v s=\"$1\" -v f=\"$2\" \(shellSingleQuote(awkProgram)) \"$2\" 2>/dev/null;",
            "};",
            "wd=\"$1\";",
            "if [ -n \"$wd\" ]; then",
            "  case \"$wd\" in",
            "    '~') wd=\"$HOME\" ;;",
            "    '~/'*) wd=\"$HOME/${wd#~/}\" ;;",
            "  esac;",
            "  for f in \"$wd\"/.agents/skills/*/SKILL.md \"$wd\"/.claude/skills/*/SKILL.md \"$wd\"/.claude/commands/*.md; do",
            "    emit project \"$f\";",
            "  done;",
            "fi;",
            "for f in \"$HOME\"/.gemini/config/skills/*/SKILL.md \"$HOME\"/.claude/skills/*/SKILL.md \"$HOME\"/.claude/commands/*.md \"$HOME\"/.codex/skills/*/SKILL.md; do",
            "  emit user \"$f\";",
            "done;",
            "for f in \"$HOME\"/.agents/skills/*/SKILL.md; do",
            "  emit shared \"$f\";",
            "done",
        ].joined(separator: " ")

        return "LC_ALL=C sh -c \(shellSingleQuote(script)) _ \(quotedWD)"
    }

    /// Parses `|@|`-delimited lines from `listSkillsCommand(workingDirectory:)` stdout into
    /// deduplicated, alphabetically sorted `RemoteAgentSkill` entries.
    static func parseSkills(from stdout: String) -> [RemoteAgentSkill] {
        guard !stdout.isEmpty else { return [] }

        let normalized = stdout
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var byID: [String: RemoteAgentSkill] = [:]

        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            let parts = line.components(separatedBy: fieldDelimiter)
            guard parts.count >= 4 else { continue }

            guard let scope = RemoteAgentSkillScope(wireValue: parts[0]) else { continue }
            let path = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }

            let parsedName = stripYAMLQuotes(parts[2])
            let rawDescription = parts.count == 4
                ? parts[3]
                : parts[3...].joined(separator: fieldDelimiter)
            let description = stripYAMLQuotes(rawDescription)

            let resolvedName = parsedName.isEmpty ? fallbackName(fromPath: path) : parsedName
            let cleanedName = resolvedName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedName.isEmpty else { continue }

            let candidate = RemoteAgentSkill(
                name: cleanedName,
                description: description,
                scope: scope,
                path: path
            )

            if let existing = byID[candidate.id] {
                if candidate.scope.priority > existing.scope.priority {
                    byID[candidate.id] = candidate
                } else if candidate.scope.priority == existing.scope.priority,
                          existing.description.isEmpty,
                          !candidate.description.isEmpty {
                    byID[candidate.id] = candidate
                }
            } else {
                byID[candidate.id] = candidate
            }
        }

        return byID.values.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.name < rhs.name
        }
    }

    /// Filters `skills` when `query` starts with `/` and contains no whitespace.
    /// Returns all `skills` for `"/"`, or matches where `name` or `description` contains the substring after `/`.
    static func matching(skills: [RemoteAgentSkill], query: String) -> [RemoteAgentSkill] {
        guard !skills.isEmpty else { return [] }
        let trimmedLeading = query.drop(while: { $0 == " " || $0 == "\t" })
        guard trimmedLeading.hasPrefix("/") else { return [] }
        if trimmedLeading.contains(where: { $0.isWhitespace }) {
            return []
        }

        let needle = String(trimmedLeading.dropFirst()).lowercased()
        if needle.isEmpty {
            return skills
        }

        return skills.filter { skill in
            skill.name.lowercased().contains(needle)
                || skill.description.lowercased().contains(needle)
        }
    }

    // MARK: - Helpers

    private static func stripYAMLQuotes(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 2 else { return value }
        if (value.hasPrefix("\"") && value.hasSuffix("\""))
            || (value.hasPrefix("'") && value.hasSuffix("'")) {
            value = String(value.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    private static func fallbackName(fromPath path: String) -> String {
        let url = URL(fileURLWithPath: path)
        let fileName = url.lastPathComponent
        if fileName.lowercased() == "skill.md" {
            let parent = url.deletingLastPathComponent().lastPathComponent
            return parent == "/" ? "" : parent
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem == "/" ? "" : stem
    }

    static func shellSingleQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

// MARK: - Model Presets & Catalog

/// Selectable AI model preset for 1-tap switching in chat or at agent launch time.
struct AgentModelPreset: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let displayName: String
    /// CLI/slash-command model argument (`nil` means open the interactive `/model` picker).
    let modelArgument: String?
    let subtitle: String
}

/// Pure catalog of agent-specific model presets and command builders.
enum AgentModelCatalog {
    /// Returns ordered model presets for the given agent slug (falling back to `fallbackName`).
    static func presets(forSlug slug: String, fallbackName: String = "") -> [AgentModelPreset] {
        switch resolveAgentFamily(slug: slug, fallbackName: fallbackName) {
        case .claude:
            return [
                AgentModelPreset(
                    id: "claude-opus",
                    displayName: "Opus",
                    modelArgument: "opus",
                    subtitle: "Deep reasoning"
                ),
                AgentModelPreset(
                    id: "claude-sonnet",
                    displayName: "Sonnet",
                    modelArgument: "sonnet",
                    subtitle: "Balanced speed & quality"
                ),
                AgentModelPreset(
                    id: "claude-haiku",
                    displayName: "Haiku",
                    modelArgument: "haiku",
                    subtitle: "Fast & lightweight"
                ),
                interactivePreset,
            ]

        case .antigravity:
            return [
                AgentModelPreset(
                    id: "agy-gemini-4-neon-high",
                    displayName: "Gemini Neon (High)",
                    modelArgument: "gemini-4-neon-high",
                    subtitle: "gemini-4-neon-high"
                ),
                AgentModelPreset(
                    id: "agy-gemini-4-neon-medium",
                    displayName: "Gemini Neon (Medium)",
                    modelArgument: "gemini-4-neon-medium",
                    subtitle: "gemini-4-neon-medium"
                ),
                AgentModelPreset(
                    id: "agy-gemini-4-carbon-medium",
                    displayName: "Gemini Carbon (Medium)",
                    modelArgument: "gemini-4-carbon-medium",
                    subtitle: "gemini-4-carbon-medium"
                ),
                AgentModelPreset(
                    id: "agy-gemini-4-hydrogen-high",
                    displayName: "Gemini Hydrogen (High)",
                    modelArgument: "gemini-4-hydrogen-high",
                    subtitle: "gemini-4-hydrogen-high"
                ),
                AgentModelPreset(
                    id: "agy-claude-opus-5-5-high",
                    displayName: "Claude Opus 5.5 (High)",
                    modelArgument: "claude-opus-5-5-high",
                    subtitle: "claude-opus-5-5-high"
                ),
                AgentModelPreset(
                    id: "agy-claude-sonnet-5-5-high",
                    displayName: "Claude Sonnet 5.5 (High)",
                    modelArgument: "claude-sonnet-5-5-high",
                    subtitle: "claude-sonnet-5-5-high"
                ),
                interactivePreset,
            ]

        case .codex:
            return [
                AgentModelPreset(
                    id: "codex-o3",
                    displayName: "o3",
                    modelArgument: "o3",
                    subtitle: "Deep reasoning"
                ),
                AgentModelPreset(
                    id: "codex-o4-mini",
                    displayName: "o4-mini",
                    modelArgument: "o4-mini",
                    subtitle: "Fast reasoning"
                ),
                AgentModelPreset(
                    id: "codex-gpt-5",
                    displayName: "gpt-5",
                    modelArgument: "gpt-5",
                    subtitle: "Flagship model"
                ),
                interactivePreset,
            ]

        case .generic:
            return [
                AgentModelPreset(
                    id: "generic-sonnet",
                    displayName: "Sonnet",
                    modelArgument: "sonnet",
                    subtitle: "Balanced speed & quality"
                ),
                AgentModelPreset(
                    id: "generic-opus",
                    displayName: "Opus",
                    modelArgument: "opus",
                    subtitle: "Deep reasoning"
                ),
                AgentModelPreset(
                    id: "generic-o3",
                    displayName: "o3",
                    modelArgument: "o3",
                    subtitle: "Deep reasoning"
                ),
                interactivePreset,
            ]
        }
    }

    /// Returns `"/model <arg>"` when `preset.modelArgument` is non-empty, otherwise `"/model"`.
    static func switchCommand(for preset: AgentModelPreset) -> String {
        if let arg = preset.modelArgument?.trimmingCharacters(in: .whitespacesAndNewlines),
           !arg.isEmpty {
            return "/model \(arg)"
        }
        return "/model"
    }

    /// Builds `"/model <trimmed>"` from a user-entered custom model identifier, or `nil` if blank.
    static func customSwitchCommand(modelID: String) -> String? {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return "/model \(trimmed)"
    }

    /// Builds CLI `--model <arg>` launch flags when `modelID` is non-empty.
    static func launchFlagArguments(modelID: String?, agentSlug: String) -> String? {
        guard let raw = modelID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        _ = agentSlug
        let arg = isShellSafeToken(raw) ? raw : AgentSkillDiscovery.shellSingleQuote(raw)
        return "--model \(arg)"
    }

    /// Combines user-entered `extraArgs` with an optional launch-time `modelID`.
    static func combinedLaunchExtraArgs(
        extraArgs: String,
        modelID: String?,
        agentSlug: String
    ) -> String {
        let trimmedExtra = extraArgs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let modelFlag = launchFlagArguments(modelID: modelID, agentSlug: agentSlug) else {
            return trimmedExtra
        }
        if trimmedExtra.isEmpty {
            return modelFlag
        }
        return "\(trimmedExtra) \(modelFlag)"
    }

    static let interactivePreset = AgentModelPreset(
        id: "interactive",
        displayName: "Interactive Picker",
        modelArgument: nil,
        subtitle: "Open /model menu"
    )

    // MARK: - Private

    private enum AgentFamily {
        case claude
        case antigravity
        case codex
        case generic
    }

    private static func resolveAgentFamily(slug: String, fallbackName: String) -> AgentFamily {
        for candidate in [slug, fallbackName] {
            let normalized = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty else { continue }
            if normalized == "claude" || normalized.contains("claude") {
                return .claude
            }
            if normalized == "agy"
                || normalized == "antigravity"
                || normalized.contains("antigravity")
                || containsStandaloneToken("agy", in: normalized) {
                return .antigravity
            }
            if normalized == "codex" || normalized.contains("codex") {
                return .codex
            }
        }
        return .generic
    }

    private static func containsStandaloneToken(_ token: String, in text: String) -> Bool {
        text
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .contains(token)
    }

    private static func isShellSafeToken(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || scalar == "-"
                || scalar == "_"
                || scalar == "."
                || scalar == "/"
                || scalar == ":"
                || scalar == "@"
        }
    }
}

// MARK: - Live Remote Model Discovery

/// Pure, POSIX-shell-safe remote CLI model discovery command builder and parser.
enum AgentModelDiscovery {
    private enum DiscoveryKind {
        case antigravity
        case opencode
        case codex
        case claude
        case aider
    }

    private static let loginPathSetup = [
        "PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\";",
        "for d in \"$HOME\"/.nvm/versions/node/*/bin; do [ -d \"$d\" ] && PATH=\"$d:$PATH\"; done;",
        "export PATH;",
    ].joined(separator: " ")

    private static let ignoredLinePrefixes: [String] = [
        "fetching ",
        "loading ",
        "available models",
        "models:",
        "warning:",
        "error:",
        "usage:",
        "note:",
        "#",
    ]

    /// Builds a POSIX-safe, login-shell-aware command that queries live available models
    /// for the given agent on a remote host, or returns `nil` for unknown agent families.
    static func listModelsCommand(forSlug slug: String, fallbackName: String = "") -> String? {
        guard let kind = resolveDiscoveryKind(slug: slug, fallbackName: fallbackName) else {
            return nil
        }

        let body: String
        switch kind {
        case .antigravity:
            body = "command -v agy >/dev/null 2>&1 && agy models 2>/dev/null"

        case .opencode:
            body = "command -v opencode >/dev/null 2>&1 && opencode models 2>/dev/null | head -n 60"

        case .codex:
            let tomlAwk = #"/^[[:space:]]*model[[:space:]]*=/{sub(/^[^=]*=[[:space:]]*/,"");sub(/[[:space:]]*#.*$/,"");gsub(/["'\''\r]/,"");gsub(/^[[:space:]]+|[[:space:]]+$/,"");if($0!="")print $0;exit}"#
            let pythonReader = #"import json,os;p=os.path.expanduser("~/.codex/models_cache.json");d=json.load(open(p));items=d if isinstance(d,list) else (d.get("models") or d.get("data") or []);[print(m.strip()) if isinstance(m,str) and m.strip() else (print(f"{(m.get('slug') or m.get('id')).strip()}\t{(m.get('display_name') or m.get('name') or '').strip()}" if isinstance(m.get('display_name') or m.get('name'),str) and (m.get('display_name') or m.get('name')).strip() and (m.get('display_name') or m.get('name')).strip()!=(m.get('slug') or m.get('id')).strip() else (m.get('slug') or m.get('id')).strip()) if isinstance(m,dict) and isinstance(m.get('slug') or m.get('id'),str) and (m.get('slug') or m.get('id')).strip() else None) for m in items]"#
            let jsonAwk = #"/\"(slug|id)\"[[:space:]]*:[[:space:]]*\"[^\"]+\"/{s=$0;sub(/.*\"(slug|id)\"[[:space:]]*:[[:space:]]*\"/,"",s);sub(/\".*/,"",s);if(s!="")print s}"#
            body = [
                "if [ -f \"$HOME/.codex/config.toml\" ]; then awk \(AgentSkillDiscovery.shellSingleQuote(tomlAwk)) \"$HOME/.codex/config.toml\" 2>/dev/null; fi;",
                "if [ -f \"$HOME/.codex/models_cache.json\" ]; then",
                "if command -v python3 >/dev/null 2>&1; then python3 -c \(AgentSkillDiscovery.shellSingleQuote(pythonReader)) 2>/dev/null;",
                "else awk \(AgentSkillDiscovery.shellSingleQuote(jsonAwk)) \"$HOME/.codex/models_cache.json\" 2>/dev/null; fi;",
                "fi",
            ].joined(separator: " ")

        case .claude:
            let pythonReader = #"import json,os;p=os.path.expanduser("~/.claude/settings.json");d=json.load(open(p));m=d.get("model");print(m.strip()) if isinstance(m,str) and m.strip() else None"#
            let jsonAwk = #"/\"model\"[[:space:]]*:[[:space:]]*\"[^\"]+\"/{s=$0;sub(/.*\"model\"[[:space:]]*:[[:space:]]*\"/,"",s);sub(/\".*/,"",s);if(s!="")print s;exit}"#
            body = [
                "if [ -f \"$HOME/.claude/settings.json\" ]; then",
                "if command -v python3 >/dev/null 2>&1; then python3 -c \(AgentSkillDiscovery.shellSingleQuote(pythonReader)) 2>/dev/null;",
                "else awk \(AgentSkillDiscovery.shellSingleQuote(jsonAwk)) \"$HOME/.claude/settings.json\" 2>/dev/null; fi;",
                "fi",
            ].joined(separator: " ")

        case .aider:
            let yamlAwk = #"/^[[:space:]]*model:[[:space:]]*/{sub(/^[[:space:]]*model:[[:space:]]*/,"");sub(/[[:space:]]+#.*$/,"");gsub(/["'\''\r]/,"");gsub(/^[[:space:]]+|[[:space:]]+$/,"");if($0!="")print $0;exit}"#
            body = "if [ -f \"$HOME/.aider.conf.yml\" ]; then awk \(AgentSkillDiscovery.shellSingleQuote(yamlAwk)) \"$HOME/.aider.conf.yml\" 2>/dev/null; fi"
        }

        let script = "\(loginPathSetup) \(body)"
        return "LC_ALL=C sh -c \(AgentSkillDiscovery.shellSingleQuote(script))"
    }

    /// Parses live model output from a remote CLI or config file into deduplicated `AgentModelPreset`s.
    /// Falls back to `AgentModelCatalog.presets(forSlug:fallbackName:)` (concrete models only)
    /// when `stdout` yields zero models.
    static func parseModels(
        from stdout: String,
        forSlug slug: String,
        fallbackName: String = ""
    ) -> [AgentModelPreset] {
        let live = parseLiveModels(from: stdout, forSlug: slug, fallbackName: fallbackName)
        if !live.isEmpty {
            return live
        }
        return AgentModelCatalog.presets(forSlug: slug, fallbackName: fallbackName)
            .filter { $0.modelArgument != nil }
    }

    /// Parses only genuinely discovered models from `stdout` (returning `[]` when nothing valid
    /// was emitted, without falling back to static catalog defaults).
    static func parseLiveModels(
        from stdout: String,
        forSlug slug: String,
        fallbackName: String = ""
    ) -> [AgentModelPreset] {
        guard !stdout.isEmpty else { return [] }

        let cleaned = stripANSI(stdout)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let kind = resolveDiscoveryKind(slug: slug, fallbackName: fallbackName)
        let canonicalCatalog = AgentModelCatalog.presets(forSlug: slug, fallbackName: fallbackName)
            .filter { $0.modelArgument != nil }
        let canonicalByArg: [String: AgentModelPreset] = Dictionary(
            uniqueKeysWithValues: canonicalCatalog.compactMap { preset in
                guard let arg = preset.modelArgument else { return nil }
                return (arg.lowercased(), preset)
            }
        )

        var seen: Set<String> = []
        var result: [AgentModelPreset] = []

        func appendIfUnique(_ preset: AgentModelPreset) {
            guard let arg = preset.modelArgument?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !arg.isEmpty else {
                return
            }
            let key = arg.lowercased()
            guard seen.insert(key).inserted else { return }
            result.append(preset)
        }

        for rawLine in cleaned.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }
            if isIgnoredStatusLine(trimmedLine) { continue }

            if let tabIndex = line.firstIndex(of: "\t") {
                let rawID = String(line[..<tabIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawDisplay = String(line[line.index(after: tabIndex)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard isValidModelID(rawID) else { continue }

                let displayName = rawDisplay.isEmpty ? rawID : rawDisplay
                let preset = AgentModelPreset(
                    id: "discovered-\(slug.lowercased())-\(rawID.lowercased())",
                    displayName: displayName,
                    modelArgument: rawID,
                    subtitle: rawID
                )
                appendIfUnique(preset)
            } else {
                guard isValidModelID(trimmedLine) else { continue }

                if let slashIndex = trimmedLine.firstIndex(of: "/") {
                    let provider = String(trimmedLine[..<slashIndex])
                    let modelPart = String(trimmedLine[trimmedLine.index(after: slashIndex)...])
                    guard !provider.isEmpty, !modelPart.isEmpty else { continue }

                    let preset = AgentModelPreset(
                        id: "discovered-\(slug.lowercased())-\(trimmedLine.lowercased())",
                        displayName: modelPart,
                        modelArgument: trimmedLine,
                        subtitle: provider
                    )
                    appendIfUnique(preset)
                } else if let canonical = canonicalByArg[trimmedLine.lowercased()] {
                    appendIfUnique(canonical)
                } else {
                    let subtitle: String
                    switch kind {
                    case .claude, .codex, .aider:
                        subtitle = result.isEmpty ? "Configured default" : trimmedLine
                    default:
                        subtitle = trimmedLine
                    }
                    let preset = AgentModelPreset(
                        id: "discovered-\(slug.lowercased())-\(trimmedLine.lowercased())",
                        displayName: trimmedLine,
                        modelArgument: trimmedLine,
                        subtitle: subtitle
                    )
                    appendIfUnique(preset)
                }
            }
        }

        // For Claude Code, `~/.claude/settings.json` only stores the configured default model;
        // always keep Claude's canonical aliases (`opus`, `sonnet`, `haiku`) right below it.
        if kind == .claude, !result.isEmpty {
            for canonical in canonicalCatalog {
                appendIfUnique(canonical)
            }
        }

        return result
    }

    // MARK: - Helpers

    private static func resolveDiscoveryKind(slug: String, fallbackName: String) -> DiscoveryKind? {
        for candidate in [slug, fallbackName] {
            let normalized = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty else { continue }
            if normalized == "agy"
                || normalized == "antigravity"
                || normalized.contains("antigravity")
                || containsStandaloneToken("agy", in: normalized) {
                return .antigravity
            }
            if normalized == "opencode" || normalized.contains("opencode") {
                return .opencode
            }
            if normalized == "codex" || normalized.contains("codex") {
                return .codex
            }
            if normalized == "claude" || normalized.contains("claude") {
                return .claude
            }
            if normalized == "aider" || normalized.contains("aider") {
                return .aider
            }
        }
        return nil
    }

    private static func containsStandaloneToken(_ token: String, in text: String) -> Bool {
        text
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .contains(token)
    }

    private static func isIgnoredStatusLine(_ trimmed: String) -> Bool {
        if trimmed.hasSuffix("...") || trimmed.hasSuffix("…") {
            return true
        }
        let lowered = trimmed.lowercased()
        if ignoredLinePrefixes.contains(where: { lowered.hasPrefix($0) }) {
            return true
        }
        if trimmed.allSatisfy({ $0 == "-" || $0 == "=" || $0 == "─" || $0 == "━" || $0.isWhitespace }) {
            return true
        }
        return false
    }

    private static func isValidModelID(_ candidate: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        guard !candidate.contains(where: \.isWhitespace) else { return false }
        guard !candidate.hasPrefix("-"), !candidate.hasPrefix("/") else { return false }
        guard !candidate.contains("://") else { return false }
        guard !candidate.hasSuffix("..."), !candidate.hasSuffix("…") else { return false }
        return true
    }

    private static func stripANSI(_ input: String) -> String {
        guard input.contains("\u{001B}") else { return input }
        let scalars = Array(input.unicodeScalars)
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(scalars.count)

        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if s.value == 0x1B {
                i += 1
                guard i < scalars.count else { break }
                let next = scalars[i]
                if next == "[" {
                    i += 1
                    while i < scalars.count {
                        let c = scalars[i].value
                        i += 1
                        if c >= 0x40 && c <= 0x7E {
                            break
                        }
                    }
                } else if next == "]" {
                    i += 1
                    while i < scalars.count {
                        let c = scalars[i].value
                        if c == 0x07 {
                            i += 1
                            break
                        }
                        if c == 0x1B, i + 1 < scalars.count, scalars[i + 1] == "\\" {
                            i += 2
                            break
                        }
                        i += 1
                    }
                } else {
                    i += 1
                }
            } else {
                out.append(s)
                i += 1
            }
        }
        return String(String.UnicodeScalarView(out))
    }
}

/// In-memory per-(hostID, agentSlug) cache for discovered remote models so reopening
/// the Launch sheet or switching chats renders live models instantaneously.
@MainActor
final class AgentModelDiscoveryCache {
    static let shared = AgentModelDiscoveryCache()

    struct Key: Hashable, Sendable {
        let hostID: UUID
        let agentSlug: String

        init(hostID: UUID, agentSlug: String) {
            self.hostID = hostID
            self.agentSlug = agentSlug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    private struct Entry {
        let models: [AgentModelPreset]
        let fetchedAt: Date
    }

    private var entries: [Key: Entry] = [:]
    let ttl: TimeInterval

    init(ttl: TimeInterval = 300) {
        self.ttl = ttl
    }

    func models(
        forHostID hostID: UUID,
        agentSlug: String,
        now: Date = Date()
    ) -> [AgentModelPreset]? {
        let key = Key(hostID: hostID, agentSlug: agentSlug)
        guard let entry = entries[key] else { return nil }
        guard now.timeIntervalSince(entry.fetchedAt) <= ttl else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.models
    }

    func store(
        _ models: [AgentModelPreset],
        forHostID hostID: UUID,
        agentSlug: String,
        now: Date = Date()
    ) {
        guard !models.isEmpty else { return }
        let key = Key(hostID: hostID, agentSlug: agentSlug)
        entries[key] = Entry(models: models, fetchedAt: now)
    }

    func invalidate(forHostID hostID: UUID? = nil) {
        if let hostID {
            entries = entries.filter { $0.key.hostID != hostID }
        } else {
            entries.removeAll()
        }
    }
}
