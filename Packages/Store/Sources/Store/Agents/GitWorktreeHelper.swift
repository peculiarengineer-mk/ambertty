import Foundation

/// Parsed metadata for a Git worktree returned by `git worktree list --porcelain`.
public struct GitWorktreeInfo: Identifiable, Codable, Sendable, Hashable {
    public var id: String { path }
    public let path: String
    public let head: String?
    public let branch: String?
    public let isBare: Bool
    public let isDetached: Bool

    public init(
        path: String,
        head: String? = nil,
        branch: String? = nil,
        isBare: Bool = false,
        isDetached: Bool = false
    ) {
        self.path = path
        self.head = head
        self.branch = branch
        self.isBare = isBare
        self.isDetached = isDetached
    }
}

/// Pure, POSIX-shell-safe command builder and parser for creating and listing Git worktrees on remote SSH hosts.
public enum GitWorktreeHelper {
    public static let createdPathMarker = "TERMAPP_WORKTREE_PATH:"

    private static let standardPATH = "$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
    private static let maxBranchSlugLength = 40

    // MARK: - Branch & Path Normalization

    /// Sanitizes an arbitrary string into a safe Git branch name.
    ///
    /// Trims whitespace, replaces spaces and underscores with `-`, keeps `[A-Za-z0-9._/-]`,
    /// strips `..` and `@{`, collapses repeated `/` or `-`, and strips leading/trailing `/`, `.`, `-`.
    /// Returns an empty string if no valid characters remain.
    public static func sanitizeBranchName(_ raw: String) -> String {
        var value = raw
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        while value.contains("@{") {
            value = value.replacingOccurrences(of: "@{", with: "")
        }

        var filtered = ""
        filtered.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar == "_" {
                filtered.append("-")
            } else if isAllowedBranchScalar(scalar) {
                filtered.unicodeScalars.append(scalar)
            }
        }

        var previous = ""
        value = filtered
        while value != previous {
            previous = value
            while value.contains("..") {
                value = value.replacingOccurrences(of: "..", with: "")
            }
            while value.contains("//") {
                value = value.replacingOccurrences(of: "//", with: "/")
            }
            while value.contains("--") {
                value = value.replacingOccurrences(of: "--", with: "-")
            }
            value = trimEdgeSeparators(value)
        }

        return value
    }

    /// Computes the default sibling worktree path for `repoPath` and `branchName`.
    ///
    /// Produces `<repoPath>-wt-<branchSlug>` for normal paths, or `~/worktrees/<branchSlug>`
    /// when `repoPath` is empty, `~`, `~/`, or `/`.
    public static func defaultWorktreePath(repoPath: String, branchName: String) -> String {
        let slug = worktreeBranchSlug(from: branchName)
        let normalizedRepo = normalizeRepoPath(repoPath)

        if normalizedRepo.isEmpty || normalizedRepo == "~" || normalizedRepo == "/" || normalizedRepo == "." || normalizedRepo == ".." {
            return "~/worktrees/\(slug)"
        }

        return "\(normalizedRepo)-wt-\(slug)"
    }

    // MARK: - Command Builders

    /// Builds a POSIX `sh -c` command that creates a Git worktree for `branchName` and prints
    /// `TERMAPP_WORKTREE_PATH:<resolved_path>` on success.
    public static func createWorktreeCommand(
        repoPath: String,
        branchName: String,
        worktreePath: String? = nil,
        baseRef: String? = nil
    ) -> String {
        let resolvedBranch = sanitizeBranchName(branchName)
        let resolvedTarget: String = {
            if let worktreePath {
                let trimmed = stripControlNewlines(worktreePath).trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
            return defaultWorktreePath(repoPath: repoPath, branchName: resolvedBranch)
        }()

        let cleanBaseRef = baseRef
            .map { stripControlNewlines($0).trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : $0 }

        let repoExpr = TMuxSessionHelper.shellPathExpression(for: repoPath)
        let targetExpr = TMuxSessionHelper.shellPathExpression(for: resolvedTarget)
        let branchArg = TMuxSessionHelper.shellQuote(resolvedBranch)

        var args = [repoExpr, targetExpr, branchArg]
        if let cleanBaseRef {
            args.append(TMuxSessionHelper.shellQuote(cleanBaseRef))
        }

        let inner = [
            "export PATH=\"\(standardPATH)\"",
            "cd -- \"$1\" || { printf \"Repository path not found: %s\\n\" \"$1\" >&2; exit 1; }",
            "git rev-parse --show-toplevel >/dev/null 2>&1 || { printf \"Not a git repository: %s\\n\" \"$1\" >&2; exit 1; }",
            "[ -n \"$3\" ] || { printf \"Invalid git branch name\\n\" >&2; exit 1; }",
            "if git show-ref --verify --quiet \"refs/heads/$3\"; then git worktree add \"$2\" \"$3\" || exit 1; elif [ -n \"${4:-}\" ]; then git worktree add -b \"$3\" \"$2\" \"$4\" || exit 1; else git worktree add -b \"$3\" \"$2\" || exit 1; fi",
            "_wt_resolved=$(cd -- \"$2\" && pwd -P) || exit 1",
            "printf \"%s%s\\n\" \"\(createdPathMarker)\" \"$_wt_resolved\"",
        ].joined(separator: "; ")

        return "sh -c \(TMuxSessionHelper.shellQuote(inner)) _ \(args.joined(separator: " "))"
    }

    /// Builds a POSIX `sh -c` command that lists Git worktrees in porcelain format for `repoPath`.
    public static func listWorktreesCommand(repoPath: String) -> String {
        let repoExpr = TMuxSessionHelper.shellPathExpression(for: repoPath)
        let inner = "export PATH=\"\(standardPATH)\"; cd -- \"$1\" 2>/dev/null && git worktree list --porcelain 2>/dev/null || true"
        return "sh -c \(TMuxSessionHelper.shellQuote(inner)) _ \(repoExpr)"
    }

    // MARK: - Output Parsers

    /// Extracts the resolved worktree path from output containing a `TERMAPP_WORKTREE_PATH:` marker line.
    public static func parseCreatedWorktreePath(from output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix(createdPathMarker) {
                let path = line
                    .dropFirst(createdPathMarker.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty {
                    return path
                }
            }
        }
        return nil
    }

    /// Parses `git worktree list --porcelain` stdout into `GitWorktreeInfo` entries.
    public static func parseWorktrees(from output: String) -> [GitWorktreeInfo] {
        let normalized = output
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        var results: [GitWorktreeInfo] = []
        var currentPath: String?
        var currentHead: String?
        var currentBranch: String?
        var isBare = false
        var isDetached = false

        func flush() {
            guard let path = currentPath, !path.isEmpty else {
                currentPath = nil
                currentHead = nil
                currentBranch = nil
                isBare = false
                isDetached = false
                return
            }
            results.append(
                GitWorktreeInfo(
                    path: path,
                    head: currentHead,
                    branch: currentBranch,
                    isBare: isBare,
                    isDetached: isDetached
                )
            )
            currentPath = nil
            currentHead = nil
            currentBranch = nil
            isBare = false
            isDetached = false
        }

        for rawLine in lines {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flush()
                continue
            }

            if line.hasPrefix("worktree ") {
                if currentPath != nil {
                    flush()
                }
                let path = String(line.dropFirst("worktree ".count)).trimmingCharacters(in: .whitespaces)
                currentPath = path.isEmpty ? nil : path
            } else if line.hasPrefix("HEAD ") {
                let sha = String(line.dropFirst("HEAD ".count)).trimmingCharacters(in: .whitespaces)
                currentHead = sha.isEmpty ? nil : sha
            } else if line.hasPrefix("branch ") {
                let rawRef = String(line.dropFirst("branch ".count)).trimmingCharacters(in: .whitespaces)
                let branch: String
                if rawRef.hasPrefix("refs/heads/") {
                    branch = String(rawRef.dropFirst("refs/heads/".count))
                } else {
                    branch = rawRef
                }
                currentBranch = branch.isEmpty ? nil : branch
            } else if trimmed == "bare" {
                isBare = true
            } else if trimmed == "detached" {
                isDetached = true
            }
        }

        flush()
        return results
    }

    // MARK: - Private Helpers

    private static func isAllowedBranchScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 65 && v <= 90)   // A-Z
            || (v >= 97 && v <= 122)  // a-z
            || (v >= 48 && v <= 57)   // 0-9
            || scalar == "."
            || scalar == "/"
            || scalar == "-"
    }

    private static func trimEdgeSeparators(_ value: String) -> String {
        var result = value
        while let first = result.first, first == "/" || first == "." || first == "-" {
            result.removeFirst()
        }
        while let last = result.last, last == "/" || last == "." || last == "-" {
            result.removeLast()
        }
        return result
    }

    private static func worktreeBranchSlug(from branchName: String) -> String {
        var slug = sanitizeBranchName(branchName)
            .replacingOccurrences(of: "/", with: "-")
        while slug.contains("--") {
            slug = slug.replacingOccurrences(of: "--", with: "-")
        }
        slug = trimEdgeSeparators(slug)
        if slug.count > maxBranchSlugLength {
            slug = String(slug.prefix(maxBranchSlugLength))
            slug = trimEdgeSeparators(slug)
        }
        return slug.isEmpty ? "worktree" : slug
    }

    private static func normalizeRepoPath(_ repoPath: String) -> String {
        var normalized = stripControlNewlines(repoPath).trimmingCharacters(in: .whitespaces)
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    private static func stripControlNewlines(_ value: String) -> String {
        String(value.unicodeScalars.filter { scalar in
            scalar.value != 0 && !CharacterSet.newlines.contains(scalar)
        })
    }
}
