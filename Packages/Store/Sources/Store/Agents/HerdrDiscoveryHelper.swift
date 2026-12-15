import Foundation

/// Execution state of a discovered `herdr` workspace or pane.
public enum HerdrSessionState: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case blocked
    case working
    case done
    case idle
}

/// Metadata for a workspace or pane discovered via the optional `herdr` CLI.
public struct HerdrDiscoveredSession: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let workspaceName: String
    public let agentName: String
    public let currentPath: String?
    public let state: HerdrSessionState
    public let previewLine: String?

    public init(
        id: String,
        workspaceName: String,
        agentName: String,
        currentPath: String? = nil,
        state: HerdrSessionState = .idle,
        previewLine: String? = nil
    ) {
        self.id = id
        self.workspaceName = workspaceName
        self.agentName = agentName
        self.currentPath = currentPath
        self.state = state
        self.previewLine = previewLine
    }
}

/// Zero-dependency POSIX discovery command builder and JSON parser for optional `herdr` hosts.
///
/// Hosts without `herdr` installed cleanly no-op with exit code `0` and empty output so plain
/// `tmux`-only hosts never see errors.
public enum HerdrDiscoveryHelper {
    private static let discoveryPATH =
        "$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

    /// Builds a POSIX-safe shell command that probes for `herdr` and emits JSON when present.
    ///
    /// Never fails or writes to stderr when `herdr` is not installed.
    public static func discoveryCommand() -> String {
        "PATH=\"\(discoveryPATH)\"; command -v herdr >/dev/null 2>&1 || exit 0; herdr status --json 2>/dev/null || herdr list --json 2>/dev/null || true"
    }

    /// Parses raw stdout from `discoveryCommand()` into discovered `herdr` sessions.
    ///
    /// Gracefully returns `[]` on empty, non-JSON, or malformed output.
    /// Supports both top-level JSON arrays (`[...]`) and wrapped objects
    /// (`{"sessions": [...]}`, `{"workspaces": [...]}`, `{"panes": [...]}`).
    public static func parseDiscoveryOutput(_ raw: String) -> [HerdrDiscoveredSession] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return []
        }

        guard let jsonObject = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return []
        }

        let rawItems = extractItems(from: jsonObject)
        return rawItems.compactMap(parseSession(from:))
    }

    /// Maps a raw status string into a normalized `HerdrSessionState`.
    public static func mapState(_ rawStatus: String?) -> HerdrSessionState {
        guard let rawStatus else { return .idle }
        let normalized = rawStatus
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")

        switch normalized {
        case "blocked", "waiting", "needs_input", "approval",
             "needs_approval", "awaiting_approval", "waiting_for_input":
            return .blocked
        case "working", "running", "busy", "active", "in_progress":
            return .working
        case "done", "completed", "finished", "complete", "succeeded":
            return .done
        default:
            return .idle
        }
    }

    // MARK: - Private Parsing Helpers

    private static func extractItems(from jsonObject: Any) -> [[String: Any]] {
        if let array = jsonObject as? [Any] {
            return array.compactMap { $0 as? [String: Any] }
        }

        if let dict = jsonObject as? [String: Any] {
            for containerKey in ["sessions", "workspaces", "panes"] {
                if let array = dict[containerKey] as? [Any] {
                    return array.compactMap { $0 as? [String: Any] }
                }
            }
        }

        return []
    }

    private static func parseSession(from dict: [String: Any]) -> HerdrDiscoveredSession? {
        let rawID = firstNonEmptyString(
            in: dict,
            keys: ["id", "pane_id", "paneId", "session_id", "sessionId", "workspace_id", "workspaceId"]
        )
        let rawWorkspace = firstNonEmptyString(
            in: dict,
            keys: ["name", "workspace", "workspace_name", "workspaceName", "title"]
        )

        guard let id = rawID ?? rawWorkspace else {
            return nil
        }

        let workspaceName = rawWorkspace ?? id
        let agentName = firstNonEmptyString(
            in: dict,
            keys: ["agent", "agent_name", "agentName", "command", "tool"]
        ) ?? ""
        let currentPath = firstNonEmptyString(
            in: dict,
            keys: ["cwd", "path", "current_path", "currentPath", "dir", "directory"]
        )
        let rawStatus = firstNonEmptyString(
            in: dict,
            keys: ["state", "status"]
        )
        let previewLine = firstNonEmptyString(
            in: dict,
            keys: ["preview", "preview_line", "previewLine", "summary", "prompt", "last_line", "lastLine"]
        )

        return HerdrDiscoveredSession(
            id: id,
            workspaceName: workspaceName,
            agentName: agentName,
            currentPath: currentPath,
            state: mapState(rawStatus),
            previewLine: previewLine
        )
    }

    private static func firstNonEmptyString(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            guard let value = dict[key] else { continue }

            if let string = value as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            } else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                return number.stringValue
            }
        }
        return nil
    }
}
