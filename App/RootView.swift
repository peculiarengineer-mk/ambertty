import SSHKit
import Store
import SwiftData
import SwiftUI
import TermUI
import UIKit

@MainActor
private final class WorkspaceSessionActions {
    var openSessionTab: ((UUID) -> Void)?
    var connectHost: ((Host) -> Void)?
}

private struct SessionActionsBridgeReader: View {
    let bridge: WorkspaceSessionActions
    @Environment(\.openSessionTab) private var openSessionTab
    @Environment(\.connectHost) private var connectHost
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let _ = syncBridge()
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                syncBridge()
            }
            .onChange(of: horizontalSizeClass) { _, _ in
                syncBridge()
            }
            .onChange(of: verticalSizeClass) { _, _ in
                syncBridge()
            }
    }

    private func syncBridge() {
        bridge.openSessionTab = openSessionTab
        bridge.connectHost = connectHost
    }
}

struct RootView: View {
    private enum AppTab: Int, CaseIterable, Hashable {
        case hosts = 1
        case agents = 2
        case cloud = 3
        case keys = 4
        case settings = 5

        init(section: GlobalQuickSwitcherSection) {
            switch section {
            case .hosts: self = .hosts
            case .agents: self = .agents
            case .cloud: self = .cloud
            case .keys: self = .keys
            case .settings: self = .settings
            }
        }

        var title: String {
            switch self {
            case .hosts: "Hosts"
            case .agents: "Agents"
            case .cloud: "Cloud"
            case .keys: "Keys"
            case .settings: "Settings"
            }
        }

        var systemImage: String {
            switch self {
            case .hosts: "server.rack"
            case .agents: "sparkles"
            case .cloud: "cloud.fill"
            case .keys: "key.fill"
            case .settings: "gearshape.fill"
            }
        }
    }

    private struct QuickSwitcherVNCLaunch: Identifiable {
        let saved: VNCSavedConnection
        let tunnelConnection: SSHConnection?

        var id: UUID { saved.id }
    }

    private struct PendingQuickSwitcherVNCTunnel: Identifiable {
        let id = UUID()
        let sshHost: Host
        let savedVNC: VNCSavedConnection
    }

    @Environment(AppLockManager.self) private var appLock
    @Environment(SessionManager.self) private var sessions
    @Environment(ProStore.self) private var proStore
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Host.label) private var hosts: [Host]
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @AppStorage(AppearanceSettings.keepScreenAwakeKey) private var keepScreenAwake = AppearanceSettings.defaultKeepScreenAwake
    @AppStorage("onboarding.completed") private var onboardingCompleted = false
    @State private var selectedTab: AppTab = .hosts
    @State private var pendingTabOverride: AppTab?
    @State private var showingWelcome = false
    @State private var showingQuickSwitcher = false
    @State private var lastFocusedSessionID: UUID?
    @State private var pendingVNCAfterDismiss: GlobalQuickSwitcherVNCEntry?
    @State private var activeQuickSwitcherVNC: QuickSwitcherVNCLaunch?
    @State private var pendingQuickSwitcherVNCTunnel: PendingQuickSwitcherVNCTunnel?
    @State private var queuedQuickSwitcherVNC: QuickSwitcherVNCLaunch?
    @State private var showingQuickSwitcherPaywall = false
    @State private var sessionActions = WorkspaceSessionActions()
    @State private var screenAwake = ScreenAwakeController()

    static func canPresentQuickSwitcher(showingWelcome: Bool, isAppLocked: Bool) -> Bool {
        !showingWelcome && !isAppLocked
    }

    static func shouldShowActiveSessionPill(
        hasPill: Bool,
        isPresentingAgentControl: Bool
    ) -> Bool {
        hasPill && !isPresentingAgentControl
    }

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var blockedAgentsCount: Int {
        _ = sessions.cacheRevision
        let cached = AISessionCacheStore.load(defaults: sessions.cacheDefaults)
        return AgentInboxReducer.blockedCount(
            liveSessions: sessions.sessions,
            cachedSessions: cached
        )
    }

    private var quickSwitcherInputs: GlobalQuickSwitcherInputs {
        _ = sessions.cacheRevision
        let cached = AISessionCacheStore.load(defaults: sessions.cacheDefaults)
        let pinnedIDs = PinnedHostsStore.loadPinnedIDs()
        let vncList = VNCSavedConnectionStore.loadAll()
        let snippets = SnippetStore.load()
        return GlobalQuickSwitcherEngine.makeInputs(
            liveSessions: sessions.sessions,
            cachedAISessions: cached,
            hosts: hosts,
            pinnedHostIDs: pinnedIDs,
            vncConnections: vncList,
            snippets: snippets
        )
    }

    var body: some View {
        ZStack {
            SessionTabsView(
                onFocusHosts: {
                    if let override = pendingTabOverride {
                        pendingTabOverride = nil
                        selectedTab = override
                    } else {
                        selectedTab = .hosts
                    }
                },
                onFocusAgents: { selectedTab = .agents }
            ) { activeSessionPill in // wiring: T8
                TabView(selection: $selectedTab) {
                    Tab(AppTab.hosts.title, systemImage: AppTab.hosts.systemImage, value: AppTab.hosts) {
                        tabContent(activeSessionPill: activeSessionPill) {
                            HostListView() // wiring: T7
                                #if DEBUG
                                .toolbar {
                                    ToolbarItem(placement: .topBarLeading) {
                                        NavigationLink("Debug", destination: DebugConnectView()) // wiring: T5
                                    }
                                }
                                #endif
                        }
                    }

                    Tab(AppTab.agents.title, systemImage: AppTab.agents.systemImage, value: AppTab.agents) {
                        tabContent(activeSessionPill: activeSessionPill) {
                            AgentsDashboardView()
                        }
                    }
                    .badge(blockedAgentsCount)

                    Tab(AppTab.cloud.title, systemImage: AppTab.cloud.systemImage, value: AppTab.cloud) {
                        tabContent(activeSessionPill: activeSessionPill) {
                            CloudTabView()
                        }
                    }

                    Tab(AppTab.keys.title, systemImage: AppTab.keys.systemImage, value: AppTab.keys) {
                        tabContent(activeSessionPill: activeSessionPill) {
                            KeyListView()
                        }
                    }

                    Tab(AppTab.settings.title, systemImage: AppTab.settings.systemImage, value: AppTab.settings) {
                        tabContent(activeSessionPill: activeSessionPill) {
                            SettingsView() // wiring: T10
                        }
                    }
                }
                .tabViewStyle(.sidebarAdaptable)
                .background { workspaceKeyboardShortcuts }
                .background { SessionActionsBridgeReader(bridge: sessionActions) }
            } // wiring: T8
            .background { globalQuickSwitcherShortcut }

            if showingQuickSwitcher {
                Color.black.opacity(0.58)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismissQuickSwitcher()
                    }
                    .transition(.opacity)
                    .zIndex(99)

                quickSwitcherSpotlightOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(100)
            }
        }
        .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
        .tint(palette.accent)
        .modifier(PrivacyBlurModifier())
        .onAppear {
            if !onboardingCompleted {
                showingWelcome = true
            }
            syncScreenAwake()
        }
        .onChange(of: keepScreenAwake) { _, _ in
            syncScreenAwake()
        }
        .onChange(of: scenePhase) { _, _ in
            syncScreenAwake()
        }
        .onChange(of: appLock.isLocked) { _, isLocked in
            if isLocked {
                dismissQuickSwitcher()
            }
            syncScreenAwake()
        }
        .onChange(of: showingWelcome) { _, isShowingWelcome in
            if isShowingWelcome {
                dismissQuickSwitcher()
            }
        }
        .onChange(of: showingQuickSwitcher) { wasShowing, isShowing in
            if wasShowing && !isShowing {
                handleQuickSwitcherDismiss()
            }
        }
        .onDisappear {
            screenAwake.disable()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("TermAppReplayOnboarding"))) { _ in
            showingWelcome = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .termPresentGlobalQuickSwitcher)) { _ in
            presentQuickSwitcherIfAllowed()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("termapp.openQuickSwitcher"))) { _ in
            presentQuickSwitcherIfAllowed()
        }
        .onOpenURL { url in
            if let link = TermAppDeepLink.parse(url) {
                DeepLinkRouter.shared.enqueue(link)
            }
        }
        .sheet(isPresented: $showingWelcome, onDismiss: {
            onboardingCompleted = true
        }) {
            WelcomeSheetView()
                .interactiveDismissDisabled(false)
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
        }
        .sheet(item: $pendingQuickSwitcherVNCTunnel, onDismiss: {
            guard let next = queuedQuickSwitcherVNC else { return }
            queuedQuickSwitcherVNC = nil
            activeQuickSwitcherVNC = next
        }) { pending in
            NavigationStack {
                HostConnectionView(
                    host: pending.sshHost,
                    onConnected: { liveID in
                        if let live = sessions.session(id: liveID),
                           let sshConn = live.session as? SSHConnection {
                            queuedQuickSwitcherVNC = QuickSwitcherVNCLaunch(
                                saved: pending.savedVNC,
                                tunnelConnection: sshConn
                            )
                        } else {
                            queuedQuickSwitcherVNC = nil
                        }
                        pendingQuickSwitcherVNCTunnel = nil
                    },
                    onCancel: {
                        queuedQuickSwitcherVNC = nil
                        pendingQuickSwitcherVNCTunnel = nil
                    }
                )
                .navigationTitle("SSH Tunnel")
                .navigationBarTitleDisplayMode(.inline)
            }
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(palette.accent)
        }
        .fullScreenCover(item: $activeQuickSwitcherVNC) { launch in
            VNCViewerView(
                savedConnection: launch.saved,
                tunnelSSHConnection: launch.tunnelConnection
            )
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
        }
        .sheet(isPresented: $showingQuickSwitcherPaywall) {
            ProPaywallView()
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
        }
    }

    private var quickSwitcherSpotlightOverlay: some View {
        let switcherStyle = GlobalQuickSwitcherStyle(theme: theme)
        return VStack(spacing: 0) {
            Spacer(minLength: 12)
                .frame(maxHeight: 84)

            GlobalQuickSwitcherView(
                inputs: quickSwitcherInputs,
                lastFocusedSessionID: lastFocusedSessionID,
                theme: theme,
                onDismiss: {
                    dismissQuickSwitcher()
                }
            ) { item in
                handleQuickSwitcherSelection(item)
            }
            .frame(maxWidth: 560, maxHeight: 520)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(switcherStyle.cardSurface)
                    .shadow(color: .black.opacity(switcherStyle.isDark ? 0.62 : 0.22), radius: 36, x: 0, y: 18)
                    .shadow(color: .black.opacity(switcherStyle.isDark ? 0.32 : 0.10), radius: 10, x: 0, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(switcherStyle.hairlineBorder, lineWidth: 1)
            )
            .accessibilityAddTraits(.isModal)

            Spacer(minLength: 12)
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var globalQuickSwitcherShortcut: some View {
        if Self.canPresentQuickSwitcher(showingWelcome: showingWelcome, isAppLocked: appLock.isLocked) {
            ZStack {
                SessionShortcutButton(
                    "Quick Switcher",
                    key: KeyEquivalent("k"),
                    modifiers: .command
                ) {
                    AppHaptics.impact(.light)
                    if showingQuickSwitcher {
                        dismissQuickSwitcher()
                    } else {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
                            showingQuickSwitcher = true
                        }
                    }
                }
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var workspaceKeyboardShortcuts: some View {
        if !showingWelcome && !appLock.isLocked {
            ZStack {
                ForEach(AppTab.allCases, id: \.rawValue) { tab in
                    SessionShortcutButton(
                        "Switch to \(tab.title)",
                        key: KeyEquivalent(Character(String(tab.rawValue))),
                        modifiers: .command
                    ) {
                        if selectedTab != tab {
                            AppHaptics.impact(.light)
                            selectedTab = tab
                        }
                    }
                }
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func presentQuickSwitcherIfAllowed() {
        guard Self.canPresentQuickSwitcher(showingWelcome: showingWelcome, isAppLocked: appLock.isLocked) else {
            return
        }
        AppHaptics.impact(.light)
        withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
            showingQuickSwitcher = true
        }
    }

    private func dismissQuickSwitcher() {
        guard showingQuickSwitcher else { return }
        withAnimation(.easeOut(duration: 0.16)) {
            showingQuickSwitcher = false
        }
    }

    private func focusSessionTab(_ sessionID: UUID) {
        lastFocusedSessionID = sessionID
        if let openTab = sessionActions.openSessionTab {
            openTab(sessionID)
        } else {
            DeepLinkRouter.shared.enqueue(.focusSession(sessionID: sessionID))
        }
    }

    private func navigateToTab(_ targetTab: AppTab) {
        selectedTab = targetTab
        pendingTabOverride = targetTab
        sessions.requestNewTabInMainWindow()
    }

    private func handleQuickSwitcherSelection(_ item: GlobalQuickSwitcherItem) {
        switch item {
        case .openSession(let session):
            AppHaptics.impact(.light)
            focusSessionTab(session.id)

        case .agentSession(let agent):
            AppHaptics.impact(.light)
            if let liveID = agent.liveSessionID, sessions.session(id: liveID) != nil {
                focusSessionTab(liveID)
            } else {
                DeepLinkRouter.shared.enqueue(agent.deepLink)
            }

        case .quickConnect(let target):
            AppHaptics.impact(.light)
            let ephemeral = Host(
                label: target.host,
                hostname: target.host,
                port: target.port,
                username: target.user,
                authMethod: "password"
            )
            if let connect = sessionActions.connectHost {
                connect(ephemeral)
            } else {
                navigateToTab(.hosts)
            }

        case .savedHost(let hostEntry):
            AppHaptics.impact(.light)
            let matching = sessions.sessions.filter { $0.hostID == hostEntry.id }
            if let existing = matching.first(where: { $0.connectionStatus == .connected }) ?? matching.first {
                focusSessionTab(existing.id)
            } else if let host = hosts.first(where: { $0.id == hostEntry.id }),
                      let connect = sessionActions.connectHost {
                connect(host)
            } else {
                DeepLinkRouter.shared.enqueue(.connectHost(hostID: hostEntry.id))
            }

        case .savedVNC(let vncEntry):
            AppHaptics.impact(.light)
            pendingVNCAfterDismiss = vncEntry

        case .snippet(let snippet):
            let hostsByID = Dictionary(hosts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let allEntries = sessions.sessions.map { live in
                GlobalQuickSwitcherSessionEntry(
                    id: live.id,
                    hostID: live.hostID,
                    title: live.title,
                    subtitle: hostsByID[live.hostID]?.hostname ?? "ssh",
                    connectionStatus: live.connectionStatus,
                    isVisible: live.isTerminalVisible,
                    focusRank: max(live.terminalFocusSequence, live.directInputSequence)
                )
            }
            let disposition = GlobalQuickSwitcherEngine.snippetDisposition(
                for: snippet,
                sessions: allEntries,
                lastFocusedSessionID: lastFocusedSessionID
            )
            switch disposition {
            case .runInSession(let sessionID, _, let payloadBytes):
                if let live = sessions.session(id: sessionID) {
                    if !payloadBytes.isEmpty {
                        live.bridge.send(payloadBytes)
                    }
                    AppHaptics.impact(.light)
                    focusSessionTab(live.id)
                } else {
                    UIPasteboard.general.string = snippet.command
                    AppHaptics.notify(.success)
                }

            case .copyToClipboard(let command):
                UIPasteboard.general.string = command
                AppHaptics.notify(.success)
            }

        case .section(let section):
            AppHaptics.impact(.light)
            navigateToTab(AppTab(section: section))
        }
    }

    private func handleQuickSwitcherDismiss() {
        guard let vncEntry = pendingVNCAfterDismiss else { return }
        pendingVNCAfterDismiss = nil

        guard proStore.isProUnlocked else {
            navigateToTab(.hosts)
            showingQuickSwitcherPaywall = true
            return
        }

        let vnc = vncEntry.connection
        guard let tunnelHostID = vnc.sshTunnelHostID else {
            activeQuickSwitcherVNC = QuickSwitcherVNCLaunch(saved: vnc, tunnelConnection: nil)
            return
        }

        if let existingConn = sessions.connectedSession(for: tunnelHostID)?.session as? SSHConnection {
            activeQuickSwitcherVNC = QuickSwitcherVNCLaunch(saved: vnc, tunnelConnection: existingConn)
            return
        }

        if let tunnelHost = hosts.first(where: { $0.id == tunnelHostID }) {
            pendingQuickSwitcherVNCTunnel = PendingQuickSwitcherVNCTunnel(
                sshHost: tunnelHost,
                savedVNC: vnc
            )
        } else {
            navigateToTab(.hosts)
        }
    }

    private func syncScreenAwake() {
        screenAwake.update(
            isEnabled: keepScreenAwake,
            isSceneActive: scenePhase == .active,
            isAppLocked: appLock.isLocked
        )
    }

    private func tabContent<Content: View>(
        activeSessionPill: ActiveSessionPill?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        NavigationStack {
            content()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if Self.shouldShowActiveSessionPill(
                hasPill: activeSessionPill != nil,
                isPresentingAgentControl: sessions.isPresentingAgentControl
            ), let activeSessionPill {
                activeSessionPill
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}
