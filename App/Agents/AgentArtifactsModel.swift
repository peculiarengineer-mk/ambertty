import Foundation
import Observation
import SSHKit
import Store
import UIKit

/// Top-level artifact categories shown in `AgentArtifactsView`.
enum AgentArtifactTab: String, CaseIterable, Identifiable, Sendable {
    case diffs
    case plans
    case files
    case preview

    var id: String { rawValue }

    var title: String {
        switch self {
        case .diffs: "Diffs"
        case .plans: "Plans"
        case .files: "Files"
        case .preview: "Preview"
        }
    }

    var systemImage: String {
        switch self {
        case .diffs: "plus.forwardslash.minus"
        case .plans: "doc.richtext"
        case .files: "doc.text"
        case .preview: "safari"
        }
    }
}

/// Origin of a discovered artifact document or file.
enum ArtifactDocumentSource: String, Sendable, Equatable, Hashable {
    case workspace
    case antigravityBrain
    case claudePlans
}

/// Option displayed in the `+ New Plan / Doc` menu in Artifacts → Plans.
struct ArtifactNewDocOption: Identifiable, Sendable, Equatable, Hashable {
    var id: String { filename }
    let filename: String
    let title: String
    let symbolName: String
    let existsInWorkspace: Bool

    init(
        filename: String,
        title: String,
        symbolName: String,
        existsInWorkspace: Bool = false
    ) {
        self.filename = filename
        self.title = title
        self.symbolName = symbolName
        self.existsInWorkspace = existsInWorkspace
    }
}

/// A discovered Markdown plan, external agent artifact, or documentation file.
struct ArtifactPlanDocument: Identifiable, Sendable, Equatable, Hashable {
    var id: String { externalAbsolutePath ?? relativePath }
    let relativePath: String
    let fileName: String
    let priorityRank: Int
    let modifiedEpoch: Int
    let sizeBytes: Int
    var source: ArtifactDocumentSource
    var externalAbsolutePath: String?
    var isCurrentSession: Bool

    init(
        relativePath: String,
        fileName: String,
        priorityRank: Int,
        modifiedEpoch: Int,
        sizeBytes: Int,
        source: ArtifactDocumentSource = .workspace,
        externalAbsolutePath: String? = nil,
        isCurrentSession: Bool = false
    ) {
        self.relativePath = relativePath
        self.fileName = fileName
        self.priorityRank = priorityRank
        self.modifiedEpoch = modifiedEpoch
        self.sizeBytes = sizeBytes
        self.source = source
        self.externalAbsolutePath = externalAbsolutePath
        self.isCurrentSession = isCurrentSession
    }

    /// Path passed to `readFileCommand` / `writeFileBase64Command`.
    var accessPath: String {
        externalAbsolutePath ?? relativePath
    }

    var isExternalArtifact: Bool {
        source != .workspace
    }

    var isAgentRulesFile: Bool {
        source == .workspace && AgentArtifactsHelper.isAgentRulesFileName(fileName)
    }

    var isKeyPlan: Bool {
        guard source == .workspace else { return false }
        return (priorityRank >= 0 && priorityRank <= 3) || fileName.lowercased() == "readme.md"
    }

    var displaySubtitle: String {
        AgentArtifactsHelper.displaySubtitle(forPath: accessPath, source: source)
    }

    var formattedSize: String {
        AgentArtifactsHelper.formatByteCount(sizeBytes)
    }

    var isImage: Bool {
        AgentArtifactsHelper.isImagePath(accessPath)
    }
}

/// A recently modified workspace file or external agent image artifact.
struct ArtifactModifiedFile: Identifiable, Sendable, Equatable, Hashable {
    var id: String { externalAbsolutePath ?? relativePath }
    let relativePath: String
    let fileName: String
    let sizeBytes: Int
    let gitStatusBadge: String?
    let modifiedEpoch: Int
    var source: ArtifactDocumentSource
    var externalAbsolutePath: String?
    var isCurrentSession: Bool

    init(
        relativePath: String,
        fileName: String,
        sizeBytes: Int,
        gitStatusBadge: String?,
        modifiedEpoch: Int,
        source: ArtifactDocumentSource = .workspace,
        externalAbsolutePath: String? = nil,
        isCurrentSession: Bool = false
    ) {
        self.relativePath = relativePath
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.gitStatusBadge = gitStatusBadge
        self.modifiedEpoch = modifiedEpoch
        self.source = source
        self.externalAbsolutePath = externalAbsolutePath
        self.isCurrentSession = isCurrentSession
    }

    /// Path passed to `readFileCommand` / `readImageBase64Command`.
    var accessPath: String {
        externalAbsolutePath ?? relativePath
    }

    var isExternalArtifact: Bool {
        source != .workspace
    }

    var displaySubtitle: String {
        AgentArtifactsHelper.displaySubtitle(forPath: accessPath, source: source)
    }

    var formattedSize: String {
        AgentArtifactsHelper.formatByteCount(sizeBytes)
    }

    var isImage: Bool {
        AgentArtifactsHelper.isImagePath(accessPath)
    }
}

/// A listening TCP dev server detected on the remote host.
struct DetectedDevServer: Identifiable, Sendable, Equatable, Hashable {
    var id: Int { port }
    let port: Int
    let processName: String
    let urlString: String
    let address: String
    let isLikelyDevServer: Bool

    init(
        port: Int,
        processName: String,
        urlString: String? = nil,
        address: String = "127.0.0.1",
        isLikelyDevServer: Bool = true
    ) {
        self.port = port
        self.processName = processName
        self.address = address
        self.urlString = urlString ?? "http://127.0.0.1:\(String(port))"
        self.isLikelyDevServer = isLikelyDevServer
    }
}

/// Lightweight pre-flight status for the `"Create PR…"` workflow (`gh` presence/auth, branch, uncommitted count).
struct ArtifactPRPreflightStatus: Sendable, Equatable {
    let isGhInstalled: Bool
    let isGhAuthenticated: Bool
    let branchName: String
    let uncommittedFileCount: Int

    var canCreatePRDirectly: Bool {
        isGhInstalled && isGhAuthenticated
    }

    var needsAgentFallback: Bool {
        !isGhInstalled || !isGhAuthenticated
    }
}

/// Linked Git worktree metadata resolved during `AgentArtifactsModel.loadDiffs`.
struct ArtifactWorktreeMetadata: Sendable, Equatable {
    let isLinkedWorktree: Bool
    let mainRepositoryPath: String?

    static let notLinked = ArtifactWorktreeMetadata(
        isLinkedWorktree: false,
        mainRepositoryPath: nil
    )
}

/// Target file (and optional unified-diff hunk header) for an inline diff review comment.
struct ArtifactDiffCommentTarget: Identifiable, Sendable, Equatable, Hashable {
    var id: String {
        if let hunkHeader, !hunkHeader.isEmpty {
            return "\(filePath)::\(hunkHeader)"
        }
        return filePath
    }

    let filePath: String
    let hunkHeader: String?
}

/// Pure, unit-testable SSH command builders and output parsers for the Unified Artifacts System.
enum AgentArtifactsHelper {
    private static let standardPATH = "$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin"
    private static let filesStatusBegin = "AMBER_FILES_GIT_BEGIN"
    private static let filesStatusEnd = "AMBER_FILES_GIT_END"
    private static let filesFindBegin = "AMBER_FILES_FIND_BEGIN"
    private static let filesFindEnd = "AMBER_FILES_FIND_END"
    private static let filesBrainBegin = "AMBER_FILES_BRAIN_BEGIN"
    private static let filesBrainEnd = "AMBER_FILES_BRAIN_END"
    private static let brainArtifactPrefix = "BRAIN|"
    private static let claudePlanPrefix = "CLAUDE_PLAN|"
    private static let gitDirPrefix = "TERMAPP_GIT_DIR:"
    private static let gitCommonDirPrefix = "TERMAPP_GIT_COMMON_DIR:"

    /// Allowed home-relative external artifact prefixes (Antigravity brain & Claude Code plans).
    static let allowedExternalArtifactPrefixes: [String] = [
        "~/.gemini/antigravity-cli/brain/",
        "~/.gemini/antigravity/brain/",
        "~/.claude/plans/",
    ]

    /// Internal Antigravity / plan subdirectories that must never be surfaced or read.
    static let blockedExternalPathSegments: Set<String> = [
        ".system_generated",
        ".user_uploaded",
        "scratch",
        ".resolved",
        "tempmediastorage",
    ]

    /// Excluded directory segments never traversed or surfaced in Plans or Files.
    static let excludedDirectorySegments: Set<String> = [
        "node_modules",
        ".git",
        ".build",
        ".deriveddata",
        "deriveddata",
        "pods",
        ".next",
        ".nuxt",
        "dist",
        "target",
        "__pycache__",
        ".venv",
        "venv",
        ".trash",
        "caches",
    ]

    /// macOS / home-directory heavy folders pruned during `find` scans to avoid timeouts when cwd is `~`.
    private static let macOSHomePruneNames: [String] = [
        "Library",
        "Applications",
        "Movies",
        "Music",
        "Pictures",
        "Public",
        "Downloads",
        ".Trash",
        "DerivedData",
        "Caches",
    ]

    /// Byte cap (`131_072` = 128 KB) applied to one-shot `head -c` file previews in Plans and Files.
    static let maxPreviewBytes: Int = 131_072

    /// Non-zero exit code returned by `createFileIfMissingBase64Command` when the target path already exists on disk.
    static let fileAlreadyExistsExitCode: Int32 = 42

    /// Dev server ports prioritized in Preview (extends `ListeningPortsHelper.commonDevPorts` with Vite preview 4173).
    static let extraDevPorts: Set<Int> = [4173, 3000, 5173, 8080, 8000]

    /// Supported image file extensions for inline previews in Artifacts → Files.
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic"]

    /// Workspace agent instruction / rules filenames pinned at the top of Artifacts → Plans.
    static let agentRulesFileNames: Set<String> = [
        "claude.md",
        "agents.md",
        ".cursorrules",
        "gemini.md",
    ]

    /// Returns `true` when `fileName` is a recognized workspace agent rules file.
    static func isAgentRulesFileName(_ fileName: String) -> Bool {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return agentRulesFileNames.contains(trimmed)
    }

    /// Returns `true` when `workingDirectory` points at a user's home directory (`~`, `$HOME`, `/Users/<name>`, `/home/<name>`).
    static func isHomeDirectoryPath(_ workingDirectory: String) -> Bool {
        let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "~" || trimmed == "~/" || trimmed == "$HOME" || trimmed == "$HOME/" {
            return true
        }
        var normalized = trimmed
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        let components = normalized.split(separator: "/")
        if components.count == 2 && (components[0] == "Users" || components[0] == "home") {
            return true
        }
        return false
    }

    /// Validates that `path` is a safe external artifact path rooted strictly under
    /// `~/.gemini/antigravity-cli/brain/`, `~/.gemini/antigravity/brain/`, or `~/.claude/plans/`,
    /// rejecting traversal (`..`), NUL/newlines, shell metacharacters, and internal folders
    /// (`.system_generated`, `.user_uploaded`, `scratch`, `.resolved`).
    static func isAllowedExternalArtifactPath(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.contains("\0"),
              !path.contains("\r"),
              !path.contains("\n")
        else {
            return false
        }
        guard path == path.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }

        guard let matchedPrefix = allowedExternalArtifactPrefixes.first(where: { path.hasPrefix($0) }) else {
            return false
        }

        let remainder = String(path.dropFirst(matchedPrefix.count))
        guard !remainder.isEmpty,
              !remainder.hasPrefix("/"),
              !remainder.hasSuffix("/")
        else {
            return false
        }

        for scalar in remainder.unicodeScalars {
            let value = scalar.value
            let isAllowed =
                (value >= 0x30 && value <= 0x39) // 0-9
                || (value >= 0x41 && value <= 0x5A) // A-Z
                || (value >= 0x61 && value <= 0x7A) // a-z
                || value == 0x2E // .
                || value == 0x5F // _
                || value == 0x2D // -
                || value == 0x2F // /
                || value == 0x20 // space
            if !isAllowed {
                return false
            }
        }

        let components = remainder.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }

        for rawComponent in components {
            let component = String(rawComponent)
            guard !component.isEmpty, component != ".", component != ".." else {
                return false
            }
            let lower = component.lowercased()
            if blockedExternalPathSegments.contains(lower) {
                return false
            }
            if lower.hasPrefix(".") || lower.contains(".resolved") {
                return false
            }
        }

        return true
    }

    /// Infers the `ArtifactDocumentSource` for an allowed external artifact path.
    static func externalSource(for path: String) -> ArtifactDocumentSource? {
        guard isAllowedExternalArtifactPath(path) else { return nil }
        if path.hasPrefix("~/.claude/plans/") {
            return .claudePlans
        }
        return .antigravityBrain
    }

    /// Extracts the conversation directory ID from a canonical `~/.gemini/antigravity(?:-cli)?/brain/<id>/<file>` path.
    static func brainConversationID(for externalPath: String) -> String? {
        for prefix in ["~/.gemini/antigravity-cli/brain/", "~/.gemini/antigravity/brain/"] {
            if externalPath.hasPrefix(prefix) {
                let remainder = String(externalPath.dropFirst(prefix.count))
                let parts = remainder.split(separator: "/")
                if parts.count >= 2 {
                    return String(parts[0])
                }
            }
        }
        return nil
    }

    /// Canonicalizes an external Antigravity brain or Claude plan path from `~/...`, `$HOME/...`,
    /// `/Users/<user>/...`, `/home/<user>/...`, or `/root/...` into its `~/...` form when valid.
    static func canonicalizeExternalArtifactPath(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let externalSuffixes = [
            ".gemini/antigravity-cli/brain/",
            ".gemini/antigravity/brain/",
            ".claude/plans/",
        ]

        let candidateSuffix: String?
        if trimmed.hasPrefix("~/") {
            let afterTilde = String(trimmed.dropFirst(2))
            candidateSuffix = externalSuffixes.contains(where: { afterTilde.hasPrefix($0) }) ? afterTilde : nil
        } else if trimmed.hasPrefix("$HOME/") {
            let afterHome = String(trimmed.dropFirst("$HOME/".count))
            candidateSuffix = externalSuffixes.contains(where: { afterHome.hasPrefix($0) }) ? afterHome : nil
        } else if trimmed.hasPrefix("/Users/") || trimmed.hasPrefix("/home/") {
            let parts = trimmed.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: true)
            if parts.count == 3 {
                let rest = String(parts[2])
                candidateSuffix = externalSuffixes.contains(where: { rest.hasPrefix($0) }) ? rest : nil
            } else {
                candidateSuffix = nil
            }
        } else if trimmed.hasPrefix("/root/") {
            let afterRoot = String(trimmed.dropFirst("/root/".count))
            candidateSuffix = externalSuffixes.contains(where: { afterRoot.hasPrefix($0) }) ? afterRoot : nil
        } else {
            candidateSuffix = nil
        }

        guard let suffix = candidateSuffix else { return nil }
        let canonical = "~/\(suffix)"
        return isAllowedExternalArtifactPath(canonical) ? canonical : nil
    }

    /// Extracts Antigravity brain conversation UUIDs referenced anywhere in `transcript`,
    /// resilient to terminal linewraps and stray whitespace around slashes or inside UUIDs.
    static func extractBrainConversationIDs(from transcript: String) -> Set<String> {
        guard !transcript.isEmpty else { return [] }
        let normalized = transcript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Build a linewrap-collapsed variant so paths wrapped across terminal columns (e.g.
        // `~/.gemini/antigravity-\ncli/brain/31735e9d-...\n.../report.md`) match cleanly.
        let collapsed: String
        if let wrapRegex = try? NSRegularExpression(pattern: #"\n[ \t]*"#) {
            let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
            collapsed = wrapRegex.stringByReplacingMatches(in: normalized, range: range, withTemplate: "")
        } else {
            collapsed = normalized
        }

        let pattern = #"\.gemini\s*/\s*antigravity(?:\s*-\s*cli)?\s*/\s*brain\s*/\s*([0-9a-fA-F][0-9a-fA-F\s-]{7,80}?)\s*/"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var ids: Set<String> = []
        for candidateText in [normalized, collapsed] {
            let range = NSRange(candidateText.startIndex..<candidateText.endIndex, in: candidateText)
            for match in regex.matches(in: candidateText, range: range) {
                guard match.numberOfRanges >= 2,
                      let swiftRange = Range(match.range(at: 1), in: candidateText)
                else {
                    continue
                }
                let rawID = String(candidateText[swiftRange])
                let compact = rawID.filter { !$0.isWhitespace }
                guard isSafeBrainConversationID(compact) else { continue }
                ids.insert(compact)
            }
        }
        return ids
    }

    /// Validates a brain conversation directory ID before interpolating it into shell commands.
    static func isSafeBrainConversationID(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == id,
              trimmed.count >= 8,
              trimmed.count <= 64,
              !trimmed.hasPrefix("-"),
              !trimmed.hasSuffix("-")
        else {
            return false
        }
        let lower = trimmed.lowercased()
        guard !blockedExternalPathSegments.contains(lower) else { return false }
        var hasHexDigit = false
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let isDigit = (v >= 0x30 && v <= 0x39)
            let isHexLetter = (v >= 0x41 && v <= 0x46) || (v >= 0x61 && v <= 0x66)
            let isHyphen = (v == 0x2D)
            if isDigit || isHexLetter {
                hasHexDigit = true
            } else if !isHyphen {
                return false
            }
        }
        return hasHexDigit
    }

    /// Returns `true` when cold-opening `rawPath` should wait for `loadDiffs` before resolving
    /// so modified workspace files land on the `Diffs` tab instead of falling through to raw `Files`.
    /// External Antigravity brain and Claude plan artifacts return `false` so they open immediately.
    static func shouldWaitForDiffsBeforeFocus(
        rawPath: String,
        workingDirectory: String
    ) -> Bool {
        let normalized = normalizeFocusPath(rawPath, workingDirectory: workingDirectory)
        guard !normalized.isEmpty else { return false }
        return externalSource(for: normalized) == nil
    }

    /// Returns the preferred initial tab when presenting `AgentArtifactsView` with an optional `focusFilePath`.
    static func initialTab(
        forFocusFilePath rawPath: String?,
        workingDirectory: String,
        defaultTab: AgentArtifactTab = .diffs
    ) -> AgentArtifactTab {
        guard let rawPath else { return defaultTab }
        let normalized = normalizeFocusPath(rawPath, workingDirectory: workingDirectory)
        guard !normalized.isEmpty else { return defaultTab }

        let lower = normalized.lowercased()
        let fileName = (normalized as NSString).lastPathComponent
        if lower.hasSuffix(".md") || lower.hasSuffix(".markdown") || isAgentRulesFileName(fileName) {
            return .plans
        }
        if externalSource(for: normalized) != nil || isImagePath(normalized) {
            return .files
        }
        return defaultTab
    }

    /// Finds the best matching discovered plan for `normalized` (exact path -> path suffix -> filename).
    /// External artifact paths (e.g. `~/.gemini/.../brain/<cid>/file.md`) require exact path equality so
    /// a link to one conversation's file never opens a same-named file from another conversation.
    static func matchingPlan(
        forNormalizedPath normalized: String,
        in plans: [ArtifactPlanDocument]
    ) -> ArtifactPlanDocument? {
        guard !normalized.isEmpty else { return nil }

        if let exact = plans.first(where: {
            $0.relativePath == normalized || $0.externalAbsolutePath == normalized
        }) {
            return exact
        }
        if let exactCaseInsensitive = plans.first(where: {
            $0.relativePath.caseInsensitiveCompare(normalized) == .orderedSame
                || ($0.externalAbsolutePath?.caseInsensitiveCompare(normalized) == .orderedSame)
        }) {
            return exactCaseInsensitive
        }

        // For an explicit external path, never fall back to a different conversation's same-named file.
        if externalSource(for: normalized) != nil {
            return nil
        }

        let slashSuffix = "/\(normalized)"
        if let suffixMatch = plans.first(where: {
            $0.relativePath.hasSuffix(slashSuffix)
                || $0.relativePath.hasSuffix(normalized)
                || ($0.externalAbsolutePath?.hasSuffix(slashSuffix) == true)
        }) {
            return suffixMatch
        }

        let targetFileName = (normalized as NSString).lastPathComponent
        guard !targetFileName.isEmpty else { return nil }
        return plans.first(where: {
            $0.fileName.caseInsensitiveCompare(targetFileName) == .orderedSame
        })
    }

    /// Synthesizes a direct `ArtifactPlanDocument` for a validated external Markdown artifact path
    /// so tapping an Antigravity brain or Claude plan link opens immediately without waiting for `plans` discovery.
    static func directExternalPlanDocument(
        forNormalizedPath normalized: String,
        agentSlug: String?,
        preferredBrainConversationIDs: Set<String>
    ) -> ArtifactPlanDocument? {
        guard let source = externalSource(for: normalized) else { return nil }
        let lower = normalized.lowercased()
        guard lower.hasSuffix(".md") || lower.hasSuffix(".markdown") else { return nil }

        let fileName = (normalized as NSString).lastPathComponent
        let normalizedPreferred = Set(preferredBrainConversationIDs.map { $0.lowercased() })
        let isCurrentSession = brainConversationID(for: normalized)
            .map { normalizedPreferred.contains($0.lowercased()) } ?? false

        return ArtifactPlanDocument(
            relativePath: normalized,
            fileName: fileName,
            priorityRank: planPriorityRank(
                relativePath: normalized,
                fileName: fileName,
                source: source,
                agentSlug: agentSlug,
                isCurrentSession: isCurrentSession
            ),
            modifiedEpoch: 0,
            sizeBytes: 0,
            source: source,
            externalAbsolutePath: normalized,
            isCurrentSession: isCurrentSession
        )
    }

    /// Finds the best matching discovered file for `normalized` (exact path -> path suffix -> filename).
    static func matchingFile(
        forNormalizedPath normalized: String,
        in files: [ArtifactModifiedFile]
    ) -> ArtifactModifiedFile? {
        guard !normalized.isEmpty else { return nil }

        if let exact = files.first(where: {
            $0.relativePath == normalized || $0.externalAbsolutePath == normalized
        }) {
            return exact
        }
        if externalSource(for: normalized) != nil {
            return nil
        }

        let slashSuffix = "/\(normalized)"
        if let suffixMatch = files.first(where: {
            $0.relativePath.hasSuffix(slashSuffix)
                || $0.relativePath.hasSuffix(normalized)
                || ($0.externalAbsolutePath?.hasSuffix(slashSuffix) == true)
        }) {
            return suffixMatch
        }

        let targetFileName = (normalized as NSString).lastPathComponent
        guard !targetFileName.isEmpty else { return nil }
        return files.first(where: {
            $0.fileName.caseInsensitiveCompare(targetFileName) == .orderedSame
        })
    }

    /// Returns `true` when `AgentArtifactsView` should automatically switch from an empty `Diffs` tab
    /// to `Plans` right after initial discovery finishes.
    static func shouldAutoSelectPlansTab(
        initialTab: AgentArtifactTab,
        currentTab: AgentArtifactTab,
        userDidSelectTab: Bool,
        focusFilePath: String?,
        gitSnapshot: GitRepoSnapshot?,
        plans: [ArtifactPlanDocument]
    ) -> Bool {
        guard initialTab == .diffs,
              currentTab == .diffs,
              !userDidSelectTab,
              (focusFilePath ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return false
        }
        let diffsEmpty = gitSnapshot?.files.isEmpty ?? true
        return diffsEmpty && !plans.isEmpty
    }

    /// Formats a compact, readable subtitle for workspace and external artifact paths.
    static func displaySubtitle(forPath path: String, source: ArtifactDocumentSource) -> String {
        switch source {
        case .workspace:
            return path
        case .antigravityBrain:
            for prefix in ["~/.gemini/antigravity-cli/brain/", "~/.gemini/antigravity/brain/"] {
                if path.hasPrefix(prefix) {
                    let remainder = String(path.dropFirst(prefix.count))
                    let parts = remainder.split(separator: "/")
                    if parts.count >= 2 {
                        let conv = String(parts[0])
                        let shortConv = conv.count > 8 ? String(conv.prefix(8)) : conv
                        return "Antigravity · \(shortConv)"
                    }
                    return "Antigravity"
                }
            }
            return "Antigravity"
        case .claudePlans:
            return "~/.claude/plans"
        }
    }

    /// Returns the default workspace rules filename appropriate for `agentSlug` (never defaulting blindly to `CLAUDE.md`).
    static func defaultRulesFileName(for agentSlug: String?) -> String {
        let normalized = (agentSlug ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalized.contains("agy") || normalized.contains("antigravity") || normalized.contains("gemini") {
            return "GEMINI.md"
        }
        if normalized.contains("claude") {
            return "CLAUDE.md"
        }
        return "AGENTS.md"
    }

    /// Finds an already-discovered workspace plan matching `relativePath` (case-insensitive) so `+ New Plan / Doc`
    /// opens the existing file instead of clobbering it.
    static func existingWorkspacePlan(
        forRelativePath relativePath: String,
        in plans: [ArtifactPlanDocument]
    ) -> ArtifactPlanDocument? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var normalized = trimmed
        while normalized.hasPrefix("./") {
            normalized.removeFirst(2)
        }
        return plans.first { plan in
            plan.source == .workspace
                && plan.relativePath.caseInsensitiveCompare(normalized) == .orderedSame
        }
    }

    /// Normalizes and validates a user-entered relative Markdown path for `"Custom Markdown File…"`
    /// (e.g. `docs/architecture` -> `docs/architecture.md`), rejecting traversal, excluded segments, and unsafe chars.
    static func normalizeNewMarkdownPath(_ rawInput: String) -> String? {
        var trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("./") {
            trimmed.removeFirst(2)
        }
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.hasPrefix("$")
        else {
            return nil
        }

        let fileName = (trimmed as NSString).lastPathComponent
        guard !fileName.isEmpty else { return nil }
        let lowerName = fileName.lowercased()
        if !lowerName.hasSuffix(".md")
            && !lowerName.hasSuffix(".markdown")
            && !isAgentRulesFileName(fileName)
        {
            trimmed += ".md"
        }

        guard isSafeWriteRelativePath(trimmed),
              !containsExcludedSegment(trimmed)
        else {
            return nil
        }

        let components = trimmed.split(separator: "/")
        for (idx, component) in components.enumerated() {
            if component.hasPrefix(".") {
                let isAllowedLeafRules = (idx == components.count - 1) && isAgentRulesFileName(String(component))
                if !isAllowedLeafRules {
                    return nil
                }
            }
        }
        return trimmed
    }

    /// Returns `true` when `content` (or `reportedSizeBytes`) hit or exceeded the 128 KB (`131_072`-byte) preview cap,
    /// indicating the preview was truncated and editing must be disabled to prevent file corruption.
    static func isPreviewTruncated(
        content: String?,
        reportedSizeBytes: Int = 0,
        maxBytes: Int = maxPreviewBytes
    ) -> Bool {
        if reportedSizeBytes > maxBytes {
            return true
        }
        guard let content else { return false }
        return content.utf8.count >= maxBytes
    }

    /// Ordered options for the `+ New Plan / Doc` menu, surfacing the active agent's native rules file first after `PLAN.md`
    /// and labeling existing files `"Open …"` vs `"Create …"` based on `existingPlans`.
    static func newDocumentOptions(
        for agentSlug: String?,
        existingPlans: [ArtifactPlanDocument] = []
    ) -> [ArtifactNewDocOption] {
        func makeOption(filename: String, baseLabel: String, symbol: String) -> ArtifactNewDocOption {
            let exists = existingWorkspacePlan(forRelativePath: filename, in: existingPlans) != nil
            let actionVerb = exists ? "Open" : "Create"
            return ArtifactNewDocOption(
                filename: filename,
                title: "\(actionVerb) \(baseLabel) (\(filename))",
                symbolName: symbol,
                existsInWorkspace: exists
            )
        }

        let planOption = makeOption(
            filename: "PLAN.md",
            baseLabel: "Plan",
            symbol: "doc.richtext"
        )
        let agentsOption = makeOption(
            filename: "AGENTS.md",
            baseLabel: "Agent Rules",
            symbol: "doc.badge.gearshape"
        )
        let geminiOption = makeOption(
            filename: "GEMINI.md",
            baseLabel: "Antigravity Rules",
            symbol: "sparkles"
        )
        let claudeOption = makeOption(
            filename: "CLAUDE.md",
            baseLabel: "Claude Rules",
            symbol: "terminal"
        )

        let normalized = (agentSlug ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if normalized.contains("agy") || normalized.contains("antigravity") || normalized.contains("gemini") {
            return [planOption, geminiOption, agentsOption, claudeOption]
        }
        if normalized.contains("claude") {
            return [planOption, claudeOption, agentsOption, geminiOption]
        }
        return [planOption, agentsOption, geminiOption, claudeOption]
    }

    /// Returns a clean starter Markdown template tailored to `filename`.
    static func starterContent(for filename: String) -> String {
        switch (filename as NSString).lastPathComponent.lowercased() {
        case "plan.md":
            return """
            # Implementation Plan

            ## Goal
            - Describe the objective and expected outcome.

            ## Steps
            - [ ] Step 1
            - [ ] Step 2

            ## Verification
            - List build and test commands to verify the changes.
            """
        case "gemini.md":
            return """
            # Antigravity / Gemini Instructions

            ## Build & Test
            - Add build, lint, and test commands here.

            ## Architecture & Conventions
            - Document key directories, patterns, and coding guidelines here.
            """
        case "agents.md":
            return """
            # Agent Instructions

            ## Build & Test
            - Add build, lint, and test commands here.

            ## Architecture & Conventions
            - Document key directories, patterns, and shared coding rules here.
            """
        case "claude.md":
            return """
            # Claude Project Instructions

            ## Build & Test
            - Add build, lint, and test commands here.

            ## Architecture & Conventions
            - Document key directories, patterns, and coding rules here.
            """
        default:
            let title = ((filename as NSString).lastPathComponent as NSString).deletingPathExtension
            let heading = title.isEmpty ? "Document" : title
            return """
            # \(heading)

            - Add notes and implementation details here.
            """
        }
    }

    // MARK: - Formatting

    static func formatByteCount(_ bytes: Int) -> String {
        guard bytes > 0 else { return "" }
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.1f KB", kb)
        }
        let mb = kb / 1024.0
        return String(format: "%.1f MB", mb)
    }

    // MARK: - Diffs & Worktrees

    /// Builds the remote git status + unified diff + linked-worktree inspection command for `workingDirectory`.
    static func statusAndDiffCommand(in workingDirectory: String) -> String {
        let base = GitDiffHelper.statusAndDiffCommand(in: workingDirectory)
        let gitDirProbe = "_gdir=$(git rev-parse --git-dir 2>/dev/null) && [ -n \"$_gdir\" ] && _gdir_abs=$(cd -- \"$_gdir\" 2>/dev/null && pwd -P || printf '%s' \"$_gdir\") && printf '\(gitDirPrefix)%s\\n' \"$_gdir_abs\" || true"
        let commonDirProbe = "_cdir=$(git rev-parse --git-common-dir 2>/dev/null) && [ -n \"$_cdir\" ] && _cdir_abs=$(cd -- \"$_cdir\" 2>/dev/null && pwd -P || printf '%s' \"$_cdir\") && printf '\(gitCommonDirPrefix)%s\\n' \"$_cdir_abs\" || true"
        return "\(base); \(gitDirProbe); \(commonDirProbe)"
    }

    /// Parses structured git status and unified diff output into a `GitRepoSnapshot`.
    static func parseGitSnapshot(from output: String) -> GitRepoSnapshot {
        GitDiffHelper.parseSnapshot(from: output)
    }

    /// Parses linked Git worktree metadata emitted alongside `statusAndDiffCommand(in:)`.
    static func parseWorktreeMetadata(from output: String) -> ArtifactWorktreeMetadata {
        enum Section {
            case none
            case status
            case diff
        }

        var section: Section = .none
        var gitDir = ""
        var commonDir = ""

        for rawLine in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)

            switch section {
            case .status:
                if trimmed == "TERMAPP_GIT_STATUS_END" {
                    section = .none
                }
            case .diff:
                if trimmed == "TERMAPP_GIT_DIFF_END" {
                    section = .none
                }
            case .none:
                if trimmed == "NOT_A_GIT_REPO" {
                    return .notLinked
                } else if trimmed == "TERMAPP_GIT_STATUS_BEGIN" {
                    section = .status
                } else if trimmed == "TERMAPP_GIT_DIFF_BEGIN" {
                    section = .diff
                } else if trimmed.hasPrefix(gitDirPrefix) {
                    gitDir = String(trimmed.dropFirst(gitDirPrefix.count)).trimmingCharacters(in: .whitespaces)
                } else if trimmed.hasPrefix(gitCommonDirPrefix) {
                    commonDir = String(trimmed.dropFirst(gitCommonDirPrefix.count)).trimmingCharacters(in: .whitespaces)
                }
            }
        }

        return resolveWorktreeMetadata(gitDir: gitDir, commonDir: commonDir)
    }

    /// Evaluates canonical `--git-dir` and `--git-common-dir` values to detect a linked Git worktree
    /// and derive its parent `mainRepositoryPath`.
    static func resolveWorktreeMetadata(gitDir: String, commonDir: String) -> ArtifactWorktreeMetadata {
        let normalizedGitDir = normalizeAbsoluteOrHomePath(gitDir)
        let normalizedCommonDir = normalizeAbsoluteOrHomePath(commonDir)

        guard !normalizedGitDir.isEmpty else { return .notLinked }
        if !normalizedCommonDir.isEmpty, normalizedGitDir == normalizedCommonDir {
            return .notLinked
        }
        guard normalizedGitDir.contains("/worktrees/") else {
            return .notLinked
        }

        let resolvedCommon: String
        if !normalizedCommonDir.isEmpty {
            resolvedCommon = normalizedCommonDir
        } else if let range = normalizedGitDir.range(of: "/worktrees/", options: .backwards) {
            resolvedCommon = String(normalizedGitDir[..<range.lowerBound])
        } else {
            return .notLinked
        }

        let mainRepoPath: String
        if resolvedCommon == "/.git" {
            mainRepoPath = "/"
        } else if resolvedCommon.hasSuffix("/.git") {
            mainRepoPath = String(resolvedCommon.dropLast("/.git".count))
        } else {
            mainRepoPath = resolvedCommon
        }

        guard isSafeAbsoluteOrHomePath(mainRepoPath) else {
            return .notLinked
        }
        return ArtifactWorktreeMetadata(
            isLinkedWorktree: true,
            mainRepositoryPath: mainRepoPath
        )
    }

    /// Builds a POSIX-safe `git -C <mainRepo> worktree remove [--force] <worktreePath>` command.
    static func removeWorktreeCommand(
        mainRepositoryPath: String,
        worktreePath: String,
        force: Bool = false
    ) -> String? {
        guard isSafeAbsoluteOrHomePath(mainRepositoryPath),
              isSafeAbsoluteOrHomePath(worktreePath)
        else {
            return nil
        }

        let normalizedMain = normalizeAbsoluteOrHomePath(mainRepositoryPath)
        let normalizedWorktree = normalizeAbsoluteOrHomePath(worktreePath)
        guard normalizedMain != normalizedWorktree else {
            return nil
        }

        let mainExpr = TMuxSessionHelper.shellPathExpression(for: normalizedMain)
        let worktreeExpr = TMuxSessionHelper.shellPathExpression(for: normalizedWorktree)
        let forceFlag = force ? " --force" : ""
        return "export PATH=\"\(standardPATH):$PATH\"; git -C \(mainExpr) worktree remove\(forceFlag) \(worktreeExpr)"
    }

    /// Formats a clean diff review comment prompt pre-scoped to `filePath` and optional `hunkContext`.
    static func formatDiffCommentPrompt(
        filePath: String,
        hunkContext: String? = nil,
        comment: String
    ) -> String? {
        let trimmedPath = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedComment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty, !trimmedComment.isEmpty else {
            return nil
        }

        if let trimmedHunk = compactHunkContext(hunkContext) {
            return "Regarding `\(trimmedPath)` (\(trimmedHunk)):\n\(trimmedComment)"
        }
        return "Regarding `\(trimmedPath)`:\n\(trimmedComment)"
    }

    /// Normalizes a diff hunk header line for display and prompt scoping, trimming stray
    /// trailing open delimiters (such as trailing `{`, `(`, `[`, `,`, `;`) left by `git diff`
    /// function-context snippets so UI strings don't render awkward `"...ClassName {)"`.
    static func compactHunkContext(_ rawHunkHeader: String?) -> String? {
        guard let rawHunkHeader else { return nil }
        let trimmed = rawHunkHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let trailingDelimiters = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "{[(,;"))

        if trimmed.hasPrefix("@@"),
           let closingRange = trimmed.range(
               of: "@@",
               range: trimmed.index(trimmed.startIndex, offsetBy: 2)..<trimmed.endIndex
           )
        {
            let rangePrefix = String(trimmed[..<closingRange.upperBound])
            let rawContext = String(trimmed[closingRange.upperBound...])
            let cleanedContext = trimTrailingScalars(from: rawContext, in: trailingDelimiters)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanedContext.isEmpty {
                return rangePrefix
            }
            return "\(rangePrefix) \(cleanedContext)"
        }

        let cleaned = trimTrailingScalars(from: trimmed, in: trailingDelimiters)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Builds the exact `userInfo` payload expected by `.termInsertAgentDraftPrompt` listeners.
    static func makeDraftPromptUserInfo(prompt: String, itemID: String?) -> [String: String] {
        var payload: [String: String] = ["prompt": prompt]
        if let itemID {
            let trimmedID = itemID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedID.isEmpty {
                payload["itemID"] = trimmedID
            }
        }
        return payload
    }

    /// Posts `Notification.Name.termInsertAgentDraftPrompt` with the formatted prompt and target agent item ID.
    static func postDraftPromptNotification(
        prompt: String,
        itemID: String?,
        notificationCenter: NotificationCenter = .default
    ) {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return }
        notificationCenter.post(
            name: .termInsertAgentDraftPrompt,
            object: nil,
            userInfo: makeDraftPromptUserInfo(prompt: trimmedPrompt, itemID: itemID)
        )
    }

    /// Builds a POSIX-safe command to stage all changes, commit with `message`, and optionally push.
    static func commitCommand(in workingDirectory: String, message: String, push: Bool = false) -> String {
        let base = GitDiffHelper.stageAndCommitCommand(in: workingDirectory, message: message)
        if push {
            return "\(base) && git push"
        }
        return base
    }

    /// Builds a POSIX-safe command to stage ONLY the selected relative `paths` and commit (or `git add -A` when `stageAll` is true).
    /// When `stageAll == false`, passes `-- <quotedPaths>` to `git commit` as well so pre-staged unchecked files
    /// in the Git index are never swept into a partial commit.
    static func commitSelectedCommand(
        workingDirectory: String,
        paths: [String],
        message: String,
        push: Bool,
        stageAll: Bool = false
    ) -> String? {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else { return nil }

        if stageAll {
            return commitCommand(in: workingDirectory, message: trimmedMessage, push: push)
        }

        guard !paths.isEmpty else { return nil }
        for path in paths {
            guard GitDiffHelper.isSafeRelativePath(path) else { return nil }
        }

        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedPaths = paths.map { TMuxSessionHelper.shellQuote($0) }.joined(separator: " ")
        let quotedMessage = TMuxSessionHelper.shellQuote(trimmedMessage)
        let pushSuffix = push ? " && git push" : ""
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && git add -- \(quotedPaths) && git commit -m \(quotedMessage) -- \(quotedPaths)\(pushSuffix)"
    }

    /// Builds a POSIX-safe command to discard a single file's changes (delegating to `GitDiffHelper.discardFileCommand`
    /// so staged modifications, staged new files, and untracked files/directories are all discarded cleanly).
    static func discardFileCommand(workingDirectory: String, path: String, isUntracked: Bool) -> String? {
        guard GitDiffHelper.isSafeRelativePath(path) else { return nil }
        return GitDiffHelper.discardFileCommand(
            in: workingDirectory,
            path: path,
            isUntracked: isUntracked
        )
    }

    /// Builds a POSIX-safe `gh pr create` command (optionally preceded by `git push -u origin HEAD`)
    /// for creating a GitHub pull request from `workingDirectory`.
    static func createPRCommand(
        workingDirectory: String,
        title: String,
        body: String,
        isDraft: Bool,
        pushBranchFirst: Bool = false
    ) -> String? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedTitle = TMuxSessionHelper.shellQuote(trimmedTitle)
        let quotedBody = TMuxSessionHelper.shellQuote(body)
        let draftFlag = isDraft ? " --draft" : ""
        let pushPrefix = pushBranchFirst ? "git push -u origin HEAD && " : ""
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && \(pushPrefix)gh pr create --title \(quotedTitle) --body \(quotedBody)\(draftFlag)"
    }

    /// Builds a lightweight one-shot probe checking `command -v gh`, `gh auth status`, current branch name,
    /// and uncommitted file count in `workingDirectory`.
    static func prPreflightCommand(in workingDirectory: String) -> String {
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        return [
            "export PATH=\"\(standardPATH):$PATH\"",
            "cd -- \(dirExpr) 2>/dev/null || true",
            "_branch=$(git symbolic-ref --short HEAD 2>/dev/null || git rev-parse --short HEAD 2>/dev/null || printf 'HEAD')",
            "_dirty=$(git status --porcelain=v1 2>/dev/null | wc -l | tr -d ' ')",
            "if command -v gh >/dev/null 2>&1; then _gh=1; if gh auth status >/dev/null 2>&1; then _auth=1; else _auth=0; fi; else _gh=0; _auth=0; fi",
            "printf 'AMBER_PR_GH:%s\\nAMBER_PR_AUTH:%s\\nAMBER_PR_BRANCH:%s\\nAMBER_PR_DIRTY:%s\\n' \"$_gh\" \"$_auth\" \"$_branch\" \"${_dirty:-0}\"",
        ].joined(separator: "; ")
    }

    /// Parses output from `prPreflightCommand(in:)` into an `ArtifactPRPreflightStatus`.
    static func parsePRPreflight(from output: String) -> ArtifactPRPreflightStatus {
        var isGhInstalled = false
        var isGhAuthenticated = false
        var branchName = "HEAD"
        var uncommittedCount = 0

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("AMBER_PR_GH:") {
                let value = String(trimmed.dropFirst("AMBER_PR_GH:".count)).trimmingCharacters(in: .whitespaces)
                isGhInstalled = (value == "1")
            } else if trimmed.hasPrefix("AMBER_PR_AUTH:") {
                let value = String(trimmed.dropFirst("AMBER_PR_AUTH:".count)).trimmingCharacters(in: .whitespaces)
                isGhAuthenticated = (value == "1")
            } else if trimmed.hasPrefix("AMBER_PR_BRANCH:") {
                let value = String(trimmed.dropFirst("AMBER_PR_BRANCH:".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty {
                    branchName = value
                }
            } else if trimmed.hasPrefix("AMBER_PR_DIRTY:") {
                let value = String(trimmed.dropFirst("AMBER_PR_DIRTY:".count)).trimmingCharacters(in: .whitespaces)
                uncommittedCount = max(0, Int(value) ?? 0)
            }
        }

        return ArtifactPRPreflightStatus(
            isGhInstalled: isGhInstalled,
            isGhAuthenticated: isGhAuthenticated,
            branchName: branchName,
            uncommittedFileCount: uncommittedCount
        )
    }

    /// Formats a clean prompt asking the active AI agent to push the current branch and create a pull request
    /// when `gh` is missing or unauthenticated on the remote host.
    static func formatCreatePRFallbackPrompt(
        branch: String,
        title: String,
        body: String,
        isDraft: Bool,
        uncommittedFileCount: Int = 0
    ) -> String {
        let resolvedBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let branchClause = resolvedBranch.isEmpty ? "the current branch" : "branch `\(resolvedBranch)`"
        let prKind = isDraft ? "a draft pull request" : "a pull request"

        var lines: [String] = [
            "Please push \(branchClause) to `origin` and open \(prKind)."
        ]
        if uncommittedFileCount > 0 {
            lines.append("Note: there \(uncommittedFileCount == 1 ? "is 1 uncommitted file" : "are \(uncommittedFileCount) uncommitted files") in the working tree—review whether they should be committed first.")
        }
        if !trimmedTitle.isEmpty {
            lines.append("PR Title: \(trimmedTitle)")
        }
        if !trimmedBody.isEmpty {
            lines.append("PR Description:\n\(trimmedBody)")
        }
        return lines.joined(separator: "\n")
    }

    /// Extracts the first GitHub pull request URL (`https://github.com/<owner>/<repo>/pull/<number>`) from command output.
    static func parsePRURL(from stdout: String) -> String? {
        let pattern = #"https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/pull/[0-9]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(stdout.startIndex..<stdout.endIndex, in: stdout)
        guard let match = regex.firstMatch(in: stdout, range: range),
              let swiftRange = Range(match.range, in: stdout)
        else {
            return nil
        }
        return String(stdout[swiftRange])
    }

    /// Classifies a single line of a unified diff for syntax highlighting.
    static func classifyDiffLine(_ line: String) -> GitDiffLineKind {
        if line.hasPrefix("diff --git ")
            || line.hasPrefix("index ")
            || line.hasPrefix("--- ")
            || line.hasPrefix("+++ ")
            || line.hasPrefix("new file mode")
            || line.hasPrefix("deleted file mode")
            || line.hasPrefix("rename from ")
            || line.hasPrefix("rename to ")
        {
            return .header
        }
        if line.hasPrefix("@@") {
            return .hunk
        }
        if line.hasPrefix("+") {
            return .added
        }
        if line.hasPrefix("-") {
            return .removed
        }
        return .context
    }

    // MARK: - Plans / Markdown Docs

    /// Builds a POSIX-safe command to discover workspace Markdown plans/rules, Antigravity brain artifacts,
    /// and Claude Code plans (`~/.claude/plans`) while pruning heavy macOS folders and capping depth on `~`.
    ///
    /// When `includeAllProjects == false` and `workingDirectory` is a concrete project directory (not `~`/`$HOME`),
    /// Antigravity brain discovery is scoped strictly to conversations linked to `workingDirectory` (via
    /// `preferredBrainConversationIDs`, `conversation_summaries.db`, and `history.jsonl`), and `~/.claude/plans`
    /// is only included for Claude sessions or unspecified agents.
    static func discoverPlansCommand(
        in workingDirectory: String,
        limit: Int = 50,
        preferredBrainConversationIDs: [String] = [],
        agentSlug: String? = nil,
        includeAllProjects: Bool = false
    ) -> String {
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let cappedLimit = max(1, min(limit, 200))
        let isHomeDir = isHomeDirectoryPath(workingDirectory)
        let maxDepth = isHomeDir ? 2 : 4

        let basePrunes = [
            "node_modules", ".git", ".build", "Pods", ".next", "dist", "target", "__pycache__", ".venv",
        ] + macOSHomePruneNames
        let pruneClauses = basePrunes.map { "-name \($0)" }.joined(separator: " -o ")
        let pruneExpr = "\\( \(pruneClauses) \\) -prune"

        let rootRulesExpr = "for _rf in CLAUDE.md AGENTS.md GEMINI.md .cursorrules; do [ -f \"$_rf\" ] && printf './%s\\n' \"$_rf\"; done"
        let findExpr = "find . -maxdepth \(maxDepth) \(pruneExpr) -o -type f \\( -iname '*.md' -o -iname '*.markdown' -o -name '.cursorrules' \\) -print 2>/dev/null | head -n \(cappedLimit)"
        let statLoop = "while IFS= read -r f; do [ -n \"$f\" ] || continue; _meta=$(stat -f '%m|%z' \"$f\" 2>/dev/null || stat -c '%Y|%s' \"$f\" 2>/dev/null || printf '0|0'); printf '%s|%s\\n' \"$_meta\" \"$f\"; done"
        let workspaceSection = "( cd -- \(dirExpr) 2>/dev/null || exit 0; { \(rootRulesExpr); \(findExpr); } | \(statLoop); )"

        let sanitizedPreferred = sanitizePreferredBrainConversationIDs(preferredBrainConversationIDs)
        let brainSection: String
        if includeAllProjects || isHomeDir {
            let preferredBrainProbe: String
            if sanitizedPreferred.isEmpty {
                preferredBrainProbe = ""
            } else {
                let quotedIDs = sanitizedPreferred.map { TMuxSessionHelper.shellQuote($0) }.joined(separator: " ")
                preferredBrainProbe = "for _pconv in \(quotedIDs); do [ -d \"$_bdir/$_pconv\" ] || continue; find \"$_bdir/$_pconv\" -maxdepth 1 -type f \\( -iname '*.md' -o -iname '*.markdown' \\) ! -name '.*' ! -name '*.resolved*' -print 2>/dev/null | while IFS= read -r _f; do [ -n \"$_f\" ] || continue; _bn=$(basename \"$_f\"); _meta=$(stat -f '%m|%z' \"$_f\" 2>/dev/null || stat -c '%Y|%s' \"$_f\" 2>/dev/null || printf '0|0'); printf '\(brainArtifactPrefix)%s|~/%s/%s/%s\\n' \"$_meta\" \"$_brel\" \"$_pconv\" \"$_bn\"; done; done; "
            }

            brainSection = """
            for _brel in .gemini/antigravity-cli/brain .gemini/antigravity/brain; do _bdir="$HOME/$_brel"; [ -d "$_bdir" ] || continue; \(preferredBrainProbe)find "$_bdir" -mindepth 2 -maxdepth 2 -type f \\( -iname '*.md' -o -iname '*.markdown' \\) ! -name '.*' ! -name '*.resolved*' -print 2>/dev/null | while IFS= read -r _f; do [ -n "$_f" ] || continue; _rel="${_f#"$_bdir/"}"; case "$_rel" in .*|*/.*|tempmediaStorage/*|scratch/*|*.resolved*) continue;; esac; _meta=$(stat -f '%m|%z' "$_f" 2>/dev/null || stat -c '%Y|%s' "$_f" 2>/dev/null || printf '0|0'); printf '\(brainArtifactPrefix)%s|~/%s/%s\\n' "$_meta" "$_brel" "$_rel"; done | sort -t'|' -k2,2nr | head -n 30; done
            """
        } else {
            brainSection = projectScopedBrainScanSection(
                dirExpr: dirExpr,
                findPredicate: "\\( -iname '*.md' -o -iname '*.markdown' \\) ! -name '.*' ! -name '*.resolved*'",
                sanitizedPreferred: sanitizedPreferred
            )
        }

        let shouldIncludeClaudePlans: Bool = {
            if includeAllProjects { return true }
            guard let rawSlug = agentSlug?.trimmingCharacters(in: .whitespacesAndNewlines), !rawSlug.isEmpty else {
                return true
            }
            return rawSlug.lowercased().contains("claude")
        }()

        if shouldIncludeClaudePlans {
            let claudePlansSection = """
            if [ -d "$HOME/.claude/plans" ]; then find "$HOME/.claude/plans" -maxdepth 1 -type f \\( -iname '*.md' -o -iname '*.markdown' \\) ! -name '.*' ! -name '*.resolved*' -print 2>/dev/null | while IFS= read -r _f; do [ -n "$_f" ] || continue; _bn=$(basename "$_f"); _meta=$(stat -f '%m|%z' "$_f" 2>/dev/null || stat -c '%Y|%s' "$_f" 2>/dev/null || printf '0|0'); printf '\(claudePlanPrefix)%s|~/.claude/plans/%s\\n' "$_meta" "$_bn"; done | sort -t'|' -k2,2nr | head -n 20; fi
            """
            return "export PATH=\"\(standardPATH):$PATH\"; \(workspaceSection); \(brainSection); \(claudePlansSection)"
        }

        return "export PATH=\"\(standardPATH):$PATH\"; \(workspaceSection); \(brainSection)"
    }

    /// Parses discovered workspace plans/rules, Antigravity brain artifacts (`BRAIN|...`),
    /// and Claude Code plans (`CLAUDE_PLAN|...`) and sorts by priority & recency.
    static func parseDiscoveredPlans(
        from output: String,
        agentSlug: String? = nil,
        preferredBrainConversationIDs: Set<String> = []
    ) -> [ArtifactPlanDocument] {
        var seen: Set<String> = []
        var documents: [ArtifactPlanDocument] = []
        let normalizedPreferred = Set(
            preferredBrainConversationIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if trimmed.hasPrefix(brainArtifactPrefix) {
                let payload = String(trimmed.dropFirst(brainArtifactPrefix.count))
                let (epoch, size, rawPath) = parseMetadataLine(payload)
                let externalPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard isAllowedExternalArtifactPath(externalPath),
                      externalSource(for: externalPath) == .antigravityBrain
                else {
                    continue
                }
                let lower = externalPath.lowercased()
                guard lower.hasSuffix(".md") || lower.hasSuffix(".markdown") else { continue }
                guard seen.insert(externalPath).inserted else { continue }

                let fileName = (externalPath as NSString).lastPathComponent
                let convID = brainConversationID(for: externalPath)?.lowercased()
                let isCurrentSession = convID.map { normalizedPreferred.contains($0) } ?? false
                let rank = planPriorityRank(
                    relativePath: externalPath,
                    fileName: fileName,
                    source: .antigravityBrain,
                    agentSlug: agentSlug,
                    isCurrentSession: isCurrentSession
                )
                documents.append(
                    ArtifactPlanDocument(
                        relativePath: externalPath,
                        fileName: fileName,
                        priorityRank: rank,
                        modifiedEpoch: epoch,
                        sizeBytes: size,
                        source: .antigravityBrain,
                        externalAbsolutePath: externalPath,
                        isCurrentSession: isCurrentSession
                    )
                )
                continue
            }

            if trimmed.hasPrefix(claudePlanPrefix) {
                let payload = String(trimmed.dropFirst(claudePlanPrefix.count))
                let (epoch, size, rawPath) = parseMetadataLine(payload)
                let externalPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard isAllowedExternalArtifactPath(externalPath),
                      externalSource(for: externalPath) == .claudePlans
                else {
                    continue
                }
                let lower = externalPath.lowercased()
                guard lower.hasSuffix(".md") || lower.hasSuffix(".markdown") else { continue }
                guard seen.insert(externalPath).inserted else { continue }

                let fileName = (externalPath as NSString).lastPathComponent
                let rank = planPriorityRank(
                    relativePath: externalPath,
                    fileName: fileName,
                    source: .claudePlans,
                    agentSlug: agentSlug
                )
                documents.append(
                    ArtifactPlanDocument(
                        relativePath: externalPath,
                        fileName: fileName,
                        priorityRank: rank,
                        modifiedEpoch: epoch,
                        sizeBytes: size,
                        source: .claudePlans,
                        externalAbsolutePath: externalPath
                    )
                )
                continue
            }

            let (epoch, size, rawPath) = parseMetadataLine(trimmed)
            guard let normalized = normalizeRelativePath(rawPath) else { continue }

            let fileName = (normalized as NSString).lastPathComponent
            let lower = normalized.lowercased()
            let isRulesFile = isAgentRulesFileName(fileName)
            guard isRulesFile || lower.hasSuffix(".md") || lower.hasSuffix(".markdown") else { continue }
            guard !containsExcludedSegment(normalized) else { continue }
            guard seen.insert(normalized).inserted else { continue }

            let rank = planPriorityRank(
                relativePath: normalized,
                fileName: fileName,
                source: .workspace,
                agentSlug: agentSlug
            )
            documents.append(
                ArtifactPlanDocument(
                    relativePath: normalized,
                    fileName: fileName,
                    priorityRank: rank,
                    modifiedEpoch: epoch,
                    sizeBytes: size,
                    source: .workspace,
                    externalAbsolutePath: nil
                )
            )
        }

        return documents.sorted { lhs, rhs in
            if lhs.priorityRank != rhs.priorityRank {
                return lhs.priorityRank < rhs.priorityRank
            }
            if lhs.modifiedEpoch != rhs.modifiedEpoch {
                return lhs.modifiedEpoch > rhs.modifiedEpoch
            }
            let lhsDepth = lhs.relativePath.filter { $0 == "/" }.count
            let rhsDepth = rhs.relativePath.filter { $0 == "/" }.count
            if lhsDepth != rhsDepth {
                return lhsDepth < rhsDepth
            }
            return lhs.relativePath.localizedCaseInsensitiveCompare(rhs.relativePath) == .orderedAscending
        }
    }

    /// Priority rank for artifacts, Markdown plans, and workspace rules files (lower = higher priority).
    ///
    /// Order:
    /// 0. Current session's Antigravity brain artifacts (`isCurrentSession == true`, sorted by `modifiedEpoch` descending)
    /// 1. Other recent Antigravity brain artifacts & Claude Code plans (sorted by `modifiedEpoch` descending)
    /// 2. Workspace key plan files (`task.md`, `implementation_plan.md`, `walkthrough.md`, `PLAN.md`)
    /// 3. Workspace rules files (`AGENTS.md`, `GEMINI.md`, `CLAUDE.md`, `.cursorrules`, prioritizing `agentSlug`'s native rules)
    /// 4. `README.md`, `docs/*.md`, and other Markdown files
    static func planPriorityRank(
        relativePath: String,
        fileName: String,
        source: ArtifactDocumentSource = .workspace,
        agentSlug: String? = nil,
        isCurrentSession: Bool = false
    ) -> Int {
        switch source {
        case .antigravityBrain:
            return isCurrentSession ? -20 : -10
        case .claudePlans:
            return -10
        case .workspace:
            break
        }

        let lowerName = fileName.lowercased()
        switch lowerName {
        case "task.md":
            return 0
        case "implementation_plan.md":
            return 1
        case "walkthrough.md":
            return 2
        case "plan.md":
            return 3
        case "agents.md", "gemini.md", "claude.md", ".cursorrules":
            return rulesFilePriorityRank(lowerFileName: lowerName, agentSlug: agentSlug)
        case "readme.md":
            return 20
        default:
            let lowerPath = relativePath.lowercased()
            if lowerPath.hasPrefix("docs/") || lowerPath.contains("/docs/") {
                return 21
            }
            return 22
        }
    }

    private static func rulesFilePriorityRank(lowerFileName: String, agentSlug: String?) -> Int {
        let normalizedSlug = (agentSlug ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        let ordered: [String]
        if normalizedSlug.contains("agy") || normalizedSlug.contains("antigravity") || normalizedSlug.contains("gemini") {
            ordered = ["gemini.md", "agents.md", "claude.md", ".cursorrules"]
        } else if normalizedSlug.contains("claude") {
            ordered = ["claude.md", "agents.md", "gemini.md", ".cursorrules"]
        } else {
            ordered = ["agents.md", "gemini.md", "claude.md", ".cursorrules"]
        }

        if let index = ordered.firstIndex(of: lowerFileName) {
            return 10 + index
        }
        return 14
    }

    /// Builds a POSIX-safe SSH command to create a new workspace-relative file ONLY if it does not already exist on disk
    /// (exiting with `fileAlreadyExistsExitCode` = `42` if `[ -e <quotedPath> ]` is true so existing files are never clobbered).
    static func createFileIfMissingBase64Command(
        workingDirectory: String,
        relativePath: String,
        content: String
    ) -> String? {
        guard let normalized = normalizeNewMarkdownPath(relativePath) else { return nil }
        let encoded = Data(content.utf8).base64EncodedString()
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedPath = TMuxSessionHelper.shellQuote(normalized)
        let parentDir = (normalized as NSString).deletingLastPathComponent
        let mkdirClause: String
        if !parentDir.isEmpty && parentDir != "." {
            let quotedParent = TMuxSessionHelper.shellQuote(parentDir)
            mkdirClause = "mkdir -p -- \(quotedParent) && "
        } else {
            mkdirClause = ""
        }
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && if [ -e \(quotedPath) ]; then exit \(fileAlreadyExistsExitCode); fi && \(mkdirClause)printf %s '\(encoded)' | (base64 -d 2>/dev/null || base64 -D) > \(quotedPath)"
    }

    /// Filters discovered plan documents by case-insensitive substring match against filename, relative path, or subtitle.
    static func filterPlans(
        _ plans: [ArtifactPlanDocument],
        query: String
    ) -> [ArtifactPlanDocument] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return plans }
        return plans.filter { plan in
            plan.fileName.lowercased().contains(needle)
                || plan.relativePath.lowercased().contains(needle)
                || plan.displaySubtitle.lowercased().contains(needle)
        }
    }

    /// Filters discovered modified files by case-insensitive substring match against filename, relative path, subtitle, or git badge.
    static func filterFiles(
        _ files: [ArtifactModifiedFile],
        query: String
    ) -> [ArtifactModifiedFile] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return files }
        return files.filter { file in
            file.fileName.lowercased().contains(needle)
                || file.relativePath.lowercased().contains(needle)
                || file.displaySubtitle.lowercased().contains(needle)
                || (file.gitStatusBadge?.lowercased().contains(needle) == true)
        }
    }

    /// Builds a POSIX-safe SSH command to write UTF-8 `content` to a workspace-relative path
    /// or validated external artifact path (`~/.gemini/.../brain/...` or `~/.claude/plans/...`) via base64 decoding.
    ///
    /// Rejects path traversal (`..`), disallowed absolute paths, NUL/newline bytes, and shell metacharacters.
    static func writeFileBase64Command(
        workingDirectory: String,
        relativePath: String,
        content: String
    ) -> String? {
        let encoded = Data(content.utf8).base64EncodedString()
        if relativePath.hasPrefix("~") || relativePath.hasPrefix("$HOME") {
            guard isAllowedExternalArtifactPath(relativePath) else { return nil }
            let pathExpr = TMuxSessionHelper.shellPathExpression(for: relativePath)
            return "export PATH=\"\(standardPATH):$PATH\"; printf %s '\(encoded)' | (base64 -d 2>/dev/null || base64 -D) > \(pathExpr)"
        }
        guard isSafeWriteRelativePath(relativePath) else { return nil }
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedPath = TMuxSessionHelper.shellQuote(relativePath)
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && printf %s '\(encoded)' | (base64 -d 2>/dev/null || base64 -D) > \(quotedPath)"
    }

    /// Normalizes a deep-link file path by stripping trailing `:line` / `:line-line` / `:line:col` suffixes,
    /// canonicalizing home-based external artifact paths (`~/.gemini/...`, `/Users/<user>/.gemini/...`,
    /// `/home/<user>/.claude/plans/...`), removing a leading `workingDirectory/` prefix when absolute,
    /// and trimming leading `./` segments.
    static func normalizeFocusPath(_ rawPath: String, workingDirectory: String) -> String {
        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return "" }

        if path.hasPrefix("file:///") {
            path = String(path.dropFirst("file://".count))
        }

        // Strip trailing line/column range suffix (e.g. ":8", ":30-38", ":42:10", ":42:10-45:2").
        if let regex = try? NSRegularExpression(pattern: #":\d+(?::\d+)?(?:-\d+(?::\d+)?)?$"#) {
            let range = NSRange(path.startIndex..<path.endIndex, in: path)
            path = regex.stringByReplacingMatches(in: path, range: range, withTemplate: "")
        }

        // Canonicalize external Antigravity brain / Claude plan paths BEFORE stripping workingDirectory
        // so cwd == "~" or "/Users/<user>" never strips "~/" off external artifact paths.
        if let canonicalExternal = canonicalizeExternalArtifactPath(path) {
            return canonicalExternal
        }

        // Strip leading workingDirectory/ prefix if present, including cross-matching
        // `~` / `$HOME` against `/Users/<user>`, `/home/<user>`, and `/root`.
        let trimmedWD = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedWD.isEmpty {
            let normalizedWD = trimmedWD == "/" ? "/" : trimmedWD.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let prefix: String
            if trimmedWD.hasPrefix("/") {
                prefix = normalizedWD == "/" ? "/" : "/\(normalizedWD)/"
            } else {
                prefix = normalizedWD.isEmpty ? "" : "\(normalizedWD)/"
            }
            if !prefix.isEmpty && path.hasPrefix(prefix) {
                path.removeFirst(prefix.count)
            } else if let wdHome = parseHomePathForm(trimmedWD),
                      let pathHome = parseHomePathForm(path),
                      wdHome.isAbstract || pathHome.isAbstract
            {
                let wdSuffix = wdHome.suffix
                let pathSuffix = pathHome.suffix
                if wdSuffix.isEmpty {
                    if !pathSuffix.isEmpty {
                        path = pathSuffix
                    }
                } else {
                    let homeRelativePrefix = "\(wdSuffix)/"
                    if pathSuffix.hasPrefix(homeRelativePrefix) {
                        path = String(pathSuffix.dropFirst(homeRelativePrefix.count))
                    }
                }
            }
        }

        while path.hasPrefix("./") {
            path.removeFirst(2)
        }

        return path
    }

    /// Builds a POSIX-safe command to read a relative file inside `workingDirectory` or a validated external artifact path.
    static func readFileCommand(
        in workingDirectory: String,
        relativePath: String,
        maxBytes: Int = 131_072
    ) -> String? {
        let clampedBytes = max(1024, min(maxBytes, 524_288))
        if relativePath.hasPrefix("~") || relativePath.hasPrefix("$HOME") {
            guard isAllowedExternalArtifactPath(relativePath) else { return nil }
            let pathExpr = TMuxSessionHelper.shellPathExpression(for: relativePath)
            return "export PATH=\"\(standardPATH):$PATH\"; head -c \(clampedBytes) -- \(pathExpr)"
        }
        guard GitDiffHelper.isSafeRelativePath(relativePath) else { return nil }
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedPath = TMuxSessionHelper.shellQuote(relativePath)
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && head -c \(clampedBytes) -- \(quotedPath)"
    }

    /// Returns `true` when `path` has a supported raster image extension (case-insensitive).
    static func isImagePath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let ext = (trimmed as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    /// Builds a POSIX-safe command that checks an image file's byte size (`<= maxBytes`) and emits unwrapped base64.
    /// Supports both safe workspace-relative paths and validated external Antigravity brain image paths.
    static func readImageBase64Command(
        workingDirectory: String,
        relativePath: String,
        maxBytes: Int = 5_242_880
    ) -> String? {
        let limit = max(1, maxBytes)
        if relativePath.hasPrefix("~") || relativePath.hasPrefix("$HOME") {
            guard isAllowedExternalArtifactPath(relativePath) else { return nil }
            let pathExpr = TMuxSessionHelper.shellPathExpression(for: relativePath)
            let sizeCheck = "_size=$(stat -f '%z' -- \(pathExpr) 2>/dev/null || stat -c '%s' -- \(pathExpr) 2>/dev/null || wc -c < \(pathExpr) 2>/dev/null | tr -d ' '); [ -n \"$_size\" ] && [ \"$_size\" -le \(limit) ] || { printf 'Image exceeds %s byte preview limit\\n' \(limit) >&2; exit 2; }"
            return "export PATH=\"\(standardPATH):$PATH\"; \(sizeCheck) && base64 < \(pathExpr) | tr -d '\\r\\n'"
        }
        guard GitDiffHelper.isSafeRelativePath(relativePath) else { return nil }
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedPath = TMuxSessionHelper.shellQuote(relativePath)
        let sizeCheck = "_size=$(stat -f '%z' -- \(quotedPath) 2>/dev/null || stat -c '%s' -- \(quotedPath) 2>/dev/null || wc -c < \(quotedPath) 2>/dev/null | tr -d ' '); [ -n \"$_size\" ] && [ \"$_size\" -le \(limit) ] || { printf 'Image exceeds %s byte preview limit\\n' \(limit) >&2; exit 2; }"
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && \(sizeCheck) && base64 < \(quotedPath) | tr -d '\\r\\n'"
    }

    // MARK: - Recently Modified Files

    /// Builds a POSIX-safe command combining `git status --porcelain`, git-modified / recent `HEAD` files,
    /// mtime-sorted non-hidden workspace files (ranked *before* capping at `limit`, default 80), and recent Antigravity brain image artifacts.
    ///
    /// When `includeAllProjects == false` and `workingDirectory` is a concrete project directory (not `~`/`$HOME`),
    /// brain image discovery is scoped strictly to conversations linked to `workingDirectory`.
    static func listRecentFilesCommand(
        in workingDirectory: String,
        limit: Int = 80,
        preferredBrainConversationIDs: [String] = [],
        includeAllProjects: Bool = false
    ) -> String {
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let cappedLimit = max(1, min(limit, 120))
        let isHomeDir = isHomeDirectoryPath(workingDirectory)
        let maxDepth = isHomeDir ? 2 : 4

        let gitSection = "printf '\(filesStatusBegin)\\n'; git -c core.quotepath=false status --porcelain=v1 2>/dev/null || true; printf '\(filesStatusEnd)\\n'"
        let basePrunes = [
            "node_modules", ".git", ".build", "Pods", ".next", "dist", "target", "__pycache__", "venv",
        ] + macOSHomePruneNames
        let pruneClauses = ["-name '.*' ! -name '.'"] + basePrunes.map { "-name \($0)" }
        let pruneExpr = "\\( \(pruneClauses.joined(separator: " -o ")) \\) -prune"
        let statFnDef = "if stat -c '%Y|%s|%n' . >/dev/null 2>&1; then _st() { xargs -0 stat -c '%Y|%s|%n' 2>/dev/null; }; else _st() { xargs -0 stat -f '%m|%z|%N' 2>/dev/null; }; fi"
        let gitRecentStream = "{ git -c core.quotepath=false diff --name-only HEAD 2>/dev/null; git -c core.quotepath=false ls-files --others --exclude-standard 2>/dev/null; git -c core.quotepath=false log -n 5 --name-only --pretty=format: 2>/dev/null; } | awk 'NF && !seen[$0]++' | head -n 60 | while IFS= read -r f; do [ -f \"$f\" ] && printf '%s\\0' \"$f\"; done | _st"
        let findMtimeStream = "find . -maxdepth \(maxDepth) \(pruneExpr) -o -type f ! -name '.*' -print 2>/dev/null | head -n 4000 | tr '\\n' '\\0' | _st | sort -t'|' -k1,1nr"
        let dedupAndCap = "awk -F'|' 'NF>=3 { p=substr($0, length($1)+length($2)+3); sub(/^\\.\\//, \"\", p); if (!seen[p]++) print $1 \"|\" $2 \"|\" p }' | head -n \(cappedLimit)"
        let findSection = "printf '\(filesFindBegin)\\n'; \(statFnDef); { \(gitRecentStream); \(findMtimeStream); } | \(dedupAndCap); printf '\(filesFindEnd)\\n'"
        let workspaceSection = "( cd -- \(dirExpr) 2>/dev/null || exit 0; \(gitSection); \(findSection); )"

        let sanitizedPreferred = sanitizePreferredBrainConversationIDs(preferredBrainConversationIDs)
        let brainImagesSection: String
        if includeAllProjects || isHomeDir {
            let preferredBrainImagesProbe: String
            if sanitizedPreferred.isEmpty {
                preferredBrainImagesProbe = ""
            } else {
                let quotedIDs = sanitizedPreferred.map { TMuxSessionHelper.shellQuote($0) }.joined(separator: " ")
                preferredBrainImagesProbe = "for _pconv in \(quotedIDs); do [ -d \"$_bdir/$_pconv\" ] || continue; find \"$_bdir/$_pconv\" -maxdepth 1 -type f \\( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.webp' -o -iname '*.gif' \\) ! -name '.*' -print 2>/dev/null | while IFS= read -r _f; do [ -n \"$_f\" ] || continue; _bn=$(basename \"$_f\"); _meta=$(stat -f '%m|%z' \"$_f\" 2>/dev/null || stat -c '%Y|%s' \"$_f\" 2>/dev/null || printf '0|0'); printf '\(brainArtifactPrefix)%s|~/%s/%s/%s\\n' \"$_meta\" \"$_brel\" \"$_pconv\" \"$_bn\"; done; done; "
            }

            brainImagesSection = """
            printf '\(filesBrainBegin)\\n'; for _brel in .gemini/antigravity-cli/brain .gemini/antigravity/brain; do _bdir="$HOME/$_brel"; [ -d "$_bdir" ] || continue; \(preferredBrainImagesProbe)find "$_bdir" -mindepth 2 -maxdepth 2 -type f \\( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.webp' -o -iname '*.gif' \\) ! -name '.*' -print 2>/dev/null | while IFS= read -r _f; do [ -n "$_f" ] || continue; _rel="${_f#"$_bdir/"}"; case "$_rel" in .*|*/.*|tempmediaStorage/*|scratch/*|*.resolved*) continue;; esac; _meta=$(stat -f '%m|%z' "$_f" 2>/dev/null || stat -c '%Y|%s' "$_f" 2>/dev/null || printf '0|0'); printf '\(brainArtifactPrefix)%s|~/%s/%s\\n' "$_meta" "$_brel" "$_rel"; done | sort -t'|' -k2,2nr | head -n 30; done; printf '\(filesBrainEnd)\\n'
            """
        } else {
            let scopedScan = projectScopedBrainScanSection(
                dirExpr: dirExpr,
                findPredicate: "\\( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.webp' -o -iname '*.gif' \\) ! -name '.*'",
                sanitizedPreferred: sanitizedPreferred
            )
            brainImagesSection = "printf '\(filesBrainBegin)\\n'; \(scopedScan); printf '\(filesBrainEnd)\\n'"
        }

        return "export PATH=\"\(standardPATH):$PATH\"; \(workspaceSection); \(brainImagesSection)"
    }

    /// Parses combined git-status + recent-find + Antigravity brain image output into deduplicated `ArtifactModifiedFile` entries.
    static func parseRecentFiles(
        from output: String,
        limit: Int = 80,
        preferredBrainConversationIDs: Set<String> = []
    ) -> [ArtifactModifiedFile] {
        let normalizedPreferred = Set(
            preferredBrainConversationIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        enum Section {
            case none
            case gitStatus
            case findFiles
            case brainFiles
        }

        var section: Section = .none
        var gitLines: [String] = []
        var findLines: [String] = []
        var brainLines: [String] = []

        for rawLine in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == filesStatusBegin {
                section = .gitStatus
                continue
            } else if trimmed == filesStatusEnd {
                section = .none
                continue
            } else if trimmed == filesFindBegin {
                section = .findFiles
                continue
            } else if trimmed == filesFindEnd {
                section = .none
                continue
            } else if trimmed == filesBrainBegin {
                section = .brainFiles
                continue
            } else if trimmed == filesBrainEnd {
                section = .none
                continue
            }

            switch section {
            case .gitStatus:
                gitLines.append(line)
            case .findFiles:
                if trimmed.hasPrefix(brainArtifactPrefix) {
                    brainLines.append(line)
                } else {
                    findLines.append(line)
                }
            case .brainFiles:
                if !trimmed.isEmpty {
                    brainLines.append(line)
                }
            case .none:
                if trimmed.hasPrefix(brainArtifactPrefix) {
                    brainLines.append(line)
                } else if !trimmed.isEmpty {
                    findLines.append(line)
                }
            }
        }

        var byPath: [String: ArtifactModifiedFile] = [:]
        var discoveryRank: [String: Int] = [:]
        var nextRank = 0

        // First populate from find output so we have size, mtime, and HEAD/mtime rank.
        for rawLine in findLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let (epoch, size, rawPath) = parseMetadataLine(trimmed)
            guard let normalized = normalizeRelativePath(rawPath) else { continue }
            guard !containsExcludedSegment(normalized), !hasHiddenComponent(normalized) else { continue }
            let fileName = (normalized as NSString).lastPathComponent
            if discoveryRank[normalized] == nil {
                discoveryRank[normalized] = nextRank
                nextRank += 1
            }
            byPath[normalized] = ArtifactModifiedFile(
                relativePath: normalized,
                fileName: fileName,
                sizeBytes: size,
                gitStatusBadge: nil,
                modifiedEpoch: epoch
            )
        }

        // Overlay git status entries (preserving size/mtime if already seen).
        let gitChanged = GitDiffHelper.parsePorcelainStatus(gitLines.joined(separator: "\n"))
        for changed in gitChanged {
            guard let normalized = normalizeRelativePath(changed.path) else { continue }
            guard !containsExcludedSegment(normalized), !hasHiddenComponent(normalized) else { continue }
            let existing = byPath[normalized]
            let fileName = (normalized as NSString).lastPathComponent
            byPath[normalized] = ArtifactModifiedFile(
                relativePath: normalized,
                fileName: fileName,
                sizeBytes: existing?.sizeBytes ?? 0,
                gitStatusBadge: changed.displayBadge,
                modifiedEpoch: existing?.modifiedEpoch ?? 0
            )
        }

        // Include validated recent Antigravity brain image artifacts.
        for rawLine in brainLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix(brainArtifactPrefix) else { continue }
            let payload = String(trimmed.dropFirst(brainArtifactPrefix.count))
            let (epoch, size, rawPath) = parseMetadataLine(payload)
            let externalPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isAllowedExternalArtifactPath(externalPath),
                  externalSource(for: externalPath) == .antigravityBrain,
                  isImagePath(externalPath)
            else {
                continue
            }
            let fileName = (externalPath as NSString).lastPathComponent
            let convID = brainConversationID(for: externalPath)?.lowercased()
            let isCurrentSession = convID.map { normalizedPreferred.contains($0) } ?? false
            byPath[externalPath] = ArtifactModifiedFile(
                relativePath: externalPath,
                fileName: fileName,
                sizeBytes: size,
                gitStatusBadge: nil,
                modifiedEpoch: epoch,
                source: .antigravityBrain,
                externalAbsolutePath: externalPath,
                isCurrentSession: isCurrentSession
            )
        }

        let sorted = byPath.values.sorted { lhs, rhs in
            let lhsHasGit = lhs.gitStatusBadge != nil
            let rhsHasGit = rhs.gitStatusBadge != nil
            if lhsHasGit != rhsHasGit {
                return lhsHasGit && !rhsHasGit
            }
            if lhs.isCurrentSession != rhs.isCurrentSession {
                return lhs.isCurrentSession && !rhs.isCurrentSession
            }
            if lhs.modifiedEpoch != rhs.modifiedEpoch {
                return lhs.modifiedEpoch > rhs.modifiedEpoch
            }
            if let lhsRank = discoveryRank[lhs.relativePath],
               let rhsRank = discoveryRank[rhs.relativePath],
               lhsRank != rhsRank
            {
                return lhsRank < rhsRank
            }
            return lhs.relativePath.localizedCaseInsensitiveCompare(rhs.relativePath) == .orderedAscending
        }

        return Array(sorted.prefix(max(1, limit)))
    }

    // MARK: - Dev Server Preview

    /// Formats a `:port` badge label without locale thousands grouping (never `:5,000` or `:49,174`).
    static func formatPortBadge(_ port: Int) -> String {
        ":\(String(port))"
    }

    /// Finds an existing active local SSH tunnel forwarding a loopback remote host on `remotePort`
    /// so repeated `"Open Preview"` taps reuse the existing tunnel instead of creating duplicates.
    static func matchingActiveLocalForward(
        forRemotePort remotePort: UInt16,
        in activeForwards: [ActivePortForward]
    ) -> ActivePortForward? {
        activeForwards.first { forward in
            let normalizedHost = forward.rule.remoteHost
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let isLoopback = normalizedHost == "127.0.0.1"
                || normalizedHost == "localhost"
                || normalizedHost == "::1"
            return forward.rule.remotePort == remotePort && isLoopback
        }
    }

    /// Builds a portable command (`ss` / `lsof` / `netstat`) to detect listening TCP ports on the remote host.
    static func listListeningPortsCommand() -> String {
        ListeningPortsHelper.listListeningPortsCommand()
    }

    /// Parses `lsof`, `ss`, or `netstat` output into deduplicated, sorted `DetectedDevServer` items.
    static func parseDevServers(from output: String) -> [DetectedDevServer] {
        let listening = ListeningPortsHelper.parseListeningPorts(from: output, includeSSH: false)
        var byPort: [Int: DetectedDevServer] = [:]

        for item in listening {
            let port = Int(item.port)
            let isLikelyDev: Bool
            if item.port >= ListeningPortsHelper.ephemeralPortStart
                || ListeningPortsHelper.isDeniedDaemonProcess(item.processName)
            {
                isLikelyDev = false
            } else if ListeningPortsHelper.isElectronOrIDEHelperProcess(item.processName) {
                isLikelyDev = item.isLikelyDevServer
            } else {
                isLikelyDev = item.isLikelyDevServer || extraDevPorts.contains(port)
            }

            let processName: String
            if let raw = item.processName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                processName = raw
            } else {
                processName = isLikelyDev ? "Dev Server" : "TCP Service"
            }

            byPort[port] = DetectedDevServer(
                port: port,
                processName: processName,
                urlString: "http://127.0.0.1:\(String(port))",
                address: item.address,
                isLikelyDevServer: isLikelyDev
            )
        }

        return byPort.values.sorted { lhs, rhs in
            if lhs.isLikelyDevServer != rhs.isLikelyDevServer {
                return lhs.isLikelyDevServer && !rhs.isLikelyDevServer
            }
            return lhs.port < rhs.port
        }
    }

    /// Splits parsed listening sockets into primary web dev servers (`isLikelyDevServer == true`)
    /// and non-dev background/system listening ports (`isLikelyDevServer == false`).
    static func partitionDevServers(
        from output: String
    ) -> (devServers: [DetectedDevServer], otherPorts: [DetectedDevServer]) {
        let all = parseDevServers(from: output)
        return (
            devServers: all.filter(\.isLikelyDevServer),
            otherPorts: all.filter { !$0.isLikelyDevServer }
        )
    }

    // MARK: - Private Helpers

    /// Builds a POSIX sh + zsh compatible shell snippet that resolves Antigravity conversation IDs
    /// belonging strictly to `workingDirectory` (from `preferredBrainConversationIDs`,
    /// `conversation_summaries.db`, and `history.jsonl`) and scans ONLY those brain directories.
    private static func projectScopedBrainScanSection(
        dirExpr: String,
        findPredicate: String,
        sanitizedPreferred: [String]
    ) -> String {
        let preferredPrint: String
        if sanitizedPreferred.isEmpty {
            preferredPrint = ""
        } else {
            let quotedIDs = sanitizedPreferred.map { TMuxSessionHelper.shellQuote($0) }.joined(separator: " ")
            preferredPrint = "printf '%s\\n' \(quotedIDs); "
        }

        return """
        _wd_phys=$(cd -- \(dirExpr) 2>/dev/null && pwd -P || printf '%s' \(dirExpr)); _wd_phys=${_wd_phys%/}; \
        _wd_log=$(cd -- \(dirExpr) 2>/dev/null && pwd -L || printf '%s' \(dirExpr)); _wd_log=${_wd_log%/}; \
        { \
        \(preferredPrint)\
        printf '%s\\n' "$_wd_phys" "$_wd_log" | awk 'NF && !seen[$0]++' | while IFS= read -r _wd; do \
        [ -n "$_wd" ] || continue; \
        _wd_sql=$(printf '%s' "$_wd" | sed "s/'/''/g; s/~/~~/g; s/%/~%/g; s/_/~_/g"); \
        _wd_uri=$(printf '%s' "$_wd_sql" | sed 's/ /~%20/g'); \
        if command -v sqlite3 >/dev/null 2>&1; then \
        for _db in "$HOME/.gemini/antigravity-cli/conversation_summaries.db" "$HOME/.gemini/antigravity/conversation_summaries.db"; do \
        [ -f "$_db" ] || continue; \
        sqlite3 "$_db" "SELECT conversation_id FROM conversation_summaries WHERE workspace_uris LIKE '%\\"file://$_wd_sql\\"%' ESCAPE '~' OR workspace_uris LIKE '%\\"file://$_wd_sql/\\"%' ESCAPE '~' OR workspace_uris LIKE '%\\"file://$_wd_uri\\"%' ESCAPE '~' OR workspace_uris LIKE '%\\"file://$_wd_uri/\\"%' ESCAPE '~' OR workspace_uris LIKE '%\\"$_wd_sql\\"%' ESCAPE '~' OR workspace_uris LIKE '%\\"$_wd_sql/\\"%' ESCAPE '~' ORDER BY last_modified_time DESC LIMIT 25;" 2>/dev/null || true; \
        done; \
        fi; \
        for _hfile in "$HOME/.gemini/antigravity-cli/history.jsonl" "$HOME/.gemini/antigravity/history.jsonl"; do \
        [ -f "$_hfile" ] || continue; \
        { grep -F "\\"workspace\\":\\"$_wd\\"" "$_hfile" 2>/dev/null; grep -F "\\"workspace\\": \\"$_wd\\"" "$_hfile" 2>/dev/null; grep -F "\\"workspace\\":\\"$_wd/\\"" "$_hfile" 2>/dev/null; grep -F "\\"workspace\\": \\"$_wd/\\"" "$_hfile" 2>/dev/null; } | sed -n 's/.*"conversationId"[[:space:]]*:[[:space:]]*"\\([^"]*\\)".*/\\1/p' | tail -n 25; \
        done; \
        done; \
        } | awk 'NF && !seen[$0]++' | head -n 50 | while IFS= read -r _cid; do \
        case "$_cid" in ''|.*|*/*|*..*|tempmediaStorage|scratch|*.resolved*) continue;; esac; \
        for _brel in .gemini/antigravity-cli/brain .gemini/antigravity/brain; do \
        _cdir="$HOME/$_brel/$_cid"; [ -d "$_cdir" ] || continue; \
        find "$_cdir" -maxdepth 1 -type f \(findPredicate) -print 2>/dev/null | while IFS= read -r _f; do \
        [ -n "$_f" ] || continue; \
        _bn=$(basename "$_f"); \
        _meta=$(stat -f '%m|%z' "$_f" 2>/dev/null || stat -c '%Y|%s' "$_f" 2>/dev/null || printf '0|0'); \
        printf '\(brainArtifactPrefix)%s|~/%s/%s/%s\\n' "$_meta" "$_brel" "$_cid" "$_bn"; \
        done; \
        done; \
        done | sort -t'|' -k2,2nr | head -n 40
        """
    }

    private static func sanitizePreferredBrainConversationIDs(_ rawIDs: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeBrainConversationID(trimmed) else { continue }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(trimmed)
            if result.count >= 10 {
                break
            }
        }
        return result
    }

    private static func parseMetadataLine(_ line: String) -> (epoch: Int, size: Int, path: String) {
        let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count == 3,
           let epoch = Int(parts[0].trimmingCharacters(in: .whitespaces)),
           let size = Int(parts[1].trimmingCharacters(in: .whitespaces))
        {
            return (epoch, size, String(parts[2]))
        }
        return (0, 0, line)
    }

    private static func normalizeRelativePath(_ raw: String) -> String? {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.hasPrefix("./") {
            path.removeFirst(2)
        }
        guard GitDiffHelper.isSafeRelativePath(path) else { return nil }
        return path
    }

    private static func isSafeWriteRelativePath(_ path: String) -> Bool {
        guard GitDiffHelper.isSafeRelativePath(path) else { return false }
        for scalar in path.unicodeScalars {
            let value = scalar.value
            let isAllowed =
                (value >= 0x30 && value <= 0x39) // 0-9
                || (value >= 0x41 && value <= 0x5A) // A-Z
                || (value >= 0x61 && value <= 0x7A) // a-z
                || value == 0x2E // .
                || value == 0x5F // _
                || value == 0x2D // -
                || value == 0x2F // /
                || value == 0x20 // space
            if !isAllowed {
                return false
            }
        }
        return true
    }

    private static func containsExcludedSegment(_ relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/")
        for component in components {
            if excludedDirectorySegments.contains(component.lowercased()) {
                return true
            }
        }
        return false
    }

    private static func hasHiddenComponent(_ relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/")
        return components.contains { $0.hasPrefix(".") }
    }

    private static func normalizeAbsoluteOrHomePath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private enum HomePathForm {
        case abstract(suffix: String)
        case concrete(suffix: String)

        var suffix: String {
            switch self {
            case .abstract(let suffix), .concrete(let suffix):
                suffix
            }
        }

        var isAbstract: Bool {
            if case .abstract = self { return true }
            return false
        }
    }

    private static func parseHomePathForm(_ raw: String) -> HomePathForm? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        if trimmed == "~" || trimmed == "$HOME" {
            return .abstract(suffix: "")
        }
        if trimmed.hasPrefix("~/") {
            let suffix = String(trimmed.dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return .abstract(suffix: suffix)
        }
        if trimmed.hasPrefix("$HOME/") {
            let suffix = String(trimmed.dropFirst("$HOME/".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return .abstract(suffix: suffix)
        }
        if trimmed == "/root" {
            return .concrete(suffix: "")
        }
        if trimmed.hasPrefix("/root/") {
            let suffix = String(trimmed.dropFirst("/root/".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return .concrete(suffix: suffix)
        }
        if trimmed.hasPrefix("/Users/") || trimmed.hasPrefix("/home/") {
            let parts = trimmed.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2 else { return nil }
            let username = String(parts[1])
            guard !username.isEmpty, username != ".", username != ".." else { return nil }
            if parts.count == 2 {
                return .concrete(suffix: "")
            }
            let suffix = String(parts[2]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return .concrete(suffix: suffix)
        }
        return nil
    }

    private static func trimTrailingScalars(from text: String, in characterSet: CharacterSet) -> String {
        var scalars = text.unicodeScalars
        while let last = scalars.last, characterSet.contains(last) {
            scalars.removeLast()
        }
        return String(scalars)
    }

    private static func isSafeAbsoluteOrHomePath(_ raw: String) -> Bool {
        guard !raw.contains("\0"),
              !raw.contains("\r"),
              !raw.contains("\n")
        else {
            return false
        }
        let normalized = normalizeAbsoluteOrHomePath(raw)
        guard !normalized.isEmpty, normalized != "/", normalized != "~" else {
            return false
        }
        return normalized.hasPrefix("/") || normalized.hasPrefix("~/")
    }
}

/// Observable SSH-backed state model for `AgentArtifactsView` (works with or without a `LiveSession`).
@Observable
@MainActor
final class AgentArtifactsModel {
    var selectedTab: AgentArtifactTab = .diffs
    var workingDirectory: String
    var agentSlug: String?
    var preferredBrainConversationIDs: Set<String>
    var includeAllProjectsBrainArtifacts: Bool = false

    // Diffs state
    var gitSnapshot: GitRepoSnapshot?
    var isLoadingDiffs = false
    var diffsError: String?
    var isCommitting = false
    var commitError: String?
    var selectedDiffPaths: Set<String> = []
    var isDiscardingFile: String?
    var discardError: String?

    // Linked Git worktree state
    var isLinkedWorktree = false
    var mainRepositoryPath: String?
    var isRemovingWorktree = false
    var removeWorktreeError: String?

    // PR creation state
    var isCreatingPR = false
    var createPRError: String?
    var createdPRURL: String?
    var prPreflight: ArtifactPRPreflightStatus?
    var isCheckingPRPreflight = false

    // Plans state
    var plans: [ArtifactPlanDocument] = []
    var isLoadingPlans = false
    var plansError: String?
    var selectedPlan: ArtifactPlanDocument?
    var selectedPlanContent: String?
    var isSelectedPlanTruncated = false
    var isLoadingPlanContent = false
    var planContentError: String?
    var isSavingPlan = false
    var savePlanError: String?
    var isCreatingRulesFile = false
    var openedExistingPlanNotice: String?

    // Files state
    var files: [ArtifactModifiedFile] = []
    var isLoadingFiles = false
    var filesError: String?
    var selectedFile: ArtifactModifiedFile?
    var selectedFileContent: String?
    var isSelectedFileTruncated = false
    var selectedFileImageData: Data?
    var selectedFileImage: UIImage?
    var isLoadingFileContent = false
    var fileContentError: String?

    // Preview state
    var devServers: [DetectedDevServer] = []
    var otherListeningPorts: [DetectedDevServer] = []
    var isLoadingPreview = false
    var previewError: String?

    private var loadGeneration = 0
    private var knownDiffPaths: Set<String> = []

    init(
        workingDirectory: String,
        agentSlug: String? = nil,
        preferredBrainConversationIDs: Set<String> = []
    ) {
        let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        self.workingDirectory = trimmed.isEmpty ? "~" : trimmed
        self.agentSlug = agentSlug
        self.preferredBrainConversationIDs = preferredBrainConversationIDs
    }

    var isAnyLoading: Bool {
        isLoadingDiffs || isLoadingPlans || isLoadingFiles || isLoadingPreview
    }

    var hasAgentRulesFile: Bool {
        plans.contains(where: \.isAgentRulesFile)
    }

    var totalAdditions: Int {
        gitSnapshot?.diffs.reduce(0) { $0 + $1.additions } ?? 0
    }

    var totalDeletions: Int {
        gitSnapshot?.diffs.reduce(0) { $0 + $1.deletions } ?? 0
    }

    var selectedDiffFileCount: Int {
        guard let files = gitSnapshot?.files else { return 0 }
        return files.reduce(0) { $0 + (selectedDiffPaths.contains($1.path) ? 1 : 0) }
    }

    var areAllDiffFilesSelected: Bool {
        guard let files = gitSnapshot?.files, !files.isEmpty else { return false }
        return files.allSatisfy { selectedDiffPaths.contains($0.path) }
    }

    func toggleDiffSelection(for path: String) {
        if selectedDiffPaths.contains(path) {
            selectedDiffPaths.remove(path)
        } else {
            selectedDiffPaths.insert(path)
        }
    }

    func toggleSelectAllDiffs() {
        guard let files = gitSnapshot?.files, !files.isEmpty else { return }
        if areAllDiffFilesSelected {
            selectedDiffPaths.removeAll()
        } else {
            selectedDiffPaths = Set(files.map(\.path))
        }
    }

    func badgeCount(for tab: AgentArtifactTab) -> Int {
        switch tab {
        case .diffs:
            gitSnapshot?.files.count ?? 0
        case .plans:
            plans.count
        case .files:
            files.count
        case .preview:
            devServers.filter(\.isLikelyDevServer).count
        }
    }

    /// Populates `devServers` strictly with `isLikelyDevServer == true` and moves all other listening
    /// ports into `otherListeningPorts` so background daemons never pollute primary Preview cards or badge counts.
    func applyListeningPortsOutput(_ output: String) {
        let partitioned = AgentArtifactsHelper.partitionDevServers(from: output)
        devServers = partitioned.devServers
        otherListeningPorts = partitioned.otherPorts
    }

    /// Loads all four artifact categories concurrently over SSH exec.
    /// When `onDiffsLoaded` is provided, it runs as soon as `loadDiffs` completes while the other tabs
    /// continue loading in parallel.
    func refreshAll(
        using target: AgentHostTarget,
        onDiffsLoaded: (@MainActor () async -> Void)? = nil
    ) async {
        loadGeneration += 1
        let gen = loadGeneration

        async let diffsTask: Void = loadDiffs(using: target, generation: gen)
        async let plansTask: Void = loadPlans(using: target, generation: gen)
        async let filesTask: Void = loadFiles(using: target, generation: gen)
        async let previewTask: Void = loadPreview(using: target, generation: gen)

        await diffsTask
        if let onDiffsLoaded, gen == loadGeneration {
            await onDiffsLoaded()
        }

        _ = await (plansTask, filesTask, previewTask)
    }

    /// Refreshes only the currently selected tab.
    func refreshSelectedTab(using target: AgentHostTarget) async {
        loadGeneration += 1
        let gen = loadGeneration
        switch selectedTab {
        case .diffs:
            await loadDiffs(using: target, generation: gen)
        case .plans:
            await loadPlans(using: target, generation: gen)
        case .files:
            await loadFiles(using: target, generation: gen)
        case .preview:
            await loadPreview(using: target, generation: gen)
        }
    }

    func loadDiffs(using target: AgentHostTarget, generation: Int? = nil) async {
        let expectedGen = generation ?? loadGeneration
        isLoadingDiffs = true
        diffsError = nil
        defer {
            if expectedGen == loadGeneration {
                isLoadingDiffs = false
            }
        }

        let command = AgentArtifactsHelper.statusAndDiffCommand(in: workingDirectory)
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(12))
            guard expectedGen == loadGeneration else { return }
            let snapshot = AgentArtifactsHelper.parseGitSnapshot(from: result.stdout)
            let worktreeMetadata = snapshot.isGitRepo
                ? AgentArtifactsHelper.parseWorktreeMetadata(from: result.stdout)
                : .notLinked
            gitSnapshot = snapshot
            isLinkedWorktree = worktreeMetadata.isLinkedWorktree
            mainRepositoryPath = worktreeMetadata.mainRepositoryPath
            syncSelectedDiffPaths(with: snapshot)
        } catch {
            guard expectedGen == loadGeneration else { return }
            diffsError = error.localizedDescription
        }
    }

    func loadPlans(using target: AgentHostTarget, generation: Int? = nil) async {
        let expectedGen = generation ?? loadGeneration
        isLoadingPlans = true
        plansError = nil
        defer {
            if expectedGen == loadGeneration {
                isLoadingPlans = false
            }
        }

        let command = AgentArtifactsHelper.discoverPlansCommand(
            in: workingDirectory,
            preferredBrainConversationIDs: Array(preferredBrainConversationIDs).sorted(),
            agentSlug: agentSlug,
            includeAllProjects: includeAllProjectsBrainArtifacts
        )
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(12))
            guard expectedGen == loadGeneration else { return }
            plans = AgentArtifactsHelper.parseDiscoveredPlans(
                from: result.stdout,
                agentSlug: agentSlug,
                preferredBrainConversationIDs: preferredBrainConversationIDs
            )
        } catch {
            guard expectedGen == loadGeneration else { return }
            plansError = error.localizedDescription
        }
    }

    func loadFiles(using target: AgentHostTarget, generation: Int? = nil) async {
        let expectedGen = generation ?? loadGeneration
        isLoadingFiles = true
        filesError = nil
        defer {
            if expectedGen == loadGeneration {
                isLoadingFiles = false
            }
        }

        let command = AgentArtifactsHelper.listRecentFilesCommand(
            in: workingDirectory,
            preferredBrainConversationIDs: Array(preferredBrainConversationIDs).sorted(),
            includeAllProjects: includeAllProjectsBrainArtifacts
        )
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(12))
            guard expectedGen == loadGeneration else { return }
            files = AgentArtifactsHelper.parseRecentFiles(
                from: result.stdout,
                preferredBrainConversationIDs: preferredBrainConversationIDs
            )
        } catch {
            guard expectedGen == loadGeneration else { return }
            filesError = error.localizedDescription
        }
    }

    func loadPreview(using target: AgentHostTarget, generation: Int? = nil) async {
        let expectedGen = generation ?? loadGeneration
        isLoadingPreview = true
        previewError = nil
        defer {
            if expectedGen == loadGeneration {
                isLoadingPreview = false
            }
        }

        let command = AgentArtifactsHelper.listListeningPortsCommand()
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(10))
            guard expectedGen == loadGeneration else { return }
            applyListeningPortsOutput(result.stdout)
        } catch {
            guard expectedGen == loadGeneration else { return }
            previewError = error.localizedDescription
        }
    }

    func openPlan(_ plan: ArtifactPlanDocument, using target: AgentHostTarget) async {
        selectedPlan = plan
        selectedPlanContent = nil
        isSelectedPlanTruncated = plan.sizeBytes > AgentArtifactsHelper.maxPreviewBytes
        planContentError = nil
        savePlanError = nil
        isLoadingPlanContent = true
        defer { isLoadingPlanContent = false }

        guard let command = AgentArtifactsHelper.readFileCommand(
            in: workingDirectory,
            relativePath: plan.accessPath
        ) else {
            planContentError = "Invalid file path."
            return
        }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(12))
            guard selectedPlan?.id == plan.id else { return }
            if result.exitCode != 0 && result.stdout.isEmpty {
                let errOutput = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                planContentError = errOutput.isEmpty ? "Could not read file (exit \(result.exitCode))." : errOutput
                return
            }
            isSelectedPlanTruncated = AgentArtifactsHelper.isPreviewTruncated(
                content: result.stdout,
                reportedSizeBytes: plan.sizeBytes
            )
            selectedPlanContent = result.stdout
        } catch {
            guard selectedPlan?.id == plan.id else { return }
            planContentError = error.localizedDescription
        }
    }

    /// Saves updated UTF-8 `content` for a plan, external artifact, or workspace rules file over SSH.
    /// Refuses to overwrite when the document was truncated at the 128 KB preview cap.
    func savePlan(
        _ document: ArtifactPlanDocument,
        content: String,
        using target: AgentHostTarget
    ) async -> Bool {
        if (selectedPlan?.id == document.id && isSelectedPlanTruncated)
            || document.sizeBytes > AgentArtifactsHelper.maxPreviewBytes
        {
            savePlanError = "Editing is disabled for files truncated at 128 KB to prevent data loss."
            return false
        }

        guard let command = AgentArtifactsHelper.writeFileBase64Command(
            workingDirectory: workingDirectory,
            relativePath: document.accessPath,
            content: content
        ) else {
            savePlanError = "Invalid file path."
            return false
        }

        isSavingPlan = true
        savePlanError = nil
        defer { isSavingPlan = false }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(15))
            if result.exitCode != 0 {
                let errOutput = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let stdOutput = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                savePlanError = !errOutput.isEmpty
                    ? errOutput
                    : (!stdOutput.isEmpty ? stdOutput : "Save failed (exit \(result.exitCode)).")
                return false
            }

            if selectedPlan?.id == document.id {
                selectedPlanContent = content
                isSelectedPlanTruncated = false
            }
            await loadPlans(using: target)
            return true
        } catch {
            savePlanError = error.localizedDescription
            return false
        }
    }

    /// Creates a starter plan, custom Markdown file, or agent rules document in `workingDirectory` over SSH
    /// ONLY if it does not already exist; when the file already exists (in `plans` or on disk via exit `42`),
    /// opens the existing file safely without clobbering it and sets `openedExistingPlanNotice`.
    func createDefaultRulesFile(
        filename: String? = nil,
        using target: AgentHostTarget
    ) async -> ArtifactPlanDocument? {
        let rawFilename = filename ?? AgentArtifactsHelper.defaultRulesFileName(for: agentSlug)
        guard let resolvedFilename = AgentArtifactsHelper.normalizeNewMarkdownPath(rawFilename) else {
            savePlanError = "Invalid document filename."
            return nil
        }

        openedExistingPlanNotice = nil
        savePlanError = nil

        if let existing = AgentArtifactsHelper.existingWorkspacePlan(forRelativePath: resolvedFilename, in: plans) {
            openedExistingPlanNotice = "Opened existing \(existing.relativePath)"
            await openPlan(existing, using: target)
            return selectedPlan ?? existing
        }

        let starterContent = AgentArtifactsHelper.starterContent(for: resolvedFilename)
        guard let command = AgentArtifactsHelper.createFileIfMissingBase64Command(
            workingDirectory: workingDirectory,
            relativePath: resolvedFilename,
            content: starterContent
        ) else {
            savePlanError = "Invalid document filename."
            return nil
        }

        isCreatingRulesFile = true
        defer { isCreatingRulesFile = false }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(15))
            if result.exitCode == AgentArtifactsHelper.fileAlreadyExistsExitCode {
                await loadPlans(using: target)
                let existingDoc = AgentArtifactsHelper.existingWorkspacePlan(
                    forRelativePath: resolvedFilename,
                    in: plans
                ) ?? ArtifactPlanDocument(
                    relativePath: resolvedFilename,
                    fileName: (resolvedFilename as NSString).lastPathComponent,
                    priorityRank: AgentArtifactsHelper.planPriorityRank(
                        relativePath: resolvedFilename,
                        fileName: (resolvedFilename as NSString).lastPathComponent,
                        source: .workspace,
                        agentSlug: agentSlug
                    ),
                    modifiedEpoch: 0,
                    sizeBytes: 0
                )
                openedExistingPlanNotice = "Opened existing \(existingDoc.relativePath)"
                await openPlan(existingDoc, using: target)
                return selectedPlan ?? existingDoc
            }

            if result.exitCode != 0 {
                let errOutput = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let stdOutput = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                savePlanError = !errOutput.isEmpty
                    ? errOutput
                    : (!stdOutput.isEmpty ? stdOutput : "Could not create \(resolvedFilename) (exit \(result.exitCode)).")
                return nil
            }

            await loadPlans(using: target)
            let createdDoc = AgentArtifactsHelper.existingWorkspacePlan(
                forRelativePath: resolvedFilename,
                in: plans
            ) ?? ArtifactPlanDocument(
                relativePath: resolvedFilename,
                fileName: (resolvedFilename as NSString).lastPathComponent,
                priorityRank: AgentArtifactsHelper.planPriorityRank(
                    relativePath: resolvedFilename,
                    fileName: (resolvedFilename as NSString).lastPathComponent,
                    source: .workspace,
                    agentSlug: agentSlug
                ),
                modifiedEpoch: Int(Date().timeIntervalSince1970),
                sizeBytes: starterContent.utf8.count
            )
            selectedPlan = createdDoc
            selectedPlanContent = starterContent
            isSelectedPlanTruncated = false
            planContentError = nil
            return createdDoc
        } catch {
            savePlanError = error.localizedDescription
            return nil
        }
    }

    func openFile(_ file: ArtifactModifiedFile, using target: AgentHostTarget) async {
        if file.isImage {
            isSelectedFileTruncated = false
            _ = await loadImage(for: file, using: target)
            return
        }

        selectedFile = file
        selectedFileContent = nil
        isSelectedFileTruncated = file.sizeBytes > AgentArtifactsHelper.maxPreviewBytes
        selectedFileImageData = nil
        selectedFileImage = nil
        fileContentError = nil
        isLoadingFileContent = true
        defer { isLoadingFileContent = false }

        guard let command = AgentArtifactsHelper.readFileCommand(
            in: workingDirectory,
            relativePath: file.accessPath
        ) else {
            fileContentError = "Invalid file path."
            return
        }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(12))
            guard selectedFile?.id == file.id else { return }
            if result.exitCode != 0 && result.stdout.isEmpty {
                let errOutput = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                fileContentError = errOutput.isEmpty ? "Could not read file (exit \(result.exitCode))." : errOutput
                return
            }
            isSelectedFileTruncated = AgentArtifactsHelper.isPreviewTruncated(
                content: result.stdout,
                reportedSizeBytes: file.sizeBytes
            )
            selectedFileContent = result.stdout
        } catch {
            guard selectedFile?.id == file.id else { return }
            fileContentError = error.localizedDescription
        }
    }

    @discardableResult
    func loadImage(for file: ArtifactModifiedFile, using target: AgentHostTarget) async -> UIImage? {
        selectedFile = file
        selectedFileContent = nil
        selectedFileImageData = nil
        selectedFileImage = nil
        fileContentError = nil
        isLoadingFileContent = true
        defer { isLoadingFileContent = false }

        guard let command = AgentArtifactsHelper.readImageBase64Command(
            workingDirectory: workingDirectory,
            relativePath: file.accessPath
        ) else {
            fileContentError = "Invalid image path."
            return nil
        }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(20))
            guard selectedFile?.id == file.id else { return nil }
            if result.exitCode != 0 {
                let errOutput = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                fileContentError = errOutput.isEmpty ? "Could not read image (exit \(result.exitCode))." : errOutput
                return nil
            }
            let cleaned = result.stdout.filter { !$0.isWhitespace && !$0.isNewline }
            guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters),
                  let image = UIImage(data: data)
            else {
                fileContentError = "Could not decode image data."
                return nil
            }
            selectedFileImageData = data
            selectedFileImage = image
            return image
        } catch {
            guard selectedFile?.id == file.id else { return nil }
            fileContentError = error.localizedDescription
            return nil
        }
    }

    func commitChanges(message: String, push: Bool, using target: AgentHostTarget) async -> Bool {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            commitError = "Please enter a commit message."
            return false
        }

        let allFiles = gitSnapshot?.files ?? []
        let selectedPaths = allFiles.map(\.path).filter { selectedDiffPaths.contains($0) }
        guard !selectedPaths.isEmpty else {
            commitError = "Select at least one file to commit."
            return false
        }

        isCommitting = true
        commitError = nil
        defer { isCommitting = false }

        let targetDir = resolvedRepoDirectory
        let stageAll = selectedPaths.count == allFiles.count
        guard let command = AgentArtifactsHelper.commitSelectedCommand(
            workingDirectory: targetDir,
            paths: selectedPaths,
            message: trimmed,
            push: push,
            stageAll: stageAll
        ) else {
            commitError = "Could not build git commit command for selected files."
            return false
        }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(25))
            if result.exitCode != 0 {
                let errOutput = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let stdOutput = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                commitError = !errOutput.isEmpty ? errOutput : (!stdOutput.isEmpty ? stdOutput : "Git commit failed (exit \(result.exitCode)).")
                return false
            }
            await loadDiffs(using: target)
            return true
        } catch {
            commitError = error.localizedDescription
            return false
        }
    }

    func discardFile(path: String, isUntracked: Bool, using target: AgentHostTarget) async -> Bool {
        guard let command = AgentArtifactsHelper.discardFileCommand(
            workingDirectory: resolvedRepoDirectory,
            path: path,
            isUntracked: isUntracked
        ) else {
            discardError = "Invalid file path."
            return false
        }

        isDiscardingFile = path
        discardError = nil
        defer { isDiscardingFile = nil }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(15))
            if result.exitCode != 0 {
                let errOutput = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let stdOutput = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                discardError = !errOutput.isEmpty ? errOutput : (!stdOutput.isEmpty ? stdOutput : "Discard failed (exit \(result.exitCode)).")
                return false
            }
            selectedDiffPaths.remove(path)
            await loadDiffs(using: target)
            return true
        } catch {
            discardError = error.localizedDescription
            return false
        }
    }

    /// Runs a lightweight pre-flight check for `"Create PR…"` (`gh` availability/auth, branch, dirty file count).
    func loadPRPreflight(using target: AgentHostTarget) async {
        isCheckingPRPreflight = true
        defer { isCheckingPRPreflight = false }

        let command = AgentArtifactsHelper.prPreflightCommand(in: resolvedRepoDirectory)
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(8))
            prPreflight = AgentArtifactsHelper.parsePRPreflight(from: result.stdout)
        } catch {
            prPreflight = nil
        }
    }

    func createPullRequest(
        title: String,
        body: String,
        isDraft: Bool,
        pushBranchFirst: Bool = true,
        using target: AgentHostTarget
    ) async -> String? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            createPRError = "Please enter a pull request title."
            return nil
        }

        guard let command = AgentArtifactsHelper.createPRCommand(
            workingDirectory: resolvedRepoDirectory,
            title: trimmedTitle,
            body: body,
            isDraft: isDraft,
            pushBranchFirst: pushBranchFirst
        ) else {
            createPRError = "Could not build gh pr create command."
            return nil
        }

        isCreatingPR = true
        createPRError = nil
        createdPRURL = nil
        defer { isCreatingPR = false }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(30))
            if result.exitCode != 0 {
                let errOutput = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let stdOutput = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                createPRError = !errOutput.isEmpty ? errOutput : (!stdOutput.isEmpty ? stdOutput : "gh pr create failed (exit \(result.exitCode)).")
                return nil
            }
            let parsed = AgentArtifactsHelper.parsePRURL(from: result.stdout)
                ?? AgentArtifactsHelper.parsePRURL(from: result.stderr)
            if let parsed {
                createdPRURL = parsed
                return parsed
            }
            let fallback = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            createdPRURL = fallback.isEmpty ? nil : fallback
            return createdPRURL
        } catch {
            createPRError = error.localizedDescription
            return nil
        }
    }

    func removeWorktree(force: Bool, using target: AgentHostTarget) async -> Bool {
        guard isLinkedWorktree,
              let mainRepo = mainRepositoryPath,
              let command = AgentArtifactsHelper.removeWorktreeCommand(
                  mainRepositoryPath: mainRepo,
                  worktreePath: resolvedRepoDirectory,
                  force: force
              )
        else {
            removeWorktreeError = "Could not determine linked worktree or main repository path."
            return false
        }

        isRemovingWorktree = true
        removeWorktreeError = nil
        defer { isRemovingWorktree = false }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(25))
            if result.exitCode != 0 {
                let errOutput = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let stdOutput = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                removeWorktreeError = !errOutput.isEmpty
                    ? errOutput
                    : (!stdOutput.isEmpty ? stdOutput : "Failed to remove worktree (exit \(result.exitCode)).")
                return false
            }

            isLinkedWorktree = false
            mainRepositoryPath = nil
            selectedDiffPaths.removeAll()
            knownDiffPaths.removeAll()
            await refreshAll(using: target)
            return true
        } catch {
            removeWorktreeError = error.localizedDescription
            return false
        }
    }

    private var resolvedRepoDirectory: String {
        if let root = gitSnapshot?.repoRoot.trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty {
            return root
        }
        return workingDirectory
    }

    private func syncSelectedDiffPaths(with snapshot: GitRepoSnapshot) {
        let currentPaths = Set(snapshot.files.map(\.path))
        if knownDiffPaths.isEmpty {
            selectedDiffPaths = currentPaths
        } else {
            let newlyAdded = currentPaths.subtracting(knownDiffPaths)
            selectedDiffPaths = selectedDiffPaths.intersection(currentPaths).union(newlyAdded)
        }
        knownDiffPaths = currentPaths
    }
}
