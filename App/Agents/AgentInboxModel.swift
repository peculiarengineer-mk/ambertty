import Foundation
import Store

/// Validated deep-link payload posted via `Notification.Name("termapp.openAgentControl")`
/// when a Widget, Live Activity, or Notification tap targets a specific AI agent session.
struct AgentDeepLinkOpenRequest: Equatable, Sendable {
    let hostID: UUID
    let sessionName: String
    let agentSlug: String?

    init(hostID: UUID, sessionName: String, agentSlug: String? = nil) {
        self.hostID = hostID
        self.sessionName = sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSlug = agentSlug?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.agentSlug = (trimmedSlug?.isEmpty == false) ? trimmedSlug : nil
    }

    static func parse(userInfo: [AnyHashable: Any]?) -> AgentDeepLinkOpenRequest? {
        guard let userInfo else { return nil }

        let resolvedHostID: UUID?
        if let uuid = userInfo["hostID"] as? UUID {
            resolvedHostID = uuid
        } else if let rawHostID = userInfo["hostID"] as? String {
            resolvedHostID = UUID(uuidString: rawHostID.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            resolvedHostID = nil
        }

        guard let hostID = resolvedHostID,
              let rawSession = userInfo["sessionName"] as? String else {
            return nil
        }

        let trimmedSession = rawSession.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSession.isEmpty else { return nil }

        let rawSlug = userInfo["agentSlug"] as? String
        return AgentDeepLinkOpenRequest(
            hostID: hostID,
            sessionName: trimmedSession,
            agentSlug: rawSlug
        )
    }
}

/// Buffers `termapp.openAgentControl` notifications posted while `AgentsDashboardView` is mounting
/// (e.g. cold launch or tab switch from Hosts/Settings) so deep-link taps are never dropped.
@MainActor
final class AgentControlDeepLinkRelay {
    static let shared = AgentControlDeepLinkRelay()

    private(set) var pendingRequest: AgentDeepLinkOpenRequest?

    init(notificationCenter: NotificationCenter = .default) {
        notificationCenter.addObserver(
            self,
            selector: #selector(handleOpenAgentControlNotification(_:)),
            name: .termOpenAgentControl,
            object: nil
        )
    }

    @objc
    nonisolated private func handleOpenAgentControlNotification(_ notification: Notification) {
        let parsed = AgentDeepLinkOpenRequest.parse(userInfo: notification.userInfo)
        guard let parsed else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.pendingRequest = parsed
            }
        } else {
            Task { @MainActor [weak self] in
                self?.pendingRequest = parsed
            }
        }
    }

    func store(_ request: AgentDeepLinkOpenRequest) {
        pendingRequest = request
    }

    func consumePendingRequest() -> AgentDeepLinkOpenRequest? {
        defer { pendingRequest = nil }
        return pendingRequest
    }
}

/// Grouping mode for the Agent Inbox list.
enum AgentInboxGroupingMode: String, CaseIterable, Identifiable, Sendable {
    case byPriority
    case byWorkspace

    var id: String { rawValue }

    var title: String {
        switch self {
        case .byPriority: "Priority"
        case .byWorkspace: "Workspaces"
        }
    }
}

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
    let acknowledgedAt: Date?
    let lastPreviewHash: String?
    let workspaceNameOverride: String?
    let paneCount: Int

    init(
        id: String,
        hostID: UUID,
        hostLabel: String,
        sessionName: String,
        agentSlug: String,
        agentName: String,
        agentSymbol: String,
        agentColorToken: String,
        projectSlug: String,
        currentPath: String?,
        status: AgentInboxStatus,
        previewLines: [String],
        blockedPrompt: String?,
        lastActivityAt: Date?,
        source: AgentInboxSource,
        isConnected: Bool,
        acknowledgedAt: Date? = nil,
        lastPreviewHash: String? = nil,
        workspaceNameOverride: String? = nil,
        paneCount: Int = 1
    ) {
        self.id = id
        self.hostID = hostID
        self.hostLabel = hostLabel
        self.sessionName = sessionName
        self.agentSlug = agentSlug
        self.agentName = agentName
        self.agentSymbol = agentSymbol
        self.agentColorToken = agentColorToken
        self.projectSlug = projectSlug
        self.currentPath = currentPath
        self.status = status
        self.previewLines = previewLines
        self.blockedPrompt = blockedPrompt
        self.lastActivityAt = lastActivityAt
        self.source = source
        self.isConnected = isConnected
        self.acknowledgedAt = acknowledgedAt
        self.lastPreviewHash = lastPreviewHash
        self.workspaceNameOverride = workspaceNameOverride
        self.paneCount = paneCount
    }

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

/// Workspace-grouped container of Agent Inbox items with rolled-up status counts.
struct AgentWorkspaceGroup: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let subtitle: String?
    let items: [AgentInboxItem]

    var blockedCount: Int {
        items.reduce(into: 0) { if $1.status == .blocked { $0 += 1 } }
    }

    var workingCount: Int {
        items.reduce(into: 0) { if $1.status == .working { $0 += 1 } }
    }

    var doneCount: Int {
        items.reduce(into: 0) { if $1.status == .done { $0 += 1 } }
    }

    var idleCount: Int {
        items.reduce(into: 0) { if $1.status == .idle { $0 += 1 } }
    }

    var highestPriorityStatus: AgentInboxStatus {
        items.min(by: { $0.status.sortPriority < $1.status.sortPriority })?.status ?? .idle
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

    /// Reconciles a `tmux`-backed `LiveSession`'s `AgentActivityState` against a fresh, non-cached
    /// `tmux capture-pane` classification so answering an approval prompt from chat (or another SSH client)
    /// clears stale `.waitingForApproval` / `.running` states immediately.
    static func reconciledActivityState(
        liveState: AgentActivityState,
        isTmuxBacked: Bool,
        remoteRawStatus: AgentInboxStatus?,
        remoteBlockedPrompt: String? = nil,
        isRemoteCached: Bool = false
    ) -> AgentActivityState {
        guard isTmuxBacked, !isRemoteCached, let remoteRawStatus else {
            return liveState
        }

        switch remoteRawStatus {
        case .blocked:
            let existingPrompt: String? = {
                if case .waitingForApproval(let prompt) = liveState {
                    return prompt
                }
                return nil
            }()
            let trimmedRemote = remoteBlockedPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = (trimmedRemote?.isEmpty == false ? trimmedRemote : nil)
                ?? existingPrompt
                ?? "Waiting for user input"
            return .waitingForApproval(prompt: prompt)
        case .working:
            return .running
        case .done:
            return .completed
        case .idle:
            if case .completed = liveState {
                return .completed
            }
            return .idle
        }
    }

    /// Resolves the raw `AgentInboxStatus` for an open `LiveSession`, preferring fresh non-cached
    /// `tmux capture-pane` classifications when `isTmuxBacked` is `true`.
    static func reconciledInboxStatus(
        liveState: AgentActivityState,
        isTmuxBacked: Bool,
        remoteRawStatus: AgentInboxStatus?,
        isRemoteCached: Bool = false
    ) -> AgentInboxStatus {
        let reconciled = reconciledActivityState(
            liveState: liveState,
            isTmuxBacked: isTmuxBacked,
            remoteRawStatus: remoteRawStatus,
            isRemoteCached: isRemoteCached
        )
        return inboxStatus(for: reconciled)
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

    /// Returns `true` when a session's raw status represents new active work (`.working` or `.blocked`),
    /// invalidating any prior `.done` read acknowledgment (including empty-preview acknowledgments).
    static func shouldClearReadState(for rawStatus: AgentInboxStatus) -> Bool {
        rawStatus == .working || rawStatus == .blocked
    }

    /// Computes the effective display status after applying read-state acknowledgment.
    ///
    /// Only demotes `.done` → `.idle` when `acknowledgedAt != nil` and the current preview
    /// snippet's deterministic hash still matches `lastPreviewHash`. `.blocked` and `.working`
    /// are never suppressed by acknowledgment.
    static func effectiveStatus(
        rawStatus: AgentInboxStatus,
        acknowledgedAt: Date?,
        previewSnippet: String?,
        lastPreviewHash: String?
    ) -> AgentInboxStatus {
        guard rawStatus == .done, acknowledgedAt != nil else {
            return rawStatus
        }
        if AISessionCacheStore.previewHash(for: previewSnippet) == lastPreviewHash {
            return .idle
        }
        return .done
    }

    /// Groups items by normalized workspace key, sorting items within each workspace by urgency
    /// and sorting workspaces by urgency, rolled-up counts, and title.
    static func groupedWorkspaces(from items: [AgentInboxItem]) -> [AgentWorkspaceGroup] {
        guard !items.isEmpty else { return [] }

        var buckets: [String: (displayTitle: String, items: [AgentInboxItem])] = [:]
        for item in items {
            let displayTitle = resolvedWorkspaceTitle(for: item)
            let key = displayTitle.lowercased()
            if var existing = buckets[key] {
                existing.items.append(item)
                buckets[key] = existing
            } else {
                buckets[key] = (displayTitle: displayTitle, items: [item])
            }
        }

        let groups: [AgentWorkspaceGroup] = buckets.map { key, bucket in
            let sortedItems = bucket.items.sorted(by: compareItemsByUrgencyAndActivity)
            let title = sortedItems.first.map(resolvedWorkspaceTitle(for:)) ?? bucket.displayTitle
            let subtitle = resolvedWorkspaceSubtitle(for: sortedItems, title: title)
            return AgentWorkspaceGroup(
                id: key,
                title: title,
                subtitle: subtitle,
                items: sortedItems
            )
        }

        return groups.sorted { lhs, rhs in
            if lhs.highestPriorityStatus.sortPriority != rhs.highestPriorityStatus.sortPriority {
                return lhs.highestPriorityStatus.sortPriority < rhs.highestPriorityStatus.sortPriority
            }
            if lhs.blockedCount != rhs.blockedCount {
                return lhs.blockedCount > rhs.blockedCount
            }
            if lhs.workingCount != rhs.workingCount {
                return lhs.workingCount > rhs.workingCount
            }
            if lhs.doneCount != rhs.doneCount {
                return lhs.doneCount > rhs.doneCount
            }
            let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    /// Groups items into priority-ordered, non-empty sections (`Needs Attention`, `Working`, `Done`, `Idle`).
    static func groupedSections(from items: [AgentInboxItem]) -> [AgentInboxSection] {
        let grouped = Dictionary(grouping: items, by: \.status)
        let orderedStatuses = AgentInboxStatus.allCases.sorted { $0.sortPriority < $1.sortPriority }

        return orderedStatuses.compactMap { status in
            guard let bucket = grouped[status], !bucket.isEmpty else { return nil }
            let sorted = bucket.sorted(by: compareItemsWithinStatus)
            return AgentInboxSection(status: status, items: sorted)
        }
    }

    private static func compareItemsByUrgencyAndActivity(_ lhs: AgentInboxItem, _ rhs: AgentInboxItem) -> Bool {
        if lhs.status.sortPriority != rhs.status.sortPriority {
            return lhs.status.sortPriority < rhs.status.sortPriority
        }
        return compareItemsWithinStatus(lhs, rhs)
    }

    private static func compareItemsWithinStatus(_ lhs: AgentInboxItem, _ rhs: AgentInboxItem) -> Bool {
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

    private static func resolvedWorkspaceTitle(for item: AgentInboxItem) -> String {
        if let override = item.workspaceNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        if let basename = pathBasename(from: item.currentPath) {
            return basename
        }
        let trimmedProject = item.projectSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedProject.isEmpty {
            return trimmedProject
        }
        let trimmedHost = item.hostLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty {
            return trimmedHost
        }
        return "Workspace"
    }

    private static func pathBasename(from rawPath: String?) -> String? {
        guard let rawPath else { return nil }
        var trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard trimmed != "/" && trimmed != "~" else { return nil }
        let lastComponent = trimmed.split(separator: "/").last.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let lastComponent, !lastComponent.isEmpty, lastComponent != "~", lastComponent != "/" else {
            return nil
        }
        return lastComponent
    }

    private static func resolvedWorkspaceSubtitle(for sortedItems: [AgentInboxItem], title: String) -> String? {
        var seenHostKeys: Set<String> = []
        var uniqueHosts: [String] = []
        for item in sortedItems {
            let trimmed = item.hostLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seenHostKeys.insert(key).inserted {
                uniqueHosts.append(trimmed)
            }
        }
        if uniqueHosts.count > 1 {
            return uniqueHosts.joined(separator: ", ")
        }
        if let singleHost = uniqueHosts.first, singleHost.lowercased() != title.lowercased() {
            return singleHost
        }
        if let representativePath = sortedItems.compactMap({ $0.currentPath?.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty && $0.lowercased() != title.lowercased() }) {
            return representativePath
        }
        return nil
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
            guard let ctx = live.aiAgentContext else { continue }
            let key = deduplicationKey(hostID: live.hostID, sessionName: ctx.sessionName)
            liveKeys.insert(key)
            if case .waitingForApproval = live.agentActivityState {
                blockedKeys.insert(key)
            }
        }

        for cached in cachedSessions {
            guard cached.isAISession else { continue }
            let key = deduplicationKey(hostID: cached.hostID, sessionName: cached.sessionName)
            guard !liveKeys.contains(key) else { continue }
            if cached.lastInboxStatus == .blocked {
                blockedKeys.insert(key)
            }
        }

        return blockedKeys.count
    }
}

/// Actionable status transition detected between consecutive Agent Inbox snapshots.
enum AgentInboxTransitionKind: String, Sendable, Equatable {
    case becameBlocked
    case becameDone
}

/// Represents a single anti-spam notification candidate emitted by `AgentInboxTransitionDetector`.
struct AgentInboxTransition: Sendable, Equatable {
    let item: AgentInboxItem
    let kind: AgentInboxTransitionKind
}

/// Pure, anti-spam transition detector comparing consecutive inbox snapshots.
enum AgentInboxTransitionDetector {
    /// Stable cross-scan identity key for an inbox item.
    static func stableKey(for item: AgentInboxItem) -> String {
        "\(item.hostID.uuidString)|\(item.sessionName)"
    }

    /// Detects actionable transitions between `previous` and `current` snapshots.
    ///
    /// - Never emits transitions on the initial cold scan (`previous.isEmpty`).
    /// - Emits `.becameBlocked` when an existing session transitions from non-`.blocked` → `.blocked`,
    ///   or when a newly discovered session arrives already `.blocked` after a non-empty prior scan.
    /// - Emits `.becameDone` ONLY when an existing session transitions from `.working` or `.blocked` → `.done`.
    static func detectTransitions(
        previous: [AgentInboxItem],
        current: [AgentInboxItem]
    ) -> [AgentInboxTransition] {
        guard !previous.isEmpty else { return [] }

        var previousByKey: [String: AgentInboxItem] = [:]
        previousByKey.reserveCapacity(previous.count)
        for item in previous {
            let key = stableKey(for: item)
            if let existing = previousByKey[key] {
                if item.status.sortPriority < existing.status.sortPriority {
                    previousByKey[key] = item
                }
            } else {
                previousByKey[key] = item
            }
        }

        var seenCurrentKeys: Set<String> = []
        seenCurrentKeys.reserveCapacity(current.count)
        var transitions: [AgentInboxTransition] = []

        for item in current {
            let key = stableKey(for: item)
            guard seenCurrentKeys.insert(key).inserted else { continue }

            if let prev = previousByKey[key] {
                if prev.status != .blocked && item.status == .blocked {
                    transitions.append(AgentInboxTransition(item: item, kind: .becameBlocked))
                } else if (prev.status == .working || prev.status == .blocked) && item.status == .done {
                    transitions.append(AgentInboxTransition(item: item, kind: .becameDone))
                }
            } else if item.status == .blocked {
                transitions.append(AgentInboxTransition(item: item, kind: .becameBlocked))
            }
        }

        return transitions
    }
}
