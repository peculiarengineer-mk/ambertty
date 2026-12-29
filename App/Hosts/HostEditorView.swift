import SwiftUI
import SwiftData
import Store
import TermUI

/// Saved passwords live in Keychain under the host's ID, never in SwiftData.
enum HostSecrets {
    static let passwordService = KeychainService.hostPassword
    static func readPassword(for id: UUID) throws -> String? {
        try KeychainStore().read(service: passwordService, account: id.uuidString)
            .map { String(decoding: $0, as: UTF8.self) }
    }
    static func password(for id: UUID) -> String? {
        try? readPassword(for: id)
    }
    static func savePassword(_ pw: String, for id: UUID) throws {
        let keychain = KeychainStore()
        let account = id.uuidString
        // A save never turns an already-synced password local; a failed lookup throws instead of guessing.
        let hasSynced = try keychain.readAll(service: passwordService)
            .contains { $0.account == account && $0.synchronizable }
        try keychain.save(Data(pw.utf8), service: passwordService, account: account,
                          synchronizable: AppContainer.syncEnabledAtLaunch || hasSynced)
    }
    static func tryDeletePassword(for id: UUID) throws {
        try KeychainStore().delete(service: passwordService, account: id.uuidString)
    }
    static func deletePassword(for id: UUID) {
        try? tryDeletePassword(for: id)
    }
}

struct HostEditorView: View {
    private enum Field: Hashable {
        case label, hostname, port, user, password, tmux, tag
    }

    let host: Host?
    var onSaved: (() -> Void)? = nil
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Query(sort: \Host.label) private var allHosts: [Host]
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    @State private var bonjourBrowser = BonjourServiceBrowser(kind: .ssh)
    @State private var label = ""
    @State private var hostname = ""
    @State private var port = "22"
    @State private var user = ""
    @State private var auth = "password"
    @State private var keyID: UUID?
    @State private var password = ""
    @State private var tmux = ""
    @State private var tmuxOn = false
    @State private var tags: [String] = []
    @State private var tagInput = ""
    @State private var proxyJumpHostID: UUID?
    @State private var forwardAgent = false
    /// The host inserted by a first Save, so a retried Save after a Keychain failure updates it
    /// instead of inserting a duplicate.
    @State private var created: Host?
    @State private var keys: [StoredKey] = []
    @State private var passwordLoaded = false
    @State private var didLoad = false
    @State private var showGenerateKey = false
    @State private var showImportKey = false
    @State private var error: String?
    @FocusState private var focusedField: Field?

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var portValue: Int? {
        let trimmed = port.trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(trimmed).flatMap { (1...65535).contains($0) ? $0 : nil }
    }
    private var isSelectedKeyMissing: Bool {
        guard let keyID else { return false }
        return !keys.contains { $0.id == keyID }
    }
    private var trimmedHost: String { hostname.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedUser: String { user.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedTagInput: String { tagInput.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hostValidationMessage: String? {
        if trimmedHost.isEmpty && trimmedUser.isEmpty {
            return "Enter a hostname and username to save."
        }
        if trimmedHost.isEmpty {
            return "Enter a hostname to save."
        }
        if trimmedHost.contains(where: \.isWhitespace) {
            return "Hostname cannot contain spaces."
        }
        if trimmedUser.isEmpty {
            return "Enter a username to save."
        }
        if portValue == nil {
            return "Port must be between 1 and 65535."
        }
        return nil
    }

    private var authValidationMessage: String? {
        if auth == "key", (keyID == nil || !keys.contains { $0.id == keyID }) {
            return "Select or create an SSH key."
        }
        return nil
    }

    private var valid: Bool {
        hostValidationMessage == nil && authValidationMessage == nil
    }

    private var existingTagSuggestions: [String] {
        let allCleaned = allHosts.flatMap { Self.normalizedTags(from: $0.tags) }
        return Set(allCleaned)
            .filter { !tags.contains($0) }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var editingHostID: UUID? {
        host?.id ?? created?.id
    }

    private var eligibleJumpHosts: [Host] {
        allHosts.filter { candidate in
            SSHOptionsBuilder.canSelectJumpHost(candidate, forHostID: editingHostID, allHosts: allHosts)
        }
    }

    private var selectedJumpHost: Host? {
        guard let proxyJumpHostID else { return nil }
        return eligibleJumpHosts.first(where: { $0.id == proxyJumpHostID })
            ?? allHosts.first(where: { $0.id == proxyJumpHostID })
    }

    private var jumpHostWarning: String? {
        guard let jump = selectedJumpHost else { return nil }
        let trimmedLabel = jump.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedLabel.isEmpty ? jump.hostname : trimmedLabel
        if jump.authMethod == "keyboardInteractive" {
            return "\"\(name)\" uses interactive 2FA — Jump Hosts need SSH key auth or a saved password."
        }
        if jump.authMethod != "key", HostSecrets.password(for: jump.id) == nil {
            return "\"\(name)\" has no saved password — Jump Hosts need SSH key auth or a saved password."
        }
        return nil
    }

    var body: some View {
        Form {
            if host == nil {
                localNetworkSection
            }

            Section {
                TextField("Label", text: $label)
                    .focused($focusedField, equals: .label)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .hostname }
                TextField("Hostname", text: $hostname)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .focused($focusedField, equals: .hostname)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .port }
                LabeledContent("Port") {
                    TextField("22", text: $port)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .font(.system(.body, design: .monospaced))
                        .focused($focusedField, equals: .port)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .user }
                }
                TextField("User", text: $user)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .user)
                    .submitLabel(auth == "key" ? .done : .next)
                    .onSubmit { focusedField = auth == "key" ? nil : .password }
            } header: {
                Text("Host")
            } footer: {
                if let hostValidationMessage {
                    Text(hostValidationMessage)
                }
            }

            Section {
                Picker("Method", selection: $auth) {
                    Text("Password").tag("password")
                    Text("Key").tag("key")
                    Text("Keyboard-interactive").tag("keyboardInteractive")
                }
                if auth == "key" {
                    if keys.isEmpty {
                        if isSelectedKeyMissing {
                            Label(
                                "The selected key is missing or deleted from this device. Generate or import a key below.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                        } else {
                            Label(
                                "No SSH keys yet — generate or import one below.",
                                systemImage: "key.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    } else {
                        Picker("Key", selection: $keyID) {
                            Text("Select…").tag(UUID?.none)
                            if let keyID, !keys.contains(where: { $0.id == keyID }) {
                                Text("Missing Key").tag(UUID?.some(keyID))
                            }
                            ForEach(keys) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                        if isSelectedKeyMissing {
                            Label(
                                "The selected key is missing or deleted from this device. Choose, generate, or import a key.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                        }
                    }
                    Button {
                        showGenerateKey = true
                    } label: {
                        Label("Generate Key", systemImage: "plus.circle")
                    }
                    Button {
                        showImportKey = true
                    } label: {
                        Label("Import Key", systemImage: "square.and.arrow.down")
                    }
                } else {
                    SecureField("Saved password (optional)", text: $password)
                        .focused($focusedField, equals: .password)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                }
            } header: {
                Text("Authentication")
            } footer: {
                if let authValidationMessage {
                    Text(authValidationMessage)
                }
            }

            Section("Tags") {
                if !tags.isEmpty {
                    FlowLayout(spacing: 8) {
                        ForEach(tags, id: \.self) { tag in
                            Button {
                                removeTag(tag)
                            } label: {
                                HStack(spacing: 5) {
                                    Text(tag)
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                }
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .foregroundStyle(theme.accentColor)
                                .background(theme.accentColor.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove tag \(tag)")
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack(spacing: 8) {
                    TextField("Add tag", text: $tagInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .tag)
                        .submitLabel(.done)
                        .onSubmit { addTag(tagInput) }

                    Button("Add") {
                        addTag(tagInput)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(trimmedTagInput.isEmpty)
                }

                if !existingTagSuggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Suggestions")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(existingTagSuggestions, id: \.self) { suggestion in
                                    Button {
                                        addTag(suggestion)
                                    } label: {
                                        Label(suggestion, systemImage: "plus")
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .foregroundStyle(Color.primary)
                                            .background(Color.secondary.opacity(0.14), in: Capsule())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Add tag \(suggestion)")
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("Session") {
                Toggle("Attach to tmux", isOn: $tmuxOn)
                if tmuxOn {
                    TextField(TmuxAttach.defaultCommand, text: $tmux)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .tmux)
                }
            }

            Section {
                Picker("Jump Host (ProxyJump)", selection: $proxyJumpHostID) {
                    Text("None").tag(UUID?.none)
                    if let currentJumpID = proxyJumpHostID,
                       !eligibleJumpHosts.contains(where: { $0.id == currentJumpID }) {
                        Text("Unavailable Host").tag(UUID?.some(currentJumpID))
                    }
                    ForEach(eligibleJumpHosts) { candidate in
                        Text(jumpHostOptionLabel(for: candidate)).tag(UUID?.some(candidate.id))
                    }
                }

                if let jumpHostWarning {
                    Label(jumpHostWarning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.warning)
                }

                Toggle("Forward SSH Agent (-A)", isOn: $forwardAgent)
            } header: {
                Text("Jump Host & Agent")
            } footer: {
                Text("Allows this server to authenticate using your local SSH keys while connected. Only enable on hosts you trust.")
            }

            if let error {
                Text(error)
                    .foregroundStyle(.red)
            }
        }
        .navigationTitle(host == nil ? "New Host" : "Edit Host")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(!valid) }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
            }
        }
        .sheet(isPresented: $showGenerateKey) {
            KeyGenerateView(onCreatedKey: { newKey in
                reloadKeysAndSelect(newKey.id)
            })
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(palette.accent)
        }
        .sheet(isPresented: $showImportKey) {
            KeyImportView(onCreatedKey: { newKey in
                reloadKeysAndSelect(newKey.id)
            })
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(palette.accent)
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            load()
        }
        .onDisappear {
            bonjourBrowser.stop()
        }
    }

    @ViewBuilder
    private var localNetworkSection: some View {
        Section {
            if bonjourBrowser.status == .idle
                || (bonjourBrowser.status == .stopped && bonjourBrowser.discoveredHosts.isEmpty) {
                Button {
                    AppHaptics.impact(.light)
                    bonjourBrowser.start()
                } label: {
                    Label("Discover Nearby SSH Hosts", systemImage: "dot.radiowaves.left.and.right")
                }
            } else {
                if bonjourBrowser.isScanning {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text(
                            bonjourBrowser.discoveredHosts.isEmpty
                                ? "Scanning local network for SSH servers…"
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
                    let isSelected = trimmedHost.caseInsensitiveCompare(discovered.suggestedHostname) == .orderedSame
                        && portValue == Int(discovered.port)
                    Button {
                        applyDiscoveredHost(discovered)
                    } label: {
                        HStack(spacing: 12) {
                            ProSquircleIcon(
                                symbolName: "desktopcomputer",
                                tint: isSelected ? palette.healthy : palette.accent,
                                size: .compact,
                                theme: theme
                            )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(discovered.serviceName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(discovered.port == 22 ? discovered.suggestedHostname : discovered.endpointSummary)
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
                                    .foregroundStyle(theme.accentColor)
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
                Text("Finds Macs and Linux servers advertising SSH (_ssh._tcp) on your Wi-Fi or LAN.")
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

    private func applyDiscoveredHost(_ discovered: DiscoveredLANHost) {
        let fields = Self.prefilledFields(from: discovered)
        label = fields.label
        hostname = fields.hostname
        port = fields.port
        AppHaptics.impact(.light)
        if trimmedUser.isEmpty {
            focusedField = .user
        }
    }

    private static func normalizedTags(from rawTags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in rawTags {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private func addTag(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !tags.contains(trimmed) {
            tags.append(trimmed)
            AppHaptics.impact(.light)
        }
        tagInput = ""
    }

    private func removeTag(_ tag: String) {
        tags.removeAll { $0 == tag }
        AppHaptics.impact(.light)
    }

    private func jumpHostOptionLabel(for candidate: Host) -> String {
        let trimmedLabel = candidate.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = candidate.port == 22 ? candidate.hostname : "\(candidate.hostname):\(candidate.port)"
        if trimmedLabel.isEmpty {
            return endpoint
        }
        if trimmedLabel.caseInsensitiveCompare(candidate.hostname) == .orderedSame {
            return candidate.port == 22 ? trimmedLabel : "\(trimmedLabel):\(candidate.port)"
        }
        return "\(trimmedLabel) (\(endpoint))"
    }

    private func reloadKeysAndSelect(_ newKeyID: UUID) {
        do {
            keys = try KeyStore().list()
            keyID = newKeyID
        } catch {
            self.error = "Could not load SSH keys: \(error.localizedDescription)"
        }
    }

    private func load() {
        var loadErrors: [String] = []
        do {
            keys = try KeyStore().list()
        } catch {
            keys = []
            loadErrors.append("Could not load SSH keys: \(error.localizedDescription)")
        }
        guard let host else {
            passwordLoaded = true
            error = loadErrors.isEmpty ? nil : loadErrors.joined(separator: "\n")
            return
        }
        label = host.label
        hostname = host.hostname
        port = String(host.port)
        user = host.username
        auth = host.authMethod
        keyID = host.keyID
        tmuxOn = host.tmuxCommand != nil
        tmux = host.tmuxCommand ?? ""
        tags = Self.normalizedTags(from: host.tags)
        proxyJumpHostID = host.proxyJumpHostID
        forwardAgent = host.forwardAgent
        do {
            password = try HostSecrets.readPassword(for: host.id) ?? ""
            passwordLoaded = true
        } catch {
            password = ""
            passwordLoaded = false
            loadErrors.append("Could not read saved password: \(error.localizedDescription)")
        }
        error = loadErrors.isEmpty ? nil : loadErrors.joined(separator: "\n")
    }

    private func save() {
        guard let portValue else { return }
        let isNew = host == nil && created == nil
        let target = host ?? created ?? Host()
        target.label = label
        target.hostname = trimmedHost
        target.port = portValue
        target.username = trimmedUser
        target.authMethod = auth
        target.keyID = auth == "key" ? keyID : nil
        target.tags = Self.normalizedTags(from: tags)
        let t = tmux.trimmingCharacters(in: .whitespacesAndNewlines)
        // nil = off, empty = the default command
        target.tmuxCommand = tmuxOn ? t : nil
        target.proxyJumpHostID = proxyJumpHostID
        target.forwardAgent = forwardAgent
        target.touch()
        do {
            if isNew { context.insert(target) }
            try context.save()
            if isNew { created = target }
        } catch {
            context.rollback()
            self.error = "Could not save: \(error.localizedDescription)"
            return
        }
        do {
            if auth != "key", !password.isEmpty {
                try HostSecrets.savePassword(password, for: target.id)
            } else if passwordLoaded {
                try HostSecrets.tryDeletePassword(for: target.id)
            }
            onSaved?()
            dismiss()
        } catch {
            let action = (auth != "key" && !password.isEmpty) ? "stored" : "removed"
            self.error = "Host saved, but the password could not be \(action): \(error.localizedDescription)"
        }
    }
}
