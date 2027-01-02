import SwiftUI
import SwiftData
import Store
import TermUI
import WidgetKit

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

    struct SplitHostnameResult: Equatable, Sendable {
        let user: String?
        let hostname: String
        let port: Int?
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
    @State private var selectedIconOverride: HostIconKind?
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

    /// Effective `(user, hostname, port)` taking into account an unsplit `[ssh ]user@host[:port]` currently in `hostname`.
    private var effectiveEndpoint: (user: String, hostname: String, port: Int?) {
        if let split = Self.parsePastedHostnameEndpoint(trimmedHost) {
            let resolvedUser = split.user ?? trimmedUser
            let resolvedPort = split.port ?? portValue
            return (resolvedUser, split.hostname, resolvedPort)
        }
        return (trimmedUser, trimmedHost, portValue)
    }

    private var hostValidationMessage: String? {
        let ep = effectiveEndpoint
        return Self.validateHostFields(hostname: ep.hostname, user: ep.user, port: ep.port)
    }

    private var duplicateHostNotice: String? {
        let ep = effectiveEndpoint
        guard hostValidationMessage == nil,
              let resolvedPort = ep.port,
              let duplicate = Self.findDuplicateHost(
                username: ep.user,
                hostname: ep.hostname,
                port: resolvedPort,
                excludingID: editingHostID,
                in: allHosts
              ) else {
            return nil
        }
        let dupName = duplicate.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = dupName.isEmpty ? duplicate.hostname : dupName
        let portSuffix = resolvedPort == 22 ? "" : ":\(String(resolvedPort))"
        return "Matches existing saved host \"\(displayTitle)\" (\(ep.user)@\(ep.hostname)\(portSuffix))."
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

    private var autoInferredIconKind: HostIconKind {
        Self.inferredIconKind(
            label: label,
            hostname: effectiveEndpoint.hostname,
            tags: Self.tagsCommittingPendingInput(tags: tags, pendingInput: tagInput)
        )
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
                    .onSubmit {
                        applyHostnameAutoSplitIfNeeded()
                        focusedField = .port
                    }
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

                iconPickerRow

                if let duplicateHostNotice {
                    Label(duplicateHostNotice, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                Button("Done") {
                    applyHostnameAutoSplitIfNeeded()
                    focusedField = nil
                }
            }
        }
        .onChange(of: hostname) { oldValue, newValue in
            // Auto-split multi-character pastes (`[ssh ]user@host[:port]` or `ssh://...`) immediately
            // without ripping `:port` mid-keystroke while typing manually.
            let delta = abs(newValue.count - oldValue.count)
            let trimmedNew = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if delta > 1
                || trimmedNew.lowercased().hasPrefix("ssh ")
                || trimmedNew.lowercased().hasPrefix("ssh://") {
                applyHostnameAutoSplitIfNeeded()
            }
        }
        .onChange(of: focusedField) { oldFocus, newFocus in
            if oldFocus == .hostname && newFocus != .hostname {
                applyHostnameAutoSplitIfNeeded()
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
    private var iconPickerRow: some View {
        let inferred = autoInferredIconKind
        let activeSummary = selectedIconOverride?.displayName ?? "Auto · \(inferred.displayName)"

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Icon")
                    .font(.subheadline)
                Spacer()
                Text(activeSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    iconPickerChip(
                        overrideChoice: nil,
                        displayedKind: inferred,
                        caption: "Auto",
                        accessibilityTitle: "Auto (\(inferred.displayName))"
                    )

                    ForEach(HostIconKind.allCases) { kind in
                        iconPickerChip(
                            overrideChoice: kind,
                            displayedKind: kind,
                            caption: kind.shortLabel,
                            accessibilityTitle: kind.displayName
                        )
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 4)
    }

    private func iconPickerChip(
        overrideChoice: HostIconKind?,
        displayedKind: HostIconKind,
        caption: String,
        accessibilityTitle: String
    ) -> some View {
        let isSelected = selectedIconOverride == overrideChoice
        let tint = HostIconStyle.tint(for: displayedKind, theme: theme)

        return Button {
            guard selectedIconOverride != overrideChoice else { return }
            AppHaptics.impact(.light)
            selectedIconOverride = overrideChoice
        } label: {
            VStack(spacing: 5) {
                ProSquircleIcon(
                    symbolName: displayedKind.symbolName,
                    tint: tint,
                    size: .row,
                    emphasis: isSelected ? .selected : .standard,
                    theme: theme
                )

                Text(caption)
                    .font(.caption2.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 56)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? tint.opacity(palette.isDark ? 0.12 : 0.08) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? tint.opacity(0.55) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Icon: \(accessibilityTitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

    // MARK: - Testable Parsing, Validation & Persistence Helpers

    nonisolated static func prefilledFields(
        from discovered: DiscoveredLANHost
    ) -> (label: String, hostname: String, port: String) {
        (
            label: discovered.serviceName,
            hostname: discovered.suggestedHostname,
            port: String(discovered.port)
        )
    }

    /// Parses pasted `[ssh ]user@host[:port]`, `ssh://[user@]host[:port][/]`, or `host:port` text in the Hostname field.
    /// Returns `nil` when `raw` is already a plain hostname/IP or is malformed (e.g. stray `@` or URL path `/foo`).
    nonisolated static func parsePastedHostnameEndpoint(_ raw: String) -> SplitHostnameResult? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        let hasSSHPrefix = lower.hasPrefix("ssh ") || lower.hasPrefix("ssh\t") || lower.hasPrefix("ssh://")
        if hasSSHPrefix || trimmed.contains(where: \.isWhitespace) {
            guard let target = QuickConnectTarget.parse(trimmed) else { return nil }
            let explicitUser = QuickConnectTarget.extractExplicitUser(from: trimmed)
            let explicitPort = QuickConnectTarget.extractExplicitPort(from: trimmed)
            return SplitHostnameResult(
                user: explicitUser,
                hostname: target.host,
                port: explicitPort
            )
        }

        var working = trimmed
        var strippedTrailingSlash = false
        if working.hasSuffix("/"), !working.dropLast().contains("/") {
            working = String(working.dropLast())
            strippedTrailingSlash = true
        }
        guard !working.isEmpty, !working.contains("/") else { return nil }

        var parsedUser: String?
        if working.contains("@") {
            let atParts = working.split(separator: "@", omittingEmptySubsequences: false)
            guard atParts.count == 2, !atParts[0].isEmpty, !atParts[1].isEmpty else {
                return nil
            }
            parsedUser = String(atParts[0])
            working = String(atParts[1])
        }

        var parsedHost = working
        var parsedPort: Int?
        var strippedBrackets = false

        if working.hasPrefix("[") {
            guard let closeIdx = working.firstIndex(of: "]") else { return nil }
            let inner = String(working[working.index(after: working.startIndex)..<closeIdx])
            guard !inner.isEmpty else { return nil }
            let remainder = working[working.index(after: closeIdx)...]
            if remainder.isEmpty {
                parsedHost = inner
                strippedBrackets = true
            } else if remainder.hasPrefix(":"),
                      remainder.dropFirst().allSatisfy(\.isNumber),
                      let portNum = Int(remainder.dropFirst()),
                      (1...65535).contains(portNum) {
                parsedHost = inner
                parsedPort = portNum
                strippedBrackets = true
            } else {
                return nil
            }
        } else {
            let colonParts = working.split(separator: ":", omittingEmptySubsequences: false)
            if colonParts.count == 2,
               !colonParts[0].isEmpty,
               !colonParts[1].isEmpty,
               colonParts[1].allSatisfy(\.isNumber),
               let portNum = Int(colonParts[1]),
               (1...65535).contains(portNum) {
                parsedHost = String(colonParts[0])
                parsedPort = portNum
            } else if colonParts.count == 2 {
                // Single colon with invalid port suffix -> do not split.
                return nil
            }
        }

        guard !parsedHost.isEmpty,
              !parsedHost.contains("@"),
              !parsedHost.contains("/"),
              !parsedHost.contains(where: \.isWhitespace) else {
            return nil
        }

        let didSplit = parsedUser != nil || parsedPort != nil || strippedTrailingSlash || strippedBrackets
        guard didSplit else { return nil }
        return SplitHostnameResult(user: parsedUser, hostname: parsedHost, port: parsedPort)
    }

    nonisolated static func validateHostFields(hostname: String, user: String, port: Int?) -> String? {
        if hostname.isEmpty && user.isEmpty {
            return "Enter a hostname and username to save."
        }
        if hostname.isEmpty {
            return "Enter a hostname to save."
        }
        if hostname.contains(where: \.isWhitespace) {
            return "Hostname cannot contain spaces."
        }
        if hostname.contains("@") {
            return "Hostname cannot contain '@'. Put the username in the User field."
        }
        if hostname.contains("/") {
            return "Hostname cannot contain '/' or URL paths."
        }
        if user.isEmpty {
            return "Enter a username to save."
        }
        if port == nil {
            return "Port must be between 1 and 65535."
        }
        return nil
    }

    static func findDuplicateHost(
        username: String,
        hostname: String,
        port: Int,
        excludingID: UUID?,
        in hosts: [Host]
    ) -> Host? {
        let cleanHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty, !cleanUser.isEmpty else { return nil }
        return hosts.first { existing in
            existing.id != excludingID
                && existing.hostname.caseInsensitiveCompare(cleanHost) == .orderedSame
                && existing.port == port
                && existing.username == cleanUser
        }
    }

    nonisolated static func tagsCommittingPendingInput(tags: [String], pendingInput: String) -> [String] {
        let trimmedPending = pendingInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPending.isEmpty {
            return normalizedTags(from: tags)
        }
        return normalizedTags(from: tags + [trimmedPending])
    }

    nonisolated static func inferredIconKind(
        label: String,
        hostname: String,
        tags: [String]
    ) -> HostIconKind {
        HostIconClassifier.classify(tags: tags, label: label, hostname: hostname)
    }

    @discardableResult
    nonisolated static func persistIconOverride(
        _ iconOverride: HostIconKind?,
        for hostID: UUID,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = HostIconOverrideStore.sharedAppGroupDefaults()
    ) -> Bool {
        let previous = HostIconOverrideStore.override(
            for: hostID,
            primaryDefaults: primaryDefaults,
            sharedDefaults: sharedDefaults
        )
        guard previous != iconOverride else { return false }
        HostIconOverrideStore.setOverride(
            iconOverride,
            for: hostID,
            primaryDefaults: primaryDefaults,
            sharedDefaults: sharedDefaults
        )
        return true
    }

    @MainActor
    @discardableResult
    static func persistHostRecord(
        existingHost: Host?,
        previouslyCreated: Host?,
        label: String,
        hostname: String,
        port: Int,
        username: String,
        authMethod: String,
        keyID: UUID?,
        tags: [String],
        pendingTagInput: String,
        tmuxOn: Bool,
        tmux: String,
        proxyJumpHostID: UUID?,
        forwardAgent: Bool,
        in context: ModelContext
    ) throws -> (savedHost: Host, insertedNewRecord: Bool) {
        let target = existingHost ?? previouslyCreated ?? Host()
        let isNew = (target.modelContext == nil) && previouslyCreated == nil
        target.label = label
        target.hostname = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        target.port = port
        target.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        target.authMethod = authMethod
        target.keyID = authMethod == "key" ? keyID : nil
        target.tags = tagsCommittingPendingInput(tags: tags, pendingInput: pendingTagInput)
        let cleanTmux = tmux.trimmingCharacters(in: .whitespacesAndNewlines)
        target.tmuxCommand = tmuxOn ? cleanTmux : nil
        target.proxyJumpHostID = proxyJumpHostID
        target.forwardAgent = forwardAgent
        target.touch()
        if isNew {
            context.insert(target)
        }
        try context.save()
        return (target, isNew)
    }

    private func applyHostnameAutoSplitIfNeeded() {
        guard let split = Self.parsePastedHostnameEndpoint(hostname) else { return }
        hostname = split.hostname
        if let splitUser = split.user, !splitUser.isEmpty {
            user = splitUser
        }
        if let splitPort = split.port {
            port = String(splitPort)
        }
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

    nonisolated static func normalizedTags(from rawTags: [String]) -> [String] {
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
        let endpoint = candidate.port == 22 ? candidate.hostname : "\(candidate.hostname):\(String(candidate.port))"
        if trimmedLabel.isEmpty {
            return endpoint
        }
        if trimmedLabel.caseInsensitiveCompare(candidate.hostname) == .orderedSame {
            return candidate.port == 22 ? trimmedLabel : "\(trimmedLabel):\(String(candidate.port))"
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
        selectedIconOverride = HostIconOverrideStore.override(for: host.id)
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
        applyHostnameAutoSplitIfNeeded()
        guard hostValidationMessage == nil, authValidationMessage == nil, let portValue else { return }
        let committedTags = Self.tagsCommittingPendingInput(tags: tags, pendingInput: tagInput)
        tags = committedTags
        tagInput = ""

        let target: Host
        do {
            let persisted = try Self.persistHostRecord(
                existingHost: host,
                previouslyCreated: created,
                label: label,
                hostname: trimmedHost,
                port: portValue,
                username: trimmedUser,
                authMethod: auth,
                keyID: keyID,
                tags: committedTags,
                pendingTagInput: "",
                tmuxOn: tmuxOn,
                tmux: tmux,
                proxyJumpHostID: proxyJumpHostID,
                forwardAgent: forwardAgent,
                in: context
            )
            target = persisted.savedHost
            if persisted.insertedNewRecord {
                created = target
            }
            if Self.persistIconOverride(selectedIconOverride, for: target.id) {
                WidgetCenter.shared.reloadAllTimelines()
            }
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
