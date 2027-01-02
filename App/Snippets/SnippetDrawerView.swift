import SwiftUI
import Store
import TermUI
import UIKit

/// Stores per-snippet `"Confirm before running"` preferences, defaulting to `true` for multi-line snippets.
enum SnippetConfirmationPreferences {
    static let overridesKey = "termapp.snippets.confirmOverrides.v1"

    static func isMultiLine(_ command: String) -> Bool {
        command.split(whereSeparator: \.isNewline).count > 1
    }

    static func defaultConfirmBeforeRunning(for command: String) -> Bool {
        isMultiLine(command)
    }

    static func shouldConfirm(for snippet: CommandSnippet, defaults: UserDefaults = .standard) -> Bool {
        let overrides = loadOverrides(defaults: defaults)
        if let explicit = overrides[snippet.id.uuidString] {
            return explicit
        }
        return defaultConfirmBeforeRunning(for: snippet.command)
    }

    static func hasExplicitOverride(for snippetID: UUID, defaults: UserDefaults = .standard) -> Bool {
        loadOverrides(defaults: defaults)[snippetID.uuidString] != nil
    }

    static func setConfirm(_ confirm: Bool, for snippetID: UUID, defaults: UserDefaults = .standard) {
        var overrides = loadOverrides(defaults: defaults)
        overrides[snippetID.uuidString] = confirm
        saveOverrides(overrides, defaults: defaults)
    }

    static func removeOverride(for snippetID: UUID, defaults: UserDefaults = .standard) {
        var overrides = loadOverrides(defaults: defaults)
        guard overrides.removeValue(forKey: snippetID.uuidString) != nil else { return }
        saveOverrides(overrides, defaults: defaults)
    }

    private static func loadOverrides(defaults: UserDefaults) -> [String: Bool] {
        guard let data = defaults.data(forKey: overridesKey),
              let decoded = try? JSONDecoder().decode([String: Bool].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func saveOverrides(_ overrides: [String: Bool], defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(overrides) else { return }
        defaults.set(data, forKey: overridesKey)
    }
}

/// Drawer / management list for reusable terminal `CommandSnippet`s.
struct SnippetDrawerView: View {
    let onRun: ((CommandSnippet) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @State private var snippets: [CommandSnippet] = SnippetStore.load()
    @State private var adding = false
    @State private var editing: CommandSnippet?
    @State private var confirmingSnippet: CommandSnippet?
    @State private var refreshCounter = 0

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var listRowFill: Color {
        palette.isDark ? palette.cardFill : Color(uiColor: .secondarySystemGroupedBackground)
    }

    init(onRun: ((CommandSnippet) -> Void)? = nil) {
        self.onRun = onRun
    }

    var body: some View {
        if onRun != nil {
            NavigationStack {
                snippetList
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { dismiss() }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        } else {
            snippetList
        }
    }

    private var snippetList: some View {
        let _ = refreshCounter
        return List {
            if !snippets.isEmpty {
                Section {
                    ForEach(snippets) { snippet in
                        snippetRow(for: snippet)
                            .contextMenu {
                                if let onRun {
                                    Button("Run", systemImage: "bolt.fill") {
                                        runSnippet(snippet, handler: onRun)
                                    }
                                }
                                Button("Edit", systemImage: "pencil") {
                                    editing = snippet
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    deleteSnippet(snippet)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    deleteSnippet(snippet)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    editing = snippet
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                    }
                }
                .listRowBackground(listRowFill)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.surfaceCanvas)
        .overlay {
            if snippets.isEmpty {
                ContentUnavailableView {
                    Label("No Snippets", systemImage: "bolt.slash")
                } description: {
                    Text("Tap + to save a command snippet.")
                } actions: {
                    Button {
                        adding = true
                    } label: {
                        Text("New Snippet")
                            .fontWeight(.semibold)
                            .foregroundStyle(palette.proBrandAmberButtonInk)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.proBrandAmber)
                }
            }
        }
        .navigationTitle("Command Snippets")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    AppHaptics.impact(.light)
                    adding = true
                } label: {
                    Label("Add Snippet", systemImage: "plus")
                }
            }
        }
        .onAppear {
            snippets = SnippetStore.load()
        }
        .sheet(isPresented: $adding) {
            SnippetEditorView(snippet: nil) { saved in
                snippets.append(saved)
                SnippetStore.save(snippets)
                refreshCounter += 1
            }
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(palette.accent)
        }
        .sheet(item: $editing) { existing in
            SnippetEditorView(snippet: existing) { saved in
                if let index = snippets.firstIndex(where: { $0.id == saved.id }) {
                    snippets[index] = saved
                    SnippetStore.save(snippets)
                    refreshCounter += 1
                }
            }
            .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
            .tint(palette.accent)
        }
        .alert(
            "Run Snippet?",
            isPresented: Binding(
                get: { confirmingSnippet != nil },
                set: { if !$0 { confirmingSnippet = nil } }
            ),
            presenting: confirmingSnippet
        ) { snippet in
            Button("Run") {
                confirmingSnippet = nil
                if let onRun {
                    executeSnippetImmediately(snippet, handler: onRun)
                }
            }
            Button("Cancel", role: .cancel) {
                confirmingSnippet = nil
            }
        } message: { snippet in
            Text("Run \"\(snippet.name)\" in the active terminal?\n\n\(snippet.command)")
        }
    }

    private func snippetRow(for snippet: CommandSnippet) -> some View {
        let requiresConfirm = SnippetConfirmationPreferences.shouldConfirm(for: snippet)

        return Button {
            if let onRun {
                runSnippet(snippet, handler: onRun)
            } else {
                AppHaptics.impact(.light)
                editing = snippet
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(snippet.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if snippet.appendNewline {
                            Text("↵")
                                .font(.caption2.monospaced().weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .foregroundStyle(theme.accentColor)
                                .background(
                                    theme.accentColor.opacity(theme.isDark ? 0.20 : 0.14),
                                    in: Capsule()
                                )
                                .accessibilityLabel("Sends Return")
                        }

                        if requiresConfirm {
                            Text("Confirm")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .foregroundStyle(palette.warning)
                                .background(palette.pillFill(for: palette.warning), in: Capsule())
                                .accessibilityLabel("Confirms before running")
                        }
                    }

                    Text(snippet.command)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                if onRun != nil {
                    Image(systemName: "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(theme.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func runSnippet(_ snippet: CommandSnippet, handler: (CommandSnippet) -> Void) {
        if SnippetConfirmationPreferences.shouldConfirm(for: snippet) {
            AppHaptics.impact(.light)
            confirmingSnippet = snippet
        } else {
            executeSnippetImmediately(snippet, handler: handler)
        }
    }

    private func executeSnippetImmediately(_ snippet: CommandSnippet, handler: (CommandSnippet) -> Void) {
        AppHaptics.impact(.light)
        handler(snippet)
        dismiss()
    }

    private func deleteSnippet(_ snippet: CommandSnippet) {
        snippets.removeAll { $0.id == snippet.id }
        SnippetStore.save(snippets)
        SnippetConfirmationPreferences.removeOverride(for: snippet.id)
        AppHaptics.notify(.warning)
    }
}

private struct SnippetEditorView: View {
    let snippet: CommandSnippet?
    let onSave: (CommandSnippet) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @State private var name: String
    @State private var command: String
    @State private var appendNewline: Bool
    @State private var confirmBeforeRunning: Bool
    @State private var userCustomizedConfirm: Bool

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var listRowFill: Color {
        palette.isDark ? palette.cardFill : Color(uiColor: .secondarySystemGroupedBackground)
    }

    init(snippet: CommandSnippet?, onSave: @escaping (CommandSnippet) -> Void) {
        self.snippet = snippet
        self.onSave = onSave
        _name = State(initialValue: snippet?.name ?? "")
        _command = State(initialValue: snippet?.command ?? "")
        _appendNewline = State(initialValue: snippet?.appendNewline ?? true)
        if let snippet {
            _confirmBeforeRunning = State(
                initialValue: SnippetConfirmationPreferences.shouldConfirm(for: snippet)
            )
            _userCustomizedConfirm = State(
                initialValue: SnippetConfirmationPreferences.hasExplicitOverride(for: snippet.id)
            )
        } else {
            _confirmBeforeRunning = State(initialValue: false)
            _userCustomizedConfirm = State(initialValue: false)
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValid: Bool {
        !trimmedName.isEmpty && !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Name", text: $name)
                }
                .listRowBackground(listRowFill)

                Section {
                    TextField("Command", text: $command, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(1...5)

                    Toggle("Send Return (↵)", isOn: $appendNewline)

                    Toggle(
                        "Confirm before running",
                        isOn: Binding(
                            get: { confirmBeforeRunning },
                            set: { newValue in
                                userCustomizedConfirm = true
                                confirmBeforeRunning = newValue
                            }
                        )
                    )
                } header: {
                    Text("Command")
                } footer: {
                    Text("Multi-line snippets enable confirmation by default to prevent accidental execution.")
                }
                .listRowBackground(listRowFill)
            }
            .onChange(of: command) { _, newCommand in
                if !userCustomizedConfirm {
                    confirmBeforeRunning = SnippetConfirmationPreferences.defaultConfirmBeforeRunning(for: newCommand)
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.surfaceCanvas)
            .navigationTitle(snippet == nil ? "New Snippet" : "Edit Snippet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let saved = CommandSnippet(
                            id: snippet?.id ?? UUID(),
                            name: trimmedName,
                            command: command,
                            appendNewline: appendNewline
                        )
                        SnippetConfirmationPreferences.setConfirm(confirmBeforeRunning, for: saved.id)
                        AppHaptics.notify(.success)
                        onSave(saved)
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
        }
    }
}
