import SSHKit
import Store
import SwiftData
import SwiftUI
import TermUI
import UIKit

/// Zero-install host health & Docker container inspector running over an active `SSHConnection` or one-shot SSH `exec`.
struct ServerPulseSheet: View {
    private struct LogsTarget: Identifiable {
        let container: ServerDockerContainer
        var id: String { container.id }
    }

    let host: Host
    var preferredConnection: SSHConnection? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(SessionManager.self) private var sessionManager
    @Query(sort: \Host.label) private var allHosts: [Host]
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    @State private var snapshot: ServerPulseSnapshot?
    @State private var lastUpdatedAt: Date?
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var needsInteractiveAuth = false
    @State private var showingInteractiveConnect = false
    @State private var connectedOverride: SSHConnection?
    @State private var activeContainerActions: [String: DockerContainerAction] = [:]
    @State private var actionError: String?
    @State private var logsTarget: LogsTarget?

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var hostTitle: String {
        let trimmed = host.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host.hostname : trimmed
    }

    private var connectionSubtitle: String {
        let userPart = host.username.isEmpty ? "" : "\(host.username)@"
        let portPart = host.port == 22 ? "" : ":\(String(host.port))"
        return "\(userPart)\(host.hostname)\(portPart)"
    }

    private var liveSSHConnection: SSHConnection? {
        if let connectedOverride {
            return connectedOverride
        }
        if let preferredConnection {
            return preferredConnection
        }
        return sessionManager.sessions
            .first(where: { $0.hostID == host.id && $0.connectionStatus == .connected })?
            .session as? SSHConnection
    }

    private var cardSurfaceColor: Color {
        palette.isDark
            ? Color(red: 0x13 / 255.0, green: 0x16 / 255.0, blue: 0x1B / 255.0)
            : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var cardBorderColor: Color {
        palette.isDark
            ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
            : palette.borderSubtle
    }

    private var cardDividerColor: Color {
        palette.isDark
            ? Color(red: 0x1F / 255.0, green: 0x24 / 255.0, blue: 0x2D / 255.0)
            : palette.hairline
    }

    private var recessedTrackColor: Color {
        palette.isDark
            ? Color(red: 0x09 / 255.0, green: 0x0B / 255.0, blue: 0x0E / 255.0)
            : Color.black.opacity(0.08)
    }

    private var primaryInk: Color {
        palette.isDark
            ? Color(red: 0xF1 / 255.0, green: 0xF5 / 255.0, blue: 0xF9 / 255.0)
            : .primary
    }

    private var secondaryInk: Color {
        palette.isDark
            ? Color(red: 0x94 / 255.0, green: 0xA3 / 255.0, blue: 0xB8 / 255.0)
            : .secondary
    }

    nonisolated static func shouldStackCapacityStatsVertically(for dynamicTypeSize: DynamicTypeSize) -> Bool {
        dynamicTypeSize >= .xLarge
    }

    var body: some View {
        NavigationStack {
            Group {
                if let snapshot {
                    pulseScrollView(snapshot)
                } else if isLoading {
                    VStack(spacing: 14) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Sampling \(hostTitle)…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(secondaryInk)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError {
                    errorStateView(message: loadError)
                } else {
                    Color.clear
                }
            }
            .background(palette.surfaceCanvas.ignoresSafeArea())
            .navigationTitle("Server Pulse")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        AppHaptics.impact(.light)
                        Task { await refreshPulse() }
                    } label: {
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isLoading || !activeContainerActions.isEmpty)
                }
            }
        }
        .task {
            await refreshPulse()
        }
        .sheet(isPresented: $showingInteractiveConnect) {
            NavigationStack {
                HostConnectionView(
                    host: host,
                    onConnected: { liveID in
                        showingInteractiveConnect = false
                        if let live = sessionManager.sessions.first(where: { $0.id == liveID }),
                           let sshConn = live.session as? SSHConnection {
                            connectedOverride = sshConn
                        }
                        Task { @MainActor in
                            await refreshPulse()
                        }
                    },
                    onCancel: {
                        showingInteractiveConnect = false
                    }
                )
                .navigationTitle("Connect to \(hostTitle)")
                .navigationBarTitleDisplayMode(.inline)
            }
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(palette.accent)
        }
        .sheet(item: $logsTarget) { target in
            DockerContainerLogsSheet(
                container: target.container,
                hostTitle: hostTitle,
                theme: theme,
                fetchLogs: { tailLines in
                    try await fetchContainerLogs(container: target.container, tailLines: tailLines)
                }
            )
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(palette.accent)
        }
        .alert(
            "Action Failed",
            isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )
        ) {
            Button("OK") {}
        } message: {
            Text(actionError ?? "")
        }
    }

    // MARK: - Main Content

    private func pulseScrollView(_ snapshot: ServerPulseSnapshot) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hostSummaryCard(snapshot)
                systemAndUptimeSection(snapshot)
                memoryAndDiskSection(snapshot)

                if !snapshot.listeningPorts.isEmpty {
                    listeningPortsSection(snapshot.listeningPorts)
                }

                if snapshot.isDockerPresent {
                    dockerContainersSection(snapshot)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            await refreshPulse()
        }
    }

    private func hostSummaryCard(_ snapshot: ServerPulseSnapshot) -> some View {
        HStack(spacing: 12) {
            HostEnvironmentIcon(host: host)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(hostTitle)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(primaryInk)
                        .lineLimit(1)

                    if liveSSHConnection != nil {
                        ProStatusLED(color: palette.healthy, size: 7, glow: true)
                    }
                }

                Text(
                    snapshot.hostname.isEmpty || snapshot.hostname.caseInsensitiveCompare(host.hostname) == .orderedSame
                        ? connectionSubtitle
                        : "\(connectionSubtitle) · \(snapshot.hostname)"
                )
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(secondaryInk)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            if let lastUpdatedAt {
                Text(lastUpdatedAt, style: .time)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(secondaryInk)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            cardSurfaceColor,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: 1)
        )
    }

    private func systemAndUptimeSection(_ snapshot: ServerPulseSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            calmSectionHeader("SYSTEM & UPTIME")

            VStack(spacing: 0) {
                metricKeyValueRow(
                    title: "System",
                    symbol: "cpu",
                    value: snapshot.osName.isEmpty ? "POSIX Host" : snapshot.osName,
                    detail: [snapshot.kernel, snapshot.architecture]
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                )

                cardHairline

                metricKeyValueRow(
                    title: "Uptime",
                    symbol: "clock",
                    value: snapshot.uptimeText.isEmpty ? "—" : snapshot.uptimeText,
                    detail: nil
                )

                cardHairline

                metricKeyValueRow(
                    title: "Load Average",
                    symbol: "waveform.path.ecg",
                    value: snapshot.loadAverage?.formatted ?? "—",
                    detail: snapshot.loadAverage != nil ? "1m · 5m · 15m" : nil,
                    monospacedValue: true
                )

                if snapshot.cpuUsagePercent != nil || snapshot.cpuCores != nil {
                    cardHairline
                    cpuMetricRow(snapshot)
                }
            }
            .background(
                cardSurfaceColor,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(cardBorderColor, lineWidth: 1)
            )
        }
    }

    private func cpuMetricRow(_ snapshot: ServerPulseSnapshot) -> some View {
        let fraction = min(1.0, max(0.0, (snapshot.cpuUsagePercent ?? 0) / 100.0))
        let severity = ServerMetricSeverity.classify(usedFraction: fraction)
        let barColor = tintColor(for: severity)
        let valueLabel: String = {
            if let pct = snapshot.cpuUsagePercent {
                return String(format: "%.0f%%", locale: Locale(identifier: "en_US_POSIX"), pct)
            }
            if let cores = snapshot.cpuCores {
                return "\(cores) \(cores == 1 ? "core" : "cores")"
            }
            return "—"
        }()
        let coresSubtitle: String? = {
            guard snapshot.cpuUsagePercent != nil, let cores = snapshot.cpuCores else { return nil }
            return "\(cores) \(cores == 1 ? "core" : "cores")"
        }()

        return VStack(alignment: .leading, spacing: 8) {
            AdaptiveKeyValueRow {
                HStack(spacing: 8) {
                    Image(systemName: "gauge.with.dots.needle.50percent")
                        .font(.subheadline)
                        .foregroundStyle(secondaryInk)
                        .frame(width: 18)
                    Text("CPU Snapshot")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(primaryInk)
                }
            } trailing: {
                HStack(spacing: 6) {
                    if let coresSubtitle {
                        Text(coresSubtitle)
                            .font(.caption)
                            .foregroundStyle(secondaryInk)
                    }
                    Text(valueLabel)
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(severity == .healthy ? primaryInk : barColor)
                }
            }

            if snapshot.cpuUsagePercent != nil {
                calmProgressBar(fraction: fraction, tint: barColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func memoryAndDiskSection(_ snapshot: ServerPulseSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            calmSectionHeader("MEMORY & DISK FREE SPACE")

            VStack(spacing: 0) {
                if let memory = snapshot.memory {
                    capacityBarRow(
                        title: "Memory",
                        symbol: "memorychip",
                        usedBytes: memory.usedBytes,
                        availableBytes: memory.availableBytes,
                        totalBytes: memory.totalBytes,
                        usedFraction: memory.usedFraction,
                        severity: memory.severity,
                        footnote: memory.swapTotalBytes > 0
                            ? "Swap: \(ServerPulseHelper.formatBytes(memory.swapUsedBytes)) / \(ServerPulseHelper.formatBytes(memory.swapTotalBytes))"
                            : nil
                    )
                } else {
                    metricKeyValueRow(title: "Memory", symbol: "memorychip", value: "Unavailable", detail: nil)
                }

                cardHairline

                if let disk = snapshot.disk {
                    capacityBarRow(
                        title: "Disk (\(disk.mountPoint))",
                        symbol: "internaldrive",
                        usedBytes: disk.usedBytes,
                        availableBytes: disk.availableBytes,
                        totalBytes: disk.totalBytes,
                        usedFraction: disk.usedFraction,
                        severity: disk.severity,
                        footnote: disk.filesystem.isEmpty ? nil : disk.filesystem
                    )
                } else {
                    metricKeyValueRow(title: "Disk (/)", symbol: "internaldrive", value: "Unavailable", detail: nil)
                }
            }
            .background(
                cardSurfaceColor,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(cardBorderColor, lineWidth: 1)
            )
        }
    }

    private func capacityBarRow(
        title: String,
        symbol: String,
        usedBytes: UInt64,
        availableBytes: UInt64,
        totalBytes: UInt64,
        usedFraction: Double,
        severity: ServerMetricSeverity,
        footnote: String?
    ) -> some View {
        let tint = tintColor(for: severity)
        let pctInt = Int((usedFraction * 100.0).rounded())
        let usageText = "\(ServerPulseHelper.formatBytes(usedBytes)) / \(ServerPulseHelper.formatBytes(totalBytes)) (\(pctInt)%)"

        return VStack(alignment: .leading, spacing: 9) {
            AdaptiveKeyValueRow {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.subheadline)
                        .foregroundStyle(severity == .healthy ? secondaryInk : tint)
                        .frame(width: 18)

                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(primaryInk)

                    if severity != .healthy {
                        Text(severity == .critical ? "Critical" : "High")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.pillFill(for: tint), in: Capsule())
                    }
                }
            } trailing: {
                Text("\(ServerPulseHelper.formatBytes(availableBytes)) free")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(severity == .healthy ? primaryInk : tint)
            }

            calmProgressBar(fraction: usedFraction, tint: tint)

            if Self.shouldStackCapacityStatsVertically(for: dynamicTypeSize) {
                stackedCapacityBottomStats(usageText: usageText, footnote: footnote)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(usageText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(secondaryInk)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        Spacer(minLength: 8)

                        if let footnote, !footnote.isEmpty {
                            Text(footnote)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(secondaryInk.opacity(0.85))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    stackedCapacityBottomStats(usageText: usageText, footnote: footnote)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func stackedCapacityBottomStats(usageText: String, footnote: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(usageText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            if let footnote, !footnote.isEmpty {
                Text(footnote)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(secondaryInk.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func calmProgressBar(fraction: Double, tint: Color) -> some View {
        let clamped = min(1.0, max(0.0, fraction))
        return GeometryReader { proxy in
            let fillWidth = max(clamped > 0 ? 6 : 0, proxy.size.width * clamped)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(recessedTrackColor)

                if fillWidth > 0 {
                    Capsule(style: .continuous)
                        .fill(tint)
                        .frame(width: min(proxy.size.width, fillWidth))
                }
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }

    private func listeningPortsSection(_ ports: [ListeningPort]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                calmSectionHeader("LISTENING TCP PORTS")
                Spacer()
                Text("\(ports.count)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(secondaryInk)
            }

            FlowLayout(spacing: 8) {
                ForEach(ports.prefix(16)) { port in
                    let chipTint = port.isLikelyDevServer ? palette.proBrandAmber : secondaryInk
                    HStack(spacing: 5) {
                        Text(":\(String(port.port))")
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .foregroundStyle(port.isLikelyDevServer ? palette.proBrandAmber : primaryInk)

                        if let proc = port.processName, !proc.isEmpty {
                            Text(proc)
                                .font(.caption2)
                                .foregroundStyle(secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        port.isLikelyDevServer
                            ? palette.pillFill(for: chipTint)
                            : recessedTrackColor,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                port.isLikelyDevServer ? palette.proBrandAmber.opacity(0.4) : cardBorderColor,
                                lineWidth: 0.75
                            )
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(
                cardSurfaceColor,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(cardBorderColor, lineWidth: 1)
            )
        }
    }

    private func dockerContainersSection(_ snapshot: ServerPulseSnapshot) -> some View {
        let runningCount = snapshot.dockerContainers.filter(\.isRunning).count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                calmSectionHeader("DOCKER CONTAINERS")
                Spacer()
                if snapshot.isDockerAccessible && !snapshot.dockerContainers.isEmpty {
                    Text("\(runningCount) running · \(snapshot.dockerContainers.count) total")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(runningCount > 0 ? palette.healthy : secondaryInk)
                }
            }

            VStack(spacing: 0) {
                if !snapshot.isDockerAccessible {
                    Text("Docker CLI is installed, but the Docker daemon is stopped or requires docker group permissions for \(host.username.isEmpty ? "this user" : host.username).")
                        .font(.footnote)
                        .foregroundStyle(secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                } else if snapshot.dockerContainers.isEmpty {
                    Text("No Docker containers on this host.")
                        .font(.footnote)
                        .foregroundStyle(secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                } else {
                    ForEach(Array(snapshot.dockerContainers.enumerated()), id: \.element.id) { index, container in
                        if index > 0 {
                            cardHairline
                        }
                        dockerContainerRow(container)
                    }
                }
            }
            .background(
                cardSurfaceColor,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(cardBorderColor, lineWidth: 1)
            )
        }
    }

    private func dockerContainerRow(_ container: ServerDockerContainer) -> some View {
        let activeAction = activeContainerActions[container.id]
        let isBusy = activeAction != nil
        let ledColor: Color = {
            if container.isUnhealthy { return palette.warning }
            if container.isRunning { return palette.healthy }
            if container.isTransitioning { return palette.warning }
            return palette.neutral
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ProStatusLED(
                    color: ledColor,
                    size: 8,
                    glow: container.isRunning || container.isUnhealthy
                )
                .padding(.top, 5)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(container.name)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(primaryInk)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

                        if let activeAction {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("\(activeAction.displayTitle)…")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(secondaryInk)
                            }
                        }
                    }

                    Text("\(container.image) · \(container.status)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(container.isUnhealthy ? palette.warning : secondaryInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                }

                Spacer(minLength: 4)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    dockerActionButtons(for: container, isBusy: isBusy)
                    Spacer(minLength: 0)
                }

                FlowLayout(spacing: 8) {
                    dockerActionButtons(for: container, isBusy: isBusy)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 18)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func dockerActionButtons(for container: ServerDockerContainer, isBusy: Bool) -> some View {
        if container.isRunning {
            dockerActionButton(
                title: "Stop",
                symbol: "stop.fill",
                tint: palette.critical,
                disabled: isBusy
            ) {
                Task { await runDockerAction(.stop, on: container) }
            }
        } else {
            dockerActionButton(
                title: "Start",
                symbol: "play.fill",
                tint: palette.healthy,
                disabled: isBusy
            ) {
                Task { await runDockerAction(.start, on: container) }
            }
        }

        dockerActionButton(
            title: "Restart",
            symbol: "arrow.clockwise",
            tint: palette.proBrandAmber,
            disabled: isBusy
        ) {
            Task { await runDockerAction(.restart, on: container) }
        }

        dockerActionButton(
            title: "Recent Logs",
            symbol: "doc.text",
            tint: secondaryInk,
            disabled: isBusy
        ) {
            AppHaptics.impact(.light)
            logsTarget = LogsTarget(container: container)
        }
    }

    private func dockerActionButton(
        title: String,
        symbol: String,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            AppHaptics.impact(.light)
            action()
        } label: {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(recessedTrackColor, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(cardBorderColor, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1.0)
    }

    private func metricKeyValueRow(
        title: String,
        symbol: String,
        value: String,
        detail: String?,
        monospacedValue: Bool = false
    ) -> some View {
        AdaptiveKeyValueRow {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(secondaryInk)
                    .frame(width: 18)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(primaryInk)
            }
        } trailing: {
            VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                Text(value)
                    .font(
                        monospacedValue
                            ? .system(.subheadline, design: .monospaced).weight(.semibold)
                            : .subheadline.weight(.semibold)
                    )
                    .foregroundStyle(primaryInk)
                    .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)

                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(secondaryInk)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var cardHairline: some View {
        Rectangle()
            .fill(cardDividerColor)
            .frame(height: 1)
            .padding(.leading, 14)
    }

    private func calmSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(
                palette.isDark
                    ? Color(red: 0x8B / 255.0, green: 0x95 / 255.0, blue: 0xA5 / 255.0)
                    : .secondary
            )
    }

    private func tintColor(for severity: ServerMetricSeverity) -> Color {
        switch severity {
        case .healthy: palette.healthy
        case .warning: palette.warning
        case .critical: palette.critical
        }
    }

    private func errorStateView(message: String) -> some View {
        ContentUnavailableView {
            Label(
                needsInteractiveAuth ? "Authentication Required" : "Could Not Load Server Pulse",
                systemImage: needsInteractiveAuth ? "lock.shield" : "waveform.path.ecg"
            )
        } description: {
            Text(message)
        } actions: {
            if needsInteractiveAuth {
                Button {
                    AppHaptics.impact(.light)
                    showingInteractiveConnect = true
                } label: {
                    Label("Connect & Inspect", systemImage: "bolt.horizontal.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
            }

            Button("Retry") {
                AppHaptics.impact(.light)
                Task { await refreshPulse() }
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - Remote Execution

    private func execRemote(_ command: String, timeout: Duration = .seconds(15)) async throws -> SSHExecResult {
        if let conn = liveSSHConnection {
            do {
                return try await conn.exec(command, timeout: timeout)
            } catch SSHError.notConnected, SSHError.closed {
                if connectedOverride === conn {
                    connectedOverride = nil
                }
            }
        }

        let target = AgentHostTarget(
            host: host,
            sessionManager: sessionManager,
            allHosts: allHosts
        )
        return try await AgentAuthHelper.exec(command, on: target, timeout: timeout)
    }

    private func refreshPulse() async {
        guard !isLoading else { return }
        isLoading = true
        loadError = nil
        needsInteractiveAuth = false
        defer { isLoading = false }

        do {
            let result = try await execRemote(ServerPulseHelper.snapshotCommand(), timeout: .seconds(18))
            let parsed = ServerPulseHelper.parseSnapshot(from: result.stdout)
            snapshot = parsed
            lastUpdatedAt = Date()
        } catch let remoteError as AgentRemoteError {
            needsInteractiveAuth = remoteError.isAuthOrTrustIssue
            if snapshot == nil {
                loadError = remoteError.localizedDescription
            } else {
                actionError = remoteError.localizedDescription
            }
        } catch {
            if snapshot == nil {
                loadError = error.localizedDescription
            } else {
                actionError = error.localizedDescription
            }
        }
    }

    private func runDockerAction(_ action: DockerContainerAction, on container: ServerDockerContainer) async {
        guard activeContainerActions[container.id] == nil else { return }
        guard let command = ServerPulseHelper.dockerActionCommand(action: action, containerID: container.id) else {
            actionError = "Invalid Docker container identifier."
            return
        }

        activeContainerActions[container.id] = action
        defer { activeContainerActions[container.id] = nil }

        do {
            let result = try await execRemote(command, timeout: .seconds(25))
            if result.exitCode != 0 {
                let errText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let outText = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = !errText.isEmpty ? errText : (!outText.isEmpty ? outText : "exit code \(result.exitCode)")
                AppHaptics.notify(.error)
                actionError = "Could not \(action.rawValue) \(container.name): \(detail)"
                return
            }
            AppHaptics.notify(.success)
            await refreshPulse()
        } catch {
            AppHaptics.notify(.error)
            actionError = "Could not \(action.rawValue) \(container.name): \(error.localizedDescription)"
        }
    }

    private func fetchContainerLogs(container: ServerDockerContainer, tailLines: Int) async throws -> String {
        guard let command = ServerPulseHelper.dockerLogsCommand(containerID: container.id, tailLines: tailLines) else {
            throw AgentRemoteError.commandFailed("Invalid Docker container identifier.")
        }
        let result = try await execRemote(command, timeout: .seconds(20))
        let combined = result.stdout.isEmpty ? result.stderr : result.stdout
        if result.exitCode != 0 && combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AgentRemoteError.commandFailed("docker logs exited with code \(result.exitCode).")
        }
        return combined
    }
}

/// Modal sheet displaying recent `docker logs` output for a selected container in a recessed monospaced well.
private struct DockerContainerLogsSheet: View {
    let container: ServerDockerContainer
    let hostTitle: String
    let theme: TerminalTheme
    let fetchLogs: (Int) async throws -> String

    @Environment(\.dismiss) private var dismiss
    @State private var logsText = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var copied = false

    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var wellBackground: Color {
        palette.isDark
            ? Color(red: 0x09 / 255.0, green: 0x0B / 255.0, blue: 0x0E / 255.0)
            : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var borderColor: Color {
        palette.isDark
            ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
            : palette.borderSubtle
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && logsText.isEmpty {
                    ProgressView("Loading recent logs…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, logsText.isEmpty {
                    ContentUnavailableView {
                        Label("Could Not Load Logs", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Retry") {
                            Task { await load() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                    }
                } else if logsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView(
                        "No Recent Logs",
                        systemImage: "doc.text",
                        description: Text("\"\(container.name)\" has not written any recent log lines.")
                    )
                } else {
                    ScrollViewReader { proxy in
                        ScrollView([.vertical, .horizontal]) {
                            Text(logsText)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(
                                    palette.isDark
                                        ? Color(red: 0xEA / 255.0, green: 0xE6 / 255.0, blue: 0xDF / 255.0)
                                        : .primary
                                )
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                            Color.clear
                                .frame(height: 1)
                                .id("logs-bottom")
                        }
                        .background(wellBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(borderColor, lineWidth: 1)
                        )
                        .padding(14)
                        .onChange(of: logsText, initial: true) { _, _ in
                            proxy.scrollTo("logs-bottom", anchor: .bottom)
                        }
                    }
                }
            }
            .background(palette.surfaceCanvas.ignoresSafeArea())
            .navigationTitle("\(container.name) · Logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !logsText.isEmpty {
                        Button {
                            UIPasteboard.general.string = logsText
                            AppHaptics.notify(.success)
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                    }

                    Button {
                        AppHaptics.impact(.light)
                        Task { await load() }
                    } label: {
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isLoading)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            await load()
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        copied = false
        defer { isLoading = false }

        do {
            logsText = try await fetchLogs(200)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
