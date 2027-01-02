import SwiftUI
import SwiftData
import Store
import TermUI

/// Shown when a key-auth host's key is not in this device's Keychain.
struct KeyMissingView: View {
    let host: Host
    var keyName: String? = nil
    let onRetry: () -> Void
    var onClose: (() -> Void)? = nil

    @Environment(\.modelContext) private var context
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @State private var availableKeys: [StoredKey] = []
    @State private var showImport = false
    @State private var showGenerate = false
    @State private var showEditor = false
    @State private var pendingRetry = false
    @State private var saveError: String?

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var descriptionText: String {
        if let keyName, !keyName.isEmpty {
            return "The key \"\(keyName)\" is not in this device's Keychain. It may not have synced, or it was deleted."
        }
        return "This host uses a key that is not in this device's Keychain. It may not have synced, or it was deleted."
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    Image(systemName: "key.slash")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)

                    Text("Key not on this device")
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)

                    Text(descriptionText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 10) {
                    if let singleKey = availableKeys.first, availableKeys.count == 1 {
                        Button {
                            AppHaptics.impact(.light)
                            selectExistingKeyAndRetry(singleKey)
                        } label: {
                            Label("Use \(singleKey.name)", systemImage: "key.fill")
                                .fontWeight(.semibold)
                                .foregroundStyle(palette.proBrandAmberButtonInk)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.proBrandAmber)
                        .controlSize(.large)
                    } else if availableKeys.count > 1 {
                        Menu {
                            ForEach(availableKeys) { existingKey in
                                Button {
                                    AppHaptics.impact(.light)
                                    selectExistingKeyAndRetry(existingKey)
                                } label: {
                                    Label("Use \(existingKey.name)", systemImage: "key.fill")
                                }
                            }
                        } label: {
                            Label("Use Existing Key…", systemImage: "key.fill")
                                .fontWeight(.semibold)
                                .foregroundStyle(palette.proBrandAmberButtonInk)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.proBrandAmber)
                        .controlSize(.large)
                    }

                    Button {
                        AppHaptics.impact(.light)
                        switchToPasswordAndRetry()
                    } label: {
                        Label("Connect with Password", systemImage: "lock.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    if availableKeys.isEmpty {
                        Button {
                            AppHaptics.impact(.light)
                            showImport = true
                        } label: {
                            Label("Import a Key", systemImage: "square.and.arrow.down")
                                .fontWeight(.semibold)
                                .foregroundStyle(palette.proBrandAmberButtonInk)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.proBrandAmber)
                        .controlSize(.large)
                    } else {
                        Button {
                            AppHaptics.impact(.light)
                            showImport = true
                        } label: {
                            Label("Import a Key", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

                    Button {
                        AppHaptics.impact(.light)
                        showGenerate = true
                    } label: {
                        Label("Generate a Key", systemImage: "plus.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button {
                        AppHaptics.impact(.light)
                        showEditor = true
                    } label: {
                        Label("Edit Host", systemImage: "pencil")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    if let onClose {
                        Button(role: .destructive) {
                            AppHaptics.impact(.light)
                            onClose()
                        } label: {
                            Text("Close Tab")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }
            }
            .frame(maxWidth: 380)
            .padding(24)
            .background(
                theme.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.03),
                in: RoundedRectangle(cornerRadius: 16)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(theme.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08), lineWidth: 1)
            )
            .frame(maxWidth: .infinity)
            .padding(24)
        }
        .onAppear {
            reloadAvailableKeys()
        }
        .sheet(isPresented: $showImport, onDismiss: {
            reloadAvailableKeys()
            retryIfCreated()
        }) {
            KeyImportView(onCreatedKey: { newKey in
                assignKey(newKey)
            })
        }
        .sheet(isPresented: $showGenerate, onDismiss: {
            reloadAvailableKeys()
            retryIfCreated()
        }) {
            KeyGenerateView(onCreatedKey: { newKey in
                assignKey(newKey)
            })
        }
        .sheet(isPresented: $showEditor, onDismiss: retryIfCreated) {
            NavigationStack {
                HostEditorView(host: host, onSaved: {
                    pendingRetry = true
                })
            }
        }
        .alert(
            "Error",
            isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private func reloadAvailableKeys() {
        let store = KeyStore()
        let listed = (try? store.list()) ?? []
        availableKeys = listed.filter { ((try? store.privateKey(for: $0)) ?? nil) != nil }
    }

    @discardableResult
    static func applyExistingKey(_ key: StoredKey, to host: Host, in context: ModelContext?) throws -> Bool {
        let previousKeyID = host.keyID
        let previousAuthMethod = host.authMethod
        let previousUpdatedAt = host.updatedAt
        host.keyID = key.id
        host.authMethod = "key"
        host.touch()
        if let context, host.modelContext != nil {
            do {
                try context.save()
            } catch {
                context.rollback()
                host.keyID = previousKeyID
                host.authMethod = previousAuthMethod
                host.updatedAt = previousUpdatedAt
                throw error
            }
        }
        return true
    }

    @discardableResult
    static func applyPasswordFallback(to host: Host, in context: ModelContext?) throws -> Bool {
        let previousKeyID = host.keyID
        let previousAuthMethod = host.authMethod
        let previousUpdatedAt = host.updatedAt
        host.keyID = nil
        host.authMethod = "password"
        host.touch()
        if let context, host.modelContext != nil {
            do {
                try context.save()
            } catch {
                context.rollback()
                host.keyID = previousKeyID
                host.authMethod = previousAuthMethod
                host.updatedAt = previousUpdatedAt
                throw error
            }
        }
        return true
    }

    private func selectExistingKeyAndRetry(_ key: StoredKey) {
        do {
            try Self.applyExistingKey(key, to: host, in: context)
            onRetry()
        } catch {
            saveError = "Could not assign key to host: \(error.localizedDescription)"
        }
    }

    private func switchToPasswordAndRetry() {
        do {
            try Self.applyPasswordFallback(to: host, in: context)
            onRetry()
        } catch {
            saveError = "Could not switch host to password authentication: \(error.localizedDescription)"
        }
    }

    private func assignKey(_ newKey: StoredKey) {
        do {
            try Self.applyExistingKey(newKey, to: host, in: context)
            pendingRetry = true
        } catch {
            saveError = "Could not assign key to host: \(error.localizedDescription)"
        }
    }

    private func retryIfCreated() {
        guard pendingRetry else { return }
        pendingRetry = false
        onRetry()
    }
}
