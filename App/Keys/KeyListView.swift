import SwiftUI
import SwiftData
import UIKit
import Store
import TermUI

/// Position of a row within a grouped Calm Smoked Carbon section container.
private enum KeyGroupedRowPosition: Sendable, Equatable {
    case single
    case first
    case middle
    case last

    static func forIndex(_ index: Int, count: Int) -> KeyGroupedRowPosition {
        if count <= 1 { return .single }
        if index == 0 { return .first }
        if index == count - 1 { return .last }
        return .middle
    }
}

/// Draws only the exterior edges of a grouped 16pt-radius section container per row so
/// adjacent rows share a single unbroken 1px border without doubled horizontal seams.
private struct KeyGroupedBorderShape: Shape {
    let position: KeyGroupedRowPosition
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
private struct KeyGroupedRowBackground: View {
    let position: KeyGroupedRowPosition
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

            KeyGroupedBorderShape(position: position, cornerRadius: cornerRadius)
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

struct KeyListView: View {
    @Environment(ProStore.self) private var proStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @Query(sort: \Host.label) private var hosts: [Host]
    @State private var keys: [StoredKey] = []
    @State private var keysWithSavedPassphrase: Set<UUID> = []
    @State private var copiedKeyID: UUID?
    @State private var copyResetTask: Task<Void, Never>?
    @State private var error: String?
    @State private var showGenerate = false
    @State private var showImport = false
    @State private var installingKey: StoredKey?
    @State private var confirmOff: StoredKey?
    @State private var confirmDelete: StoredKey?
    @State private var confirmClearPassphrase: StoredKey?
    @State private var pushingKeyID: UUID?
    @State private var pushSuccessMessage: String?
    @State private var showingPaywall = false
    private let store = KeyStore()
    private var authState: CloudAuthState { CloudAuthState.shared }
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

    nonisolated static func keyTypeDisplayName(for type: KeyType) -> String {
        switch type {
        case .secureEnclaveP256:
            "Secure Enclave P-256"
        case .ed25519, .ecdsa, .rsa:
            type.rawValue
        }
    }

    nonisolated static func rowSubtitle(for key: StoredKey) -> String {
        let typeLabel = keyTypeDisplayName(for: key.type)
        if key.type == .secureEnclaveP256 {
            return "\(typeLabel) · Device only"
        }
        if key.syncsViaICloud {
            return "\(typeLabel) · iCloud Keychain"
        }
        return typeLabel
    }

    static func deleteWarningMessage(for key: StoredKey, hosts: [Host]) -> String {
        var parts: [String] = []
        if key.type == .secureEnclaveP256 {
            parts.append("This Secure Enclave key cannot be recovered once deleted.")
        } else {
            parts.append("This removes \"\(key.name)\" from Keychain.")
        }

        let jumpBastionIDs = Set(hosts.compactMap(\.proxyJumpHostID))
        let affectedHosts = hosts.filter { $0.keyID == key.id }
        guard !affectedHosts.isEmpty else {
            return parts.joined(separator: " ")
        }

        // Prioritize ProxyJump bastions in the visible top-5 preview so critical hops are never hidden.
        let orderedAffected = affectedHosts.enumerated().sorted { lhs, rhs in
            let lhsIsBastion = jumpBastionIDs.contains(lhs.element.id)
            let rhsIsBastion = jumpBastionIDs.contains(rhs.element.id)
            if lhsIsBastion != rhsIsBastion {
                return lhsIsBastion
            }
            return lhs.offset < rhs.offset
        }.map(\.element)

        let formattedNames = orderedAffected.map { host -> String in
            let trimmed = host.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let baseName = trimmed.isEmpty ? host.hostname : trimmed
            return jumpBastionIDs.contains(host.id) ? "\(baseName) (ProxyJump bastion)" : baseName
        }

        let visibleLimit = 5
        let previewNames = Array(formattedNames.prefix(visibleLimit))
        let remainingCount = formattedNames.count - previewNames.count
        var listSummary = previewNames.joined(separator: ", ")
        if remainingCount > 0 {
            listSummary += ", +\(remainingCount) more"
        }

        let noun = affectedHosts.count == 1 ? "saved host" : "saved hosts"
        parts.append("Used by \(affectedHosts.count) \(noun): \(listSummary).")
        return parts.joined(separator: " ")
    }

    var body: some View {
        keysList
            .sheet(isPresented: $showGenerate, onDismiss: reload) {
                KeyGenerateView()
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(palette.accent)
            }
            .sheet(isPresented: $showImport, onDismiss: reload) {
                KeyImportView()
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(palette.accent)
            }
            .sheet(item: $installingKey) { key in
                SSHKeyInstallerSheet(key: key)
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(theme.accentColor)
            }
            .sheet(isPresented: $showingPaywall) {
                ProPaywallView()
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(theme.accentColor)
            }
            .alert("Error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") {}
            } message: {
                Text(error ?? "")
            }
            .alert(
                "Pushed to DigitalOcean",
                isPresented: Binding(get: { pushSuccessMessage != nil }, set: { if !$0 { pushSuccessMessage = nil } })
            ) {
                Button("OK") {}
            } message: {
                Text(pushSuccessMessage ?? "")
            }
            .alert(
                "Turn off iCloud sync?",
                isPresented: Binding(get: { confirmOff != nil }, set: { if !$0 { confirmOff = nil } }),
                presenting: confirmOff
            ) { key in
                Button("Turn Off Sync", role: .destructive) { setSync(false, key) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This removes the key from your other devices. It stays on this one.")
            }
            .alert(
                confirmDeleteTitle,
                isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                presenting: confirmDelete
            ) { key in
                Button("Delete Key", role: .destructive) { deleteKey(key) }
                Button("Cancel", role: .cancel) {}
            } message: { key in
                Text(Self.deleteWarningMessage(for: key, hosts: hosts))
            }
            .alert(
                "Clear saved passphrase?",
                isPresented: Binding(get: { confirmClearPassphrase != nil }, set: { if !$0 { confirmClearPassphrase = nil } }),
                presenting: confirmClearPassphrase
            ) { key in
                Button("Clear Passphrase", role: .destructive) { clearPassphrase(for: key) }
                Button("Cancel", role: .cancel) {}
            } message: { key in
                Text("You will be asked for the passphrase the next time you connect using \"\(key.name)\".")
            }
            .onAppear {
                authState.refresh()
                reload()
            }
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
            }
    }

    private var keysList: some View {
        List {
            if !keys.isEmpty {
                Section {
                    ForEach(Array(keys.enumerated()), id: \.element.id) { index, key in
                        keyListRow(
                            for: key,
                            position: KeyGroupedRowPosition.forIndex(index, count: keys.count)
                        )
                    }
                }
                .listSectionSeparator(.hidden)
            }
        }
        .listStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(palette.surfaceCanvas)
        .overlay {
            if keys.isEmpty {
                ContentUnavailableView {
                    Label("No SSH keys", systemImage: "key.fill")
                } description: {
                    Text("Generate a Secure Enclave or Ed25519 key on this device, or import an existing OpenSSH private key.")
                } actions: {
                    Button {
                        showGenerate = true
                    } label: {
                        Text("Generate Key")
                            .fontWeight(.semibold)
                            .foregroundStyle(palette.proBrandAmberButtonInk)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.proBrandAmber)
                    Button("Import Key") { showImport = true }
                        .buttonStyle(.bordered)
                }
            }
        }
        .navigationTitle("Keys")
        .toolbar {
            keysToolbarContent
        }
    }

    @ToolbarContentBuilder
    private var keysToolbarContent: some ToolbarContent {
        if #available(iOS 26.0, macCatalyst 26.0, *) {
            ToolbarItem(placement: .topBarTrailing) {
                addKeyMenuButton
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                addKeyMenuButton
            }
        }
    }

    private var addKeyMenuButton: some View {
        let fillColor: Color = palette.isDark
            ? Color(red: 0x13 / 255.0, green: 0x16 / 255.0, blue: 0x1B / 255.0)
            : Color(uiColor: .secondarySystemGroupedBackground)
        let borderColor: Color = palette.isDark
            ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
            : palette.borderSubtle

        return Menu {
            Button("Generate Key", systemImage: "plus.circle") { showGenerate = true }
            Button("Import Key", systemImage: "square.and.arrow.down") { showImport = true }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(titleColor)
                .frame(width: 34, height: 34)
                .background(fillColor, in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(borderColor, lineWidth: 1)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add")
    }

    private func keyListRow(
        for key: StoredKey,
        position: KeyGroupedRowPosition
    ) -> some View {
        keyRow(for: key)
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.vertical, 9)
            .frame(minHeight: 58)
            .background(
                KeyGroupedRowBackground(
                    position: position,
                    theme: theme,
                    dividerLeadingInset: 58
                )
            )
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .contextMenu {
                keyOverflowMenuItems(for: key)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    confirmDelete = key
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                if keysWithSavedPassphrase.contains(key.id) {
                    Button {
                        confirmClearPassphrase = key
                    } label: {
                        Label("Clear Passphrase", systemImage: "key.slash")
                    }
                    .tint(.orange)
                }
            }
    }

    private var confirmDeleteTitle: String {
        guard let key = confirmDelete else { return "Delete key?" }
        return "Delete \"\(key.name)\"?"
    }

    private func iCloudSyncBinding(for key: StoredKey) -> Binding<Bool> {
        Binding(
            get: { key.syncsViaICloud },
            set: { on in
                if on {
                    setSync(true, key)
                } else {
                    confirmOff = key
                }
            }
        )
    }

    private func keyRow(for key: StoredKey) -> some View {
        let isCopied = copiedKeyID == key.id
        let isSecureEnclave = key.type == .secureEnclaveP256

        return HStack(spacing: 10) {
            ProSquircleIcon(
                symbolName: isSecureEnclave ? "cpu" : "key.fill",
                tint: isSecureEnclave ? palette.healthy : palette.proBrandAmber,
                size: .row,
                theme: theme
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(key.name)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(titleColor)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                    if key.isEncrypted {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(subtitleColor)
                            .accessibilityLabel("Passphrase-protected")
                    }
                }

                Text(Self.rowSubtitle(for: key))
                    .font(.caption)
                    .foregroundStyle(subtitleColor)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            HStack(spacing: 0) {
                if pushingKeyID == key.id {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.trailing, 4)
                }

                if !key.publicKey.isEmpty {
                    Button {
                        copyPublicKey(for: key)
                    } label: {
                        Image(systemName: isCopied ? "checkmark.circle.fill" : "doc.on.doc")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(isCopied ? palette.healthy : subtitleColor)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 32, height: 34)
                            .frame(minWidth: 32, minHeight: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(
                        isCopied ? "Copied public key for \(key.name)" : "Copy public key for \(key.name)"
                    )
                }

                Menu {
                    keyOverflowMenuItems(for: key)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ellipsisColor)
                        .frame(width: 28, height: 34)
                        .frame(minWidth: 30, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Actions for \(key.name)")
            }
        }
    }

    @ViewBuilder
    private func keyOverflowMenuItems(for key: StoredKey) -> some View {
        if !key.publicKey.isEmpty {
            Button("Install on Host…", systemImage: "server.rack") {
                installingKey = key
            }
            Button("Copy Public Key", systemImage: "doc.on.doc") {
                copyPublicKey(for: key)
            }
            ShareLink(item: key.publicKey) {
                Label("Share Public Key", systemImage: "square.and.arrow.up")
            }
        }

        if key.type != .secureEnclaveP256 {
            Toggle("Sync via iCloud Keychain", systemImage: "icloud", isOn: iCloudSyncBinding(for: key))
        }

        if !key.publicKey.isEmpty && authState.hasDigitalOceanToken {
            Button("Push to DigitalOcean", systemImage: "icloud.and.arrow.up") {
                pushKeyToDigitalOcean(key)
            }
            .disabled(pushingKeyID != nil)
        }

        if keysWithSavedPassphrase.contains(key.id) {
            Button("Clear Saved Passphrase", systemImage: "key.slash", role: .destructive) {
                confirmClearPassphrase = key
            }
        }

        Divider()

        Button("Delete Key", systemImage: "trash", role: .destructive) {
            confirmDelete = key
        }
    }

    private func copyPublicKey(for key: StoredKey) {
        UIPasteboard.general.string = key.publicKey
        AppHaptics.notify(.success)
        withAnimation(.easeInOut(duration: 0.2)) {
            copiedKeyID = key.id
        }
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                if copiedKeyID == key.id {
                    copiedKeyID = nil
                }
            }
        }
    }

    private func deleteKey(_ key: StoredKey) {
        do {
            try store.delete(key)
            AppHaptics.notify(.warning)
            reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func reload() {
        do {
            keys = try store.list()
            keysWithSavedPassphrase = try store.keysWithSavedPassphrase()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func clearPassphrase(for key: StoredKey) {
        do {
            try KeychainStore().delete(service: KeyStore.passphraseService, account: key.id.uuidString)
            AppHaptics.notify(.warning)
            reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func setSync(_ on: Bool, _ key: StoredKey) {
        do {
            try store.setSynchronizable(on, for: key)
        } catch {
            self.error = error.localizedDescription
        }
        reload()
    }

    private func pushKeyToDigitalOcean(_ key: StoredKey) {
        guard proStore.isProUnlocked else {
            AppHaptics.impact(.light)
            showingPaywall = true
            return
        }
        guard !key.publicKey.isEmpty else { return }
        guard let token = DigitalOceanTokenStore.read() else {
            authState.refresh()
            self.error = DOError.missingToken.localizedDescription
            return
        }

        AppHaptics.impact(.light)
        pushingKeyID = key.id
        Task {
            defer { pushingKeyID = nil }
            do {
                let pushed = try await DigitalOceanClient(token: token).createSSHKey(
                    name: key.name,
                    publicKey: key.publicKey
                )
                AppHaptics.notify(.success)
                pushSuccessMessage = "\"\(pushed.name)\" is now registered on your DigitalOcean account."
            } catch {
                AppHaptics.notify(.error)
                self.error = error.localizedDescription
            }
        }
    }
}
