import Foundation
import Store

/// Filter options for the priority-sorted Agent Inbox chip bar.
enum AgentInboxFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case blocked
    case working
    case done
    case idle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .blocked: "Blocked"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        }
    }

    var matchingStatus: AgentInboxStatus? {
        switch self {
        case .all: nil
        case .blocked: .blocked
        case .working: .working
        case .done: .done
        case .idle: .idle
        }
    }
}

/// Identifies whether an inbox card is backed by an active in-app terminal tab or a remote `tmux` session.
enum AgentInboxSource: Equatable, Hashable, Sendable {
    case live(sessionID: UUID)
    case remote(isCached: Bool)
}

/// Inline quick actions available directly on an inbox card.
enum AgentInboxQuickAction: Equatable, Hashable, Sendable {
    case approve
    case deny
    case reply
}

/// Unified model representing either an active in-app AI `LiveSession` or a remote `tmux` AI session.
struct AgentInboxItem: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let hostID: UUID
    let hostLabel: String
    let sessionName: String
    let agentSlug: String
    let agentName: String
    let agentSymbol: String
    let agentColorToken: String
    let projectSlug: String
    let currentPath: String?
    let status: AgentInboxStatus
    let previewLines: [String]
    let blockedPrompt: String?
    let lastActivityAt: Date?
    let source: AgentInboxSource
    let isConnected: Bool

    var isLive: Bool {
        if case .live = source { return true }
        return false
    }

    var isCached: Bool {
        if case .remote(let cached) = source { return cached }
        return false
    }

    var liveSessionID: UUID? {
        if case .live(let sessionID) = source { return sessionID }
        return nil
    }

    /// Headline shown on the inbox card, e.g. `Claude Code · ambertty`.
    var displayTitle: String {
        let suffix = projectSlug.isEmpty ? sessionName : projectSlug
        if suffix.isEmpty || suffix.lowercased() == agentName.lowercased() {
            return agentName
        }
        return "\(agentName) · \(suffix)"
    }

    /// Up to 2 lines shown in the monospace terminal peek area.
    var effectivePreviewLines: [String] {
        let cleaned = previewLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleaned.isEmpty {
            return Array(cleaned.suffix(2))
        }
        if let blockedPrompt {
            let trimmed = blockedPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return [trimmed]
            }
        }
        return []
    }
}

/// Priority-ordered section in the Agent Inbox.
struct AgentInboxSection: Identifiable, Equatable, Sendable {
    let status: AgentInboxStatus
    let items: [AgentInboxItem]

    var id: AgentInboxStatus { status }

    var title: String {
        switch status {
        case .blocked: "Needs Attention"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        }
    }
}

/// Pure, testable inbox state transformations, grouping, filtering, and badge counting.
enum AgentInboxReducer {
    /// Canonical deduplication key for matching a live session with a remote/cached `tmux` session.
    static func deduplicationKey(hostID: UUID, sessionName: String) -> String {
        "\(hostID.uuidString)::\(sessionName)"
    }

    /// Maps an in-app `LiveSession`'s `AgentActivityState` to the unified `AgentInboxStatus`.
    static func inboxStatus(for activityState: AgentActivityState) -> AgentInboxStatus {
        switch activityState {
        case .waitingForApproval: .blocked
        case .running: .working
        case .completed: .done
        case .idle: .idle
        }
    }

    /// Maps an optional `herdr` workspace's `HerdrSessionState` to the unified `AgentInboxStatus`.
    static func inboxStatus(forHerdrState herdrState: HerdrSessionState) -> AgentInboxStatus {
        switch herdrState {
        case .blocked: .blocked
        case .working: .working
        case .done: .done
        case .idle: .idle
        }
    }

    /// Filters inbox items by the selected chip filter.
    static func filter(_ items: [AgentInboxItem], by filter: AgentInboxFilter) -> [AgentInboxItem] {
        guard let targetStatus = filter.matchingStatus else {
            return items
        }
        return items.filter { $0.status == targetStatus }
    }

    /// Groups items into priority-ordered, non-empty sections (`Needs Attention`, `Working`, `Done`, `Idle`).
    static func groupedSections(from items: [AgentInboxItem]) -> [AgentInboxSection] {
        let grouped = Dictionary(grouping: items, by: \.status)
        let orderedStatuses = AgentInboxStatus.allCases.sorted { $0.sortPriority < $1.sortPriority }

        return orderedStatuses.compactMap { status in
            guard let bucket = grouped[status], !bucket.isEmpty else { return nil }
            let sorted = bucket.sorted { lhs, rhs in
                if lhs.isLive != rhs.isLive {
                    return lhs.isLive && !rhs.isLive
                }
                if lhs.isCached != rhs.isCached {
                    return !lhs.isCached && rhs.isCached
                }
                let lhsDate = lhs.lastActivityAt ?? .distantPast
                let rhsDate = rhs.lastActivityAt ?? .distantPast
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                let hostOrder = lhs.hostLabel.localizedCaseInsensitiveCompare(rhs.hostLabel)
                if hostOrder != .orderedSame {
                    return hostOrder == .orderedAscending
                }
                return lhs.sessionName.localizedCaseInsensitiveCompare(rhs.sessionName) == .orderedAscending
            }
            return AgentInboxSection(status: status, items: sorted)
        }
    }

    /// Counts items matching a specific status.
    static func count(of status: AgentInboxStatus, in items: [AgentInboxItem]) -> Int {
        items.reduce(into: 0) { count, item in
            if item.status == status {
                count += 1
            }
        }
    }

    /// Computes the deduplicated count of blocked agents across active `LiveSession`s and `CachedAISession`s.
    ///
    /// When a session is open in an in-app tab, its live `agentActivityState` is authoritative so a stale
    /// cached `.blocked` status is never double-counted or left behind after approval.
    @MainActor
    static func blockedCount(
        liveSessions: [LiveSession],
        cachedSessions: [CachedAISession]
    ) -> Int {
        var liveKeys: Set<String> = []
        var blockedKeys: Set<String> = []

        for live in liveSessions {
            let key: String
            if let ctx = live.aiAgentContext {
                key = deduplicationKey(hostID: live.hostID, sessionName: ctx.sessionName)
                liveKeys.insert(key)
            } else {
                key = "live:\(live.id.uuidString)"
            }
            if case .waitingForApproval = live.agentActivityState {
                blockedKeys.insert(key)
            }
        }

        for cached in cachedSessions {
            let key = deduplicationKey(hostID: cached.hostID, sessionName: cached.sessionName)
            guard !liveKeys.contains(key) else { continue }
            if cached.lastInboxStatus == .blocked {
                blockedKeys.insert(key)
            }
        }

        return blockedKeys.count
    }
}
