import Foundation
import Observation
import SwiftUI
import TermUI

/// Reusable prompt macro surfaced in the `/` composer picker and `⌘K` Command Palette.
struct AgentPromptMacro: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    var title: String
    var prompt: String
    let isBuiltIn: Bool

    init(
        id: UUID = UUID(),
        title: String,
        prompt: String,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.isBuiltIn = isBuiltIn
    }

    /// Built-in default prompt macros always available in AmberTTY.
    static let builtInDefaults: [AgentPromptMacro] = [
        AgentPromptMacro(
            id: UUID(uuidString: "A1B2C3D4-0001-4000-8000-000000000001")!,
            title: "Run tests & fix failures",
            prompt: "Run the test suite, diagnose any failures, and fix them cleanly.",
            isBuiltIn: true
        ),
        AgentPromptMacro(
            id: UUID(uuidString: "A1B2C3D4-0002-4000-8000-000000000002")!,
            title: "Review my diff",
            prompt: "Review the current git diff for bugs, edge cases, and code quality issues.",
            isBuiltIn: true
        ),
        AgentPromptMacro(
            id: UUID(uuidString: "A1B2C3D4-0003-4000-8000-000000000003")!,
            title: "Summarize what's left",
            prompt: "Summarize what is completed so far and what remains to be done.",
            isBuiltIn: true
        ),
        AgentPromptMacro(
            id: UUID(uuidString: "A1B2C3D4-0004-4000-8000-000000000004")!,
            title: "Check build & lint",
            prompt: "Run a clean build and check for any compiler warnings or lint issues.",
            isBuiltIn: true
        ),
    ]
}

/// Manages built-in and user-created prompt macros with UserDefaults persistence and iCloud KVS sync.
@Observable
@MainActor
final class AgentPromptMacroStore {
    static let shared = AgentPromptMacroStore()
    nonisolated static let storageKey = "agents.promptMacros.custom.v1"

    private(set) var customMacros: [AgentPromptMacro] = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let ubiquitousStore: NSUbiquitousKeyValueStore?
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private nonisolated(unsafe) var externalChangeObserver: NSObjectProtocol?

    var allMacros: [AgentPromptMacro] {
        customMacros + AgentPromptMacro.builtInDefaults
    }

    init(
        defaults: UserDefaults = .standard,
        ubiquitousStore: NSUbiquitousKeyValueStore? = nil,
        enableCloudSync: Bool = true,
        notificationCenter: NotificationCenter = .default
    ) {
        self.defaults = defaults
        self.notificationCenter = notificationCenter
        if let ubiquitousStore {
            self.ubiquitousStore = ubiquitousStore
        } else if enableCloudSync {
            self.ubiquitousStore = NSUbiquitousKeyValueStore.default
        } else {
            self.ubiquitousStore = nil
        }

        loadMacros()
        observeCloudChangesIfEnabled()
    }

    deinit {
        if let observer = externalChangeObserver {
            notificationCenter.removeObserver(observer)
        }
    }

    // MARK: - CRUD

    @discardableResult
    func addMacro(title: String, prompt: String) -> AgentPromptMacro? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedPrompt.isEmpty else { return nil }

        let macro = AgentPromptMacro(
            title: trimmedTitle,
            prompt: trimmedPrompt,
            isBuiltIn: false
        )
        customMacros.insert(macro, at: 0)
        persistCustomMacros()
        return macro
    }

    func updateMacro(id: UUID, title: String, prompt: String) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedPrompt.isEmpty else { return }
        guard let index = customMacros.firstIndex(where: { $0.id == id && !$0.isBuiltIn }) else { return }

        customMacros[index].title = trimmedTitle
        customMacros[index].prompt = trimmedPrompt
        persistCustomMacros()
    }

    func deleteMacro(id: UUID) {
        let beforeCount = customMacros.count
        customMacros.removeAll { $0.id == id && !$0.isBuiltIn }
        if customMacros.count != beforeCount {
            persistCustomMacros()
        }
    }

    func deleteCustomMacros(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where customMacros.indices.contains(index) {
            customMacros.remove(at: index)
        }
        persistCustomMacros()
    }

    // MARK: - Pure Filtering

    func matching(query: String) -> [AgentPromptMacro] {
        Self.matching(macros: allMacros, query: query)
    }

    nonisolated static func matching(macros: [AgentPromptMacro], query: String) -> [AgentPromptMacro] {
        var normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("/") {
            normalized.removeFirst()
            normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !normalized.isEmpty else { return macros }
        let lowered = normalized.lowercased()
        return macros.filter { macro in
            macro.title.lowercased().contains(lowered)
                || macro.prompt.lowercased().contains(lowered)
        }
    }

    // MARK: - Persistence & iCloud KVS Sync

    private func loadMacros() {
        let localMacros = decodeMacros(from: defaults.data(forKey: Self.storageKey))
        if let ubiquitousStore {
            ubiquitousStore.synchronize()
            if let cloudData = ubiquitousStore.data(forKey: Self.storageKey),
               let cloudMacros = decodeMacros(from: cloudData) {
                customMacros = cloudMacros
                defaults.set(cloudData, forKey: Self.storageKey)
                return
            }
        }
        customMacros = localMacros ?? []
    }

    private func persistCustomMacros() {
        guard let data = try? JSONEncoder().encode(customMacros) else { return }
        defaults.set(data, forKey: Self.storageKey)
        if let ubiquitousStore {
            ubiquitousStore.set(data, forKey: Self.storageKey)
            ubiquitousStore.synchronize()
        }
    }

    private func decodeMacros(from data: Data?) -> [AgentPromptMacro]? {
        guard let data else { return nil }
        guard let decoded = try? JSONDecoder().decode([AgentPromptMacro].self, from: data) else {
            return nil
        }
        return decoded.filter { !$0.isBuiltIn }
    }

    private func observeCloudChangesIfEnabled() {
        guard let ubiquitousStore else { return }
        externalChangeObserver = notificationCenter.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: ubiquitousStore,
            queue: .main
        ) { [weak self] notification in
            let changedKeys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            if let changedKeys, !changedKeys.contains(AgentPromptMacroStore.storageKey) {
                return
            }
            Task { @MainActor [weak self] in
                self?.reloadFromCloudStore()
            }
        }
    }

    private func reloadFromCloudStore() {
        guard let ubiquitousStore,
              let cloudData = ubiquitousStore.data(forKey: Self.storageKey),
              let cloudMacros = decodeMacros(from: cloudData) else {
            return
        }
        customMacros = cloudMacros
        defaults.set(cloudData, forKey: Self.storageKey)
    }
}

// MARK: - Prompt Macro Management Sheet

/// Sheet for creating, editing, and deleting iCloud-synced reusable prompt macros.
struct AgentPromptMacroManagerSheet: View {
    let theme: TerminalTheme
    var onSelectMacro: ((AgentPromptMacro) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var store = AgentPromptMacroStore.shared
    @State private var newTitle = ""
    @State private var newPrompt = ""
    @State private var editingMacro: AgentPromptMacro? = nil

    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var p3: P3PhosphorPalette { P3PhosphorPalette(isDark: palette.isDark) }

    private var canSaveDraft: Bool {
        !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !newPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Macro title (e.g. Fix flaky tests)", text: $newTitle)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(p3.recessedWell, in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                    .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                            )

                        TextField("Prompt text sent to agent…", text: $newPrompt, axis: .vertical)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(3...6)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(p3.recessedWell, in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                    .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                            )

                        HStack {
                            if editingMacro != nil {
                                Button("Cancel Edit") {
                                    editingMacro = nil
                                    newTitle = ""
                                    newPrompt = ""
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(p3.mutedSlate)
                            }

                            Spacer()

                            Button {
                                saveMacro()
                            } label: {
                                Label(
                                    editingMacro == nil ? "Add Macro" : "Save Changes",
                                    systemImage: editingMacro == nil ? "plus.circle.fill" : "checkmark.circle.fill"
                                )
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    canSaveDraft ? p3.schematicBlue : p3.mutedSlate.opacity(0.25),
                                    in: Capsule()
                                )
                                .foregroundStyle(canSaveDraft ? Color.black : p3.mutedSlate)
                            }
                            .buttonStyle(.plain)
                            .disabled(!canSaveDraft)
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(p3.machinedGraphite)
                } header: {
                    Text(editingMacro == nil ? "New Prompt Macro" : "Edit Prompt Macro")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(p3.schematicBlue)
                } footer: {
                    Text("Custom macros sync automatically across your Mac, iPad, and iPhone via iCloud.")
                        .font(.caption2)
                        .foregroundStyle(p3.mutedSlate)
                }

                if !store.customMacros.isEmpty {
                    Section {
                        ForEach(store.customMacros) { macro in
                            macroRow(macro)
                                .listRowBackground(p3.machinedGraphite)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        AppHaptics.impact(.light)
                                        if editingMacro?.id == macro.id {
                                            editingMacro = nil
                                            newTitle = ""
                                            newPrompt = ""
                                        }
                                        store.deleteMacro(id: macro.id)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                    Button {
                                        editingMacro = macro
                                        newTitle = macro.title
                                        newPrompt = macro.prompt
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                    .tint(p3.p3Phosphor)
                                }
                        }
                    } header: {
                        Text("Custom Macros")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(p3.p3Phosphor)
                    }
                }

                Section {
                    ForEach(AgentPromptMacro.builtInDefaults) { macro in
                        macroRow(macro)
                            .listRowBackground(p3.machinedGraphite)
                    }
                } header: {
                    Text("Built-In Macros")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(p3.mutedSlate)
                }
            }
            .scrollContentBackground(.hidden)
            .background(p3.smokedCarbon)
            .navigationTitle("Prompt Macros")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func macroRow(_ macro: AgentPromptMacro) -> some View {
        Button {
            if let onSelectMacro {
                AppHaptics.impact(.light)
                onSelectMacro(macro)
                dismiss()
            } else if !macro.isBuiltIn {
                editingMacro = macro
                newTitle = macro.title
                newPrompt = macro.prompt
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(p3.schematicBlue)

                    Text(macro.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(p3.warmIvory)

                    Spacer(minLength: 4)

                    if macro.isBuiltIn {
                        Text("BUILT-IN")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(p3.mutedSlate)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(p3.mutedSlate.opacity(0.16), in: Capsule())
                    }
                }

                Text(macro.prompt)
                    .font(.caption)
                    .foregroundStyle(p3.mutedSlate)
                    .lineLimit(2)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func saveMacro() {
        if let editing = editingMacro {
            store.updateMacro(id: editing.id, title: newTitle, prompt: newPrompt)
            editingMacro = nil
        } else {
            store.addMacro(title: newTitle, prompt: newPrompt)
        }
        AppHaptics.notify(.success)
        newTitle = ""
        newPrompt = ""
    }
}
