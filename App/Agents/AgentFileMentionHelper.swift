import Foundation

/// Pure, POSIX-shell-safe remote repository file discovery and `@file` mention autocomplete helpers.
enum AgentFileMentionHelper {
    /// Builds a fast, POSIX-safe single-shot SSH command that lists tracked repository files
    /// via `git ls-files` (capped at 500), falling back to a bounded `find` scan (capped at 300)
    /// when `workingDirectory` is not a git repository or has no tracked files.
    static func listRepoFilesCommand(workingDirectory: String?) -> String {
        let trimmedWD = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let quotedWD = shellSingleQuote(trimmedWD)

        let script = [
            "wd=\"$1\";",
            "if [ -z \"$wd\" ]; then",
            "  wd=\"$HOME\";",
            "else",
            "  case \"$wd\" in",
            "    '~') wd=\"$HOME\" ;;",
            "    '~/'*) wd=\"$HOME/${wd#~/}\" ;;",
            "  esac;",
            "fi;",
            "cd \"$wd\" 2>/dev/null || exit 0;",
            "if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then",
            "  out=$(git ls-files 2>/dev/null | head -n 500);",
            "  if [ -n \"$out\" ]; then",
            "    printf '%s\\n' \"$out\";",
            "    exit 0;",
            "  fi;",
            "fi;",
            "find . -maxdepth 4 -type f -not -path '*/.*' -not -path './node_modules/*' -not -path './.build/*' 2>/dev/null | sed 's|^\\./||' | head -n 300",
        ].joined(separator: " ")

        return "LC_ALL=C sh -c \(shellSingleQuote(script)) _ \(quotedWD)"
    }

    /// Parses newline-delimited file paths from SSH stdout: trims whitespace, strips leading `./`,
    /// removes empty entries, and deduplicates while preserving order.
    static func parseFileList(from stdout: String) -> [String] {
        guard !stdout.isEmpty else { return [] }

        let normalized = stdout
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var seen: Set<String> = []
        var result: [String] = []

        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            while line.hasPrefix("./") {
                line.removeFirst(2)
            }
            guard !line.isEmpty, seen.insert(line).inserted else { continue }
            result.append(line)
        }

        return result
    }

    /// Detects an active trailing `@token` at the end of `draft`.
    /// Returns `""` for a bare trailing `"@"`, `"styles"` for `"fix @styles"`, and `nil` when
    /// `@` is preceded by an alphanumeric/underscore character (e.g. `dev@example.com`)
    /// or when whitespace follows the `@token`.
    static func activeMentionQuery(in draft: String) -> String? {
        guard let atIndex = trailingMentionStartIndex(in: draft) else {
            return nil
        }
        let queryStart = draft.index(after: atIndex)
        return String(draft[queryStart...])
    }

    /// Case-insensitive fuzzy/substring file matcher prioritizing:
    /// 1. Basename prefix match
    /// 2. Basename substring match
    /// 3. Full-path substring match
    /// 4. Ordered subsequence fuzzy match (e.g. `"rhv"` -> `RootHostView.swift`)
    static func matchingFiles(in files: [String], query: String, limit: Int = 12) -> [String] {
        guard limit > 0, !files.isEmpty else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Array(files.prefix(limit))
        }

        let needle = trimmed.lowercased()

        struct ScoredFile {
            let file: String
            let tier: Int
            let basenameLength: Int
            let pathLength: Int
            let originalIndex: Int
        }

        var scored: [ScoredFile] = []
        scored.reserveCapacity(min(files.count, limit * 2))

        for (index, file) in files.enumerated() {
            let lowerPath = file.lowercased()
            let basename: String
            if let slashIdx = lowerPath.lastIndex(of: "/") {
                basename = String(lowerPath[lowerPath.index(after: slashIdx)...])
            } else {
                basename = lowerPath
            }

            let tier: Int
            if basename.hasPrefix(needle) {
                tier = 0
            } else if basename.contains(needle) {
                tier = 1
            } else if lowerPath.contains(needle) {
                tier = 2
            } else if isOrderedSubsequence(needle, in: lowerPath) {
                tier = 3
            } else {
                continue
            }

            scored.append(
                ScoredFile(
                    file: file,
                    tier: tier,
                    basenameLength: basename.count,
                    pathLength: lowerPath.count,
                    originalIndex: index
                )
            )
        }

        scored.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.basenameLength != rhs.basenameLength { return lhs.basenameLength < rhs.basenameLength }
            if lhs.pathLength != rhs.pathLength { return lhs.pathLength < rhs.pathLength }
            return lhs.originalIndex < rhs.originalIndex
        }

        return scored.prefix(limit).map(\.file)
    }

    /// Replaces the active trailing `@query` token in `draft` with `"@\(filePath) "`,
    /// preserving any preceding text.
    static func applyingMention(_ filePath: String, to draft: String) -> String {
        let insertion = "@\(filePath) "
        if let atIndex = trailingMentionStartIndex(in: draft) {
            return String(draft[..<atIndex]) + insertion
        }
        if draft.isEmpty || draft.last?.isWhitespace == true {
            return draft + insertion
        }
        return draft + " " + insertion
    }

    // MARK: - Private Helpers

    /// Returns the index of `@` for a valid active trailing mention token, or `nil`.
    private static func trailingMentionStartIndex(in draft: String) -> String.Index? {
        guard !draft.isEmpty else { return nil }
        if draft.last?.isWhitespace == true { return nil }

        // Find the start of the trailing non-whitespace segment.
        var tokenStart = draft.endIndex
        while tokenStart > draft.startIndex {
            let prev = draft.index(before: tokenStart)
            if draft[prev].isWhitespace {
                break
            }
            tokenStart = prev
        }

        // Find the last `@` inside the trailing segment.
        guard let atIndex = draft[tokenStart...].lastIndex(of: "@") else {
            return nil
        }

        // Reject emails / identifiers where `@` is preceded by an alphanumeric or underscore character.
        if atIndex > draft.startIndex {
            let beforeAt = draft[draft.index(before: atIndex)]
            if beforeAt.isLetter || beforeAt.isNumber || beforeAt == "_" {
                return nil
            }
        }

        return atIndex
    }

    private static func isOrderedSubsequence(_ needle: String, in haystack: String) -> Bool {
        var needleIdx = needle.startIndex
        for ch in haystack {
            if ch == needle[needleIdx] {
                needleIdx = needle.index(after: needleIdx)
                if needleIdx == needle.endIndex {
                    return true
                }
            }
        }
        return needleIdx == needle.endIndex
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
