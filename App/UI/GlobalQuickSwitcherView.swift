import Store
import SwiftUI
import TermUI
import UIKit

extension Notification.Name {
    /// Posted by buttons, menus, or key commands anywhere in the app to summon the Global `⌘K` Quick Switcher.
    static let termPresentGlobalQuickSwitcher = Notification.Name("TermAppPresentGlobalQuickSwitcher")
}

/// Top-level app destinations navigable from the Global `⌘K` Quick Switcher.
enum GlobalQuickSwitcherSection: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case hosts
    case agents
    case cloud
    case keys
    case settings

    var id: String { rawValue }

    var tabNumber: Int {
        switch self {
        case .hosts: 1
        case .agents: 2
        case .cloud: 3
        case .keys: 4
        case .settings: 5
        }
    }

    var tabTitle: String {
        switch self {
        case .hosts: "Hosts"
        case .agents: "Agents"
        case .cloud: "Cloud"
        case .keys: "Keys"
        case .settings: "Settings"
        }
    }

    var title: String {
        "Go to \(tabTitle)"
    }

    var subtitle: String {
        switch self {
        case .hosts: "SSH servers, Quick Connect & VNC desktops"
        case .agents: "Live & tmux AI coding agents inbox"
        case .cloud: "DigitalOcean droplets & Cloudflare DNS"
        case .keys: "Ed25519, RSA & Secure Enclave SSH keys"
        case .settings: "Themes, fonts, App Lock & iCloud sync"
        }
    }

    var symbolName: String {
        switch self {
        case .hosts: "server.rack"
        case .agents: "sparkles"
        case .cloud: "cloud.fill"
        case .keys: "key.fill"
        case .settings: "gearshape.fill"
        }
    }

    var shortcutHint: String {
        "⌘\(tabNumber)"
    }
}

/// Lightweight Sendable snapshot of an open `LiveSession` terminal tab.
struct GlobalQuickSwitcherSessionEntry: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    let hostID: UUID
    let title: String
    let subtitle: String
    let connectionStatus: LiveSession.ConnectionStatus
    let isVisible: Bool
    let focusRank: UInt64

    init(
        id: UUID,
        hostID: UUID,
        title: String,
        subtitle: String,
        connectionStatus: LiveSession.ConnectionStatus = .connected,
        isVisible: Bool = false,
        focusRank: UInt64 = 0
    ) {
        self.id = id
        self.hostID = hostID
        self.title = title
        self.subtitle = subtitle
        self.connectionStatus = connectionStatus
        self.isVisible = isVisible
        self.focusRank = focusRank
    }
}

/// Lightweight Sendable snapshot of a live or `AISessionCacheStore` cached/resumable AI agent session.
struct GlobalQuickSwitcherAgentEntry: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let hostID: UUID
    let hostLabel: String
    let sessionName: String
    let agentSlug: String
    let agentName: String
    let agentSymbol: String
    let projectSlug: String
    let currentPath: String?
    let status: AgentInboxStatus
    let blockedPrompt: String?
    let previewSnippet: String?
    let liveSessionID: UUID?
    let wasOpenInApp: Bool
    let lastActivityAt: Date?

    init(
        id: String? = nil,
        hostID: UUID,
        hostLabel: String,
        sessionName: String,
        agentSlug: String,
        agentName: String,
        agentSymbol: String = "sparkles",
        projectSlug: String = "",
        currentPath: String? = nil,
        status: AgentInboxStatus = .idle,
        blockedPrompt: String? = nil,
        previewSnippet: String? = nil,
        liveSessionID: UUID? = nil,
        wasOpenInApp: Bool = false,
        lastActivityAt: Date? = nil
    ) {
        self.id = id ?? AgentInboxReducer.deduplicationKey(hostID: hostID, sessionName: sessionName)
        self.hostID = hostID
        self.hostLabel = hostLabel
        self.sessionName = sessionName
        self.agentSlug = agentSlug
        self.agentName = agentName
        self.agentSymbol = agentSymbol
        self.projectSlug = projectSlug
        self.currentPath = currentPath
        self.status = status
        self.blockedPrompt = blockedPrompt
        self.previewSnippet = previewSnippet
        self.liveSessionID = liveSessionID
        self.wasOpenInApp = wasOpenInApp
        self.lastActivityAt = lastActivityAt
    }

    var isLive: Bool {
        liveSessionID != nil
    }

    var isResumableCached: Bool {
        liveSessionID == nil
    }

    var displayTitle: String {
        let suffix = projectSlug.isEmpty ? sessionName : projectSlug
        if suffix.isEmpty || suffix.lowercased() == agentName.lowercased() {
            return agentName
        }
        return "\(agentName) · \(suffix)"
    }

    /// Canonical deep-link route: focuses an active in-app tab or attaches/launches the remote `tmux` session.
    var deepLink: TermAppDeepLink {
        if let liveSessionID {
            return .focusSession(sessionID: liveSessionID)
        }
        let cleanedSlug = agentSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        return .launchAgent(
            hostID: hostID,
            agentSlug: cleanedSlug.isEmpty ? nil : cleanedSlug,
            sessionName: sessionName
        )
    }
}

/// Lightweight Sendable snapshot of a saved SwiftData `Host`.
struct GlobalQuickSwitcherHostEntry: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    let label: String
    let hostname: String
    let port: Int
    let username: String
    let tags: [String]
    let isPinned: Bool
    let openSessionID: UUID?
    let connectionStatus: LiveSession.ConnectionStatus?

    init(
        id: UUID,
        label: String,
        hostname: String,
        port: Int = 22,
        username: String = "",
        tags: [String] = [],
        isPinned: Bool = false,
        openSessionID: UUID? = nil,
        connectionStatus: LiveSession.ConnectionStatus? = nil
    ) {
        self.id = id
        self.label = label
        self.hostname = hostname
        self.port = port
        self.username = username
        self.tags = tags
        self.isPinned = isPinned
        self.openSessionID = openSessionID
        self.connectionStatus = connectionStatus
    }

    var displayTitle: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? hostname : trimmed
    }

    var endpointSummary: String {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostPort = port == 22 ? cleanHost : "\(cleanHost):\(port)"
        return cleanUser.isEmpty ? hostPort : "\(cleanUser)@\(hostPort)"
    }
}

/// Lightweight Sendable snapshot of a saved standalone VNC desktop connection.
struct GlobalQuickSwitcherVNCEntry: Identifiable, Equatable, Hashable, Sendable {
    let connection: VNCSavedConnection
    let tunnelHostLabel: String?

    init(connection: VNCSavedConnection, tunnelHostLabel: String? = nil) {
        self.connection = connection
        self.tunnelHostLabel = tunnelHostLabel
    }

    var id: UUID { connection.id }

    var displayTitle: String { connection.displayTitle }

    var routeSummary: String {
        if connection.sshTunnelHostID != nil {
            if let tunnelHostLabel, !tunnelHostLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "via \(tunnelHostLabel)"
            }
            return "SSH Tunnel"
        }
        return "Direct"
    }

    var subtitle: String {
        let viewOnlySuffix = connection.viewOnly ? " · View-Only" : ""
        return "\(connection.endpointSummary) · \(routeSummary)\(viewOnlySuffix)"
    }
}

/// Unified selectable item across every section of the Global `⌘K` Quick Switcher.
enum GlobalQuickSwitcherItem: Identifiable, Equatable, Sendable {
    case quickConnect(QuickConnectTarget)
    case openSession(GlobalQuickSwitcherSessionEntry)
    case agentSession(GlobalQuickSwitcherAgentEntry)
    case savedHost(GlobalQuickSwitcherHostEntry)
    case savedVNC(GlobalQuickSwitcherVNCEntry)
    case snippet(CommandSnippet)
    case section(GlobalQuickSwitcherSection)

    var id: String {
        switch self {
        case .quickConnect(let target):
            "quick-connect:\(target.display.lowercased())"
        case .openSession(let session):
            "session:\(session.id.uuidString)"
        case .agentSession(let agent):
            "agent:\(agent.id)"
        case .savedHost(let host):
            "host:\(host.id.uuidString)"
        case .savedVNC(let vnc):
            "vnc:\(vnc.id.uuidString)"
        case .snippet(let snippet):
            "snippet:\(snippet.id.uuidString)"
        case .section(let section):
            "section:\(section.rawValue)"
        }
    }
}

/// Ordered group headers displayed inside the Global `⌘K` Quick Switcher.
enum GlobalQuickSwitcherCategory: Int, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case quickConnect = 0
    case openSessions = 1
    case agentSessions = 2
    case savedHosts = 3
    case savedVNCs = 4
    case snippets = 5
    case sections = 6

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .quickConnect: "QUICK CONNECT"
        case .openSessions: "OPEN SESSIONS"
        case .agentSessions: "AI AGENTS"
        case .savedHosts: "SSH HOSTS"
        case .savedVNCs: "VNC DESKTOPS"
        case .snippets: "COMMAND SNIPPETS"
        case .sections: "APP SECTIONS"
        }
    }
}

/// Rendered category group in `GlobalQuickSwitcherResults`.
struct GlobalQuickSwitcherGroup: Identifiable, Equatable, Sendable {
    let category: GlobalQuickSwitcherCategory
    let items: [GlobalQuickSwitcherItem]

    var id: GlobalQuickSwitcherCategory { category }
}

/// Pure input snapshot consumed by `GlobalQuickSwitcherEngine`.
struct GlobalQuickSwitcherInputs: Equatable, Sendable {
    let openSessions: [GlobalQuickSwitcherSessionEntry]
    let agentSessions: [GlobalQuickSwitcherAgentEntry]
    let savedHosts: [GlobalQuickSwitcherHostEntry]
    let savedVNCs: [GlobalQuickSwitcherVNCEntry]
    let snippets: [CommandSnippet]
    let sections: [GlobalQuickSwitcherSection]
    let allSessionsForSnippets: [GlobalQuickSwitcherSessionEntry]

    init(
        openSessions: [GlobalQuickSwitcherSessionEntry] = [],
        agentSessions: [GlobalQuickSwitcherAgentEntry] = [],
        savedHosts: [GlobalQuickSwitcherHostEntry] = [],
        savedVNCs: [GlobalQuickSwitcherVNCEntry] = [],
        snippets: [CommandSnippet] = [],
        sections: [GlobalQuickSwitcherSection] = GlobalQuickSwitcherSection.allCases,
        allSessionsForSnippets: [GlobalQuickSwitcherSessionEntry]? = nil
    ) {
        self.openSessions = openSessions
        self.agentSessions = agentSessions
        self.savedHosts = savedHosts
        self.savedVNCs = savedVNCs
        self.snippets = snippets
        self.sections = sections
        self.allSessionsForSnippets = allSessionsForSnippets ?? openSessions
    }
}

/// Ranked, grouped output produced by `GlobalQuickSwitcherEngine.reduce`.
struct GlobalQuickSwitcherResults: Equatable, Sendable {
    let query: String
    let quickConnect: QuickConnectTarget?
    let openSessions: [GlobalQuickSwitcherSessionEntry]
    let agentSessions: [GlobalQuickSwitcherAgentEntry]
    let savedHosts: [GlobalQuickSwitcherHostEntry]
    let savedVNCs: [GlobalQuickSwitcherVNCEntry]
    let snippets: [CommandSnippet]
    let sections: [GlobalQuickSwitcherSection]
    let groups: [GlobalQuickSwitcherGroup]
    let flattenedItems: [GlobalQuickSwitcherItem]

    var isEmpty: Bool {
        flattenedItems.isEmpty
    }

    var totalCount: Int {
        flattenedItems.count
    }
}

/// Deterministic action decided for a selected `CommandSnippet`.
enum GlobalQuickSwitcherSnippetDisposition: Equatable, Sendable {
    case runInSession(sessionID: UUID, sessionTitle: String, payloadBytes: [UInt8])
    case copyToClipboard(command: String)
}

/// Smoked Carbon surface and border tokens for `GlobalQuickSwitcherView` (`#0C0E11` / `#13161B` / `#242933` in dark mode).
struct GlobalQuickSwitcherStyle: Sendable {
    let isDark: Bool
    let canvasBackground: Color
    let cardSurface: Color
    let highlightedRowSurface: Color
    let recessedSurface: Color
    let hairlineBorder: Color
    let primaryInk: Color
    let secondaryInk: Color
    let accentPhosphor: Color
    let mintSignal: Color
    let blueSignal: Color

    init(theme: TerminalTheme = .appleProDark) {
        let palette = ProDesign.Palette(theme: theme)
        let p3 = P3PhosphorPalette(isDark: palette.isDark)
        self.isDark = palette.isDark
        self.canvasBackground = palette.surfaceCanvas
        self.cardSurface = palette.isDark
            ? palette.cardFill
            : Color(uiColor: .secondarySystemGroupedBackground)
        self.highlightedRowSurface = palette.isDark
            ? Color(red: 0x1C / 255.0, green: 0x21 / 255.0, blue: 0x29 / 255.0)
            : p3.p3Phosphor.opacity(0.12)
        self.recessedSurface = p3.recessedWell
        self.hairlineBorder = palette.isDark
            ? palette.borderSubtle
            : Color(uiColor: .separator)
        self.primaryInk = p3.warmIvory
        self.secondaryInk = p3.mutedSlate
        self.accentPhosphor = p3.p3Phosphor
        self.mintSignal = p3.p31Mint
        self.blueSignal = p3.schematicBlue
    }
}

/// Pure, unit-testable search, ranking, keyboard-stepping, and snippet-routing reducer for the Global `⌘K` Quick Switcher.
enum GlobalQuickSwitcherEngine {
    private struct ScoredEntry<Value> {
        let value: Value
        let score: Int
    }

    private struct RankedGroupCandidate {
        let group: GlobalQuickSwitcherGroup
        let topScore: Int
    }

    // MARK: - Live Snapshot Builder

    @MainActor
    static func makeInputs(
        liveSessions: [LiveSession],
        cachedAISessions: [CachedAISession],
        hosts: [Host],
        pinnedHostIDs: Set<UUID>,
        vncConnections: [VNCSavedConnection],
        snippets: [CommandSnippet],
        sections: [GlobalQuickSwitcherSection] = GlobalQuickSwitcherSection.allCases
    ) -> GlobalQuickSwitcherInputs {
        let hostsByID = Dictionary(hosts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var plainSessionEntries: [GlobalQuickSwitcherSessionEntry] = []
        var allLiveSessionEntries: [GlobalQuickSwitcherSessionEntry] = []
        var liveAgentEntries: [GlobalQuickSwitcherAgentEntry] = []
        var liveAgentKeys: Set<String> = []

        for live in liveSessions {
            let subtitle = sessionSubtitle(for: live, hostsByID: hostsByID)
            let focusRank = max(live.terminalFocusSequence, live.directInputSequence)
            let sessionEntry = GlobalQuickSwitcherSessionEntry(
                id: live.id,
                hostID: live.hostID,
                title: live.title,
                subtitle: subtitle,
                connectionStatus: live.connectionStatus,
                isVisible: live.isTerminalVisible,
                focusRank: focusRank
            )
            allLiveSessionEntries.append(sessionEntry)

            if let ctx = live.aiAgentContext {
                let key = AgentInboxReducer.deduplicationKey(hostID: live.hostID, sessionName: ctx.sessionName)
                liveAgentKeys.insert(key)
                let hostLabel = resolvedHostLabel(for: live, hostsByID: hostsByID)
                let status = AgentInboxReducer.inboxStatus(for: live.agentActivityState)
                let blockedPrompt: String? = {
                    if case .waitingForApproval(let prompt) = live.agentActivityState {
                        return prompt
                    }
                    return nil
                }()
                liveAgentEntries.append(
                    GlobalQuickSwitcherAgentEntry(
                        id: key,
                        hostID: live.hostID,
                        hostLabel: hostLabel,
                        sessionName: ctx.sessionName,
                        agentSlug: ctx.agent.slug,
                        agentName: ctx.agent.name,
                        agentSymbol: AgentVisuals.agentSymbol(for: ctx.agent),
                        projectSlug: TMuxSessionHelper.projectSlug(from: ctx.workingDirectory),
                        currentPath: ctx.workingDirectory,
                        status: status,
                        blockedPrompt: blockedPrompt,
                        previewSnippet: blockedPrompt,
                        liveSessionID: live.id,
                        wasOpenInApp: true,
                        lastActivityAt: Date()
                    )
                )
            } else {
                plainSessionEntries.append(sessionEntry)
            }
        }

        var mergedAgents = liveAgentEntries
        for cached in cachedAISessions where cached.isAISession {
            let key = AgentInboxReducer.deduplicationKey(hostID: cached.hostID, sessionName: cached.sessionName)
            guard !liveAgentKeys.contains(key) else { continue }
            let descriptor = AgentVisuals.agentDescriptor(forSlug: cached.agentSlug)
            let rawStatus = cached.lastInboxStatus ?? .idle
            let effectiveStatus = AgentInboxReducer.effectiveStatus(
                rawStatus: rawStatus,
                acknowledgedAt: cached.acknowledgedAt,
                previewSnippet: cached.previewSnippet,
                lastPreviewHash: cached.lastPreviewHash
            )
            let resolvedHostName: String = {
                if let savedHost = hostsByID[cached.hostID] {
                    let trimmed = savedHost.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                    if !savedHost.hostname.isEmpty { return savedHost.hostname }
                }
                return cached.hostLabel
            }()
            mergedAgents.append(
                GlobalQuickSwitcherAgentEntry(
                    id: key,
                    hostID: cached.hostID,
                    hostLabel: resolvedHostName,
                    sessionName: cached.sessionName,
                    agentSlug: cached.agentSlug,
                    agentName: descriptor.name,
                    agentSymbol: AgentVisuals.agentSymbol(for: descriptor),
                    projectSlug: cached.projectSlug,
                    currentPath: cached.currentPath,
                    status: effectiveStatus,
                    blockedPrompt: effectiveStatus == .blocked ? cached.previewSnippet : nil,
                    previewSnippet: cached.previewSnippet,
                    liveSessionID: nil,
                    wasOpenInApp: cached.wasOpenInApp,
                    lastActivityAt: cached.lastSeenAt
                )
            )
        }

        let sessionsByHost = Dictionary(grouping: liveSessions, by: \.hostID)
        let hostEntries: [GlobalQuickSwitcherHostEntry] = hosts.map { host in
            let hostSessions = sessionsByHost[host.id] ?? []
            let preferredSession = hostSessions.first(where: { $0.connectionStatus == .connected }) ?? hostSessions.first
            let cleanTags = host.tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return GlobalQuickSwitcherHostEntry(
                id: host.id,
                label: host.label,
                hostname: host.hostname,
                port: host.port,
                username: host.username,
                tags: cleanTags,
                isPinned: pinnedHostIDs.contains(host.id),
                openSessionID: preferredSession?.id,
                connectionStatus: preferredSession?.connectionStatus
            )
        }

        let vncEntries: [GlobalQuickSwitcherVNCEntry] = vncConnections.map { vnc in
            let tunnelLabel: String? = vnc.sshTunnelHostID.flatMap { id in
                guard let tunnelHost = hostsByID[id] else { return nil }
                let trimmed = tunnelHost.label.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? tunnelHost.hostname : trimmed
            }
            return GlobalQuickSwitcherVNCEntry(connection: vnc, tunnelHostLabel: tunnelLabel)
        }

        return GlobalQuickSwitcherInputs(
            openSessions: plainSessionEntries,
            agentSessions: mergedAgents,
            savedHosts: hostEntries,
            savedVNCs: vncEntries,
            snippets: snippets,
            sections: sections,
            allSessionsForSnippets: allLiveSessionEntries
        )
    }

    @MainActor
    private static func sessionSubtitle(for live: LiveSession, hostsByID: [UUID: Host]) -> String {
        if let workingDir = live.aiAgentContext?.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines),
           !workingDir.isEmpty {
            return "\(workingDir) · \(live.isTmuxBacked ? "tmux" : "ssh")"
        }
        if let host = hostsByID[live.hostID] ?? live.ephemeralHost {
            let hostName = host.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
            let userName = host.username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !userName.isEmpty && !hostName.isEmpty {
                return "\(userName)@\(hostName) · ssh"
            }
            if !hostName.isEmpty {
                return "\(hostName) · ssh"
            }
        }
        return "ssh"
    }

    @MainActor
    private static func resolvedHostLabel(for live: LiveSession, hostsByID: [UUID: Host]) -> String {
        if let host = hostsByID[live.hostID] ?? live.ephemeralHost {
            let trimmed = host.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            if !host.hostname.isEmpty { return host.hostname }
        }
        return live.title
    }

    // MARK: - Search & Ranking Reducer

    static func reduce(
        query: String,
        inputs: GlobalQuickSwitcherInputs
    ) -> GlobalQuickSwitcherResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let quickConnect = QuickConnectTarget.parse(trimmed)

        let sortedBaseSessions = inputs.openSessions.sorted(by: compareOpenSessions)
        let sortedBaseAgents = inputs.agentSessions.sorted(by: compareAgentEntries)
        let sortedBaseHosts = inputs.savedHosts.sorted(by: compareHostEntries)
        let sortedBaseVNCs = inputs.savedVNCs.sorted {
            let cmp = $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return $0.id.uuidString < $1.id.uuidString
        }

        if trimmed.isEmpty {
            var groups: [GlobalQuickSwitcherGroup] = []
            if !sortedBaseSessions.isEmpty {
                groups.append(
                    GlobalQuickSwitcherGroup(
                        category: .openSessions,
                        items: sortedBaseSessions.map(GlobalQuickSwitcherItem.openSession)
                    )
                )
            }
            if !sortedBaseAgents.isEmpty {
                groups.append(
                    GlobalQuickSwitcherGroup(
                        category: .agentSessions,
                        items: sortedBaseAgents.map(GlobalQuickSwitcherItem.agentSession)
                    )
                )
            }
            if !sortedBaseHosts.isEmpty {
                groups.append(
                    GlobalQuickSwitcherGroup(
                        category: .savedHosts,
                        items: sortedBaseHosts.map(GlobalQuickSwitcherItem.savedHost)
                    )
                )
            }
            if !sortedBaseVNCs.isEmpty {
                groups.append(
                    GlobalQuickSwitcherGroup(
                        category: .savedVNCs,
                        items: sortedBaseVNCs.map(GlobalQuickSwitcherItem.savedVNC)
                    )
                )
            }
            if !inputs.snippets.isEmpty {
                groups.append(
                    GlobalQuickSwitcherGroup(
                        category: .snippets,
                        items: inputs.snippets.map(GlobalQuickSwitcherItem.snippet)
                    )
                )
            }
            if !inputs.sections.isEmpty {
                groups.append(
                    GlobalQuickSwitcherGroup(
                        category: .sections,
                        items: inputs.sections.map(GlobalQuickSwitcherItem.section)
                    )
                )
            }

            return GlobalQuickSwitcherResults(
                query: trimmed,
                quickConnect: nil,
                openSessions: sortedBaseSessions,
                agentSessions: sortedBaseAgents,
                savedHosts: sortedBaseHosts,
                savedVNCs: sortedBaseVNCs,
                snippets: inputs.snippets,
                sections: inputs.sections,
                groups: groups,
                flattenedItems: groups.flatMap(\.items)
            )
        }

        let scoredSessions: [ScoredEntry<GlobalQuickSwitcherSessionEntry>] = sortedBaseSessions.compactMap { entry in
            guard let base = fuzzyScore(
                query: trimmed,
                fields: [
                    (entry.title, 1.0),
                    (entry.subtitle, 0.85),
                    (statusKeywords(for: entry.connectionStatus), 0.65),
                ]
            ) else {
                return nil
            }
            let bonus = (entry.isVisible ? 30 : 0) + (entry.connectionStatus == .connected ? 15 : 0)
            return ScoredEntry(value: entry, score: base + bonus)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return compareOpenSessions(lhs.value, rhs.value)
        }

        let scoredAgents: [ScoredEntry<GlobalQuickSwitcherAgentEntry>] = sortedBaseAgents.compactMap { entry in
            guard let base = fuzzyScore(
                query: trimmed,
                fields: [
                    (entry.displayTitle, 1.0),
                    (entry.agentName, 0.96),
                    (entry.projectSlug, 0.94),
                    (entry.hostLabel, 0.90),
                    (entry.sessionName, 0.85),
                    (entry.agentSlug, 0.85),
                    (entry.currentPath ?? "", 0.72),
                    (agentStatusKeywords(for: entry), 0.80),
                    (entry.blockedPrompt ?? entry.previewSnippet ?? "", 0.65),
                ]
            ) else {
                return nil
            }
            let statusBonus: Int = switch entry.status {
            case .blocked: 48
            case .working: 32
            case .done: 16
            case .idle: 0
            }
            let liveBonus = entry.isLive ? 14 : (entry.wasOpenInApp ? 6 : 0)
            return ScoredEntry(value: entry, score: base + statusBonus + liveBonus)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return compareAgentEntries(lhs.value, rhs.value)
        }

        let scoredHosts: [ScoredEntry<GlobalQuickSwitcherHostEntry>] = sortedBaseHosts.compactMap { entry in
            var fields: [(String, Double)] = [
                (entry.displayTitle, 1.0),
                (entry.endpointSummary, 0.95),
                (entry.hostname, 0.92),
                (entry.username, 0.84),
            ]
            for tag in entry.tags {
                fields.append((tag, 0.86))
            }
            guard let base = fuzzyScore(query: trimmed, fields: fields) else {
                return nil
            }
            let bonus = (entry.openSessionID != nil ? 24 : 0) + (entry.isPinned ? 12 : 0)
            return ScoredEntry(value: entry, score: base + bonus)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return compareHostEntries(lhs.value, rhs.value)
        }

        let scoredVNCs: [ScoredEntry<GlobalQuickSwitcherVNCEntry>] = sortedBaseVNCs.compactMap { entry in
            guard let base = fuzzyScore(
                query: trimmed,
                fields: [
                    (entry.displayTitle, 1.0),
                    (entry.connection.hostname, 0.92),
                    (entry.connection.endpointSummary, 0.90),
                    (entry.tunnelHostLabel ?? "", 0.84),
                    ("vnc desktop screen", 0.72),
                ]
            ) else {
                return nil
            }
            return ScoredEntry(value: entry, score: base)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.value.displayTitle.localizedCaseInsensitiveCompare(rhs.value.displayTitle) == .orderedAscending
        }

        let scoredSnippets: [ScoredEntry<CommandSnippet>] = inputs.snippets.compactMap { snippet in
            guard let base = fuzzyScore(
                query: trimmed,
                fields: [
                    (snippet.name, 1.0),
                    (snippet.command, 0.94),
                    ("snippet command", 0.65),
                ]
            ) else {
                return nil
            }
            return ScoredEntry(value: snippet, score: base)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.value.name.localizedCaseInsensitiveCompare(rhs.value.name) == .orderedAscending
        }

        let scoredSections: [ScoredEntry<GlobalQuickSwitcherSection>] = inputs.sections.compactMap { section in
            guard let base = fuzzyScore(
                query: trimmed,
                fields: [
                    (section.tabTitle, 1.0),
                    (section.title, 0.98),
                    (section.subtitle, 0.78),
                ]
            ) else {
                return nil
            }
            return ScoredEntry(value: section, score: base)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.value.tabNumber < rhs.value.tabNumber
        }

        var dynamicCandidates: [RankedGroupCandidate] = []
        if let first = scoredSessions.first {
            dynamicCandidates.append(
                RankedGroupCandidate(
                    group: GlobalQuickSwitcherGroup(
                        category: .openSessions,
                        items: scoredSessions.map { .openSession($0.value) }
                    ),
                    topScore: first.score
                )
            )
        }
        if let first = scoredAgents.first {
            dynamicCandidates.append(
                RankedGroupCandidate(
                    group: GlobalQuickSwitcherGroup(
                        category: .agentSessions,
                        items: scoredAgents.map { .agentSession($0.value) }
                    ),
                    topScore: first.score
                )
            )
        }
        if let first = scoredHosts.first {
            dynamicCandidates.append(
                RankedGroupCandidate(
                    group: GlobalQuickSwitcherGroup(
                        category: .savedHosts,
                        items: scoredHosts.map { .savedHost($0.value) }
                    ),
                    topScore: first.score
                )
            )
        }
        if let first = scoredVNCs.first {
            dynamicCandidates.append(
                RankedGroupCandidate(
                    group: GlobalQuickSwitcherGroup(
                        category: .savedVNCs,
                        items: scoredVNCs.map { .savedVNC($0.value) }
                    ),
                    topScore: first.score
                )
            )
        }
        if let first = scoredSnippets.first {
            dynamicCandidates.append(
                RankedGroupCandidate(
                    group: GlobalQuickSwitcherGroup(
                        category: .snippets,
                        items: scoredSnippets.map { .snippet($0.value) }
                    ),
                    topScore: first.score
                )
            )
        }
        if let first = scoredSections.first {
            dynamicCandidates.append(
                RankedGroupCandidate(
                    group: GlobalQuickSwitcherGroup(
                        category: .sections,
                        items: scoredSections.map { .section($0.value) }
                    ),
                    topScore: first.score
                )
            )
        }

        dynamicCandidates.sort { lhs, rhs in
            if lhs.topScore != rhs.topScore {
                return lhs.topScore > rhs.topScore
            }
            return lhs.group.category.rawValue < rhs.group.category.rawValue
        }

        var groups: [GlobalQuickSwitcherGroup] = []
        if let quickConnect {
            groups.append(
                GlobalQuickSwitcherGroup(
                    category: .quickConnect,
                    items: [.quickConnect(quickConnect)]
                )
            )
        }
        groups.append(contentsOf: dynamicCandidates.map(\.group))

        return GlobalQuickSwitcherResults(
            query: trimmed,
            quickConnect: quickConnect,
            openSessions: scoredSessions.map(\.value),
            agentSessions: scoredAgents.map(\.value),
            savedHosts: scoredHosts.map(\.value),
            savedVNCs: scoredVNCs.map(\.value),
            snippets: scoredSnippets.map(\.value),
            sections: scoredSections.map(\.value),
            groups: groups,
            flattenedItems: groups.flatMap(\.items)
        )
    }

    // MARK: - Fuzzy & Substring Scoring

    /// Scores a query (single or multi-token) against weighted candidate fields, returning `nil` if any token fails to match.
    static func fuzzyScore(
        query: String,
        fields: [(text: String, weight: Double)]
    ) -> Int? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return 0 }

        let nonEmptyFields = fields
            .map { (text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), weight: $0.weight) }
            .filter { !$0.text.isEmpty }
        guard !nonEmptyFields.isEmpty else { return nil }

        // Direct full-query evaluation against individual fields first (rewards exact/prefix phrase matches like "git status").
        var bestFullPhraseScore: Int?
        for field in nonEmptyFields {
            if let phraseScore = singleTokenScore(token: trimmed, in: field.text.lowercased()) {
                let weighted = Int((Double(phraseScore) * field.weight).rounded())
                if weighted > (bestFullPhraseScore ?? Int.min) {
                    bestFullPhraseScore = weighted
                }
            }
        }

        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count > 1 else {
            return bestFullPhraseScore
        }

        var tokenScoreSum = 0
        for token in tokens {
            var bestTokenScore: Int?
            for field in nonEmptyFields {
                if let rawScore = singleTokenScore(token: token, in: field.text.lowercased()) {
                    let weighted = Int((Double(rawScore) * field.weight).rounded())
                    if weighted > (bestTokenScore ?? Int.min) {
                        bestTokenScore = weighted
                    }
                }
            }
            guard let matchedScore = bestTokenScore else {
                return bestFullPhraseScore
            }
            tokenScoreSum += matchedScore
        }

        let averagedMultiTokenScore = tokenScoreSum / tokens.count
        if let bestFullPhraseScore {
            return max(bestFullPhraseScore, averagedMultiTokenScore)
        }
        return averagedMultiTokenScore
    }

    private static func singleTokenScore(token: String, in target: String) -> Int? {
        guard !token.isEmpty, !target.isEmpty else { return nil }

        if target == token {
            return 1_000
        }

        if target.hasPrefix(token) {
            let lengthPenalty = min(max(0, target.count - token.count), 40)
            return 900 - lengthPenalty
        }

        let targetChars = Array(target)
        let tokenChars = Array(token)
        guard tokenChars.count <= targetChars.count else { return nil }

        if let range = target.range(of: token) {
            let offset = target.distance(from: target.startIndex, to: range.lowerBound)
            let isBoundary = offset == 0 || isWordBoundaryCharacter(targetChars[offset - 1])
            if isBoundary {
                return 800 - min(offset, 40)
            }
            return 660 - min(offset, 50)
        }

        // Subsequence fuzzy match (e.g. "gth" -> "Go to Hosts", "dps" -> "Docker PS", "pb" -> "Prod Bastion").
        guard tokenChars.count >= 2 else { return nil }

        var tokenIndex = 0
        var matchedIndices: [Int] = []
        matchedIndices.reserveCapacity(tokenChars.count)

        // Prefer matching word-boundary positions first when possible, falling back to greedy left-to-right scan.
        var searchStart = 0
        while tokenIndex < tokenChars.count && searchStart < targetChars.count {
            let wanted = tokenChars[tokenIndex]
            var chosenIndex: Int?
            var firstFallbackIndex: Int?

            for idx in searchStart..<targetChars.count where targetChars[idx] == wanted {
                if firstFallbackIndex == nil {
                    firstFallbackIndex = idx
                }
                let isBoundary = idx == 0 || isWordBoundaryCharacter(targetChars[idx - 1])
                let isConsecutive = matchedIndices.last.map { $0 + 1 == idx } ?? false
                if isBoundary || isConsecutive {
                    chosenIndex = idx
                    break
                }
            }

            guard let resolved = chosenIndex ?? firstFallbackIndex else {
                return nil
            }
            matchedIndices.append(resolved)
            tokenIndex += 1
            searchStart = resolved + 1
        }

        guard matchedIndices.count == tokenChars.count,
              let firstIdx = matchedIndices.first,
              let lastIdx = matchedIndices.last else {
            return nil
        }

        var boundaryHits = 0
        var consecutiveHits = 0
        for (i, matchIdx) in matchedIndices.enumerated() {
            if matchIdx == 0 || isWordBoundaryCharacter(targetChars[matchIdx - 1]) {
                boundaryHits += 1
            }
            if i > 0 && matchedIndices[i - 1] + 1 == matchIdx {
                consecutiveHits += 1
            }
        }

        let span = lastIdx - firstIdx + 1
        let gaps = span - tokenChars.count
        let allWordInitials = boundaryHits == tokenChars.count
        let structuredHits = boundaryHits + consecutiveHits
        let minStructuredHits = (tokenChars.count + 1) / 2

        guard allWordInitials || (span <= tokenChars.count * 3 && structuredHits >= minStructuredHits) else {
            return nil
        }

        let rawFuzzy = 380 + (boundaryHits * 28) + (consecutiveHits * 22) - min(gaps * 6, 120) - min(firstIdx * 2, 30)
        return max(200, min(rawFuzzy, 620))
    }

    private static func isWordBoundaryCharacter(_ char: Character) -> Bool {
        char.isWhitespace || char == "-" || char == "_" || char == "." || char == "/" || char == "@" || char == ":" || char == "·"
    }

    private static func statusKeywords(for status: LiveSession.ConnectionStatus) -> String {
        switch status {
        case .connected: "connected live active terminal"
        case .reconnecting: "reconnecting terminal"
        case .disconnected: "disconnected offline terminal"
        }
    }

    private static func agentStatusKeywords(for entry: GlobalQuickSwitcherAgentEntry) -> String {
        let stateWords: String = switch entry.status {
        case .blocked: "waiting blocked input approval attention"
        case .working: "working running active thinking"
        case .done: "done completed finished"
        case .idle: "idle ready"
        }
        let sourceWords = entry.isLive ? "live open" : "cached resumable tmux reattach"
        return "\(stateWords) \(sourceWords) agent"
    }

    // MARK: - Domain Comparator Tie-Breakers

    private static func compareOpenSessions(
        _ lhs: GlobalQuickSwitcherSessionEntry,
        _ rhs: GlobalQuickSwitcherSessionEntry
    ) -> Bool {
        if lhs.isVisible != rhs.isVisible {
            return lhs.isVisible && !rhs.isVisible
        }
        let lhsConnected = lhs.connectionStatus == .connected
        let rhsConnected = rhs.connectionStatus == .connected
        if lhsConnected != rhsConnected {
            return lhsConnected && !rhsConnected
        }
        if lhs.focusRank != rhs.focusRank {
            return lhs.focusRank > rhs.focusRank
        }
        let titleCmp = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if titleCmp != .orderedSame {
            return titleCmp == .orderedAscending
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private static func compareAgentEntries(
        _ lhs: GlobalQuickSwitcherAgentEntry,
        _ rhs: GlobalQuickSwitcherAgentEntry
    ) -> Bool {
        if lhs.status.sortPriority != rhs.status.sortPriority {
            return lhs.status.sortPriority < rhs.status.sortPriority
        }
        if lhs.isLive != rhs.isLive {
            return lhs.isLive && !rhs.isLive
        }
        if lhs.wasOpenInApp != rhs.wasOpenInApp {
            return lhs.wasOpenInApp && !rhs.wasOpenInApp
        }
        let lhsDate = lhs.lastActivityAt ?? .distantPast
        let rhsDate = rhs.lastActivityAt ?? .distantPast
        if lhsDate != rhsDate {
            return lhsDate > rhsDate
        }
        let hostCmp = lhs.hostLabel.localizedCaseInsensitiveCompare(rhs.hostLabel)
        if hostCmp != .orderedSame {
            return hostCmp == .orderedAscending
        }
        return lhs.sessionName.localizedCaseInsensitiveCompare(rhs.sessionName) == .orderedAscending
    }

    private static func compareHostEntries(
        _ lhs: GlobalQuickSwitcherHostEntry,
        _ rhs: GlobalQuickSwitcherHostEntry
    ) -> Bool {
        let lhsOpen = lhs.openSessionID != nil
        let rhsOpen = rhs.openSessionID != nil
        if lhsOpen != rhsOpen {
            return lhsOpen && !rhsOpen
        }
        if lhs.isPinned != rhs.isPinned {
            return lhs.isPinned && !rhs.isPinned
        }
        let titleCmp = lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle)
        if titleCmp != .orderedSame {
            return titleCmp == .orderedAscending
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    // MARK: - Keyboard Navigation & Snippet Target Resolution

    /// Advances the highlighted index by `delta` (`+1` for `↓`, `-1` for `↑`) with wrap-around.
    static func moveSelection(currentIndex: Int, delta: Int, itemCount: Int) -> Int {
        guard itemCount > 0 else { return 0 }
        let clamped = min(max(currentIndex, 0), itemCount - 1)
        let wrapped = (clamped + delta) % itemCount
        return wrapped < 0 ? wrapped + itemCount : wrapped
    }

    /// Resolves the active or most recently focused connected `LiveSession` to receive a `CommandSnippet`.
    static func resolveSnippetTargetSession(
        from sessions: [GlobalQuickSwitcherSessionEntry],
        lastFocusedSessionID: UUID? = nil
    ) -> GlobalQuickSwitcherSessionEntry? {
        let connected = sessions.filter { $0.connectionStatus == .connected }
        guard !connected.isEmpty else { return nil }

        let visible = connected.filter(\.isVisible)
        if !visible.isEmpty {
            if let lastFocusedSessionID,
               let visibleFocused = visible.first(where: { $0.id == lastFocusedSessionID }) {
                return visibleFocused
            }
            return visible.max { lhs, rhs in
                lhs.focusRank < rhs.focusRank
            }
        }

        if let lastFocusedSessionID,
           let matched = connected.first(where: { $0.id == lastFocusedSessionID }) {
            return matched
        }

        if let bestFocused = connected.filter({ $0.focusRank > 0 }).max(by: { $0.focusRank < $1.focusRank }) {
            return bestFocused
        }

        return connected.last
    }

    /// Determines whether selecting `snippet` runs it on a connected session or copies its command to the clipboard.
    static func snippetDisposition(
        for snippet: CommandSnippet,
        sessions: [GlobalQuickSwitcherSessionEntry],
        lastFocusedSessionID: UUID? = nil
    ) -> GlobalQuickSwitcherSnippetDisposition {
        if let target = resolveSnippetTargetSession(from: sessions, lastFocusedSessionID: lastFocusedSessionID) {
            return .runInSession(
                sessionID: target.id,
                sessionTitle: target.title,
                payloadBytes: snippet.payloadBytes
            )
        }
        return .copyToClipboard(command: snippet.command)
    }

    /// Action pill text displayed on every `CommandSnippet` row across all size classes.
    static func snippetActionBadgeTitle(targetSessionTitle: String?) -> String {
        guard let trimmed = targetSessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return "COPY"
        }
        return "RUN IN \(trimmed)"
    }
}

/// Spotlight-style Global `⌘K` Quick Switcher styled in Smoked Carbon (`#0C0E11` / `#13161B`, `#242933` border).
struct GlobalQuickSwitcherView: View {
    let inputs: GlobalQuickSwitcherInputs
    let lastFocusedSessionID: UUID?
    let theme: TerminalTheme
    var isProUnlocked: Bool = true
    var onDismiss: (() -> Void)? = nil
    let onSelect: (GlobalQuickSwitcherItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(HostIconOverrideStore.userDefaultsKey) private var hostIconOverridesData = Data()
    @ScaledMetric(relativeTo: .caption2) private var microFontSize: CGFloat = 9
    @ScaledMetric(relativeTo: .caption2) private var miniFontSize: CGFloat = 10
    @ScaledMetric(relativeTo: .caption) private var monoDetailFontSize: CGFloat = 11
    @ScaledMetric(relativeTo: .callout) private var searchIconSize: CGFloat = 16
    @ScaledMetric(relativeTo: .title2) private var emptyIconSize: CGFloat = 28
    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var hasExecuted = false
    @State private var hoveredItemID: String?
    @FocusState private var isSearchFocused: Bool

    static func showsProBadge(for item: GlobalQuickSwitcherItem, isProUnlocked: Bool) -> Bool {
        guard !isProUnlocked else { return false }
        switch item {
        case .agentSession, .savedVNC:
            return true
        case .quickConnect, .openSession, .savedHost, .snippet, .section:
            return false
        }
    }

    nonisolated static func hostAppearance(
        for host: GlobalQuickSwitcherHostEntry,
        theme: TerminalTheme,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = HostIconOverrideStore.sharedAppGroupDefaults()
    ) -> (kind: HostIconKind, symbol: String, tint: Color) {
        let resolved = HostIconStyle.appearance(
            hostID: host.id,
            tags: host.tags,
            label: host.label,
            hostname: host.hostname,
            theme: theme,
            primaryDefaults: primaryDefaults,
            sharedDefaults: sharedDefaults
        )
        return (resolved.kind, resolved.symbolName, resolved.tint)
    }

    private var style: GlobalQuickSwitcherStyle {
        GlobalQuickSwitcherStyle(theme: theme)
    }

    private var palette: ProDesign.Palette {
        ProDesign.Palette(theme: theme)
    }

    private var results: GlobalQuickSwitcherResults {
        GlobalQuickSwitcherEngine.reduce(query: query, inputs: inputs)
    }

    private var highlightedItem: GlobalQuickSwitcherItem? {
        let items = results.flattenedItems
        guard !items.isEmpty else { return nil }
        let clamped = min(max(selectedIndex, 0), items.count - 1)
        return items[clamped]
    }

    private var snippetTargetSession: GlobalQuickSwitcherSessionEntry? {
        GlobalQuickSwitcherEngine.resolveSnippetTargetSession(
            from: inputs.allSessionsForSnippets,
            lastFocusedSessionID: lastFocusedSessionID
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            searchHeader

            Rectangle()
                .fill(style.hairlineBorder)
                .frame(height: 1)

            if results.isEmpty {
                emptyResultsView
            } else {
                resultsScrollView
            }

            Rectangle()
                .fill(style.hairlineBorder)
                .frame(height: 1)

            footerHints
        }
        .background(style.cardSurface)
        .background {
            if onDismiss == nil {
                ZStack {
                    SessionShortcutButton("Close Quick Switcher", key: KeyEquivalent("k"), modifiers: .command) {
                        closeSwitcher()
                    }
                }
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onAppear {
            selectedIndex = 0
            hasExecuted = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isSearchFocused = true
            }
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.downArrow) {
            let count = results.flattenedItems.count
            guard count > 0 else { return .ignored }
            selectedIndex = GlobalQuickSwitcherEngine.moveSelection(
                currentIndex: selectedIndex,
                delta: 1,
                itemCount: count
            )
            return .handled
        }
        .onKeyPress(.upArrow) {
            let count = results.flattenedItems.count
            guard count > 0 else { return .ignored }
            selectedIndex = GlobalQuickSwitcherEngine.moveSelection(
                currentIndex: selectedIndex,
                delta: -1,
                itemCount: count
            )
            return .handled
        }
        .onKeyPress(.return) {
            guard highlightedItem != nil else { return .ignored }
            executeHighlightedSelection()
            return .handled
        }
        .onKeyPress(.escape) {
            closeSwitcher()
            return .handled
        }
    }

    // MARK: - Header

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: searchIconSize, weight: .semibold))
                .foregroundStyle(style.accentPhosphor)
                .accessibilityHidden(true)

            TextField("Search sessions, agents, hosts, user@host, snippets…", text: $query)
                .font(.system(.body, design: .default).weight(.medium))
                .foregroundStyle(style.primaryInk)
                .tint(style.accentPhosphor)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($isSearchFocused)
                .onSubmit {
                    executeHighlightedSelection()
                }
                .accessibilityLabel("Quick Switcher Search")

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(style.secondaryInk)
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }

            HStack(spacing: 6) {
                Text("⌘K")
                    .font(.system(size: miniFontSize, weight: .bold, design: .monospaced))
                    .foregroundStyle(style.secondaryInk)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(
                        style.recessedSurface,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(style.hairlineBorder, lineWidth: 1)
                    )
                    .accessibilityHidden(true)

                Button {
                    closeSwitcher()
                } label: {
                    Text("ESC")
                        .font(.system(size: miniFontSize, weight: .bold, design: .monospaced))
                        .foregroundStyle(style.secondaryInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            style.recessedSurface,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(style.hairlineBorder, lineWidth: 1)
                        )
                        .frame(minHeight: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
                .accessibilityLabel("Close Quick Switcher")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(style.canvasBackground)
    }

    // MARK: - Results List

    private var resultsScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(results.groups.enumerated()), id: \.element.id) { groupIndex, group in
                        if groupIndex > 0 {
                            Rectangle()
                                .fill(style.hairlineBorder.opacity(0.65))
                                .frame(height: 1)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 4)
                        }

                        sectionHeader(for: group.category, count: group.items.count)

                        ForEach(group.items) { item in
                            itemRow(for: item, isHighlighted: highlightedItem == item)
                                .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: selectedIndex) { _, _ in
                if let target = highlightedItem {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(target.id, anchor: .center)
                    }
                }
            }
        }
    }

    private func sectionHeader(for category: GlobalQuickSwitcherCategory, count: Int) -> some View {
        let tint: Color = switch category {
        case .quickConnect, .agentSessions: style.accentPhosphor
        case .openSessions: style.mintSignal
        case .snippets: style.blueSignal
        case .savedHosts, .savedVNCs, .sections: style.secondaryInk
        }

        return HStack(spacing: 6) {
            Text(category.title)
                .font(.system(size: miniFontSize, weight: .bold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(tint)

            Text("\(count)")
                .font(.system(size: microFontSize, weight: .bold, design: .monospaced))
                .foregroundStyle(style.secondaryInk)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(style.cardSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(style.hairlineBorder, lineWidth: 0.75))

            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func itemRow(for item: GlobalQuickSwitcherItem, isHighlighted: Bool) -> some View {
        switch item {
        case .quickConnect(let target):
            quickConnectRow(target, isHighlighted: isHighlighted)
        case .openSession(let session):
            openSessionRow(session, isHighlighted: isHighlighted)
        case .agentSession(let agent):
            agentSessionRow(agent, isHighlighted: isHighlighted)
        case .savedHost(let host):
            savedHostRow(host, isHighlighted: isHighlighted)
        case .savedVNC(let vnc):
            savedVNCRow(vnc, isHighlighted: isHighlighted)
        case .snippet(let snippet):
            snippetRow(snippet, isHighlighted: isHighlighted)
        case .section(let section):
            sectionRow(section, isHighlighted: isHighlighted)
        }
    }

    // MARK: - Item Rows

    private func quickConnectRow(_ target: QuickConnectTarget, isHighlighted: Bool) -> some View {
        rowButton(item: .quickConnect(target), isHighlighted: isHighlighted) {
            ProSquircleIcon(
                symbolName: "terminal.fill",
                tint: palette.proBrandAmber,
                size: .compact,
                theme: theme
            )

            VStack(alignment: .leading, spacing: 2) {
                Text("Connect to \(target.display)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.primaryInk)
                    .lineLimit(1)

                Text("Ad-hoc SSH session")
                    .font(.caption)
                    .foregroundStyle(style.secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            badgePill("CONNECT ↩", tint: style.accentPhosphor)
        }
    }

    private func openSessionRow(_ session: GlobalQuickSwitcherSessionEntry, isHighlighted: Bool) -> some View {
        let ledColor = connectionStatusColor(for: session.connectionStatus)

        return rowButton(item: .openSession(session), isHighlighted: isHighlighted) {
            ProSquircleIcon(
                symbolName: "terminal.fill",
                tint: style.mintSignal,
                size: .compact,
                theme: theme,
                statusLED: ledColor,
                statusGlow: session.connectionStatus == .connected
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.primaryInk)
                    .lineLimit(1)

                Text(session.subtitle)
                    .font(.system(size: monoDetailFontSize, design: .monospaced))
                    .foregroundStyle(style.secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            badgePill(
                session.isVisible ? "ACTIVE" : "SWITCH",
                tint: session.connectionStatus == .connected ? style.mintSignal : style.secondaryInk
            )
        }
    }

    private func agentSessionRow(_ entry: GlobalQuickSwitcherAgentEntry, isHighlighted: Bool) -> some View {
        let iconAsset = AgentCustomIcons.assetName(
            forSlug: entry.agentSlug,
            fallbackName: entry.agentName,
            sessionName: entry.sessionName
        )
        let agentTint = AgentVisuals.agentTint(forSlug: entry.agentSlug)
        let ledColor = agentStatusColor(for: entry.status)

        return rowButton(item: .agentSession(entry), isHighlighted: isHighlighted) {
            AgentBadgeImageView(
                assetName: iconAsset,
                fallbackSymbol: entry.agentSymbol,
                tint: agentTint,
                size: 32,
                isDark: style.isDark,
                statusLED: ledColor,
                statusGlow: entry.status == .blocked
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.primaryInk)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(entry.hostLabel)
                        .font(.system(size: miniFontSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(style.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(style.recessedSurface, in: Capsule())

                    Text(entry.blockedPrompt ?? entry.sessionName)
                        .font(.system(size: miniFontSize, design: .monospaced))
                        .foregroundStyle(style.secondaryInk)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if Self.showsProBadge(for: .agentSession(entry), isProUnlocked: isProUnlocked) {
                    badgePill("PRO", tint: palette.proBrandAmber)
                }

                HStack(spacing: 5) {
                    Circle()
                        .fill(ledColor)
                        .frame(width: 7, height: 7)
                        .shadow(color: ledColor.opacity(0.6), radius: 3)

                    Text(agentStatusBadgeText(for: entry))
                        .font(.system(size: miniFontSize, weight: .bold, design: .monospaced))
                        .foregroundStyle(ledColor)
                }
            }
        }
    }

    private func savedHostRow(_ host: GlobalQuickSwitcherHostEntry, isHighlighted: Bool) -> some View {
        let _ = hostIconOverridesData
        let appearance = Self.hostAppearance(for: host, theme: theme)
        let isOpen = host.openSessionID != nil
        let ledColor = host.connectionStatus.map(connectionStatusColor(for:))

        return rowButton(item: .savedHost(host), isHighlighted: isHighlighted) {
            ProSquircleIcon(
                symbolName: appearance.symbol,
                tint: appearance.tint,
                size: .compact,
                theme: theme,
                statusLED: ledColor,
                statusGlow: host.connectionStatus == .connected
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(host.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(style.primaryInk)
                        .lineLimit(1)

                    if host.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: microFontSize, weight: .semibold))
                            .foregroundStyle(style.secondaryInk)
                            .rotationEffect(.degrees(45))
                            .accessibilityHidden(true)
                    }
                }

                HStack(spacing: 6) {
                    Text(host.endpointSummary)
                        .font(.system(size: monoDetailFontSize, design: .monospaced))
                        .foregroundStyle(style.secondaryInk)
                        .lineLimit(1)

                    if let firstTag = host.tags.first {
                        Text(firstTag)
                            .font(.system(size: microFontSize, weight: .semibold, design: .monospaced))
                            .foregroundStyle(style.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(style.recessedSurface, in: Capsule())
                    }
                }
            }

            Spacer(minLength: 8)

            badgePill(
                isOpen ? "SWITCH" : "SSH",
                tint: isOpen ? style.mintSignal : style.secondaryInk
            )
        }
    }

    private func savedVNCRow(_ vnc: GlobalQuickSwitcherVNCEntry, isHighlighted: Bool) -> some View {
        rowButton(item: .savedVNC(vnc), isHighlighted: isHighlighted) {
            ProSquircleIcon(
                symbolName: "display",
                tint: palette.proBrandAmber,
                size: .compact,
                theme: theme
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(vnc.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.primaryInk)
                    .lineLimit(1)

                Text(vnc.subtitle)
                    .font(.system(size: monoDetailFontSize, design: .monospaced))
                    .foregroundStyle(style.secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                if Self.showsProBadge(for: .savedVNC(vnc), isProUnlocked: isProUnlocked) {
                    badgePill("PRO", tint: palette.proBrandAmber)
                }
                badgePill("VNC", tint: palette.proBrandAmber)
            }
        }
    }

    private func snippetRow(_ snippet: CommandSnippet, isHighlighted: Bool) -> some View {
        let targetTitle = snippetTargetSession?.title
        let canRunLive = targetTitle != nil
        let actionBadgeText = GlobalQuickSwitcherEngine.snippetActionBadgeTitle(
            targetSessionTitle: targetTitle
        )

        return rowButton(item: .snippet(snippet), isHighlighted: isHighlighted) {
            ProSquircleIcon(
                symbolName: "bolt.fill",
                tint: style.blueSignal,
                size: .compact,
                theme: theme
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(snippet.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(style.primaryInk)
                        .lineLimit(1)

                    if snippet.appendNewline {
                        Text("↵")
                            .font(.system(size: microFontSize, weight: .bold, design: .monospaced))
                            .foregroundStyle(style.accentPhosphor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(style.accentPhosphor.opacity(style.isDark ? 0.18 : 0.12), in: Capsule())
                    }
                }

                Text(snippet.command)
                    .font(.system(size: monoDetailFontSize, design: .monospaced))
                    .foregroundStyle(style.secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            badgePill(
                actionBadgeText,
                tint: canRunLive ? style.mintSignal : style.blueSignal
            )
            .frame(maxWidth: 210, alignment: .trailing)
        }
    }

    private func sectionRow(_ section: GlobalQuickSwitcherSection, isHighlighted: Bool) -> some View {
        rowButton(item: .section(section), isHighlighted: isHighlighted) {
            ProSquircleIcon(
                symbolName: section.symbolName,
                tint: style.accentPhosphor,
                size: .compact,
                theme: theme
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(section.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.primaryInk)
                    .lineLimit(1)

                Text(section.subtitle)
                    .font(.caption)
                    .foregroundStyle(style.secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(section.shortcutHint)
                .font(.system(size: miniFontSize, weight: .bold, design: .monospaced))
                .foregroundStyle(style.secondaryInk)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(style.recessedSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(style.hairlineBorder, lineWidth: 1)
                )
        }
    }

    // MARK: - Shared Row Chrome & Footer

    private func rowButton<Content: View>(
        item: GlobalQuickSwitcherItem,
        isHighlighted: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isHovered = hoveredItemID == item.id
        return Button {
            execute(item)
        } label: {
            HStack(spacing: 10) {
                content()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(minHeight: 50)
            .background(rowBackground(isHighlighted: isHighlighted, isHovered: isHovered))
            .overlay(rowBorder(isHighlighted: isHighlighted))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredItemID = item.id
            } else if hoveredItemID == item.id {
                hoveredItemID = nil
            }
        }
    }

    private func badgePill(_ text: String, tint: Color) -> some View {
        let isNeutral = tint == style.secondaryInk
        return Text(text)
            .font(.system(size: microFontSize, weight: .bold, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                isNeutral
                    ? style.recessedSurface
                    : tint.opacity(style.isDark ? 0.16 : 0.12),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isNeutral ? style.hairlineBorder : tint.opacity(0.35),
                        lineWidth: 0.75
                    )
            )
    }

    private func rowBackground(isHighlighted: Bool, isHovered: Bool) -> some View {
        let fill: Color
        if isHighlighted {
            fill = style.highlightedRowSurface
        } else if isHovered {
            fill = style.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.05)
        } else {
            fill = Color.clear
        }
        return RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
            .fill(fill)
    }

    private func rowBorder(isHighlighted: Bool) -> some View {
        RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
            .strokeBorder(
                isHighlighted ? style.accentPhosphor.opacity(0.45) : Color.clear,
                lineWidth: 1
            )
    }

    private var emptyResultsView: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: emptyIconSize, weight: .medium))
                .foregroundStyle(style.secondaryInk)
                .accessibilityHidden(true)

            Text("No matches for “\(query)”")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(style.primaryInk)

            Text("Search sessions, AI agents, saved hosts, VNC desktops, snippets, or type user@host to connect.")
                .font(.caption)
                .foregroundStyle(style.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var footerHints: some View {
        HStack(spacing: 14) {
            if horizontalSizeClass == .regular {
                keyHint("↑↓", label: "Select")
                keyHint("↩", label: "Open")
                keyHint("ESC", label: "Close")
                keyHint("⌘K", label: "Toggle")
            } else if let target = snippetTargetSession {
                HStack(spacing: 5) {
                    Circle()
                        .fill(style.mintSignal)
                        .frame(width: 6, height: 6)
                    Text("Snippets run in \(target.title)")
                        .font(.system(size: miniFontSize, weight: .medium))
                        .foregroundStyle(style.secondaryInk)
                        .lineLimit(1)
                }
            } else {
                Text("Tip: type user@host for ad-hoc SSH")
                    .font(.system(size: miniFontSize, weight: .medium))
                    .foregroundStyle(style.secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text("\(results.totalCount) \(results.totalCount == 1 ? "item" : "items")")
                .font(.system(size: miniFontSize, design: .monospaced))
                .foregroundStyle(style.secondaryInk)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(style.canvasBackground)
    }

    private func keyHint(_ key: String, label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: miniFontSize, weight: .bold, design: .monospaced))
                .foregroundStyle(style.accentPhosphor)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(style.recessedSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(style.hairlineBorder, lineWidth: 0.75)
                )

            Text(label)
                .font(.system(size: miniFontSize, weight: .medium))
                .foregroundStyle(style.secondaryInk)
        }
    }

    private func connectionStatusColor(for status: LiveSession.ConnectionStatus) -> Color {
        switch status {
        case .connected: style.mintSignal
        case .reconnecting: style.accentPhosphor
        case .disconnected: palette.critical
        }
    }

    static func agentStatusColor(for status: AgentInboxStatus, style: GlobalQuickSwitcherStyle) -> Color {
        switch status {
        case .blocked: style.accentPhosphor
        case .working: style.mintSignal
        case .done: style.blueSignal
        case .idle: style.secondaryInk
        }
    }

    private func agentStatusColor(for status: AgentInboxStatus) -> Color {
        Self.agentStatusColor(for: status, style: style)
    }

    private func agentStatusBadgeText(for entry: GlobalQuickSwitcherAgentEntry) -> String {
        switch entry.status {
        case .blocked: "WAITING"
        case .working: "WORKING"
        case .done: "DONE"
        case .idle: entry.isResumableCached ? "RESUME" : "LIVE"
        }
    }

    // MARK: - Execution

    private func closeSwitcher() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private func executeHighlightedSelection() {
        guard let item = highlightedItem else { return }
        execute(item)
    }

    private func execute(_ item: GlobalQuickSwitcherItem) {
        guard !hasExecuted else { return }
        hasExecuted = true
        closeSwitcher()
        onSelect(item)
    }
}
