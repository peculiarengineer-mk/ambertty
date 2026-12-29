import SwiftUI
import SwiftData
import SSHKit
import Store
import TermUI

/// Sheet for configuring and launching a `tmux`-backed AI agent session on a saved `Host`.
struct LaunchAIAgentSheet: View {
    let initialHost: Host?
    var onTmuxInstalled: ((UUID) -> Void)? = nil
    var onLaunchedDetached: ((Host, AIAgentLaunchContext) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(SessionManager.self) private var sessionManager
    @Environment(ProStore.self) private var proStore
    @Environment(\.launchAIAgent) private var launchAIAgent
    @Environment(\.runTerminalCommand) private var runTerminalCommand
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @Query(sort: \Host.label) private var hosts: [Host]

    @State private var selectedHostID: UUID?
    @State private var presets: [AIAgentDescriptor] = HostProjectStore.allPresets()
    @State private var selectedAgentID: String = BuiltInAIAgent.claude.id
    @State private var selectedModelID: String? = nil
    @State private var discoveredModels: [AgentModelPreset] = []
    @State private var isDiscoveringModels = false
    @State private var modelDiscoveryGeneration = 0
    @State private var workingDirectory: String = "~"
    @State private var extraArgs: String = ""
    @State private var reattachExisting: Bool = false
    @State private var selectedExistingSessionName: String?
    @State private var isSyncingExistingSession = false
    @State private var sessionLabel: String = ""
    @State private var favorites: [String] = []
    @State private var recents: [String] = []
    @State private var showingFolderPicker = false
    @State private var showingCustomPresetSheet = false
    @State private var showingPaywall = false
    @State private var didInitialize = false
    @State private var tmuxAvailability: TMuxSessionHelper.TMuxAvailability?
    @State private var isInstallingTmux = false
    @State private var tmuxInstallError: String?
    @State private var tmuxRequiresInteractiveInstall = false
    @State private var tmuxJustInstalled = false
    @State private var tmuxProbeGeneration = 0
    @State private var tmuxInstallTask: Task<Void, Never>?
    @State private var useGitWorktree: Bool = false
    @State private var worktreeBranchName: String = ""
    @State private var worktreeBaseRef: String = ""
    @State private var isCreatingWorktree: Bool = false
    @State private var worktreeError: String?
    @State private var worktreeCreateTask: Task<Void, Never>?
    @State private var isLaunchingDetached: Bool = false
    @State private var launchError: String? = nil
    @State private var detachedLaunchTask: Task<Void, Never>?

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var availableHosts: [Host] {
        if let initialHost, !hosts.contains(where: { $0.id == initialHost.id }) {
            return [initialHost] + hosts
        }
        return hosts
    }

    private var selectedHost: Host? {
        if let selectedHostID,
           let match = availableHosts.first(where: { $0.id == selectedHostID }) {
            return match
        }
        return initialHost ?? availableHosts.first
    }

    private var selectedAgent: AIAgentDescriptor {
        presets.first(where: { $0.id == selectedAgentID })
            ?? presets.first
            ?? AIAgentDescriptor(builtIn: .claude)
    }

    private struct ModelDiscoveryTaskID: Equatable {
        let hostID: UUID?
        let agentSlug: String
        let agentName: String
    }

    private var launchModelPresets: [AgentModelPreset] {
        if !discoveredModels.isEmpty {
            return discoveredModels
        }
        return AgentModelCatalog.presets(
            forSlug: selectedAgent.slug,
            fallbackName: selectedAgent.name
        ).filter { $0.modelArgument != nil }
    }

    private var featuredLaunchModelPresets: [AgentModelPreset] {
        let all = launchModelPresets
        guard all.count > 8 else { return all }
        var featured = Array(all.prefix(5))
        if let selectedModelID,
           !featured.contains(where: { $0.modelArgument == selectedModelID }),
           let selectedPreset = all.first(where: { $0.modelArgument == selectedModelID }) {
            featured.append(selectedPreset)
        }
        return featured
    }

    private var effectiveExtraArgs: String {
        AgentModelCatalog.combinedLaunchExtraArgs(
            extraArgs: extraArgs,
            modelID: selectedModelID,
            agentSlug: selectedAgent.slug
        )
    }

    private var normalizedWorkingDirectory: String {
        var trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "~" }
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private var isFavoriteDirectory: Bool {
        favorites.contains(normalizedWorkingDirectory)
    }

    private var knownHostSessions: [CachedAISession] {
        _ = sessionManager.cacheRevision
        return Self.knownCachedSessions(
            for: selectedHost?.id,
            cacheDefaults: sessionManager.cacheDefaults
        )
    }

    private var deterministicSessionName: String {
        TMuxSessionHelper.sessionName(
            agentSlug: selectedAgent.slug,
            workingDirectory: normalizedWorkingDirectory
        )
    }

    private var sanitizedWorktreeBranch: String {
        Self.resolvedWorktreeBranch(from: worktreeBranchName)
    }

    private var previewWorktreePath: String? {
        Self.resolvedWorktreePath(
            repoPath: normalizedWorkingDirectory,
            rawBranch: worktreeBranchName
        )
    }

    private var trimmedWorktreeBaseRef: String? {
        Self.normalizedWorktreeBaseRef(worktreeBaseRef)
    }

    private var canLaunch: Bool {
        !isLaunchingDetached && Self.canLaunchWithWorktree(
            hasHost: selectedHost != nil,
            useGitWorktree: useGitWorktree && !reattachExisting,
            rawBranch: worktreeBranchName,
            isCreatingWorktree: isCreatingWorktree
        )
    }

    private var resolvedSessionName: String {
        _ = sessionManager.cacheRevision
        if reattachExisting,
           let chosen = selectedExistingSessionName,
           knownHostSessions.contains(where: { $0.sessionName == chosen }) {
            return chosen
        }
        let existingNames = Self.knownSessionNames(
            for: selectedHost?.id,
            openSessions: sessionManager.sessions,
            cacheDefaults: sessionManager.cacheDefaults
        )
        if useGitWorktree && !reattachExisting, let previewPath = previewWorktreePath {
            return Self.effectiveSessionNameForWorktree(
                agentSlug: selectedAgent.slug,
                worktreePath: previewPath,
                branchName: sanitizedWorktreeBranch,
                sessionLabel: sessionLabel,
                existingNames: existingNames
            )
        }
        return Self.resolveSessionName(
            agentSlug: selectedAgent.slug,
            workingDirectory: normalizedWorkingDirectory,
            existingNames: existingNames,
            customSuffix: sessionLabel,
            reattachExisting: reattachExisting
        )
    }

    static func knownCachedSessions(
        for hostID: UUID?,
        cacheDefaults: UserDefaults = .standard
    ) -> [CachedAISession] {
        guard let hostID else { return [] }
        return AISessionCacheStore.load(defaults: cacheDefaults)
            .filter { $0.hostID == hostID }
    }

    static func knownSessionNames(
        for hostID: UUID?,
        openSessions: [LiveSession],
        cacheDefaults: UserDefaults = .standard
    ) -> Set<String> {
        guard let hostID else { return [] }
        var names = Set<String>()
        for live in openSessions where live.hostID == hostID {
            if let sessionName = live.aiAgentContext?.sessionName, !sessionName.isEmpty {
                names.insert(sessionName)
            }
        }
        for cached in AISessionCacheStore.load(defaults: cacheDefaults) where cached.hostID == hostID {
            if !cached.sessionName.isEmpty {
                names.insert(cached.sessionName)
            }
        }
        return names
    }

    static func resolveSessionName(
        agentSlug: String,
        workingDirectory: String,
        existingNames: Set<String>,
        customSuffix: String?,
        reattachExisting: Bool
    ) -> String {
        if reattachExisting {
            return TMuxSessionHelper.sessionName(
                agentSlug: agentSlug,
                workingDirectory: workingDirectory
            )
        }
        return TMuxSessionHelper.nextUniqueSessionName(
            agentSlug: agentSlug,
            workingDirectory: workingDirectory,
            existingNames: existingNames,
            customSuffix: customSuffix
        )
    }

    static func resolvedWorktreeBranch(from rawBranch: String) -> String {
        GitWorktreeHelper.sanitizeBranchName(rawBranch)
    }

    static func resolvedWorktreePath(repoPath: String, rawBranch: String) -> String? {
        let sanitized = resolvedWorktreeBranch(from: rawBranch)
        guard !sanitized.isEmpty else { return nil }
        return GitWorktreeHelper.defaultWorktreePath(repoPath: repoPath, branchName: sanitized)
    }

    static func normalizedWorktreeBaseRef(_ rawBaseRef: String) -> String? {
        let trimmed = rawBaseRef.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func canLaunchWithWorktree(
        hasHost: Bool,
        useGitWorktree: Bool,
        rawBranch: String,
        isCreatingWorktree: Bool
    ) -> Bool {
        guard hasHost, !isCreatingWorktree else { return false }
        if useGitWorktree {
            return !resolvedWorktreeBranch(from: rawBranch).isEmpty
        }
        return true
    }

    static func effectiveSessionNameForWorktree(
        agentSlug: String,
        worktreePath: String,
        branchName: String,
        sessionLabel: String,
        existingNames: Set<String>
    ) -> String {
        let trimmedLabel = sessionLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitizedBranch = resolvedWorktreeBranch(from: branchName)
        let customSuffix: String?
        if !trimmedLabel.isEmpty {
            customSuffix = trimmedLabel
        } else if !sanitizedBranch.isEmpty {
            customSuffix = sanitizedBranch
        } else {
            customSuffix = nil
        }
        return TMuxSessionHelper.nextUniqueSessionName(
            agentSlug: agentSlug,
            workingDirectory: worktreePath,
            existingNames: existingNames,
            customSuffix: customSuffix
        )
    }

    static func resolveCreatedWorktreePath(
        stdout: String,
        fallbackRepoPath: String,
        sanitizedBranch: String
    ) -> String {
        GitWorktreeHelper.parseCreatedWorktreePath(from: stdout)
            ?? GitWorktreeHelper.defaultWorktreePath(
                repoPath: fallbackRepoPath,
                branchName: sanitizedBranch
            )
    }

    static func worktreeErrorMessage(from result: SSHExecResult) -> String {
        conciseErrorLine(from: result.stderr)
            ?? conciseErrorLine(from: result.stdout)
            ?? "Failed to create Git worktree (exit code \(result.exitCode))."
    }

    private var isTmuxKnownMissing: Bool {
        tmuxAvailability?.isInstalled == false
    }

    var body: some View {
        NavigationStack {
            Group {
                if availableHosts.isEmpty {
                    ContentUnavailableView(
                        "No Saved Hosts",
                        systemImage: "server.rack",
                        description: Text("Add an SSH host first before launching an AI agent session.")
                    )
                } else {
                    launchForm
                }
            }
            .navigationTitle("Launch AI Agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCreatingWorktree || isLaunchingDetached {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button(isTmuxKnownMissing ? "Launch Anyway" : "Launch") {
                            launchSession()
                        }
                        .fontWeight(.semibold)
                        .disabled(!canLaunch)
                    }
                }
            }
            .onAppear {
                if !didInitialize {
                    didInitialize = true
                    presets = HostProjectStore.allPresets()
                    let initial = initialHost ?? availableHosts.first
                    selectedHostID = initial?.id
                    if let initial {
                        applyHostDefaults(for: initial.id)
                    }
                }
            }
            .task(id: selectedHost?.id) {
                guard let host = selectedHost else {
                    resetTmuxProbeState()
                    return
                }
                await probeTmuxStatus(for: host)
            }
            .task(id: ModelDiscoveryTaskID(
                hostID: selectedHost?.id,
                agentSlug: selectedAgent.slug,
                agentName: selectedAgent.name
            )) {
                guard let host = selectedHost else {
                    discoveredModels = []
                    isDiscoveringModels = false
                    return
                }
                await discoverRemoteModels(for: host, agent: selectedAgent)
            }
            .onChange(of: selectedAgentID) { _, _ in
                selectedModelID = nil
                syncExistingSessionAfterManualChange()
                launchError = nil
            }
            .onChange(of: normalizedWorkingDirectory) { _, _ in
                syncExistingSessionAfterManualChange()
                worktreeError = nil
                launchError = nil
            }
            .onChange(of: worktreeBranchName) { _, _ in
                worktreeError = nil
                launchError = nil
            }
            .onChange(of: worktreeBaseRef) { _, _ in
                worktreeError = nil
                launchError = nil
            }
            .onDisappear {
                tmuxInstallTask?.cancel()
                tmuxInstallTask = nil
                worktreeCreateTask?.cancel()
                worktreeCreateTask = nil
                detachedLaunchTask?.cancel()
                detachedLaunchTask = nil
            }
            .sheet(isPresented: $showingFolderPicker) {
                if let host = selectedHost {
                    RemoteFolderPickerSheet(
                        target: AgentHostTarget(host: host, sessionManager: sessionManager),
                        initialPath: normalizedWorkingDirectory
                    ) { chosenPath in
                        workingDirectory = chosenPath
                    }
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(theme.accentColor)
                }
            }
            .sheet(isPresented: $showingCustomPresetSheet) {
                CustomPresetEditorSheet(
                    onSave: { preset in
                        HostProjectStore.saveCustomPreset(preset)
                        presets = HostProjectStore.allPresets()
                        selectedAgentID = preset.id.uuidString
                    },
                    onDelete: { deletedID in
                        HostProjectStore.deleteCustomPreset(id: deletedID)
                        presets = HostProjectStore.allPresets()
                        if selectedAgentID == deletedID.uuidString {
                            selectedAgentID = BuiltInAIAgent.claude.id
                        }
                    }
                )
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(theme.accentColor)
            }
            .sheet(isPresented: $showingPaywall) {
                ProPaywallView()
                    .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                    .tint(theme.accentColor)
            }
        }
    }

    private var launchForm: some View {
        Form {
            hostSection
            tmuxStatusSection
            agentSection
            directorySection
            gitWorktreeSection
            optionsSection
            launchButtonSection
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder
    private var tmuxStatusSection: some View {
        if let host = selectedHost {
            if tmuxJustInstalled, tmuxAvailability?.isInstalled == true {
                Section {
                    tmuxConfirmedCard
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            } else if let availability = tmuxAvailability, !availability.isInstalled {
                Section {
                    tmuxMissingCard(host: host, availability: availability)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }
        }
    }

    private func tmuxMissingCard(
        host: Host,
        availability: TMuxSessionHelper.TMuxAvailability
    ) -> some View {
        let amber = palette.proBrandAmber
        let fill = amber.opacity(theme.isDark ? 0.14 : 0.10)
        let stroke = amber.opacity(0.45)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(amber)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("tmux is not installed on \(hostDisplayLabel(host))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)

                    Text("Without tmux, your agent session will die if you close AmberTTY or lose connection.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if availability.packageManager != .unknown {
                if let tmuxInstallError {
                    Text(tmuxInstallError)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(tmuxRequiresInteractiveInstall ? amber : palette.critical)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if tmuxRequiresInteractiveInstall,
                   let interactiveCmd = TMuxSessionHelper.installTmuxCommand(
                       packageManager: availability.packageManager,
                       isRoot: availability.isRoot,
                       interactive: true
                   ) {
                    VStack(spacing: 8) {
                        Button {
                            AppHaptics.impact(.light)
                            dismiss()
                            runTerminalCommand?(host, interactiveCmd)
                        } label: {
                            Label("Install in Terminal", systemImage: "terminal.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .tint(amber)
                        .disabled(isInstallingTmux)
                    }
                } else {
                    Button {
                        startTmuxInstall(on: host, availability: availability)
                    } label: {
                        HStack(spacing: 8) {
                            if isInstallingTmux {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Installing tmux via \(availability.packageManager.displayName)…")
                                    .font(.subheadline.weight(.semibold))
                            } else {
                                Label(
                                    "Install tmux via \(availability.packageManager.displayName)",
                                    systemImage: "arrow.down.circle.fill"
                                )
                                .font(.subheadline.weight(.semibold))
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .tint(amber)
                    .disabled(isInstallingTmux)
                }
            }
        }
        .padding(14)
        .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(stroke, lineWidth: 1)
        )
    }

    private var tmuxConfirmedCard: some View {
        let green = palette.healthy
        let fill = green.opacity(theme.isDark ? 0.14 : 0.10)
        let stroke = green.opacity(0.45)

        return HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(green)
                .accessibilityHidden(true)

            Text("tmux installed — your agent session will persist in the background.")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(stroke, lineWidth: 1)
        )
    }

    private var hostSection: some View {
        Section("Target Host") {
            if let initialHost {
                hostSummaryRow(initialHost)
            } else if availableHosts.count == 1, let onlyHost = availableHosts.first {
                hostSummaryRow(onlyHost)
            } else {
                hostPicker
                if let host = selectedHost {
                    hostSummaryRow(host)
                }
            }
        }
    }

    private var hostPicker: some View {
        Picker("Host", selection: Binding(
            get: { selectedHostID ?? availableHosts.first?.id ?? UUID() },
            set: { newID in
                AppHaptics.impact(.light)
                selectedHostID = newID
                applyHostDefaults(for: newID)
            }
        )) {
            ForEach(availableHosts) { host in
                Text(hostDisplayLabel(host)).tag(host.id)
            }
        }
    }

    private func hostSummaryRow(_ host: Host) -> some View {
        HStack(spacing: 12) {
            HostEnvironmentIcon(host: host)
            VStack(alignment: .leading, spacing: 2) {
                Text(hostDisplayLabel(host))
                    .font(.headline)
                Text(hostSubtitle(host))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if sessionManager.connectedSession(for: host.id) != nil {
                HStack(spacing: 5) {
                    ProStatusLED(color: palette.healthy, size: 7)
                    Text("Connected")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.healthy)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var agentSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(presets) { preset in
                        agentCard(preset)
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Model")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if isDiscoveringModels {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Spacer()
                    if launchModelPresets.count > 8 {
                        modelOverflowMenu
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        modelChip(title: "Default", modelID: nil)
                        ForEach(featuredLaunchModelPresets) { modelPreset in
                            modelChip(title: modelPreset.displayName, modelID: modelPreset.modelArgument)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.vertical, 2)
        } header: {
            HStack {
                Text("AI Agent")
                Spacer()
                Button {
                    AppHaptics.impact(.light)
                    showingCustomPresetSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                        Text("Custom")
                    }
                    .font(.caption.weight(.semibold))
                    .textCase(nil)
                }
            }
        } footer: {
            if !selectedAgent.defaultArgs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Default flags: \(selectedAgent.defaultArgs)")
                    .font(.caption.monospaced())
            }
        }
    }

    private var modelOverflowMenu: some View {
        let tint = AgentVisuals.agentTint(for: selectedAgent)
        return Menu {
            Button {
                AppHaptics.impact(.light)
                selectedModelID = nil
            } label: {
                if selectedModelID == nil {
                    Label("Default", systemImage: "checkmark")
                } else {
                    Text("Default")
                }
            }

            Divider()

            ForEach(launchModelPresets) { modelPreset in
                Button {
                    AppHaptics.impact(.light)
                    selectedModelID = modelPreset.modelArgument
                } label: {
                    if selectedModelID == modelPreset.modelArgument {
                        Label(modelPreset.displayName, systemImage: "checkmark")
                    } else {
                        Text(modelPreset.displayName)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("All \(launchModelPresets.count)")
                    .font(.caption.weight(.semibold))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(tint)
        }
        .accessibilityLabel("Browse all \(launchModelPresets.count) models")
    }

    private func modelChip(title: String, modelID: String?) -> some View {
        let isSelected = selectedModelID == modelID
        let tint = AgentVisuals.agentTint(for: selectedAgent)
        return Button {
            AppHaptics.impact(.light)
            selectedModelID = modelID
        } label: {
            HStack(spacing: 5) {
                Image(systemName: modelID == nil ? "sparkles" : "cpu")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? tint : .secondary)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .foregroundStyle(isSelected ? tint : .primary)
            .background(
                isSelected
                    ? tint.opacity(theme.isDark ? 0.22 : 0.14)
                    : Color.secondary.opacity(0.12),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected ? tint.opacity(0.65) : Color.clear,
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model \(title)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func agentCard(_ preset: AIAgentDescriptor) -> some View {
        let isSelected = selectedAgent.id == preset.id
        let tint = AgentVisuals.agentTint(for: preset)
        let cardFill = isSelected
            ? tint.opacity(theme.isDark ? 0.22 : 0.14)
            : palette.cardFill
        let cardStroke = isSelected
            ? tint.opacity(0.75)
            : palette.borderSubtle

        return Button {
            AppHaptics.impact(.light)
            selectedAgentID = preset.id
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    AgentBadgeImageView(
                        assetName: AgentCustomIcons.assetName(
                            forSlug: preset.slug,
                            fallbackName: preset.name,
                            sessionName: preset.command
                        ),
                        fallbackSymbol: AgentVisuals.agentSymbol(for: preset),
                        tint: tint,
                        size: ProSquircleIcon.Size.compact.rawValue,
                        isDark: theme.isDark
                    )
                    Spacer(minLength: 4)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(tint)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                    Text(preset.command)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
            .frame(
                minWidth: dynamicTypeSize.isAccessibilitySize ? 140 : 118,
                maxWidth: dynamicTypeSize.isAccessibilitySize ? nil : 118,
                alignment: .leading
            )
            .padding(10)
            .background(cardFill, in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                    .strokeBorder(cardStroke, lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.name), command \(preset.command)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            if !preset.isBuiltIn, let uuid = UUID(uuidString: preset.id) {
                Button("Delete Preset", systemImage: "trash", role: .destructive) {
                    HostProjectStore.deleteCustomPreset(id: uuid)
                    presets = HostProjectStore.allPresets()
                    if selectedAgentID == preset.id {
                        selectedAgentID = BuiltInAIAgent.claude.id
                    }
                }
            }
        }
    }

    private var directorySection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(palette.proBrandAmber)
                    .accessibilityHidden(true)

                TextField("~/projects/my-app", text: $workingDirectory)
                    .font(.system(.subheadline, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button {
                    toggleFavoriteDirectory()
                } label: {
                    Image(systemName: isFavoriteDirectory ? "star.fill" : "star")
                        .font(.body)
                        .foregroundStyle(isFavoriteDirectory ? palette.proBrandAmber : .secondary)
                        .minTapTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFavoriteDirectory ? "Remove favorite folder" : "Add favorite folder")
            }

            Button {
                AppHaptics.impact(.light)
                showingFolderPicker = true
            } label: {
                Label("Browse Remote Folders…", systemImage: "folder.badge.gearshape")
            }
            .disabled(selectedHost == nil)

            if !favorites.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Favorites")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    pathChipStrip(paths: favorites, icon: "star.fill", iconColor: palette.proBrandAmber)
                }
                .padding(.vertical, 2)
            }

            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    pathChipStrip(paths: recents, icon: "clock", iconColor: .secondary)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Project Directory")
        }
    }

    @ViewBuilder
    private var gitWorktreeSection: some View {
        if !reattachExisting {
            Section {
                Toggle(isOn: $useGitWorktree.animation(.easeInOut(duration: 0.2))) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Launch in new Git worktree")
                        Text("Creates an isolated branch and directory so parallel agents don't conflict.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(isCreatingWorktree || isLaunchingDetached)
                .onChange(of: useGitWorktree) { _, _ in
                    AppHaptics.impact(.light)
                    worktreeError = nil
                    launchError = nil
                }

                if useGitWorktree {
                    HStack(spacing: 10) {
                        Text("Branch")
                            .foregroundStyle(.secondary)
                        TextField("Branch name (e.g. feat/auth-fix)", text: $worktreeBranchName)
                            .font(.system(.subheadline, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .disabled(isCreatingWorktree || isLaunchingDetached)
                    }

                    HStack(spacing: 10) {
                        Text("Base Ref")
                            .foregroundStyle(.secondary)
                        TextField("Base ref (optional, e.g. main)", text: $worktreeBaseRef)
                            .font(.system(.subheadline, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .disabled(isCreatingWorktree || isLaunchingDetached)
                    }

                    if sanitizedWorktreeBranch.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(palette.proBrandAmber)
                                .accessibilityHidden(true)
                            Text("Enter a valid branch name to create a Git worktree.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let previewPath = previewWorktreePath {
                        AdaptiveKeyValueRow(spacing: 10) {
                            Text("Sanitized Branch")
                                .foregroundStyle(.secondary)
                        } trailing: {
                            Text(sanitizedWorktreeBranch)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                .truncationMode(.middle)
                        }

                        AdaptiveKeyValueRow(spacing: 10) {
                            Text("Worktree Path")
                                .foregroundStyle(.secondary)
                        } trailing: {
                            Text(previewPath)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                .truncationMode(.head)
                        }
                    }

                    if let worktreeError {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(palette.critical)
                                .accessibilityHidden(true)
                            Text(worktreeError)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.critical)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            palette.critical.opacity(theme.isDark ? 0.16 : 0.10),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(palette.critical.opacity(0.45), lineWidth: 1)
                        )
                    }
                }
            } header: {
                Text("Git Worktree")
            }
        }
    }

    private func pathChipStrip(paths: [String], icon: String, iconColor: Color) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(paths, id: \.self) { path in
                    let isSelected = normalizedWorkingDirectory == path
                    Button {
                        AppHaptics.impact(.light)
                        workingDirectory = path
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: icon)
                                .font(.caption2)
                                .foregroundStyle(isSelected ? palette.proBrandAmber : iconColor)
                            Text(path)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundStyle(isSelected ? palette.proBrandAmber : .primary)
                        .background(
                            isSelected
                                ? palette.pillFill(for: palette.proBrandAmber)
                                : Color.secondary.opacity(0.12),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isSelected ? palette.proBrandAmber.opacity(0.55) : Color.clear,
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var optionsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Session")
                    .foregroundStyle(.secondary)

                Picker("Session", selection: $reattachExisting) {
                    Text("New Session").tag(false)
                    Text("Reattach Existing").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: reattachExisting) { _, newValue in
                    AppHaptics.impact(.light)
                    if newValue {
                        useGitWorktree = false
                        worktreeError = nil
                        syncDefaultExistingSessionSelection()
                    }
                }
            }
            .padding(.vertical, 2)

            if reattachExisting && !knownHostSessions.isEmpty {
                Picker("Existing Session", selection: existingSessionSelectionBinding) {
                    ForEach(knownHostSessions) { session in
                        Text(existingSessionOptionLabel(for: session))
                            .tag(Optional(session.sessionName))
                    }
                    if !knownHostSessions.contains(where: { $0.sessionName == deterministicSessionName }) {
                        Text("Match Path (\(deterministicSessionName))")
                            .tag(String?.none)
                    }
                }
            }

            if !reattachExisting {
                HStack(spacing: 10) {
                    Text("Session Label")
                        .foregroundStyle(.secondary)
                    TextField("optional (e.g. bugfix, ui)", text: $sessionLabel)
                        .font(.system(.subheadline, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                }
            }

            HStack(spacing: 10) {
                Text("Extra Flags")
                    .foregroundStyle(.secondary)
                TextField("e.g. --model sonnet", text: $extraArgs)
                    .font(.system(.subheadline, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
            }

            AdaptiveKeyValueRow(spacing: 10) {
                Text("tmux Session")
                    .foregroundStyle(.secondary)
            } trailing: {
                Text(resolvedSessionName)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
            }
        } header: {
            Text("Session Options")
        } footer: {
            Text(optionsFooterText)
        }
    }

    private var optionsFooterText: String {
        if isTmuxKnownMissing {
            return "tmux is not installed, so this agent will run directly in your shell without background persistence."
        }
        if reattachExisting {
            return "Reattaches to the existing persistent tmux session for this agent and directory, or starts it if none exists."
        }
        return "Starts a new persistent tmux session so you can run multiple agents in parallel."
    }

    private var launchButtonSection: some View {
        Section {
            if let launchError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.critical)
                        .accessibilityHidden(true)
                    Text(launchError)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.critical)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    palette.critical.opacity(theme.isDark ? 0.16 : 0.10),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.critical.opacity(0.45), lineWidth: 1)
                )
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            Button {
                launchSession()
            } label: {
                HStack(spacing: 8) {
                    if isCreatingWorktree {
                        ProgressView()
                            .controlSize(.small)
                        Text("Creating Worktree…")
                            .fontWeight(.semibold)
                    } else if isLaunchingDetached {
                        ProgressView()
                            .controlSize(.small)
                        Text("Starting \(selectedAgent.name)…")
                            .fontWeight(.semibold)
                    } else {
                        Image(systemName: AgentVisuals.agentSymbol(for: selectedAgent))
                        Text(isTmuxKnownMissing ? "Launch \(selectedAgent.name) Anyway" : "Launch \(selectedAgent.name)")
                            .fontWeight(.semibold)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(AgentVisuals.agentTint(for: selectedAgent))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            .disabled(!canLaunch)
        } footer: {
            if isTmuxKnownMissing {
                Text("Running without tmux: closing AmberTTY or losing connection will terminate this agent.")
            }
        }
    }

    private func applyHostDefaults(for hostID: UUID) {
        resetTmuxProbeState()
        worktreeCreateTask?.cancel()
        worktreeCreateTask = nil
        isCreatingWorktree = false
        worktreeError = nil
        detachedLaunchTask?.cancel()
        detachedLaunchTask = nil
        isLaunchingDetached = false
        launchError = nil
        let hostFavorites = HostProjectStore.favorites(for: hostID)
        let hostRecents = HostProjectStore.recents(for: hostID)
        favorites = hostFavorites
        recents = hostRecents

        if let recent = hostRecents.first {
            workingDirectory = recent
        } else if let fav = hostFavorites.first {
            workingDirectory = fav
        } else {
            workingDirectory = "~"
        }

        if let lastID = HostProjectStore.lastAgentID(for: hostID),
           presets.contains(where: { $0.id == lastID }) {
            selectedAgentID = lastID
        } else {
            selectedAgentID = BuiltInAIAgent.claude.id
        }

        if reattachExisting {
            syncDefaultExistingSessionSelection()
        } else {
            selectedExistingSessionName = nil
        }
    }

    private var existingSessionSelectionBinding: Binding<String?> {
        Binding(
            get: {
                if let selectedExistingSessionName,
                   knownHostSessions.contains(where: { $0.sessionName == selectedExistingSessionName }) {
                    return selectedExistingSessionName
                }
                return nil
            },
            set: { newValue in
                AppHaptics.impact(.light)
                selectedExistingSessionName = newValue
                if let newValue,
                   let cached = knownHostSessions.first(where: { $0.sessionName == newValue }) {
                    applyCachedSessionSelection(cached)
                }
            }
        )
    }

    private func syncDefaultExistingSessionSelection() {
        let sessions = knownHostSessions
        guard !sessions.isEmpty else {
            selectedExistingSessionName = nil
            return
        }
        let targetName = deterministicSessionName
        if let exact = sessions.first(where: { $0.sessionName == targetName }) {
            selectedExistingSessionName = exact.sessionName
        } else if let pathAndAgentMatch = sessions.first(where: {
            $0.agentSlug.lowercased() == selectedAgent.slug.lowercased()
                && $0.currentPath == normalizedWorkingDirectory
        }) {
            selectedExistingSessionName = pathAndAgentMatch.sessionName
        } else {
            selectedExistingSessionName = sessions.first?.sessionName
        }
        if let chosen = selectedExistingSessionName,
           let cached = sessions.first(where: { $0.sessionName == chosen }) {
            applyCachedSessionSelection(cached)
        }
    }

    private func applyCachedSessionSelection(_ cached: CachedAISession) {
        isSyncingExistingSession = true
        if let path = cached.currentPath, !path.isEmpty {
            workingDirectory = path
        }
        if let preset = presets.first(where: { $0.slug.lowercased() == cached.agentSlug.lowercased() }) {
            selectedAgentID = preset.id
        }
        DispatchQueue.main.async {
            isSyncingExistingSession = false
        }
    }

    private func syncExistingSessionAfterManualChange() {
        guard reattachExisting, !isSyncingExistingSession else { return }
        let targetName = deterministicSessionName
        if let exact = knownHostSessions.first(where: { $0.sessionName == targetName }) {
            selectedExistingSessionName = exact.sessionName
        } else if let match = knownHostSessions.first(where: {
            $0.agentSlug.lowercased() == selectedAgent.slug.lowercased()
                && $0.currentPath == normalizedWorkingDirectory
        }) {
            selectedExistingSessionName = match.sessionName
        } else {
            selectedExistingSessionName = nil
        }
    }

    private func existingSessionOptionLabel(for session: CachedAISession) -> String {
        let descriptor = AgentVisuals.agentDescriptor(forSlug: session.agentSlug)
        if let path = session.currentPath, !path.isEmpty {
            return "\(descriptor.name) · \(session.sessionName) (\(path))"
        }
        return "\(descriptor.name) · \(session.sessionName)"
    }

    private func resetTmuxProbeState() {
        tmuxInstallTask?.cancel()
        tmuxInstallTask = nil
        tmuxAvailability = nil
        isInstallingTmux = false
        tmuxInstallError = nil
        tmuxRequiresInteractiveInstall = false
        tmuxJustInstalled = false
    }

    private func discoverRemoteModels(for host: Host, agent: AIAgentDescriptor) async {
        modelDiscoveryGeneration += 1
        let generation = modelDiscoveryGeneration

        if let cached = AgentModelDiscoveryCache.shared.models(
            forHostID: host.id,
            agentSlug: agent.slug
        ) {
            discoveredModels = cached
            isDiscoveringModels = false
            return
        }

        discoveredModels = []
        guard let command = AgentModelDiscovery.listModelsCommand(
            forSlug: agent.slug,
            fallbackName: agent.name
        ) else {
            isDiscoveringModels = false
            return
        }

        isDiscoveringModels = true
        let target = AgentHostTarget(host: host, sessionManager: sessionManager, allHosts: hosts)

        do {
            let result = try await AgentAuthHelper.exec(
                command,
                on: target,
                timeout: .seconds(10)
            )
            guard !Task.isCancelled,
                  generation == modelDiscoveryGeneration,
                  selectedHost?.id == host.id,
                  selectedAgent.slug == agent.slug else {
                return
            }
            isDiscoveringModels = false
            let liveModels = AgentModelDiscovery.parseLiveModels(
                from: result.stdout,
                forSlug: agent.slug,
                fallbackName: agent.name
            )
            if !liveModels.isEmpty {
                AgentModelDiscoveryCache.shared.store(
                    liveModels,
                    forHostID: host.id,
                    agentSlug: agent.slug
                )
                withAnimation(.easeInOut(duration: 0.16)) {
                    discoveredModels = liveModels
                }
            }
        } catch {
            guard !Task.isCancelled,
                  generation == modelDiscoveryGeneration,
                  selectedHost?.id == host.id,
                  selectedAgent.slug == agent.slug else {
                return
            }
            isDiscoveringModels = false
        }
    }

    private func probeTmuxStatus(for host: Host) async {
        tmuxProbeGeneration += 1
        let generation = tmuxProbeGeneration
        let target = AgentHostTarget(host: host, sessionManager: sessionManager)

        do {
            let result = try await AgentAuthHelper.exec(
                TMuxSessionHelper.checkTmuxCommand(),
                on: target,
                timeout: .seconds(8)
            )
            guard !Task.isCancelled,
                  generation == tmuxProbeGeneration,
                  selectedHost?.id == host.id else {
                return
            }
            guard result.exitCode == 0,
                  result.stdout.contains("TMUX:INSTALLED") || result.stdout.contains("TMUX:MISSING") else {
                tmuxAvailability = nil
                return
            }
            let parsed = TMuxSessionHelper.parseTmuxAvailability(from: result.stdout)
            withAnimation(.easeInOut(duration: 0.2)) {
                tmuxAvailability = parsed
            }
        } catch {
            // Silently ignore auth, untrusted-host, or reachability errors on unconfigured hosts.
            guard !Task.isCancelled,
                  generation == tmuxProbeGeneration,
                  selectedHost?.id == host.id else {
                return
            }
            tmuxAvailability = nil
        }
    }

    private func startTmuxInstall(on host: Host, availability: TMuxSessionHelper.TMuxAvailability) {
        guard !isInstallingTmux else { return }
        tmuxInstallTask?.cancel()
        tmuxInstallTask = Task {
            await installTmux(on: host, availability: availability)
        }
    }

    private func installTmux(on host: Host, availability: TMuxSessionHelper.TMuxAvailability) async {
        guard let command = TMuxSessionHelper.installTmuxCommand(
            packageManager: availability.packageManager,
            isRoot: availability.isRoot,
            interactive: false
        ) else {
            return
        }

        AppHaptics.impact(.light)
        isInstallingTmux = true
        tmuxInstallError = nil
        tmuxRequiresInteractiveInstall = false

        let target = AgentHostTarget(host: host, sessionManager: sessionManager)
        let hostID = host.id

        do {
            let result = try await AgentAuthHelper.exec(
                command,
                on: target,
                timeout: .seconds(90)
            )
            guard !Task.isCancelled, selectedHost?.id == hostID else { return }

            if result.exitCode == 0 {
                let verifyResult = try await AgentAuthHelper.exec(
                    TMuxSessionHelper.checkTmuxCommand(),
                    on: target,
                    timeout: .seconds(8)
                )
                guard !Task.isCancelled, selectedHost?.id == hostID else { return }

                if verifyResult.exitCode == 0,
                   verifyResult.stdout.contains("TMUX:INSTALLED") || verifyResult.stdout.contains("TMUX:MISSING") {
                    let verified = TMuxSessionHelper.parseTmuxAvailability(from: verifyResult.stdout)
                    isInstallingTmux = false
                    if verified.isInstalled {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            tmuxAvailability = verified
                            tmuxJustInstalled = true
                            tmuxInstallError = nil
                            tmuxRequiresInteractiveInstall = false
                        }
                        AppHaptics.notify(.success)
                        onTmuxInstalled?(hostID)
                    } else {
                        tmuxAvailability = verified
                        tmuxInstallError = "Installation finished, but tmux was not found in PATH."
                        tmuxRequiresInteractiveInstall = TMuxSessionHelper.installTmuxCommand(
                            packageManager: availability.packageManager,
                            isRoot: availability.isRoot,
                            interactive: true
                        ) != nil
                        AppHaptics.notify(.warning)
                    }
                    return
                }

                isInstallingTmux = false
                let verifyDetail = Self.conciseErrorLine(from: verifyResult.stderr)
                    ?? Self.conciseErrorLine(from: verifyResult.stdout)
                if let verifyDetail {
                    tmuxInstallError = "Verification failed after tmux install: \(verifyDetail)"
                } else {
                    tmuxInstallError = "Verification failed after tmux install (exit code \(verifyResult.exitCode))."
                }
                tmuxRequiresInteractiveInstall = TMuxSessionHelper.installTmuxCommand(
                    packageManager: availability.packageManager,
                    isRoot: availability.isRoot,
                    interactive: true
                ) != nil
                AppHaptics.notify(.error)
                return
            }

            isInstallingTmux = false
            handleNonZeroInstallResult(result, availability: availability)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, selectedHost?.id == hostID else { return }
            isInstallingTmux = false
            tmuxInstallError = error.localizedDescription
            tmuxRequiresInteractiveInstall = TMuxSessionHelper.installTmuxCommand(
                packageManager: availability.packageManager,
                isRoot: availability.isRoot,
                interactive: true
            ) != nil
            AppHaptics.notify(.error)
        }
    }

    private func handleNonZeroInstallResult(
        _ result: SSHExecResult,
        availability: TMuxSessionHelper.TMuxAvailability
    ) {
        let combined = (result.stderr + "\n" + result.stdout).lowercased()
        let needsPassword = !availability.isRoot
            && availability.packageManager != .brew
            && (combined.contains("password")
                || combined.contains("no tty")
                || combined.contains("a terminal is required")
                || combined.contains("askpass"))

        if needsPassword {
            tmuxInstallError = "Administrator password required to install tmux."
        } else {
            tmuxInstallError = Self.conciseErrorLine(from: result.stderr)
                ?? Self.conciseErrorLine(from: result.stdout)
                ?? "Install failed (exit code \(result.exitCode))."
        }
        tmuxRequiresInteractiveInstall = TMuxSessionHelper.installTmuxCommand(
            packageManager: availability.packageManager,
            isRoot: availability.isRoot,
            interactive: true
        ) != nil
        AppHaptics.notify(.error)
    }

    static func conciseErrorLine(from output: String) -> String? {
        let lines = output
            .split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let line = lines.last else { return nil }
        return line.count > 160 ? String(line.prefix(157)) + "…" : line
    }

    private func toggleFavoriteDirectory() {
        guard let host = selectedHost else { return }
        AppHaptics.impact(.light)
        let path = normalizedWorkingDirectory
        if isFavoriteDirectory {
            HostProjectStore.removeFavorite(path, for: host.id)
        } else {
            HostProjectStore.addFavorite(path, for: host.id)
        }
        favorites = HostProjectStore.favorites(for: host.id)
    }

    static func detachedLaunchCommand(
        agent: AIAgentDescriptor,
        workingDirectory: String,
        extraArgs: String,
        sessionName: String,
        reattachExisting: Bool
    ) -> String {
        TMuxSessionHelper.launchDetachedCommand(
            agent: agent,
            workingDirectory: workingDirectory,
            extraArgs: extraArgs,
            sessionName: sessionName,
            forceNewSession: !reattachExisting
        )
    }

    private func launchSession() {
        guard proStore.isProUnlocked else {
            showingPaywall = true
            return
        }
        guard let host = selectedHost, !isCreatingWorktree, !isLaunchingDetached else { return }

        launchError = nil

        if useGitWorktree && !reattachExisting {
            guard !sanitizedWorktreeBranch.isEmpty else { return }
            worktreeCreateTask?.cancel()
            worktreeCreateTask = Task {
                await createWorktreeAndLaunch(on: host)
            }
            return
        }

        let dir = normalizedWorkingDirectory
        let agent = selectedAgent
        let sessionName = resolvedSessionName
        let trimmedExtra = effectiveExtraArgs
        let shouldReattachExisting = reattachExisting

        if let onLaunchedDetached, !isTmuxKnownMissing {
            detachedLaunchTask?.cancel()
            detachedLaunchTask = Task {
                await launchDetachedSession(
                    on: host,
                    agent: agent,
                    workingDirectory: dir,
                    extraArgs: trimmedExtra,
                    sessionName: sessionName,
                    reattachExisting: shouldReattachExisting,
                    onLaunchedDetached: onLaunchedDetached
                )
            }
            return
        }

        HostProjectStore.recordRecent(dir, for: host.id)
        HostProjectStore.setLastAgentID(agent.id, for: host.id)

        let command = TMuxSessionHelper.launchOrAttachCommand(
            agent: agent,
            workingDirectory: dir,
            extraArgs: trimmedExtra,
            sessionName: sessionName,
            forceNewSession: !shouldReattachExisting
        )
        let context = AIAgentLaunchContext(
            agent: agent,
            sessionName: sessionName,
            workingDirectory: dir,
            hostID: host.id,
            isTmuxBacked: tmuxAvailability?.isInstalled ?? true
        )

        AppHaptics.notify(.success)
        dismiss()
        launchAIAgent?(host, context, command)
    }

    private func launchDetachedSession(
        on host: Host,
        agent: AIAgentDescriptor,
        workingDirectory: String,
        extraArgs: String,
        sessionName: String,
        reattachExisting: Bool = false,
        onLaunchedDetached: @escaping (Host, AIAgentLaunchContext) -> Void
    ) async {
        let hostID = host.id
        AppHaptics.impact(.light)
        isLaunchingDetached = true
        launchError = nil

        let detachedCommand = Self.detachedLaunchCommand(
            agent: agent,
            workingDirectory: workingDirectory,
            extraArgs: extraArgs,
            sessionName: sessionName,
            reattachExisting: reattachExisting
        )
        let target = AgentHostTarget(
            host: host,
            sessionManager: sessionManager,
            allHosts: hosts
        )

        do {
            let result = try await AgentAuthHelper.exec(
                detachedCommand,
                on: target,
                timeout: .seconds(15)
            )
            guard !Task.isCancelled, selectedHost?.id == hostID else {
                isLaunchingDetached = false
                return
            }

            if TMuxSessionHelper.isTmuxMissing(in: result.stdout) {
                isLaunchingDetached = false
                HostProjectStore.recordRecent(workingDirectory, for: hostID)
                HostProjectStore.setLastAgentID(agent.id, for: hostID)
                let fallbackCommand = TMuxSessionHelper.launchOrAttachCommand(
                    agent: agent,
                    workingDirectory: workingDirectory,
                    extraArgs: extraArgs,
                    sessionName: sessionName,
                    forceNewSession: !reattachExisting
                )
                let context = AIAgentLaunchContext(
                    agent: agent,
                    sessionName: sessionName,
                    workingDirectory: workingDirectory,
                    hostID: hostID,
                    isTmuxBacked: false
                )
                AppHaptics.notify(.success)
                dismiss()
                launchAIAgent?(host, context, fallbackCommand)
                return
            }

            guard result.exitCode == 0 else {
                isLaunchingDetached = false
                launchError = Self.conciseErrorLine(from: result.stderr)
                    ?? Self.conciseErrorLine(from: result.stdout)
                    ?? "Failed to launch \(agent.name) (exit code \(result.exitCode))."
                AppHaptics.notify(.error)
                return
            }

            let finalSessionName = TMuxSessionHelper.parseLaunchedSessionName(from: result.stdout) ?? sessionName
            HostProjectStore.recordRecent(workingDirectory, for: hostID)
            HostProjectStore.setLastAgentID(agent.id, for: hostID)
            AISessionCacheStore.upsert(
                CachedAISession(
                    hostID: hostID,
                    hostLabel: hostDisplayLabel(host),
                    sessionName: finalSessionName,
                    agentSlug: agent.slug,
                    projectSlug: TMuxSessionHelper.projectSlug(from: workingDirectory),
                    currentPath: workingDirectory,
                    isTermAppManaged: finalSessionName.hasPrefix(TMuxSessionHelper.sessionPrefix),
                    detectedCommand: agent.command,
                    lastSeenAt: Date(),
                    wasOpenInApp: false,
                    lastInboxStatus: .working
                ),
                defaults: sessionManager.cacheDefaults
            )

            let context = AIAgentLaunchContext(
                agent: agent,
                sessionName: finalSessionName,
                workingDirectory: workingDirectory,
                hostID: hostID,
                isTmuxBacked: true
            )

            isLaunchingDetached = false
            AppHaptics.notify(.success)
            onLaunchedDetached(host, context)
            dismiss()
        } catch is CancellationError {
            isLaunchingDetached = false
            return
        } catch {
            guard !Task.isCancelled, selectedHost?.id == hostID else {
                isLaunchingDetached = false
                return
            }
            isLaunchingDetached = false
            launchError = error.localizedDescription
            AppHaptics.notify(.error)
        }
    }

    private func createWorktreeAndLaunch(on host: Host) async {
        let repoPath = normalizedWorkingDirectory
        let sanitizedBranch = sanitizedWorktreeBranch
        let baseRef = trimmedWorktreeBaseRef
        let agent = selectedAgent
        let trimmedExtra = effectiveExtraArgs
        let labelSnapshot = sessionLabel
        let hostID = host.id
        let isTmuxBacked = tmuxAvailability?.isInstalled ?? true

        AppHaptics.impact(.light)
        isCreatingWorktree = true
        worktreeError = nil
        launchError = nil

        let command = GitWorktreeHelper.createWorktreeCommand(
            repoPath: repoPath,
            branchName: sanitizedBranch,
            worktreePath: nil,
            baseRef: baseRef
        )
        let target = AgentHostTarget(
            host: host,
            sessionManager: sessionManager,
            allHosts: hosts
        )

        do {
            let result = try await AgentAuthHelper.exec(
                command,
                on: target,
                timeout: .seconds(15)
            )
            guard !Task.isCancelled, selectedHost?.id == hostID else {
                isCreatingWorktree = false
                return
            }

            guard result.exitCode == 0 else {
                isCreatingWorktree = false
                worktreeError = Self.worktreeErrorMessage(from: result)
                AppHaptics.notify(.error)
                return
            }

            let createdPath = Self.resolveCreatedWorktreePath(
                stdout: result.stdout,
                fallbackRepoPath: repoPath,
                sanitizedBranch: sanitizedBranch
            )

            let existingNames = Self.knownSessionNames(
                for: hostID,
                openSessions: sessionManager.sessions,
                cacheDefaults: sessionManager.cacheDefaults
            )
            let sessionName = Self.effectiveSessionNameForWorktree(
                agentSlug: agent.slug,
                worktreePath: createdPath,
                branchName: sanitizedBranch,
                sessionLabel: labelSnapshot,
                existingNames: existingNames
            )

            isCreatingWorktree = false

            if let onLaunchedDetached, !isTmuxKnownMissing {
                await launchDetachedSession(
                    on: host,
                    agent: agent,
                    workingDirectory: createdPath,
                    extraArgs: trimmedExtra,
                    sessionName: sessionName,
                    onLaunchedDetached: onLaunchedDetached
                )
                return
            }

            HostProjectStore.recordRecent(createdPath, for: hostID)
            HostProjectStore.setLastAgentID(agent.id, for: hostID)

            let launchCommand = TMuxSessionHelper.launchOrAttachCommand(
                agent: agent,
                workingDirectory: createdPath,
                extraArgs: trimmedExtra,
                sessionName: sessionName,
                forceNewSession: true
            )
            let context = AIAgentLaunchContext(
                agent: agent,
                sessionName: sessionName,
                workingDirectory: createdPath,
                hostID: hostID,
                isTmuxBacked: isTmuxBacked
            )

            AppHaptics.notify(.success)
            dismiss()
            launchAIAgent?(host, context, launchCommand)
        } catch is CancellationError {
            isCreatingWorktree = false
            return
        } catch {
            guard !Task.isCancelled, selectedHost?.id == hostID else {
                isCreatingWorktree = false
                return
            }
            isCreatingWorktree = false
            worktreeError = error.localizedDescription
            AppHaptics.notify(.error)
        }
    }

    private func hostDisplayLabel(_ host: Host) -> String {
        host.label.isEmpty ? host.hostname : host.label
    }

    private func hostSubtitle(_ host: Host) -> String {
        let userPart = host.username.isEmpty ? "" : "\(host.username)@"
        let portPart = host.port == 22 ? "" : ":\(host.port)"
        return "\(userPart)\(host.hostname)\(portPart)"
    }
}

/// Interactive remote directory browser over active `LiveSession.exec` or non-interactive `SSHExec`.
struct RemoteFolderPickerSheet: View {
    let target: AgentHostTarget
    let initialPath: String
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @State private var browsingPath: String
    @State private var resolvedPath: String = ""
    @State private var directories: [String] = []
    @State private var folderFilter = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var loadGeneration = 0

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var filteredDirectories: [String] {
        let query = folderFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return directories }
        return directories.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    init(target: AgentHostTarget, initialPath: String, onSelect: @escaping (String) -> Void) {
        self.target = target
        self.initialPath = initialPath
        self.onSelect = onSelect
        _browsingPath = State(initialValue: initialPath.isEmpty ? "~" : initialPath)
    }

    private var displayedPath: String {
        resolvedPath.isEmpty ? browsingPath : resolvedPath
    }

    private var parentDirectoryPath: String? {
        let path = displayedPath
        guard !path.isEmpty, path != "/", path != "~" else { return nil }
        if path.hasPrefix("~/") {
            let trimmed = String(path.dropFirst(2))
            if !trimmed.contains("/") { return "~" }
            let parent = (trimmed as NSString).deletingLastPathComponent
            return parent.isEmpty ? "~" : "~/" + parent
        }
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    var body: some View {
        NavigationStack {
            List {
                if let parent = parentDirectoryPath {
                    Button {
                        AppHaptics.impact(.light)
                        loadDirectory(at: parent)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.up.left.square.fill")
                                .foregroundStyle(palette.proBrandAmber)
                            Text("..")
                                .font(.system(.body, design: .monospaced).weight(.semibold))
                            Spacer()
                            Text("Parent Folder")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(isLoading)
                }

                ForEach(filteredDirectories, id: \.self) { folder in
                    Button {
                        AppHaptics.impact(.light)
                        let base = displayedPath
                        let nextPath = base == "/" ? "/\(folder)" : "\(base)/\(folder)"
                        loadDirectory(at: nextPath)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(palette.proBrandAmber)
                            Text(folder)
                                .font(.system(.subheadline, design: .monospaced))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .disabled(isLoading)
                }
            }
            .searchable(text: $folderFilter, prompt: "Filter folders")
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "terminal")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(displayedPath)
                            .font(.system(.caption, design: .monospaced).weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer()
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    Divider()
                }
                .background(.bar)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    Button {
                        AppHaptics.notify(.success)
                        onSelect(displayedPath)
                        dismiss()
                    } label: {
                        Label("Select This Folder", systemImage: "checkmark.circle.fill")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(palette.proBrandAmber)
                    .disabled(isLoading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .background(.bar)
            }
            .overlay {
                if let errorMessage, directories.isEmpty && !isLoading {
                    ContentUnavailableView {
                        Label("Unable to Browse", systemImage: "folder.badge.questionmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        HStack(spacing: 12) {
                            Button("Home (~)") {
                                loadDirectory(at: "~")
                            }
                            .buttonStyle(.bordered)
                            Button("Retry") {
                                loadDirectory(at: browsingPath)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } else if !isLoading && errorMessage == nil && directories.isEmpty {
                    ContentUnavailableView(
                        "No Subfolders",
                        systemImage: "folder",
                        description: Text("You can select \"\(displayedPath)\" or navigate up.")
                    )
                } else if !isLoading && errorMessage == nil && !directories.isEmpty && filteredDirectories.isEmpty {
                    ContentUnavailableView(
                        "No Matching Folders",
                        systemImage: "magnifyingglass",
                        description: Text("Try clearing your folder filter.")
                    )
                }
            }
            .navigationTitle(target.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        AppHaptics.impact(.light)
                        loadDirectory(at: "~")
                    } label: {
                        Image(systemName: "house")
                    }
                    .accessibilityLabel("Go to home directory")
                    .disabled(isLoading)
                }
            }
            .task {
                await fetchDirectory(path: browsingPath, allowHomeFallback: browsingPath != "~")
            }
        }
    }

    private func loadDirectory(at path: String) {
        folderFilter = ""
        browsingPath = path
        Task {
            await fetchDirectory(path: path, allowHomeFallback: false)
        }
    }

    private func fetchDirectory(path: String, allowHomeFallback: Bool) async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil

        do {
            let result = try await AgentAuthHelper.exec(
                TMuxSessionHelper.listDirectoriesCommand(in: path),
                on: target
            )
            guard !Task.isCancelled, generation == loadGeneration else { return }

            let listing = TMuxSessionHelper.parseDirectoryListing(from: result.stdout)
            if listing.currentPath.isEmpty {
                if allowHomeFallback && path != "~" {
                    await fetchDirectory(path: "~", allowHomeFallback: false)
                    return
                }
                errorMessage = "Folder \"\(path)\" was not found on \(target.displayName)."
                directories = []
            } else {
                resolvedPath = listing.currentPath
                browsingPath = listing.currentPath
                directories = listing.directories
            }
            isLoading = false
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            errorMessage = error.localizedDescription
            directories = []
            isLoading = false
        }
    }
}

/// Sheet for adding and managing user-defined `CustomAIAgentPreset`s in `HostProjectStore`.
struct CustomPresetEditorSheet: View {
    let onSave: (CustomAIAgentPreset) -> Void
    let onDelete: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @State private var name = ""
    @State private var command = ""
    @State private var defaultArgs = ""
    @State private var symbolName = "terminal"
    @State private var customPresets: [CustomAIAgentPreset] = HostProjectStore.customPresets()

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private static let symbolChoices = [
        "terminal", "sparkles", "wand.and.stars", "cpu", "bolt.fill", "wrench.and.screwdriver", "brain",
    ]

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("New Custom Agent") {
                    TextField("Display Name (e.g. Goose)", text: $name)
                    TextField("CLI Command (e.g. goose session)", text: $command)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Default Flags (optional)", text: $defaultArgs)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Self.symbolChoices, id: \.self) { symbol in
                                let selected = symbolName == symbol
                                Button {
                                    AppHaptics.impact(.light)
                                    symbolName = symbol
                                } label: {
                                    ProSquircleIcon(
                                        symbolName: symbol,
                                        tint: selected ? palette.proBrandAmber : palette.neutral,
                                        size: .row,
                                        emphasis: selected ? .selected : .standard,
                                        theme: theme
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Icon \(symbol)")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Button {
                        let preset = CustomAIAgentPreset(
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            command: command.trimmingCharacters(in: .whitespacesAndNewlines),
                            defaultArgs: defaultArgs.trimmingCharacters(in: .whitespacesAndNewlines),
                            symbolName: symbolName
                        )
                        AppHaptics.notify(.success)
                        onSave(preset)
                        dismiss()
                    } label: {
                        Text("Save Custom Preset")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.proBrandAmber)
                    .disabled(!canSave)
                }

                if !customPresets.isEmpty {
                    Section("Saved Custom Presets") {
                        ForEach(customPresets) { preset in
                            HStack(spacing: 12) {
                                ProSquircleIcon(
                                    symbolName: preset.symbolName,
                                    tint: palette.neutral,
                                    size: .compact,
                                    theme: theme
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.name)
                                        .font(.headline)
                                    Text(preset.defaultArgs.isEmpty ? preset.command : "\(preset.command) \(preset.defaultArgs)")
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    AppHaptics.impact(.light)
                                    onDelete(preset.id)
                                    customPresets = HostProjectStore.customPresets()
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Delete \(preset.name)")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Custom AI Presets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
