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

/// A discovered Markdown plan or documentation file inside an agent's working directory.
struct ArtifactPlanDocument: Identifiable, Sendable, Equatable, Hashable {
    var id: String { relativePath }
    let relativePath: String
    let fileName: String
    let priorityRank: Int
    let modifiedEpoch: Int
    let sizeBytes: Int

    var isAgentRulesFile: Bool {
        AgentArtifactsHelper.isAgentRulesFileName(fileName)
    }

    var isKeyPlan: Bool {
        priorityRank >= 0 && priorityRank <= 4
    }

    var formattedSize: String {
        AgentArtifactsHelper.formatByteCount(sizeBytes)
    }

    var isImage: Bool {
        AgentArtifactsHelper.isImagePath(relativePath)
    }
}

/// A recently modified or git-changed file inside an agent's working directory.
struct ArtifactModifiedFile: Identifiable, Sendable, Equatable, Hashable {
    var id: String { relativePath }
    let relativePath: String
    let fileName: String
    let sizeBytes: Int
    let gitStatusBadge: String?
    let modifiedEpoch: Int

    var formattedSize: String {
        AgentArtifactsHelper.formatByteCount(sizeBytes)
    }

    var isImage: Bool {
        AgentArtifactsHelper.isImagePath(relativePath)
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
        self.urlString = urlString ?? "http://127.0.0.1:\(port)"
        self.isLikelyDevServer = isLikelyDevServer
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
    private static let gitDirPrefix = "TERMAPP_GIT_DIR:"
    private static let gitCommonDirPrefix = "TERMAPP_GIT_COMMON_DIR:"

    /// Excluded directory segments never traversed or surfaced in Plans or Files.
    static let excludedDirectorySegments: Set<String> = [
        "node_modules",
        ".git",
        ".build",
        ".deriveddata",
        "pods",
        ".next",
        ".nuxt",
        "dist",
        "target",
        "__pycache__",
        ".venv",
        "venv",
    ]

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

    /// Normalizes a diff hunk header line for display and prompt scoping.
    static func compactHunkContext(_ rawHunkHeader: String?) -> String? {
        guard let rawHunkHeader else { return nil }
        let trimmed = rawHunkHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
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
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && git add -- \(quotedPaths) && git commit -m \(quotedMessage)\(pushSuffix)"
    }

    /// Builds a POSIX-safe command to discard a single file's changes (`rm -f --` for untracked, `git checkout --` for tracked).
    static func discardFileCommand(workingDirectory: String, path: String, isUntracked: Bool) -> String? {
        guard GitDiffHelper.isSafeRelativePath(path) else { return nil }
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedPath = TMuxSessionHelper.shellQuote(path)
        let action = isUntracked
            ? "rm -f -- \(quotedPath)"
            : "git checkout -- \(quotedPath)"
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && \(action)"
    }

    /// Builds a POSIX-safe `gh pr create` command for creating a GitHub pull request from `workingDirectory`.
    static func createPRCommand(
        workingDirectory: String,
        title: String,
        body: String,
        isDraft: Bool
    ) -> String? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedTitle = TMuxSessionHelper.shellQuote(trimmedTitle)
        let quotedBody = TMuxSessionHelper.shellQuote(body)
        let draftFlag = isDraft ? " --draft" : ""
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && gh pr create --title \(quotedTitle) --body \(quotedBody)\(draftFlag)"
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

    /// Builds a POSIX-safe command to find Markdown plans, docs, and workspace rules files in `workingDirectory`.
    static func discoverPlansCommand(in workingDirectory: String, limit: Int = 50) -> String {
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let cappedLimit = max(1, min(limit, 200))
        let pruneExpr = "\\( -name node_modules -o -name .git -o -name .build -o -name Pods -o -name .next -o -name dist -o -name target -o -name __pycache__ -o -name .venv \\) -prune"
        let rootRulesExpr = "for _rf in CLAUDE.md AGENTS.md GEMINI.md .cursorrules; do [ -f \"$_rf\" ] && printf './%s\\n' \"$_rf\"; done"
        let findExpr = "find . -maxdepth 4 \(pruneExpr) -o -type f \\( -iname '*.md' -o -iname '*.markdown' -o -name '.cursorrules' \\) -print 2>/dev/null | head -n \(cappedLimit)"
        let statLoop = "while IFS= read -r f; do [ -n \"$f\" ] || continue; _meta=$(stat -f '%m|%z' \"$f\" 2>/dev/null || stat -c '%Y|%s' \"$f\" 2>/dev/null || printf '0|0'); printf '%s|%s\\n' \"$_meta\" \"$f\"; done"
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) 2>/dev/null || exit 0; { \(rootRulesExpr); \(findExpr); } | \(statLoop)"
    }

    /// Parses discovered Markdown & workspace rules paths (either `epoch|size|path` or plain `path` lines) and sorts by priority.
    static func parseDiscoveredPlans(from output: String) -> [ArtifactPlanDocument] {
        var seen: Set<String> = []
        var documents: [ArtifactPlanDocument] = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let (epoch, size, rawPath) = parseMetadataLine(trimmed)
            guard let normalized = normalizeRelativePath(rawPath) else { continue }

            let fileName = (normalized as NSString).lastPathComponent
            let lower = normalized.lowercased()
            let isRulesFile = isAgentRulesFileName(fileName)
            guard isRulesFile || lower.hasSuffix(".md") || lower.hasSuffix(".markdown") else { continue }
            guard !containsExcludedSegment(normalized) else { continue }
            guard seen.insert(normalized).inserted else { continue }

            let rank = planPriorityRank(relativePath: normalized, fileName: fileName)
            documents.append(
                ArtifactPlanDocument(
                    relativePath: normalized,
                    fileName: fileName,
                    priorityRank: rank,
                    modifiedEpoch: epoch,
                    sizeBytes: size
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

    /// Priority rank for Markdown plan/doc and workspace rules files (lower = higher priority).
    static func planPriorityRank(relativePath: String, fileName: String) -> Int {
        switch fileName.lowercased() {
        case "claude.md":
            return -4
        case "agents.md":
            return -3
        case "gemini.md":
            return -2
        case ".cursorrules":
            return -1
        case "task.md":
            return 0
        case "implementation_plan.md":
            return 1
        case "walkthrough.md":
            return 2
        case "plan.md":
            return 3
        case "readme.md":
            return 4
        default:
            let lowerPath = relativePath.lowercased()
            if lowerPath.hasPrefix("docs/") || lowerPath.contains("/docs/") {
                return 5
            }
            return 6
        }
    }

    /// Builds a POSIX-safe SSH command to write UTF-8 `content` to `relativePath` via base64 decoding.
    ///
    /// Rejects path traversal (`..`), absolute paths, NUL/newline bytes, and shell metacharacters outside safe filename characters.
    static func writeFileBase64Command(
        workingDirectory: String,
        relativePath: String,
        content: String
    ) -> String? {
        guard isSafeWriteRelativePath(relativePath) else { return nil }
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedPath = TMuxSessionHelper.shellQuote(relativePath)
        let encoded = Data(content.utf8).base64EncodedString()
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && printf %s '\(encoded)' | (base64 -d 2>/dev/null || base64 -D) > \(quotedPath)"
    }

    /// Normalizes a deep-link file path by stripping trailing `:line` / `:line-line` / `:line:col` suffixes,
    /// removing a leading `workingDirectory/` prefix when absolute, and trimming leading `./` segments.
    static func normalizeFocusPath(_ rawPath: String, workingDirectory: String) -> String {
        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return "" }

        // Strip trailing line/column range suffix (e.g. ":8", ":30-38", ":42:10", ":42:10-45:2").
        if let regex = try? NSRegularExpression(pattern: #":\d+(?::\d+)?(?:-\d+(?::\d+)?)?$"#) {
            let range = NSRange(path.startIndex..<path.endIndex, in: path)
            path = regex.stringByReplacingMatches(in: path, range: range, withTemplate: "")
        }

        // Strip leading workingDirectory/ prefix if present.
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
            }
        }

        while path.hasPrefix("./") {
            path.removeFirst(2)
        }

        return path
    }

    /// Builds a POSIX-safe command to read a relative file inside `workingDirectory` (bounded by `maxBytes`).
    static func readFileCommand(
        in workingDirectory: String,
        relativePath: String,
        maxBytes: Int = 131_072
    ) -> String? {
        guard GitDiffHelper.isSafeRelativePath(relativePath) else { return nil }
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedPath = TMuxSessionHelper.shellQuote(relativePath)
        let clampedBytes = max(1024, min(maxBytes, 524_288))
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
    static func readImageBase64Command(
        workingDirectory: String,
        relativePath: String,
        maxBytes: Int = 5_242_880
    ) -> String? {
        guard GitDiffHelper.isSafeRelativePath(relativePath) else { return nil }
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let quotedPath = TMuxSessionHelper.shellQuote(relativePath)
        let limit = max(1, maxBytes)
        let sizeCheck = "_size=$(stat -f '%z' -- \(quotedPath) 2>/dev/null || stat -c '%s' -- \(quotedPath) 2>/dev/null || wc -c < \(quotedPath) 2>/dev/null | tr -d ' '); [ -n \"$_size\" ] && [ \"$_size\" -le \(limit) ] || { printf 'Image exceeds %s byte preview limit\\n' \(limit) >&2; exit 2; }"
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) && \(sizeCheck) && base64 < \(quotedPath) | tr -d '\\r\\n'"
    }

    // MARK: - Recently Modified Files

    /// Builds a POSIX-safe command combining `git status --porcelain` and recent non-hidden files in `workingDirectory`.
    static func listRecentFilesCommand(in workingDirectory: String, limit: Int = 30) -> String {
        let dirExpr = TMuxSessionHelper.shellPathExpression(for: workingDirectory)
        let cappedLimit = max(1, min(limit, 100))
        let gitSection = "printf '\(filesStatusBegin)\\n'; git -c core.quotepath=false status --porcelain=v1 2>/dev/null || true; printf '\(filesStatusEnd)\\n'"
        let pruneExpr = "\\( -name '.*' ! -name '.' -o -name node_modules -o -name .git -o -name .build -o -name Pods -o -name dist -o -name target -o -name __pycache__ -o -name venv \\) -prune"
        let findExpr = "find . -maxdepth 4 \(pruneExpr) -o -type f ! -name '.*' -print 2>/dev/null | head -n \(cappedLimit * 2)"
        let statLoop = "while IFS= read -r f; do [ -n \"$f\" ] || continue; _meta=$(stat -f '%m|%z' \"$f\" 2>/dev/null || stat -c '%Y|%s' \"$f\" 2>/dev/null || printf '0|0'); printf '%s|%s\\n' \"$_meta\" \"$f\"; done"
        let findSection = "printf '\(filesFindBegin)\\n'; \(findExpr) | \(statLoop); printf '\(filesFindEnd)\\n'"
        return "export PATH=\"\(standardPATH):$PATH\"; cd -- \(dirExpr) 2>/dev/null || exit 0; \(gitSection); \(findSection)"
    }

    /// Parses combined git-status + recent-find output into deduplicated `ArtifactModifiedFile` entries.
    static func parseRecentFiles(from output: String, limit: Int = 30) -> [ArtifactModifiedFile] {
        enum Section {
            case none
            case gitStatus
            case findFiles
        }

        var section: Section = .none
        var gitLines: [String] = []
        var findLines: [String] = []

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
            }

            switch section {
            case .gitStatus:
                gitLines.append(line)
            case .findFiles:
                findLines.append(line)
            case .none:
                if !trimmed.isEmpty {
                    findLines.append(line)
                }
            }
        }

        var byPath: [String: ArtifactModifiedFile] = [:]

        // First populate from find output so we have size & mtime.
        for rawLine in findLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let (epoch, size, rawPath) = parseMetadataLine(trimmed)
            guard let normalized = normalizeRelativePath(rawPath) else { continue }
            guard !containsExcludedSegment(normalized), !hasHiddenComponent(normalized) else { continue }
            let fileName = (normalized as NSString).lastPathComponent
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

        let sorted = byPath.values.sorted { lhs, rhs in
            let lhsHasGit = lhs.gitStatusBadge != nil
            let rhsHasGit = rhs.gitStatusBadge != nil
            if lhsHasGit != rhsHasGit {
                return lhsHasGit && !rhsHasGit
            }
            if lhs.modifiedEpoch != rhs.modifiedEpoch {
                return lhs.modifiedEpoch > rhs.modifiedEpoch
            }
            return lhs.relativePath.localizedCaseInsensitiveCompare(rhs.relativePath) == .orderedAscending
        }

        return Array(sorted.prefix(max(1, limit)))
    }

    // MARK: - Dev Server Preview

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
            let isLikelyDev = item.isLikelyDevServer || extraDevPorts.contains(port)
            let processName: String
            if let raw = item.processName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                processName = raw
            } else {
                processName = isLikelyDev ? "Dev Server" : "TCP Service"
            }

            byPort[port] = DetectedDevServer(
                port: port,
                processName: processName,
                urlString: "http://127.0.0.1:\(port)",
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

    // MARK: - Private Helpers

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

    // Plans state
    var plans: [ArtifactPlanDocument] = []
    var isLoadingPlans = false
    var plansError: String?
    var selectedPlan: ArtifactPlanDocument?
    var selectedPlanContent: String?
    var isLoadingPlanContent = false
    var planContentError: String?
    var isSavingPlan = false
    var savePlanError: String?
    var isCreatingRulesFile = false

    // Files state
    var files: [ArtifactModifiedFile] = []
    var isLoadingFiles = false
    var filesError: String?
    var selectedFile: ArtifactModifiedFile?
    var selectedFileContent: String?
    var selectedFileImageData: Data?
    var selectedFileImage: UIImage?
    var isLoadingFileContent = false
    var fileContentError: String?

    // Preview state
    var devServers: [DetectedDevServer] = []
    var isLoadingPreview = false
    var previewError: String?

    private var loadGeneration = 0
    private var knownDiffPaths: Set<String> = []

    init(workingDirectory: String) {
        let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        self.workingDirectory = trimmed.isEmpty ? "~" : trimmed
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
            devServers.count
        }
    }

    /// Loads all four artifact categories concurrently over SSH exec.
    func refreshAll(using target: AgentHostTarget) async {
        loadGeneration += 1
        let gen = loadGeneration

        async let diffsTask: Void = loadDiffs(using: target, generation: gen)
        async let plansTask: Void = loadPlans(using: target, generation: gen)
        async let filesTask: Void = loadFiles(using: target, generation: gen)
        async let previewTask: Void = loadPreview(using: target, generation: gen)

        _ = await (diffsTask, plansTask, filesTask, previewTask)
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

        let command = AgentArtifactsHelper.discoverPlansCommand(in: workingDirectory)
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(12))
            guard expectedGen == loadGeneration else { return }
            plans = AgentArtifactsHelper.parseDiscoveredPlans(from: result.stdout)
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

        let command = AgentArtifactsHelper.listRecentFilesCommand(in: workingDirectory)
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(12))
            guard expectedGen == loadGeneration else { return }
            files = AgentArtifactsHelper.parseRecentFiles(from: result.stdout)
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
            devServers = AgentArtifactsHelper.parseDevServers(from: result.stdout)
        } catch {
            guard expectedGen == loadGeneration else { return }
            previewError = error.localizedDescription
        }
    }

    func openPlan(_ plan: ArtifactPlanDocument, using target: AgentHostTarget) async {
        selectedPlan = plan
        selectedPlanContent = nil
        planContentError = nil
        savePlanError = nil
        isLoadingPlanContent = true
        defer { isLoadingPlanContent = false }

        guard let command = AgentArtifactsHelper.readFileCommand(
            in: workingDirectory,
            relativePath: plan.relativePath
        ) else {
            planContentError = "Invalid file path."
            return
        }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(12))
            guard selectedPlan?.id == plan.id else { return }
            selectedPlanContent = result.stdout
        } catch {
            guard selectedPlan?.id == plan.id else { return }
            planContentError = error.localizedDescription
        }
    }

    /// Saves updated UTF-8 `content` for a plan or workspace rules file over SSH.
    func savePlan(
        _ document: ArtifactPlanDocument,
        content: String,
        using target: AgentHostTarget
    ) async -> Bool {
        guard let command = AgentArtifactsHelper.writeFileBase64Command(
            workingDirectory: workingDirectory,
            relativePath: document.relativePath,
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
            }
            await loadPlans(using: target)
            return true
        } catch {
            savePlanError = error.localizedDescription
            return false
        }
    }

    /// Creates a starter workspace rules file (default `CLAUDE.md`) in `workingDirectory` over SSH and selects it.
    func createDefaultRulesFile(
        filename: String = "CLAUDE.md",
        using target: AgentHostTarget
    ) async -> ArtifactPlanDocument? {
        let starterContent = """
        # Project Instructions

        ## Build & Test
        - Add build, lint, and test commands here.

        ## Architecture & Conventions
        - Document key directories, patterns, and coding rules here.
        """

        guard let command = AgentArtifactsHelper.writeFileBase64Command(
            workingDirectory: workingDirectory,
            relativePath: filename,
            content: starterContent
        ) else {
            savePlanError = "Invalid rules filename."
            return nil
        }

        isCreatingRulesFile = true
        savePlanError = nil
        defer { isCreatingRulesFile = false }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(15))
            if result.exitCode != 0 {
                let errOutput = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let stdOutput = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                savePlanError = !errOutput.isEmpty
                    ? errOutput
                    : (!stdOutput.isEmpty ? stdOutput : "Could not create \(filename) (exit \(result.exitCode)).")
                return nil
            }

            await loadPlans(using: target)
            let createdDoc = plans.first(where: { $0.relativePath == filename })
                ?? ArtifactPlanDocument(
                    relativePath: filename,
                    fileName: (filename as NSString).lastPathComponent,
                    priorityRank: AgentArtifactsHelper.planPriorityRank(relativePath: filename, fileName: filename),
                    modifiedEpoch: Int(Date().timeIntervalSince1970),
                    sizeBytes: starterContent.utf8.count
                )
            selectedPlan = createdDoc
            selectedPlanContent = starterContent
            planContentError = nil
            return createdDoc
        } catch {
            savePlanError = error.localizedDescription
            return nil
        }
    }

    func openFile(_ file: ArtifactModifiedFile, using target: AgentHostTarget) async {
        if file.isImage {
            _ = await loadImage(for: file, using: target)
            return
        }

        selectedFile = file
        selectedFileContent = nil
        selectedFileImageData = nil
        selectedFileImage = nil
        fileContentError = nil
        isLoadingFileContent = true
        defer { isLoadingFileContent = false }

        guard let command = AgentArtifactsHelper.readFileCommand(
            in: workingDirectory,
            relativePath: file.relativePath
        ) else {
            fileContentError = "Invalid file path."
            return
        }

        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(12))
            guard selectedFile?.id == file.id else { return }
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
            relativePath: file.relativePath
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

    func createPullRequest(
        title: String,
        body: String,
        isDraft: Bool,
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
            isDraft: isDraft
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
