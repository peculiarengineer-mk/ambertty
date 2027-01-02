import SSHKit
import SwiftUI
import SwiftData
import Store
import TermUI

struct QuickConnectTarget: Equatable, Sendable {
    let user: String
    let host: String
    let port: Int

    private static let benignNoArgFlags: Set<Character> = ["A", "a", "v", "C", "t", "T", "4", "6", "q", "N", "n"]
    private static let benignArgFlags: Set<String> = ["-i", "-J", "-o"]

    var display: String {
        port == 22 ? "\(user)@\(host)" : "\(user)@\(host):\(String(port))"
    }

    static func parse(_ input: String) -> QuickConnectTarget? {
        guard let details = parseDetailed(input) else { return nil }
        return QuickConnectTarget(user: details.user, host: details.host, port: details.port)
    }

    static func extractExplicitUser(from input: String) -> String? {
        parseDetailed(input)?.explicitUser
    }

    static func extractExplicitPort(from input: String) -> Int? {
        parseDetailed(input)?.explicitPort
    }

    private struct DetailedTarget {
        let user: String
        let explicitUser: String?
        let host: String
        let port: Int
        let explicitPort: Int?
    }

    private static func parseDetailed(_ input: String) -> DetailedTarget? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return nil }

        var sawSSHCommandOrScheme = false
        if tokens[0].lowercased() == "ssh" {
            sawSSHCommandOrScheme = true
            tokens.removeFirst()
            guard !tokens.isEmpty else { return nil }
        }

        var flagPort: Int?
        var flagUser: String?
        var endpointToken: String?
        var index = 0

        while index < tokens.count {
            let token = tokens[index]
            if token == "-p" {
                guard flagPort == nil,
                      index + 1 < tokens.count,
                      let parsedPort = validPort(tokens[index + 1]) else {
                    return nil
                }
                flagPort = parsedPort
                index += 2
            } else if token.hasPrefix("-p"), token.count > 2 {
                guard flagPort == nil,
                      let parsedPort = validPort(String(token.dropFirst(2))) else {
                    return nil
                }
                flagPort = parsedPort
                index += 1
            } else if token == "-l" {
                guard flagUser == nil, index + 1 < tokens.count else {
                    return nil
                }
                let candidateUser = tokens[index + 1]
                guard !candidateUser.isEmpty,
                      !candidateUser.hasPrefix("-"),
                      !candidateUser.contains("@"),
                      !candidateUser.contains("/") else {
                    return nil
                }
                flagUser = candidateUser
                index += 2
            } else if token.hasPrefix("-l"), token.count > 2 {
                guard flagUser == nil else { return nil }
                let candidateUser = String(token.dropFirst(2))
                guard !candidateUser.isEmpty,
                      !candidateUser.contains("@"),
                      !candidateUser.contains("/") else {
                    return nil
                }
                flagUser = candidateUser
                index += 1
            } else if benignArgFlags.contains(token) {
                guard index + 1 < tokens.count else { return nil }
                index += 2
            } else if benignArgFlags.contains(where: { token.hasPrefix($0) && token.count > $0.count }) {
                index += 1
            } else if token.hasPrefix("-"), token.count >= 2,
                      token.dropFirst().allSatisfy({ benignNoArgFlags.contains($0) }) {
                index += 1
            } else if token.hasPrefix("-") {
                return nil
            } else {
                guard endpointToken == nil else { return nil }
                endpointToken = token
                index += 1
            }
        }

        guard var rawEndpoint = endpointToken else { return nil }
        if rawEndpoint.lowercased().hasPrefix("ssh://") {
            sawSSHCommandOrScheme = true
            rawEndpoint = String(rawEndpoint.dropFirst("ssh://".count))
        }
        if rawEndpoint.hasSuffix("/") {
            rawEndpoint = String(rawEndpoint.dropLast())
        }
        // Reject URLs containing non-root paths or extra slashes (`ssh://host/foo`).
        guard !rawEndpoint.isEmpty, !rawEndpoint.contains("/") else { return nil }

        guard let parsedEndpoint = parseEndpoint(
            rawEndpoint,
            allowMissingUser: sawSSHCommandOrScheme || flagUser != nil
        ) else {
            return nil
        }

        if let flagUser, let inlineUser = parsedEndpoint.user, flagUser != inlineUser {
            return nil
        }
        if let flagPort, let inlinePort = parsedEndpoint.port, flagPort != inlinePort {
            return nil
        }

        let explicitUser = flagUser ?? parsedEndpoint.user
        let resolvedUser = explicitUser ?? "root"
        let explicitPort = flagPort ?? parsedEndpoint.port
        let resolvedPort = explicitPort ?? 22

        return DetailedTarget(
            user: resolvedUser,
            explicitUser: explicitUser,
            host: parsedEndpoint.host,
            port: resolvedPort,
            explicitPort: explicitPort
        )
    }

    private static func parseEndpoint(
        _ token: String,
        allowMissingUser: Bool
    ) -> (user: String?, host: String, port: Int?)? {
        let user: String?
        let hostAndPort: String

        if token.contains("@") {
            let parts = token.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let rawUser = String(parts[0])
            let rawHostPort = String(parts[1])
            guard !rawUser.isEmpty, !rawHostPort.isEmpty else { return nil }
            user = rawUser
            hostAndPort = rawHostPort
        } else {
            guard allowMissingUser else { return nil }
            user = nil
            hostAndPort = token
        }

        if hostAndPort.hasPrefix("[") {
            guard let closeBracket = hostAndPort.firstIndex(of: "]") else { return nil }
            let host = String(hostAndPort[hostAndPort.index(after: hostAndPort.startIndex)..<closeBracket])
            guard !host.isEmpty, !host.contains("@"), !host.contains("/") else { return nil }
            let remainder = hostAndPort[hostAndPort.index(after: closeBracket)...]
            if remainder.isEmpty {
                return (user, host, nil)
            }
            guard remainder.hasPrefix(":"),
                  let port = validPort(String(remainder.dropFirst())) else {
                return nil
            }
            return (user, host, port)
        }

        guard !hostAndPort.hasPrefix("-"),
              !hostAndPort.contains("@"),
              !hostAndPort.contains("/") else {
            return nil
        }

        let hostParts = hostAndPort.split(separator: ":", omittingEmptySubsequences: false)
        switch hostParts.count {
        case 1:
            guard !hostAndPort.isEmpty else { return nil }
            return (user, hostAndPort, nil)
        case 2:
            let host = String(hostParts[0])
            guard !host.isEmpty, let port = validPort(String(hostParts[1])) else { return nil }
            return (user, host, port)
        default:
            // Unbracketed IPv6 literal (e.g. `ssh 2001:db8::1`)
            if isIPv6Literal(hostAndPort) {
                return (user, hostAndPort, nil)
            }
            return nil
        }
    }

    private static func isIPv6Literal(_ value: String) -> Bool {
        var addr = in6_addr()
        return value.withCString { inet_pton(AF_INET6, $0, &addr) == 1 }
    }

    private static func validPort(_ raw: String) -> Int? {
        guard !raw.isEmpty, raw.allSatisfy(\.isNumber),
              let port = Int(raw), (1...65535).contains(port) else {
            return nil
        }
        return port
    }
}

/// Position of a row within a grouped Calm Smoked Carbon section container.
private enum HostGroupedRowPosition: Sendable, Equatable {
    case single
    case first
    case middle
    case last

    static func forIndex(_ index: Int, count: Int) -> HostGroupedRowPosition {
        if count <= 1 { return .single }
        if index == 0 { return .first }
        if index == count - 1 { return .last }
        return .middle
    }
}

/// Draws only the exterior edges of a grouped 16pt-radius section container per row so
/// adjacent rows share a single unbroken 1px border without doubled horizontal seams.
private struct HostGroupedBorderShape: Shape {
    let position: HostGroupedRowPosition
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let inset: CGFloat = 0.5
        let r = max(0, cornerRadius - inset)
        let minX = rect.minX + inset
        let maxX = rect.maxX - inset
        let minY = rect.minY + inset
        let maxY = rect.maxY - inset

        var path = Path()
        switch position {
        case .single:
            path.addRoundedRect(
                in: CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY)),
                cornerSize: CGSize(width: r, height: r),
                style: .continuous
            )

        case .first:
            path.move(to: CGPoint(x: minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: minX, y: minY + r))
            path.addArc(
                center: CGPoint(x: minX + r, y: minY + r),
                radius: r,
                startAngle: .degrees(180),
                endAngle: .degrees(270),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: maxX - r, y: minY))
            path.addArc(
                center: CGPoint(x: maxX - r, y: minY + r),
                radius: r,
                startAngle: .degrees(270),
                endAngle: .degrees(0),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: maxX, y: rect.maxY))

        case .middle:
            path.move(to: CGPoint(x: minX, y: rect.minY))
            path.addLine(to: CGPoint(x: minX, y: rect.maxY))
            path.move(to: CGPoint(x: maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: maxX, y: rect.maxY))

        case .last:
            path.move(to: CGPoint(x: minX, y: rect.minY))
            path.addLine(to: CGPoint(x: minX, y: maxY - r))
            path.addArc(
                center: CGPoint(x: minX + r, y: maxY - r),
                radius: r,
                startAngle: .degrees(180),
                endAngle: .degrees(90),
                clockwise: true
            )
            path.addLine(to: CGPoint(x: maxX - r, y: maxY))
            path.addArc(
                center: CGPoint(x: maxX - r, y: maxY - r),
                radius: r,
                startAngle: .degrees(90),
                endAngle: .degrees(0),
                clockwise: true
            )
            path.addLine(to: CGPoint(x: maxX, y: rect.minY))
        }
        return path
    }
}

/// Calm Smoked Carbon grouped-container background (`#13161B` fill, 16pt continuous corners, 1px `#242933` border, `#1F242D` inset dividers).
private struct HostGroupedRowBackground: View {
    let position: HostGroupedRowPosition
    let theme: TerminalTheme
    var dividerLeadingInset: CGFloat = 62

    private let cornerRadius: CGFloat = 16

    private var palette: ProDesign.Palette {
        ProDesign.Palette(theme: theme)
    }

    private var fillColor: Color {
        palette.isDark
            ? Color(red: 0x13 / 255.0, green: 0x16 / 255.0, blue: 0x1B / 255.0)
            : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var borderColor: Color {
        palette.isDark
            ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
            : palette.borderSubtle
    }

    private var dividerColor: Color {
        palette.isDark
            ? Color(red: 0x1F / 255.0, green: 0x24 / 255.0, blue: 0x2D / 255.0)
            : palette.hairline
    }

    private var rowClipShape: UnevenRoundedRectangle {
        let top: CGFloat = (position == .single || position == .first) ? cornerRadius : 0
        let bottom: CGFloat = (position == .single || position == .last) ? cornerRadius : 0
        return UnevenRoundedRectangle(
            topLeadingRadius: top,
            bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom,
            topTrailingRadius: top,
            style: .continuous
        )
    }

    var body: some View {
        ZStack {
            rowClipShape
                .fill(fillColor)

            HostGroupedBorderShape(position: position, cornerRadius: cornerRadius)
                .stroke(borderColor, lineWidth: 1)
        }
        .overlay(alignment: .bottom) {
            if position == .first || position == .middle {
                Rectangle()
                    .fill(dividerColor)
                    .frame(height: 1)
                    .padding(.leading, dividerLeadingInset)
                    .padding(.trailing, 1)
            }
        }
    }
}

struct HostListView: View {
    static let dismissModalsForDeepLinkNotification = Notification.Name("termapp.dismissModalsForDeepLink")

    @Environment(\.modelContext) private var context
    @Environment(SessionManager.self) private var manager
    @Environment(ProStore.self) private var proStore
    @Environment(\.openSessionTab) private var openSessionTab
    @Environment(\.connectHost) private var connectHost
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @Query(sort: \Host.label) private var hosts: [Host]
    @State private var search = ""
    @FocusState private var isSearchFocused: Bool
    @State private var selectedTag: String?
    @State private var pinnedHostIDs: Set<UUID> = PinnedHostsStore.loadPinnedIDs()
    @State private var editing: Host?
    @State private var adding = false
    @State private var importingConfig = false
    @State private var agentLaunchHost: Host?
    @State private var serverPulseHost: Host?
    @State private var showingPaywall = false
    @State private var deletingHost: Host?
    @State private var deleteError: String?
    @State private var savedVNCConnections: [VNCSavedConnection] = []
    @State private var localSSHKeys: [StoredKey] = []
    @State private var quickConnectKeyID: UUID?
    @State private var addingVNC = false
    @State private var editingVNC: VNCSavedConnection?
    @State private var deletingVNC: VNCSavedConnection?
    @State private var activeVNCLaunch: ActiveVNCLaunch?
    @State private var activeSFTPLaunch: ActiveSFTPLaunch?
    @State private var activePortForwardsLaunch: ActivePortForwardsLaunch?
    @State private var pendingSSHTunnelLaunch: PendingSSHTunnelLaunch?
    @State private var queuedPostTunnelLaunch: QueuedPostTunnelLaunch?

    private enum QueuedPostTunnelLaunch {
        case vnc(ActiveVNCLaunch)
        case sftp(ActiveSFTPLaunch)
        case portForwards(ActivePortForwardsLaunch)
    }

    private enum ActiveVNCLaunch: Identifiable {
        case saved(VNCSavedConnection, tunnelConnection: SSHConnection?)
        case hostSession(SSHConnection, hostID: UUID, hostTitle: String)

        var id: UUID {
            switch self {
            case .saved(let saved, _): saved.id
            case .hostSession(_, let hostID, _): hostID
            }
        }
    }

    private struct ActiveSFTPLaunch: Identifiable {
        let id = UUID()
        let connection: SSHConnection
        let hostID: UUID
        let hostTitle: String
    }

    private struct ActivePortForwardsLaunch: Identifiable {
        let id = UUID()
        let connection: SSHConnection
        let hostID: UUID
        let hostTitle: String
    }

    private enum PendingConnectDestination {
        case savedVNC(VNCSavedConnection)
        case hostVNC
        case sftp
        case portForwards

        var navigationTitle: String {
            switch self {
            case .savedVNC, .hostVNC: "SSH Tunnel"
            case .sftp: "Connect for SFTP"
            case .portForwards: "Connect for Port Forwards"
            }
        }
    }

    private struct PendingSSHTunnelLaunch: Identifiable {
        let id = UUID()
        let sshHost: Host
        let destination: PendingConnectDestination
    }

    private struct HostSyncSignature: Equatable {
        let id: UUID
        let label: String
        let hostname: String
        let username: String
        let tags: [String]
        let source: String
        let updatedAt: Date
    }

    nonisolated static func canPresentVNCEditorUpfront(isProUnlocked: Bool) -> Bool {
        isProUnlocked
    }

    nonisolated static func addVNCMenuTitle(isProUnlocked: Bool) -> String {
        isProUnlocked ? "Add VNC Desktop" : "Add VNC Desktop · PRO"
    }

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var titleColor: Color {
        palette.isDark
            ? Color(red: 0xF1 / 255.0, green: 0xF5 / 255.0, blue: 0xF9 / 255.0)
            : .primary
    }

    private var subtitleColor: Color {
        palette.isDark
            ? Color(red: 0x94 / 255.0, green: 0xA3 / 255.0, blue: 0xB8 / 255.0)
            : .secondary
    }

    private var ellipsisColor: Color {
        palette.isDark
            ? Color(red: 0x64 / 255.0, green: 0x74 / 255.0, blue: 0x8B / 255.0)
            : .secondary
    }

    private var hostSyncSignature: [HostSyncSignature] {
        hosts.map {
            HostSyncSignature(
                id: $0.id,
                label: $0.label,
                hostname: $0.hostname,
                username: $0.username,
                tags: $0.tags,
                source: $0.source,
                updatedAt: $0.updatedAt
            )
        }
    }

    private var quickConnectTarget: QuickConnectTarget? {
        QuickConnectTarget.parse(search)
    }

    private var allTags: [String] {
        let cleaned = hosts.flatMap { normalizedTags(for: $0) }
        return Set(cleaned).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var activeTag: String? {
        guard let selectedTag, allTags.contains(selectedTag) else { return nil }
        return selectedTag
    }

    private var filtered: [Host] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return hosts.filter { host in
            if let activeTag, !normalizedTags(for: host).contains(activeTag) {
                return false
            }
            guard !q.isEmpty else { return true }
            return host.label.localizedCaseInsensitiveContains(q)
                || host.hostname.localizedCaseInsensitiveContains(q)
                || host.username.localizedCaseInsensitiveContains(q)
                || normalizedTags(for: host).contains(where: { $0.localizedCaseInsensitiveContains(q) })
        }
    }

    private var sessionsByHost: [UUID: [LiveSession]] {
        Dictionary(grouping: manager.sessions, by: \.hostID)
    }

    private var connectedHostIDSet: Set<UUID> {
        Set(sessionsByHost.compactMap { key, sessions in
            sessions.isEmpty ? nil : key
        })
    }

    private var partitionedHosts: (pinned: [Host], connected: [Host], sshHosts: [Host]) {
        PinnedHostsStore.partition(
            filtered,
            id: \.id,
            pinnedIDs: pinnedHostIDs,
            connectedIDs: connectedHostIDSet
        )
    }

    private var hostsByID: [UUID: Host] {
        Dictionary(uniqueKeysWithValues: hosts.map { ($0.id, $0) })
    }

    private var filteredVNCConnections: [VNCSavedConnection] {
        guard activeTag == nil else { return [] }
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return savedVNCConnections }
        return savedVNCConnections.filter { vnc in
            if vnc.displayTitle.localizedCaseInsensitiveContains(q)
                || vnc.hostname.localizedCaseInsensitiveContains(q)
                || vnc.endpointSummary.localizedCaseInsensitiveContains(q) {
                return true
            }
            if let tunnelID = vnc.sshTunnelHostID, let tunnelHost = hostsByID[tunnelID] {
                return tunnelHost.label.localizedCaseInsensitiveContains(q)
                    || tunnelHost.hostname.localizedCaseInsensitiveContains(q)
            }
            return false
        }
    }

    var body: some View {
        hostsContent
            .navigationTitle("Hosts")
            .onReceive(NotificationCenter.default.publisher(for: Self.dismissModalsForDeepLinkNotification)) { _ in
                dismissTransientModalsForDeepLink()
            }
            .sheet(isPresented: $adding) {
                NavigationStack {
                    HostEditorView(host: nil)
                }
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
            }
            .sheet(isPresented: $addingVNC) {
                NavigationStack {
                    VNCEditorView(connection: nil, onSaved: reloadSavedVNCConnections)
                }
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
            }
            .sheet(isPresented: $importingConfig) {
                SSHConfigImportView()
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(palette.accent)
            }
            .sheet(item: $editing) { host in
                NavigationStack {
                    HostEditorView(host: host)
                }
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
            }
            .sheet(item: $editingVNC) { vnc in
                NavigationStack {
                    VNCEditorView(
                        connection: vnc,
                        onSaved: reloadSavedVNCConnections,
                        onDeleted: reloadSavedVNCConnections
                    )
                }
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
            }
            .sheet(item: $pendingSSHTunnelLaunch, onDismiss: presentQueuedPostTunnelLaunchIfNeeded) { pending in
                NavigationStack {
                    HostConnectionView(
                        host: pending.sshHost,
                        onConnected: { liveID in
                            if let live = manager.sessions.first(where: { $0.id == liveID }),
                               let sshConn = live.session as? SSHConnection {
                                let title = hostDisplayTitle(for: pending.sshHost)
                                let hostID = pending.sshHost.id
                                switch pending.destination {
                                case .savedVNC(let savedVNC):
                                    queuedPostTunnelLaunch = .vnc(.saved(savedVNC, tunnelConnection: sshConn))
                                case .hostVNC:
                                    queuedPostTunnelLaunch = .vnc(.hostSession(sshConn, hostID: hostID, hostTitle: title))
                                case .sftp:
                                    queuedPostTunnelLaunch = .sftp(
                                        ActiveSFTPLaunch(
                                            connection: sshConn,
                                            hostID: hostID,
                                            hostTitle: title
                                        )
                                    )
                                case .portForwards:
                                    queuedPostTunnelLaunch = .portForwards(
                                        ActivePortForwardsLaunch(
                                            connection: sshConn,
                                            hostID: hostID,
                                            hostTitle: title
                                        )
                                    )
                                }
                            } else {
                                queuedPostTunnelLaunch = nil
                            }
                            pendingSSHTunnelLaunch = nil
                        },
                        onCancel: {
                            queuedPostTunnelLaunch = nil
                            pendingSSHTunnelLaunch = nil
                        }
                    )
                    .navigationTitle(pending.destination.navigationTitle)
                    .navigationBarTitleDisplayMode(.inline)
                }
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
            }
            .fullScreenCover(item: $activeVNCLaunch) { launch in
                Group {
                    switch launch {
                    case .saved(let savedVNC, let tunnelConn):
                        VNCViewerView(savedConnection: savedVNC, tunnelSSHConnection: tunnelConn)
                    case .hostSession(let conn, let hostID, let hostTitle):
                        VNCViewerView(connection: conn, hostID: hostID, hostTitle: hostTitle)
                    }
                }
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            }
            .sheet(item: $activeSFTPLaunch) { launch in
                SFTPBrowserView(connection: launch.connection, hostTitle: launch.hostTitle)
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(palette.accent)
            }
            .sheet(item: $activePortForwardsLaunch) { launch in
                PortForwardsView(
                    connection: launch.connection,
                    hostID: launch.hostID,
                    hostTitle: launch.hostTitle
                )
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
            }
            .sheet(item: $serverPulseHost) { host in
                ServerPulseSheet(host: host)
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(palette.accent)
            }
            .sheet(item: $agentLaunchHost) { host in
                LaunchAIAgentSheet(initialHost: host)
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(palette.accent)
            }
            .sheet(isPresented: $showingPaywall) {
                ProPaywallView()
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(palette.accent)
            }
            .alert("Error", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
                Button("OK") {}
            } message: { Text(deleteError ?? "") }
            .alert(
                "Delete host?",
                isPresented: Binding(
                    get: { deletingHost != nil },
                    set: { if !$0 { deletingHost = nil } }
                ),
                presenting: deletingHost
            ) { host in
                Button("Delete Host", role: .destructive) {
                    delete(host)
                }
                Button("Cancel", role: .cancel) {}
            } message: { host in
                let name = hostDisplayTitle(for: host)
                Text("Deleting \"\(name)\" will also remove its saved password, port-forward rules, and project presets.")
            }
            .alert(
                "Delete VNC desktop?",
                isPresented: Binding(
                    get: { deletingVNC != nil },
                    set: { if !$0 { deletingVNC = nil } }
                ),
                presenting: deletingVNC
            ) { vnc in
                Button("Delete VNC Desktop", role: .destructive) {
                    deleteVNC(vnc)
                }
                Button("Cancel", role: .cancel) {}
            } message: { vnc in
                Text("Deleting \"\(vnc.displayTitle)\" will also remove its saved VNC password.")
            }
    }

    private func dismissTransientModalsForDeepLink() {
        isSearchFocused = false
        adding = false
        addingVNC = false
        importingConfig = false
        editing = nil
        editingVNC = nil
        deletingHost = nil
        deletingVNC = nil
        deleteError = nil
        serverPulseHost = nil
        agentLaunchHost = nil
        showingPaywall = false
        queuedPostTunnelLaunch = nil
        pendingSSHTunnelLaunch = nil
        activeVNCLaunch = nil
        activeSFTPLaunch = nil
        activePortForwardsLaunch = nil
    }

    private func handleAddVNCDesktop() {
        AppHaptics.impact(.light)
        if Self.canPresentVNCEditorUpfront(isProUnlocked: proStore.isProUnlocked) {
            addingVNC = true
        } else {
            showingPaywall = true
        }
    }

    private func reloadLocalSSHKeys() {
        let store = KeyStore()
        let listed = (try? store.list()) ?? []
        localSSHKeys = listed.filter { ((try? store.privateKey(for: $0)) ?? nil) != nil }
        if let quickConnectKeyID, !localSSHKeys.contains(where: { $0.id == quickConnectKeyID }) {
            self.quickConnectKeyID = nil
        }
    }

    private func presentQueuedPostTunnelLaunchIfNeeded() {
        guard let next = queuedPostTunnelLaunch else { return }
        queuedPostTunnelLaunch = nil
        switch next {
        case .vnc(let launch):
            activeVNCLaunch = launch
        case .sftp(let launch):
            activeSFTPLaunch = launch
        case .portForwards(let launch):
            activePortForwardsLaunch = launch
        }
    }

    private var hostsContent: some View {
        let sections = partitionedHosts

        return List {
            Section {
                VStack(spacing: 0) {
                    calmSearchBar
                    if !allTags.isEmpty {
                        tagFilterBar
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .listSectionSeparator(.hidden)

            if let target = quickConnectTarget {
                Section {
                    quickConnectRow(for: target)
                } header: {
                    calmSectionTitle("QUICK CONNECT")
                }
                .listSectionSeparator(.hidden)
            }

            if !sections.pinned.isEmpty {
                let items = sections.pinned
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, host in
                        hostRow(
                            host,
                            liveSessions: sessionsByHost[host.id] ?? [],
                            position: HostGroupedRowPosition.forIndex(index, count: items.count),
                            inPinnedSection: true
                        )
                    }
                } header: {
                    calmSectionTitle("PINNED")
                }
                .listSectionSeparator(.hidden)
            }

            if !sections.connected.isEmpty {
                let items = sections.connected
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, host in
                        hostRow(
                            host,
                            liveSessions: sessionsByHost[host.id] ?? [],
                            position: HostGroupedRowPosition.forIndex(index, count: items.count)
                        )
                    }
                } header: {
                    calmSectionTitle("CONNECTED")
                }
                .listSectionSeparator(.hidden)
            }

            if !sections.sshHosts.isEmpty {
                let items = sections.sshHosts
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, host in
                        hostRow(
                            host,
                            liveSessions: [],
                            position: HostGroupedRowPosition.forIndex(index, count: items.count)
                        )
                    }
                } header: {
                    calmSectionTitle("SSH HOSTS")
                }
                .listSectionSeparator(.hidden)
            }

            if !filteredVNCConnections.isEmpty {
                let items = filteredVNCConnections
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, vnc in
                        vncRow(
                            vnc,
                            position: HostGroupedRowPosition.forIndex(index, count: items.count)
                        )
                    }
                } header: {
                    calmSectionTitle("VNC DESKTOPS")
                }
                .listSectionSeparator(.hidden)
            }

            if quickConnectTarget == nil {
                if hosts.isEmpty && savedVNCConnections.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("No Hosts", systemImage: "server.rack")
                        } description: {
                            Text("Add an SSH server, a VNC desktop, or import your existing ~/.ssh/config.")
                        } actions: {
                            VStack(spacing: 10) {
                                Button {
                                    AppHaptics.impact(.light)
                                    adding = true
                                } label: {
                                    Label("Add SSH Host", systemImage: "server.rack")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(palette.proBrandAmberButtonInk)
                                        .padding(.horizontal, 18)
                                        .padding(.vertical, 10)
                                        .background(palette.proBrandAmber, in: Capsule())
                                }
                                .buttonStyle(.borderless)

                                Button {
                                    handleAddVNCDesktop()
                                } label: {
                                    HStack(spacing: 6) {
                                        Label("Add VNC Desktop", systemImage: "display")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(titleColor)

                                        if !proStore.isProUnlocked {
                                            Text("PRO")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(palette.proBrandAmber)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(palette.pillFill(for: palette.proBrandAmber), in: Capsule())
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 9)
                                    .background(palette.cardFill, in: Capsule())
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(palette.borderSubtle, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.borderless)

                                Button {
                                    AppHaptics.impact(.light)
                                    importingConfig = true
                                } label: {
                                    Label("Import ~/.ssh/config", systemImage: "doc.text")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(titleColor)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 9)
                                        .background(palette.cardFill, in: Capsule())
                                        .overlay(
                                            Capsule()
                                                .strokeBorder(palette.borderSubtle, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    .listSectionSeparator(.hidden)
                } else if filtered.isEmpty && filteredVNCConnections.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "No matching hosts",
                            systemImage: "magnifyingglass",
                            description: Text("Try clearing the search or tag filter.")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 44)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    .listSectionSeparator(.hidden)
                }
            }
        }
        .listStyle(.grouped)
        .listSectionSpacing(.compact)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(palette.surfaceCanvas)
        .toolbar {
            hostsToolbarContent
        }
        .onChange(of: allTags) { _, tags in
            if let selectedTag, !tags.contains(selectedTag) {
                self.selectedTag = nil
            }
        }
        .onAppear {
            pinnedHostIDs = PinnedHostsStore.loadPinnedIDs()
            WidgetSyncCoordinator.syncHosts(hosts)
            reloadSavedVNCConnections()
            reloadLocalSSHKeys()
        }
        .onChange(of: hostSyncSignature) { _, _ in
            WidgetSyncCoordinator.syncHosts(hosts)
        }
    }

    @ToolbarContentBuilder
    private var hostsToolbarContent: some ToolbarContent {
        if #available(iOS 26.0, macCatalyst 26.0, *) {
            ToolbarItem(placement: .topBarTrailing) {
                trailingToolbarControls
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                trailingToolbarControls
            }
        }
    }

    private var trailingToolbarControls: some View {
        HStack(spacing: 8) {
            Button {
                AppHaptics.impact(.light)
                NotificationCenter.default.post(
                    name: Notification.Name("TermAppPresentGlobalQuickSwitcher"),
                    object: nil
                )
            } label: {
                toolbarCircleIcon(
                    systemName: "command",
                    fontSize: 13.5,
                    foreground: palette.isDark
                        ? Color(red: 0xCB / 255.0, green: 0xD5 / 255.0, blue: 0xE1 / 255.0)
                        : .primary
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Quick Switcher")

            Menu {
                Button("Add SSH Host", systemImage: "server.rack") { adding = true }
                Button(Self.addVNCMenuTitle(isProUnlocked: proStore.isProUnlocked), systemImage: "display") {
                    handleAddVNCDesktop()
                }
                Button("Import ~/.ssh/config…", systemImage: "doc.text") { importingConfig = true }
            } label: {
                toolbarCircleIcon(
                    systemName: "plus",
                    fontSize: 15,
                    foreground: titleColor
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add")
        }
    }

    private func toolbarCircleIcon(
        systemName: String,
        fontSize: CGFloat,
        foreground: Color
    ) -> some View {
        let fillColor: Color = palette.isDark
            ? Color(red: 0x13 / 255.0, green: 0x16 / 255.0, blue: 0x1B / 255.0)
            : Color(uiColor: .secondarySystemGroupedBackground)
        let borderColor: Color = palette.isDark
            ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
            : palette.borderSubtle

        return Image(systemName: systemName)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(width: 34, height: 34)
            .background(fillColor, in: Circle())
            .overlay(
                Circle()
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .contentShape(Circle())
    }

    private var calmSearchBar: some View {
        let borderColor: Color = isSearchFocused
            ? palette.proBrandAmber.opacity(0.65)
            : (palette.isDark
                ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
                : palette.borderSubtle)
        let fillColor: Color = palette.isDark
            ? Color(red: 0x13 / 255.0, green: 0x16 / 255.0, blue: 0x1B / 255.0)
            : palette.inputFill
        let iconColor: Color = palette.isDark
            ? Color(red: 0x94 / 255.0, green: 0xA3 / 255.0, blue: 0xB8 / 255.0).opacity(0.8)
            : .secondary

        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)

            TextField("Search or ssh user@host", text: $search)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .focused($isSearchFocused)
                .submitLabel(quickConnectTarget != nil ? .go : .search)
                .onSubmit {
                    if let target = quickConnectTarget {
                        launchQuickConnect(target)
                    } else {
                        isSearchFocused = false
                    }
                }

            if !search.isEmpty {
                Button {
                    AppHaptics.impact(.light)
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 40)
        .background(fillColor, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(borderColor, lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, allTags.isEmpty ? 4 : 2)
    }

    private func launchQuickConnect(_ target: QuickConnectTarget) {
        AppHaptics.impact(.light)
        let selectedKey = quickConnectKeyID.flatMap { id in
            localSSHKeys.first(where: { $0.id == id })
        }
        let ephemeral = Host(
            label: target.host,
            hostname: target.host,
            port: target.port,
            username: target.user,
            authMethod: selectedKey != nil ? "key" : "password",
            keyID: selectedKey?.id
        )
        connectHost?(ephemeral)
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

    private func quickConnectRow(for target: QuickConnectTarget) -> some View {
        let selectedKey = quickConnectKeyID.flatMap { id in
            localSSHKeys.first(where: { $0.id == id })
        }

        return HStack(spacing: 8) {
            Button {
                launchQuickConnect(target)
            } label: {
                HStack(spacing: 12) {
                    ProSquircleIcon(
                        symbolName: "terminal.fill",
                        tint: palette.proBrandAmber,
                        size: .row,
                        theme: theme
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connect to \(target.display)")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(titleColor)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                        Text(
                            selectedKey.map { "Ad-hoc SSH · Key: \($0.name)" }
                                ?? "Ad-hoc SSH · Password"
                        )
                        .font(.caption)
                        .foregroundStyle(subtitleColor)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)

            if !localSSHKeys.isEmpty {
                Menu {
                    Button {
                        AppHaptics.impact(.light)
                        quickConnectKeyID = nil
                    } label: {
                        Label(
                            "Password",
                            systemImage: selectedKey == nil ? "checkmark" : "lock.fill"
                        )
                    }
                    Divider()
                    ForEach(localSSHKeys) { key in
                        Button {
                            AppHaptics.impact(.light)
                            quickConnectKeyID = key.id
                        } label: {
                            Label(
                                "Key: \(key.name)",
                                systemImage: selectedKey?.id == key.id ? "checkmark" : "key.fill"
                            )
                        }
                    }
                } label: {
                    Image(systemName: selectedKey != nil ? "key.fill" : "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(selectedKey != nil ? palette.proBrandAmber : subtitleColor)
                        .frame(width: 32, height: 32)
                        .background(palette.pillFill(for: selectedKey != nil ? palette.proBrandAmber : subtitleColor), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choose authentication method for Quick Connect")
            }

            Button {
                launchQuickConnect(target)
            } label: {
                Image(systemName: "arrow.right.circle.fill")
                    .font(.title3)
                    .foregroundStyle(palette.proBrandAmber)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Connect to \(target.display)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 58)
        .background(
            HostGroupedRowBackground(
                position: .single,
                theme: theme,
                dividerLeadingInset: 62
            )
        )
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var tagFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                tagPill(title: "All", isSelected: activeTag == nil) {
                    AppHaptics.impact(.light)
                    selectedTag = nil
                }
                ForEach(allTags, id: \.self) { tag in
                    tagPill(title: tag, isSelected: activeTag == tag) {
                        AppHaptics.impact(.light)
                        selectedTag = (activeTag == tag) ? nil : tag
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    private func tagPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(isSelected ? palette.accent : Color.primary)
                .background(
                    isSelected
                        ? palette.pillFill(for: palette.accent)
                        : Color.secondary.opacity(0.12),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(isSelected ? palette.accent.opacity(0.55) : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func hostRow(
        _ host: Host,
        liveSessions: [LiveSession],
        position: HostGroupedRowPosition,
        inPinnedSection: Bool = false
    ) -> some View {
        let tags = normalizedTags(for: host)
        let status = aggregateStatus(for: liveSessions)
        let activityState = prioritizedAgentActivityState(for: liveSessions)
        let hostDisplayName = hostDisplayTitle(for: host)
        let isPinned = pinnedHostIDs.contains(host.id)

        return HStack(spacing: 6) {
            Button {
                AppHaptics.impact(.light)
                if let existing = liveSessions.first(where: { $0.connectionStatus == .connected }) ?? liveSessions.first {
                    openSessionTab(existing.id)
                } else {
                    connectHost?(host)
                }
            } label: {
                HStack(spacing: 12) {
                    HostEnvironmentIcon(host: host)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(hostDisplayName)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(titleColor)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                                .truncationMode(.tail)
                                .layoutPriority(1)

                            if isPinned && !inPinnedSection {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(palette.proBrandAmber.opacity(0.92))
                                    .rotationEffect(.degrees(45))
                                    .accessibilityLabel("Pinned")
                            }

                            if activityState != .idle {
                                AgentActivityBadge(state: activityState)
                                    .fixedSize()
                            }
                        }

                        hostSubtitleLine(for: host, tags: tags)
                            .foregroundStyle(subtitleColor)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .truncationMode(.tail)

                        if dynamicTypeSize.isAccessibilitySize, let status {
                            statusIndicator(status: status, sessions: liveSessions, compact: false)
                                .padding(.top, 2)
                        }
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 4)

                    if let status, !dynamicTypeSize.isAccessibilitySize {
                        statusIndicator(status: status, sessions: liveSessions, compact: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)

            Menu {
                hostMenuActions(for: host, isPinned: isPinned, includeNewSession: false)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ellipsisColor)
                    .frame(width: 32, height: 32)
                    .frame(minWidth: 38, minHeight: ProDesign.Layout.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Actions for \(hostDisplayName)")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 9)
        .frame(minHeight: 58)
        .background(
            HostGroupedRowBackground(
                position: position,
                theme: theme,
                dividerLeadingInset: 62
            )
        )
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .contextMenu {
            hostMenuActions(for: host, isPinned: isPinned, includeNewSession: true)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                togglePin(for: host)
            } label: {
                Label(
                    isPinned ? "Unpin" : "Pin",
                    systemImage: isPinned ? "pin.slash.fill" : "pin.fill"
                )
            }
            .tint(palette.proBrandAmber)

            Button {
                AppHaptics.impact(.light)
                connectHost?(host)
            } label: {
                Label("New Session", systemImage: "plus.rectangle.on.rectangle")
            }
            .tint(palette.healthy)

            Button {
                AppHaptics.impact(.light)
                openAIAgentLauncher(for: host)
            } label: {
                Label("AI Agent", systemImage: "sparkles")
            }
            .tint(.indigo)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { deletingHost = host } label: { Label("Delete", systemImage: "trash") }
            Button { editing = host } label: { Label("Edit", systemImage: "pencil") }.tint(.blue)
        }
    }

    @ViewBuilder
    private func hostMenuActions(for host: Host, isPinned: Bool, includeNewSession: Bool) -> some View {
        if includeNewSession {
            Button("New Session", systemImage: "plus.rectangle.on.rectangle") {
                AppHaptics.impact(.light)
                connectHost?(host)
            }
        }

        Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
            togglePin(for: host)
        }

        Divider()

        Button("Browse Files (SFTP)", systemImage: "folder") {
            AppHaptics.impact(.light)
            openSFTP(for: host)
        }

        Button("Port Forwards", systemImage: "arrow.left.arrow.right") {
            AppHaptics.impact(.light)
            openPortForwards(for: host)
        }

        Button("Server Pulse", systemImage: "waveform.path.ecg") {
            AppHaptics.impact(.light)
            serverPulseHost = host
        }

        Divider()

        Button("Launch AI Agent", systemImage: "sparkles") {
            AppHaptics.impact(.light)
            openAIAgentLauncher(for: host)
        }

        Button("Open VNC Screen", systemImage: "display") {
            AppHaptics.impact(.light)
            openVNC(for: host)
        }

        Divider()

        Button("Edit", systemImage: "pencil") {
            editing = host
        }

        Button("Delete", systemImage: "trash", role: .destructive) {
            deletingHost = host
        }
    }

    private func hostSubtitleLine(for host: Host, tags: [String]) -> Text {
        let endpoint = connectionSubtitle(for: host)
        let metadata = compactMetadata(for: host, tags: tags)
        if metadata.isEmpty {
            return Text(endpoint)
                .font(.system(.caption, design: .monospaced))
        }
        return Text(endpoint)
            .font(.system(.caption, design: .monospaced))
            + Text(" · \(metadata)")
            .font(.caption)
    }

    private func compactMetadata(for host: Host, tags: [String]) -> String {
        var parts = [authBadgeLabel(for: host.authMethod)]
        if let primaryTag = tags.first {
            parts.append(primaryTag)
        } else if host.tmuxCommand != nil {
            parts.append("tmux")
        }
        return parts.joined(separator: " · ")
    }

    private func prioritizedAgentActivityState(for sessions: [LiveSession]) -> AgentActivityState {
        if let approval = sessions.first(where: {
            if case .waitingForApproval = $0.agentActivityState { return true }
            return false
        }) {
            return approval.agentActivityState
        }
        if sessions.contains(where: { $0.agentActivityState == .running }) {
            return .running
        }
        if sessions.contains(where: { $0.agentActivityState == .completed }) {
            return .completed
        }
        return .idle
    }

    @ViewBuilder
    private func statusIndicator(
        status: LiveSession.ConnectionStatus,
        sessions: [LiveSession],
        compact: Bool = true
    ) -> some View {
        let label = statusLabel(for: status, sessions: sessions)
        if compact {
            let connectedCount = sessions.count(where: { $0.connectionStatus == .connected })
            switch status {
            case .connected where connectedCount <= 1:
                ConnectionStatusDot(
                    status: .connected,
                    size: 8,
                    glow: true
                )
                .accessibilityLabel(label)
            case .connected:
                HStack(spacing: 4) {
                    ConnectionStatusDot(status: .connected, size: 7, glow: true)
                    Text("\(connectedCount)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(palette.healthy)
                        .fixedSize()
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(palette.pillFill(for: palette.healthy), in: Capsule())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
            case .reconnecting, .disconnected:
                HStack(spacing: 4) {
                    ConnectionStatusDot(
                        status: status,
                        size: 7,
                        glow: status != .disconnected
                    )
                    Text(status == .reconnecting ? "Retry" : "Offline")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(statusColor(for: status))
                        .fixedSize()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
            }
        } else {
            HStack(spacing: 5) {
                ConnectionStatusDot(
                    status: status,
                    size: 7,
                    glow: status != .disconnected
                )
                Text(label)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(statusColor(for: status))
                    .fixedSize()
            }
        }
    }

    private func aggregateStatus(for sessions: [LiveSession]) -> LiveSession.ConnectionStatus? {
        guard !sessions.isEmpty else { return nil }
        if sessions.contains(where: { $0.connectionStatus == .connected }) { return .connected }
        if sessions.contains(where: { $0.connectionStatus == .reconnecting }) { return .reconnecting }
        return .disconnected
    }

    private func statusColor(for status: LiveSession.ConnectionStatus) -> Color {
        switch status {
        case .connected: palette.healthy
        case .reconnecting: palette.warning
        case .disconnected: palette.critical
        }
    }

    private func statusLabel(for status: LiveSession.ConnectionStatus, sessions: [LiveSession]) -> String {
        switch status {
        case .connected:
            let connectedCount = sessions.count(where: { $0.connectionStatus == .connected })
            return connectedCount <= 1 ? "Connected" : "\(connectedCount) live"
        case .reconnecting:
            return "Reconnecting"
        case .disconnected:
            return "Offline"
        }
    }

    private func normalizedTags(for host: Host) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in host.tags {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private func hostDisplayTitle(for host: Host) -> String {
        let trimmed = host.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host.hostname : trimmed
    }

    private func connectionSubtitle(for host: Host) -> String {
        let userPart = host.username.isEmpty ? "" : "\(host.username)@"
        let portPart = host.port == 22 ? "" : ":\(String(host.port))"
        return "\(userPart)\(host.hostname)\(portPart)"
    }

    private func authBadgeLabel(for method: String) -> String {
        switch method {
        case "key": "Key"
        case "password": "Password"
        case "keyboardInteractive": "2FA"
        default: method
        }
    }

    private func togglePin(for host: Host) {
        AppHaptics.impact(.light)
        withAnimation(.easeInOut(duration: 0.18)) {
            pinnedHostIDs = PinnedHostsStore.togglePin(for: host.id)
        }
    }

    private func openAIAgentLauncher(for host: Host) {
        if proStore.isProUnlocked {
            agentLaunchHost = host
        } else {
            showingPaywall = true
        }
    }

    private func openSFTP(for host: Host) {
        guard proStore.isProUnlocked else {
            showingPaywall = true
            return
        }

        if let existingConn = activeSSHConnection(for: host.id) {
            activeSFTPLaunch = ActiveSFTPLaunch(
                connection: existingConn,
                hostID: host.id,
                hostTitle: hostDisplayTitle(for: host)
            )
            return
        }

        pendingSSHTunnelLaunch = PendingSSHTunnelLaunch(sshHost: host, destination: .sftp)
    }

    private func openPortForwards(for host: Host) {
        guard proStore.isProUnlocked else {
            showingPaywall = true
            return
        }

        if let existingConn = activeSSHConnection(for: host.id) {
            activePortForwardsLaunch = ActivePortForwardsLaunch(
                connection: existingConn,
                hostID: host.id,
                hostTitle: hostDisplayTitle(for: host)
            )
            return
        }

        pendingSSHTunnelLaunch = PendingSSHTunnelLaunch(sshHost: host, destination: .portForwards)
    }

    private func reloadSavedVNCConnections() {
        savedVNCConnections = VNCSavedConnectionStore.loadAll()
    }

    private func vncRow(
        _ vnc: VNCSavedConnection,
        position: HostGroupedRowPosition
    ) -> some View {
        let tunnelHost = vnc.sshTunnelHostID.flatMap { hostsByID[$0] }
        let routeLabel: String
        if let tunnelID = vnc.sshTunnelHostID {
            if let tunnelHost {
                routeLabel = "via \(hostDisplayTitle(for: tunnelHost))"
            } else {
                _ = tunnelID
                routeLabel = "SSH host missing"
            }
        } else {
            routeLabel = "Direct"
        }
        let viewOnlySuffix = vnc.viewOnly ? " · View-Only" : ""

        return HStack(spacing: 6) {
            Button {
                AppHaptics.impact(.light)
                openVNC(vnc)
            } label: {
                HStack(spacing: 12) {
                    ProSquircleIcon(
                        symbolName: "display",
                        tint: palette.proBrandAmber,
                        size: .row,
                        theme: theme
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(vnc.displayTitle)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(titleColor)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

                        (
                            Text(vnc.endpointSummary)
                                .font(.system(.caption, design: .monospaced))
                            + Text(" · \(routeLabel)\(viewOnlySuffix)")
                                .font(.caption)
                        )
                        .foregroundStyle(subtitleColor)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    }

                    Spacer(minLength: 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)

            Menu {
                Button("Connect", systemImage: "play.fill") {
                    AppHaptics.impact(.light)
                    openVNC(vnc)
                }
                Divider()
                Button("Edit", systemImage: "pencil") {
                    editingVNC = vnc
                }
                Button("Delete", systemImage: "trash", role: .destructive) {
                    deletingVNC = vnc
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ellipsisColor)
                    .frame(width: 32, height: 32)
                    .frame(minWidth: 38, minHeight: ProDesign.Layout.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Actions for \(vnc.displayTitle)")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 9)
        .frame(minHeight: 58)
        .background(
            HostGroupedRowBackground(
                position: position,
                theme: theme,
                dividerLeadingInset: 62
            )
        )
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .contextMenu {
            Button("Connect", systemImage: "play.fill") {
                AppHaptics.impact(.light)
                openVNC(vnc)
            }
            Button("Edit", systemImage: "pencil") {
                editingVNC = vnc
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                deletingVNC = vnc
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                AppHaptics.impact(.light)
                openVNC(vnc)
            } label: {
                Label("Connect", systemImage: "play.fill")
            }
            .tint(palette.healthy)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deletingVNC = vnc
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                editingVNC = vnc
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.blue)
        }
    }

    private func openVNC(_ vnc: VNCSavedConnection) {
        guard proStore.isProUnlocked else {
            showingPaywall = true
            return
        }

        guard let tunnelHostID = vnc.sshTunnelHostID else {
            activeVNCLaunch = .saved(vnc, tunnelConnection: nil)
            return
        }

        if let existingConn = activeSSHConnection(for: tunnelHostID) {
            activeVNCLaunch = .saved(vnc, tunnelConnection: existingConn)
            return
        }

        guard let tunnelHost = hostsByID[tunnelHostID] else {
            deleteError = "The SSH tunnel host for \"\(vnc.displayTitle)\" was deleted. Edit this VNC desktop to choose another SSH host or switch to Direct mode."
            return
        }

        pendingSSHTunnelLaunch = PendingSSHTunnelLaunch(
            sshHost: tunnelHost,
            destination: .savedVNC(vnc)
        )
    }

    private func openVNC(for host: Host) {
        guard proStore.isProUnlocked else {
            showingPaywall = true
            return
        }

        if let existingConn = activeSSHConnection(for: host.id) {
            activeVNCLaunch = .hostSession(
                existingConn,
                hostID: host.id,
                hostTitle: hostDisplayTitle(for: host)
            )
            return
        }

        pendingSSHTunnelLaunch = PendingSSHTunnelLaunch(
            sshHost: host,
            destination: .hostVNC
        )
    }

    private func activeSSHConnection(for hostID: UUID) -> SSHConnection? {
        manager.sessions
            .first(where: { $0.hostID == hostID && $0.connectionStatus == .connected })?
            .session as? SSHConnection
    }

    private func deleteVNC(_ vnc: VNCSavedConnection) {
        deletingVNC = nil
        VNCSavedConnectionStore.delete(id: vnc.id)
        try? KeychainStore().deleteVNCPassword(for: vnc.id)
        reloadSavedVNCConnections()
        AppHaptics.notify(.warning)
    }

    private func delete(_ host: Host) {
        deletingHost = nil
        let hostID = host.id
        context.delete(host)
        do {
            try context.save()
        } catch {
            context.rollback()
            deleteError = "Could not delete host: \(error.localizedDescription)"
            return
        }
        let matchingSessionIDs = manager.sessions.filter { $0.hostID == hostID }.map(\.id)
        for sessionID in matchingSessionIDs {
            manager.close(sessionID)
        }
        pinnedHostIDs = PinnedHostsStore.remove(hostID: hostID)
        PortForwardStore.deleteAll(for: hostID)
        HostProjectStore.deleteAll(for: hostID)
        AISessionCacheStore.removeAll(for: hostID, defaults: manager.cacheDefaults)
        WidgetSyncCoordinator.removeHostMetadata(for: hostID)
        WidgetSyncCoordinator.syncHosts(hosts.filter { $0.id != hostID })
        manager.noteCacheChanged()
        do {
            try HostSecrets.tryDeletePassword(for: hostID)
            AppHaptics.notify(.warning)
        } catch {
            deleteError = "Host deleted, but its saved password could not be removed: \(error.localizedDescription)"
        }
    }
}
