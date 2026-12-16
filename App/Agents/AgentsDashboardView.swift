import SwiftUI
import SwiftData
import SSHKit
import Store
import TermUI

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
        var previewLines: [String] = []
        var blockedPrompt: String? = nil
        var acknowledgedAt: Date? = nil
        var lastPreviewHash: String? = nil
        var workspaceNameOverride: String? = nil

        var id: String { "\(hostID.uuidString)::\(session.sessionName)" }
    }

    private struct ScanTaskID: Equatable {
        let hostIDs: [UUID]
        let isProUnlocked: Bool
    }

    private struct AutoPollTaskID: Equatable {
        let isProUnlocked: Bool
        let autoRefreshEnabled: Bool
        let scenePhase: ScenePhase
        let hostCount: Int
    }

    private struct LaunchSheetTarget: Identifiable {
        let id = UUID()
        let initialHost: Host?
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
        var herdrDetected: Bool? = nil
        var herdrEnrichmentsBySessionName: [String: HerdrEnrichment] = [:]

        var id: UUID { hostID }
    }

    @Environment(SessionManager.self) private var sessionManager
    @Environment(ProStore.self) private var proStore
    @Environment(\.openSessionTab) private var openSessionTab
    @Environment(\.connectHost) private var connectHost
    @Environment(\.launchAIAgent) private var launchAIAgent
    @Environment(\.runTerminalCommand) private var runTerminalCommand
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @AppStorage("agents.inbox.groupingMode") private var groupingModeRaw: String = AgentInboxGroupingMode.byPriority.rawValue
    @AppStorage("agents.inbox.autoRefreshEnabled") private var autoRefreshEnabled: Bool = true
    @Query(sort: \Host.label) private var hosts: [Host]

    @State private var remoteSessions: [DiscoveredSession] = []
    @State private var scanOutcomes: [HostScanOutcome] = []
    @State private var isScanning = false
    @State private var isBackgroundPolling = false
    @State private var hasScannedOnce = false
    @State private var scanGeneration = 0
    @State private var selectedFilter: AgentInboxFilter = .all
    @State private var collapsedWorkspaces: Set<String> = []
    @State private var previousInboxSnapshot: [AgentInboxItem] = []
    @State private var hasInitializedTransitionBaseline = false
    @State private var hostHasHerdr: [UUID: Bool] = [:]
    @State private var localReadState: [String: (acknowledgedAt: Date, lastPreviewHash: String?)] = [:]
    @State private var dispatchingActions: [String: AgentInboxQuickAction] = [:]
    @State private var replyTarget: AgentInboxItem?
    @State private var killingTarget: KillTarget?
    @State private var killingSessionIDs: Set<String> = []
    @State private var killError: String?
    @State private var launchSheetTarget: LaunchSheetTarget?
    @State private var showingPaywall = false

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var doneBlue: Color {
        palette.isDark
            ? Color(red: 0x0A / 255.0, green: 0x84 / 255.0, blue: 0xFF / 255.0)
            : Color(red: 0x00 / 255.0, green: 0x66 / 255.0, blue: 0xCC / 255.0)
    }

    private var groupingMode: AgentInboxGroupingMode {
        AgentInboxGroupingMode(rawValue: groupingModeRaw) ?? .byPriority
    }

    private var groupingModeBinding: Binding<AgentInboxGroupingMode> {
        Binding(
            get: { AgentInboxGroupingMode(rawValue: groupingModeRaw) ?? .byPriority },
            set: { groupingModeRaw = $0.rawValue }
        )
    }

    private var liveSessions: [LiveSession] {
        sessionManager.sessions
    }

    private var plainLiveSessions: [LiveSession] {
        liveSessions.filter { $0.aiAgentContext == nil }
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
            let rawStatus = AgentInboxReducer.inboxStatus(for: live.agentActivityState)
            let liveBlockedPrompt: String? = {
                if case .waitingForApproval(let prompt) = live.agentActivityState {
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
                rawStatus: remote.inboxStatus,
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

    private var filteredInboxItems: [AgentInboxItem] {
        AgentInboxReducer.filter(allInboxItems, by: selectedFilter)
    }

    private var inboxSections: [AgentInboxSection] {
        AgentInboxReducer.groupedSections(from: filteredInboxItems)
    }

    private var workspaceGroups: [AgentWorkspaceGroup] {
        AgentInboxReducer.groupedWorkspaces(from: filteredInboxItems)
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
        Group {
            if proStore.isProUnlocked {
                dashboardList
            } else {
                proPromptView
            }
        }
        .navigationTitle("Agents")
        .toolbar {
            if proStore.isProUnlocked {
                ToolbarItem(placement: .topBarLeading) {
                    if isScanning {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Syncing…")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Syncing remote tmux sessions")
                    } else if !hosts.isEmpty {
                        autoRefreshToolbarMenu
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        AppHaptics.impact(.light)
                        Task { await scanAllHosts() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .minTapTarget()
                    }
                    .accessibilityLabel("Refresh sessions")
                    .disabled(hosts.isEmpty || isScanning)

                    Button {
                        AppHaptics.impact(.light)
                        launchSheetTarget = LaunchSheetTarget(initialHost: nil)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Launch AI Agent")
                    .disabled(hosts.isEmpty)
                }
            }
        }
        .sheet(item: $launchSheetTarget) { target in
            LaunchAIAgentSheet(
                initialHost: target.initialHost,
                onTmuxInstalled: { hostID in
                    Task { await rescanHost(id: hostID) }
                }
            )
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(palette.accent)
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
        .confirmationDialog(
            "Kill remote tmux session?",
            isPresented: Binding(get: { killingTarget != nil }, set: { if !$0 { killingTarget = nil } }),
            titleVisibility: .visible,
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
        .onAppear {
            guard proStore.isProUnlocked else { return }
            loadCachedSessionsIfNeeded()
        }
        .task(id: ScanTaskID(hostIDs: hosts.map(\.id), isProUnlocked: proStore.isProUnlocked)) {
            guard proStore.isProUnlocked else { return }
            loadCachedSessionsIfNeeded()
            AgentNotificationManager.shared.requestAuthorizationIfNeeded()
            await scanAllHosts()
        }
        .task(id: AutoPollTaskID(
            isProUnlocked: proStore.isProUnlocked,
            autoRefreshEnabled: autoRefreshEnabled,
            scenePhase: scenePhase,
            hostCount: hosts.count
        )) {
            guard proStore.isProUnlocked,
                  autoRefreshEnabled,
                  scenePhase == .active,
                  hosts.count > 0 else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(15))
                } catch {
                    return
                }
                guard !Task.isCancelled,
                      scenePhase == .active,
                      autoRefreshEnabled,
                      proStore.isProUnlocked else { return }
                guard !isScanning, !isBackgroundPolling, dispatchingActions.isEmpty, killingSessionIDs.isEmpty else { continue }
                await scanAllHosts(silent: true)
            }
        }
    }

    private var autoRefreshToolbarMenu: some View {
        let isLive = autoRefreshEnabled && scenePhase == .active
        return Menu {
            Section(autoRefreshEnabled ? "Auto-Refresh: Every 15s" : "Auto-Refresh: Paused") {
                Button {
                    AppHaptics.impact(.light)
                    autoRefreshEnabled.toggle()
                } label: {
                    Label(
                        autoRefreshEnabled ? "Pause Auto-Refresh" : "Resume Auto-Refresh (15s)",
                        systemImage: autoRefreshEnabled ? "pause.circle" : "play.circle"
                    )
                }

                Button {
                    AppHaptics.impact(.light)
                    Task { await scanAllHosts() }
                } label: {
                    Label("Refresh Now", systemImage: "arrow.clockwise")
                }
                .disabled(isScanning)
            }
        } label: {
            HStack(spacing: 5) {
                if isLive {
                    ProStatusLED(color: palette.healthy, size: 6, glow: true)
                    Text("15s")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    Image(systemName: "pause.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(palette.neutral)
                    Text("Paused")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(palette.inputFill, in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityLabel(autoRefreshEnabled ? "Auto-Refresh: 15s" : "Auto-Refresh: Paused")
    }

    private var dashboardList: some View {
        let hasDisplayedInboxItems = groupingMode == .byPriority
            ? !inboxSections.isEmpty
            : !workspaceGroups.isEmpty

        return List {
            switch groupingMode {
            case .byPriority:
                ForEach(inboxSections) { section in
                    Section {
                        ForEach(section.items) { item in
                            inboxCardRow(item)
                        }
                    } header: {
                        inboxSectionHeader(section)
                    }
                }

            case .byWorkspace:
                ForEach(workspaceGroups) { group in
                    let isCollapsed = collapsedWorkspaces.contains(group.id)
                    Section {
                        if !isCollapsed {
                            ForEach(group.items) { item in
                                inboxCardRow(item)
                            }
                        }
                    } header: {
                        workspaceSectionHeader(group, isCollapsed: isCollapsed)
                    }
                }
            }

            if !allInboxItems.isEmpty && !hasDisplayedInboxItems {
                Section {
                    VStack(spacing: 10) {
                        Text("No \(selectedFilter.title.lowercased()) agents right now.")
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
                        .tint(palette.accent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                }
            }

            if !plainLiveSessions.isEmpty {
                Section("Live Terminal Sessions") {
                    ForEach(plainLiveSessions) { live in
                        liveSessionRow(live)
                    }
                }
            }

            if !otherTmuxSessions.isEmpty {
                Section {
                    ForEach(otherTmuxSessions) { item in
                        otherTmuxSessionRow(item)
                    }
                } header: {
                    sectionHeader("Other tmux Sessions", showSpinner: isScanning && allInboxItems.isEmpty)
                } footer: {
                    if hostScanIssues.isEmpty {
                        Text("Tap to attach in a terminal tab, or swipe to kill a session.")
                    }
                }
            }

            if !hostScanIssues.isEmpty {
                Section {
                    ForEach(hostScanIssues) { outcome in
                        hostScanStatusRow(outcome)
                    }
                } header: {
                    sectionHeader(
                        "Host Scan Status",
                        showSpinner: isScanning && allInboxItems.isEmpty && otherTmuxSessions.isEmpty
                    )
                } footer: {
                    Text("Connect once to trust host keys or sign in, then pull down to refresh.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !allInboxItems.isEmpty {
                VStack(spacing: 0) {
                    Picker("Group By", selection: groupingModeBinding) {
                        ForEach(AgentInboxGroupingMode.allCases) { mode in
                            Text(mode.title)
                                .tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                    .background(.bar)

                    AgentInboxFilterBar(
                        selectedFilter: $selectedFilter,
                        totalCount: allInboxItems.count,
                        blockedCount: AgentInboxReducer.count(of: .blocked, in: allInboxItems),
                        workingCount: AgentInboxReducer.count(of: .working, in: allInboxItems),
                        doneCount: AgentInboxReducer.count(of: .done, in: allInboxItems),
                        idleCount: AgentInboxReducer.count(of: .idle, in: allInboxItems),
                        theme: theme
                    )
                }
            }
        }
        .refreshable {
            await scanAllHosts()
        }
        .overlay {
            if allInboxItems.isEmpty && plainLiveSessions.isEmpty && otherTmuxSessions.isEmpty && hostScanIssues.isEmpty && !isScanning {
                if hosts.isEmpty {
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

    private func inboxSectionHeader(_ section: AgentInboxSection) -> some View {
        HStack(spacing: 6) {
            if section.status == .blocked {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.proBrandAmber)
                    .accessibilityHidden(true)
            }
            Text(section.title)
                .foregroundStyle(section.status == .blocked ? palette.proBrandAmber : .secondary)
            Text("(\(section.items.count))")
                .foregroundStyle(.secondary)
            if isScanning && section.status == inboxSections.first?.status {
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

        return Button {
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
                        workspaceStatusPill("\(group.blockedCount) Blocked", tint: palette.proBrandAmber)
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

    private func inboxCardRow(_ item: AgentInboxItem) -> some View {
        let isKilling = killingSessionIDs.contains(item.id)

        return AgentInboxCardView(
            item: item,
            theme: theme,
            activeAction: dispatchingActions[item.id],
            onApprove: {
                Task { await performQuickAction(.approve, on: item) }
            },
            onDeny: {
                Task { await performQuickAction(.deny, on: item) }
            },
            onReply: {
                replyTarget = item
            },
            onOpen: {
                openInboxItem(item, forceNewTab: false)
            },
            onMarkRead: {
                markInboxItemRead(item)
            }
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
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .contextMenu {
            Button(item.isLive ? "Open" : (item.isCached ? "Reattach" : "Attach"), systemImage: "terminal") {
                AppHaptics.impact(.light)
                openInboxItem(item, forceNewTab: !item.isLive)
            }
            if item.status == .done {
                Button("Mark Read", systemImage: "checkmark.circle") {
                    markInboxItemRead(item)
                }
            }
            if item.isCached {
                Button("Forget", systemImage: "trash", role: .destructive) {
                    forgetCachedSession(hostID: item.hostID, sessionName: item.sessionName, id: item.id)
                }
            } else {
                Button("Kill Session", systemImage: "xmark.octagon", role: .destructive) {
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
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                AppHaptics.impact(.light)
                openInboxItem(item, forceNewTab: false)
            } label: {
                Label(item.isLive ? "Open" : (item.isCached ? "Reattach" : "Attach"), systemImage: "terminal")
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

        // Fast path: send directly to an active connected in-app LiveSession.
        if let liveID = item.liveSessionID,
           let live = sessionManager.session(id: liveID),
           live.connectionStatus == .connected {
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

    private func sectionHeader(_ title: String, showSpinner: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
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
        let subtitle = liveSessionSubtitle(for: live)

        return Button {
            AppHaptics.impact(.light)
            openSessionTab(live.id)
        } label: {
            HStack(spacing: 12) {
                ProSquircleIcon(
                    symbolName: symbol,
                    tint: tint,
                    size: .row,
                    theme: theme
                )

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
        let ledColor = item.isCached
            ? palette.neutral
            : (session.isAttached ? palette.healthy : palette.proBrandAmber)
        let activityDate = session.lastActivityAt ?? session.createdAt

        return Button {
            AppHaptics.impact(.light)
            onAttach(false)
        } label: {
            HStack(spacing: 12) {
                ProSquircleIcon(
                    symbolName: iconSymbol,
                    tint: iconTint,
                    size: .row,
                    theme: theme
                )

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

    private func forgetCachedSession(_ item: DiscoveredSession) {
        forgetCachedSession(hostID: item.hostID, sessionName: item.session.sessionName, id: item.id)
    }

    private func forgetCachedSession(hostID: UUID, sessionName: String, id: String) {
        AppHaptics.impact(.light)
        remoteSessions.removeAll { $0.id == id || ($0.hostID == hostID && $0.session.sessionName == sessionName) }
        localReadState.removeValue(forKey: id)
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

    private func killSession(_ target: KillTarget) async {
        guard !killingSessionIDs.contains(target.id) else { return }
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

            let matchingLiveIDs = Self.matchingLiveSessionIDs(
                for: target,
                in: sessionManager.sessions
            )
            for liveID in matchingLiveIDs {
                sessionManager.close(liveID)
            }

            let dedupKey = AgentInboxReducer.deduplicationKey(hostID: target.hostID, sessionName: target.sessionName)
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

            sessionManager.noteCacheChanged()
            AppHaptics.notify(.success)
            await rescanHost(id: target.hostID)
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

    private func applyStreamingOutcome(_ outcome: HostScanOutcome) {
        if let detected = outcome.herdrDetected {
            hostHasHerdr[outcome.hostID] = detected
        }

        let hostSessions = Self.applyScanOutcomes(
            [outcome],
            cacheDefaults: sessionManager.cacheDefaults
        )
        if let existingIndex = scanOutcomes.firstIndex(where: { $0.hostID == outcome.hostID }) {
            scanOutcomes[existingIndex] = outcome
        } else {
            scanOutcomes.append(outcome)
        }

        var updatedSessions = remoteSessions.filter { $0.hostID != outcome.hostID }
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
                let existingReadBySession: [String: (acknowledgedAt: Date?, lastPreviewHash: String?)] = Dictionary(
                    (cachedByHost[outcome.hostID] ?? []).map {
                        ($0.sessionName, ($0.acknowledgedAt, $0.lastPreviewHash))
                    },
                    uniquingKeysWith: { first, _ in first }
                )

                let discoveredCached = outcome.sessions
                    .filter(\.isAISession)
                    .map { session in
                        let peek = outcome.peeksBySessionName[session.sessionName]
                        let enrichment = outcome.herdrEnrichmentsBySessionName[session.sessionName]
                        let snippet = peek.flatMap { $0.previewSnippet.isEmpty ? nil : $0.previewSnippet }
                        let rawStatus = enrichment?.status ?? peek?.status
                        return CachedAISession(
                            hostID: outcome.hostID,
                            hostLabel: outcome.hostLabel,
                            sessionName: session.sessionName,
                            agentSlug: session.agentSlug,
                            projectSlug: session.projectSlug,
                            currentPath: session.currentPath,
                            isTermAppManaged: session.isTermAppManaged,
                            detectedCommand: session.detectedCommand,
                            lastSeenAt: session.lastActivityAt ?? session.createdAt ?? now,
                            wasOpenInApp: false,
                            lastInboxStatus: rawStatus,
                            previewSnippet: snippet
                        )
                    }
                AISessionCacheStore.replaceRemoteSessions(
                    for: outcome.hostID,
                    with: discoveredCached,
                    defaults: cacheDefaults
                )
                for session in outcome.sessions {
                    let peek = outcome.peeksBySessionName[session.sessionName]
                    let enrichment = outcome.herdrEnrichmentsBySessionName[session.sessionName]
                    let previewLines = peek?.previewLines ?? []
                    let snippet = peek.flatMap { $0.previewSnippet.isEmpty ? nil : $0.previewSnippet }
                        ?? previewSnippet(from: previewLines)
                    let readState = existingReadBySession[session.sessionName]
                    let rawStatus = enrichment?.status ?? peek?.status ?? .idle
                    let effectiveStatus = AgentInboxReducer.effectiveStatus(
                        rawStatus: rawStatus,
                        acknowledgedAt: readState?.acknowledgedAt,
                        previewSnippet: snippet,
                        lastPreviewHash: readState?.lastPreviewHash
                    )
                    discovered.append(
                        DiscoveredSession(
                            hostID: outcome.hostID,
                            hostLabel: outcome.hostLabel,
                            session: session,
                            isCached: false,
                            inboxStatus: effectiveStatus,
                            previewLines: previewLines,
                            blockedPrompt: peek?.blockedPrompt,
                            acknowledgedAt: readState?.acknowledgedAt,
                            lastPreviewHash: readState?.lastPreviewHash,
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
            previewLines: previewLines,
            blockedPrompt: status == .blocked ? previewLines.last : nil,
            acknowledgedAt: entry.acknowledgedAt,
            lastPreviewHash: entry.lastPreviewHash
        )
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

            let agentSlug: String
            let projectSlug: String
            if isManaged {
                let parsed = parseManagedSessionSlugs(entry.sessionName)
                agentSlug = parsed.agentSlug
                projectSlug = parsed.projectSlug
            } else if let cmd = normalizedCmd, let matchedSlug = commandLookup[cmd] {
                agentSlug = matchedSlug
                projectSlug = resolvedPath.map { TMuxSessionHelper.projectSlug(from: $0) } ?? entry.sessionName
            } else {
                agentSlug = ""
                projectSlug = resolvedPath.map { TMuxSessionHelper.projectSlug(from: $0) } ?? entry.sessionName
            }

            sessions.append(
                TMuxSessionHelper.RemoteAISession(
                    sessionName: entry.sessionName,
                    agentSlug: agentSlug,
                    projectSlug: projectSlug,
                    isAttached: false,
                    windowCount: 1,
                    createdAt: nil,
                    lastActivityAt: Date(),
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
            peeksBySessionName: peeksByName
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
