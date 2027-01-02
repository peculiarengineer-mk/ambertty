import SwiftUI
import SwiftData
import UIKit
import UniformTypeIdentifiers
import Store
import TermUI

/// Testable resolution helpers for matching `~/.ssh/config` `IdentityFile`, default usernames, and inline `ProxyJump` bastions.
enum SSHConfigImportHelper {
    enum KeyOverride: Equatable, Sendable {
        case password
        case key(UUID)
    }

    static func effectiveUsername(for entry: SSHConfigEntry, defaultUsername: String) -> String {
        let explicit = entry.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty {
            return explicit
        }
        return defaultUsername.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func identityFileBasename(_ rawPath: String) -> String {
        var cleaned = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if (cleaned.hasPrefix("\"") && cleaned.hasSuffix("\""))
            || (cleaned.hasPrefix("'") && cleaned.hasSuffix("'")),
           cleaned.count >= 2 {
            cleaned = String(cleaned.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let normalizedSlashes = cleaned.replacingOccurrences(of: "\\", with: "/")
        let components = normalizedSlashes.split(separator: "/", omittingEmptySubsequences: true)
        return components.last.map(String.init) ?? cleaned
    }

    private static func strippedKeyStem(_ name: String) -> String {
        let lower = name.lowercased()
        for suffix in [".pub", ".pem", ".key"] where lower.hasSuffix(suffix) && name.count > suffix.count {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    private static func publicKeyComment(from publicKeyLine: String) -> String? {
        let tokens = publicKeyLine.split(whereSeparator: \.isWhitespace)
        guard tokens.count >= 3 else { return nil }
        let comment = tokens.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return comment.isEmpty ? nil : comment
    }

    private static func normalizedPublicKeyCore(_ raw: String) -> String? {
        let tokens = raw.split(whereSeparator: \.isWhitespace)
        guard tokens.count >= 2,
              tokens[0].hasPrefix("ssh-") || tokens[0].hasPrefix("ecdsa-") else {
            return nil
        }
        return "\(tokens[0]) \(tokens[1])"
    }

    static func matchDeviceKey(identityFile: String?, in deviceKeys: [StoredKey]) -> StoredKey? {
        guard let rawIdentity = identityFile?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawIdentity.isEmpty,
              !deviceKeys.isEmpty else {
            return nil
        }

        if let targetPubCore = normalizedPublicKeyCore(rawIdentity) {
            if let pubMatched = deviceKeys.first(where: {
                normalizedPublicKeyCore($0.publicKey) == targetPubCore
            }) {
                return pubMatched
            }
        }

        let basename = identityFileBasename(rawIdentity)
        guard !basename.isEmpty else { return nil }
        let targetStem = strippedKeyStem(basename)

        // 1. Direct match on StoredKey.name or its filename basename / stem.
        if let nameMatched = deviceKeys.first(where: { key in
            let keyTrimmed = key.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyTrimmed.isEmpty else { return false }
            let keyBase = identityFileBasename(keyTrimmed)
            let keyStem = strippedKeyStem(keyBase)
            return keyTrimmed.caseInsensitiveCompare(basename) == .orderedSame
                || keyBase.caseInsensitiveCompare(basename) == .orderedSame
                || (!targetStem.isEmpty && keyStem.caseInsensitiveCompare(targetStem) == .orderedSame)
        }) {
            return nameMatched
        }

        // 2. Match against public-key comment (often holds original filename or user@host tag).
        if let commentMatched = deviceKeys.first(where: { key in
            guard let comment = publicKeyComment(from: key.publicKey) else { return false }
            let commentBase = identityFileBasename(comment)
            let commentStem = strippedKeyStem(commentBase)
            return comment.caseInsensitiveCompare(basename) == .orderedSame
                || commentBase.caseInsensitiveCompare(basename) == .orderedSame
                || (!targetStem.isEmpty && commentStem.caseInsensitiveCompare(targetStem) == .orderedSame)
        }) {
            return commentMatched
        }

        return nil
    }

    static func resolveAuth(
        for entry: SSHConfigEntry,
        deviceKeys: [StoredKey],
        override: KeyOverride? = nil
    ) -> (authMethod: String, keyID: UUID?, unmatchedKeyBasename: String?) {
        if let override {
            switch override {
            case .password:
                return ("password", nil, nil)
            case .key(let id):
                if deviceKeys.contains(where: { $0.id == id }) {
                    return ("key", id, nil)
                }
            }
        }

        guard let rawIdentity = entry.identityFile?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawIdentity.isEmpty else {
            return ("password", nil, nil)
        }

        if let matched = matchDeviceKey(identityFile: rawIdentity, in: deviceKeys) {
            return ("key", matched.id, nil)
        }

        let base = identityFileBasename(rawIdentity)
        return ("password", nil, base.isEmpty ? rawIdentity : base)
    }

    static func parseInlineProxyJumpToken(
        _ rawToken: String,
        fallbackUsername: String
    ) -> (user: String, host: String, port: Int)? {
        var token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.caseInsensitiveCompare("none") != .orderedSame else {
            return nil
        }
        if token.lowercased().hasPrefix("ssh://") {
            token = String(token.dropFirst("ssh://".count))
        }
        if token.hasSuffix("/") {
            token = String(token.dropLast())
        }
        guard !token.isEmpty, !token.contains(where: \.isWhitespace), !token.contains("/") else {
            return nil
        }

        var user: String?
        var hostPart = token
        if let atIndex = hostPart.firstIndex(of: "@") {
            let candidateUser = String(hostPart[..<atIndex])
            let remainder = String(hostPart[hostPart.index(after: atIndex)...])
            guard !candidateUser.isEmpty, !remainder.isEmpty, !remainder.contains("@") else {
                return nil
            }
            user = candidateUser
            hostPart = remainder
        }

        let resolvedUser = (user ?? fallbackUsername).trimmingCharacters(in: .whitespacesAndNewlines)
        if hostPart.hasPrefix("[") {
            guard let closeIdx = hostPart.firstIndex(of: "]") else { return nil }
            let ipv6Host = String(hostPart[hostPart.index(after: hostPart.startIndex)..<closeIdx])
            guard !ipv6Host.isEmpty else { return nil }
            let remainder = hostPart[hostPart.index(after: closeIdx)...]
            if remainder.isEmpty {
                return (resolvedUser, ipv6Host, 22)
            }
            guard remainder.hasPrefix(":"),
                  let port = Int(remainder.dropFirst()),
                  (1...65535).contains(port) else {
                return nil
            }
            return (resolvedUser, ipv6Host, port)
        }

        let colonParts = hostPart.split(separator: ":", omittingEmptySubsequences: false)
        if colonParts.count == 1 {
            guard !hostPart.isEmpty else { return nil }
            return (resolvedUser, hostPart, 22)
        } else if colonParts.count == 2,
                  !colonParts[0].isEmpty,
                  colonParts[1].allSatisfy(\.isNumber),
                  let port = Int(colonParts[1]),
                  (1...65535).contains(port) {
            return (resolvedUser, String(colonParts[0]), port)
        }

        return nil
    }

    @MainActor
    @discardableResult
    static func importEntries(
        _ entries: [SSHConfigEntry],
        defaultUsername: String = "",
        deviceKeys: [StoredKey] = [],
        keyOverridesByEntryID: [UUID: KeyOverride] = [:],
        existingHosts: [Host],
        in modelContext: ModelContext
    ) throws -> [Host] {
        var importedPairs: [(entry: SSHConfigEntry, host: Host)] = []
        var allCreatedHosts: [Host] = []

        for entry in entries {
            let resolvedUser = effectiveUsername(for: entry, defaultUsername: defaultUsername)
            let resolvedAuth = resolveAuth(
                for: entry,
                deviceKeys: deviceKeys,
                override: keyOverridesByEntryID[entry.id]
            )
            let host = Host(
                label: entry.alias,
                hostname: entry.hostname,
                port: entry.port,
                username: resolvedUser,
                authMethod: resolvedAuth.authMethod,
                keyID: resolvedAuth.keyID,
                tags: ["imported"],
                forwardAgent: entry.forwardAgent
            )
            modelContext.insert(host)
            importedPairs.append((entry: entry, host: host))
            allCreatedHosts.append(host)
        }

        for (entry, host) in importedPairs {
            guard let rawProxyJump = entry.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawProxyJump.isEmpty,
                  rawProxyJump.caseInsensitiveCompare("none") != .orderedSame else {
                continue
            }

            if let existingMatchID = SSHOptionsBuilder.resolveImportedProxyJump(
                proxyJump: rawProxyJump,
                for: host,
                importedHosts: allCreatedHosts,
                existingHosts: existingHosts
            ) {
                host.proxyJumpHostID = existingMatchID
                continue
            }

            // Auto-create inline `user@bastion[:port]` (including multi-hop comma-separated chains)
            // when not yet present in imported or existing saved hosts.
            let hopTokens = rawProxyJump
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            var previousHopID: UUID?
            for hopToken in hopTokens {
                if let matchedHopID = SSHOptionsBuilder.resolveImportedProxyJump(
                    proxyJump: hopToken,
                    for: host,
                    importedHosts: allCreatedHosts,
                    existingHosts: existingHosts
                ) {
                    previousHopID = matchedHopID
                    continue
                }

                guard let parsedHop = parseInlineProxyJumpToken(
                    hopToken,
                    fallbackUsername: host.username
                ) else {
                    previousHopID = nil
                    break
                }

                // Prevent self-referencing jump host creation.
                if parsedHop.host.caseInsensitiveCompare(host.hostname) == .orderedSame
                    && parsedHop.port == host.port
                    && (parsedHop.user.isEmpty || parsedHop.user == host.username) {
                    previousHopID = nil
                    break
                }

                if let reusable = (allCreatedHosts + existingHosts).first(where: { candidate in
                    candidate.id != host.id
                        && candidate.hostname.caseInsensitiveCompare(parsedHop.host) == .orderedSame
                        && candidate.port == parsedHop.port
                        && (parsedHop.user.isEmpty || candidate.username == parsedHop.user)
                }) {
                    previousHopID = reusable.id
                    continue
                }

                let autoJumpHost = Host(
                    label: parsedHop.host,
                    hostname: parsedHop.host,
                    port: parsedHop.port,
                    username: parsedHop.user,
                    authMethod: host.keyID != nil ? "key" : "password",
                    keyID: host.keyID,
                    tags: ["imported", "bastion"],
                    proxyJumpHostID: previousHopID
                )
                modelContext.insert(autoJumpHost)
                allCreatedHosts.append(autoJumpHost)
                previousHopID = autoJumpHost.id
            }

            if let finalHopID = previousHopID,
               let candidate = (allCreatedHosts + existingHosts).first(where: { $0.id == finalHopID }),
               SSHOptionsBuilder.canSelectJumpHost(
                candidate,
                forHostID: host.id,
                allHosts: allCreatedHosts + existingHosts
               ) {
                host.proxyJumpHostID = finalHopID
            }
        }

        try modelContext.save()
        return allCreatedHosts
    }
}

/// Modal sheet for importing host entries from an OpenSSH `~/.ssh/config` file or pasted text.
struct SSHConfigImportView: View {
    private static let maxConfigFileBytes = 1024 * 1024

    private struct ParsedEntryRow: Identifiable, Equatable {
        var id: UUID { entry.id }
        let entry: SSHConfigEntry
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Host.label) private var existingHosts: [Host]
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    @State private var configText = ""
    @State private var defaultUsername = ""
    @State private var deviceKeys: [StoredKey] = []
    @State private var keyOverrides: [UUID: SSHConfigImportHelper.KeyOverride] = [:]
    @State private var parsedRows: [ParsedEntryRow] = []
    @State private var deselectedIDs: Set<UUID> = []
    @State private var showFileImporter = false
    @State private var fileImportTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @FocusState private var isConfigFocused: Bool

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var selectedEntries: [SSHConfigEntry] {
        parsedRows.filter { !deselectedIDs.contains($0.id) }.map(\.entry)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Default Username") {
                        TextField("Optional (e.g. ubuntu or root)", text: $defaultUsername)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                } footer: {
                    Text("Applied to Host blocks that omit a User directive.")
                }

                Section("SSH Config") {
                    ZStack(alignment: .topLeading) {
                        if configText.isEmpty {
                            Text("Host prod\n    HostName 203.0.113.10\n    User deploy\n    Port 22")
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $configText)
                            .font(.system(.footnote, design: .monospaced))
                            .frame(minHeight: 150)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($isConfigFocused)
                    }

                    HStack(spacing: 16) {
                        Button("Choose file…", systemImage: "folder") {
                            showFileImporter = true
                        }
                        .buttonStyle(.borderless)

                        Spacer()

                        Button("Paste", systemImage: "doc.on.clipboard") {
                            pasteFromClipboard()
                        }
                        .buttonStyle(.borderless)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    if parsedRows.isEmpty {
                        Text(configText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? "Paste ~/.ssh/config text or choose a file above."
                             : "No concrete Host entries found. Wildcard-only blocks are skipped.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(parsedRows) { row in
                            entryRow(for: row)
                        }
                    }
                } header: {
                    HStack {
                        Text(parsedRows.isEmpty ? "Detected Hosts" : "Detected Hosts (\(parsedRows.count))")
                        Spacer()
                        if !parsedRows.isEmpty {
                            Button(selectedEntries.count == parsedRows.count ? "Deselect All" : "Select All") {
                                AppHaptics.impact(.light)
                                if selectedEntries.count == parsedRows.count {
                                    deselectedIDs = Set(parsedRows.map(\.id))
                                } else {
                                    deselectedIDs.removeAll()
                                }
                            }
                            .font(.caption.weight(.medium))
                            .textCase(nil)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                reloadDeviceKeys()
            }
            .onChange(of: configText) { _, newValue in
                errorMessage = nil
                reparseConfig(newValue)
            }
            .onDisappear {
                fileImportTask?.cancel()
                fileImportTask = nil
            }
            .navigationTitle("Import SSH Config")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import (\(selectedEntries.count))") {
                        importSelected()
                    }
                    .disabled(selectedEntries.isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { isConfigFocused = false }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.plainText, .data, .item]
            ) { result in
                loadImportedFile(result)
            }
        }
    }

    private func reloadDeviceKeys() {
        let store = KeyStore()
        let listed = (try? store.list()) ?? []
        deviceKeys = listed.filter { ((try? store.privateKey(for: $0)) ?? nil) != nil }
    }

    private func entryRow(for row: ParsedEntryRow) -> some View {
        let entry = row.entry
        let isSelected = !deselectedIDs.contains(row.id)
        let effectiveUser = SSHConfigImportHelper.effectiveUsername(
            for: entry,
            defaultUsername: defaultUsername
        )
        let duplicate = alreadyExists(entry, effectiveUser: effectiveUser)
        let authResolution = SSHConfigImportHelper.resolveAuth(
            for: entry,
            deviceKeys: deviceKeys,
            override: keyOverrides[row.id]
        )
        let matchedKeyName = authResolution.keyID.flatMap { id in
            deviceKeys.first(where: { $0.id == id })?.name
        }

        return HStack(spacing: 10) {
            Button {
                AppHaptics.impact(.light)
                if isSelected {
                    deselectedIDs.insert(row.id)
                } else {
                    deselectedIDs.remove(row.id)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? theme.accentColor : Color.secondary.opacity(0.6))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        FlowLayout(spacing: 6) {
                            Text(entry.alias)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            if duplicate {
                                badgeCapsule("Already exists", tint: .secondary)
                            }

                            if effectiveUser.isEmpty {
                                badgeCapsule("Needs username", tint: palette.warning)
                            }

                            if let missingBasename = authResolution.unmatchedKeyBasename {
                                badgeCapsule("Key not on device (\(missingBasename))", tint: palette.warning)
                            } else if let matchedKeyName {
                                badgeCapsule("Key: \(matchedKeyName)", tint: palette.healthy)
                            }
                        }

                        Text(endpointDisplay(for: entry, effectiveUser: effectiveUser))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if entry.proxyJump != nil || entry.forwardAgent {
                            HStack(spacing: 6) {
                                if let jump = entry.proxyJump {
                                    Text("via \(jump)")
                                }
                                if entry.forwardAgent {
                                    Text("Agent (-A)")
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if (entry.identityFile != nil || keyOverrides[row.id] != nil), !deviceKeys.isEmpty {
                Menu {
                    ForEach(deviceKeys) { key in
                        Button {
                            AppHaptics.impact(.light)
                            keyOverrides[row.id] = .key(key.id)
                        } label: {
                            Label(
                                "Use \"\(key.name)\"",
                                systemImage: authResolution.keyID == key.id ? "checkmark" : "key.fill"
                            )
                        }
                    }
                    Divider()
                    Button {
                        AppHaptics.impact(.light)
                        keyOverrides[row.id] = .password
                    } label: {
                        Label(
                            "Use Password",
                            systemImage: authResolution.keyID == nil ? "checkmark" : "lock.fill"
                        )
                    }
                } label: {
                    Image(systemName: "key.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(authResolution.keyID != nil ? palette.healthy : palette.warning)
                        .frame(width: 30, height: 30)
                        .background(Color.secondary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Choose SSH key for \(entry.alias)")
            }
        }
        .padding(.vertical, 2)
    }

    private func badgeCapsule(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(theme.isDark ? 0.18 : 0.12), in: Capsule())
    }

    private func endpointDisplay(for entry: SSHConfigEntry, effectiveUser: String) -> String {
        let userPart = effectiveUser.isEmpty ? "" : "\(effectiveUser)@"
        let portPart = entry.port == 22 ? "" : ":\(String(entry.port))"
        return "\(userPart)\(entry.hostname)\(portPart)"
    }

    private func alreadyExists(_ entry: SSHConfigEntry, effectiveUser: String) -> Bool {
        existingHosts.contains { host in
            host.hostname.caseInsensitiveCompare(entry.hostname) == .orderedSame
                && host.port == entry.port
                && host.username == effectiveUser
        }
    }

    private func reparseConfig(_ text: String) {
        let rows = SSHConfigParser.parse(text).map { ParsedEntryRow(entry: $0) }
        parsedRows = rows
        keyOverrides = [:]
        deselectedIDs = Set(rows.filter {
            let user = SSHConfigImportHelper.effectiveUsername(for: $0.entry, defaultUsername: defaultUsername)
            return alreadyExists($0.entry, effectiveUser: user)
        }.map(\.id))
    }

    private func pasteFromClipboard() {
        guard let pasted = UIPasteboard.general.string, !pasted.isEmpty else {
            AppHaptics.notify(.warning)
            errorMessage = "Clipboard is empty."
            return
        }
        AppHaptics.impact(.light)
        if configText == pasted {
            deselectedIDs = Set(parsedRows.filter {
                let user = SSHConfigImportHelper.effectiveUsername(for: $0.entry, defaultUsername: defaultUsername)
                return alreadyExists($0.entry, effectiveUser: user)
            }.map(\.id))
        } else {
            configText = pasted
        }
        errorMessage = nil
    }

    private func loadImportedFile(_ result: Result<URL, any Error>) {
        fileImportTask?.cancel()
        switch result {
        case .success(let url):
            fileImportTask = Task { @MainActor in
                defer { fileImportTask = nil }
                do {
                    let decoded = try await SecurityScopedFileReader.readText(
                        from: url,
                        maxBytes: Self.maxConfigFileBytes,
                        allowASCIIFallback: true
                    )
                    guard !Task.isCancelled else { return }
                    if configText == decoded {
                        deselectedIDs = Set(parsedRows.filter {
                            let user = SSHConfigImportHelper.effectiveUsername(for: $0.entry, defaultUsername: defaultUsername)
                            return alreadyExists($0.entry, effectiveUser: user)
                        }.map(\.id))
                    } else {
                        configText = decoded
                    }
                    errorMessage = nil
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    errorMessage = "Could not read file: \(error.localizedDescription)"
                }
            }
        case .failure(let error):
            errorMessage = "Could not open file: \(error.localizedDescription)"
        }
    }

    private func importSelected() {
        reloadDeviceKeys()
        do {
            _ = try SSHConfigImportHelper.importEntries(
                selectedEntries,
                defaultUsername: defaultUsername,
                deviceKeys: deviceKeys,
                keyOverridesByEntryID: keyOverrides,
                existingHosts: existingHosts,
                in: modelContext
            )
            AppHaptics.notify(.success)
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = "Could not import hosts: \(error.localizedDescription)"
        }
    }
}
