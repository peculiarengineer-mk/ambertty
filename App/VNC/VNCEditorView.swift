import Store
import SwiftData
import SwiftUI
import TermUI

struct VNCEditorView: View {
    private enum ConnectionMode: Hashable {
        case direct
        case sshTunnel
    }

    private enum Field: Hashable {
        case label, hostname, port, username, password
    }

    let connection: VNCSavedConnection?
    var onSaved: (() -> Void)? = nil
    var onDeleted: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Query(sort: \Host.label) private var hosts: [Host]
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    @State private var bonjourBrowser = BonjourServiceBrowser(kind: .vnc)
    @State private var label: String = ""
    @State private var mode: ConnectionMode = .direct
    @State private var sshTunnelHostID: UUID?
    @State private var hostname: String = ""
    @State private var port: String = "5900"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var hasSavedPassword: Bool = false
    @State private var pendingPasswordClear: Bool = false
    @State private var viewOnly: Bool = false
    @State private var didLoad: Bool = false
    @State private var confirmingDelete: Bool = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: Field?

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var trimmedHost: String {
        hostname.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedPort: UInt16? {
        guard let raw = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return VNCHostConfig.validPort(raw)
    }

    private var isSelectedTunnelHostValid: Bool {
        guard let sshTunnelHostID else { return false }
        return hosts.contains { $0.id == sshTunnelHostID }
    }

    private var validationMessage: String? {
        if mode == .sshTunnel {
            if hosts.isEmpty {
                return "Add an SSH host first to tunnel VNC over SSH."
            }
            if !isSelectedTunnelHostValid {
                return "Select a saved SSH host for the tunnel."
            }
        }
        if trimmedHost.isEmpty {
            return mode == .direct
                ? "Enter a hostname or IP address to save."
                : "Enter the remote VNC host (usually 127.0.0.1)."
        }
        if trimmedHost.contains(where: \.isWhitespace) {
            return "Hostname cannot contain spaces."
        }
        if parsedPort == nil {
            return "Port must be between 1 and 65535."
        }
        return nil
    }

    private var isValid: Bool {
        validationMessage == nil
    }

    var body: some View {
        Form {
            if connection == nil {
                localNetworkSection
            }

            Section("Desktop") {
                TextField("Label (e.g. Mac Mini Desktop)", text: $label)
                    .focused($focusedField, equals: .label)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .hostname }
            }

            Section {
                Picker("Connection Mode", selection: $mode) {
                    Text("Direct (LAN / Tailscale)").tag(ConnectionMode.direct)
                    Text("Via SSH Tunnel").tag(ConnectionMode.sshTunnel)
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _, newMode in
                    if newMode == .sshTunnel {
                        if trimmedHost.isEmpty {
                            hostname = "127.0.0.1"
                        }
                        if sshTunnelHostID == nil {
                            sshTunnelHostID = hosts.first?.id
                        }
                    }
                }

                if mode == .sshTunnel {
                    if hosts.isEmpty {
                        Label(
                            "No saved SSH hosts yet. Add an SSH host first, or use Direct mode.",
                            systemImage: "server.rack"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        Picker("SSH Host", selection: $sshTunnelHostID) {
                            Text("Select SSH Host…").tag(UUID?.none)
                            if let sshTunnelHostID, !hosts.contains(where: { $0.id == sshTunnelHostID }) {
                                Text("Deleted SSH Host").tag(UUID?.some(sshTunnelHostID))
                            }
                            ForEach(hosts) { host in
                                Text(hostDisplayName(host)).tag(UUID?.some(host.id))
                            }
                        }
                    }
                }
            } header: {
                Text("Connection")
            } footer: {
                Text(
                    mode == .direct
                        ? "Connects directly to a VNC server on your local network or Tailscale."
                        : "Tunnels VNC traffic through an encrypted SSH -L port forward."
                )
            }

            Section {
                TextField(
                    mode == .direct ? "192.168.1.50 or mac-mini.ts.net" : "127.0.0.1",
                    text: $hostname
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.body.monospaced())
                .focused($focusedField, equals: .hostname)
                .submitLabel(.next)
                .onSubmit { focusedField = .port }

                TextField("Port (5900)", text: $port)
                    .keyboardType(.numberPad)
                    .font(.body.monospacedDigit())
                    .focused($focusedField, equals: .port)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .username }
            } header: {
                Text(mode == .direct ? "VNC Server" : "Remote VNC Endpoint")
            } footer: {
                if let validationMessage {
                    Text(validationMessage)
                }
            }

            Section {
                TextField("Username (macOS Screen Sharing)", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .username)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .password }

                SecureField(
                    hasSavedPassword && !pendingPasswordClear
                        ? "Saved password (enter new to replace)"
                        : "VNC Password (optional)",
                    text: $password
                )
                .textContentType(.password)
                .focused($focusedField, equals: .password)
                .submitLabel(.done)
                .onSubmit { focusedField = nil }

                if hasSavedPassword && !pendingPasswordClear {
                    Button(role: .destructive) {
                        AppHaptics.impact(.light)
                        password = ""
                        pendingPasswordClear = true
                    } label: {
                        Label("Clear Saved Password", systemImage: "trash")
                    }
                }

                Toggle("View-Only Mode", isOn: $viewOnly)
            } header: {
                Text("Authentication & Options")
            } footer: {
                Text("Passwords are stored securely in the Keychain.")
            }

            if connection != nil {
                Section {
                    Button(role: .destructive) {
                        confirmingDelete = true
                    } label: {
                        Label("Delete VNC Desktop", systemImage: "trash")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(connection == nil ? "New VNC Desktop" : "Edit VNC Desktop")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .fontWeight(.semibold)
                    .disabled(!isValid)
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focusedField = nil
                }
            }
        }
        .onAppear {
            loadInitialStateIfNeeded()
        }
        .onDisappear {
            bonjourBrowser.stop()
        }
        .alert(
            "Error",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
        .alert(
            "Delete VNC desktop?",
            isPresented: $confirmingDelete
        ) {
            Button("Delete VNC Desktop", role: .destructive) {
                deleteExisting()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let name = connection?.displayTitle ?? "this VNC desktop"
            Text("Deleting \"\(name)\" will also remove its saved VNC password.")
        }
        .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
        .tint(palette.proBrandAmber)
    }

    // MARK: - Helpers

    @ViewBuilder
    private var localNetworkSection: some View {
        Section {
            if bonjourBrowser.status == .idle
                || (bonjourBrowser.status == .stopped && bonjourBrowser.discoveredHosts.isEmpty) {
                Button {
                    AppHaptics.impact(.light)
                    bonjourBrowser.start()
                } label: {
                    Label("Discover Nearby VNC Desktops", systemImage: "dot.radiowaves.left.and.right")
                }
            } else {
                if bonjourBrowser.isScanning {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text(
                            bonjourBrowser.discoveredHosts.isEmpty
                                ? "Scanning local network for VNC desktops…"
                                : "Scanning local network…"
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        Spacer()
                        Button("Stop") {
                            AppHaptics.impact(.light)
                            bonjourBrowser.stop()
                        }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.borderless)
                    }
                } else if bonjourBrowser.status == .permissionDenied {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(
                            "Local Network access is turned off for AmberTTY.",
                            systemImage: "wifi.exclamationmark"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                        .font(.footnote.weight(.semibold))
                    }
                } else if case .failed(let message) = bonjourBrowser.status {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("Scan Local Network") {
                            AppHaptics.impact(.light)
                            bonjourBrowser.start()
                        }
                        .font(.footnote.weight(.semibold))
                    }
                }

                ForEach(bonjourBrowser.discoveredHosts) { discovered in
                    let isSelected = mode == .direct
                        && trimmedHost.caseInsensitiveCompare(discovered.suggestedHostname) == .orderedSame
                        && parsedPort == discovered.port
                    Button {
                        applyDiscoveredDesktop(discovered)
                    } label: {
                        HStack(spacing: 12) {
                            ProSquircleIcon(
                                symbolName: "display",
                                tint: isSelected ? palette.healthy : palette.proBrandAmber,
                                size: .compact,
                                theme: theme
                            )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(discovered.serviceName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(discovered.endpointSummary)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 8)

                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(palette.healthy)
                            } else {
                                Text("Fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.proBrandAmber)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                if bonjourBrowser.status == .stopped && !bonjourBrowser.discoveredHosts.isEmpty {
                    Button {
                        AppHaptics.impact(.light)
                        bonjourBrowser.start()
                    } label: {
                        Label("Scan Local Network", systemImage: "arrow.clockwise")
                            .font(.subheadline)
                    }
                }
            }
        } header: {
            Text("Local Network")
        } footer: {
            if bonjourBrowser.status == .idle {
                Text("Finds Macs with Screen Sharing and VNC desktops (_rfb._tcp) on your local network.")
            }
        }
    }

    nonisolated static func prefilledFields(
        from discovered: DiscoveredLANHost
    ) -> (label: String, hostname: String, port: String) {
        (
            label: discovered.serviceName,
            hostname: discovered.suggestedHostname,
            port: String(discovered.port)
        )
    }

    private func applyDiscoveredDesktop(_ discovered: DiscoveredLANHost) {
        let fields = Self.prefilledFields(from: discovered)
        mode = .direct
        label = fields.label
        hostname = fields.hostname
        port = fields.port
        AppHaptics.impact(.light)
        if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            focusedField = .username
        }
    }

    private func hostDisplayName(_ host: Host) -> String {
        let trimmed = host.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host.hostname : trimmed
    }

    private func loadInitialStateIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        guard let existing = connection else { return }

        label = existing.label
        hostname = existing.hostname
        port = String(existing.port)
        username = existing.username
        viewOnly = existing.viewOnly
        if let tunnelID = existing.sshTunnelHostID {
            mode = .sshTunnel
            sshTunnelHostID = tunnelID
        } else {
            mode = .direct
            sshTunnelHostID = nil
        }

        if let saved = try? KeychainStore().readVNCPassword(for: existing.id), !saved.isEmpty {
            hasSavedPassword = true
        }
    }

    private func save() {
        guard let validPort = parsedPort, isValid else { return }

        let now = Date()
        let entryID = connection?.id ?? UUID()
        let entry = VNCSavedConnection(
            id: entryID,
            label: label.trimmingCharacters(in: .whitespacesAndNewlines),
            hostname: trimmedHost,
            port: validPort,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            sshTunnelHostID: mode == .sshTunnel ? sshTunnelHostID : nil,
            viewOnly: viewOnly,
            createdAt: connection?.createdAt ?? now,
            updatedAt: now
        )

        do {
            if !password.isEmpty {
                try KeychainStore().saveVNCPassword(
                    password,
                    for: entryID,
                    synchronizable: AppContainer.syncEnabledAtLaunch
                )
            } else if pendingPasswordClear {
                try KeychainStore().deleteVNCPassword(for: entryID)
            }
        } catch {
            errorMessage = "Could not update Keychain password: \(error.localizedDescription)"
            return
        }

        VNCSavedConnectionStore.upsert(entry)
        AppHaptics.notify(.success)
        onSaved?()
        dismiss()
    }

    private func deleteExisting() {
        guard let existing = connection else { return }
        VNCSavedConnectionStore.delete(id: existing.id)
        try? KeychainStore().deleteVNCPassword(for: existing.id)
        AppHaptics.notify(.warning)
        onDeleted?()
        dismiss()
    }
}
