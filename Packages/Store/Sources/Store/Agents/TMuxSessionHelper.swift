import Foundation

/// Pure, POSIX-shell-safe command builder and parser for managing `tmux`-backed AI agent sessions.
public enum TMuxSessionHelper {
    public static let sessionPrefix = "termapp-ai-"
    public static let tmuxMissingMarker = "TERMAPP_TMUX_MISSING"
    public static let panesBeginMarker = "TERMAPP_PANES_BEGIN"
    public static let launchedSessionNameMarker = "TERMAPP_SESSION_NAME:"
    public static let peekSessionBeginMarker = "___AMBERTTY_SESSION_BEGIN___"
    public static let peekSessionEndMarker = "___AMBERTTY_SESSION_END___"
    /// Printable ASCII field delimiter used in `tmux -F` format strings so `LC_ALL=C` / `LC_CTYPE=C`
    /// never sanitizes control characters (such as `\t`) into `_`.
    public static let fieldSeparator = "|@|"

    private static let standardPATH = "$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin"
    private static let scanPATH = "$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin:/home/linuxbrew/.linuxbrew/bin:$PATH"
    private static let bracketedPasteBegin = "\u{1B}[200~"
    private static let bracketedPasteEnd = "\u{1B}[201~"

    /// Parsed metadata for a remote `tmux` session returned by `listSessionsCommand()`.
    public struct RemoteAISession: Identifiable, Codable, Sendable, Hashable {
        public let id: String
        public var sessionName: String
        public var agentSlug: String
        public var projectSlug: String
        public var isAttached: Bool
        public var windowCount: Int
        public var createdAt: Date?
        public var lastActivityAt: Date?
        public var currentPath: String?
        public var isTermAppManaged: Bool = true
        public var detectedCommand: String? = nil
        public var paneCount: Int = 1

        /// `true` for TermApp-managed sessions or any `tmux` session running a recognized AI CLI.
        public var isAISession: Bool {
            isTermAppManaged || !agentSlug.isEmpty
        }

        public init(
            sessionName: String,
            agentSlug: String,
            projectSlug: String,
            isAttached: Bool,
            windowCount: Int,
            createdAt: Date? = nil,
            lastActivityAt: Date? = nil,
            currentPath: String? = nil,
            isTermAppManaged: Bool = true,
            detectedCommand: String? = nil,
            paneCount: Int = 1
        ) {
            self.id = sessionName
            self.sessionName = sessionName
            self.agentSlug = agentSlug
            self.projectSlug = projectSlug
            self.isAttached = isAttached
            self.windowCount = windowCount
            self.createdAt = createdAt
            self.lastActivityAt = lastActivityAt
            self.currentPath = currentPath
            self.isTermAppManaged = isTermAppManaged
            self.detectedCommand = detectedCommand
            self.paneCount = max(1, paneCount)
        }

        private enum CodingKeys: String, CodingKey {
            case id
            case sessionName
            case agentSlug
            case projectSlug
            case isAttached
            case windowCount
            case createdAt
            case lastActivityAt
            case currentPath
            case isTermAppManaged
            case detectedCommand
            case paneCount
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let sessionName = try container.decode(String.self, forKey: .sessionName)
            self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? sessionName
            self.sessionName = sessionName
            self.agentSlug = try container.decode(String.self, forKey: .agentSlug)
            self.projectSlug = try container.decode(String.self, forKey: .projectSlug)
            self.isAttached = try container.decode(Bool.self, forKey: .isAttached)
            self.windowCount = try container.decode(Int.self, forKey: .windowCount)
            self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
            self.lastActivityAt = try container.decodeIfPresent(Date.self, forKey: .lastActivityAt)
            self.currentPath = try container.decodeIfPresent(String.self, forKey: .currentPath)
            self.isTermAppManaged = try container.decodeIfPresent(Bool.self, forKey: .isTermAppManaged)
                ?? sessionName.hasPrefix(TMuxSessionHelper.sessionPrefix)
            self.detectedCommand = try container.decodeIfPresent(String.self, forKey: .detectedCommand)
            self.paneCount = max(1, try container.decodeIfPresent(Int.self, forKey: .paneCount) ?? 1)
        }
    }

    /// Parsed subdirectory listing returned by `listDirectoriesCommand(in:)`.
    public struct RemoteDirectoryListing: Codable, Sendable, Equatable {
        public var currentPath: String
        public var directories: [String]

        public init(currentPath: String, directories: [String]) {
            self.currentPath = currentPath
            self.directories = directories
        }
    }

    /// Package managers detected on a remote host for 1-tap `tmux` installation.
    public enum RemotePackageManager: String, Codable, Sendable, Equatable, CaseIterable {
        case brew
        case apt
        case dnf
        case yum
        case pacman
        case apk
        case zypper
        case pkg
        case unknown

        public var displayName: String {
            switch self {
            case .brew: "Homebrew"
            case .apt: "APT"
            case .dnf: "DNF"
            case .yum: "YUM"
            case .pacman: "Pacman"
            case .apk: "APK"
            case .zypper: "Zypper"
            case .pkg: "pkg"
            case .unknown: "Unknown"
            }
        }
    }

    /// Result of probing a remote host for `tmux`, root privilege, and available package manager.
    public struct TMuxAvailability: Codable, Sendable, Equatable {
        public let isInstalled: Bool
        public let packageManager: RemotePackageManager
        public let isRoot: Bool

        public init(isInstalled: Bool, packageManager: RemotePackageManager, isRoot: Bool) {
            self.isInstalled = isInstalled
            self.packageManager = packageManager
            self.isRoot = isRoot
        }
    }

    /// Combined metadata and captured pane text for a single `tmux` session returned by `listAndPeekSessionsCommand`.
    public struct TMuxPeekedSession: Equatable, Hashable, Sendable {
        public let sessionName: String
        public let currentPath: String
        public let currentCommand: String
        public let paneOutput: String
        public let paneCount: Int
        public let isAttached: Bool
        public let windowCount: Int
        public let createdAt: Date?
        public let lastActivityAt: Date?
        public let paneCommands: [String]
        public let paneTitle: String?

        public init(
            sessionName: String,
            currentPath: String,
            currentCommand: String,
            paneOutput: String,
            paneCount: Int = 1,
            isAttached: Bool = false,
            windowCount: Int = 1,
            createdAt: Date? = nil,
            lastActivityAt: Date? = nil,
            paneCommands: [String] = [],
            paneTitle: String? = nil
        ) {
            self.sessionName = sessionName
            self.currentPath = currentPath
            self.currentCommand = currentCommand
            self.paneOutput = paneOutput
            self.paneCount = max(1, paneCount)
            self.isAttached = isAttached
            self.windowCount = max(1, windowCount)
            self.createdAt = createdAt
            self.lastActivityAt = lastActivityAt
            self.paneCommands = paneCommands
            self.paneTitle = paneTitle
        }
    }

    /// Parsed metadata for a single `tmux` pane returned by `listSessionPanesCommand(sessionName:)`.
    public struct TMuxPaneInfo: Identifiable, Codable, Sendable, Hashable {
        public var id: String { paneID }
        public let paneID: String
        public let windowIndex: Int
        public let paneIndex: Int
        public let currentCommand: String
        public let currentPath: String?
        public let isActive: Bool
        public let title: String?

        public init(
            paneID: String,
            windowIndex: Int,
            paneIndex: Int,
            currentCommand: String,
            currentPath: String? = nil,
            isActive: Bool = false,
            title: String? = nil
        ) {
            self.paneID = paneID
            self.windowIndex = windowIndex
            self.paneIndex = paneIndex
            self.currentCommand = currentCommand
            self.currentPath = currentPath
            self.isActive = isActive
            self.title = title
        }
    }

    // MARK: - Quoting & Naming

    /// Wraps `value` in POSIX single quotes, escaping embedded single quotes as `'\''`.
    public static func shellQuote(_ value: String) -> String {
        let withoutNul = value.replacingOccurrences(of: "\0", with: "")
        let escaped = withoutNul.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    /// Builds a deterministic, `tmux`-safe session name (`[a-z0-9-]`), e.g. `termapp-ai-claude-term-app`.
    public static func sessionName(agentSlug: String, workingDirectory: String) -> String {
        let safeAgent = sanitizeSlug(agentSlug, maxLength: 20, fallback: "agent")
        let projectSlug = projectSlug(from: workingDirectory)
        return "\(sessionPrefix)\(safeAgent)-\(projectSlug)"
    }

    /// Builds a unique, `tmux`-safe session name by appending an optional sanitized label and `-2`, `-3`, ... on collisions.
    public static func nextUniqueSessionName(
        agentSlug: String,
        workingDirectory: String,
        existingNames: Set<String>,
        customSuffix: String? = nil
    ) -> String {
        let base = sessionName(agentSlug: agentSlug, workingDirectory: workingDirectory)
        let safeSuffix = customSuffix.map { sanitizeSlug($0, maxLength: 16, fallback: "") } ?? ""
        let candidate = safeSuffix.isEmpty ? base : "\(base)-\(safeSuffix)"
        if !existingNames.contains(candidate) {
            return candidate
        }
        var suffixNumber = 2
        while true {
            let numbered = "\(candidate)-\(suffixNumber)"
            if !existingNames.contains(numbered) {
                return numbered
            }
            suffixNumber += 1
        }
    }

    /// Expands a leading `~` / `~/` safely into `"$HOME"` while single-quoting literal path suffixes.
    public static func shellPathExpression(for path: String) -> String {
        let cleaned = stripControlNewlines(path)
        let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == "~" || trimmed == "~/" {
            return "\"$HOME\""
        }
        if trimmed.hasPrefix("~/") {
            let rest = String(trimmed.dropFirst(2))
            if rest.isEmpty {
                return "\"$HOME\""
            }
            return "\"$HOME\"/\(shellQuote(rest))"
        }
        return shellQuote(cleaned)
    }

    private static func stripControlNewlines(_ value: String) -> String {
        String(value.unicodeScalars.filter { scalar in
            scalar.value != 0 && !CharacterSet.newlines.contains(scalar)
        })
    }

    private static func quotedSessionTarget(_ sessionName: String) -> String {
        let clean = stripControlNewlines(sessionName)
        return shellQuote("=\(clean)")
    }

    private static func sanitizedPaneID(_ paneID: String?) -> String? {
        guard let paneID else { return nil }
        let clean = stripControlNewlines(paneID).trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? nil : clean
    }

    /// Sanitizes an arbitrary string into a lowercase `[a-z0-9-]` slug bounded to `maxLength`.
    static func sanitizeSlug(_ raw: String, maxLength: Int = 32, fallback: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()

        var result = ""
        result.reserveCapacity(min(folded.count, maxLength))
        var pendingHyphen = false

        for scalar in folded.unicodeScalars {
            let isASCIIAlnum = (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
            if isASCIIAlnum {
                if pendingHyphen && !result.isEmpty {
                    if result.count + 1 >= maxLength { break }
                    result.append("-")
                }
                pendingHyphen = false
                if result.count >= maxLength { break }
                result.unicodeScalars.append(scalar)
            } else if !result.isEmpty {
                pendingHyphen = true
            }
        }

        while result.hasSuffix("-") {
            result.removeLast()
        }

        return result.isEmpty ? fallback : result
    }

    public static func projectSlug(from workingDirectory: String) -> String {
        var trimmed = workingDirectory
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty || trimmed == "~" || trimmed == "~/" || trimmed == "$HOME" || trimmed == "$HOME/" {
            return "home"
        }
        if trimmed == "/" {
            return "root"
        }

        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        let basename: String
        if let lastSlash = trimmed.lastIndex(of: "/") {
            basename = String(trimmed[trimmed.index(after: lastSlash)...])
        } else {
            basename = trimmed
        }

        if basename == "." || basename == ".." {
            return "home"
        }
        return sanitizeSlug(basename, maxLength: 28, fallback: "project")
    }

    // MARK: - Command Generation

    /// Builds a single-line POSIX command that creates or reattaches a `tmux` session running `agent`.
    ///
    /// Prepends common CLI tool directories to `PATH` if not already present, handles `~/` expansion
    /// safely, drops to `$SHELL` if the agent exits so diagnostics remain visible, and prints a clear
    /// fallback message before running directly if `tmux` is not installed on the host.
    /// When `forceNewSession` is `true`, probes `tmux has-session` and increments `-2`, `-3`, ...
    /// so a brand-new parallel session is always created without reattaching to an existing one.
    private static func resolveSessionName(
        agent: AIAgentDescriptor,
        workingDirectory: String,
        sessionName: String?
    ) -> String {
        if let sessionName {
            let trimmed = sessionName
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return Self.sessionName(agentSlug: agent.slug, workingDirectory: workingDirectory)
    }

    private static func buildAgentCommandScripts(
        agent: AIAgentDescriptor,
        extraArgs: String
    ) -> (innerCommand: String, fallbackScript: String) {
        let commandParts = [agent.command, agent.defaultArgs, extraArgs]
            .map {
                $0.replacingOccurrences(of: "\0", with: "")
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
        let agentCmd = commandParts.isEmpty ? "\"${SHELL:-sh}\"" : commandParts.joined(separator: " ")

        let pathExport = "export PATH=\"\(standardPATH):$PATH\""
        let innerPathPrefix = agentCmd.contains("export PATH=") ? "" : "\(pathExport); "
        let innerScript =
            "\(innerPathPrefix)\(agentCmd); _st=$?; printf \"\\n[agent exited (%s) - starting shell]\\n\" \"$_st\"; exec \"${SHELL:-sh}\" -l"
        let fallbackScript = "\(innerPathPrefix)\(agentCmd)"
        return (innerCommand: "sh -lc \(shellQuote(innerScript))", fallbackScript: fallbackScript)
    }

    /// Builds a shell-agnostic command line (`sh -lc '...'`) suitable for sending directly to an
    /// interactive login shell (`zsh`, `bash`, `sh`, `fish`) after an AI agent CLI has exited,
    /// changing into `workingDirectory` and relaunching `agent` cleanly.
    public static func relaunchInShellCommand(
        agent: AIAgentDescriptor,
        workingDirectory: String,
        extraArgs: String = ""
    ) -> String {
        let commandParts = [agent.command, agent.defaultArgs, extraArgs]
            .map {
                $0.replacingOccurrences(of: "\0", with: "")
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
        let agentCmd = commandParts.isEmpty ? "\"${SHELL:-sh}\"" : commandParts.joined(separator: " ")
        let dirExpr = shellPathExpression(for: workingDirectory)
        let pathExport = "export PATH=\"\(standardPATH):$PATH\""
        let innerPathPrefix = agentCmd.contains("export PATH=") ? "" : "\(pathExport); "
        let script =
            "\(innerPathPrefix)cd -- \(dirExpr) && \(agentCmd); _st=$?; printf \"\\n[agent exited (%s) - starting shell]\\n\" \"$_st\""
        return "sh -lc \(shellQuote(script))"
    }

    public static func launchOrAttachCommand(
        agent: AIAgentDescriptor,
        workingDirectory: String,
        extraArgs: String = "",
        sessionName: String? = nil,
        forceNewSession: Bool = false
    ) -> String {
        let resolvedName = resolveSessionName(
            agent: agent,
            workingDirectory: workingDirectory,
            sessionName: sessionName
        )

        let quotedSession = shellQuote(resolvedName)
        let dirExpr = shellPathExpression(for: workingDirectory)
        let scripts = buildAgentCommandScripts(agent: agent, extraArgs: extraArgs)

        let pathExport = "export PATH=\"\(standardPATH):$PATH\""
        let guardedPathExport = "case \":$PATH:\" in *\":\(standardPATH):\"*) ;; *) \(pathExport);; esac"

        let quotedInnerCmd = shellQuote(scripts.innerCommand)
        let fallbackScript = scripts.fallbackScript

        let missingTmuxNotice = shellQuote(
            "tmux is not installed on this host. Install tmux for persistent AI sessions - running directly in this shell."
        )

        let tmuxStep: String
        if forceNewSession {
            tmuxStep = "_base=\(quotedSession); _target=\"$_base\"; _n=2; while tmux has-session -t \"=$_target\" 2>/dev/null; do _target=\"${_base}-${_n}\"; _n=$((_n + 1)); done; tmux new-session -s \"$_target\" -c \(dirExpr) \(quotedInnerCmd) \\; set-option mouse on \\; set-option history-limit 50000"
        } else {
            tmuxStep = "tmux new-session -A -s \(quotedSession) -c \(dirExpr) \(quotedInnerCmd) \\; set-option mouse on \\; set-option history-limit 50000"
        }

        return "\(guardedPathExport); if command -v tmux >/dev/null 2>&1; then \(tmuxStep); else printf '%s\\n' \(missingTmuxNotice); cd -- \(dirExpr) && sh -lc \(shellQuote(fallbackScript)); fi"
    }

    /// Builds a shell-agnostic POSIX command (`sh -c '...'`) that launches `agent` in a detached `tmux` session
    /// without attaching to it, enabling headless startup over an exec channel.
    ///
    /// Exports `PATH` with `scanPATH` and checks for `tmux`; if missing, prints `TERMAPP_TMUX_MISSING` to stdout
    /// and exits `1`. When `forceNewSession` is `true`, probes `tmux has-session` incrementing `-2`, `-3`, ...
    /// until unique and creates the session detached with `mouse on` and `history-limit 50000`. When
    /// `forceNewSession` is `false`, reuses an existing session if present or creates it detached otherwise.
    /// Prints `TERMAPP_SESSION_NAME:<resolved_target>` on stdout and exits `0` on success.
    public static func launchDetachedCommand(
        agent: AIAgentDescriptor,
        workingDirectory: String,
        extraArgs: String = "",
        sessionName: String? = nil,
        forceNewSession: Bool = true
    ) -> String {
        let resolvedName = resolveSessionName(
            agent: agent,
            workingDirectory: workingDirectory,
            sessionName: sessionName
        )
        let quotedSession = shellQuote(resolvedName)
        let dirExpr = shellPathExpression(for: workingDirectory)
        let scripts = buildAgentCommandScripts(agent: agent, extraArgs: extraArgs)
        let quotedInnerCmd = shellQuote(scripts.innerCommand)

        let createCmd =
            "tmux new-session -d -s \"$_target\" -c \"$_dir\" \"$_cmd\" \\; set-option -t \"=${_target}:\" mouse on \\; set-option -t \"=${_target}:\" history-limit 50000"

        let launchStep: String
        if forceNewSession {
            launchStep =
                "_n=2; while tmux has-session -t \"=$_target\" 2>/dev/null; do _target=\"${_base}-${_n}\"; _n=$((_n + 1)); done; \(createCmd) || exit $?"
        } else {
            launchStep =
                "if ! tmux has-session -t \"=$_target\" 2>/dev/null; then \(createCmd) || exit $?; fi"
        }

        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "if ! command -v tmux >/dev/null 2>&1; then printf \"\(tmuxMissingMarker)\\n\"; exit 1; fi",
            "_base=\"$1\"",
            "_dir=\"$2\"",
            "_cmd=\"$3\"",
            "_target=\"$_base\"",
            launchStep,
            "printf \"\(launchedSessionNameMarker)%s\\n\" \"$_target\"",
        ].joined(separator: "; ")

        return "sh -c \(shellQuote(inner)) _ \(quotedSession) \(dirExpr) \(quotedInnerCmd)"
    }

    /// Builds a shell-agnostic POSIX command (`sh -c '...'`) to attach to an existing `tmux` session,
    /// probing alternate `tmux-$uid/*` sockets if the session is not on the default socket.
    public static func attachCommand(sessionName: String) -> String {
        let quoted = quotedSessionTarget(sessionName)
        let probe = socketProbeLoop(
            sockBody: "if tmux -S \"$sock\" has-session -t \"$target\" 2>/dev/null; then exec tmux -S \"$sock\" attach-session -t \"$target\"; fi"
        )
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "target=\"$1\"",
            "if tmux has-session -t \"$target\" 2>/dev/null; then exec tmux attach-session -t \"$target\"; fi",
            probe,
            "exec tmux attach-session -t \"$target\"",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner)) _ \(quoted)"
    }

    /// Builds a shell-agnostic POSIX command (`sh -c '...'`) to attach to an existing `tmux` session
    /// only if `tmux` is installed, probing alternate `tmux-$uid/*` sockets if needed.
    public static func safeAttachCommand(sessionName: String) -> String {
        let quoted = quotedSessionTarget(sessionName)
        let probe = socketProbeLoop(
            sockBody: "if tmux -S \"$sock\" has-session -t \"$target\" 2>/dev/null; then exec tmux -S \"$sock\" attach-session -t \"$target\"; fi"
        )
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "command -v tmux >/dev/null 2>&1 || exit 0",
            "target=\"$1\"",
            "if tmux has-session -t \"$target\" 2>/dev/null; then exec tmux attach-session -t \"$target\"; fi",
            probe,
            "exec tmux attach-session -t \"$target\"",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner)) _ \(quoted)"
    }

    /// Builds a POSIX command that checks whether `tmux` is installed, whether the user is root, and which package manager is available.
    public static func checkTmuxCommand() -> String {
        let pathExport = "export PATH=\"\(standardPATH):$PATH\""
        let tmuxCheck = "if command -v tmux >/dev/null 2>&1; then printf 'TMUX:INSTALLED\\n'; else printf 'TMUX:MISSING\\n'; fi"
        let rootCheck = "if [ \"$(id -u 2>/dev/null)\" = \"0\" ]; then printf 'ROOT:1\\n'; else printf 'ROOT:0\\n'; fi"
        let pmCheck = [
            "if command -v brew >/dev/null 2>&1; then printf 'PM:brew\\n'",
            "elif command -v apt-get >/dev/null 2>&1; then printf 'PM:apt\\n'",
            "elif command -v dnf >/dev/null 2>&1; then printf 'PM:dnf\\n'",
            "elif command -v yum >/dev/null 2>&1; then printf 'PM:yum\\n'",
            "elif command -v pacman >/dev/null 2>&1; then printf 'PM:pacman\\n'",
            "elif command -v apk >/dev/null 2>&1; then printf 'PM:apk\\n'",
            "elif command -v zypper >/dev/null 2>&1; then printf 'PM:zypper\\n'",
            "elif command -v pkg >/dev/null 2>&1; then printf 'PM:pkg\\n'",
            "else printf 'PM:unknown\\n'; fi",
        ].joined(separator: "; ")
        return "\(pathExport); \(tmuxCheck); \(rootCheck); \(pmCheck)"
    }

    /// Builds a POSIX command to install `tmux` with the given package manager, or `nil` for `.unknown`.
    public static func installTmuxCommand(
        packageManager: RemotePackageManager,
        isRoot: Bool,
        interactive: Bool
    ) -> String? {
        let pathPrefix = "export PATH=\"\(standardPATH):$PATH\"; "
        let installStep: String
        switch packageManager {
        case .unknown:
            return nil
        case .brew:
            // Homebrew refuses to run as root and manages its own prefix permissions.
            installStep = "brew install tmux"
        case .apt:
            if isRoot {
                installStep = "DEBIAN_FRONTEND=noninteractive apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y tmux"
            } else if !interactive {
                installStep = "sudo -n sh -c 'DEBIAN_FRONTEND=noninteractive apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y tmux'"
            } else {
                installStep = "sudo apt-get update && sudo apt-get install -y tmux"
            }
        case .dnf:
            installStep = sudoWrapped("dnf install -y tmux", isRoot: isRoot, interactive: interactive)
        case .yum:
            installStep = sudoWrapped("yum install -y tmux", isRoot: isRoot, interactive: interactive)
        case .pacman:
            installStep = sudoWrapped("pacman -Sy --noconfirm tmux", isRoot: isRoot, interactive: interactive)
        case .apk:
            installStep = sudoWrapped("apk add --no-cache tmux", isRoot: isRoot, interactive: interactive)
        case .zypper:
            installStep = sudoWrapped("zypper --non-interactive install tmux", isRoot: isRoot, interactive: interactive)
        case .pkg:
            installStep = sudoWrapped("pkg install -y tmux", isRoot: isRoot, interactive: interactive)
        }
        return pathPrefix + installStep
    }

    private static func sudoWrapped(_ command: String, isRoot: Bool, interactive: Bool) -> String {
        if isRoot { return command }
        return interactive ? "sudo \(command)" : "sudo -n \(command)"
    }

    /// Generates a POSIX-sh loop that probes deduplicated `tmux-$uid/*` sockets across macOS, Linux
    /// (systemd and non-systemd), and FreeBSD/OpenBSD temp and runtime directories, executing `sockBody`
    /// for each discovered socket path in `"$sock"`.
    private static func socketProbeLoop(sockBody: String) -> String {
        [
            "uid=$(id -u 2>/dev/null || echo 0)",
            "utmp=$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)",
            "seen=\"|\"",
            "for dir in /tmp /private/tmp \"${TMPDIR:-/tmp}\" \"${TMUX_TMPDIR:-}\" \"${XDG_RUNTIME_DIR:-}\" \"/run/user/$uid\" \"$utmp\" /var/folders/*/*/T /var/tmp; do [ -n \"$dir\" ] || continue",
            "sockdir=\"${dir%/}/tmux-$uid\"",
            "[ -d \"$sockdir\" ] || continue",
            "rdir=$(CDPATH=\"\" cd -- \"$sockdir\" 2>/dev/null && pwd -P || printf \"%s\" \"$sockdir\")",
            "case \"$seen\" in *\"|$rdir|\"*) continue;; esac",
            "seen=\"$seen$rdir|\"",
            "for sock in \"$rdir\"/*; do [ -S \"$sock\" ] || continue",
            sockBody,
            "done; done",
        ].joined(separator: "; ")
    }

    /// Generates a POSIX-sh `_find_pane()` helper that resolves `$name` by exact `#{session_name}`
    /// via `tmux "$@" list-panes -a`, preferring the active pane (`#{pane_active} == 1`) and falling
    /// back to the first matching pane for that session. Sets `_pid` (e.g. `%0`) and returns `0` if
    /// found, `1` otherwise. Contains zero single quotes so `sh -c '...'` is safe under all shells.
    private static func resolvePaneHelper() -> String {
        let sep = fieldSeparator
        let findPaneFunc = [
            "_find_pane() {",
            "_pid=\"\";",
            "_lp=$(tmux \"$@\" list-panes -a -F \"#{session_name}\(sep)#{pane_active}\(sep)#{pane_id}\" 2>/dev/null || true);",
            "if [ -n \"$_lp\" ]; then",
            "set -f; IFS=\"$_nl\";",
            "for _line in $_lp; do",
            "[ -n \"$_line\" ] || continue;",
            "_sn=${_line%%\"\(sep)\"*};",
            "if [ \"x$_sn\" = \"x$name\" ]; then",
            "_rest=${_line#*\"\(sep)\"};",
            "_act=${_rest%%\"\(sep)\"*};",
            "_id=${_rest#*\"\(sep)\"};",
            "if [ -n \"$_id\" ]; then",
            "if [ \"$_act\" = \"1\" ]; then _pid=\"$_id\"; break; fi;",
            "if [ -z \"$_pid\" ]; then _pid=\"$_id\"; fi;",
            "fi;",
            "fi;",
            "done;",
            "IFS=\"$_old_ifs\"; set +f;",
            "fi;",
            "[ -n \"$_pid\" ];",
            "}",
        ].joined(separator: " ")
        return [
            "_nl=$(printf \"\\nX\"); _nl=${_nl%X}",
            "_old_ifs=\"$IFS\"",
            findPaneFunc,
        ].joined(separator: "; ")
    }

    /// Builds a shell-agnostic POSIX command (`sh -c '...'`) to kill a specific `tmux` session.
    ///
    /// Resolves `sessionName` via an exact `#{session_name}` lookup from `list-sessions` and kills
    /// by `#{session_id}` (`$N`), avoiding `kill-session -t "=$name"` (which emits `can't find window`
    /// for dotted names like `windows.tmux`), staying safe across numeric names and all `tmux` versions,
    /// and never prefix-matching `<name>-2`. Kills matching sessions on both the default socket and all
    /// probed alternate `tmux-$uid/*` sockets, exiting `0` if at least one kill succeeded; otherwise
    /// prints the most relevant error (preserving real alternate-socket failures over "no server running" /
    /// "session not found") to stderr and exits `1`.
    public static func killSessionCommand(sessionName: String) -> String {
        let clean = stripControlNewlines(sessionName)
        let quotedName = shellQuote(clean)
        let sep = fieldSeparator
        let killHelper = [
            "_kill_on() {",
            "if _ls=$(tmux \"$@\" list-sessions -F \"#{session_name}\(sep)#{session_id}\" 2>&1); then",
            "_found_sid=\"\";",
            "if [ -n \"$_ls\" ]; then set -f; IFS=\"$_nl\"; for _line in $_ls; do [ -n \"$_line\" ] || continue; _sn=${_line%%\"\(sep)\"*}; if [ \"x$_sn\" = \"x$name\" ]; then _found_sid=${_line#*\"\(sep)\"}; break; fi; done; IFS=\"$_old_ifs\"; set +f; fi;",
            "if [ -n \"$_found_sid\" ]; then _e=$(tmux \"$@\" kill-session -t \"$_found_sid\" 2>&1) && { _killed=1; return 0; }; else _e=\"session not found: $name\"; fi;",
            "else _e=\"$_ls\"; fi;",
            "if [ -n \"$_e\" ]; then case \"$_e\" in *\"find session\"*|*\"find window\"*|*\"find pane\"*|*\"session not found\"*|*\"no server running\"*) [ -z \"$err\" ] && err=\"$_e\";; *) err=\"$_e\";; esac; fi;",
            "return 1; }",
        ].joined(separator: " ")
        let probe = socketProbeLoop(sockBody: "_kill_on -S \"$sock\"")
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "name=\"$1\"",
            "_nl=$(printf \"\\nX\"); _nl=${_nl%X}",
            "_old_ifs=\"$IFS\"",
            "_killed=0",
            "err=\"\"",
            killHelper,
            "_kill_on",
            probe,
            "if [ \"$_killed\" = \"1\" ]; then exit 0; fi",
            "[ -n \"$err\" ] && printf \"%s\\n\" \"$err\" >&2",
            "exit 1",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner)) _ \(quotedName)"
    }

    /// Builds a single POSIX-sh-compatible command that lists all `tmux` sessions and captures the last `captureLines`
    /// lines of each session's active pane, wrapped in collision-proof begin/end delimiters.
    ///
    /// Queries the default `tmux` socket and probes all alternate `tmux-$uid/*` sockets, deduplicating by session name.
    /// Exits 0 cleanly with empty output when `tmux` is not installed or no sessions exist.
    public static func listAndPeekSessionsCommand(captureLines: Int = 15) -> String {
        let clampedLines = max(1, captureLines)
        let sep = fieldSeparator
        let defaultLoop = "set -f; IFS=\"$_nl\"; for _line in $_out; do [ -n \"$_line\" ] || continue; _name=${_line%%\"\(sep)\"*}; [ -n \"$_name\" ] || continue; case \"$_seen_sess\" in *\"${_nl}${_name}${_nl}\"*) continue;; esac; _seen_sess=\"${_seen_sess}${_name}${_nl}\"; printf \"\(peekSessionBeginMarker)%s\\n\" \"$_line\"; tmux capture-pane -t \"=${_name}:\" -p -S -\(clampedLines) 2>/dev/null || true; printf \"\(peekSessionEndMarker)\\n\"; done; IFS=\"$_old_ifs\"; set +f"
        let sockBody = [
            "_s=$(tmux -S \"$sock\" list-sessions -F \"$_fmt\" 2>/dev/null || true)",
            "if [ -n \"$_s\" ]; then set -f; IFS=\"$_nl\"; for _line in $_s; do [ -n \"$_line\" ] || continue; _name=${_line%%\"\(sep)\"*}; [ -n \"$_name\" ] || continue; case \"$_seen_sess\" in *\"${_nl}${_name}${_nl}\"*) continue;; esac; _seen_sess=\"${_seen_sess}${_name}${_nl}\"; printf \"\(peekSessionBeginMarker)%s\\n\" \"$_line\"; tmux -S \"$sock\" capture-pane -t \"=${_name}:\" -p -S -\(clampedLines) 2>/dev/null || true; printf \"\(peekSessionEndMarker)\\n\"; done; IFS=\"$_old_ifs\"; set +f; fi",
        ].joined(separator: "; ")
        let probe = socketProbeLoop(sockBody: sockBody)
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "command -v tmux >/dev/null 2>&1 || exit 0",
            "_nl=$(printf \"\\nX\"); _nl=${_nl%X}",
            "_old_ifs=\"$IFS\"",
            "_seen_sess=\"$_nl\"",
            "_fmt=\"#{session_name}\(sep)#{pane_current_path}\(sep)#{pane_current_command}\(sep)#{window_panes}\(sep)#{session_attached}\(sep)#{session_windows}\(sep)#{session_created}\(sep)#{session_activity}\(sep)#{pane_title}\"",
            "_out=$(tmux list-sessions -F \"$_fmt\" 2>/dev/null || true)",
            "if [ -n \"$_out\" ]; then \(defaultLoop); fi",
            probe,
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner))"
    }

    /// Builds a shell-agnostic POSIX-safe `tmux` prompt injection command.
    ///
    /// For single-line text, uses `tmux send-keys -l --` so special characters are never interpreted as tmux key names
    /// or shell metacharacters. For multi-line text (`\n` or `\r`), loads a temporary paste buffer and pastes with
    /// bracketed paste (`paste-buffer -p -d`) so AI TUIs receive the entire prompt atomically without premature submits.
    /// When `pressEnter` is `true`, inserts a brief `sleep 0.05` (with `|| true` fallback) before sending `Enter`.
    ///
    /// Probes the default socket first via exact `#{session_name}` resolution (`_find_pane`); if not found there,
    /// locates the alternate `tmux-$uid/*` socket hosting the session and dispatches against its resolved exact
    /// `#{pane_id}` (`%N`) (or against `paneID` when provided).
    public static func sendKeysCommand(
        sessionName: String,
        paneID: String? = nil,
        text: String,
        pressEnter: Bool = true
    ) -> String {
        let quotedName = shellQuote(stripControlNewlines(sessionName))
        let quotedText = shellQuote(text)
        let isMultiLine = text.contains("\n") || text.contains("\r")
        let helper = resolvePaneHelper()

        func buildSend(tmuxPrefix: String, dest: String) -> String {
            let inject: String
            if isMultiLine {
                inject = "printf \"%s\" \"$text\" | \(tmuxPrefix) load-buffer -b _termapp_paste - && \(tmuxPrefix) paste-buffer -p -d -b _termapp_paste -t \"\(dest)\""
            } else {
                inject = "\(tmuxPrefix) send-keys -t \"\(dest)\" -l -- \"$text\""
            }
            if pressEnter {
                return "\(inject) && { sleep 0.05 2>/dev/null || true; } && \(tmuxPrefix) send-keys -t \"\(dest)\" Enter"
            }
            return inject
        }

        if let cleanPane = sanitizedPaneID(paneID) {
            let quotedPane = shellQuote(cleanPane)
            let defaultSend = buildSend(tmuxPrefix: "tmux", dest: "$pane")
            let sockSend = buildSend(tmuxPrefix: "tmux -S \"$sock\"", dest: "$pane")
            let probe = socketProbeLoop(
                sockBody: "if _find_pane -S \"$sock\"; then \(sockSend); exit $?; fi"
            )
            let inner = [
                "export PATH=\"\(scanPATH)\"",
                "name=\"$1\"",
                "text=\"$2\"",
                "pane=\"$3\"",
                helper,
                "if _find_pane; then \(defaultSend); exit $?; fi",
                probe,
                "printf \"session not found: %s\\n\" \"$name\" >&2",
                "exit 1",
            ].joined(separator: "; ")
            return "sh -c \(shellQuote(inner)) _ \(quotedName) \(quotedText) \(quotedPane)"
        }
        let defaultSend = buildSend(tmuxPrefix: "tmux", dest: "$_pid")
        let sockSend = buildSend(tmuxPrefix: "tmux -S \"$sock\"", dest: "$_pid")
        let probe = socketProbeLoop(
            sockBody: "if _find_pane -S \"$sock\"; then \(sockSend); exit $?; fi"
        )
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "name=\"$1\"",
            "text=\"$2\"",
            helper,
            "if _find_pane; then \(defaultSend); exit $?; fi",
            probe,
            "printf \"session not found: %s\\n\" \"$name\" >&2",
            "exit 1",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner)) _ \(quotedName) \(quotedText)"
    }

    /// Builds a shell-agnostic POSIX-safe `tmux send-keys` command for a single special key
    /// (e.g. `"Enter"`, `"Escape"`, `"C-c"`, `"BTab"`, `"y"`, `"n"`), probing alternate sockets if needed
    /// and optionally targeting a specific `paneID`.
    public static func sendSpecialKeyCommand(
        sessionName: String,
        paneID: String? = nil,
        key: String
    ) -> String {
        let quotedName = shellQuote(stripControlNewlines(sessionName))
        let quotedKey = shellQuote(stripControlNewlines(key))
        let helper = resolvePaneHelper()

        if let cleanPane = sanitizedPaneID(paneID) {
            let quotedPane = shellQuote(cleanPane)
            let probe = socketProbeLoop(
                sockBody: "if _find_pane -S \"$sock\"; then tmux -S \"$sock\" send-keys -t \"$pane\" \"$key\"; exit $?; fi"
            )
            let inner = [
                "export PATH=\"\(scanPATH)\"",
                "name=\"$1\"",
                "key=\"$2\"",
                "pane=\"$3\"",
                helper,
                "if _find_pane; then tmux send-keys -t \"$pane\" \"$key\"; exit $?; fi",
                probe,
                "printf \"session not found: %s\\n\" \"$name\" >&2",
                "exit 1",
            ].joined(separator: "; ")
            return "sh -c \(shellQuote(inner)) _ \(quotedName) \(quotedKey) \(quotedPane)"
        }
        let probe = socketProbeLoop(
            sockBody: "if _find_pane -S \"$sock\"; then tmux -S \"$sock\" send-keys -t \"$_pid\" \"$key\"; exit $?; fi"
        )
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "name=\"$1\"",
            "key=\"$2\"",
            helper,
            "if _find_pane; then tmux send-keys -t \"$_pid\" \"$key\"; exit $?; fi",
            probe,
            "printf \"session not found: %s\\n\" \"$name\" >&2",
            "exit 1",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner)) _ \(quotedName) \(quotedKey)"
    }

    /// Builds a shell-agnostic POSIX command (`sh -c '...'`) that lists all panes in `sessionName`
    /// in tab-delimited format (`pane_id`, `window_index`, `pane_index`, `pane_current_command`,
    /// `pane_current_path`, `pane_active`, `pane_title`), probing alternate `tmux-$uid/*` sockets if needed.
    ///
    /// Exits `0` with empty output when `tmux` is not installed or the session is not found.
    public static func listSessionPanesCommand(sessionName: String) -> String {
        let quotedName = shellQuote(stripControlNewlines(sessionName))
        let sep = fieldSeparator
        let listPanesFunc = [
            "_list_panes() {",
            "_found=0;",
            "_lp=$(tmux \"$@\" list-panes -a -F \"#{session_name}\(sep)#{pane_id}\(sep)#{window_index}\(sep)#{pane_index}\(sep)#{pane_current_command}\(sep)#{pane_current_path}\(sep)#{pane_active}\(sep)#{pane_title}\" 2>/dev/null || true);",
            "if [ -n \"$_lp\" ]; then",
            "set -f; IFS=\"$_nl\";",
            "for _line in $_lp; do",
            "[ -n \"$_line\" ] || continue;",
            "_sn=${_line%%\"\(sep)\"*};",
            "if [ \"x$_sn\" = \"x$name\" ]; then",
            "_rest=${_line#*\"\(sep)\"};",
            "printf \"%s\\n\" \"$_rest\";",
            "_found=1;",
            "fi;",
            "done;",
            "IFS=\"$_old_ifs\"; set +f;",
            "fi;",
            "[ \"$_found\" = \"1\" ];",
            "}",
        ].joined(separator: " ")
        let probe = socketProbeLoop(
            sockBody: "if _list_panes -S \"$sock\"; then exit 0; fi"
        )
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "command -v tmux >/dev/null 2>&1 || exit 0",
            "name=\"$1\"",
            "_nl=$(printf \"\\nX\"); _nl=${_nl%X}",
            "_old_ifs=\"$IFS\"",
            listPanesFunc,
            "if _list_panes; then exit 0; fi",
            probe,
            "exit 0",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner)) _ \(quotedName)"
    }

    /// Builds a shell-agnostic POSIX command (`sh -c '...'`) that captures scrollback from `paneID`
    /// (or the active pane of `sessionName` when `paneID` is `nil`/empty), probing alternate `tmux-$uid/*`
    /// sockets if needed.
    ///
    /// When `lines` is `nil`, passes `-S -` to capture the entire tmux scrollback history from line 0.
    /// When `lines` is non-nil, clamps to `1...50000` and passes `-S -<lines>`.
    ///
    /// Exits `0` when captured, or non-zero if the session or pane is not found.
    public static func capturePaneCommand(
        sessionName: String,
        paneID: String? = nil,
        lines: Int? = nil
    ) -> String {
        let startArg: String
        if let lines {
            let clampedLines = max(1, min(lines, 50000))
            startArg = "-\(clampedLines)"
        } else {
            startArg = "-"
        }
        let quotedName = shellQuote(stripControlNewlines(sessionName))
        let helper = resolvePaneHelper()

        if let cleanPane = sanitizedPaneID(paneID) {
            let quotedPane = shellQuote(cleanPane)
            let probe = socketProbeLoop(
                sockBody: "if _find_pane -S \"$sock\"; then tmux -S \"$sock\" capture-pane -t \"$pane\" -p -S \(startArg); exit $?; fi"
            )
            let inner = [
                "export PATH=\"\(scanPATH)\"",
                "name=\"$1\"",
                "pane=\"$2\"",
                helper,
                "if _find_pane; then tmux capture-pane -t \"$pane\" -p -S \(startArg); exit $?; fi",
                probe,
                "printf \"session not found: %s\\n\" \"$name\" >&2",
                "exit 1",
            ].joined(separator: "; ")
            return "sh -c \(shellQuote(inner)) _ \(quotedName) \(quotedPane)"
        }
        let probe = socketProbeLoop(
            sockBody: "if _find_pane -S \"$sock\"; then tmux -S \"$sock\" capture-pane -t \"$_pid\" -p -S \(startArg); exit $?; fi"
        )
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "name=\"$1\"",
            helper,
            "if _find_pane; then tmux capture-pane -t \"$_pid\" -p -S \(startArg); exit $?; fi",
            probe,
            "printf \"session not found: %s\\n\" \"$name\" >&2",
            "exit 1",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner)) _ \(quotedName)"
    }

    /// Builds a shell-agnostic POSIX command (`sh -c '...'`) that focuses `paneID` in `sessionName`,
    /// probing alternate `tmux-$uid/*` sockets if needed.
    public static func selectPaneCommand(sessionName: String, paneID: String) -> String {
        let quotedSession = quotedSessionTarget(sessionName)
        let quotedPane = shellQuote(stripControlNewlines(paneID).trimmingCharacters(in: .whitespaces))
        let probe = socketProbeLoop(
            sockBody: "if tmux -S \"$sock\" has-session -t \"$target\" 2>/dev/null; then tmux -S \"$sock\" select-pane -t \"$pane\"; exit $?; fi"
        )
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "target=\"$1\"",
            "pane=\"$2\"",
            "if tmux has-session -t \"$target\" 2>/dev/null; then tmux select-pane -t \"$pane\"; exit $?; fi",
            probe,
            "tmux select-pane -t \"$pane\"",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner)) _ \(quotedSession) \(quotedPane)"
    }

    /// Builds a shell-agnostic POSIX command (`sh -c '...'`) that splits the active window of `sessionName`
    /// horizontally (`-h`) or vertically (`-v`), probing alternate `tmux-$uid/*` sockets if needed.
    public static func splitPaneCommand(sessionName: String, horizontal: Bool = true) -> String {
        let quotedSession = quotedSessionTarget(sessionName)
        let splitFlag = horizontal ? "-h" : "-v"
        let probe = socketProbeLoop(
            sockBody: "if tmux -S \"$sock\" has-session -t \"$target\" 2>/dev/null; then tmux -S \"$sock\" split-window \(splitFlag) -t \"$target\"; exit $?; fi"
        )
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "target=\"$1\"",
            "if tmux has-session -t \"$target\" 2>/dev/null; then tmux split-window \(splitFlag) -t \"$target\"; exit $?; fi",
            probe,
            "tmux split-window \(splitFlag) -t \"$target\"",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner)) _ \(quotedSession)"
    }

    /// Builds a shell-agnostic POSIX command (`sh -c '...'`) that cycles focus to the next pane (`:.+`)
    /// in the active window of `sessionName`, probing alternate `tmux-$uid/*` sockets if needed.
    public static func selectNextPaneCommand(sessionName: String) -> String {
        let quotedSession = quotedSessionTarget(sessionName)
        let probe = socketProbeLoop(
            sockBody: "if tmux -S \"$sock\" has-session -t \"$target\" 2>/dev/null; then tmux -S \"$sock\" select-pane -t \"${target}:.+\"; exit $?; fi"
        )
        let inner = [
            "export PATH=\"\(scanPATH)\"",
            "target=\"$1\"",
            "if tmux has-session -t \"$target\" 2>/dev/null; then tmux select-pane -t \"${target}:.+\"; exit $?; fi",
            probe,
            "tmux select-pane -t \"${target}:.+\"",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner)) _ \(quotedSession)"
    }

    /// Builds a shell-agnostic command (`sh -c '...'`) to list `tmux` sessions and pane commands in tab-delimited format.
    ///
    /// Queries the default `tmux` socket first and, if no sessions are returned, probes sockets under `/tmp/tmux-$(id -u)/*`,
    /// `${TMPDIR:-/tmp}/tmux-$(id -u)/*`, `$TMUX_TMPDIR`, and macOS `/var/folders/*/*/T/tmux-$(id -u)/*`.
    /// Prints `TERMAPP_TMUX_MISSING` when `tmux` is not installed on the remote host, and always prints `TERMAPP_PANES_BEGIN`
    /// as a completion sentinel when `tmux` is present.
    public static func listSessionsCommand() -> String {
        listSessionsCommand(searchPath: scanPATH)
    }

    static func listSessionsCommand(searchPath: String) -> String {
        let sep = fieldSeparator
        let sessionFormat = "#{session_name}\(sep)#{session_attached}\(sep)#{session_windows}\(sep)#{session_created}\(sep)#{session_activity}\(sep)#{pane_current_path}\(sep)#{pane_current_command}\(sep)#{window_panes}"
        let paneFormat = "#{session_name}\(sep)#{pane_current_command}\(sep)#{pane_current_path}"
        let defaultLoop = "set -f; IFS=\"$_nl\"; for _line in $out; do [ -n \"$_line\" ] || continue; _name=${_line%%\"\(sep)\"*}; [ -n \"$_name\" ] || continue; case \"$_seen_sess\" in *\"${_nl}${_name}${_nl}\"*) continue;; esac; _seen_sess=\"${_seen_sess}${_name}${_nl}\"; printf \"%s\\n\" \"$_line\"; done; IFS=\"$_old_ifs\"; set +f; pout=$(tmux list-panes -a -F \"$pf\" 2>/dev/null || true)"
        let sockBody = [
            "s=$(tmux -S \"$sock\" list-sessions -F \"$sf\" 2>/dev/null || true)",
            "if [ -n \"$s\" ]; then _added=0; set -f; IFS=\"$_nl\"; for _line in $s; do [ -n \"$_line\" ] || continue; _name=${_line%%\"\(sep)\"*}; [ -n \"$_name\" ] || continue; case \"$_seen_sess\" in *\"${_nl}${_name}${_nl}\"*) continue;; esac; _seen_sess=\"${_seen_sess}${_name}${_nl}\"; _added=1; printf \"%s\\n\" \"$_line\"; done; IFS=\"$_old_ifs\"; set +f",
            "if [ \"$_added\" = \"1\" ]; then p=$(tmux -S \"$sock\" list-panes -a -F \"$pf\" 2>/dev/null || true)",
            "if [ -n \"$p\" ]; then if [ -n \"$pout\" ]; then pout=$(printf \"%s\\n%s\" \"$pout\" \"$p\"); else pout=\"$p\"; fi; fi; fi; fi",
        ].joined(separator: "; ")
        let probe = socketProbeLoop(sockBody: sockBody)
        let inner = [
            "export PATH=\"\(searchPath)\"",
            "if command -v tmux >/dev/null 2>&1; then sf=\"\(sessionFormat)\"",
            "pf=\"\(paneFormat)\"",
            "_nl=$(printf \"\\nX\"); _nl=${_nl%X}",
            "_old_ifs=\"$IFS\"",
            "_seen_sess=\"$_nl\"",
            "pout=\"\"",
            "out=$(tmux list-sessions -F \"$sf\" 2>/dev/null || true)",
            "if [ -n \"$out\" ]; then \(defaultLoop); fi",
            probe,
            "printf \"\(panesBeginMarker)\\n\"",
            "if [ -n \"$pout\" ]; then printf \"%s\\n\" \"$pout\"; fi",
            "else printf \"\(tmuxMissingMarker)\\n\"; fi",
        ].joined(separator: "; ")
        return "sh -c \(shellQuote(inner))"
    }

    /// Builds a POSIX command that expands `path`, prints `PWD:<resolved>` on line 1, and lists sorted non-hidden subdirectories.
    public static func listDirectoriesCommand(in path: String) -> String {
        let dirExpr = shellPathExpression(for: path)
        let inner = "cd -- \"$1\" 2>/dev/null && { printf \"PWD:%s\\n\" \"$(pwd)\"; for _d in */; do [ -d \"$_d\" ] && printf \"%s\\n\" \"${_d%/}\"; done | LC_ALL=C sort; } || true"
        return "sh -c \(shellQuote(inner)) _ \(dirExpr)"
    }

    // MARK: - Output Parsers

    /// Returns `true` when `listSessionsCommand()` output indicates `tmux` is not installed.
    public static func isTmuxMissing(in output: String) -> Bool {
        output
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == tmuxMissingMarker }
    }

    /// Returns `true` when `listSessionsCommand()` output contains the `TERMAPP_PANES_BEGIN` completion sentinel line.
    public static func hasPanesBeginMarker(in output: String) -> Bool {
        output
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == panesBeginMarker }
    }

    /// Parses the resolved `tmux` session name from `launchDetachedCommand(...)` output.
    public static func parseLaunchedSessionName(from output: String) -> String? {
        for rawLine in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix(launchedSessionNameMarker) {
                let name = String(line.dropFirst(launchedSessionNameMarker.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    return name
                }
            }
        }
        return nil
    }

    /// Returns `true` when `tmux` error output indicates the target session, window, pane, or server is already gone.
    public static func isSessionAlreadyGoneError(_ output: String) -> Bool {
        let lower = output.lowercased()
        return lower.contains("can't find session")
            || lower.contains("can't find window")
            || lower.contains("can't find pane")
            || lower.contains("session not found")
            || lower.contains("no server running")
    }

    /// Parses output from `listSessionsCommand()` into structured session records.
    public static func parseSessions(
        from output: String,
        onlyTermAppManaged: Bool = true,
        knownCommands: [String: String] = [:]
    ) -> [RemoteAISession] {
        var sessionLines: [String] = []
        var panesBySession: [String: [ParsedPaneInfo]] = [:]
        var inPanesSection = false

        for rawLine in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if trimmed == panesBeginMarker {
                inPanesSection = true
                continue
            }
            if trimmed == tmuxMissingMarker {
                continue
            }

            if inPanesSection {
                guard let fields = splitTabFields(line), fields.count >= 2 else { continue }
                let paneSession = fields[0].trimmingCharacters(in: .whitespaces)
                let paneCommand = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
                let panePath = fields.count > 2 ? nonEmptyTrimmed(fields[2]) : nil
                guard !paneSession.isEmpty, !paneCommand.isEmpty else { continue }
                panesBySession[paneSession, default: []].append(
                    ParsedPaneInfo(command: paneCommand, path: panePath)
                )
            } else {
                sessionLines.append(line)
            }
        }

        let commandLookup = buildCommandLookup(knownCommands: knownCommands)
        var sessions: [RemoteAISession] = []

        for line in sessionLines {
            guard let fields = splitTabFields(line), fields.count >= 3 else { continue }

            let name = fields[0].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }

            guard let attachedInt = Int(fields[1].trimmingCharacters(in: .whitespaces)),
                  let windowCount = Int(fields[2].trimmingCharacters(in: .whitespaces))
            else {
                continue
            }

            let isManaged = name.hasPrefix(sessionPrefix)
            if onlyTermAppManaged && !isManaged {
                continue
            }

            let createdAt = fields.count > 3 ? parseTimestamp(fields[3]) : nil
            let lastActivityAt = fields.count > 4 ? parseTimestamp(fields[4]) : nil
            var currentPath = fields.count > 5 ? nonEmptyTrimmed(fields[5]) : nil
            let activeCommand = fields.count > 6 ? nonEmptyTrimmed(fields[6]) : nil
            let paneCount = fields.count > 7
                ? max(1, nonEmptyTrimmed(fields[7]).flatMap { Int($0) } ?? 1)
                : 1
            let sessionPanes = panesBySession[name] ?? []

            let aiMatch = detectAIAgent(
                activeCommand: activeCommand,
                panes: sessionPanes,
                commandLookup: commandLookup
            )

            if currentPath == nil {
                currentPath = aiMatch?.panePath ?? sessionPanes.compactMap(\.path).first
            } else if !isManaged, let aiPanePath = aiMatch?.panePath, aiMatch?.fromSecondaryPane == true {
                currentPath = aiPanePath
            }

            let fallbackCommand = activeCommand.map(commandBasename).flatMap { $0.isEmpty ? nil : $0 }
                ?? sessionPanes.lazy.map { commandBasename($0.command) }.first { !$0.isEmpty }
            let detectedCommand = aiMatch?.normalizedCommand ?? fallbackCommand

            let agentSlug: String
            let projectSlug: String
            if isManaged {
                let (parsedAgent, parsedProject) = parseSlugs(from: name, isManaged: true)
                if onlyTermAppManaged && parsedAgent.isEmpty {
                    continue
                }
                agentSlug = parsedAgent
                projectSlug = parsedProject
            } else if let aiMatch {
                agentSlug = aiMatch.slug
                projectSlug = currentPath.map { Self.projectSlug(from: $0) } ?? name
            } else {
                agentSlug = ""
                // Preserve `projectSlug == ""` for legacy 6-column outputs while labeling modern general sessions.
                projectSlug = detectedCommand != nil ? name : ""
            }

            sessions.append(
                RemoteAISession(
                    sessionName: name,
                    agentSlug: agentSlug,
                    projectSlug: projectSlug,
                    isAttached: attachedInt > 0,
                    windowCount: windowCount,
                    createdAt: createdAt,
                    lastActivityAt: lastActivityAt,
                    currentPath: currentPath,
                    isTermAppManaged: isManaged,
                    detectedCommand: detectedCommand,
                    paneCount: paneCount
                )
            )
        }

        return sessions
    }

    /// Parses `|@|`-delimited (or legacy tab-delimited) output from `listSessionPanesCommand(sessionName:)` into `TMuxPaneInfo` entries.
    public static func parseSessionPanes(from output: String) -> [TMuxPaneInfo] {
        var panes: [TMuxPaneInfo] = []

        for rawLine in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }

            guard let (fields, separator) = splitDelimitedFields(line), fields.count >= 4 else { continue }

            let paneID = fields[0].trimmingCharacters(in: .whitespaces)
            guard !paneID.isEmpty else { continue }

            guard let windowIndex = Int(fields[1].trimmingCharacters(in: .whitespaces)),
                  let paneIndex = Int(fields[2].trimmingCharacters(in: .whitespaces))
            else {
                continue
            }

            let currentCommand = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !currentCommand.isEmpty else { continue }

            let currentPath = fields.count > 4 ? nonEmptyTrimmed(fields[4]) : nil
            let isActive = fields.count > 5
                ? (Int(fields[5].trimmingCharacters(in: .whitespaces)) ?? 0) > 0
                : false
            let title: String?
            if fields.count > 6 {
                title = nonEmptyTrimmed(fields[6...].joined(separator: separator))
            } else {
                title = nil
            }

            panes.append(
                TMuxPaneInfo(
                    paneID: paneID,
                    windowIndex: windowIndex,
                    paneIndex: paneIndex,
                    currentCommand: currentCommand,
                    currentPath: currentPath,
                    isActive: isActive,
                    title: title
                )
            )
        }

        return panes
    }

    /// Parses output from `listAndPeekSessionsCommand(captureLines:)` into `TMuxPeekedSession` entries.
    public static func parseListAndPeekOutput(_ raw: String) -> [TMuxPeekedSession] {
        var results: [TMuxPeekedSession] = []
        var activeName: String?
        var activePath = ""
        var activeCommand = ""
        var activePaneCount = 1
        var activeIsAttached = false
        var activeWindowCount = 1
        var activeCreatedAt: Date?
        var activeLastActivityAt: Date?
        var activePaneTitle: String?
        var paneLines: [String] = []

        func flushCurrent() {
            guard let name = activeName, !name.isEmpty else { return }
            results.append(
                TMuxPeekedSession(
                    sessionName: name,
                    currentPath: activePath,
                    currentCommand: activeCommand,
                    paneOutput: paneLines.joined(separator: "\n"),
                    paneCount: activePaneCount,
                    isAttached: activeIsAttached,
                    windowCount: activeWindowCount,
                    createdAt: activeCreatedAt,
                    lastActivityAt: activeLastActivityAt,
                    paneTitle: activePaneTitle
                )
            )
            activeName = nil
            activePath = ""
            activeCommand = ""
            activePaneCount = 1
            activeIsAttached = false
            activeWindowCount = 1
            activeCreatedAt = nil
            activeLastActivityAt = nil
            activePaneTitle = nil
            paneLines = []
        }

        for rawLine in raw.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = String(rawLine)
            if line.hasSuffix("\r") {
                line.removeLast()
            }

            if line.hasPrefix(peekSessionBeginMarker) {
                flushCurrent()
                let header = String(line.dropFirst(peekSessionBeginMarker.count))
                let separator = header.contains(fieldSeparator) ? fieldSeparator : "\t"
                let fields = header.components(separatedBy: separator)
                let name = fields.first?.trimmingCharacters(in: .whitespaces) ?? ""
                guard !name.isEmpty else { continue }
                activeName = name
                activePath = fields.count > 1 ? fields[1] : ""
                activeCommand = fields.count > 2 ? fields[2] : ""
                if fields.count >= 4 {
                    let parsedCount = Int(fields[3].trimmingCharacters(in: .whitespaces)) ?? 1
                    activePaneCount = max(1, parsedCount)
                } else {
                    activePaneCount = 1
                }
                activeIsAttached = fields.count > 4
                    ? (Int(fields[4].trimmingCharacters(in: .whitespaces)) ?? 0) > 0
                    : false
                activeWindowCount = fields.count > 5
                    ? max(1, Int(fields[5].trimmingCharacters(in: .whitespaces)) ?? 1)
                    : 1
                activeCreatedAt = fields.count > 6 ? parseTimestamp(fields[6]) : nil
                activeLastActivityAt = fields.count > 7 ? parseTimestamp(fields[7]) : nil
                if fields.count > 8 {
                    activePaneTitle = nonEmptyTrimmed(fields[8...].joined(separator: separator))
                } else {
                    activePaneTitle = nil
                }
                paneLines = []
                continue
            }

            if line == peekSessionEndMarker {
                flushCurrent()
                continue
            }

            if activeName != nil {
                paneLines.append(line)
            }
        }

        flushCurrent()
        return results
    }

    /// Parses output from `listDirectoriesCommand(in:)` into `RemoteDirectoryListing`.
    public static func parseDirectoryListing(from output: String) -> RemoteDirectoryListing {
        var currentPath = ""
        var directories: [String] = []

        for rawLine in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty { continue }

            if line.hasPrefix("PWD:") {
                var path = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                while path.count > 1 && path.hasSuffix("/") {
                    path.removeLast()
                }
                currentPath = path
                continue
            }

            var entry = line
            while entry.count > 1 && entry.hasSuffix("/") {
                entry.removeLast()
            }
            if entry == "/" || entry.isEmpty || entry == "." || entry == ".." {
                continue
            }
            directories.append(entry)
        }

        return RemoteDirectoryListing(currentPath: currentPath, directories: directories)
    }

    /// Parses output from `checkTmuxCommand()` into `TMuxAvailability`.
    public static func parseTmuxAvailability(from output: String) -> TMuxAvailability {
        var isInstalled = false
        var isRoot = false
        var packageManager: RemotePackageManager = .unknown

        for rawLine in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line == "TMUX:INSTALLED" {
                isInstalled = true
            } else if line == "TMUX:MISSING" {
                isInstalled = false
            } else if line == "ROOT:1" {
                isRoot = true
            } else if line == "ROOT:0" {
                isRoot = false
            } else if line.hasPrefix("PM:") {
                let rawPM = String(line.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                packageManager = RemotePackageManager(rawValue: rawPM) ?? .unknown
            }
        }

        return TMuxAvailability(
            isInstalled: isInstalled,
            packageManager: packageManager,
            isRoot: isRoot
        )
    }

    // MARK: - Bracketed Paste

    /// Wraps `prompt` in ANSI bracketed paste sequences (`ESC[200~ ... ESC[201~`) with optional `\r` submission.
    ///
    /// Strips any embedded bracketed-paste sequences recursively so untrusted text cannot break out of paste mode.
    public static func bracketedPastePayload(for prompt: String, submit: Bool = true) -> Data {
        var sanitized = prompt
        while sanitized.contains(bracketedPasteEnd) || sanitized.contains(bracketedPasteBegin) {
            sanitized = sanitized
                .replacingOccurrences(of: bracketedPasteEnd, with: "")
                .replacingOccurrences(of: bracketedPasteBegin, with: "")
        }

        var payload = "\(bracketedPasteBegin)\(sanitized)\(bracketedPasteEnd)"
        if submit {
            payload.append("\r")
        }
        return Data(payload.utf8)
    }

    // MARK: - Private Parsing Helpers

    private struct ParsedPaneInfo {
        let command: String
        let path: String?
    }

    private struct DetectedAgentMatch {
        let slug: String
        let normalizedCommand: String
        let panePath: String?
        let fromSecondaryPane: Bool
    }

    private static func splitDelimitedFields(_ line: String) -> (fields: [String], separator: String)? {
        if line.contains(fieldSeparator) {
            return (line.components(separatedBy: fieldSeparator), fieldSeparator)
        }
        if line.contains("\t") {
            return (line.components(separatedBy: "\t"), "\t")
        }
        if line.contains("\\t") {
            return (line.components(separatedBy: "\\t"), "\\t")
        }
        return nil
    }

    private static func splitTabFields(_ line: String) -> [String]? {
        splitDelimitedFields(line)?.fields
    }

    private static func nonEmptyTrimmed(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func buildCommandLookup(knownCommands: [String: String]) -> [String: String] {
        var lookup: [String: String] = [:]
        for builtIn in BuiltInAIAgent.allCases {
            lookup[builtIn.command.lowercased()] = builtIn.rawValue
        }
        for (rawCommand, rawSlug) in knownCommands {
            let base = commandBasename(rawCommand).lowercased()
            let slug = rawSlug.trimmingCharacters(in: .whitespacesAndNewlines)
            if !base.isEmpty, !slug.isEmpty {
                lookup[base] = slug
            }
        }
        return lookup
    }

    private static func commandBasename(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let firstToken = trimmed.split(whereSeparator: \.isWhitespace).first {
            trimmed = String(firstToken)
        }
        if let lastSlash = trimmed.lastIndex(of: "/") {
            trimmed = String(trimmed[trimmed.index(after: lastSlash)...])
        }
        if trimmed.hasPrefix("-"), trimmed.count > 1 {
            trimmed.removeFirst()
        }
        return trimmed
    }

    private static func detectAIAgent(
        activeCommand: String?,
        panes: [ParsedPaneInfo],
        commandLookup: [String: String]
    ) -> DetectedAgentMatch? {
        if let activeCommand {
            let base = commandBasename(activeCommand).lowercased()
            if !base.isEmpty, let slug = commandLookup[base] {
                let matchingPanePath = panes.first {
                    commandBasename($0.command).lowercased() == base && $0.path != nil
                }?.path
                return DetectedAgentMatch(
                    slug: slug,
                    normalizedCommand: base,
                    panePath: matchingPanePath,
                    fromSecondaryPane: false
                )
            }
        }

        for pane in panes {
            let base = commandBasename(pane.command).lowercased()
            if !base.isEmpty, let slug = commandLookup[base] {
                return DetectedAgentMatch(
                    slug: slug,
                    normalizedCommand: base,
                    panePath: pane.path,
                    fromSecondaryPane: true
                )
            }
        }

        return nil
    }

    private static func parseSlugs(from sessionName: String, isManaged: Bool) -> (agent: String, project: String) {
        guard isManaged else { return ("", "") }
        let remainder = String(sessionName.dropFirst(sessionPrefix.count))
        guard !remainder.isEmpty else { return ("", "") }

        for builtIn in BuiltInAIAgent.allCases {
            let prefix = "\(builtIn.rawValue)-"
            if remainder.hasPrefix(prefix) {
                return (builtIn.rawValue, String(remainder.dropFirst(prefix.count)))
            }
            if remainder == builtIn.rawValue {
                return (builtIn.rawValue, "")
            }
        }

        if let hyphenIndex = remainder.firstIndex(of: "-") {
            let agent = String(remainder[..<hyphenIndex])
            let project = String(remainder[remainder.index(after: hyphenIndex)...])
            return (agent, project)
        }

        return (remainder, "")
    }

    private static func parseTimestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let seconds = TimeInterval(trimmed), seconds > 0 else {
            return nil
        }
        return Date(timeIntervalSince1970: seconds)
    }
}
