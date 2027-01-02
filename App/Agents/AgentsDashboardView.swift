import SwiftUI
import SwiftData
import SSHKit
import Store
import TermUI

/// Pure, unit-testable `UserDefaults` persistence and partitioning helper for pinned agent sessions.
enum AgentPinnedSessionsStore {
    static let pinnedKeysDefaultsKey = "agents.inbox.pinnedKeys"

    static func sessionKey(hostID: UUID, sessionName: String) -> String {
        AgentInboxReducer.deduplicationKey(hostID: hostID, sessionName: sessionName)
    }

    static func sessionKey(for item: AgentInboxItem) -> String {
        sessionKey(hostID: item.hostID, sessionName: item.sessionName)
    }

    static func loadPinnedKeys(defaults: UserDefaults = .standard) -> Set<String> {
        let raw = defaults.stringArray(forKey: pinnedKeysDefaultsKey) ?? []
        var cleaned: Set<String> = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                cleaned.insert(trimmed)
            }
        }
        return cleaned
    }

    static func savePinnedKeys(_ keys: Set<String>, defaults: UserDefaults = .standard) {
        let sanitized = keys
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted()
        defaults.set(sanitized, forKey: pinnedKeysDefaultsKey)
    }

    @discardableResult
    static func togglePin(key: String, defaults: UserDefaults = .standard) -> Set<String> {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        var current = loadPinnedKeys(defaults: defaults)
        guard !trimmed.isEmpty else { return current }
        if current.contains(trimmed) {
            current.remove(trimmed)
        } else {
            current.insert(trimmed)
        }
        savePinnedKeys(current, defaults: defaults)
        return current
    }

    static func isPinned(_ item: AgentInboxItem, in pinnedKeys: Set<String>) -> Bool {
        pinnedKeys.contains(sessionKey(for: item)) || pinnedKeys.contains(item.id)
    }

    /// Splits visible inbox items into priority-ordered `pinned` items (for the top `PINNED` section)
    /// and remaining `unpinned` items (for status or workspace sections below without row duplication).
    static func partitionPinnedItems(
        _ items: [AgentInboxItem],
        pinnedKeys: Set<String>
    ) -> (pinned: [AgentInboxItem], unpinned: [AgentInboxItem]) {
        guard !pinnedKeys.isEmpty else {
            return (pinned: [], unpinned: items)
        }
        var rawPinned: [AgentInboxItem] = []
        var unpinned: [AgentInboxItem] = []
        rawPinned.reserveCapacity(min(items.count, pinnedKeys.count))
        unpinned.reserveCapacity(items.count)

        for item in items {
            if isPinned(item, in: pinnedKeys) {
                rawPinned.append(item)
            } else {
                unpinned.append(item)
            }
        }

        let orderedPinned = AgentInboxReducer.groupedSections(from: rawPinned).flatMap(\.items)
        return (pinned: orderedPinned, unpinned: unpinned)
    }
}

/// Priority-sorted Agent Inbox listing open AI sessions and live/detached remote `tmux` sessions across saved hosts.
struct AgentsDashboardView: View {
    struct KillTarget: Identifiable, Hashable {
        let hostID: UUID
        let hostLabel: String
        let sessionName: String
        let isAISession: Bool
        let liveSessionID: UUID?
        let discoveredID: String?

        var id: String {
            discoveredID ?? AgentInboxReducer.deduplicationKey(hostID: hostID, sessionName: sessionName)
        }

        init(
            hostID: UUID,
            hostLabel: String,
            sessionName: String,
            isAISession: Bool,
            liveSessionID: UUID? = nil,
            discoveredID: String? = nil
        ) {
            self.hostID = hostID
            self.hostLabel = hostLabel
            self.sessionName = sessionName
            self.isAISession = isAISession
            self.liveSessionID = liveSessionID
            self.discoveredID = discoveredID
        }

        init(inboxItem: AgentInboxItem, discoveredID: String? = nil) {
            self.hostID = inboxItem.hostID
            self.hostLabel = inboxItem.hostLabel
            self.sessionName = inboxItem.sessionName
            self.isAISession = true
            self.liveSessionID = inboxItem.liveSessionID
            self.discoveredID = discoveredID ?? inboxItem.id
        }

        init(discovered: DiscoveredSession, liveSessionID: UUID? = nil) {
            self.hostID = discovered.hostID
            self.hostLabel = discovered.hostLabel
            self.sessionName = discovered.session.sessionName
            self.isAISession = discovered.session.isAISession
            self.liveSessionID = liveSessionID
            self.discoveredID = discovered.id
        }
    }

    struct DiscoveredSession: Identifiable, Hashable {
        let hostID: UUID
        let hostLabel: String
        let session: TMuxSessionHelper.RemoteAISession
        var isCached: Bool = false
        var inboxStatus: AgentInboxStatus = .idle
        var rawInboxStatus: AgentInboxStatus? = nil
        var previewLines: [String] = []
        var blockedPrompt: String? = nil
        var acknowledgedAt: Date? = nil
        var lastPreviewHash: String? = nil
        var workspaceNameOverride: String? = nil

        var id: String { "\(hostID.uuidString)::\(session.sessionName)" }

        var effectiveRawStatus: AgentInboxStatus {
            rawInboxStatus ?? inboxStatus
        }
    }

    private struct ScanTaskID: Equatable {
        let hostIDs: [UUID]
        let isProUnlocked: Bool
        let isAppLocked: Bool
    }

    private struct AutoPollTaskID: Equatable {
        let isProUnlocked: Bool
        let autoRefreshEnabled: Bool
        let scenePhase: ScenePhase
        let isAppLocked: Bool
        let hostCount: Int
    }

    static func shouldRunAutoPoll(
        isProUnlocked: Bool,
        autoRefreshEnabled: Bool,
        scenePhaseIsActive: Bool,
        isAppLocked: Bool,
        hostCount: Int
    ) -> Bool {
        isProUnlocked && autoRefreshEnabled && scenePhaseIsActive && !isAppLocked && hostCount > 0
    }

    struct RegularSplitLayoutMetrics: Equatable, Sendable {
        static let inlineInspectorMinWidth: CGFloat = 1040
        static let minimumCenterWidth: CGFloat = 420
        static let sidebarMinWidth: CGFloat = 260
        static let sidebarMaxWidth: CGFloat = 300
        static let inspectorMinWidth: CGFloat = 320
        static let inspectorMaxWidth: CGFloat = 356

        let showsInlineInspector: Bool
        let sidebarWidth: CGFloat
        let inspectorWidth: CGFloat
        let centerWidth: CGFloat

        static func resolve(
            availableWidth: CGFloat,
            wantsInspector: Bool
        ) -> RegularSplitLayoutMetrics {
            let canShowInline = availableWidth >= inlineInspectorMinWidth
            let showsInline = wantsInspector && canShowInline

            if showsInline {
                let dividerTotal: CGFloat = 1.0
                let extra = max(0, availableWidth - minimumCenterWidth - sidebarMinWidth - inspectorMinWidth - dividerTotal)
                let sidebarGrowth = min(sidebarMaxWidth - sidebarMinWidth, extra * 0.35)
                let inspectorGrowth = min(inspectorMaxWidth - inspectorMinWidth, extra * 0.35)
                let sidebarW = floor(sidebarMinWidth + sidebarGrowth)
                let inspectorW = floor(inspectorMinWidth + inspectorGrowth)
                let centerW = max(minimumCenterWidth, availableWidth - sidebarW - inspectorW - dividerTotal)
                return RegularSplitLayoutMetrics(
                    showsInlineInspector: true,
                    sidebarWidth: sidebarW,
                    inspectorWidth: inspectorW,
                    centerWidth: centerW
                )
            } else {
                let dividerTotal: CGFloat = 0.5
                let maxAllowedSidebar = max(sidebarMinWidth, availableWidth - minimumCenterWidth - dividerTotal)
                let preferredSidebar = min(sidebarMaxWidth, max(sidebarMinWidth, floor(availableWidth * 0.30)))
                let sidebarW = min(preferredSidebar, maxAllowedSidebar)
                let centerW = max(minimumCenterWidth, availableWidth - sidebarW - dividerTotal)
                return RegularSplitLayoutMetrics(
                    showsInlineInspector: false,
                    sidebarWidth: sidebarW,
                    inspectorWidth: 0,
                    centerWidth: centerW
                )
            }
        }
    }

    static func hostScanFooterText(isMacCatalyst: Bool) -> String {
        if isMacCatalyst {
            return "Connect once to trust host keys or sign in, then refresh."
        }
        return "Connect once to trust host keys or sign in, then pull down to refresh."
    }

    private enum PendingCommandPaletteAction {
        case selectAgent(AgentInboxItem)
        case quickAction(AgentCommandPaletteQuickAction)
        case insertMacro(AgentPromptMacro)
        case launchOnHost(AgentCommandPaletteHostEntry)
    }

    private struct LaunchSheetTarget: Identifiable {
        let id = UUID()
        let initialHost: Host?
    }

    private struct ArtifactsSheetTarget: Identifiable {
        let id = UUID()
        let host: Host
        let workingDirectory: String
        var item: AgentInboxItem? = nil
        var preferredBrainConversationIDs: Set<String> = []
        var focusFilePath: String? = nil
    }

    enum HostScanStatus: Sendable, Equatable {
        case ok(sessionCount: Int)
        case tmuxMissing
        case needsAuthOrTrust(reason: String)
        case unreachable(reason: String)

        var issueReason: String? {
            switch self {
            case .ok:
                nil
            case .tmuxMissing:
                "tmux not installed"
            case .needsAuthOrTrust(let reason), .unreachable(let reason):
                reason
            }
        }

        var symbolName: String {
            switch self {
            case .ok:
                "checkmark.circle"
            case .tmuxMissing:
                "terminal"
            case .needsAuthOrTrust:
                "lock.shield"
            case .unreachable:
                "wifi.slash"
            }
        }
    }

    struct HostScanOutcome: Sendable, Identifiable {
        let hostID: UUID
        let hostLabel: String
        let sessions: [TMuxSessionHelper.RemoteAISession]
        let status: HostScanStatus
        var peeksBySessionName: [String: AgentPanePeekResult] = [:]
        var paneOutputsBySessionName: [String: String] = [:]
        var herdrDetected: Bool? = nil
        var herdrEnrichmentsBySessionName: [String: HerdrEnrichment] = [:]

        var id: UUID { hostID }
    }

    @Environment(AppLockManager.self) private var appLock: AppLockManager?
    @Environment(SessionManager.self) private var sessionManager
    @Environment(ProStore.self) private var proStore
    @Environment(\.openSessionTab) private var openSessionTab
    @Environment(\.connectHost) private var connectHost
    @Environment(\.launchAIAgent) private var launchAIAgent
    @Environment(\.runTerminalCommand) private var runTerminalCommand
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @AppStorage("agents.inbox.groupingMode") private var groupingModeRaw: String = AgentInboxGroupingMode.byPriority.rawValue
    @AppStorage("agents.inbox.autoRefreshEnabled") private var autoRefreshEnabled: Bool = true
    @AppStorage("agents.workspace.showArtifactsInspector") private var showArtifactsInspector: Bool = true
    @Query(sort: \Host.label) private var hosts: [Host]

    @State private var remoteSessions: [DiscoveredSession] = []
    @State private var scanOutcomes: [HostScanOutcome] = []
    @State private var isScanning = false
    @State private var isBackgroundPolling = false
    @State private var hasScannedOnce = false
    @State private var scanGeneration = 0
    @State private var selectedFilter: AgentInboxFilter = .all
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var collapsedWorkspaces: Set<String> = []
    @State private var previousInboxSnapshot: [AgentInboxItem] = []
    @State private var hasInitializedTransitionBaseline = false
    @State private var previousPaneOutputByKey: [String: String] = [:]
    @State private var lastPaneChangedAtByKey: [String: Date] = [:]
    @State private var hostHasHerdr: [UUID: Bool] = [:]
    @State private var localReadState: [String: (acknowledgedAt: Date, lastPreviewHash: String?)] = [:]
    @State private var dispatchingActions: [String: AgentInboxQuickAction] = [:]
    @State private var replyTarget: AgentInboxItem?
    @State private var remoteControlItem: AgentInboxItem?
    @State private var pendingRemoteControlAfterLaunch: AgentInboxItem?
    @State private var selectedSplitItemID: String?
    @State private var newlyLaunchedFallbackItem: AgentInboxItem?
    @State private var artifactsSheetTarget: ArtifactsSheetTarget?
    @State private var pushedArtifactsSheetTarget: ArtifactsSheetTarget?
    @State private var focusedArtifactFilePath: String? = nil
    @State private var focusArtifactRequestID = UUID()
    @State private var liveWorkingDirectoriesByItemID: [String: String] = [:]
    @State private var liveBrainConversationIDsByItemID: [String: Set<String>] = [:]
    @State private var broadcastWorkspaceGroup: AgentWorkspaceGroup?
    @State private var batchActionWorkspaceIDs: Set<String> = []
    @State private var killingTarget: KillTarget?
    @State private var killingSessionIDs: Set<String> = []
    @State private var killError: String?
    @State private var launchSheetTarget: LaunchSheetTarget?
    @State private var showingPaywall = false
    @State private var showingCommandPalette = false
    @State private var pendingCommandPaletteAction: PendingCommandPaletteAction? = nil
    @State private var showingMacroManager = false
    @State private var regularWorkspaceWidth: CGFloat = 0
    @State private var pendingDraftPromptForPush = ""
    @State private var pinnedSessionKeys: Set<String> = AgentPinnedSessionsStore.loadPinnedKeys()
    @State private var macroStore = AgentPromptMacroStore.shared

    init() {
        _ = AgentControlDeepLinkRelay.shared
    }

    private var isAppLocked: Bool { appLock?.isLocked == true }
    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var isRegularWorkspace: Bool { horizontalSizeClass == .regular }
    private var canShowInlineArtifactsInspector: Bool {
        isRegularWorkspace && regularWorkspaceWidth >= RegularSplitLayoutMetrics.inlineInspectorMinWidth
    }
    private var sidebarSurface: Color {
        P3PhosphorPalette(isDark: palette.isDark).smokedCarbon
    }
    private var inspectorSurface: Color {
        P3PhosphorPalette(isDark: palette.isDark).smokedCarbon
    }
    private var doneBlue: Color {
        palette.isDark
            ? Color(red: 0x0A / 255.0, green: 0x84 / 255.0, blue: 0xFF / 255.0)
            : Color(red: 0x00 / 255.0, green: 0x66 / 255.0, blue: 0xCC / 255.0)
    }

    private var groupingMode: AgentInboxGroupingMode {
        AgentInboxGroupingMode(rawValue: groupingModeRaw) ?? .byPriority
    }

    private var liveSessions: [LiveSession] {
        sessionManager.sessions
    }

    private var plainLiveSessions: [LiveSession] {
        liveSessions.filter { $0.aiAgentContext == nil }
    }

    private var activeLiveAIReadResetKeys: [String] {
        liveSessions.compactMap { live in
            guard let ctx = live.aiAgentContext else { return nil }
            let rawStatus = AgentInboxReducer.inboxStatus(for: live.agentActivityState)
            guard AgentInboxReducer.shouldClearReadState(for: rawStatus) else { return nil }
            return AgentInboxReducer.deduplicationKey(hostID: live.hostID, sessionName: ctx.sessionName)
        }
    }

    private var deduplicatedRemoteSessions: [DiscoveredSession] {
        remoteSessions.filter { !isAlreadyOpen($0) }
    }

    private var aiSessions: [DiscoveredSession] {
        deduplicatedRemoteSessions.filter(\.session.isAISession)
    }

    private var otherTmuxSessions: [DiscoveredSession] {
        deduplicatedRemoteSessions.filter { !$0.session.isAISession }
    }

    private var allInboxItems: [AgentInboxItem] {
        let hostsByID = Dictionary(hosts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteByKey = Dictionary(
            remoteSessions.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var items: [AgentInboxItem] = []

        for live in liveSessions {
            guard let ctx = live.aiAgentContext else { continue }
            let key = AgentInboxReducer.deduplicationKey(hostID: live.hostID, sessionName: ctx.sessionName)
            let remoteMatch = remoteByKey[key]
            let hostLabel: String = {
                if let host = hostsByID[live.hostID] ?? live.ephemeralHost {
                    let trimmed = host.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                    if !host.hostname.isEmpty { return host.hostname }
                }
                return remoteMatch?.hostLabel ?? live.title
            }()
            let reconciledActivity = AgentInboxReducer.reconciledActivityState(
                liveState: live.agentActivityState,
                isTmuxBacked: live.isTmuxBacked,
                remoteRawStatus: remoteMatch?.effectiveRawStatus,
                remoteBlockedPrompt: remoteMatch?.blockedPrompt,
                isRemoteCached: remoteMatch?.isCached ?? true
            )
            let rawStatus = AgentInboxReducer.inboxStatus(for: reconciledActivity)
            let liveBlockedPrompt: String? = {
                if case .waitingForApproval(let prompt) = reconciledActivity {
                    return prompt
                }
                return nil
            }()
            let previewLines: [String] = {
                if let prompt = liveBlockedPrompt, !prompt.isEmpty {
                    return [prompt]
                }
                if let remotePreview = remoteMatch?.previewLines, !remotePreview.isEmpty {
                    return remotePreview
                }
                return []
            }()
            let readOverride = localReadState[key]
            let ackAt = readOverride?.acknowledgedAt ?? remoteMatch?.acknowledgedAt
            let lastHash = readOverride != nil ? readOverride?.lastPreviewHash : remoteMatch?.lastPreviewHash
            let snippet = Self.previewSnippet(from: previewLines)
            let effectiveStatus = AgentInboxReducer.effectiveStatus(
                rawStatus: rawStatus,
                acknowledgedAt: ackAt,
                previewSnippet: snippet,
                lastPreviewHash: lastHash
            )

            items.append(
                AgentInboxItem(
                    id: key,
                    hostID: live.hostID,
                    hostLabel: hostLabel,
                    sessionName: ctx.sessionName,
                    agentSlug: ctx.agent.slug,
                    agentName: ctx.agent.name,
                    agentSymbol: AgentVisuals.agentSymbol(for: ctx.agent),
                    agentColorToken: ctx.agent.colorToken,
                    projectSlug: TMuxSessionHelper.projectSlug(from: ctx.workingDirectory),
                    currentPath: ctx.workingDirectory,
                    status: effectiveStatus,
                    previewLines: previewLines,
                    blockedPrompt: liveBlockedPrompt ?? remoteMatch?.blockedPrompt,
                    lastActivityAt: remoteMatch?.session.lastActivityAt,
                    source: .live(sessionID: live.id),
                    isConnected: live.connectionStatus == .connected,
                    acknowledgedAt: ackAt,
                    lastPreviewHash: lastHash,
                    workspaceNameOverride: remoteMatch?.workspaceNameOverride,
                    paneCount: remoteMatch?.session.paneCount ?? 1
                )
            )
        }

        for remote in aiSessions {
            let descriptor = AgentVisuals.agentDescriptor(forSlug: remote.session.agentSlug)
            let readOverride = localReadState[remote.id]
            let ackAt = readOverride?.acknowledgedAt ?? remote.acknowledgedAt
            let lastHash = readOverride != nil ? readOverride?.lastPreviewHash : remote.lastPreviewHash
            let snippet = Self.previewSnippet(from: remote.previewLines)
            let effectiveStatus = AgentInboxReducer.effectiveStatus(
                rawStatus: remote.effectiveRawStatus,
                acknowledgedAt: ackAt,
                previewSnippet: snippet,
                lastPreviewHash: lastHash
            )
            items.append(
                AgentInboxItem(
                    id: remote.id,
                    hostID: remote.hostID,
                    hostLabel: remote.hostLabel,
                    sessionName: remote.session.sessionName,
                    agentSlug: remote.session.agentSlug,
                    agentName: descriptor.name,
                    agentSymbol: AgentVisuals.agentSymbol(for: descriptor),
                    agentColorToken: descriptor.colorToken,
                    projectSlug: remote.session.projectSlug,
                    currentPath: remote.session.currentPath,
                    status: effectiveStatus,
                    previewLines: remote.previewLines,
                    blockedPrompt: remote.blockedPrompt,
                    lastActivityAt: remote.session.lastActivityAt ?? remote.session.createdAt,
                    source: .remote(isCached: remote.isCached),
                    isConnected: !remote.isCached,
                    acknowledgedAt: ackAt,
                    lastPreviewHash: lastHash,
                    workspaceNameOverride: remote.workspaceNameOverride,
                    paneCount: remote.session.paneCount
                )
            )
        }

        return items
    }

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredInboxItems: [AgentInboxItem] {
        let statusFiltered = AgentInboxReducer.filter(allInboxItems, by: selectedFilter)
        let query = trimmedSearchQuery
        guard !query.isEmpty else { return statusFiltered }
        return statusFiltered.filter { Self.matchesSearch($0, query: query) }
    }

    private var filteredPlainLiveSessions: [LiveSession] {
        let query = trimmedSearchQuery
        guard !query.isEmpty else { return plainLiveSessions }
        return plainLiveSessions.filter { live in
            if live.title.localizedCaseInsensitiveContains(query) { return true }
            if liveSessionSubtitle(for: live).localizedCaseInsensitiveContains(query) { return true }
            return false
        }
    }

    private var filteredOtherTmuxSessions: [DiscoveredSession] {
        let query = trimmedSearchQuery
        guard !query.isEmpty else { return otherTmuxSessions }
        return otherTmuxSessions.filter { item in
            if item.session.sessionName.localizedCaseInsensitiveContains(query) { return true }
            if item.hostLabel.localizedCaseInsensitiveContains(query) { return true }
            if let path = item.session.currentPath, path.localizedCaseInsensitiveContains(query) { return true }
            if let cmd = item.session.detectedCommand, cmd.localizedCaseInsensitiveContains(query) { return true }
            return false
        }
    }

    private static func matchesSearch(_ item: AgentInboxItem, query: String) -> Bool {
        if let override = item.workspaceNameOverride, override.localizedCaseInsensitiveContains(query) {
            return true
        }
        if item.projectSlug.localizedCaseInsensitiveContains(query) { return true }
        if item.displayTitle.localizedCaseInsensitiveContains(query) { return true }
        if item.hostLabel.localizedCaseInsensitiveContains(query) { return true }
        if item.agentName.localizedCaseInsensitiveContains(query) { return true }
        if item.agentSlug.localizedCaseInsensitiveContains(query) { return true }
        if item.sessionName.localizedCaseInsensitiveContains(query) { return true }
        if let path = item.currentPath, path.localizedCaseInsensitiveContains(query) { return true }
        if let prompt = item.blockedPrompt, prompt.localizedCaseInsensitiveContains(query) { return true }
        if item.previewLines.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        return false
    }

    private var pinnedPartition: (pinned: [AgentInboxItem], unpinned: [AgentInboxItem]) {
        AgentPinnedSessionsStore.partitionPinnedItems(filteredInboxItems, pinnedKeys: pinnedSessionKeys)
    }

    private var pinnedInboxItems: [AgentInboxItem] {
        pinnedPartition.pinned
    }

    private var unpinnedInboxItems: [AgentInboxItem] {
        pinnedPartition.unpinned
    }

    private var inboxSections: [AgentInboxSection] {
        AgentInboxReducer.groupedSections(from: unpinnedInboxItems)
    }

    private var workspaceGroups: [AgentWorkspaceGroup] {
        AgentInboxReducer.groupedWorkspaces(from: unpinnedInboxItems)
    }

    private var firstDisplayableInboxItem: AgentInboxItem? {
        if let firstPinned = pinnedInboxItems.first {
            return firstPinned
        }
        switch groupingMode {
        case .byPriority:
            return inboxSections.first?.items.first ?? allInboxItems.first
        case .byWorkspace:
            return workspaceGroups.first?.items.first ?? allInboxItems.first
        }
    }

    private var selectedSplitItem: AgentInboxItem? {
        if let selectedSplitItemID {
            if let match = allInboxItems.first(where: { $0.id == selectedSplitItemID }) {
                return match
            }
            if let fallback = newlyLaunchedFallbackItem, fallback.id == selectedSplitItemID {
                return fallback
            }
        }
        return nil
    }

    private func resolvedHost(for item: AgentInboxItem) -> Host? {
        hosts.first(where: { $0.id == item.hostID })
            ?? item.liveSessionID.flatMap { sessionManager.session(id: $0)?.ephemeralHost }
    }

    private func resolvedWorkingDirectory(for item: AgentInboxItem) -> String {
        AgentRemotePaneResolver.preferSpecificPath(
            liveWorkingDirectoriesByItemID[item.id],
            fallback: item.currentPath
        )
    }

    private func updateLiveWorkingDirectory(_ directory: String, for itemID: String) {
        let resolved = AgentRemotePaneResolver.preferSpecificPath(
            directory,
            fallback: liveWorkingDirectoriesByItemID[itemID]
        )
        guard resolved != "~", liveWorkingDirectoriesByItemID[itemID] != resolved else { return }
        liveWorkingDirectoriesByItemID[itemID] = resolved
    }

    private func resolvedBrainConversationIDs(for item: AgentInboxItem?) -> Set<String> {
        guard let item else { return [] }
        var combined = liveBrainConversationIDsByItemID[item.id] ?? []
        if !item.previewLines.isEmpty {
            combined.formUnion(
                AgentArtifactsHelper.extractBrainConversationIDs(
                    from: item.previewLines.joined(separator: "\n")
                )
            )
        }
        return combined
    }

    private func updateLiveBrainConversationIDs(_ ids: Set<String>, for itemID: String) {
        guard !ids.isEmpty else { return }
        let merged = (liveBrainConversationIDsByItemID[itemID] ?? []).union(ids)
        guard liveBrainConversationIDsByItemID[itemID] != merged else { return }
        liveBrainConversationIDsByItemID[itemID] = merged
    }

    private func syncSplitSelectionIfNeeded() {
        if let fallback = newlyLaunchedFallbackItem,
           allInboxItems.contains(where: { $0.id == fallback.id }) {
            newlyLaunchedFallbackItem = nil
        }

        guard isRegularWorkspace else { return }

        if let pushed = remoteControlItem {
            newlyLaunchedFallbackItem = pushed
            selectedSplitItemID = pushed.id
            remoteControlItem = nil
            return
        }

        if selectedSplitItem == nil {
            selectedSplitItemID = firstDisplayableInboxItem?.id
        }
    }

    private func isAlreadyOpen(_ item: DiscoveredSession) -> Bool {
        sessionManager.sessions.contains { live in
            live.hostID == item.hostID
                && live.aiAgentContext?.sessionName == item.session.sessionName
        }
    }

    private var hostScanIssues: [HostScanOutcome] {
        scanOutcomes
            .filter { $0.status.issueReason != nil }
            .sorted { lhs, rhs in
                let cmp = lhs.hostLabel.localizedCaseInsensitiveCompare(rhs.hostLabel)
                if cmp != .orderedSame {
                    return cmp == .orderedAscending
                }
                return lhs.hostID.uuidString < rhs.hostID.uuidString
            }
    }

    var body: some View {
        baseContentWithLifecycle
            .alert(
                "Kill remote tmux session?",
                isPresented: Binding(get: { killingTarget != nil }, set: { if !$0 { killingTarget = nil } }),
                presenting: killingTarget
            ) { target in
                Button("Kill Session", role: .destructive) {
                    Task { await killSession(target) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { target in
                let detail = target.isAISession
                    ? "Unsaved agent state in that tmux session will stop."
                    : "Running processes in that tmux session will stop."
                Text("This terminates \"\(target.sessionName)\" on \(target.hostLabel). \(detail)")
            }
            .alert(
                "Action Failed",
                isPresented: Binding(get: { killError != nil }, set: { if !$0 { killError = nil } })
            ) {
                Button("OK") {}
            } message: {
                Text(killError ?? "")
            }
    }

    private var baseContentWithSheets: some View {
        rootContent
            .background { workspaceKeyboardShortcuts }
            .navigationTitle("Agents")
            .toolbar { agentsToolbarContent }
            .navigationDestination(item: $remoteControlItem) { item in
                pushedRemoteControlDestination(for: item)
            }
            .sheet(item: $launchSheetTarget, onDismiss: handleLaunchSheetDismiss) { target in
                launchAgentSheet(for: target)
            }
            .sheet(isPresented: $showingPaywall) {
                ProPaywallView()
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(palette.accent)
            }
            .sheet(item: $replyTarget) { item in
                AgentQuickReplySheet(item: item, theme: theme) { text in
                    Task { await performQuickAction(.reply, on: item, replyText: text) }
                }
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
            }
            .sheet(item: $broadcastWorkspaceGroup) { group in
                WorkspaceBroadcastPromptSheet(
                    group: group,
                    targetCount: AgentWorkspaceBatchPlanner.broadcastTargets(in: group.items).count,
                    theme: theme
                ) { prompt in
                    Task { await broadcastPrompt(prompt, in: group) }
                }
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
            }
            .sheet(isPresented: $showingCommandPalette, onDismiss: handleCommandPaletteDismiss) {
                commandPaletteSheet
            }
            .sheet(isPresented: $showingMacroManager) {
                AgentPromptMacroManagerSheet(theme: theme) { macro in
                    insertMacroIntoActiveAgent(macro)
                }
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
            }
            .sheet(item: $artifactsSheetTarget) { target in
                artifactsSheet(for: target)
            }
    }

    private var baseContentWithLifecycle: some View {
        baseContentWithSheets
            .onAppear {
                pinnedSessionKeys = AgentPinnedSessionsStore.loadPinnedKeys()
                guard proStore.isProUnlocked else { return }
                loadCachedSessionsIfNeeded()
                syncSplitSelectionIfNeeded()
                drainPendingNotificationActions()
                if let pendingDeepLink = AgentControlDeepLinkRelay.shared.consumePendingRequest() {
                    openDeepLinkedAgent(pendingDeepLink)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .termDismissModalsForDeepLink)) { _ in
                dismissModalsForDeepLink()
            }
            .onReceive(NotificationCenter.default.publisher(for: .termOpenAgentControl)) { notification in
                _ = AgentControlDeepLinkRelay.shared.consumePendingRequest()
                guard let request = AgentDeepLinkOpenRequest.parse(userInfo: notification.userInfo) else {
                    return
                }
                openDeepLinkedAgent(request)
            }
            .onReceive(NotificationCenter.default.publisher(for: .termAgentNotificationAction)) { notification in
                guard proStore.isProUnlocked else { return }
                let queued = AgentNotificationManager.shared.consumePendingNotificationActions()
                if !queued.isEmpty {
                    for action in queued {
                        Task { await handleAgentNotificationAction(action) }
                    }
                } else if let action = notification.userInfo?[AgentNotificationManager.actionPayloadKey] as? AgentNotificationAction {
                    Task { await handleAgentNotificationAction(action) }
                }
            }
            .onChange(of: remoteControlItem) { _, newValue in
                if newValue == nil {
                    pendingDraftPromptForPush = ""
                    pushedArtifactsSheetTarget = nil
                }
            }
            .onChange(of: selectedSplitItemID) { _, _ in
                focusedArtifactFilePath = nil
            }
            .onChange(of: showArtifactsInspector) { _, isVisible in
                if !isVisible {
                    focusedArtifactFilePath = nil
                }
            }
            .onChange(of: allInboxItems.map(\.id)) { _, _ in
                syncSplitSelectionIfNeeded()
            }
            .onChange(of: horizontalSizeClass) { _, _ in
                syncSplitSelectionIfNeeded()
            }
            .onChange(of: activeLiveAIReadResetKeys) { _, activeKeys in
                clearReadState(forKeys: activeKeys)
            }
            .task(id: ScanTaskID(
                hostIDs: hosts.map(\.id),
                isProUnlocked: proStore.isProUnlocked,
                isAppLocked: isAppLocked
            )) {
                guard proStore.isProUnlocked, !isAppLocked else { return }
                loadCachedSessionsIfNeeded()
                AgentNotificationManager.shared.requestAuthorizationIfNeeded()
                await scanAllHosts()
            }
            .task(id: AutoPollTaskID(
                isProUnlocked: proStore.isProUnlocked,
                autoRefreshEnabled: autoRefreshEnabled,
                scenePhase: scenePhase,
                isAppLocked: isAppLocked,
                hostCount: hosts.count
            )) {
                await runAutoPollLoop()
            }
    }

    private var commandPaletteSheet: some View {
        AgentCommandPaletteView(
            agents: allInboxItems,
            hosts: hosts.map {
                AgentCommandPaletteHostEntry(
                    id: $0.id,
                    label: $0.label,
                    hostname: $0.hostname,
                    username: $0.username
                )
            },
            macros: macroStore.allMacros,
            theme: theme,
            onSelectAgent: { item in
                pendingCommandPaletteAction = .selectAgent(item)
            },
            onSelectAction: { action in
                pendingCommandPaletteAction = .quickAction(action)
            },
            onSelectMacro: { macro in
                pendingCommandPaletteAction = .insertMacro(macro)
            },
            onSelectHost: { hostEntry in
                pendingCommandPaletteAction = .launchOnHost(hostEntry)
            }
        )
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
        .tint(palette.accent)
    }

    private func artifactsSheet(for target: ArtifactsSheetTarget) -> some View {
        AgentArtifactsView(
            host: target.host,
            workingDirectory: target.workingDirectory,
            agentSlug: target.item?.agentSlug,
            preferredBrainConversationIDs: target.preferredBrainConversationIDs.union(
                resolvedBrainConversationIDs(for: target.item)
            ),
            isEmbeddedInspector: false,
            focusFilePath: target.focusFilePath,
            focusRequestID: target.id,
            targetAgentItemID: target.item?.id ?? (isRegularWorkspace ? selectedSplitItem?.id : remoteControlItem?.id),
            onSendDraftPrompt: { prompt in
                if !isRegularWorkspace,
                   let targetItem = target.item,
                   remoteControlItem?.id != targetItem.id {
                    pendingDraftPromptForPush = prompt
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        remoteControlItem = targetItem
                    }
                }
            }
        )
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
        .tint(palette.accent)
    }

    @ViewBuilder
    private var rootContent: some View {
        if proStore.isProUnlocked {
            if isRegularWorkspace {
                regularWorkspaceSplitView
            } else {
                dashboardList
            }
        } else {
            proPromptView
        }
    }

    @ToolbarContentBuilder
    private var agentsToolbarContent: some ToolbarContent {
        if proStore.isProUnlocked {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Section("Group By") {
                        Button {
                            AppHaptics.impact(.light)
                            groupingModeRaw = AgentInboxGroupingMode.byPriority.rawValue
                        } label: {
                            if groupingMode == .byPriority {
                                Label("Group by Status", systemImage: "checkmark")
                            } else {
                                Text("Group by Status")
                            }
                        }

                        Button {
                            AppHaptics.impact(.light)
                            groupingModeRaw = AgentInboxGroupingMode.byWorkspace.rawValue
                        } label: {
                            if groupingMode == .byWorkspace {
                                Label("Group by Workspace", systemImage: "checkmark")
                            } else {
                                Text("Group by Workspace")
                            }
                        }
                    }

                    Menu {
                        ForEach(AgentInboxFilter.allCases) { filter in
                            let title = filter == .blocked ? "Waiting" : filter.title
                            Button {
                                AppHaptics.impact(.light)
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedFilter = filter
                                }
                            } label: {
                                if selectedFilter == filter {
                                    Label(title, systemImage: "checkmark")
                                } else {
                                    Text(title)
                                }
                            }
                        }
                    } label: {
                        Label(
                            selectedFilter == .all
                                ? "Filter Status"
                                : "Filter: \(selectedFilter == .blocked ? "Waiting" : selectedFilter.title)",
                            systemImage: "line.3.horizontal.decrease.circle"
                        )
                    }

                    Divider()

                    Button {
                        AppHaptics.impact(.light)
                        Task { await scanAllHosts() }
                    } label: {
                        Label("Refresh Now", systemImage: "arrow.clockwise")
                    }
                    .disabled(hosts.isEmpty || isScanning)

                    Button {
                        AppHaptics.impact(.light)
                        autoRefreshEnabled.toggle()
                    } label: {
                        Label(
                            autoRefreshEnabled ? "Pause Auto-Refresh" : "Resume Auto-Refresh (15s)",
                            systemImage: autoRefreshEnabled ? "pause.circle" : "play.circle"
                        )
                    }

                    Divider()

                    Button {
                        AppHaptics.impact(.light)
                        showingCommandPalette = true
                    } label: {
                        Label("Command Palette (⌘⇧P)", systemImage: "command")
                    }

                    Button {
                        AppHaptics.impact(.light)
                        showingMacroManager = true
                    } label: {
                        Label("Prompt Macros", systemImage: "text.quote")
                    }

                    if isRegularWorkspace {
                        Divider()

                        Button {
                            AppHaptics.impact(.light)
                            toggleArtifactsInspectorFromUserAction()
                        } label: {
                            Label(
                                (canShowInlineArtifactsInspector && showArtifactsInspector)
                                    ? "Hide Artifacts Inspector"
                                    : "Show Artifacts Inspector",
                                systemImage: "sidebar.right"
                            )
                        }
                        .disabled(selectedSplitItem == nil)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(palette.proBrandAmber)
                }
                .accessibilityLabel("Agents View Options")

                Button {
                    AppHaptics.impact(.light)
                    launchSheetTarget = LaunchSheetTarget(initialHost: nil)
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(palette.proBrandAmber)
                }
                .accessibilityLabel("Launch AI Agent")
                .disabled(hosts.isEmpty)
            }
        }
    }

    private func pushedRemoteControlDestination(for item: AgentInboxItem) -> some View {
        let currentItem = allInboxItems.first(where: { $0.id == item.id }) ?? item
        let host = resolvedHost(for: currentItem)
        let workingDir = resolvedWorkingDirectory(for: currentItem)
        let openArtifactsAction: ((String) -> Void)? = host.map { resolved in
            { liveDir in
                let effectiveDir = AgentRemotePaneResolver.preferSpecificPath(liveDir, fallback: workingDir)
                updateLiveWorkingDirectory(effectiveDir, for: currentItem.id)
                pushedArtifactsSheetTarget = ArtifactsSheetTarget(
                    host: resolved,
                    workingDirectory: effectiveDir,
                    item: currentItem,
                    preferredBrainConversationIDs: resolvedBrainConversationIDs(for: currentItem),
                    focusFilePath: nil
                )
            }
        }
        let openArtifactFileAction: ((String, String) -> Void)? = host.map { resolved in
            { path, liveDir in
                let effectiveDir = AgentRemotePaneResolver.preferSpecificPath(liveDir, fallback: workingDir)
                updateLiveWorkingDirectory(effectiveDir, for: currentItem.id)
                pushedArtifactsSheetTarget = ArtifactsSheetTarget(
                    host: resolved,
                    workingDirectory: effectiveDir,
                    item: currentItem,
                    preferredBrainConversationIDs: resolvedBrainConversationIDs(for: currentItem)
                        .union(AgentArtifactsHelper.extractBrainConversationIDs(from: path)),
                    focusFilePath: path
                )
            }
        }
        return AgentRemoteControlView(
            item: currentItem,
            host: host,
            theme: theme,
            embeddedInSplitView: false,
            presentationStyle: .pushed,
            initialDraftPrompt: pendingDraftPromptForPush,
            onOpenArtifacts: openArtifactsAction,
            onOpenArtifactFile: openArtifactFileAction,
            onWorkingDirectoryResolved: { liveDir in
                updateLiveWorkingDirectory(liveDir, for: currentItem.id)
            },
            onBrainConversationIDsResolved: { ids in
                updateLiveBrainConversationIDs(ids, for: currentItem.id)
            },
            onStatusSynchronized: { status, previewLines, markedRead in
                handleRemoteControlStatusSynchronized(
                    for: currentItem,
                    status: status,
                    previewLines: previewLines,
                    markedRead: markedRead
                )
            },
            onDismissSessionEnded: {
                remoteControlItem = nil
            },
            onOpenTerminal: {
                openInboxItem(currentItem, forceNewTab: false)
            },
            onKillSession: {
                Task { await killSession(KillTarget(inboxItem: currentItem)) }
            },
            onDidSendAction: {
                Task { await rescanHost(id: currentItem.hostID) }
            }
        )
        .sheet(item: $pushedArtifactsSheetTarget) { target in
            AgentArtifactsView(
                host: target.host,
                workingDirectory: target.workingDirectory,
                agentSlug: target.item?.agentSlug,
                preferredBrainConversationIDs: target.preferredBrainConversationIDs.union(
                    resolvedBrainConversationIDs(for: target.item ?? currentItem)
                ),
                isEmbeddedInspector: false,
                focusFilePath: target.focusFilePath,
                focusRequestID: target.id,
                targetAgentItemID: target.item?.id ?? currentItem.id
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(palette.accent)
        }
    }

    private func handleLaunchSheetDismiss() {
        if let pending = pendingRemoteControlAfterLaunch {
            pendingRemoteControlAfterLaunch = nil
            if isRegularWorkspace {
                newlyLaunchedFallbackItem = pending
                selectedSplitItemID = pending.id
            } else {
                remoteControlItem = pending
            }
        }
    }

    private func launchAgentSheet(for target: LaunchSheetTarget) -> some View {
        LaunchAIAgentSheet(
            initialHost: target.initialHost,
            onTmuxInstalled: { hostID in
                Task { await rescanHost(id: hostID) }
            },
            onLaunchedDetached: { host, context in
                let trimmedLabel = host.label.trimmingCharacters(in: .whitespacesAndNewlines)
                let hostLabel = trimmedLabel.isEmpty ? host.hostname : trimmedLabel
                let item = AgentInboxItem(
                    id: AgentInboxReducer.deduplicationKey(hostID: host.id, sessionName: context.sessionName),
                    hostID: host.id,
                    hostLabel: hostLabel,
                    sessionName: context.sessionName,
                    agentSlug: context.agent.slug,
                    agentName: context.agent.name,
                    agentSymbol: AgentVisuals.agentSymbol(for: context.agent),
                    agentColorToken: context.agent.colorToken,
                    projectSlug: TMuxSessionHelper.projectSlug(from: context.workingDirectory),
                    currentPath: context.workingDirectory,
                    status: .working,
                    previewLines: [],
                    blockedPrompt: nil,
                    lastActivityAt: Date(),
                    source: .remote(isCached: false),
                    isConnected: true
                )
                pendingRemoteControlAfterLaunch = item
                Task { await rescanHost(id: host.id) }
            }
        )
        .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
        .tint(palette.accent)
    }

    private func runAutoPollLoop() async {
        guard Self.shouldRunAutoPoll(
            isProUnlocked: proStore.isProUnlocked,
            autoRefreshEnabled: autoRefreshEnabled,
            scenePhaseIsActive: scenePhase == .active,
            isAppLocked: isAppLocked,
            hostCount: hosts.count
        ) else { return }
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(15))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  Self.shouldRunAutoPoll(
                      isProUnlocked: proStore.isProUnlocked,
                      autoRefreshEnabled: autoRefreshEnabled,
                      scenePhaseIsActive: scenePhase == .active,
                      isAppLocked: isAppLocked,
                      hostCount: hosts.count
                  ) else { return }
            guard !isScanning, !isBackgroundPolling, dispatchingActions.isEmpty, killingSessionIDs.isEmpty else { continue }
            await scanAllHosts(silent: true)
        }
    }

    @ViewBuilder
    private var workspaceKeyboardShortcuts: some View {
        if proStore.isProUnlocked {
            ZStack {
                SessionShortcutButton(
                    "Toggle Artifacts Inspector",
                    key: "i",
                    modifiers: [.command, .option]
                ) {
                    AppHaptics.impact(.light)
                    toggleArtifactsInspectorFromUserAction()
                }

                SessionShortcutButton(
                    "Command Palette",
                    key: "p",
                    modifiers: [.command, .shift]
                ) {
                    AppHaptics.impact(.light)
                    showingCommandPalette.toggle()
                }

                #if targetEnvironment(macCatalyst)
                SessionShortcutButton(
                    "Launch New Agent",
                    key: "n",
                    modifiers: [.command, .shift]
                ) {
                    guard !hosts.isEmpty else { return }
                    AppHaptics.impact(.light)
                    launchSheetTarget = LaunchSheetTarget(initialHost: nil)
                }
                #else
                SessionShortcutButton(
                    "Launch New Agent",
                    key: "n",
                    modifiers: .command
                ) {
                    guard !hosts.isEmpty else { return }
                    AppHaptics.impact(.light)
                    launchSheetTarget = LaunchSheetTarget(initialHost: nil)
                }
                #endif
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func toggleArtifactsInspectorFromUserAction() {
        if isRegularWorkspace {
            if canShowInlineArtifactsInspector {
                withAnimation(.easeInOut(duration: 0.2)) {
                    let nextVisible = !showArtifactsInspector
                    if !nextVisible {
                        focusedArtifactFilePath = nil
                    }
                    showArtifactsInspector = nextVisible
                }
            } else if artifactsSheetTarget != nil {
                artifactsSheetTarget = nil
            } else if let selected = selectedSplitItem ?? allInboxItems.first,
                      let host = resolvedHost(for: selected) {
                artifactsSheetTarget = ArtifactsSheetTarget(
                    host: host,
                    workingDirectory: resolvedWorkingDirectory(for: selected),
                    item: selected,
                    preferredBrainConversationIDs: resolvedBrainConversationIDs(for: selected),
                    focusFilePath: nil
                )
            }
        } else if let current = remoteControlItem,
                  let host = resolvedHost(for: current) {
            if pushedArtifactsSheetTarget != nil {
                pushedArtifactsSheetTarget = nil
            } else {
                pushedArtifactsSheetTarget = ArtifactsSheetTarget(
                    host: host,
                    workingDirectory: resolvedWorkingDirectory(for: current),
                    item: current,
                    preferredBrainConversationIDs: resolvedBrainConversationIDs(for: current)
                )
            }
        } else if let current = allInboxItems.first,
                  let host = resolvedHost(for: current) {
            if artifactsSheetTarget != nil {
                artifactsSheetTarget = nil
            } else {
                artifactsSheetTarget = ArtifactsSheetTarget(
                    host: host,
                    workingDirectory: resolvedWorkingDirectory(for: current),
                    item: current,
                    preferredBrainConversationIDs: resolvedBrainConversationIDs(for: current)
                )
            }
        }
    }

    private var regularWorkspaceSplitView: some View {
        GeometryReader { geometry in
            let metrics = RegularSplitLayoutMetrics.resolve(
                availableWidth: geometry.size.width,
                wantsInspector: showArtifactsInspector
            )
            let canShowInlineHere = geometry.size.width >= RegularSplitLayoutMetrics.inlineInspectorMinWidth

            HStack(spacing: 0) {
                dashboardList
                    .scrollContentBackground(.hidden)
                    .background(sidebarSurface)
                    .frame(width: metrics.sidebarWidth)
                    .frame(maxHeight: .infinity)

                Rectangle()
                    .fill(palette.hairline)
                    .frame(width: 0.5)

                Group {
                    if let selected = selectedSplitItem {
                        let host = resolvedHost(for: selected)
                        AgentRemoteControlView(
                            item: selected,
                            host: host,
                            theme: theme,
                            embeddedInSplitView: true,
                            presentationStyle: .splitPane,
                            onOpenArtifacts: host.map { resolved in
                                { liveDir in
                                    let effectiveDir = AgentRemotePaneResolver.preferSpecificPath(
                                        liveDir,
                                        fallback: resolvedWorkingDirectory(for: selected)
                                    )
                                    updateLiveWorkingDirectory(effectiveDir, for: selected.id)
                                    if canShowInlineHere {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            let nextVisible = !showArtifactsInspector
                                            if !nextVisible {
                                                focusedArtifactFilePath = nil
                                            }
                                            showArtifactsInspector = nextVisible
                                        }
                                    } else {
                                        artifactsSheetTarget = ArtifactsSheetTarget(
                                            host: resolved,
                                            workingDirectory: effectiveDir,
                                            item: selected,
                                            preferredBrainConversationIDs: resolvedBrainConversationIDs(for: selected),
                                            focusFilePath: nil
                                        )
                                    }
                                }
                            },
                            onOpenArtifactFile: host.map { resolved in
                                { path, liveDir in
                                    let effectiveDir = AgentRemotePaneResolver.preferSpecificPath(
                                        liveDir,
                                        fallback: resolvedWorkingDirectory(for: selected)
                                    )
                                    updateLiveWorkingDirectory(effectiveDir, for: selected.id)
                                    let extraIDs = AgentArtifactsHelper.extractBrainConversationIDs(from: path)
                                    if !extraIDs.isEmpty {
                                        updateLiveBrainConversationIDs(extraIDs, for: selected.id)
                                    }
                                    if canShowInlineHere {
                                        focusedArtifactFilePath = path
                                        focusArtifactRequestID = UUID()
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            showArtifactsInspector = true
                                        }
                                    } else {
                                        artifactsSheetTarget = ArtifactsSheetTarget(
                                            host: resolved,
                                            workingDirectory: effectiveDir,
                                            item: selected,
                                            preferredBrainConversationIDs: resolvedBrainConversationIDs(for: selected)
                                                .union(extraIDs),
                                            focusFilePath: path
                                        )
                                    }
                                }
                            },
                            onWorkingDirectoryResolved: { liveDir in
                                updateLiveWorkingDirectory(liveDir, for: selected.id)
                            },
                            onBrainConversationIDsResolved: { ids in
                                updateLiveBrainConversationIDs(ids, for: selected.id)
                            },
                            onStatusSynchronized: { status, previewLines, markedRead in
                                handleRemoteControlStatusSynchronized(
                                    for: selected,
                                    status: status,
                                    previewLines: previewLines,
                                    markedRead: markedRead
                                )
                            },
                            onDismissSessionEnded: {
                                handleSessionEndedDismiss(for: selected)
                            },
                            onOpenTerminal: {
                                openInboxItem(selected, forceNewTab: false)
                            },
                            onKillSession: {
                                Task { await killSession(KillTarget(inboxItem: selected)) }
                            },
                            onDidSendAction: {
                                Task { await rescanHost(id: selected.hostID) }
                            }
                        )
                        .id(selected.id)
                    } else {
                        splitWorkspaceEmptyState
                    }
                }
                .frame(
                    minWidth: min(
                        RegularSplitLayoutMetrics.minimumCenterWidth,
                        max(0, geometry.size.width - metrics.sidebarWidth - 1)
                    ),
                    maxWidth: .infinity,
                    maxHeight: .infinity
                )

                if metrics.showsInlineInspector,
                   let selected = selectedSplitItem,
                   let host = resolvedHost(for: selected) {
                    let workingDir = resolvedWorkingDirectory(for: selected)

                    Rectangle()
                        .fill(palette.hairline)
                        .frame(width: 0.5)

                    AgentArtifactsView(
                        host: host,
                        workingDirectory: workingDir,
                        agentSlug: selected.agentSlug,
                        preferredBrainConversationIDs: resolvedBrainConversationIDs(for: selected),
                        isEmbeddedInspector: true,
                        focusFilePath: focusedArtifactFilePath,
                        focusRequestID: focusArtifactRequestID,
                        targetAgentItemID: selected.id
                    )
                    .id("\(host.id.uuidString)::\(workingDir)::\(selected.agentSlug)")
                    .frame(width: metrics.inspectorWidth)
                    .frame(maxHeight: .infinity)
                    .background(inspectorSurface)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: metrics.showsInlineInspector)
            .onAppear {
                regularWorkspaceWidth = geometry.size.width
            }
            .onChange(of: geometry.size.width) { _, newWidth in
                regularWorkspaceWidth = newWidth
            }
        }
    }

    private var splitWorkspaceEmptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: hosts.isEmpty ? "server.rack" : "sparkles")
                .font(.system(size: 38, weight: .medium))
                .foregroundStyle(hosts.isEmpty ? Color.secondary : palette.proBrandAmber)

            VStack(spacing: 6) {
                Text(hosts.isEmpty ? "No Saved Hosts" : (allInboxItems.isEmpty ? "No Active AI Agents" : "Select an Agent"))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)

                Text(
                    hosts.isEmpty
                        ? "Add an SSH host in the Hosts tab to launch and control remote AI agents."
                        : "Pick an agent from the inbox or launch a new Claude Code, Codex, Aider, or OpenCode session."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            }

            if !hosts.isEmpty {
                Button {
                    AppHaptics.impact(.light)
                    launchSheetTarget = LaunchSheetTarget(initialHost: nil)
                } label: {
                    Label("Launch Agent", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.proBrandAmber)
                .foregroundStyle(palette.proBrandAmberButtonInk)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.backgroundColor)
    }

    private var calmSearchBar: some View {
        let p3 = P3PhosphorPalette(isDark: palette.isDark)
        let borderColor: Color = isSearchFocused
            ? palette.proBrandAmber.opacity(0.65)
            : (palette.isDark
                ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
                : palette.borderSubtle)
        let fillColor: Color = palette.isDark ? p3.machinedGraphite : palette.inputFill
        let iconColor: Color = palette.isDark
            ? Color(red: 0x94 / 255.0, green: 0xA3 / 255.0, blue: 0xB8 / 255.0).opacity(0.8)
            : .secondary

        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)

            TextField(
                "Search agents or jump to session…",
                text: $searchText
            )
            .font(.subheadline)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .focused($isSearchFocused)
            .submitLabel(.search)

            if !searchText.isEmpty {
                Button {
                    AppHaptics.impact(.light)
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            } else if isScanning {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel("Syncing remote tmux sessions")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(fillColor, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }

    private var dashboardList: some View {
        let hasDisplayedInboxItems = !pinnedInboxItems.isEmpty
            || (groupingMode == .byPriority ? !inboxSections.isEmpty : !workspaceGroups.isEmpty)
        let hasAnySearchableContent = !allInboxItems.isEmpty
            || !plainLiveSessions.isEmpty
            || !otherTmuxSessions.isEmpty
            || !searchText.isEmpty
        let rowHorizontalInset: CGFloat = isRegularWorkspace ? 10 : 16

        return List {
            if hasAnySearchableContent {
                Section {
                    calmSearchBar
                        .listRowInsets(EdgeInsets(
                            top: 4,
                            leading: rowHorizontalInset,
                            bottom: 6,
                            trailing: rowHorizontalInset
                        ))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .listSectionSeparator(.hidden)
            }

            if !pinnedInboxItems.isEmpty {
                let items = pinnedInboxItems
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        inboxCardRow(
                            item,
                            position: AgentInboxRowPosition.forIndex(index, count: items.count)
                        )
                    }
                } header: {
                    HStack(spacing: 5) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.proBrandAmber.opacity(0.9))
                            .accessibilityHidden(true)
                        calmSectionTitle("PINNED")
                        if isScanning {
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }
                }
                .listSectionSeparator(.hidden)
            }

            switch groupingMode {
            case .byPriority:
                ForEach(inboxSections) { section in
                    let items = section.items
                    Section {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            inboxCardRow(
                                item,
                                position: AgentInboxRowPosition.forIndex(index, count: items.count)
                            )
                        }
                    } header: {
                        inboxSectionHeader(section)
                    }
                    .listSectionSeparator(.hidden)
                }

            case .byWorkspace:
                ForEach(workspaceGroups) { group in
                    let isCollapsed = collapsedWorkspaces.contains(group.id)
                    let items = group.items
                    Section {
                        if !isCollapsed {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                inboxCardRow(
                                    item,
                                    position: AgentInboxRowPosition.forIndex(index, count: items.count)
                                )
                            }
                        }
                    } header: {
                        workspaceSectionHeader(group, isCollapsed: isCollapsed)
                    }
                    .listSectionSeparator(.hidden)
                }
            }

            if !allInboxItems.isEmpty
                && !hasDisplayedInboxItems
                && filteredPlainLiveSessions.isEmpty
                && filteredOtherTmuxSessions.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        if !trimmedSearchQuery.isEmpty {
                            Text("No agents or sessions matching \"\(trimmedSearchQuery)\".")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("Clear Search") {
                                AppHaptics.impact(.light)
                                searchText = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(palette.proBrandAmber)
                        } else {
                            Text("No \(selectedFilter == .blocked ? "waiting" : selectedFilter.title.lowercased()) agents right now.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("Show All") {
                                AppHaptics.impact(.light)
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedFilter = .all
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(palette.proBrandAmber)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .padding(.horizontal, 14)
                    .background(
                        AgentInboxGroupedRowBackground(
                            position: .single,
                            theme: theme,
                            dividerLeadingInset: 16
                        )
                    )
                    .listRowInsets(EdgeInsets(top: 0, leading: rowHorizontalInset, bottom: 0, trailing: rowHorizontalInset))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                .listSectionSeparator(.hidden)
            }

            if !filteredPlainLiveSessions.isEmpty {
                let items = filteredPlainLiveSessions
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, live in
                        liveSessionRow(live)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                AgentInboxGroupedRowBackground(
                                    position: AgentInboxRowPosition.forIndex(index, count: items.count),
                                    theme: theme,
                                    dividerLeadingInset: 60
                                )
                            )
                            .listRowInsets(EdgeInsets(top: 0, leading: rowHorizontalInset, bottom: 0, trailing: rowHorizontalInset))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                } header: {
                    calmSectionTitle("LIVE TERMINALS")
                }
                .listSectionSeparator(.hidden)
            }

            if !filteredOtherTmuxSessions.isEmpty {
                let items = filteredOtherTmuxSessions
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        otherTmuxSessionRow(item)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                AgentInboxGroupedRowBackground(
                                    position: AgentInboxRowPosition.forIndex(index, count: items.count),
                                    theme: theme,
                                    dividerLeadingInset: 60
                                )
                            )
                            .listRowInsets(EdgeInsets(top: 0, leading: rowHorizontalInset, bottom: 0, trailing: rowHorizontalInset))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                } header: {
                    sectionHeader("OTHER TMUX SESSIONS", showSpinner: isScanning && allInboxItems.isEmpty)
                } footer: {
                    if hostScanIssues.isEmpty {
                        Text("Tap to attach in a terminal tab, or swipe to kill a session.")
                    }
                }
                .listSectionSeparator(.hidden)
            }

            if !hostScanIssues.isEmpty && trimmedSearchQuery.isEmpty {
                let items = hostScanIssues
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, outcome in
                        hostScanStatusRow(outcome)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                AgentInboxGroupedRowBackground(
                                    position: AgentInboxRowPosition.forIndex(index, count: items.count),
                                    theme: theme,
                                    dividerLeadingInset: 56
                                )
                            )
                            .listRowInsets(EdgeInsets(top: 0, leading: rowHorizontalInset, bottom: 0, trailing: rowHorizontalInset))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                } header: {
                    sectionHeader(
                        "HOST SCAN STATUS",
                        showSpinner: isScanning && allInboxItems.isEmpty && otherTmuxSessions.isEmpty
                    )
                } footer: {
                    #if targetEnvironment(macCatalyst)
                    Text(Self.hostScanFooterText(isMacCatalyst: true))
                    #else
                    Text(Self.hostScanFooterText(isMacCatalyst: false))
                    #endif
                }
                .listSectionSeparator(.hidden)
            }
        }
        .listStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(palette.isDark ? P3PhosphorPalette.dark.smokedCarbon : sidebarSurface)
        .refreshable {
            await scanAllHosts()
        }
        .overlay {
            if allInboxItems.isEmpty && plainLiveSessions.isEmpty && otherTmuxSessions.isEmpty && hostScanIssues.isEmpty && !isScanning {
                if isRegularWorkspace {
                    VStack(spacing: 8) {
                        Image(systemName: hosts.isEmpty ? "server.rack" : "tray")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text(hosts.isEmpty ? "No Saved Hosts" : "Inbox Empty")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(20)
                } else if hosts.isEmpty {
                    ContentUnavailableView(
                        "No Saved Hosts",
                        systemImage: "server.rack",
                        description: Text("Add an SSH host in the Hosts tab to launch and discover remote AI agents.")
                    )
                } else if hasScannedOnce {
                    ContentUnavailableView {
                        Label("No Active AI Sessions", systemImage: "sparkles")
                    } description: {
                        Text("Launch Claude Code, Antigravity, Codex, Aider, OpenCode, or a custom CLI in a persistent tmux session.")
                    } actions: {
                        Button {
                            AppHaptics.impact(.light)
                            launchSheetTarget = LaunchSheetTarget(initialHost: nil)
                        } label: {
                            Label("Launch AI Agent", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.proBrandAmber)
                    }
                }
            }
        }
    }

    private func calmSectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(
                palette.isDark
                    ? Color(red: 0x8B / 255.0, green: 0x95 / 255.0, blue: 0xA5 / 255.0)
                    : .secondary
            )
            .textCase(nil)
    }

    private func inboxSectionHeader(_ section: AgentInboxSection) -> some View {
        let title: String = switch section.status {
        case .blocked: "WAITING"
        case .working: "WORKING"
        case .done: "DONE"
        case .idle: "IDLE"
        }

        return HStack(spacing: 6) {
            calmSectionTitle(title)
            if isScanning && pinnedInboxItems.isEmpty && section.status == inboxSections.first?.status {
                ProgressView()
                    .controlSize(.mini)
            }
        }
    }

    private func workspaceSectionHeader(_ group: AgentWorkspaceGroup, isCollapsed: Bool) -> some View {
        let folderTint: Color = {
            if group.blockedCount > 0 { return palette.proBrandAmber }
            if group.workingCount > 0 { return palette.healthy }
            if group.doneCount > 0 { return doneBlue }
            return palette.neutral
        }()

        let eligibleBlocked = AgentWorkspaceBatchPlanner.approveBlockedTargets(in: group.items)
        let eligibleBroadcast = AgentWorkspaceBatchPlanner.broadcastTargets(in: group.items)
        let isRunningBatch = batchActionWorkspaceIDs.contains(group.id)

        return HStack(spacing: 8) {
            Button {
                AppHaptics.impact(.light)
                withAnimation(.easeInOut(duration: 0.18)) {
                    if isCollapsed {
                        collapsedWorkspaces.remove(group.id)
                    } else {
                        collapsedWorkspaces.insert(group.id)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                        .accessibilityHidden(true)

                    Image(systemName: "folder.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(folderTint)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let subtitle = group.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Spacer(minLength: 6)

                    HStack(spacing: 4) {
                        if group.blockedCount > 0 {
                            workspaceStatusPill("\(group.blockedCount) Waiting", tint: palette.proBrandAmber)
                        }
                        if group.workingCount > 0 {
                            workspaceStatusPill("\(group.workingCount) Working", tint: palette.healthy)
                        }
                        if group.doneCount > 0 {
                            workspaceStatusPill("\(group.doneCount) Done", tint: doneBlue)
                        }
                        if group.blockedCount == 0 && group.workingCount == 0 && group.doneCount == 0 && group.idleCount > 0 {
                            workspaceStatusPill("\(group.idleCount) Idle", tint: palette.neutral)
                        }
                    }
                }
                .textCase(nil)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(group.title) workspace, \(group.items.count) sessions, \(isCollapsed ? "collapsed" : "expanded")")

            if !group.items.isEmpty {
                if isRunningBatch {
                    ProgressView()
                        .controlSize(.mini)
                        .padding(.horizontal, 4)
                } else {
                    Menu {
                        if group.blockedCount > 0, !eligibleBlocked.isEmpty {
                            Button {
                                AppHaptics.impact(.medium)
                                Task { await approveAllBlocked(in: group) }
                            } label: {
                                Label("Approve All Waiting (\(eligibleBlocked.count))", systemImage: "checkmark.circle.fill")
                            }
                        }

                        Button {
                            AppHaptics.impact(.light)
                            broadcastWorkspaceGroup = group
                        } label: {
                            Label("Broadcast Prompt…", systemImage: "paperplane")
                        }
                        .disabled(eligibleBroadcast.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 28, minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .textCase(nil)
                    .disabled(eligibleBroadcast.isEmpty)
                    .accessibilityLabel("Workspace actions for \(group.title)")
                }
            }
        }
    }

    private func workspaceStatusPill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(palette.pillFill(for: tint), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(tint.opacity(0.35), lineWidth: 0.75)
            )
            .fixedSize(horizontal: true, vertical: false)
    }

    private func togglePin(for item: AgentInboxItem) {
        AppHaptics.impact(.light)
        let key = AgentPinnedSessionsStore.sessionKey(for: item)
        withAnimation(.easeInOut(duration: 0.18)) {
            pinnedSessionKeys = AgentPinnedSessionsStore.togglePin(key: key)
        }
    }

    private func inboxCardRow(_ item: AgentInboxItem, position: AgentInboxRowPosition) -> some View {
        let isKilling = killingSessionIDs.contains(item.id)
        let isPinned = AgentPinnedSessionsStore.isPinned(item, in: pinnedSessionKeys)
        let host = resolvedHost(for: item)

        return AgentInboxCardView(
            item: item,
            theme: theme,
            activeAction: dispatchingActions[item.id],
            position: position,
            onOpen: {
                openRemoteControl(item)
            },
            isSelected: isRegularWorkspace && selectedSplitItem?.id == item.id,
            isPinned: isPinned
        )
        .opacity(isKilling ? 0.55 : 1.0)
        .overlay(alignment: .center) {
            if isKilling {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Killing…")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .allowsHitTesting(!isKilling)
        .listRowInsets(EdgeInsets(
            top: 0,
            leading: isRegularWorkspace ? 10 : 16,
            bottom: 0,
            trailing: isRegularWorkspace ? 10 : 16
        ))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .contextMenu {
            Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin.fill") {
                togglePin(for: item)
            }
            Divider()
            Button("Open Control", systemImage: "slider.horizontal.3") {
                AppHaptics.impact(.light)
                openRemoteControl(item)
            }
            Button(item.isCached ? "Reattach Terminal" : "Open Terminal", systemImage: "terminal") {
                AppHaptics.impact(.light)
                openInboxItem(item, forceNewTab: !item.isLive)
            }
            if let host {
                Button("Artifacts", systemImage: "doc.text.magnifyingglass") {
                    AppHaptics.impact(.light)
                    openArtifacts(for: item, host: host)
                }
            }
            if item.status == .blocked {
                Divider()
                Button("Approve", systemImage: "checkmark.circle.fill") {
                    AppHaptics.impact(.medium)
                    Task { await performQuickAction(.approve, on: item) }
                }
                Button("Deny", systemImage: "xmark.circle.fill") {
                    AppHaptics.impact(.light)
                    Task { await performQuickAction(.deny, on: item) }
                }
                Button("Reply…", systemImage: "text.bubble") {
                    AppHaptics.impact(.light)
                    replyTarget = item
                }
            }
            if item.status == .done {
                Button("Mark Read", systemImage: "checkmark.circle") {
                    markInboxItemRead(item)
                }
            }
            Divider()
            if item.isCached {
                Button("Forget", systemImage: "trash", role: .destructive) {
                    forgetCachedSession(hostID: item.hostID, sessionName: item.sessionName, id: item.id)
                }
            } else {
                Button("Close / Kill Session", systemImage: "xmark.octagon", role: .destructive) {
                    killingTarget = KillTarget(inboxItem: item)
                }
                .disabled(isKilling)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if item.isCached {
                Button(role: .destructive) {
                    forgetCachedSession(hostID: item.hostID, sessionName: item.sessionName, id: item.id)
                } label: {
                    Label("Forget", systemImage: "trash")
                }
            } else {
                Button(role: .destructive) {
                    killingTarget = KillTarget(inboxItem: item)
                } label: {
                    Label("Kill", systemImage: "trash")
                }
                .disabled(isKilling)
            }

            if let host {
                Button {
                    AppHaptics.impact(.light)
                    openArtifacts(for: item, host: host)
                } label: {
                    Label("Artifacts", systemImage: "doc.text.magnifyingglass")
                }
                .tint(doneBlue)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                togglePin(for: item)
            } label: {
                Label(
                    isPinned ? "Unpin" : "Pin",
                    systemImage: isPinned ? "pin.slash" : "pin.fill"
                )
            }
            .tint(palette.proBrandAmber)

            Button {
                AppHaptics.impact(.light)
                openInboxItem(item, forceNewTab: false)
            } label: {
                Label(item.isCached ? "Reattach" : "Terminal", systemImage: "terminal")
            }
            .tint(palette.healthy)

            if item.status == .done {
                Button {
                    markInboxItemRead(item)
                } label: {
                    Label("Mark Read", systemImage: "checkmark.circle")
                }
                .tint(doneBlue)
            }
        }
    }

    private func openArtifacts(for item: AgentInboxItem, host: Host) {
        focusedArtifactFilePath = nil
        if isRegularWorkspace {
            newlyLaunchedFallbackItem = item
            selectedSplitItemID = item.id
            if canShowInlineArtifactsInspector {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showArtifactsInspector = true
                }
            } else {
                artifactsSheetTarget = ArtifactsSheetTarget(
                    host: host,
                    workingDirectory: resolvedWorkingDirectory(for: item),
                    item: item,
                    preferredBrainConversationIDs: resolvedBrainConversationIDs(for: item)
                )
            }
        } else {
            artifactsSheetTarget = ArtifactsSheetTarget(
                host: host,
                workingDirectory: resolvedWorkingDirectory(for: item),
                item: item,
                preferredBrainConversationIDs: resolvedBrainConversationIDs(for: item)
            )
        }
    }

    private func markInboxItemRead(_ item: AgentInboxItem, haptic: Bool = true) {
        let snippet = Self.previewSnippet(from: item.previewLines)
        let hash = AISessionCacheStore.previewHash(for: snippet)
        let now = Date()

        localReadState[item.id] = (acknowledgedAt: now, lastPreviewHash: hash)
        AISessionCacheStore.markAcknowledged(
            hostID: item.hostID,
            sessionName: item.sessionName,
            previewSnippet: snippet,
            at: now,
            defaults: sessionManager.cacheDefaults
        )

        if let index = remoteSessions.firstIndex(where: { $0.id == item.id }) {
            remoteSessions[index].acknowledgedAt = now
            remoteSessions[index].lastPreviewHash = hash
            remoteSessions[index].inboxStatus = AgentInboxReducer.effectiveStatus(
                rawStatus: remoteSessions[index].inboxStatus,
                acknowledgedAt: now,
                previewSnippet: Self.previewSnippet(from: remoteSessions[index].previewLines),
                lastPreviewHash: hash
            )
            remoteSessions = Self.sortedSessions(remoteSessions)
        }

        sessionManager.noteCacheChanged()
        if haptic {
            AppHaptics.impact(.light)
        }
    }

    private func openRemoteControl(_ item: AgentInboxItem) {
        if item.status == .done {
            markInboxItemRead(item, haptic: false)
        }
        if isRegularWorkspace {
            newlyLaunchedFallbackItem = item
            selectedSplitItemID = item.id
        } else {
            remoteControlItem = item
        }
    }

    private func openInboxItem(_ item: AgentInboxItem, forceNewTab: Bool) {
        if item.status == .done {
            markInboxItemRead(item, haptic: false)
        }
        if let liveID = item.liveSessionID {
            openSessionTab(liveID)
            return
        }
        if let remoteMatch = aiSessions.first(where: { $0.id == item.id }) {
            attach(remoteMatch, forceNewTab: forceNewTab)
            return
        }
        if item.agentSlug.isEmpty,
           let otherMatch = otherTmuxSessions.first(where: { $0.id == item.id }) {
            attachGeneralSession(otherMatch)
            return
        }
        guard let host = hosts.first(where: { $0.id == item.hostID }) else { return }
        let descriptor = AgentVisuals.agentDescriptor(forSlug: item.agentSlug)
        let context = AIAgentLaunchContext(
            agent: descriptor,
            sessionName: item.sessionName,
            workingDirectory: item.currentPath ?? "~",
            hostID: host.id
        )
        let command = TMuxSessionHelper.attachCommand(sessionName: item.sessionName)
        launchAIAgent?(host, context, command)
    }

    private func performQuickAction(
        _ action: AgentInboxQuickAction,
        on item: AgentInboxItem,
        replyText: String? = nil
    ) async {
        guard dispatchingActions[item.id] == nil else { return }
        dispatchingActions[item.id] = action
        defer { dispatchingActions.removeValue(forKey: item.id) }

        let hasSavedHost = hosts.contains(where: { $0.id == item.hostID })

        // Fast path ONLY for non-tmux-backed live sessions (or ephemeral hosts without a saved Host);
        // tmux-backed sessions always verify delivery via `AgentAuthHelper.exec` to survive half-open sockets.
        if let liveID = item.liveSessionID,
           let live = sessionManager.session(id: liveID),
           live.connectionStatus == .connected,
           (!hasSavedHost || !live.isTmuxBacked)
        {
            guard await live.session.probe(timeout: .seconds(3)) else {
                AppHaptics.notify(.error)
                killError = "Connection to \(item.hostLabel) was lost."
                return
            }
            switch action {
            case .approve:
                live.sendQuickAction(Array("y\r".utf8))
            case .deny:
                live.sendQuickAction(Array("n\r".utf8))
            case .reply:
                let text = (replyText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                let payload = TMuxSessionHelper.bracketedPastePayload(for: text, submit: true)
                live.bridge.send(Array(payload))
            }
            AppHaptics.notify(.success)
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await rescanHost(id: item.hostID)
            return
        }

        // Remote tmux path: dispatch safely via `tmux send-keys` over SSH.
        guard let host = hosts.first(where: { $0.id == item.hostID }) else { return }
        let command: String
        switch action {
        case .approve:
            command = TMuxSessionHelper.sendKeysCommand(sessionName: item.sessionName, text: "y", pressEnter: true)
        case .deny:
            command = TMuxSessionHelper.sendKeysCommand(sessionName: item.sessionName, text: "n", pressEnter: true)
        case .reply:
            let text = (replyText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            command = TMuxSessionHelper.sendKeysCommand(sessionName: item.sessionName, text: text, pressEnter: true)
        }

        let target = AgentHostTarget(host: host, sessionManager: sessionManager, allHosts: hosts)
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(8))
            guard result.exitCode == 0 else {
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = !stderr.isEmpty
                    ? stderr
                    : (!stdout.isEmpty ? stdout : "Failed to send input (exit code \(result.exitCode)).")
                AppHaptics.notify(.error)
                killError = detail
                return
            }
            AppHaptics.notify(.success)
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await rescanHost(id: item.hostID)
        } catch {
            AppHaptics.notify(.error)
            killError = error.localizedDescription
        }
    }

    private func drainPendingNotificationActions() {
        let queued = AgentNotificationManager.shared.consumePendingNotificationActions()
        for action in queued {
            Task { await handleAgentNotificationAction(action) }
        }
    }

    private func handleAgentNotificationAction(_ action: AgentNotificationAction) async {
        let textToSend: String
        switch action.kind {
        case .approve:
            textToSend = "y"
        case .reply(let replyText):
            let trimmed = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            textToSend = trimmed
        }

        guard let host = hosts.first(where: { $0.id == action.hostID }) else { return }
        let command = TMuxSessionHelper.sendKeysCommand(
            sessionName: action.sessionName,
            text: textToSend,
            pressEnter: true
        )
        let target = AgentHostTarget(host: host, sessionManager: sessionManager, allHosts: hosts)
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(8))
            guard result.exitCode == 0 else {
                AppHaptics.notify(.error)
                return
            }
            AppHaptics.notify(.success)
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await rescanHost(id: action.hostID)
        } catch {
            AppHaptics.notify(.error)
        }
    }

    private func handleCommandPaletteDismiss() {
        guard let pending = pendingCommandPaletteAction else { return }
        pendingCommandPaletteAction = nil
        switch pending {
        case .selectAgent(let item):
            jumpToAgentFromPalette(item)
        case .quickAction(let action):
            handleCommandPaletteAction(action)
        case .insertMacro(let macro):
            insertMacroIntoActiveAgent(macro)
        case .launchOnHost(let hostEntry):
            if let host = hosts.first(where: { $0.id == hostEntry.id }) {
                launchSheetTarget = LaunchSheetTarget(initialHost: host)
            }
        }
    }

    private func jumpToAgentFromPalette(_ item: AgentInboxItem) {
        if isRegularWorkspace {
            selectedSplitItemID = item.id
        } else {
            pendingDraftPromptForPush = ""
            remoteControlItem = item
        }
    }

    private func handleCommandPaletteAction(_ action: AgentCommandPaletteQuickAction) {
        switch action {
        case .launchNewAgent:
            guard !hosts.isEmpty else { return }
            launchSheetTarget = LaunchSheetTarget(initialHost: nil)
        case .toggleArtifactsInspector:
            toggleArtifactsInspectorFromUserAction()
        case .refreshAllHosts:
            guard !hosts.isEmpty, !isScanning else { return }
            Task { await scanAllHosts() }
        case .managePromptMacros:
            showingMacroManager = true
        }
    }

    private func insertMacroIntoActiveAgent(_ macro: AgentPromptMacro) {
        let targetItem: AgentInboxItem? = isRegularWorkspace
            ? (selectedSplitItem ?? allInboxItems.first)
            : (remoteControlItem ?? allInboxItems.first)
        guard let targetItem else { return }

        if isRegularWorkspace {
            selectedSplitItemID = targetItem.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                NotificationCenter.default.post(
                    name: .termInsertAgentDraftPrompt,
                    object: nil,
                    userInfo: [
                        "itemID": targetItem.id,
                        "prompt": macro.prompt,
                    ]
                )
            }
        } else {
            pendingDraftPromptForPush = macro.prompt
            if remoteControlItem?.id == targetItem.id {
                NotificationCenter.default.post(
                    name: .termInsertAgentDraftPrompt,
                    object: nil,
                    userInfo: [
                        "itemID": targetItem.id,
                        "prompt": macro.prompt,
                    ]
                )
            } else {
                remoteControlItem = targetItem
            }
        }
    }

    private func approveAllBlocked(in group: AgentWorkspaceGroup) async {
        let targets = AgentWorkspaceBatchPlanner.approveBlockedTargets(in: group.items)
        guard !targets.isEmpty, !batchActionWorkspaceIDs.contains(group.id) else { return }

        batchActionWorkspaceIDs.insert(group.id)
        defer { batchActionWorkspaceIDs.remove(group.id) }

        var firstError: String?
        var succeededCount = 0

        for item in targets {
            guard !Task.isCancelled else { return }
            if let error = await dispatchWorkspaceText("y", to: item) {
                if firstError == nil {
                    firstError = error
                }
            } else {
                succeededCount += 1
            }
        }

        if let firstError, succeededCount == 0 {
            AppHaptics.notify(.error)
            killError = firstError
            return
        }

        AppHaptics.notify(.success)
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        for hostID in AgentWorkspaceBatchPlanner.uniqueHostIDs(for: targets) {
            await rescanHost(id: hostID)
        }
    }

    private func broadcastPrompt(_ prompt: String, in group: AgentWorkspaceGroup) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let targets = AgentWorkspaceBatchPlanner.broadcastTargets(in: group.items)
        guard !trimmed.isEmpty, !targets.isEmpty, !batchActionWorkspaceIDs.contains(group.id) else { return }

        batchActionWorkspaceIDs.insert(group.id)
        defer { batchActionWorkspaceIDs.remove(group.id) }

        var firstError: String?
        var succeededCount = 0

        for item in targets {
            guard !Task.isCancelled else { return }
            if let error = await dispatchWorkspaceText(trimmed, to: item) {
                if firstError == nil {
                    firstError = error
                }
            } else {
                succeededCount += 1
            }
        }

        if let firstError, succeededCount == 0 {
            AppHaptics.notify(.error)
            killError = firstError
            return
        }

        AppHaptics.notify(.success)
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        for hostID in AgentWorkspaceBatchPlanner.uniqueHostIDs(for: targets) {
            await rescanHost(id: hostID)
        }
    }

    private func dispatchWorkspaceText(_ text: String, to item: AgentInboxItem) async -> String? {
        let hasSavedHost = hosts.contains(where: { $0.id == item.hostID })
        if let liveID = item.liveSessionID,
           let live = sessionManager.session(id: liveID),
           live.connectionStatus == .connected,
           (!hasSavedHost || !live.isTmuxBacked)
        {
            guard await live.session.probe(timeout: .seconds(3)) else {
                return "Connection to \(item.hostLabel) was lost."
            }
            if text == "y" {
                live.sendQuickAction(Array("y\r".utf8))
            } else {
                let payload = TMuxSessionHelper.bracketedPastePayload(for: text, submit: true)
                live.bridge.send(Array(payload))
            }
            return nil
        }

        guard let host = hosts.first(where: { $0.id == item.hostID }) else {
            return "Host unavailable for \(item.displayTitle)."
        }

        let target = AgentHostTarget(host: host, sessionManager: sessionManager, allHosts: hosts)
        let command = TMuxSessionHelper.sendKeysCommand(sessionName: item.sessionName, text: text, pressEnter: true)
        do {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(8))
            guard result.exitCode == 0 else {
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return stderr.isEmpty ? "Failed to send to \(item.displayTitle) (exit \(result.exitCode))." : stderr
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func sectionHeader(_ title: String, showSpinner: Bool) -> some View {
        HStack(spacing: 8) {
            calmSectionTitle(title)
            if showSpinner {
                ProgressView()
                    .controlSize(.mini)
            }
        }
    }

    private func liveSessionRow(_ live: LiveSession) -> some View {
        let context = live.aiAgentContext
        let tint = context.map { AgentVisuals.agentTint(for: $0.agent) } ?? palette.accent
        let symbol = context.map { AgentVisuals.agentSymbol(for: $0.agent) } ?? "terminal.fill"
        let customAsset = context.flatMap {
            AgentCustomIcons.assetName(
                forSlug: $0.agent.slug,
                fallbackName: $0.agent.name,
                sessionName: $0.sessionName
            )
        }
        let subtitle = liveSessionSubtitle(for: live)

        return Button {
            AppHaptics.impact(.light)
            openSessionTab(live.id)
        } label: {
            HStack(spacing: 12) {
                if let customAsset {
                    AgentBadgeImageView(
                        assetName: customAsset,
                        fallbackSymbol: symbol,
                        tint: tint,
                        size: ProSquircleIcon.Size.row.rawValue,
                        isDark: palette.isDark
                    )
                } else {
                    ProSquircleIcon(
                        symbolName: symbol,
                        tint: tint,
                        size: .row,
                        theme: theme
                    )
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        ConnectionStatusDot(
                            status: live.connectionStatus,
                            size: 7,
                            glow: live.connectionStatus == .connected
                        )
                        Text(live.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }

                    Text(subtitle)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                    if dynamicTypeSize.isAccessibilitySize {
                        HStack(spacing: 8) {
                            AgentActivityBadge(state: live.agentActivityState, showLabel: true)
                            resumePill(tint: tint)
                        }
                        .padding(.top, 2)
                    }
                }

                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        AgentActivityBadge(state: live.agentActivityState, showLabel: true)
                        resumePill(tint: tint)
                    }
                } else {
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Resume \(live.title)")
    }

    private func resumePill(tint: Color) -> some View {
        Text("Resume")
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(palette.pillFill(for: tint), in: Capsule())
    }

    private func liveSessionSubtitle(for live: LiveSession) -> String {
        if let context = live.aiAgentContext {
            return "\(context.workingDirectory) · \(context.sessionName)"
        }
        if let host = hosts.first(where: { $0.id == live.hostID }) ?? live.ephemeralHost {
            let userPart = host.username.isEmpty ? "" : "\(host.username)@"
            let portPart = host.port == 22 ? "" : ":\(host.port)"
            return "\(userPart)\(host.hostname)\(portPart)"
        }
        return live.connectionStatus.accessibilityLabel
    }

    private func otherTmuxSessionRow(_ item: DiscoveredSession) -> some View {
        let session = item.session
        let commandBadge = session.detectedCommand ?? ""
        return tmuxSessionRow(
            item: item,
            iconSymbol: "terminal",
            iconTint: palette.neutral,
            title: session.sessionName,
            badgeText: commandBadge,
            badgeTint: palette.neutral,
            subtitle: subtitleLine(hostLabel: item.hostLabel, path: session.currentPath),
            accessibilityDescription: "tmux session \(session.sessionName) on \(item.hostLabel), \(session.isAttached ? "attached" : "idle")",
            onAttach: { _ in attachGeneralSession(item) }
        )
    }

    private func tmuxSessionRow(
        item: DiscoveredSession,
        iconSymbol: String,
        iconTint: Color,
        title: String,
        badgeText: String,
        badgeTint: Color,
        subtitle: String,
        accessibilityDescription: String,
        onAttach: @escaping (Bool) -> Void
    ) -> some View {
        let session = item.session
        let isKilling = killingSessionIDs.contains(item.id)
        let customAsset = AgentCustomIcons.assetName(
            forSlug: session.agentSlug,
            fallbackName: session.detectedCommand,
            sessionName: session.sessionName
        )
        let ledColor = item.isCached
            ? palette.neutral
            : (session.isAttached ? palette.healthy : palette.proBrandAmber)
        let activityDate = session.lastActivityAt ?? session.createdAt

        return Button {
            AppHaptics.impact(.light)
            onAttach(false)
        } label: {
            HStack(spacing: 12) {
                if let customAsset {
                    AgentBadgeImageView(
                        assetName: customAsset,
                        fallbackSymbol: iconSymbol,
                        tint: iconTint,
                        size: ProSquircleIcon.Size.row.rawValue,
                        isDark: palette.isDark
                    )
                } else {
                    ProSquircleIcon(
                        symbolName: iconSymbol,
                        tint: iconTint,
                        size: .row,
                        theme: theme
                    )
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        ProStatusLED(color: ledColor, size: 7)

                        Text(title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                        if !badgeText.isEmpty && !dynamicTypeSize.isAccessibilitySize {
                            tmuxBadgePill(badgeText, tint: badgeTint)
                        }
                    }

                    if !badgeText.isEmpty && dynamicTypeSize.isAccessibilitySize {
                        tmuxBadgePill(badgeText, tint: badgeTint)
                    }

                    Text(subtitle)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .truncationMode(.middle)

                    if item.isCached {
                        Text("Last known · host offline")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }

                    if dynamicTypeSize.isAccessibilitySize {
                        HStack(spacing: 6) {
                            if item.isCached {
                                cachedBadgePill
                            } else {
                                Text(session.isAttached ? "Attached" : "Idle")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ledColor)
                            }

                            if activityDate != nil {
                                Text("· \(AgentVisuals.relativeActivityString(from: activityDate))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                Spacer(minLength: 8)

                if !dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .trailing, spacing: 2) {
                        if item.isCached {
                            cachedBadgePill
                        } else {
                            Text(session.isAttached ? "Attached" : "Idle")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ledColor)
                        }

                        if activityDate != nil {
                            Text(AgentVisuals.relativeActivityString(from: activityDate))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isKilling ? 0.55 : 1.0)
        .allowsHitTesting(!isKilling)
        .accessibilityLabel(accessibilityDescription)
        .contextMenu {
            if item.isCached {
                Button("Reattach", systemImage: "terminal") {
                    AppHaptics.impact(.light)
                    onAttach(true)
                }
                Button("Forget", systemImage: "trash", role: .destructive) {
                    forgetCachedSession(item)
                }
            } else {
                Button("Remote Control", systemImage: "slider.horizontal.3") {
                    AppHaptics.impact(.light)
                    openRemoteControl(makeRemoteControlItem(from: item))
                }
                Button("Attach", systemImage: "terminal") {
                    AppHaptics.impact(.light)
                    onAttach(true)
                }
                Button("Kill Session", systemImage: "xmark.octagon", role: .destructive) {
                    killingTarget = KillTarget(discovered: item)
                }
                .disabled(isKilling)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if item.isCached {
                Button(role: .destructive) {
                    forgetCachedSession(item)
                } label: {
                    Label("Forget", systemImage: "trash")
                }
            } else {
                Button(role: .destructive) {
                    killingTarget = KillTarget(discovered: item)
                } label: {
                    Label("Kill", systemImage: "trash")
                }
                .disabled(isKilling)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                AppHaptics.impact(.light)
                onAttach(false)
            } label: {
                Label(item.isCached ? "Reattach" : "Attach", systemImage: "terminal")
            }
            .tint(palette.healthy)
        }
    }

    private var cachedBadgePill: some View {
        Text("Cached")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(palette.neutral)
            .background(palette.pillFill(for: palette.neutral), in: Capsule())
    }

    private func tmuxBadgePill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.monospaced().weight(.semibold))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(palette.pillFill(for: tint), in: Capsule())
    }

    private func hostScanStatusRow(_ outcome: HostScanOutcome) -> some View {
        let reason = outcome.status.issueReason ?? ""
        let tint: Color = switch outcome.status {
        case .ok:
            palette.healthy
        case .tmuxMissing:
            palette.neutral
        case .needsAuthOrTrust:
            palette.proBrandAmber
        case .unreachable:
            palette.critical
        }

        return HStack(spacing: 12) {
            ProSquircleIcon(
                symbolName: outcome.status.symbolName,
                tint: tint,
                size: .compact,
                theme: theme
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(outcome.hostLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

                if dynamicTypeSize.isAccessibilitySize,
                   let host = hosts.first(where: { $0.id == outcome.hostID }) {
                    scanIssueActionButton(for: host, outcome: outcome, tint: tint)
                        .padding(.top, 4)
                }
            }

            Spacer(minLength: 8)

            if !dynamicTypeSize.isAccessibilitySize,
               let host = hosts.first(where: { $0.id == outcome.hostID }) {
                scanIssueActionButton(for: host, outcome: outcome, tint: tint)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func scanIssueActionButton(for host: Host, outcome: HostScanOutcome, tint: Color) -> some View {
        if case .tmuxMissing = outcome.status {
            Button("Install tmux…") {
                AppHaptics.impact(.light)
                launchSheetTarget = LaunchSheetTarget(initialHost: host)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(palette.proBrandAmber)
            .accessibilityLabel("Install tmux on \(outcome.hostLabel)")
        } else {
            Button("Connect") {
                AppHaptics.impact(.light)
                connectHost?(host)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(tint)
            .accessibilityLabel("Connect to \(outcome.hostLabel)")
        }
    }

    private func subtitleLine(hostLabel: String, path: String?) -> String {
        guard let path, !path.isEmpty else { return hostLabel }
        return "\(hostLabel) · \(path)"
    }

    private func attach(_ item: DiscoveredSession, forceNewTab: Bool = false) {
        if !forceNewTab,
           let existing = sessionManager.sessions.first(where: {
               $0.hostID == item.hostID
                   && $0.aiAgentContext?.sessionName == item.session.sessionName
                   && $0.connectionStatus == .connected
           }) {
            openSessionTab(existing.id)
            return
        }

        guard let host = hosts.first(where: { $0.id == item.hostID }) else { return }
        let descriptor = AgentVisuals.agentDescriptor(forSlug: item.session.agentSlug)
        let context = AIAgentLaunchContext(
            agent: descriptor,
            sessionName: item.session.sessionName,
            workingDirectory: item.session.currentPath ?? "~",
            hostID: host.id
        )
        let command = TMuxSessionHelper.attachCommand(sessionName: item.session.sessionName)
        launchAIAgent?(host, context, command)
    }

    private func attachGeneralSession(_ item: DiscoveredSession) {
        guard let host = hosts.first(where: { $0.id == item.hostID }) else { return }
        let command = TMuxSessionHelper.attachCommand(sessionName: item.session.sessionName)
        runTerminalCommand?(host, command)
    }

    private func makeRemoteControlItem(from discovered: DiscoveredSession) -> AgentInboxItem {
        let session = discovered.session
        let hasAgentSlug = !session.agentSlug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let descriptor = hasAgentSlug ? AgentVisuals.agentDescriptor(forSlug: session.agentSlug) : nil
        let agentName: String = {
            if let descriptor {
                return descriptor.name
            }
            if let cmd = session.detectedCommand, !cmd.isEmpty {
                return cmd
            }
            return "tmux"
        }()
        return AgentInboxItem(
            id: discovered.id,
            hostID: discovered.hostID,
            hostLabel: discovered.hostLabel,
            sessionName: session.sessionName,
            agentSlug: session.agentSlug,
            agentName: agentName,
            agentSymbol: descriptor.map { AgentVisuals.agentSymbol(for: $0) } ?? "terminal",
            agentColorToken: descriptor?.colorToken ?? "slate",
            projectSlug: session.projectSlug.isEmpty ? session.sessionName : session.projectSlug,
            currentPath: session.currentPath,
            status: discovered.inboxStatus,
            previewLines: discovered.previewLines,
            blockedPrompt: discovered.blockedPrompt,
            lastActivityAt: session.lastActivityAt ?? session.createdAt,
            source: .remote(isCached: discovered.isCached),
            isConnected: !discovered.isCached,
            acknowledgedAt: discovered.acknowledgedAt,
            lastPreviewHash: discovered.lastPreviewHash,
            workspaceNameOverride: discovered.workspaceNameOverride,
            paneCount: session.paneCount
        )
    }

    private func forgetCachedSession(_ item: DiscoveredSession) {
        forgetCachedSession(hostID: item.hostID, sessionName: item.session.sessionName, id: item.id)
    }

    private func forgetCachedSession(hostID: UUID, sessionName: String, id: String) {
        AppHaptics.impact(.light)
        let dedupKey = AgentInboxReducer.deduplicationKey(hostID: hostID, sessionName: sessionName)
        remoteSessions.removeAll { $0.id == id || ($0.hostID == hostID && $0.session.sessionName == sessionName) }
        localReadState.removeValue(forKey: id)
        localReadState.removeValue(forKey: dedupKey)
        AgentComposerStateStore.shared.clearSession(id)
        AgentComposerStateStore.shared.clearSession(dedupKey)
        AISessionCacheStore.remove(
            hostID: hostID,
            sessionName: sessionName,
            defaults: sessionManager.cacheDefaults
        )
        sessionManager.noteCacheChanged()
    }

    static func matchingLiveSessionIDs(
        for target: KillTarget,
        in sessions: [LiveSession]
    ) -> [UUID] {
        sessions.compactMap { live in
            let matchesByID = target.liveSessionID != nil && live.id == target.liveSessionID
            let matchesByContext = live.hostID == target.hostID
                && live.aiAgentContext?.sessionName == target.sessionName
            return (matchesByID || matchesByContext) ? live.id : nil
        }
    }

    static func shouldSkipRemoteTmuxKill(
        for target: KillTarget,
        in sessions: [LiveSession]
    ) -> Bool {
        let matchingIDs = Set(matchingLiveSessionIDs(for: target, in: sessions))
        guard !matchingIDs.isEmpty else { return false }
        let matchingSessions = sessions.filter { matchingIDs.contains($0.id) }
        return !matchingSessions.isEmpty && matchingSessions.allSatisfy { !$0.isTmuxBacked }
    }

    static func survivingKillErrorMessage(
        for target: KillTarget,
        in sessions: [DiscoveredSession],
        remoteOutput: String
    ) -> String? {
        let isStillRunning = sessions.contains {
            $0.hostID == target.hostID
                && $0.session.sessionName == target.sessionName
                && !$0.isCached
        }
        guard isStillRunning else { return nil }
        let trimmedOutput = remoteOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOutput.isEmpty {
            return "Session \"\(target.sessionName)\" is still running on \(target.hostLabel): \(trimmedOutput)"
        }
        return "Session \"\(target.sessionName)\" is still running on \(target.hostLabel)."
    }

    private func killSession(_ target: KillTarget) async {
        guard !killingSessionIDs.contains(target.id) else { return }

        if Self.shouldSkipRemoteTmuxKill(for: target, in: sessionManager.sessions) {
            killingSessionIDs.insert(target.id)
            defer { killingSessionIDs.remove(target.id) }

            scanGeneration += 1
            isScanning = false
            isBackgroundPolling = false

            let matchingLiveIDs = Self.matchingLiveSessionIDs(
                for: target,
                in: sessionManager.sessions
            )
            for liveID in matchingLiveIDs {
                sessionManager.close(liveID)
            }

            let dedupKey = AgentInboxReducer.deduplicationKey(hostID: target.hostID, sessionName: target.sessionName)
            if newlyLaunchedFallbackItem?.id == dedupKey || newlyLaunchedFallbackItem?.id == target.id {
                newlyLaunchedFallbackItem = nil
            }
            if selectedSplitItemID == dedupKey || selectedSplitItemID == target.id {
                selectedSplitItemID = nil
            }
            remoteSessions.removeAll {
                $0.hostID == target.hostID && $0.session.sessionName == target.sessionName
            }
            AISessionCacheStore.remove(
                hostID: target.hostID,
                sessionName: target.sessionName,
                defaults: sessionManager.cacheDefaults
            )
            localReadState.removeValue(forKey: target.id)
            localReadState.removeValue(forKey: dedupKey)
            AgentComposerStateStore.shared.clearSession(target.id)
            AgentComposerStateStore.shared.clearSession(dedupKey)

            sessionManager.noteCacheChanged()
            syncSplitSelectionIfNeeded()
            AppHaptics.notify(.success)
            return
        }

        let resolvedHost = hosts.first(where: { $0.id == target.hostID })
            ?? target.liveSessionID.flatMap { sessionManager.session(id: $0)?.ephemeralHost }
        guard let host = resolvedHost else { return }

        killingSessionIDs.insert(target.id)
        defer { killingSessionIDs.remove(target.id) }

        let hostTarget = AgentHostTarget(host: host, sessionManager: sessionManager, allHosts: hosts)
        do {
            let result = try await AgentAuthHelper.exec(
                TMuxSessionHelper.killSessionCommand(sessionName: target.sessionName),
                on: hostTarget
            )
            let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let combinedOutput = [stderr, stdout].filter { !$0.isEmpty }.joined(separator: "\n")
            if result.exitCode != 0 && !TMuxSessionHelper.isSessionAlreadyGoneError(combinedOutput) {
                let detail = !stderr.isEmpty
                    ? stderr
                    : (!stdout.isEmpty ? stdout : "Failed to kill session (exit code \(result.exitCode)).")
                AppHaptics.notify(.error)
                killError = detail
                return
            }

            scanGeneration += 1
            isScanning = false
            isBackgroundPolling = false

            let matchingLiveIDs = Self.matchingLiveSessionIDs(
                for: target,
                in: sessionManager.sessions
            )
            for liveID in matchingLiveIDs {
                sessionManager.close(liveID)
            }

            let dedupKey = AgentInboxReducer.deduplicationKey(hostID: target.hostID, sessionName: target.sessionName)
            if newlyLaunchedFallbackItem?.id == dedupKey || newlyLaunchedFallbackItem?.id == target.id {
                newlyLaunchedFallbackItem = nil
            }
            if selectedSplitItemID == dedupKey || selectedSplitItemID == target.id {
                selectedSplitItemID = nil
            }
            remoteSessions.removeAll {
                $0.hostID == target.hostID && $0.session.sessionName == target.sessionName
            }
            AISessionCacheStore.remove(
                hostID: target.hostID,
                sessionName: target.sessionName,
                defaults: sessionManager.cacheDefaults
            )
            localReadState.removeValue(forKey: target.id)
            localReadState.removeValue(forKey: dedupKey)
            AgentComposerStateStore.shared.clearSession(target.id)
            AgentComposerStateStore.shared.clearSession(dedupKey)

            sessionManager.noteCacheChanged()
            syncSplitSelectionIfNeeded()
            await rescanHost(id: target.hostID)

            if let stillAliveError = Self.survivingKillErrorMessage(
                for: target,
                in: remoteSessions,
                remoteOutput: combinedOutput
            ) {
                AppHaptics.notify(.error)
                killError = stillAliveError
            } else {
                AppHaptics.notify(.success)
            }
        } catch {
            AppHaptics.notify(.error)
            killError = error.localizedDescription
        }
    }

    private func loadCachedSessionsIfNeeded() {
        guard !hasScannedOnce else { return }
        let hostsByID = Dictionary(hosts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let cached = AISessionCacheStore.load(defaults: sessionManager.cacheDefaults)
        let hydrated = cached.compactMap { entry -> DiscoveredSession? in
            guard entry.isAISession, let host = hostsByID[entry.hostID] else { return nil }
            let label = host.label.isEmpty ? host.hostname : host.label
            return Self.makeDiscoveredSession(from: entry, hostLabel: label)
        }
        remoteSessions = Self.sortedSessions(hydrated)
        WidgetSyncCoordinator.syncAgents(
            liveSessions: sessionManager.sessions,
            cacheDefaults: sessionManager.cacheDefaults
        )
    }

    private func scanAllHosts(silent: Bool = false) async {
        if silent && (isScanning || isBackgroundPolling) {
            return
        }
        scanGeneration += 1
        let generation = scanGeneration
        let targets = hosts.map { AgentHostTarget(host: $0, sessionManager: sessionManager, allHosts: hosts) }
        let knownCommands = Self.buildKnownCommands()

        guard !targets.isEmpty else {
            remoteSessions = []
            scanOutcomes = []
            isScanning = false
            isBackgroundPolling = false
            hasScannedOnce = true
            previousInboxSnapshot = []
            hasInitializedTransitionBaseline = false
            return
        }

        if !silent {
            hostHasHerdr = [:]
        }
        let herdrProbeMap = hostHasHerdr

        let targetHostIDs = Set(targets.map(\.id))
        remoteSessions.removeAll { !targetHostIDs.contains($0.hostID) }
        scanOutcomes.removeAll { !targetHostIDs.contains($0.hostID) }
        if !hasScannedOnce && remoteSessions.isEmpty {
            loadCachedSessionsIfNeeded()
        }

        if silent {
            isBackgroundPolling = true
        } else {
            isScanning = true
        }
        defer {
            if generation == scanGeneration {
                if silent {
                    isBackgroundPolling = false
                } else {
                    isScanning = false
                }
            }
        }

        let maxConcurrentScans = 5
        await withTaskGroup(of: HostScanOutcome.self) { group in
            var iterator = targets.makeIterator()
            for _ in 0..<min(maxConcurrentScans, targets.count) {
                if let target = iterator.next() {
                    let probeHerdr = herdrProbeMap[target.id] != false
                    group.addTask {
                        await Self.scanHost(target, knownCommands: knownCommands, probeHerdr: probeHerdr)
                    }
                }
            }

            for await outcome in group {
                if Task.isCancelled || generation != scanGeneration {
                    group.cancelAll()
                    return
                }
                applyStreamingOutcome(outcome)
                if !Task.isCancelled, generation == scanGeneration, let nextTarget = iterator.next() {
                    let probeHerdr = herdrProbeMap[nextTarget.id] != false
                    group.addTask {
                        await Self.scanHost(nextTarget, knownCommands: knownCommands, probeHerdr: probeHerdr)
                    }
                }
            }
        }

        guard !Task.isCancelled, generation == scanGeneration else { return }
        hasScannedOnce = true
        evaluateAndNotifyTransitions()
    }

    private func evaluateAndNotifyTransitions() {
        let currentItems = allInboxItems
        if hasInitializedTransitionBaseline {
            let transitions = AgentInboxTransitionDetector.detectTransitions(
                previous: previousInboxSnapshot,
                current: currentItems
            )
            for transition in transitions {
                AgentNotificationManager.shared.notifyInboxTransition(transition)
            }
        } else {
            hasInitializedTransitionBaseline = true
        }
        previousInboxSnapshot = currentItems
    }

    private func rescanHost(id hostID: UUID) async {
        guard let host = hosts.first(where: { $0.id == hostID }) else { return }
        let target = AgentHostTarget(host: host, sessionManager: sessionManager, allHosts: hosts)
        let probeHerdr = hostHasHerdr[hostID] != false
        let outcome = await Self.scanHost(target, knownCommands: Self.buildKnownCommands(), probeHerdr: probeHerdr)
        guard !Task.isCancelled else { return }
        applyStreamingOutcome(outcome)
    }

    private func clearReadState(forKeys keys: [String]) {
        guard !keys.isEmpty else { return }
        let keySet = Set(keys)
        for key in keySet {
            localReadState.removeValue(forKey: key)
        }
        var cacheChanged = false
        for var entry in AISessionCacheStore.load(defaults: sessionManager.cacheDefaults) {
            let key = AgentInboxReducer.deduplicationKey(hostID: entry.hostID, sessionName: entry.sessionName)
            guard keySet.contains(key), entry.acknowledgedAt != nil || entry.lastPreviewHash != nil else { continue }
            entry.acknowledgedAt = nil
            entry.lastPreviewHash = nil
            AISessionCacheStore.upsert(entry, defaults: sessionManager.cacheDefaults)
            cacheChanged = true
        }
        if cacheChanged {
            sessionManager.noteCacheChanged()
        }
    }

    static func applyPaneActivityPromotion(
        to outcome: HostScanOutcome,
        previousPaneOutputByKey: inout [String: String],
        lastPaneChangedAtByKey: inout [String: Date],
        now: Date = .now
    ) -> HostScanOutcome {
        guard !outcome.paneOutputsBySessionName.isEmpty else { return outcome }

        var adjusted = outcome
        let paneActivityWindow: TimeInterval = 8.0

        for (sessionName, paneOutput) in outcome.paneOutputsBySessionName {
            let key = AgentInboxReducer.deduplicationKey(hostID: outcome.hostID, sessionName: sessionName)
            if let previousOutput = previousPaneOutputByKey[key], previousOutput != paneOutput {
                lastPaneChangedAtByKey[key] = now
            }
            previousPaneOutputByKey[key] = paneOutput

            guard let lastChangedAt = lastPaneChangedAtByKey[key] else { continue }
            let elapsed = now.timeIntervalSince(lastChangedAt)
            guard elapsed >= 0, elapsed <= paneActivityWindow else { continue }

            if let peek = adjusted.peeksBySessionName[sessionName],
               peek.status == .idle || peek.status == .done {
                adjusted.peeksBySessionName[sessionName] = AgentPanePeekResult(
                    status: .working,
                    previewLines: peek.previewLines,
                    blockedPrompt: peek.blockedPrompt
                )
            }
            if let enrichment = adjusted.herdrEnrichmentsBySessionName[sessionName],
               enrichment.status == .idle || enrichment.status == .done {
                adjusted.herdrEnrichmentsBySessionName[sessionName] = HerdrEnrichment(
                    workspaceName: enrichment.workspaceName,
                    status: .working,
                    agentName: enrichment.agentName,
                    path: enrichment.path
                )
            }
        }

        return adjusted
    }

    private func applyStreamingOutcome(_ outcome: HostScanOutcome) {
        let adjustedOutcome = Self.applyPaneActivityPromotion(
            to: outcome,
            previousPaneOutputByKey: &previousPaneOutputByKey,
            lastPaneChangedAtByKey: &lastPaneChangedAtByKey
        )

        if let detected = adjustedOutcome.herdrDetected {
            hostHasHerdr[adjustedOutcome.hostID] = detected
        }

        for session in adjustedOutcome.sessions {
            let rawStatus = adjustedOutcome.herdrEnrichmentsBySessionName[session.sessionName]?.status
                ?? adjustedOutcome.peeksBySessionName[session.sessionName]?.status
                ?? .idle
            let blockedPrompt = adjustedOutcome.peeksBySessionName[session.sessionName]?.blockedPrompt
            if AgentInboxReducer.shouldClearReadState(for: rawStatus) {
                let key = AgentInboxReducer.deduplicationKey(hostID: adjustedOutcome.hostID, sessionName: session.sessionName)
                localReadState.removeValue(forKey: key)
            }
            for live in sessionManager.sessions
                where live.hostID == adjustedOutcome.hostID
                    && live.aiAgentContext?.sessionName == session.sessionName
                    && live.isTmuxBacked
            {
                let reconciled = AgentInboxReducer.reconciledActivityState(
                    liveState: live.agentActivityState,
                    isTmuxBacked: live.isTmuxBacked,
                    remoteRawStatus: rawStatus,
                    remoteBlockedPrompt: blockedPrompt,
                    isRemoteCached: false
                )
                if live.agentActivityState != reconciled {
                    live.agentActivityState = reconciled
                }
            }
        }

        let hostSessions = Self.applyScanOutcomes(
            [adjustedOutcome],
            cacheDefaults: sessionManager.cacheDefaults
        )
        if let existingIndex = scanOutcomes.firstIndex(where: { $0.hostID == adjustedOutcome.hostID }) {
            scanOutcomes[existingIndex] = adjustedOutcome
        } else {
            scanOutcomes.append(adjustedOutcome)
        }

        var updatedSessions = remoteSessions.filter { $0.hostID != adjustedOutcome.hostID }
        updatedSessions.append(contentsOf: hostSessions)
        remoteSessions = Self.sortedSessions(updatedSessions)

        sessionManager.noteCacheChanged()
        WidgetSyncCoordinator.syncAgents(
            liveSessions: sessionManager.sessions,
            cacheDefaults: sessionManager.cacheDefaults
        )
    }

    static func previewSnippet(from lines: [String]) -> String? {
        let joined = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }

    static func applyScanOutcomes(
        _ outcomes: [HostScanOutcome],
        cacheDefaults: UserDefaults,
        now: Date = .now
    ) -> [DiscoveredSession] {
        let cachedByHost = Dictionary(
            grouping: AISessionCacheStore.load(defaults: cacheDefaults),
            by: \.hostID
        )
        var discovered: [DiscoveredSession] = []

        for outcome in outcomes {
            switch outcome.status {
            case .ok:
                let existingCachedBySession: [String: CachedAISession] = Dictionary(
                    (cachedByHost[outcome.hostID] ?? []).map { ($0.sessionName, $0) },
                    uniquingKeysWith: { first, _ in first }
                )

                var sessionsToClearReadState: [CachedAISession] = []
                let discoveredCached = outcome.sessions
                    .filter(\.isAISession)
                    .map { session in
                        let peek = outcome.peeksBySessionName[session.sessionName]
                        let enrichment = outcome.herdrEnrichmentsBySessionName[session.sessionName]
                        let snippet = peek.flatMap { $0.previewSnippet.isEmpty ? nil : $0.previewSnippet }
                        let rawStatus = enrichment?.status ?? peek?.status
                        let existing = existingCachedBySession[session.sessionName]
                        let entry = CachedAISession(
                            hostID: outcome.hostID,
                            hostLabel: outcome.hostLabel,
                            sessionName: session.sessionName,
                            agentSlug: session.agentSlug,
                            projectSlug: session.projectSlug,
                            currentPath: session.currentPath,
                            isTermAppManaged: session.isTermAppManaged,
                            detectedCommand: session.detectedCommand,
                            lastSeenAt: session.lastActivityAt ?? session.createdAt ?? now,
                            wasOpenInApp: existing?.wasOpenInApp ?? false,
                            lastInboxStatus: rawStatus,
                            previewSnippet: snippet
                        )
                        if let rawStatus,
                           AgentInboxReducer.shouldClearReadState(for: rawStatus),
                           existing?.acknowledgedAt != nil || existing?.lastPreviewHash != nil {
                            sessionsToClearReadState.append(entry)
                        }
                        return entry
                    }
                AISessionCacheStore.replaceRemoteSessions(
                    for: outcome.hostID,
                    with: discoveredCached,
                    defaults: cacheDefaults
                )
                for cleared in sessionsToClearReadState {
                    AISessionCacheStore.upsert(cleared, defaults: cacheDefaults)
                }
                for session in outcome.sessions {
                    let peek = outcome.peeksBySessionName[session.sessionName]
                    let enrichment = outcome.herdrEnrichmentsBySessionName[session.sessionName]
                    let previewLines = peek?.previewLines ?? []
                    let snippet = peek.flatMap { $0.previewSnippet.isEmpty ? nil : $0.previewSnippet }
                        ?? previewSnippet(from: previewLines)
                    let rawStatus = enrichment?.status ?? peek?.status ?? .idle
                    let existing = existingCachedBySession[session.sessionName]
                    let shouldClearRead = AgentInboxReducer.shouldClearReadState(for: rawStatus)
                    let acknowledgedAt = shouldClearRead ? nil : existing?.acknowledgedAt
                    let lastPreviewHash = shouldClearRead ? nil : existing?.lastPreviewHash
                    let effectiveStatus = AgentInboxReducer.effectiveStatus(
                        rawStatus: rawStatus,
                        acknowledgedAt: acknowledgedAt,
                        previewSnippet: snippet,
                        lastPreviewHash: lastPreviewHash
                    )
                    discovered.append(
                        DiscoveredSession(
                            hostID: outcome.hostID,
                            hostLabel: outcome.hostLabel,
                            session: session,
                            isCached: false,
                            inboxStatus: effectiveStatus,
                            rawInboxStatus: rawStatus,
                            previewLines: previewLines,
                            blockedPrompt: peek?.blockedPrompt,
                            acknowledgedAt: acknowledgedAt,
                            lastPreviewHash: lastPreviewHash,
                            workspaceNameOverride: enrichment?.workspaceName
                        )
                    )
                }

            case .tmuxMissing:
                AISessionCacheStore.removeAll(for: outcome.hostID, defaults: cacheDefaults)

            case .needsAuthOrTrust, .unreachable:
                let hostCached = (cachedByHost[outcome.hostID] ?? []).filter(\.isAISession)
                for entry in hostCached {
                    discovered.append(
                        makeDiscoveredSession(
                            from: entry,
                            hostLabel: outcome.hostLabel
                        )
                    )
                }
            }
        }

        return sortedSessions(discovered)
    }

    private static func makeDiscoveredSession(
        from entry: CachedAISession,
        hostLabel: String
    ) -> DiscoveredSession {
        let resolvedLabel = hostLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? entry.hostLabel
            : hostLabel
        let remote = TMuxSessionHelper.RemoteAISession(
            sessionName: entry.sessionName,
            agentSlug: entry.agentSlug,
            projectSlug: entry.projectSlug,
            isAttached: false,
            windowCount: 1,
            createdAt: nil,
            lastActivityAt: entry.lastSeenAt,
            currentPath: entry.currentPath,
            isTermAppManaged: entry.isTermAppManaged,
            detectedCommand: entry.detectedCommand
        )
        let previewLines = entry.previewSnippet?
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty } ?? []
        let rawStatus = entry.lastInboxStatus ?? .idle
        let status = AgentInboxReducer.effectiveStatus(
            rawStatus: rawStatus,
            acknowledgedAt: entry.acknowledgedAt,
            previewSnippet: entry.previewSnippet,
            lastPreviewHash: entry.lastPreviewHash
        )
        return DiscoveredSession(
            hostID: entry.hostID,
            hostLabel: resolvedLabel,
            session: remote,
            isCached: true,
            inboxStatus: status,
            rawInboxStatus: rawStatus,
            previewLines: previewLines,
            blockedPrompt: status == .blocked ? previewLines.last : nil,
            acknowledgedAt: entry.acknowledgedAt,
            lastPreviewHash: entry.lastPreviewHash
        )
    }

    // MARK: - Live Remote Control Synchronization & Direct Deep-Link Routing

    private func handleRemoteControlStatusSynchronized(
        for item: AgentInboxItem,
        status: AgentInboxStatus,
        previewLines: [String],
        markedRead: Bool
    ) {
        let snippet = Self.previewSnippet(from: previewLines)
        let now = Date()

        if AgentInboxReducer.shouldClearReadState(for: status) {
            localReadState.removeValue(forKey: item.id)
        } else if markedRead && status == .done {
            localReadState[item.id] = (
                acknowledgedAt: now,
                lastPreviewHash: AISessionCacheStore.previewHash(for: snippet)
            )
        }

        if let index = remoteSessions.firstIndex(where: { $0.id == item.id }) {
            remoteSessions[index].rawInboxStatus = status
            if !previewLines.isEmpty {
                remoteSessions[index].previewLines = previewLines
            }
            if status != .blocked {
                remoteSessions[index].blockedPrompt = nil
            }
            if AgentInboxReducer.shouldClearReadState(for: status) {
                remoteSessions[index].acknowledgedAt = nil
                remoteSessions[index].lastPreviewHash = nil
            } else if markedRead && status == .done {
                let hash = AISessionCacheStore.previewHash(for: snippet)
                remoteSessions[index].acknowledgedAt = now
                remoteSessions[index].lastPreviewHash = hash
            }
            let currentSnippet = Self.previewSnippet(from: remoteSessions[index].previewLines)
            remoteSessions[index].inboxStatus = AgentInboxReducer.effectiveStatus(
                rawStatus: status,
                acknowledgedAt: remoteSessions[index].acknowledgedAt,
                previewSnippet: currentSnippet,
                lastPreviewHash: remoteSessions[index].lastPreviewHash
            )
            remoteSessions = Self.sortedSessions(remoteSessions)
        }
    }

    private func handleSessionEndedDismiss(for item: AgentInboxItem) {
        if newlyLaunchedFallbackItem?.id == item.id {
            newlyLaunchedFallbackItem = nil
        }
        if selectedSplitItemID == item.id {
            selectedSplitItemID = nil
        }
        remoteSessions.removeAll { $0.id == item.id }
        syncSplitSelectionIfNeeded()
    }

    private func dismissModalsForDeepLink() {
        launchSheetTarget = nil
        showingPaywall = false
        replyTarget = nil
        broadcastWorkspaceGroup = nil
        showingCommandPalette = false
        showingMacroManager = false
        artifactsSheetTarget = nil
        pushedArtifactsSheetTarget = nil
        killingTarget = nil
        killError = nil
    }

    static func resolveDeepLinkTargetItem(
        request: AgentDeepLinkOpenRequest,
        allInboxItems: [AgentInboxItem],
        otherSessions: [DiscoveredSession],
        cachedSessions: [CachedAISession],
        hosts: [Host]
    ) -> AgentInboxItem? {
        if let exact = allInboxItems.first(where: {
            $0.hostID == request.hostID && $0.sessionName == request.sessionName
        }) {
            return exact
        }

        if let other = otherSessions.first(where: {
            $0.hostID == request.hostID && $0.session.sessionName == request.sessionName
        }) {
            let session = other.session
            let slug = request.agentSlug ?? session.agentSlug
            let hasSlug = !slug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let descriptor = hasSlug ? AgentVisuals.agentDescriptor(forSlug: slug) : nil
            return AgentInboxItem(
                id: other.id,
                hostID: other.hostID,
                hostLabel: other.hostLabel,
                sessionName: session.sessionName,
                agentSlug: slug,
                agentName: descriptor?.name ?? session.detectedCommand ?? "tmux",
                agentSymbol: descriptor.map { AgentVisuals.agentSymbol(for: $0) } ?? "terminal",
                agentColorToken: descriptor?.colorToken ?? "slate",
                projectSlug: session.projectSlug.isEmpty ? session.sessionName : session.projectSlug,
                currentPath: session.currentPath,
                status: other.inboxStatus,
                previewLines: other.previewLines,
                blockedPrompt: other.blockedPrompt,
                lastActivityAt: session.lastActivityAt ?? session.createdAt,
                source: .remote(isCached: other.isCached),
                isConnected: !other.isCached,
                acknowledgedAt: other.acknowledgedAt,
                lastPreviewHash: other.lastPreviewHash,
                workspaceNameOverride: other.workspaceNameOverride,
                paneCount: session.paneCount
            )
        }

        let host = hosts.first(where: { $0.id == request.hostID })
        let cached = cachedSessions.first(where: {
            $0.hostID == request.hostID && $0.sessionName == request.sessionName
        })
        guard host != nil || cached != nil else { return nil }

        let hostLabel: String = {
            if let host {
                let trimmed = host.label.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? host.hostname : trimmed
            }
            return cached?.hostLabel ?? ""
        }()

        let inferredSlug: String = {
            if let reqSlug = request.agentSlug, !reqSlug.isEmpty {
                return reqSlug
            }
            if let cachedSlug = cached?.agentSlug, !cachedSlug.isEmpty {
                return cachedSlug
            }
            if request.sessionName.hasPrefix(TMuxSessionHelper.sessionPrefix) {
                return parseManagedSessionSlugs(request.sessionName).agentSlug
            }
            return BuiltInAIAgent.claude.rawValue
        }()

        let descriptor = AgentVisuals.agentDescriptor(forSlug: inferredSlug)
        let projectSlug: String = {
            if let cachedProj = cached?.projectSlug, !cachedProj.isEmpty {
                return cachedProj
            }
            if request.sessionName.hasPrefix(TMuxSessionHelper.sessionPrefix) {
                let parsed = parseManagedSessionSlugs(request.sessionName).projectSlug
                if !parsed.isEmpty { return parsed }
            }
            return request.sessionName
        }()
        let previewLines = cached?.previewSnippet?
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty } ?? []
        let rawStatus = cached?.lastInboxStatus ?? .idle
        let effectiveStatus = AgentInboxReducer.effectiveStatus(
            rawStatus: rawStatus,
            acknowledgedAt: cached?.acknowledgedAt,
            previewSnippet: cached?.previewSnippet,
            lastPreviewHash: cached?.lastPreviewHash
        )

        return AgentInboxItem(
            id: AgentInboxReducer.deduplicationKey(hostID: request.hostID, sessionName: request.sessionName),
            hostID: request.hostID,
            hostLabel: hostLabel,
            sessionName: request.sessionName,
            agentSlug: descriptor.slug,
            agentName: descriptor.name,
            agentSymbol: AgentVisuals.agentSymbol(for: descriptor),
            agentColorToken: descriptor.colorToken,
            projectSlug: projectSlug,
            currentPath: cached?.currentPath,
            status: effectiveStatus,
            previewLines: previewLines,
            blockedPrompt: effectiveStatus == .blocked ? previewLines.last : nil,
            lastActivityAt: cached?.lastSeenAt,
            source: .remote(isCached: cached != nil),
            isConnected: cached == nil,
            acknowledgedAt: cached?.acknowledgedAt,
            lastPreviewHash: cached?.lastPreviewHash
        )
    }

    private func openDeepLinkedAgent(_ request: AgentDeepLinkOpenRequest) {
        guard proStore.isProUnlocked else {
            showingPaywall = true
            return
        }
        dismissModalsForDeepLink()
        loadCachedSessionsIfNeeded()

        if selectedFilter != .all {
            selectedFilter = .all
        }
        if !searchText.isEmpty {
            searchText = ""
        }

        let cached = AISessionCacheStore.load(defaults: sessionManager.cacheDefaults)
        guard let targetItem = Self.resolveDeepLinkTargetItem(
            request: request,
            allInboxItems: allInboxItems,
            otherSessions: otherTmuxSessions,
            cachedSessions: cached,
            hosts: hosts
        ) else {
            return
        }

        if targetItem.status == .done {
            markInboxItemRead(targetItem, haptic: false)
        }

        if isRegularWorkspace {
            newlyLaunchedFallbackItem = targetItem
            selectedSplitItemID = targetItem.id
        } else {
            pendingDraftPromptForPush = ""
            if remoteControlItem?.id != targetItem.id {
                remoteControlItem = targetItem
            }
        }

        Task { await rescanHost(id: request.hostID) }
    }

    private static func sortedSessions(_ sessions: [DiscoveredSession]) -> [DiscoveredSession] {
        sessions.sorted { lhs, rhs in
            if lhs.inboxStatus.sortPriority != rhs.inboxStatus.sortPriority {
                return lhs.inboxStatus.sortPriority < rhs.inboxStatus.sortPriority
            }
            if lhs.isCached != rhs.isCached {
                return !lhs.isCached && rhs.isCached
            }
            if lhs.session.isAttached != rhs.session.isAttached {
                return lhs.session.isAttached && !rhs.session.isAttached
            }
            let lhsDate = lhs.session.lastActivityAt ?? lhs.session.createdAt ?? .distantPast
            let rhsDate = rhs.session.lastActivityAt ?? rhs.session.createdAt ?? .distantPast
            if lhsDate != rhsDate {
                return lhsDate > rhsDate
            }
            let hostOrder = lhs.hostLabel.localizedCaseInsensitiveCompare(rhs.hostLabel)
            if hostOrder != .orderedSame {
                return hostOrder == .orderedAscending
            }
            return lhs.session.sessionName.localizedCaseInsensitiveCompare(rhs.session.sessionName) == .orderedAscending
        }
    }

    private static func buildKnownCommands() -> [String: String] {
        var commands: [String: String] = [:]
        for preset in HostProjectStore.allPresets() {
            let cmd = preset.command.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cmd.isEmpty {
                commands[cmd] = preset.slug
            }
        }
        return commands
    }

    private nonisolated static func scanHost(
        _ target: AgentHostTarget,
        knownCommands: [String: String],
        probeHerdr: Bool = true
    ) async -> HostScanOutcome {
        do {
            let peekResult = try await AgentAuthHelper.exec(
                TMuxSessionHelper.listAndPeekSessionsCommand(captureLines: 15),
                on: target,
                timeout: .seconds(8)
            )
            var baseOutcome: HostScanOutcome
            if let peekOutcome = evaluatePeekScanResult(
                peekResult,
                target: target,
                knownCommands: knownCommands
            ) {
                baseOutcome = peekOutcome
            } else {
                // Fall back to `listSessionsCommand()` to distinguish 0 sessions vs tmuxMissing vs alternate sockets.
                let listResult = try await AgentAuthHelper.exec(
                    TMuxSessionHelper.listSessionsCommand(),
                    on: target,
                    timeout: .seconds(8)
                )
                baseOutcome = evaluateScanResult(listResult, target: target, knownCommands: knownCommands)
            }

            if probeHerdr, case .ok = baseOutcome.status, !baseOutcome.sessions.isEmpty {
                await enrichOutcomeWithHerdr(&baseOutcome, on: target)
            }
            return baseOutcome
        } catch let error as AgentRemoteError where error.isAuthOrTrustIssue {
            return HostScanOutcome(
                hostID: target.id,
                hostLabel: target.displayName,
                sessions: [],
                status: .needsAuthOrTrust(reason: conciseAuthReason(for: error, target: target))
            )
        } catch let error as SSHError {
            switch error {
            case .authenticationFailed:
                return HostScanOutcome(
                    hostID: target.id,
                    hostLabel: target.displayName,
                    sessions: [],
                    status: .needsAuthOrTrust(reason: "Needs login or authentication")
                )
            case .hostKeyRejected:
                return HostScanOutcome(
                    hostID: target.id,
                    hostLabel: target.displayName,
                    sessions: [],
                    status: .needsAuthOrTrust(reason: "Needs login or host key trust")
                )
            default:
                return HostScanOutcome(
                    hostID: target.id,
                    hostLabel: target.displayName,
                    sessions: [],
                    status: .unreachable(reason: conciseUnreachableReason(for: error, hostLabel: target.displayName))
                )
            }
        } catch {
            return HostScanOutcome(
                hostID: target.id,
                hostLabel: target.displayName,
                sessions: [],
                status: .unreachable(reason: conciseUnreachableReason(for: error, hostLabel: target.displayName))
            )
        }
    }

    /// Parses and classifies output from `TMuxSessionHelper.listAndPeekSessionsCommand(captureLines:)`.
    /// Returns `nil` when no peek blocks were produced so the caller can fall back to `listSessionsCommand()`.
    nonisolated static func evaluatePeekScanResult(
        _ result: SSHExecResult,
        target: AgentHostTarget,
        knownCommands: [String: String]
    ) -> HostScanOutcome? {
        guard result.exitCode == 0 else { return nil }
        let peeked = TMuxSessionHelper.parseListAndPeekOutput(result.stdout)
        guard !peeked.isEmpty else { return nil }

        let commandLookup = buildNormalizedCommandLookup(knownCommands: knownCommands)
        var sessions: [TMuxSessionHelper.RemoteAISession] = []
        var peeksByName: [String: AgentPanePeekResult] = [:]
        var paneOutputsByName: [String: String] = [:]

        for entry in peeked {
            let trimmedCmd = entry.currentCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedCmd = normalizedCommandBasename(trimmedCmd)
            let isManaged = entry.sessionName.hasPrefix(TMuxSessionHelper.sessionPrefix)
            let path = entry.currentPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedPath: String? = path.isEmpty ? nil : path

            let classified = AgentInboxClassifier.classify(
                paneOutput: entry.paneOutput,
                detectedCommand: normalizedCmd
            )
            peeksByName[entry.sessionName] = classified
            paneOutputsByName[entry.sessionName] = AgentInboxClassifier.stripANSI(entry.paneOutput)

            let agentSlug: String
            let projectSlug: String
            if isManaged {
                let parsed = parseManagedSessionSlugs(entry.sessionName)
                agentSlug = parsed.agentSlug
                projectSlug = parsed.projectSlug
            } else {
                if let detectedSlug = AgentInboxClassifier.detectAgentSlug(
                    sessionName: entry.sessionName,
                    detectedCommand: normalizedCmd,
                    paneTitle: entry.paneTitle,
                    paneOutput: entry.paneOutput,
                    knownCommands: commandLookup
                ) {
                    agentSlug = detectedSlug
                } else {
                    agentSlug = ""
                }
                projectSlug = resolvedPath.map { TMuxSessionHelper.projectSlug(from: $0) } ?? entry.sessionName
            }

            sessions.append(
                TMuxSessionHelper.RemoteAISession(
                    sessionName: entry.sessionName,
                    agentSlug: agentSlug,
                    projectSlug: projectSlug,
                    isAttached: entry.isAttached,
                    windowCount: entry.windowCount,
                    createdAt: entry.createdAt,
                    lastActivityAt: entry.lastActivityAt,
                    currentPath: resolvedPath,
                    isTermAppManaged: isManaged,
                    detectedCommand: normalizedCmd,
                    paneCount: entry.paneCount
                )
            )
        }

        return HostScanOutcome(
            hostID: target.id,
            hostLabel: target.displayName,
            sessions: sessions,
            status: .ok(sessionCount: sessions.count),
            peeksBySessionName: peeksByName,
            paneOutputsBySessionName: paneOutputsByName
        )
    }

    private nonisolated static func enrichOutcomeWithHerdr(
        _ outcome: inout HostScanOutcome,
        on target: AgentHostTarget
    ) async {
        do {
            let result = try await AgentAuthHelper.exec(
                HerdrDiscoveryHelper.discoveryCommand(),
                on: target,
                timeout: .seconds(4)
            )
            let herdrSessions = HerdrDiscoveryHelper.parseDiscoveryOutput(result.stdout)
            if herdrSessions.isEmpty {
                if result.exitCode == 0 {
                    outcome.herdrDetected = false
                }
                return
            }
            outcome.herdrDetected = true
            var enrichments: [String: HerdrEnrichment] = [:]
            for session in outcome.sessions {
                if let match = HerdrDiscoveryHelper.matchEnrichment(for: session, herdrSessions: herdrSessions) {
                    enrichments[session.sessionName] = match
                }
            }
            outcome.herdrEnrichmentsBySessionName = enrichments
        } catch {
            // Optional enrichment must never fail or stall a tmux-only host scan.
        }
    }

    private nonisolated static func buildNormalizedCommandLookup(
        knownCommands: [String: String]
    ) -> [String: String] {
        var lookup: [String: String] = [:]
        for builtIn in BuiltInAIAgent.allCases {
            lookup[builtIn.command.lowercased()] = builtIn.rawValue
        }
        for (cmd, slug) in knownCommands {
            if let base = normalizedCommandBasename(cmd), !slug.isEmpty {
                lookup[base] = slug
            }
        }
        return lookup
    }

    private nonisolated static func normalizedCommandBasename(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let firstToken = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? trimmed
        let basename: String
        if let slash = firstToken.lastIndex(of: "/") {
            basename = String(firstToken[firstToken.index(after: slash)...])
        } else {
            basename = firstToken
        }
        let cleaned = basename.hasPrefix("-") && basename.count > 1 ? String(basename.dropFirst()) : basename
        return cleaned.isEmpty ? nil : cleaned.lowercased()
    }

    private nonisolated static func parseManagedSessionSlugs(
        _ sessionName: String
    ) -> (agentSlug: String, projectSlug: String) {
        let rest = String(sessionName.dropFirst(TMuxSessionHelper.sessionPrefix.count))
        guard !rest.isEmpty else { return ("", "") }
        if let dash = rest.firstIndex(of: "-") {
            let agent = String(rest[..<dash])
            let project = String(rest[rest.index(after: dash)...])
            return (agent, project)
        }
        return (rest, "")
    }

    nonisolated static func evaluateScanResult(
        _ result: SSHExecResult,
        target: AgentHostTarget,
        knownCommands: [String: String]
    ) -> HostScanOutcome {
        guard result.exitCode == 0 else {
            return HostScanOutcome(
                hostID: target.id,
                hostLabel: target.displayName,
                sessions: [],
                status: .unreachable(reason: conciseScanFailureReason(for: result))
            )
        }
        if TMuxSessionHelper.isTmuxMissing(in: result.stdout) {
            return HostScanOutcome(
                hostID: target.id,
                hostLabel: target.displayName,
                sessions: [],
                status: .tmuxMissing
            )
        }
        guard TMuxSessionHelper.hasPanesBeginMarker(in: result.stdout) else {
            return HostScanOutcome(
                hostID: target.id,
                hostLabel: target.displayName,
                sessions: [],
                status: .unreachable(reason: conciseScanFailureReason(for: result))
            )
        }
        let parsed = TMuxSessionHelper.parseSessions(
            from: result.stdout,
            onlyTermAppManaged: false,
            knownCommands: knownCommands
        )
        return HostScanOutcome(
            hostID: target.id,
            hostLabel: target.displayName,
            sessions: parsed,
            status: .ok(sessionCount: parsed.count)
        )
    }

    private nonisolated static func conciseScanFailureReason(for result: SSHExecResult) -> String {
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stderr.isEmpty {
            let firstLine = stderr
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            if let firstLine, !firstLine.isEmpty {
                return firstLine
            }
        }
        if result.exitCode != 0 {
            return "Remote scan failed (exit \(result.exitCode))"
        }
        return "Incomplete tmux scan response"
    }

    private nonisolated static func conciseAuthReason(
        for error: AgentRemoteError,
        target: AgentHostTarget
    ) -> String {
        switch error {
        case .untrustedHostKey:
            "Needs login or host key trust"
        case .hostKeyMismatch:
            "Host key changed — connect to verify"
        case .missingCredentials:
            "Missing SSH key credentials"
        case .needsInteractiveAuth:
            if target.authMethod == "keyboardInteractive" {
                "Needs interactive 2FA login"
            } else {
                "Needs login or host key trust"
            }
        case .commandFailed(let message):
            message
        }
    }

    private nonisolated static func conciseUnreachableReason(
        for error: Error,
        hostLabel: String
    ) -> String {
        let raw = error.localizedDescription
            .replacingOccurrences(of: "\(hostLabel): ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = raw.lowercased()
        if lower.contains("timed out") || lower.contains("timeout") {
            return "Offline / timed out"
        }
        if lower.contains("could not reach") || lower.contains("connection") {
            return "Offline / unreachable"
        }
        return raw.isEmpty ? "Offline / unreachable" : raw
    }

    private var proPromptView: some View {
        ProFeatureGateView(
            symbolName: "sparkles",
            title: "AI Agent Sessions",
            subtitle: "Launch, monitor, and reattach Claude Code, Antigravity, Codex, Aider & OpenCode in persistent tmux sessions.",
            features: [
                ProFeatureItem(
                    icon: "terminal.fill",
                    tint: palette.proBrandAmber,
                    title: "Persistent tmux Sessions",
                    detail: "Start or reattach remote coding agents across background drops without losing context."
                ),
                ProFeatureItem(
                    icon: "folder.badge.gearshape",
                    tint: palette.running,
                    title: "Remote Folder Picker & Presets",
                    detail: "Browse server directories, star project favorites, and save custom agent CLIs."
                ),
                ProFeatureItem(
                    icon: "text.bubble.fill",
                    tint: palette.healthy,
                    title: "Quick Actions & Prompt Composer",
                    detail: "1-tap Approve, Deny, Esc, Shift+Tab, /compact, and multi-line voice-ready prompt pasting."
                ),
            ],
            theme: theme,
            onUnlock: { showingPaywall = true }
        )
    }
}

/// Compact sheet for broadcasting a single prompt to all active sessions in a workspace.
private struct WorkspaceBroadcastPromptSheet: View {
    let group: AgentWorkspaceGroup
    let targetCount: Int
    let theme: TerminalTheme
    let onSend: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var promptText = ""
    @FocusState private var isFocused: Bool

    private var palette: ProDesign.Palette {
        ProDesign.Palette(theme: theme)
    }

    private var canSend: Bool {
        targetCount > 0 && !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.proBrandAmber)
                    Text("Sending to \(targetCount) active \(targetCount == 1 ? "session" : "sessions") in \(group.title)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                TextField("Broadcast a prompt to all workspace agents…", text: $promptText, axis: .vertical)
                    .lineLimit(2...6)
                    .textInputAutocapitalization(.sentences)
                    .focused($isFocused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        palette.inputFill,
                        in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                            .strokeBorder(
                                isFocused ? palette.proBrandAmber.opacity(0.75) : palette.borderSubtle,
                                lineWidth: isFocused ? 1.5 : 1
                            )
                    )

                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("Broadcast · \(group.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        AppHaptics.impact(.medium)
                        onSend(trimmed)
                        dismiss()
                    } label: {
                        Label("Send All", systemImage: "paperplane.fill")
                            .fontWeight(.semibold)
                    }
                    .tint(palette.proBrandAmber)
                    .disabled(!canSend)
                }
            }
        }
        .presentationDetents([.height(260), .medium])
        .presentationDragIndicator(.visible)
        .onAppear {
            DispatchQueue.main.async {
                isFocused = true
            }
        }
    }
}
