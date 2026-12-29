import Store
import SwiftUI
import TermUI

/// Quick actions surfaced in the `⌘⇧P` Command Palette.
enum AgentCommandPaletteQuickAction: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case launchNewAgent
    case toggleArtifactsInspector
    case refreshAllHosts
    case managePromptMacros

    var id: String { rawValue }

    var title: String {
        switch self {
        case .launchNewAgent: "Launch New Agent"
        case .toggleArtifactsInspector: "Toggle Artifacts Inspector"
        case .refreshAllHosts: "Refresh All Hosts"
        case .managePromptMacros: "Manage Prompt Macros"
        }
    }

    var subtitle: String {
        switch self {
        case .launchNewAgent: "Start a new AI coding agent in tmux"
        case .toggleArtifactsInspector: "Show or hide git diff, PRs & files"
        case .refreshAllHosts: "Rescan remote tmux sessions across hosts"
        case .managePromptMacros: "Create, edit, or delete reusable prompts"
        }
    }

    var symbolName: String {
        switch self {
        case .launchNewAgent: "plus.circle.fill"
        case .toggleArtifactsInspector: "sidebar.right"
        case .refreshAllHosts: "arrow.clockwise"
        case .managePromptMacros: "bolt.fill"
        }
    }

    var shortcutHint: String? {
        switch self {
        case .launchNewAgent:
            #if targetEnvironment(macCatalyst)
            "⌘⇧N"
            #else
            "⌘N"
            #endif
        case .toggleArtifactsInspector: "⌘⌥I"
        case .refreshAllHosts: nil
        case .managePromptMacros: nil
        }
    }
}

/// Lightweight Sendable snapshot of a saved SSH host for Command Palette search & filtering.
struct AgentCommandPaletteHostEntry: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    let label: String
    let hostname: String
    let username: String

    var displayTitle: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? hostname : trimmed
    }

    var connectionSummary: String {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        return user.isEmpty ? hostname : "\(user)@\(hostname)"
    }
}

/// Filtered sections returned by `AgentCommandPaletteFilter`.
struct AgentCommandPaletteResults: Equatable, Sendable {
    let agents: [AgentInboxItem]
    let actions: [AgentCommandPaletteQuickAction]
    let macros: [AgentPromptMacro]
    let hosts: [AgentCommandPaletteHostEntry]

    var isEmpty: Bool {
        agents.isEmpty && actions.isEmpty && macros.isEmpty && hosts.isEmpty
    }

    var totalCount: Int {
        agents.count + actions.count + macros.count + hosts.count
    }
}

/// Pure, unit-testable filtering helper for the `⌘⇧P` Command Palette.
enum AgentCommandPaletteFilter {
    static func filter(
        query: String,
        agents: [AgentInboxItem],
        actions: [AgentCommandPaletteQuickAction] = AgentCommandPaletteQuickAction.allCases,
        macros: [AgentPromptMacro],
        hosts: [AgentCommandPaletteHostEntry]
    ) -> AgentCommandPaletteResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AgentCommandPaletteResults(
                agents: agents,
                actions: actions,
                macros: macros,
                hosts: hosts
            )
        }

        let needle = trimmed.lowercased()

        let matchedAgents = agents.filter { item in
            item.displayTitle.lowercased().contains(needle)
                || item.agentName.lowercased().contains(needle)
                || item.agentSlug.lowercased().contains(needle)
                || item.projectSlug.lowercased().contains(needle)
                || item.sessionName.lowercased().contains(needle)
                || item.hostLabel.lowercased().contains(needle)
                || item.status.rawValue.lowercased().contains(needle)
        }

        let matchedActions = actions.filter { action in
            action.title.lowercased().contains(needle)
                || action.subtitle.lowercased().contains(needle)
        }

        let matchedMacros = AgentPromptMacroStore.matching(macros: macros, query: trimmed)

        let matchedHosts = hosts.filter { host in
            host.displayTitle.lowercased().contains(needle)
                || host.hostname.lowercased().contains(needle)
                || host.username.lowercased().contains(needle)
        }

        return AgentCommandPaletteResults(
            agents: matchedAgents,
            actions: matchedActions,
            macros: matchedMacros,
            hosts: matchedHosts
        )
    }
}

/// Spotlight-style `⌘⇧P` Command Palette styled in P3 Phosphor & Smoked Carbon.
struct AgentCommandPaletteView: View {
    private enum PaletteSelection: Hashable {
        case agent(AgentInboxItem)
        case action(AgentCommandPaletteQuickAction)
        case macro(AgentPromptMacro)
        case host(AgentCommandPaletteHostEntry)
    }

    let agents: [AgentInboxItem]
    let hosts: [AgentCommandPaletteHostEntry]
    let macros: [AgentPromptMacro]
    let theme: TerminalTheme
    let onSelectAgent: (AgentInboxItem) -> Void
    let onSelectAction: (AgentCommandPaletteQuickAction) -> Void
    let onSelectMacro: (AgentPromptMacro) -> Void
    let onSelectHost: (AgentCommandPaletteHostEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var isSearchFocused: Bool

    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var p3: P3PhosphorPalette { P3PhosphorPalette(isDark: palette.isDark) }

    private var results: AgentCommandPaletteResults {
        AgentCommandPaletteFilter.filter(
            query: query,
            agents: agents,
            macros: macros,
            hosts: hosts
        )
    }

    private var flattenedSelections: [PaletteSelection] {
        var list: [PaletteSelection] = []
        list.append(contentsOf: results.agents.map { .agent($0) })
        list.append(contentsOf: results.actions.map { .action($0) })
        list.append(contentsOf: results.macros.map { .macro($0) })
        list.append(contentsOf: results.hosts.map { .host($0) })
        return list
    }

    private var highlightedSelection: PaletteSelection? {
        let all = flattenedSelections
        guard !all.isEmpty else { return nil }
        let clamped = min(max(selectedIndex, 0), all.count - 1)
        return all[clamped]
    }

    var body: some View {
        VStack(spacing: 0) {
            searchHeader

            Rectangle()
                .fill(p3.hairlineBorder)
                .frame(height: 0.75)

            if results.isEmpty {
                emptyResultsView
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            if !results.agents.isEmpty {
                                sectionHeader("RUNNING AGENTS", count: results.agents.count, tint: p3.p3Phosphor)
                                ForEach(results.agents) { item in
                                    agentRow(item, isHighlighted: highlightedSelection == .agent(item))
                                        .id(PaletteSelection.agent(item))
                                }
                            }

                            if !results.actions.isEmpty {
                                sectionHeader("QUICK ACTIONS", count: results.actions.count, tint: p3.p31Mint)
                                    .padding(.top, results.agents.isEmpty ? 0 : 8)
                                ForEach(results.actions) { action in
                                    actionRow(action, isHighlighted: highlightedSelection == .action(action))
                                        .id(PaletteSelection.action(action))
                                }
                            }

                            if !results.macros.isEmpty {
                                sectionHeader("PROMPT MACROS", count: results.macros.count, tint: p3.schematicBlue)
                                    .padding(.top, (results.agents.isEmpty && results.actions.isEmpty) ? 0 : 8)
                                ForEach(results.macros) { macro in
                                    macroRow(macro, isHighlighted: highlightedSelection == .macro(macro))
                                        .id(PaletteSelection.macro(macro))
                                }
                            }

                            if !results.hosts.isEmpty {
                                sectionHeader("SAVED HOSTS", count: results.hosts.count, tint: p3.mutedSlate)
                                    .padding(.top, (results.agents.isEmpty && results.actions.isEmpty && results.macros.isEmpty) ? 0 : 8)
                                ForEach(results.hosts) { host in
                                    hostRow(host, isHighlighted: highlightedSelection == .host(host))
                                        .id(PaletteSelection.host(host))
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                    .onChange(of: selectedIndex) { _, _ in
                        if let target = highlightedSelection {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(target, anchor: .center)
                            }
                        }
                    }
                }
            }

            Rectangle()
                .fill(p3.hairlineBorder)
                .frame(height: 0.75)

            footerHints
        }
        .background(p3.smokedCarbon)
        .onAppear {
            selectedIndex = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isSearchFocused = true
            }
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.downArrow) {
            let count = flattenedSelections.count
            guard count > 0 else { return .ignored }
            selectedIndex = (selectedIndex + 1) % count
            return .handled
        }
        .onKeyPress(.upArrow) {
            let count = flattenedSelections.count
            guard count > 0 else { return .ignored }
            selectedIndex = (selectedIndex - 1 + count) % count
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }

    // MARK: - Search Header

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(p3.p3Phosphor)

            TextField("Jump to agent, run action, insert macro, or open host…", text: $query)
                .font(.system(.body, design: .default).weight(.medium))
                .foregroundStyle(p3.warmIvory)
                .tint(p3.p3Phosphor)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($isSearchFocused)
                .onSubmit {
                    executeHighlightedSelection()
                }

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(p3.mutedSlate)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }

            Button {
                dismiss()
            } label: {
                Text("ESC")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(p3.mutedSlate)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(p3.machinedGraphite, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Command Palette")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(p3.machinedGraphite)
    }

    // MARK: - Rows

    private func sectionHeader(_ title: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(tint.opacity(0.9))

            Text("\(count)")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(p3.mutedSlate)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(p3.machinedGraphite, in: Capsule())

            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
    }

    private func agentRow(_ item: AgentInboxItem, isHighlighted: Bool) -> some View {
        let iconAsset = AgentCustomIcons.assetName(
            forSlug: item.agentSlug,
            fallbackName: item.agentName,
            sessionName: item.sessionName
        )
        let agentTint = AgentVisuals.agentTint(forSlug: item.agentSlug)
        let ledColor = statusLEDColor(for: item.status)

        return Button {
            execute(.agent(item))
        } label: {
            HStack(spacing: 10) {
                AgentBadgeImageView(
                    assetName: iconAsset,
                    fallbackSymbol: item.agentSymbol,
                    tint: agentTint,
                    size: 28,
                    isDark: palette.isDark,
                    statusLED: ledColor,
                    statusGlow: item.status == .blocked
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(p3.warmIvory)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(item.hostLabel)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(p3.mutedSlate)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(p3.recessedWell, in: Capsule())

                        Text(item.sessionName)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(p3.mutedSlate)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    Circle()
                        .fill(ledColor)
                        .frame(width: 7, height: 7)
                        .shadow(color: ledColor.opacity(0.6), radius: 3)

                    Text(statusLabel(for: item.status))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ledColor)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(rowBackground(isHighlighted: isHighlighted))
            .overlay(rowBorder(isHighlighted: isHighlighted))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func actionRow(_ action: AgentCommandPaletteQuickAction, isHighlighted: Bool) -> some View {
        Button {
            execute(.action(action))
        } label: {
            HStack(spacing: 10) {
                Image(systemName: action.symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(p3.p3Phosphor)
                    .frame(width: 28, height: 28)
                    .background(p3.p3Phosphor.opacity(palette.isDark ? 0.14 : 0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(action.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(p3.warmIvory)
                        .lineLimit(1)

                    Text(action.subtitle)
                        .font(.caption)
                        .foregroundStyle(p3.mutedSlate)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if let shortcut = action.shortcutHint {
                    Text(shortcut)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(p3.mutedSlate)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(p3.recessedWell, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                        )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(rowBackground(isHighlighted: isHighlighted))
            .overlay(rowBorder(isHighlighted: isHighlighted))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func macroRow(_ macro: AgentPromptMacro, isHighlighted: Bool) -> some View {
        Button {
            execute(.macro(macro))
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(p3.schematicBlue)
                    .frame(width: 28, height: 28)
                    .background(p3.schematicBlue.opacity(palette.isDark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(macro.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(p3.warmIvory)
                        .lineLimit(1)

                    Text(macro.prompt)
                        .font(.caption)
                        .foregroundStyle(p3.mutedSlate)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text("INSERT")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(p3.schematicBlue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(p3.schematicBlue.opacity(palette.isDark ? 0.14 : 0.10), in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(rowBackground(isHighlighted: isHighlighted))
            .overlay(rowBorder(isHighlighted: isHighlighted))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func hostRow(_ host: AgentCommandPaletteHostEntry, isHighlighted: Bool) -> some View {
        Button {
            execute(.host(host))
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "server.rack")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(p3.warmIvory.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(p3.recessedWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(host.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(p3.warmIvory)
                        .lineLimit(1)

                    Text(host.connectionSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(p3.mutedSlate)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text("LAUNCH")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(p3.mutedSlate)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(p3.recessedWell, in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(rowBackground(isHighlighted: isHighlighted))
            .overlay(rowBorder(isHighlighted: isHighlighted))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Styling & Empty State

    private func rowBackground(isHighlighted: Bool) -> some View {
        RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous)
            .fill(isHighlighted ? p3.p3Phosphor.opacity(palette.isDark ? 0.15 : 0.12) : p3.machinedGraphite)
    }

    private func rowBorder(isHighlighted: Bool) -> some View {
        RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous)
            .strokeBorder(
                isHighlighted ? p3.p3Phosphor.opacity(0.65) : p3.hairlineBorder,
                lineWidth: isHighlighted ? 1.0 : 0.75
            )
    }

    private var emptyResultsView: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(p3.mutedSlate)
            Text("No matches for “\(query)”")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(p3.warmIvory)
            Text("Try searching for an agent, host, quick action, or prompt macro.")
                .font(.caption)
                .foregroundStyle(p3.mutedSlate)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var footerHints: some View {
        HStack(spacing: 14) {
            keyHint("↑↓", label: "Navigate")
            keyHint("↩", label: "Select")
            keyHint("⌘⇧P", label: "Palette")
            Spacer()
            Text("\(results.totalCount) results")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(p3.mutedSlate)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(p3.machinedGraphite)
    }

    private func keyHint(_ key: String, label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(p3.p3Phosphor)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(p3.recessedWell, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(p3.mutedSlate)
        }
    }

    private func statusLEDColor(for status: AgentInboxStatus) -> Color {
        switch status {
        case .blocked: p3.p3Phosphor
        case .working: p3.schematicBlue
        case .done: p3.p31Mint
        case .idle: p3.mutedSlate
        }
    }

    private func statusLabel(for status: AgentInboxStatus) -> String {
        switch status {
        case .blocked: "INPUT"
        case .working: "WORKING"
        case .done: "DONE"
        case .idle: "IDLE"
        }
    }

    // MARK: - Execution

    private func executeHighlightedSelection() {
        guard let selection = highlightedSelection else { return }
        execute(selection)
    }

    private func execute(_ selection: PaletteSelection) {
        AppHaptics.impact(.light)
        switch selection {
        case .agent(let item):
            onSelectAgent(item)
        case .action(let action):
            onSelectAction(action)
        case .macro(let macro):
            onSelectMacro(macro)
        case .host(let host):
            onSelectHost(host)
        }
        dismiss()
    }
}
