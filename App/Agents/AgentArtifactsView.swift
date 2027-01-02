import SSHKit
import Store
import SwiftData
import SwiftUI
import TermUI
import UIKit

/// Unified Artifacts inspector for Diffs, Markdown Plans/Docs, Modified Files, and Dev Server Previews.
///
/// Works over one-shot SSH exec (`AgentAuthHelper`) so it operates on any AI agent — including detached
/// tmux sessions without an open `LiveSession` — and adapts cleanly to both iOS sheet presentation
/// (`isEmbeddedInspector == false`) and macOS docked right-inspector presentation (`isEmbeddedInspector == true`).
struct AgentArtifactsView: View {
    private struct PreviewSheetTarget: Identifiable {
        let id = UUID()
        let url: URL
    }

    private struct PendingDiscardTarget: Identifiable {
        var id: String { path }
        let path: String
        let isUntracked: Bool
    }

    private struct DiffDisplaySection: Identifiable {
        let id: Int
        let hunkLine: GitDiffLine?
        let normalizedHunkHeader: String?
        let lines: [GitDiffLine]
    }

    let host: Host
    let workingDirectory: String
    var agentSlug: String? = nil
    var preferredBrainConversationIDs: Set<String> = []
    var isEmbeddedInspector: Bool = false
    var initialTab: AgentArtifactTab = .diffs
    var focusFilePath: String? = nil
    var focusRequestID: UUID? = nil
    var targetAgentItemID: String? = nil
    var onSendDraftPrompt: ((String) -> Void)? = nil
    var onOpenPreviewURL: ((URL) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(SessionManager.self) private var sessionManager
    @Query private var allHosts: [Host]
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    @State private var model: AgentArtifactsModel
    @State private var expandedDiffPaths: Set<String> = []
    @State private var focusedDiffScrollTarget: String?
    @State private var didInitialLoad = false
    @State private var userDidSelectTab = false
    @State private var pendingFocusFilePath: String?
    @State private var copiedBanner: String?
    @State private var copyResetTask: Task<Void, Never>?

    // Plan / Rules editor state
    @State private var isEditingPlan = false
    @State private var planDraftContent = ""
    @State private var showPlanSavedBadge = false
    @State private var planSavedResetTask: Task<Void, Never>?
    @State private var showingCustomMarkdownAlert = false
    @State private var customMarkdownFilename = ""

    // Plans & Files filter state
    @State private var plansFilterText = ""
    @State private var filesFilterText = ""

    // Commit sheet state
    @State private var showingCommitSheet = false
    @State private var commitMessage = ""
    @State private var pushAfterCommit = false

    // Discard confirmation state
    @State private var pendingDiscardTarget: PendingDiscardTarget?

    // Inline diff comment composer state
    @State private var diffCommentTarget: ArtifactDiffCommentTarget?
    @State private var diffCommentText = ""
    @FocusState private var isDiffCommentFocused: Bool

    // Linked Git worktree cleanup confirmation state
    @State private var confirmingRemoveWorktree = false

    // Create PR sheet state
    @State private var showingCreatePRSheet = false
    @State private var prTitle = ""
    @State private var prBody = ""
    @State private var prIsDraft = false
    @State private var prPushBranchFirst = true

    // Preview tunnel state
    @State private var previewTarget: PreviewSheetTarget?
    @State private var forwardingPort: Int?
    @State private var ownedForwardIDs: Set<UUID> = []
    @State private var previewActionError: String?
    @State private var isOtherPortsExpanded = false
    @State private var customPreviewPortText = ""

    init(
        host: Host,
        workingDirectory: String,
        agentSlug: String? = nil,
        preferredBrainConversationIDs: Set<String> = [],
        isEmbeddedInspector: Bool = false,
        initialTab: AgentArtifactTab = .diffs,
        focusFilePath: String? = nil,
        focusRequestID: UUID? = nil,
        targetAgentItemID: String? = nil,
        onSendDraftPrompt: ((String) -> Void)? = nil,
        onOpenPreviewURL: ((URL) -> Void)? = nil
    ) {
        self.host = host
        self.workingDirectory = workingDirectory
        self.agentSlug = agentSlug
        self.preferredBrainConversationIDs = preferredBrainConversationIDs
        self.isEmbeddedInspector = isEmbeddedInspector
        self.initialTab = initialTab
        self.focusFilePath = focusFilePath
        self.focusRequestID = focusRequestID
        self.targetAgentItemID = targetAgentItemID
        self.onSendDraftPrompt = onSendDraftPrompt
        self.onOpenPreviewURL = onOpenPreviewURL
        let resolvedInitialTab = AgentArtifactsHelper.initialTab(
            forFocusFilePath: focusFilePath,
            workingDirectory: workingDirectory,
            defaultTab: initialTab
        )
        let hasFocusPath = !(focusFilePath ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let initialModel = AgentArtifactsModel(
            workingDirectory: workingDirectory,
            agentSlug: agentSlug,
            preferredBrainConversationIDs: preferredBrainConversationIDs
        )
        initialModel.selectedTab = resolvedInitialTab
        _model = State(initialValue: initialModel)
        _userDidSelectTab = State(initialValue: hasFocusPath)
    }

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var p3: P3PhosphorPalette { P3PhosphorPalette(isDark: palette.isDark) }

    /// Unified P3 Phosphor accent across Artifacts controls in both Dark and Light modes so
    /// buttons, badges, checkboxes, and inline comment actions never clash with theme-blue accents.
    private var artifactsAccent: Color {
        p3.p3Phosphor
    }

    /// Smoked Carbon (`#0C0E11`) for dark mode inspector/sheet chrome.
    private var surfaceBackground: Color {
        p3.smokedCarbon
    }

    /// Machined Graphite (`#13161B`) for dark mode cards.
    private var cardSurface: Color {
        p3.machinedGraphite
    }

    /// Recessed Well (`#090B0E`) for unified diffs and code blocks.
    private var recessedWellSurface: Color {
        p3.recessedWell
    }

    private var activeSSHConnection: SSHConnection? {
        sessionManager.connectedSession(for: host.id)?.session as? SSHConnection
    }

    private var hostTarget: AgentHostTarget {
        AgentHostTarget(host: host, sessionManager: sessionManager, allHosts: allHosts)
    }

    var body: some View {
        Group {
            if isEmbeddedInspector {
                embeddedInspectorContainer
            } else {
                sheetContainer
            }
        }
        .task(id: "\(host.id.uuidString)::\(workingDirectory)::\(agentSlug ?? "")") {
            let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = trimmed.isEmpty ? "~" : trimmed
            let needsReload = model.workingDirectory != resolved || model.agentSlug != agentSlug || !didInitialLoad
            if needsReload {
                let targetPath = pendingFocusFilePath ?? focusFilePath
                pendingFocusFilePath = nil
                let hasFocus = !(targetPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                model.workingDirectory = resolved
                model.agentSlug = agentSlug
                model.preferredBrainConversationIDs = preferredBrainConversationIDs
                model.selectedTab = AgentArtifactsHelper.initialTab(
                    forFocusFilePath: targetPath,
                    workingDirectory: resolved,
                    defaultTab: initialTab
                )
                model.selectedPlan = nil
                model.selectedFile = nil
                model.selectedFileImageData = nil
                model.selectedFileImage = nil
                isEditingPlan = false
                planDraftContent = ""
                showPlanSavedBadge = false
                userDidSelectTab = hasFocus
                didInitialLoad = true

                if let targetPath, hasFocus {
                    if AgentArtifactsHelper.shouldWaitForDiffsBeforeFocus(
                        rawPath: targetPath,
                        workingDirectory: resolved
                    ) {
                        await model.refreshAll(using: hostTarget) {
                            await applyFocusFilePath(targetPath)
                        }
                        if expandedDiffPaths.isEmpty, let firstPath = model.gitSnapshot?.diffs.first?.path {
                            expandedDiffPaths.insert(firstPath)
                        }
                        if let queuedPath = pendingFocusFilePath {
                            pendingFocusFilePath = nil
                            await applyFocusFilePath(queuedPath)
                        }
                    } else {
                        async let focusTask: Void = applyFocusFilePath(targetPath)
                        async let refreshTask: Void = refreshAll()
                        _ = await (focusTask, refreshTask)
                    }

                    if (model.selectedPlan != nil && model.planContentError != nil)
                        || (model.selectedFile != nil && model.fileContentError != nil)
                    {
                        await applyFocusFilePath(targetPath, allowDirectFallback: false)
                    }
                } else {
                    await refreshAll()
                    if let queuedPath = pendingFocusFilePath {
                        pendingFocusFilePath = nil
                        await applyFocusFilePath(queuedPath)
                    } else if AgentArtifactsHelper.shouldAutoSelectPlansTab(
                        initialTab: initialTab,
                        currentTab: model.selectedTab,
                        userDidSelectTab: userDidSelectTab,
                        focusFilePath: focusFilePath,
                        gitSnapshot: model.gitSnapshot,
                        plans: model.plans
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            model.selectedTab = .plans
                        }
                    }
                }
            }
        }
        .onChange(of: preferredBrainConversationIDs) { _, newIDs in
            guard model.preferredBrainConversationIDs != newIDs else { return }
            model.preferredBrainConversationIDs = newIDs
            guard didInitialLoad else { return }
            Task {
                await model.loadPlans(using: hostTarget)
                await model.loadFiles(using: hostTarget)
            }
        }
        .onChange(of: focusRequestID) { _, _ in
            guard let targetPath = focusFilePath,
                  !targetPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if didInitialLoad {
                Task { await applyFocusFilePath(targetPath) }
            } else {
                pendingFocusFilePath = targetPath
            }
        }
        .onChange(of: focusFilePath) { _, newValue in
            guard focusRequestID == nil,
                  let newValue,
                  !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if didInitialLoad {
                Task { await applyFocusFilePath(newValue) }
            } else {
                pendingFocusFilePath = newValue
            }
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
            planSavedResetTask?.cancel()
            planSavedResetTask = nil
            let idsToStop = ownedForwardIDs
            ownedForwardIDs.removeAll()
            if !idsToStop.isEmpty, let connection = activeSSHConnection {
                Task {
                    for id in idsToStop {
                        await connection.stopLocalForward(id: id)
                    }
                }
            }
        }
        .sheet(isPresented: $showingCommitSheet) {
            commitSheet
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(artifactsAccent)
        }
        .sheet(isPresented: $showingCreatePRSheet) {
            createPRSheet
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(artifactsAccent)
        }
        .sheet(item: $previewTarget) { target in
            InAppSafariView(url: target.url, theme: theme)
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .ignoresSafeArea()
        }
        .alert(
            pendingDiscardTarget?.isUntracked == true ? "Delete Untracked File?" : "Discard File Changes?",
            isPresented: Binding(
                get: { pendingDiscardTarget != nil },
                set: { if !$0 { pendingDiscardTarget = nil } }
            ),
            presenting: pendingDiscardTarget
        ) { target in
            Button(target.isUntracked ? "Delete File" : "Discard Changes", role: .destructive) {
                pendingDiscardTarget = nil
                Task {
                    let ok = await model.discardFile(
                        path: target.path,
                        isUntracked: target.isUntracked,
                        using: hostTarget
                    )
                    if ok {
                        AppHaptics.notify(.success)
                        expandedDiffPaths.remove(target.path)
                        if diffCommentTarget?.filePath == target.path {
                            isDiffCommentFocused = false
                            diffCommentTarget = nil
                            diffCommentText = ""
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDiscardTarget = nil
            }
        } message: { target in
            Text(
                target.isUntracked
                    ? "This permanently removes untracked \(target.path.hasSuffix("/") ? "directory" : "file") \(target.path)."
                    : "This reverts staged and unstaged changes in \(target.path) back to HEAD."
            )
        }
        .alert(
            "Discard Error",
            isPresented: Binding(get: { model.discardError != nil }, set: { if !$0 { model.discardError = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(model.discardError ?? "")
        }
        .alert(
            "Preview Error",
            isPresented: Binding(get: { previewActionError != nil }, set: { if !$0 { previewActionError = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(previewActionError ?? "")
        }
        .alert(
            hasUncommittedChangesForWorktreeRemoval
                ? "Remove Worktree with Uncommitted Changes?"
                : "Remove Linked Git Worktree?",
            isPresented: $confirmingRemoveWorktree
        ) {
            Button(
                hasUncommittedChangesForWorktreeRemoval ? "Force Remove Worktree" : "Remove Worktree",
                role: .destructive
            ) {
                let forceRemoval = hasUncommittedChangesForWorktreeRemoval
                Task {
                    let ok = await model.removeWorktree(force: forceRemoval, using: hostTarget)
                    if ok {
                        AppHaptics.notify(.success)
                        expandedDiffPaths.removeAll()
                        diffCommentTarget = nil
                        diffCommentText = ""
                        showCopyBanner("Removed worktree")
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let uncommittedCount = model.gitSnapshot?.files.count ?? 0
            let wtPath = resolvedWorktreeDisplayPath
            if uncommittedCount > 0 {
                Text(
                    "Warning: \(wtPath) has \(uncommittedCount) uncommitted \(uncommittedCount == 1 ? "file" : "files"). Force-removing this worktree permanently discards uncommitted changes."
                )
            } else if let mainRepo = model.mainRepositoryPath, !mainRepo.isEmpty {
                Text("Removes linked worktree \(wtPath) from \(mainRepo).")
            } else {
                Text("Removes linked worktree \(wtPath).")
            }
        }
        .alert(
            "Worktree Error",
            isPresented: Binding(
                get: { model.removeWorktreeError != nil },
                set: { if !$0 { model.removeWorktreeError = nil } }
            )
        ) {
            Button("OK") {}
        } message: {
            Text(model.removeWorktreeError ?? "")
        }
        .alert("Custom Markdown File", isPresented: $showingCustomMarkdownAlert) {
            TextField("docs/architecture.md", text: $customMarkdownFilename)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Create") {
                let requested = customMarkdownFilename
                customMarkdownFilename = ""
                Task {
                    await createOrOpenPlanDocument(filename: requested)
                }
            }
            Button("Cancel", role: .cancel) {
                customMarkdownFilename = ""
            }
        } message: {
            Text("Enter a workspace-relative Markdown path (e.g. docs/architecture.md). Existing files are opened without overwriting.")
        }
    }

    // MARK: - Top-Level Presentation Containers

    private var sheetContainer: some View {
        NavigationStack {
            artifactsContent
                .background(surfaceBackground.ignoresSafeArea())
                .navigationTitle("Artifacts")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text("Artifacts")
                                .font(.headline)
                            Text(model.workingDirectory)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        refreshButton
                    }
                }
        }
        .tint(artifactsAccent)
    }

    private var embeddedInspectorContainer: some View {
        VStack(spacing: 0) {
            // Docked panel header matching #131620 elevated obsidian surface
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Artifacts")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(model.workingDirectory)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }

                Spacer(minLength: 8)

                refreshButton
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(surfaceBackground)

            Divider()
                .overlay(palette.hairline)

            artifactsContent
                .background(surfaceBackground)
        }
        .tint(artifactsAccent)
    }

    private var refreshButton: some View {
        Button {
            AppHaptics.impact(.light)
            Task { await refreshAll() }
        } label: {
            if model.isAnyLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
            }
        }
        .disabled(model.isAnyLoading || model.isCommitting)
        .accessibilityLabel("Refresh Artifacts")
    }

    // MARK: - Main Content & Segmented Picker

    private var artifactsContent: some View {
        VStack(spacing: 0) {
            segmentedTabBar
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

            Divider()
                .overlay(palette.hairline)

            Group {
                switch model.selectedTab {
                case .diffs:
                    diffsTabView
                case .plans:
                    plansTabView
                case .files:
                    filesTabView
                case .preview:
                    previewTabView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .top) {
            if let copiedBanner {
                Text(copiedBanner)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.proBrandAmberButtonInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(artifactsAccent, in: Capsule())
                    .padding(.top, 54)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: copiedBanner)
    }

    private var segmentedTabBar: some View {
        HStack(spacing: 4) {
            ForEach(AgentArtifactTab.allCases) { tab in
                let isSelected = model.selectedTab == tab
                let count = model.badgeCount(for: tab)

                Button {
                    AppHaptics.impact(.light)
                    userDidSelectTab = true
                    withAnimation(.easeInOut(duration: 0.16)) {
                        model.selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(tab.title)
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .lineLimit(1)

                        if count > 0 {
                            Text("\(count)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(isSelected ? palette.proBrandAmberButtonInk : .secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    isSelected ? artifactsAccent : palette.cardFill,
                                    in: Capsule()
                                )
                        }
                    }
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(isSelected ? (palette.isDark ? Color.white.opacity(0.11) : Color.white) : .clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(isSelected ? palette.borderSubtle : .clear, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(tab.title), \(count) items")
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.06))
        )
    }

    // MARK: - 1. Diffs Tab

    private var diffsTabView: some View {
        VStack(spacing: 0) {
            if model.isLoadingDiffs && model.gitSnapshot == nil {
                loadingPlaceholder("Inspecting Git diffs…")
            } else if let error = model.diffsError, model.gitSnapshot == nil {
                errorPlaceholder(title: "Could Not Load Diffs", message: error) {
                    Task { await model.loadDiffs(using: hostTarget) }
                }
            } else if let snapshot = model.gitSnapshot {
                if !snapshot.isGitRepo {
                    emptyPlaceholder(
                        symbol: "folder.badge.questionmark",
                        title: "Not a Git Repository",
                        message: "No Git repository found at \(model.workingDirectory)."
                    )
                } else if snapshot.files.isEmpty {
                    if model.isLinkedWorktree {
                        cleanTreeWorktreeStrip(snapshot)
                    }

                    emptyPlaceholder(
                        symbol: "checkmark.circle",
                        title: "Working Tree Clean",
                        message: "No uncommitted changes on \(snapshot.branch.isEmpty ? "HEAD" : snapshot.branch)."
                    )

                    cleanTreePRBar(snapshot)
                } else {
                    let untrackedPaths = Set(snapshot.files.filter(\.isUntracked).map(\.path))
                    let expandableDiffPathSet = Set(snapshot.diffs.map(\.path))
                    ScrollViewReader { scrollProxy in
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                diffSummaryCard(snapshot)

                                if snapshot.diffs.isEmpty {
                                    ForEach(snapshot.files) { file in
                                        changedFileOnlyRow(file)
                                            .id(file.path)
                                    }
                                } else {
                                    ForEach(snapshot.diffs) { fileDiff in
                                        expandableDiffCard(
                                            fileDiff,
                                            isUntracked: untrackedPaths.contains(fileDiff.path)
                                        )
                                        .id(fileDiff.path)
                                    }

                                    let untrackedOnly = snapshot.files.filter { !expandableDiffPathSet.contains($0.path) }
                                    if !untrackedOnly.isEmpty {
                                        VStack(alignment: .leading, spacing: 8) {
                                            Text("Untracked Files (\(untrackedOnly.count))")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 4)

                                            ForEach(untrackedOnly) { file in
                                                changedFileOnlyRow(file)
                                                    .id(file.path)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(12)
                        }
                        .onChange(of: focusedDiffScrollTarget) { _, target in
                            guard let target else { return }
                            withAnimation(.easeInOut(duration: 0.2)) {
                                scrollProxy.scrollTo(target, anchor: .top)
                            }
                            focusedDiffScrollTarget = nil
                        }
                    }
                    .refreshable {
                        await model.loadDiffs(using: hostTarget)
                    }

                    if let target = diffCommentTarget, !expandableDiffPathSet.contains(target.filePath) {
                        diffCommentComposerBar(target)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    stickyCommitBar(snapshot)
                }
            } else {
                emptyPlaceholder(
                    symbol: "plus.forwardslash.minus",
                    title: "No Diffs Loaded",
                    message: "Tap Refresh to inspect Git changes."
                )
            }
        }
    }

    private func diffSummaryCard(_ snapshot: GitRepoSnapshot) -> some View {
        let selectAllButton = Button {
            AppHaptics.impact(.light)
            model.toggleSelectAllDiffs()
        } label: {
            Text(model.areAllDiffFilesSelected ? "Select None" : "Select All")
                .font(.caption.weight(.semibold))
                .foregroundStyle(artifactsAccent)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.areAllDiffFilesSelected ? "Deselect all changed files" : "Select all changed files")

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                branchPill(snapshot.branch)

                Spacer(minLength: 8)

                Button {
                    copyText(snapshot.rawDiff, feedback: "Copied diff")
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(artifactsAccent)
                .disabled(snapshot.rawDiff.isEmpty)
                .accessibilityLabel("Copy Diff")
            }

            if model.isLinkedWorktree {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        diffStatsLabel(fileCount: snapshot.files.count, verbose: true)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 6)
                        worktreeHeaderMenu
                        selectAllButton
                    }

                    HStack(spacing: 8) {
                        diffStatsLabel(fileCount: snapshot.files.count, verbose: false)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 6)
                        worktreeHeaderMenu
                        selectAllButton
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            diffStatsLabel(fileCount: snapshot.files.count, verbose: true)
                            Spacer(minLength: 6)
                            selectAllButton
                        }

                        HStack(spacing: 8) {
                            worktreeHeaderMenu
                            Spacer(minLength: 0)
                        }
                    }
                }
            } else {
                HStack(spacing: 6) {
                    diffStatsLabel(fileCount: snapshot.files.count, verbose: true)
                    Spacer(minLength: 6)
                    selectAllButton
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
        )
    }

    private func diffStatsLabel(fileCount: Int, verbose: Bool) -> some View {
        let countText = verbose
            ? "\(fileCount) \(fileCount == 1 ? "file" : "files") changed"
            : "\(fileCount) \(fileCount == 1 ? "file" : "files")"
        return HStack(spacing: 5) {
            Text(countText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Text("·")
                .foregroundStyle(.secondary)

            Text("+\(model.totalAdditions)")
                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                .foregroundStyle(p3.p31Mint)
                .lineLimit(1)

            Text("/")
                .foregroundStyle(.secondary)

            Text("-\(model.totalDeletions)")
                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                .foregroundStyle(p3.avionicsVermilion)
                .lineLimit(1)
        }
    }

    private func diffFilePathLabel(_ path: String, fontWeight: Font.Weight = .semibold) -> some View {
        let nsPath = path as NSString
        let fileName = nsPath.lastPathComponent
        let directory = nsPath.deletingLastPathComponent

        return VStack(alignment: .leading, spacing: 1.5) {
            Text(fileName.isEmpty ? path : fileName)
                .font(.system(.caption, design: .monospaced).weight(fontWeight))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            if !directory.isEmpty && directory != "." {
                Text(directory)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
    }

    private func expandableDiffCard(_ fileDiff: GitFileDiff, isUntracked: Bool) -> some View {
        let isExpanded = expandedDiffPaths.contains(fileDiff.path)
        let isSelected = model.selectedDiffPaths.contains(fileDiff.path)
        let isDiscarding = model.isDiscardingFile == fileDiff.path

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    AppHaptics.impact(.light)
                    model.toggleDiffSelection(for: fileDiff.path)
                } label: {
                    diffSelectionCheckbox(isSelected: isSelected)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSelected ? "Deselect \(fileDiff.path)" : "Select \(fileDiff.path)")

                Button {
                    AppHaptics.impact(.light)
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if isExpanded {
                            expandedDiffPaths.remove(fileDiff.path)
                            if diffCommentTarget?.filePath == fileDiff.path {
                                isDiffCommentFocused = false
                                diffCommentTarget = nil
                            }
                        } else {
                            expandedDiffPaths.insert(fileDiff.path)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)

                        AgentBadgeImageView(
                            assetName: AgentCustomIcons.artifactAssetName(for: .file),
                            fallbackSymbol: "plus.forwardslash.minus",
                            tint: p3.schematicBlue,
                            size: 20,
                            isDark: palette.isDark
                        )

                        diffFilePathLabel(fileDiff.path, fontWeight: .semibold)

                        Spacer(minLength: 6)

                        HStack(spacing: 5) {
                            if fileDiff.additions > 0 {
                                Text("+\(fileDiff.additions)")
                                    .foregroundStyle(p3.p31Mint)
                            }
                            if fileDiff.deletions > 0 {
                                Text("-\(fileDiff.deletions)")
                                    .foregroundStyle(p3.avionicsVermilion)
                            }
                        }
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    AppHaptics.impact(.light)
                    openDiffCommentComposer(filePath: fileDiff.path, hunkHeader: nil)
                } label: {
                    Image(systemName: "text.bubble")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(
                            diffCommentTarget?.filePath == fileDiff.path && diffCommentTarget?.hunkHeader == nil
                                ? artifactsAccent
                                : p3.calmMutedText
                        )
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ask or comment on \(fileDiff.path)")

                Button {
                    AppHaptics.impact(.light)
                    pendingDiscardTarget = PendingDiscardTarget(path: fileDiff.path, isUntracked: isUntracked)
                } label: {
                    if isDiscarding {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(p3.avionicsVermilion.opacity(0.85))
                    }
                }
                .buttonStyle(.plain)
                .disabled(model.isDiscardingFile != nil || model.isCommitting)
                .accessibilityLabel("Discard changes in \(fileDiff.path)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if isExpanded {
                Divider()
                    .overlay(p3.hairlineBorder)

                let sections = partitionDiffSections(for: fileDiff.lines)
                let activeFileCommentTarget = diffCommentTarget?.filePath == fileDiff.path ? diffCommentTarget : nil
                let matchedHunkSectionID: Int? = {
                    guard let targetHunk = activeFileCommentTarget?.hunkHeader else { return nil }
                    return sections.first(where: { $0.normalizedHunkHeader == targetHunk })?.id
                }()

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        if let hunkLine = section.hunkLine {
                            let normalizedHunk = section.normalizedHunkHeader
                            let isActiveHunk = activeFileCommentTarget?.hunkHeader == normalizedHunk
                                && normalizedHunk != nil
                            HStack(spacing: 8) {
                                Text(hunkLine.text)
                                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                                    .foregroundStyle(diffLineForeground(for: .hunk))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Button {
                                    AppHaptics.impact(.light)
                                    openDiffCommentComposer(filePath: fileDiff.path, hunkHeader: hunkLine.text)
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "text.bubble")
                                            .font(.system(size: 9.5, weight: .semibold))
                                        Text("Ask / Comment")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .lineLimit(1)
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(
                                        isActiveHunk
                                            ? artifactsAccent
                                            : p3.calmMutedText
                                    )
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(p3.machinedGraphite.opacity(0.92), in: Capsule())
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                isActiveHunk
                                                    ? artifactsAccent.opacity(0.55)
                                                    : p3.subtleCardBorder,
                                                lineWidth: 0.75
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Ask or comment on hunk \(hunkLine.text) in \(fileDiff.path)")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(diffLineBackground(for: .hunk))
                            .padding(.top, index == 0 ? 4 : 2)
                        }

                        if !section.lines.isEmpty {
                            ScrollView(.horizontal, showsIndicators: true) {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(section.lines) { line in
                                        let kind = AgentArtifactsHelper.classifyDiffLine(line.text)
                                        Text(line.text.isEmpty ? " " : line.text)
                                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                                            .foregroundStyle(diffLineForeground(for: kind))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 1.5)
                                            .background(diffLineBackground(for: kind))
                                    }
                                }
                                .padding(.top, section.hunkLine == nil && index == 0 ? 6 : 2)
                                .padding(.bottom, index == sections.count - 1 ? 6 : 2)
                            }
                        }

                        if let target = activeFileCommentTarget, matchedHunkSectionID == section.id {
                            inlineDiffCommentCard(target)
                                .padding(.horizontal, 10)
                                .padding(.top, 4)
                                .padding(.bottom, 8)
                                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        }
                    }

                    if let target = activeFileCommentTarget, matchedHunkSectionID == nil {
                        inlineDiffCommentCard(target)
                            .padding(.horizontal, 10)
                            .padding(.top, 4)
                            .padding(.bottom, 10)
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    }
                }
                .background(recessedWellSurface)
            }
        }
        .background(cardSurface, in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
        )
    }

    private func changedFileOnlyRow(_ file: GitChangedFile) -> some View {
        let isSelected = model.selectedDiffPaths.contains(file.path)
        let isDiscarding = model.isDiscardingFile == file.path

        return HStack(spacing: 10) {
            Button {
                AppHaptics.impact(.light)
                model.toggleDiffSelection(for: file.path)
            } label: {
                diffSelectionCheckbox(isSelected: isSelected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect \(file.path)" : "Select \(file.path)")

            statusBadge(file.displayBadge)

            diffFilePathLabel(file.path, fontWeight: .medium)

            Spacer(minLength: 6)

            if file.isUntracked {
                Text("New")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.healthy)
            }

            Button {
                AppHaptics.impact(.light)
                openDiffCommentComposer(filePath: file.path, hunkHeader: nil)
            } label: {
                Image(systemName: "text.bubble")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(
                        diffCommentTarget?.filePath == file.path && diffCommentTarget?.hunkHeader == nil
                            ? artifactsAccent
                            : p3.calmMutedText
                    )
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ask or comment on \(file.path)")

            Button {
                AppHaptics.impact(.light)
                pendingDiscardTarget = PendingDiscardTarget(path: file.path, isUntracked: file.isUntracked)
            } label: {
                if isDiscarding {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(p3.avionicsVermilion.opacity(0.85))
                }
            }
            .buttonStyle(.plain)
            .disabled(model.isDiscardingFile != nil || model.isCommitting)
            .accessibilityLabel("Discard \(file.path)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
        )
    }

    private func diffSelectionCheckbox(isSelected: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(
                    isSelected
                        ? (palette.isDark ? p3.machinedGraphite : artifactsAccent.opacity(0.12))
                        : Color.clear
                )
                .frame(width: 17, height: 17)
                .overlay(
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .strokeBorder(
                            isSelected ? artifactsAccent.opacity(palette.isDark ? 0.55 : 0.70) : p3.hairlineBorder,
                            lineWidth: 1
                        )
                )

            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(artifactsAccent)
            }
        }
        .contentShape(Rectangle())
    }

    private func stickyCommitBar(_ snapshot: GitRepoSnapshot) -> some View {
        let total = snapshot.files.count
        let selected = model.selectedDiffFileCount
        let isCommitDisabled = selected == 0 || model.isCommitting || model.isDiscardingFile != nil
        let commitLabel: String
        if selected == total {
            commitLabel = "Commit \(total) \(total == 1 ? "File" : "Files")…"
        } else {
            commitLabel = "Commit \(selected) of \(total) Files…"
        }

        return VStack(spacing: 0) {
            Divider()
                .overlay(palette.hairline)

            HStack(spacing: 10) {
                Button {
                    AppHaptics.impact(.light)
                    model.commitError = nil
                    showingCommitSheet = true
                } label: {
                    Label(commitLabel, systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isCommitDisabled ? Color.secondary : palette.proBrandAmberButtonInk)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(artifactsAccent)
                .foregroundStyle(isCommitDisabled ? Color.secondary : palette.proBrandAmberButtonInk)
                .disabled(isCommitDisabled)

                Button {
                    AppHaptics.impact(.light)
                    model.createPRError = nil
                    model.createdPRURL = nil
                    showingCreatePRSheet = true
                } label: {
                    Label("Create PR…", systemImage: "arrow.triangle.pull")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.bordered)
                .tint(artifactsAccent)
                .disabled(model.isCreatingPR)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(surfaceBackground)
        }
    }

    private var hasUncommittedChangesForWorktreeRemoval: Bool {
        !(model.gitSnapshot?.files.isEmpty ?? true)
    }

    private var resolvedWorktreeDisplayPath: String {
        if let root = model.gitSnapshot?.repoRoot.trimmingCharacters(in: .whitespacesAndNewlines),
           !root.isEmpty {
            return root
        }
        return model.workingDirectory
    }

    private func branchPill(_ branch: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch")
                .font(.caption2.weight(.semibold))
            Text(branch.isEmpty ? "HEAD" : branch)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(artifactsAccent)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(palette.pillFill(for: artifactsAccent), in: Capsule())
    }

    private var worktreeHeaderMenu: some View {
        let canCommitFromMenu = !(model.gitSnapshot?.files.isEmpty ?? true)
            && model.selectedDiffFileCount > 0
            && !model.isCommitting
            && model.isDiscardingFile == nil

        return Menu {
            Button {
                AppHaptics.impact(.light)
                model.commitError = nil
                showingCommitSheet = true
            } label: {
                Label("Commit…", systemImage: "checkmark.circle")
            }
            .disabled(!canCommitFromMenu)

            Button {
                AppHaptics.impact(.light)
                model.createPRError = nil
                model.createdPRURL = nil
                showingCreatePRSheet = true
            } label: {
                Label("Create PR…", systemImage: "arrow.triangle.pull")
            }
            .disabled(model.isCreatingPR)

            Divider()

            Button(role: .destructive) {
                AppHaptics.impact(.light)
                confirmingRemoveWorktree = true
            } label: {
                Label("Remove Worktree…", systemImage: "trash")
            }
            .disabled(model.isRemovingWorktree || model.isCommitting)
        } label: {
            HStack(spacing: 5) {
                if model.isRemovingWorktree {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "square.split.2x1")
                        .font(.caption2.weight(.semibold))
                }
                Text("Worktree")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(p3.calmMutedText)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(p3.warmIvory)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                palette.isDark
                    ? Color(red: 0x1C / 255.0, green: 0x21 / 255.0, blue: 0x29 / 255.0)
                    : Color.black.opacity(0.06),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(palette.borderSubtle, lineWidth: 1)
            )
        }
        .accessibilityLabel("Git worktree options")
    }

    private func cleanTreeWorktreeStrip(_ snapshot: GitRepoSnapshot) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                branchPill(snapshot.branch)
                worktreeHeaderMenu
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(cardSurface)

            Divider()
                .overlay(palette.hairline)
        }
    }

    private func partitionDiffSections(for lines: [GitDiffLine]) -> [DiffDisplaySection] {
        guard !lines.isEmpty else { return [] }
        var sections: [DiffDisplaySection] = []
        var currentHunkLine: GitDiffLine?
        var currentLines: [GitDiffLine] = []
        var currentStartID = lines[0].id

        for line in lines {
            let kind = AgentArtifactsHelper.classifyDiffLine(line.text)
            if kind == .hunk {
                if currentHunkLine != nil || !currentLines.isEmpty {
                    sections.append(
                        DiffDisplaySection(
                            id: currentStartID,
                            hunkLine: currentHunkLine,
                            normalizedHunkHeader: AgentArtifactsHelper.compactHunkContext(currentHunkLine?.text),
                            lines: currentLines
                        )
                    )
                }
                currentHunkLine = line
                currentLines = []
                currentStartID = line.id
            } else {
                currentLines.append(line)
            }
        }

        if currentHunkLine != nil || !currentLines.isEmpty {
            sections.append(
                DiffDisplaySection(
                    id: currentStartID,
                    hunkLine: currentHunkLine,
                    normalizedHunkHeader: AgentArtifactsHelper.compactHunkContext(currentHunkLine?.text),
                    lines: currentLines
                )
            )
        }

        return sections
    }

    private func openDiffCommentComposer(filePath: String, hunkHeader: String?) {
        let normalizedHunk = AgentArtifactsHelper.compactHunkContext(hunkHeader)
        let target = ArtifactDiffCommentTarget(filePath: filePath, hunkHeader: normalizedHunk)
        let hasExpandableCard = model.gitSnapshot?.diffs.contains(where: { $0.path == filePath }) == true
        let wasCollapsedCard = hasExpandableCard && !expandedDiffPaths.contains(filePath)

        withAnimation(.easeInOut(duration: 0.16)) {
            if diffCommentTarget == target && !wasCollapsedCard {
                isDiffCommentFocused = false
                diffCommentTarget = nil
            } else {
                if hasExpandableCard {
                    expandedDiffPaths.insert(filePath)
                }
                diffCommentTarget = target
                DispatchQueue.main.async {
                    isDiffCommentFocused = true
                }
            }
        }
    }

    private func inlineDiffCommentCard(_ target: ArtifactDiffCommentTarget) -> some View {
        let canSend = !diffCommentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let scopeSummary: String = {
            if let hunk = target.hunkHeader, !hunk.isEmpty {
                return "Regarding \(target.filePath) (\(hunk))"
            }
            return "Regarding \(target.filePath)"
        }()
        let inlineCardFill = palette.isDark
            ? Color(red: 0x17 / 255.0, green: 0x1B / 255.0, blue: 0x22 / 255.0)
            : p3.machinedGraphite

        return VStack(alignment: .leading, spacing: 9) {
            Text(scopeSummary)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(p3.calmMutedText)
                .lineLimit(1)
                .truncationMode(.middle)

            TextField(
                "Ask or comment on this diff… (e.g. Handle the nil case here)",
                text: $diffCommentText,
                axis: .vertical
            )
            .font(.subheadline)
            .foregroundStyle(p3.warmIvory)
            .tint(artifactsAccent)
            .lineLimit(2...5)
            .textInputAutocapitalization(.sentences)
            .submitLabel(.send)
            .focused($isDiffCommentFocused)
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                    return .ignored
                }
                guard press.modifiers.isEmpty || press.modifiers == [.command] else {
                    return .ignored
                }
                guard canSend else {
                    return .ignored
                }
                submitDiffComment()
                return .handled
            }

            HStack(spacing: 12) {
                Spacer(minLength: 0)

                Button("Cancel") {
                    AppHaptics.impact(.light)
                    isDiffCommentFocused = false
                    withAnimation(.easeInOut(duration: 0.16)) {
                        diffCommentTarget = nil
                        diffCommentText = ""
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(p3.calmMutedText)
                .buttonStyle(.plain)

                Button {
                    submitDiffComment()
                } label: {
                    Text("Send to Agent ↵")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.proBrandAmberButtonInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            artifactsAccent.opacity(canSend ? 1.0 : 0.42),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
                .accessibilityLabel("Send comment to agent")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            inlineCardFill,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(artifactsAccent.opacity(0.48), lineWidth: 1)
        )
        .shadow(color: .black.opacity(palette.isDark ? 0.28 : 0.06), radius: 8, x: 0, y: 3)
    }

    private func submitDiffComment() {
        guard let target = diffCommentTarget,
              let prompt = AgentArtifactsHelper.formatDiffCommentPrompt(
                  filePath: target.filePath,
                  hunkContext: target.hunkHeader,
                  comment: diffCommentText
              )
        else {
            return
        }

        AppHaptics.impact(.medium)
        isDiffCommentFocused = false
        withAnimation(.easeInOut(duration: 0.16)) {
            diffCommentTarget = nil
            diffCommentText = ""
        }

        AgentArtifactsHelper.postDraftPromptNotification(
            prompt: prompt,
            itemID: targetAgentItemID
        )
        onSendDraftPrompt?(prompt)

        if !isEmbeddedInspector {
            dismiss()
        } else {
            showCopyBanner("Sent to composer")
        }
    }

    private func diffCommentComposerBar(_ target: ArtifactDiffCommentTarget) -> some View {
        let canSend = !diffCommentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 0) {
            Divider()
                .overlay(artifactsAccent.opacity(0.32))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "text.bubble.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(artifactsAccent)

                    Text(target.filePath)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundStyle(p3.schematicBlue)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(p3.schematicBlue.opacity(palette.isDark ? 0.13 : 0.10), in: Capsule())

                    if let hunk = target.hunkHeader {
                        Text(hunk)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(p3.lavenderKeyword)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(p3.lavenderKeyword.opacity(palette.isDark ? 0.13 : 0.10), in: Capsule())
                    }

                    Spacer(minLength: 4)

                    Button {
                        AppHaptics.impact(.light)
                        isDiffCommentFocused = false
                        withAnimation(.easeInOut(duration: 0.16)) {
                            diffCommentTarget = nil
                            diffCommentText = ""
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(p3.calmMutedText)
                            .frame(width: 24, height: 24)
                            .background(
                                palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.06),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close diff comment composer")
                }

                TextField(
                    "Ask or comment on this diff… (e.g. Handle the nil case here)",
                    text: $diffCommentText,
                    axis: .vertical
                )
                .font(.subheadline)
                .foregroundStyle(p3.warmIvory)
                .tint(artifactsAccent)
                .lineLimit(2...5)
                .textInputAutocapitalization(.sentences)
                .submitLabel(.send)
                .focused($isDiffCommentFocused)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                        return .ignored
                    }
                    guard press.modifiers.isEmpty || press.modifiers == [.command] else {
                        return .ignored
                    }
                    guard canSend else {
                        return .ignored
                    }
                    submitDiffComment()
                    return .handled
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    recessedWellSurface,
                    in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                        .strokeBorder(
                            isDiffCommentFocused ? artifactsAccent.opacity(0.65) : p3.subtleCardBorder,
                            lineWidth: 1
                        )
                )

                HStack(spacing: 8) {
                    Spacer(minLength: 0)

                    Button("Cancel") {
                        AppHaptics.impact(.light)
                        isDiffCommentFocused = false
                        withAnimation(.easeInOut(duration: 0.16)) {
                            diffCommentTarget = nil
                            diffCommentText = ""
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(p3.calmMutedText)
                    .buttonStyle(.plain)

                    Button {
                        submitDiffComment()
                    } label: {
                        Label("Send to Agent", systemImage: "paperplane.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(canSend ? palette.proBrandAmberButtonInk : Color.secondary)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(artifactsAccent)
                    .foregroundStyle(canSend ? palette.proBrandAmberButtonInk : Color.secondary)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                }
            }
            .padding(12)
            .background(cardSurface)
        }
    }

    private func cleanTreePRBar(_ snapshot: GitRepoSnapshot) -> some View {
        VStack(spacing: 0) {
            Divider()
                .overlay(palette.hairline)

            HStack(spacing: 10) {
                Button {
                    AppHaptics.impact(.light)
                    model.createPRError = nil
                    model.createdPRURL = nil
                    showingCreatePRSheet = true
                } label: {
                    Label("Create PR from \(snapshot.branch.isEmpty ? "HEAD" : snapshot.branch)…", systemImage: "arrow.triangle.pull")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(artifactsAccent)
                .disabled(model.isCreatingPR)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(surfaceBackground)
        }
    }

    private var commitSheet: some View {
        let trimmed = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let totalCount = model.gitSnapshot?.files.count ?? 0
        let selectedCount = model.selectedDiffFileCount
        let branch = model.gitSnapshot?.branch.isEmpty == false ? (model.gitSnapshot?.branch ?? "HEAD") : "HEAD"
        let scopeDescription: String
        if selectedCount == totalCount {
            scopeDescription = "Stages all \(totalCount) changed \(totalCount == 1 ? "file" : "files") on \(branch)."
        } else {
            scopeDescription = "Stages \(selectedCount) of \(totalCount) selected files on \(branch)."
        }

        return NavigationStack {
            Form {
                Section {
                    TextField("Describe your changes…", text: $commitMessage, axis: .vertical)
                        .lineLimit(3...6)
                        .textInputAutocapitalization(.sentences)
                } header: {
                    Text("Commit Message")
                } footer: {
                    Text(scopeDescription)
                }

                Section {
                    Toggle("Push after commit", isOn: $pushAfterCommit)
                }

                if let error = model.commitError {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(palette.critical)
                    }
                }
            }
            .navigationTitle(pushAfterCommit ? "Commit & Push" : "Commit Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingCommitSheet = false }
                        .disabled(model.isCommitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            let ok = await model.commitChanges(
                                message: trimmed,
                                push: pushAfterCommit,
                                using: hostTarget
                            )
                            if ok {
                                AppHaptics.notify(.success)
                                commitMessage = ""
                                showingCommitSheet = false
                            }
                        }
                    } label: {
                        if model.isCommitting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text(pushAfterCommit ? "Commit & Push" : "Commit")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(trimmed.isEmpty || selectedCount == 0 || model.isCommitting)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var createPRSheet: some View {
        let trimmedTitle = prTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let snapshotBranch = model.gitSnapshot?.branch.isEmpty == false ? (model.gitSnapshot?.branch ?? "HEAD") : "HEAD"
        let preflightBranch = model.prPreflight?.branchName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let branch = (!preflightBranch.isEmpty && preflightBranch != "HEAD") ? preflightBranch : snapshotBranch
        let uncommittedCount = model.prPreflight?.uncommittedFileCount ?? (model.gitSnapshot?.files.count ?? 0)
        let ghUnavailable = model.prPreflight?.needsAgentFallback == true

        return NavigationStack {
            Form {
                if let urlString = model.createdPRURL {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Pull Request Created", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(p3.p31Mint)

                            Text(urlString)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)

                            HStack(spacing: 10) {
                                if let url = URL(string: urlString) {
                                    Button {
                                        openURL(url)
                                    } label: {
                                        Label("Open PR", systemImage: "safari")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(palette.proBrandAmberButtonInk)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .tint(artifactsAccent)
                                }

                                Button {
                                    copyText(urlString, feedback: "Copied PR URL")
                                } label: {
                                    Label("Copy URL", systemImage: "doc.on.doc")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(artifactsAccent)
                            }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text("GitHub PR")
                    }
                } else {
                    if uncommittedCount > 0 {
                        Section {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(artifactsAccent)
                                    .padding(.top, 1)

                                Text(
                                    "\(uncommittedCount) uncommitted \(uncommittedCount == 1 ? "file" : "files") in the working tree won't be included in this PR. Commit your changes first if they belong in this pull request."
                                )
                                .font(.caption)
                                .foregroundStyle(.primary)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if let preflight = model.prPreflight, preflight.needsAgentFallback {
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "terminal.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(artifactsAccent)

                                    Text(
                                        !preflight.isGhInstalled
                                            ? "GitHub CLI (gh) was not found on this host."
                                            : "GitHub CLI (gh) is not authenticated on this host (gh auth status failed)."
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }

                                Button {
                                    askAgentToPushAndCreatePR(branch: branch, uncommittedCount: uncommittedCount)
                                } label: {
                                    Label("Ask Agent to Push & Create PR", systemImage: "sparkles")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(palette.proBrandAmberButtonInk)
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .tint(artifactsAccent)
                            }
                            .padding(.vertical, 2)
                        } header: {
                            Text("GitHub CLI Pre-Flight")
                        }
                    }

                    Section {
                        TextField("Pull request title…", text: $prTitle)
                            .textInputAutocapitalization(.sentences)
                            .disabled(model.isCreatingPR)

                        TextField("Description (optional)…", text: $prBody, axis: .vertical)
                            .lineLimit(4...8)
                            .textInputAutocapitalization(.sentences)
                            .disabled(model.isCreatingPR)
                    } header: {
                        HStack(spacing: 6) {
                            Text("Pull Request Details")
                            if model.isCheckingPRPreflight {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                        }
                    } footer: {
                        Text(
                            prPushBranchFirst
                                ? "Runs git push -u origin HEAD && gh pr create on branch \(branch)."
                                : "Runs gh pr create on branch \(branch)."
                        )
                    }

                    Section {
                        Toggle("Push current branch to origin", isOn: $prPushBranchFirst)
                            .disabled(model.isCreatingPR)

                        Toggle("Create as Draft PR", isOn: $prIsDraft)
                            .disabled(model.isCreatingPR)
                    }
                }

                if let error = model.createPRError {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(palette.critical)

                            if !ghUnavailable {
                                Button {
                                    askAgentToPushAndCreatePR(branch: branch, uncommittedCount: uncommittedCount)
                                } label: {
                                    Label("Ask Agent to Push & Create PR", systemImage: "sparkles")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(artifactsAccent)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Create Pull Request")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                await model.loadPRPreflight(using: hostTarget)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.createdPRURL != nil ? "Done" : "Cancel") {
                        if model.createdPRURL != nil {
                            prTitle = ""
                            prBody = ""
                            prIsDraft = false
                            prPushBranchFirst = true
                        }
                        showingCreatePRSheet = false
                    }
                    .disabled(model.isCreatingPR)
                }
                if model.createdPRURL == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            Task {
                                let url = await model.createPullRequest(
                                    title: trimmedTitle,
                                    body: prBody,
                                    isDraft: prIsDraft,
                                    pushBranchFirst: prPushBranchFirst,
                                    using: hostTarget
                                )
                                if url != nil {
                                    AppHaptics.notify(.success)
                                }
                            }
                        } label: {
                            if model.isCreatingPR {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text(prIsDraft ? "Create Draft" : "Create PR")
                                    .fontWeight(.semibold)
                            }
                        }
                        .disabled(trimmedTitle.isEmpty || model.isCreatingPR || ghUnavailable)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func askAgentToPushAndCreatePR(branch: String, uncommittedCount: Int) {
        let prompt = AgentArtifactsHelper.formatCreatePRFallbackPrompt(
            branch: branch,
            title: prTitle,
            body: prBody,
            isDraft: prIsDraft,
            uncommittedFileCount: uncommittedCount
        )
        AppHaptics.impact(.medium)
        AgentArtifactsHelper.postDraftPromptNotification(
            prompt: prompt,
            itemID: targetAgentItemID
        )
        onSendDraftPrompt?(prompt)
        showingCreatePRSheet = false
        if !isEmbeddedInspector {
            dismiss()
        } else {
            showCopyBanner("Sent PR request to composer")
        }
    }

    // MARK: - 2. Plans Tab

    private var plansTabView: some View {
        Group {
            if let selectedPlan = model.selectedPlan {
                planDetailView(selectedPlan)
            } else if model.isLoadingPlans && model.plans.isEmpty {
                loadingPlaceholder("Finding Markdown plans & docs…")
            } else if let error = model.plansError, model.plans.isEmpty {
                errorPlaceholder(title: "Could Not Scan Plans", message: error) {
                    Task { await model.loadPlans(using: hostTarget) }
                }
            } else if model.plans.isEmpty {
                ContentUnavailableView {
                    Label("No Plans or Artifacts Found", systemImage: "doc.richtext")
                } description: {
                    Text(
                        model.includeAllProjectsBrainArtifacts || AgentArtifactsHelper.isHomeDirectoryPath(model.workingDirectory)
                            ? "Agent artifacts, Claude plans, and Markdown files like PLAN.md, task.md, AGENTS.md, or docs/*.md in \(model.workingDirectory) appear here."
                            : "No project-scoped artifacts or Markdown docs found in \(model.workingDirectory) yet."
                    )
                } actions: {
                    HStack(spacing: 8) {
                        if !AgentArtifactsHelper.isHomeDirectoryPath(model.workingDirectory) {
                            projectArtifactsScopeChip
                        }
                        newPlanDocMenu(prominent: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let filteredPlans = AgentArtifactsHelper.filterPlans(model.plans, query: plansFilterText)
                let isFiltering = !plansFilterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                ScrollView {
                    LazyVStack(spacing: 8) {
                        artifactsFilterBar(
                            placeholder: "Filter plans…",
                            text: $plansFilterText,
                            accessibilityLabel: "Filter plans"
                        )

                        HStack(spacing: 8) {
                            Text(
                                isFiltering
                                    ? "\(filteredPlans.count) of \(model.plans.count) documents"
                                    : "\(model.plans.count) \(model.plans.count == 1 ? "document" : "documents")"
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                            Spacer(minLength: 4)

                            if !AgentArtifactsHelper.isHomeDirectoryPath(model.workingDirectory) {
                                projectArtifactsScopeChip
                            }

                            newPlanDocMenu(prominent: false)
                        }
                        .padding(.horizontal, 4)
                        .padding(.bottom, 2)

                        if let error = model.savePlanError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(palette.critical)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                        }

                        if filteredPlans.isEmpty {
                            filterEmptyState(query: plansFilterText, itemLabel: "plans") {
                                plansFilterText = ""
                            }
                        } else {
                            ForEach(filteredPlans) { plan in
                                planRowButton(plan)
                            }
                        }
                    }
                    .padding(12)
                }
                .refreshable {
                    await model.loadPlans(using: hostTarget)
                }
            }
        }
    }

    private func planRowButton(_ plan: ArtifactPlanDocument) -> some View {
        let usesPlanVectorMark = (plan.source == .workspace && !plan.isAgentRulesFile && plan.isKeyPlan)
            || plan.source == .claudePlans
        let iconAssetName: String? = usesPlanVectorMark
            ? AgentCustomIcons.artifactAssetName(for: .plan)
            : nil
        let iconSymbol: String = {
            switch plan.source {
            case .antigravityBrain:
                return "sparkles"
            case .claudePlans:
                return "doc.richtext.fill"
            case .workspace:
                if plan.isAgentRulesFile {
                    return "doc.badge.gearshape.fill"
                }
                return plan.isKeyPlan ? "doc.richtext.fill" : "doc.text"
            }
        }()
        let iconTint: Color = {
            switch plan.source {
            case .antigravityBrain:
                return plan.isCurrentSession ? p3.p31Mint : p3.lavenderKeyword
            case .claudePlans:
                return p3.p3Phosphor
            case .workspace:
                if plan.isKeyPlan {
                    return artifactsAccent
                }
                return p3.mutedSlate
            }
        }()
        let borderColor: Color = {
            switch plan.source {
            case .antigravityBrain:
                return plan.isCurrentSession ? p3.p31Mint.opacity(0.42) : p3.lavenderKeyword.opacity(0.32)
            case .claudePlans:
                return p3.p3Phosphor.opacity(0.32)
            case .workspace:
                return palette.borderSubtle
            }
        }()

        return Button {
            AppHaptics.impact(.light)
            isEditingPlan = false
            showPlanSavedBadge = false
            Task { await model.openPlan(plan, using: hostTarget) }
        } label: {
            HStack(spacing: 10) {
                AgentBadgeImageView(
                    assetName: iconAssetName,
                    fallbackSymbol: iconSymbol,
                    tint: iconTint,
                    size: ProSquircleIcon.Size.compact.rawValue,
                    isDark: palette.isDark
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(plan.fileName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        planSourceBadge(for: plan)
                    }

                    HStack(spacing: 6) {
                        Text(plan.displaySubtitle)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if !plan.formattedSize.isEmpty {
                            Text("· \(plan.formattedSize)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(cardSurface, in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func planSourceBadge(for plan: ArtifactPlanDocument) -> some View {
        switch plan.source {
        case .antigravityBrain:
            if plan.isCurrentSession {
                Text("This Session")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(p3.p31Mint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(palette.pillFill(for: p3.p31Mint), in: Capsule())
            } else {
                Text("Artifact")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(p3.lavenderKeyword)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(palette.pillFill(for: p3.lavenderKeyword), in: Capsule())
            }
        case .claudePlans:
            Text("Claude Plan")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(p3.p3Phosphor)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(palette.pillFill(for: p3.p3Phosphor), in: Capsule())
        case .workspace:
            if plan.isAgentRulesFile {
                Text("Rules")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(p3.calmMutedText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(palette.pillFill(for: p3.mutedSlate), in: Capsule())
            } else if plan.isKeyPlan {
                Text("Plan")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(artifactsAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(palette.pillFill(for: artifactsAccent), in: Capsule())
            }
        }
    }

    private var projectArtifactsScopeChip: some View {
        let showingAll = model.includeAllProjectsBrainArtifacts
        return Button {
            AppHaptics.impact(.light)
            model.includeAllProjectsBrainArtifacts.toggle()
            Task {
                await model.loadPlans(using: hostTarget)
                await model.loadFiles(using: hostTarget)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: showingAll ? "globe" : "folder")
                    .font(.system(size: 10, weight: .semibold))
                Text(showingAll ? "All Projects" : "This Project")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(showingAll ? p3.p3Phosphor : p3.calmMutedText)
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(
                showingAll ? palette.pillFill(for: p3.p3Phosphor) : cardSurface,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        showingAll ? p3.p3Phosphor.opacity(0.45) : palette.borderSubtle,
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(model.isLoadingPlans)
        .accessibilityLabel(showingAll ? "Showing artifacts from all projects. Tap to scope to this project." : "Showing artifacts for this project only. Tap to show all projects.")
    }

    private func newPlanDocMenu(prominent: Bool) -> some View {
        let options = AgentArtifactsHelper.newDocumentOptions(
            for: model.agentSlug,
            existingPlans: model.plans
        )
        return Menu {
            ForEach(options) { option in
                Button {
                    AppHaptics.impact(.light)
                    Task {
                        await createOrOpenPlanDocument(filename: option.filename)
                    }
                } label: {
                    Label(option.title, systemImage: option.symbolName)
                }
            }

            Divider()

            Button {
                AppHaptics.impact(.light)
                customMarkdownFilename = ""
                showingCustomMarkdownAlert = true
            } label: {
                Label("Custom Markdown File…", systemImage: "doc.badge.plus")
            }
        } label: {
            if model.isCreatingRulesFile {
                ProgressView()
                    .controlSize(.small)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.caption2.weight(.bold))
                    Text("New Plan / Doc")
                        .font(.caption.weight(.semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                }
                .foregroundStyle(prominent ? palette.proBrandAmberButtonInk : p3.warmIvory)
                .padding(.horizontal, prominent ? 12 : 9)
                .padding(.vertical, prominent ? 7 : 4.5)
                .background(
                    prominent ? p3.p3Phosphor : cardSurface,
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(prominent ? .clear : palette.borderSubtle, lineWidth: 0.75)
                )
            }
        }
        .disabled(model.isCreatingRulesFile)
        .accessibilityLabel("Create new plan or document")
    }

    private func createOrOpenPlanDocument(filename: String) async {
        guard let _ = await model.createDefaultRulesFile(
            filename: filename,
            using: hostTarget
        ) else {
            return
        }
        showPlanSavedBadge = false
        if let notice = model.openedExistingPlanNotice {
            isEditingPlan = false
            planDraftContent = model.selectedPlanContent ?? ""
            showCopyBanner(notice)
        } else {
            AppHaptics.notify(.success)
            planDraftContent = model.selectedPlanContent ?? ""
            isEditingPlan = !model.isSelectedPlanTruncated
        }
    }

    private func planDetailView(_ plan: ArtifactPlanDocument) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    AppHaptics.impact(.light)
                    isEditingPlan = false
                    planDraftContent = ""
                    showPlanSavedBadge = false
                    model.savePlanError = nil
                    model.selectedPlan = nil
                    model.selectedPlanContent = nil
                    model.isSelectedPlanTruncated = false
                    model.planContentError = nil
                } label: {
                    Label("Plans", systemImage: "chevron.left")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isSavingPlan)

                Text(plan.relativePath)
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if showPlanSavedBadge {
                    Label("Saved", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(p3.p31Mint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.pillFill(for: p3.p31Mint), in: Capsule())
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }

                Spacer(minLength: 4)

                Button {
                    AppHaptics.impact(.light)
                    if isEditingPlan {
                        isEditingPlan = false
                    } else if !model.isSelectedPlanTruncated {
                        planDraftContent = model.selectedPlanContent ?? ""
                        model.savePlanError = nil
                        isEditingPlan = true
                    }
                } label: {
                    Label(isEditingPlan ? "Preview" : "Edit", systemImage: isEditingPlan ? "eye" : "pencil")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(p3.p3Phosphor)
                .disabled(
                    model.selectedPlanContent == nil
                        || model.isLoadingPlanContent
                        || model.isSavingPlan
                        || (model.isSelectedPlanTruncated && !isEditingPlan)
                )

                Button {
                    if let content = isEditingPlan ? planDraftContent : model.selectedPlanContent {
                        copyText(content, feedback: "Copied \(plan.fileName)")
                    }
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(artifactsAccent)
                .disabled(model.selectedPlanContent == nil)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .animation(.easeInOut(duration: 0.16), value: showPlanSavedBadge)

            Divider()
                .overlay(palette.hairline)

            if model.isSelectedPlanTruncated && !model.isLoadingPlanContent && model.planContentError == nil {
                truncationNoticeBanner
            }

            if model.isLoadingPlanContent {
                loadingPlaceholder("Loading \(plan.fileName)…")
            } else if let error = model.planContentError {
                errorPlaceholder(title: "Could Not Read Document", message: error) {
                    Task { await model.openPlan(plan, using: hostTarget) }
                }
            } else if isEditingPlan && !model.isSelectedPlanTruncated {
                VStack(spacing: 0) {
                    TextEditor(text: $planDraftContent)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(p3.warmIvory)
                        .scrollContentBackground(.hidden)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            recessedWellSurface,
                            in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                                .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                        )
                        .padding(12)
                        .disabled(model.isSavingPlan)

                    if let saveError = model.savePlanError {
                        Text(saveError)
                            .font(.caption)
                            .foregroundStyle(palette.critical)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 8)
                    }

                    Divider()
                        .overlay(palette.hairline)

                    HStack(spacing: 10) {
                        Button("Cancel") {
                            AppHaptics.impact(.light)
                            planDraftContent = model.selectedPlanContent ?? ""
                            model.savePlanError = nil
                            isEditingPlan = false
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.isSavingPlan)

                        Spacer(minLength: 8)

                        Button {
                            AppHaptics.impact(.light)
                            let draftToSave = planDraftContent
                            Task {
                                let ok = await model.savePlan(plan, content: draftToSave, using: hostTarget)
                                if ok {
                                    AppHaptics.notify(.success)
                                    isEditingPlan = false
                                    showSavedBadgeBriefly()
                                }
                            }
                        } label: {
                            if model.isSavingPlan {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(palette.proBrandAmberButtonInk)
                                    .frame(minWidth: 52)
                            } else {
                                Label("Save", systemImage: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.proBrandAmberButtonInk)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(artifactsAccent)
                        .disabled(model.isSavingPlan || model.isSelectedPlanTruncated)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(surfaceBackground)
                }
            } else if let content = model.selectedPlanContent {
                ScrollView {
                    ArtifactMarkdownRenderer(markdown: content, palette: palette, cardSurface: cardSurface)
                        .padding(14)
                }
            }
        }
    }

    // MARK: - 3. Files Tab

    private var filesTabView: some View {
        Group {
            if let selectedFile = model.selectedFile {
                fileDetailView(selectedFile)
            } else if model.isLoadingFiles && model.files.isEmpty {
                loadingPlaceholder("Listing recent files…")
            } else if let error = model.filesError, model.files.isEmpty {
                errorPlaceholder(title: "Could Not List Files", message: error) {
                    Task { await model.loadFiles(using: hostTarget) }
                }
            } else if model.files.isEmpty {
                emptyPlaceholder(
                    symbol: "doc.text",
                    title: "No Recent Files",
                    message: "Recently modified files in \(model.workingDirectory) appear here."
                )
            } else {
                let filteredFiles = AgentArtifactsHelper.filterFiles(model.files, query: filesFilterText)
                let isFiltering = !filesFilterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                ScrollView {
                    LazyVStack(spacing: 8) {
                        artifactsFilterBar(
                            placeholder: "Filter files…",
                            text: $filesFilterText,
                            accessibilityLabel: "Filter files"
                        )

                        if isFiltering {
                            HStack {
                                Text("\(filteredFiles.count) of \(model.files.count) files")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 4)
                        }

                        if filteredFiles.isEmpty {
                            filterEmptyState(query: filesFilterText, itemLabel: "files") {
                                filesFilterText = ""
                            }
                        } else {
                            ForEach(filteredFiles) { file in
                                Button {
                                    AppHaptics.impact(.light)
                                    Task { await model.openFile(file, using: hostTarget) }
                                } label: {
                                    HStack(spacing: 10) {
                                        if let badge = file.gitStatusBadge {
                                            statusBadge(badge)
                                        } else if file.isImage {
                                            imageIconBadge
                                        } else {
                                            Image(systemName: "doc.text")
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                                .frame(width: 26)
                                        }

                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 5) {
                                                Text(file.fileName)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)

                                                if file.source == .antigravityBrain {
                                                    let badgeTint = file.isCurrentSession ? p3.p31Mint : p3.lavenderKeyword
                                                    Text(file.isCurrentSession ? "This Session" : "Artifact")
                                                        .font(.system(size: 10, weight: .bold))
                                                        .foregroundStyle(badgeTint)
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 1.5)
                                                        .background(palette.pillFill(for: badgeTint), in: Capsule())
                                                } else if file.isImage && file.gitStatusBadge != nil {
                                                    Image(systemName: "photo")
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(artifactsAccent)
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 2)
                                                        .background(palette.pillFill(for: artifactsAccent), in: Capsule())
                                                }
                                            }

                                            Text(file.displaySubtitle)
                                                .font(.system(.caption2, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }

                                        Spacer(minLength: 6)

                                        if !file.formattedSize.isEmpty {
                                            Text(file.formattedSize)
                                                .font(.system(.caption2, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }

                                        Image(systemName: "chevron.right")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(cardSurface, in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                                            .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(12)
                }
                .refreshable {
                    await model.loadFiles(using: hostTarget)
                }
            }
        }
    }

    private func fileDetailView(_ file: ArtifactModifiedFile) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    AppHaptics.impact(.light)
                    model.selectedFile = nil
                    model.selectedFileContent = nil
                    model.isSelectedFileTruncated = false
                    model.selectedFileImageData = nil
                    model.selectedFileImage = nil
                    model.fileContentError = nil
                } label: {
                    Label("Files", systemImage: "chevron.left")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Text(file.relativePath)
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if file.isImage {
                    Button {
                        if let image = model.selectedFileImage {
                            copyImage(image, feedback: "Copied image")
                        }
                    } label: {
                        Label("Copy Image", systemImage: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(artifactsAccent)
                    .disabled(model.selectedFileImage == nil)
                } else {
                    Button {
                        if let content = model.selectedFileContent {
                            copyText(content, feedback: "Copied \(file.fileName)")
                        }
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(artifactsAccent)
                    .disabled(model.selectedFileContent == nil)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()
                .overlay(palette.hairline)

            if model.isSelectedFileTruncated && !file.isImage && !model.isLoadingFileContent && model.fileContentError == nil {
                truncationNoticeBanner
            }

            if model.isLoadingFileContent {
                loadingPlaceholder("Loading \(file.fileName)…")
            } else if let error = model.fileContentError {
                errorPlaceholder(title: file.isImage ? "Could Not Load Image" : "Could Not Read File", message: error) {
                    Task { await model.openFile(file, using: hostTarget) }
                }
            } else if let image = model.selectedFileImage {
                let pixelWidth = Int((image.size.width * image.scale).rounded())
                let pixelHeight = Int((image.size.height * image.scale).rounded())
                let byteCount = model.selectedFileImageData?.count ?? file.sizeBytes
                let sizeLabel = AgentArtifactsHelper.formatByteCount(byteCount)

                ScrollView {
                    VStack(spacing: 12) {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 420)
                            .padding(14)
                            .background(
                                recessedWellSurface,
                                in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                                    .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                            )

                        HStack(spacing: 8) {
                            Label("\(pixelWidth) × \(pixelHeight) px", systemImage: "photo")
                                .font(.system(.caption, design: .monospaced).weight(.medium))
                                .foregroundStyle(.secondary)

                            if !sizeLabel.isEmpty {
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                Text(sizeLabel)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()
                        }
                        .padding(.horizontal, 4)
                    }
                    .padding(12)
                }
            } else if let content = model.selectedFileContent {
                let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            HStack(alignment: .top, spacing: 10) {
                                Text("\(index + 1)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .frame(minWidth: 28, alignment: .trailing)

                                Text(line.isEmpty ? " " : String(line))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                            .padding(.horizontal, 10)
                        }
                    }
                    .padding(.vertical, 10)
                }
            }
        }
    }

    private var truncationNoticeBanner: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(artifactsAccent)

                Text("Showing first 128 KB — editing disabled to prevent file truncation")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(cardSurface)

            Divider()
                .overlay(palette.hairline)
        }
    }

    private func artifactsFilterBar(
        placeholder: String,
        text: Binding<String>,
        accessibilityLabel: String
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption.weight(.medium))
                .foregroundStyle(p3.calmMutedText)

            TextField(placeholder, text: text)
                .font(.caption)
                .foregroundStyle(p3.warmIvory)
                .tint(artifactsAccent)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityLabel(accessibilityLabel)

            if !text.wrappedValue.isEmpty {
                Button {
                    AppHaptics.impact(.light)
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(p3.calmMutedText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            recessedWellSurface,
            in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                .strokeBorder(p3.subtleCardBorder, lineWidth: 0.75)
        )
    }

    private func filterEmptyState(
        query: String,
        itemLabel: String,
        onClear: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 8) {
            Text("No \(itemLabel) matching “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button("Clear Filter") {
                AppHaptics.impact(.light)
                onClear()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(artifactsAccent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    // MARK: - 4. Preview Tab

    private var parsedCustomPreviewPort: Int? {
        let trimmed = customPreviewPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(trimmed), port > 0 else { return nil }
        return Int(port)
    }

    private var previewTabView: some View {
        Group {
            if model.isLoadingPreview && model.devServers.isEmpty && model.otherListeningPorts.isEmpty {
                loadingPlaceholder("Scanning listening dev servers…")
            } else if let error = model.previewError, model.devServers.isEmpty && model.otherListeningPorts.isEmpty {
                errorPlaceholder(title: "Could Not Scan Ports", message: error) {
                    Task { await model.loadPreview(using: hostTarget) }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if model.devServers.isEmpty {
                            noActiveDevServersCard
                        } else {
                            ForEach(model.devServers) { server in
                                devServerCard(server)
                            }
                        }

                        customPreviewPortCard

                        if !model.otherListeningPorts.isEmpty {
                            DisclosureGroup(isExpanded: $isOtherPortsExpanded) {
                                LazyVStack(spacing: 8) {
                                    ForEach(model.otherListeningPorts) { otherPort in
                                        devServerCard(otherPort)
                                    }
                                }
                                .padding(.top, 8)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "network")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(p3.calmMutedText)
                                    Text("Other Listening Ports (\(model.otherListeningPorts.count))")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tint(p3.calmMutedText)
                            .padding(12)
                            .background(
                                cardSurface,
                                in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                            )
                        }
                    }
                    .padding(12)
                }
                .refreshable {
                    await model.loadPreview(using: hostTarget)
                }
            }
        }
    }

    private var noActiveDevServersCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "safari")
                .font(.title2.weight(.medium))
                .foregroundStyle(p3.calmMutedText)

            Text("No Active Dev Servers")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)

            Text(
                "Listening local dev servers (e.g. Vite :5173, Next.js :3000, FastAPI :8000, preview :4173) auto-appear here when running on \(host.label.isEmpty ? host.hostname : host.label)."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
        )
    }

    private var customPreviewPortCard: some View {
        let customPort = parsedCustomPreviewPort
        let isForwardingCustom = customPort != nil && forwardingPort == customPort

        return VStack(alignment: .leading, spacing: 8) {
            Label("Custom Port…", systemImage: "arrow.left.arrow.right.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                TextField("Port (e.g. 3000)", text: $customPreviewPortText)
                    .keyboardType(.numberPad)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(p3.warmIvory)
                    .tint(artifactsAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        recessedWellSurface,
                        in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                            .strokeBorder(p3.subtleCardBorder, lineWidth: 0.75)
                    )

                Button {
                    guard let port = customPort else { return }
                    AppHaptics.impact(.light)
                    let target = DetectedDevServer(
                        port: port,
                        processName: "Custom Port",
                        address: "127.0.0.1",
                        isLikelyDevServer: true
                    )
                    Task { await openPreview(for: target) }
                } label: {
                    if isForwardingCustom {
                        ProgressView()
                            .controlSize(.small)
                            .tint(palette.proBrandAmberButtonInk)
                    } else {
                        Label("Open", systemImage: "safari")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(customPort == nil ? Color.secondary : palette.proBrandAmberButtonInk)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(artifactsAccent)
                .disabled(customPort == nil || forwardingPort != nil)
            }
        }
        .padding(12)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
        )
    }

    private func devServerCard(_ server: DetectedDevServer) -> some View {
        let accent = server.isLikelyDevServer ? artifactsAccent : palette.neutral
        let isForwarding = forwardingPort == server.port
        let portString = String(server.port)

        return HStack(spacing: 12) {
            ProSquircleIcon(
                symbolName: server.isLikelyDevServer ? "safari.fill" : "network",
                tint: accent,
                size: .row,
                emphasis: server.isLikelyDevServer ? .selected : .standard,
                theme: theme,
                statusLED: server.isLikelyDevServer ? palette.healthy : nil
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(server.processName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(":\(portString)")
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.pillFill(for: accent), in: Capsule())
                }

                Text(server.urlString)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                AppHaptics.impact(.light)
                Task { await openPreview(for: server) }
            } label: {
                if isForwarding {
                    ProgressView()
                        .controlSize(.small)
                        .tint(palette.proBrandAmberButtonInk)
                } else {
                    Label("Open Preview", systemImage: "safari")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.proBrandAmberButtonInk)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(artifactsAccent)
            .disabled(forwardingPort != nil)
        }
        .padding(12)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
        )
        .contextMenu {
            Button("Open Preview", systemImage: "safari") {
                Task { await openPreview(for: server) }
            }
            Button("Copy URL", systemImage: "doc.on.doc") {
                copyText(server.urlString, feedback: "Copied URL")
            }
            Button("Copy SSH Tunnel Command", systemImage: "terminal") {
                let userPrefix = host.username.isEmpty ? "" : "\(host.username)@"
                let cmd = "ssh -L \(portString):127.0.0.1:\(portString) \(userPrefix)\(host.hostname)"
                copyText(cmd, feedback: "Copied tunnel command")
            }
        }
    }

    // MARK: - Actions

    private func refreshAll() async {
        await model.refreshAll(using: hostTarget)
        if expandedDiffPaths.isEmpty, let firstPath = model.gitSnapshot?.diffs.first?.path {
            expandedDiffPaths.insert(firstPath)
        }
        if let queuedPath = pendingFocusFilePath {
            pendingFocusFilePath = nil
            await applyFocusFilePath(queuedPath)
        }
    }

    /// Deep-links to `rawPath` across external artifacts, Diffs, Plans, or Files without waiting for full discovery.
    private func applyFocusFilePath(_ rawPath: String, allowDirectFallback: Bool = true) async {
        let normalized = AgentArtifactsHelper.normalizeFocusPath(rawPath, workingDirectory: model.workingDirectory)
        guard !normalized.isEmpty else { return }
        userDidSelectTab = true

        // 1. Direct external artifact paths (~/.gemini/.../brain/..., ~/.claude/plans/...) open immediately.
        if let externalSource = AgentArtifactsHelper.externalSource(for: normalized) {
            let lower = normalized.lowercased()
            if lower.hasSuffix(".md") || lower.hasSuffix(".markdown") {
                let matchedPlan = AgentArtifactsHelper.matchingPlan(forNormalizedPath: normalized, in: model.plans)
                let doc = matchedPlan ?? (allowDirectFallback ? AgentArtifactsHelper.directExternalPlanDocument(
                    forNormalizedPath: normalized,
                    agentSlug: model.agentSlug,
                    preferredBrainConversationIDs: model.preferredBrainConversationIDs
                ) : nil)
                if let doc {
                    isEditingPlan = false
                    showPlanSavedBadge = false
                    withAnimation(.easeInOut(duration: 0.16)) {
                        model.selectedTab = .plans
                    }
                    await model.openPlan(doc, using: hostTarget)
                }
                return
            }

            let normalizedPreferred = Set(model.preferredBrainConversationIDs.map { $0.lowercased() })
            let isCurrentSession = AgentArtifactsHelper.brainConversationID(for: normalized)
                .map { normalizedPreferred.contains($0.lowercased()) } ?? false
            let targetFile = AgentArtifactsHelper.matchingFile(forNormalizedPath: normalized, in: model.files)
                ?? (allowDirectFallback ? ArtifactModifiedFile(
                    relativePath: normalized,
                    fileName: (normalized as NSString).lastPathComponent,
                    sizeBytes: 0,
                    gitStatusBadge: nil,
                    modifiedEpoch: 0,
                    source: externalSource,
                    externalAbsolutePath: normalized,
                    isCurrentSession: isCurrentSession
                ) : nil)
            if let targetFile {
                withAnimation(.easeInOut(duration: 0.16)) {
                    model.selectedTab = .files
                }
                await model.openFile(targetFile, using: hostTarget)
            }
            return
        }

        // 2. Changed files in Git diffs (when diff snapshot is already populated).
        let slashSuffix = "/\(normalized)"
        if let matchingDiff = model.gitSnapshot?.diffs.first(where: {
            $0.path == normalized || $0.path.hasSuffix(slashSuffix)
        }) {
            withAnimation(.easeInOut(duration: 0.16)) {
                model.selectedTab = .diffs
                expandedDiffPaths.insert(matchingDiff.path)
            }
            focusedDiffScrollTarget = matchingDiff.path
            return
        }

        if let matchingChangedFile = model.gitSnapshot?.files.first(where: {
            $0.path == normalized || $0.path.hasSuffix(slashSuffix)
        }) {
            withAnimation(.easeInOut(duration: 0.16)) {
                model.selectedTab = .diffs
                expandedDiffPaths.insert(matchingChangedFile.path)
            }
            focusedDiffScrollTarget = matchingChangedFile.path
            return
        }

        // 3. Discovered plans (exact -> suffix -> filename match).
        if let matchingPlan = AgentArtifactsHelper.matchingPlan(forNormalizedPath: normalized, in: model.plans) {
            isEditingPlan = false
            showPlanSavedBadge = false
            withAnimation(.easeInOut(duration: 0.16)) {
                model.selectedTab = .plans
            }
            await model.openPlan(matchingPlan, using: hostTarget)
            return
        }

        // 4. Direct workspace markdown/rules document before discovery finishes.
        let lower = normalized.lowercased()
        let fileName = (normalized as NSString).lastPathComponent
        if allowDirectFallback,
           (lower.hasSuffix(".md") || lower.hasSuffix(".markdown") || AgentArtifactsHelper.isAgentRulesFileName(fileName)),
           GitDiffHelper.isSafeRelativePath(normalized)
        {
            let doc = ArtifactPlanDocument(
                relativePath: normalized,
                fileName: fileName,
                priorityRank: AgentArtifactsHelper.planPriorityRank(
                    relativePath: normalized,
                    fileName: fileName,
                    source: .workspace,
                    agentSlug: model.agentSlug
                ),
                modifiedEpoch: 0,
                sizeBytes: 0,
                source: .workspace,
                externalAbsolutePath: nil
            )
            isEditingPlan = false
            showPlanSavedBadge = false
            withAnimation(.easeInOut(duration: 0.16)) {
                model.selectedTab = .plans
            }
            await model.openPlan(doc, using: hostTarget)
            return
        }

        // 5. Discovered or direct workspace file.
        if let matchedFile = AgentArtifactsHelper.matchingFile(forNormalizedPath: normalized, in: model.files) {
            withAnimation(.easeInOut(duration: 0.16)) {
                model.selectedTab = .files
            }
            await model.openFile(matchedFile, using: hostTarget)
            return
        }

        if allowDirectFallback {
            let targetFile = ArtifactModifiedFile(
                relativePath: normalized,
                fileName: fileName,
                sizeBytes: 0,
                gitStatusBadge: nil,
                modifiedEpoch: 0
            )
            withAnimation(.easeInOut(duration: 0.16)) {
                model.selectedTab = .files
            }
            await model.openFile(targetFile, using: hostTarget)
        }
    }

    private func showSavedBadgeBriefly() {
        showPlanSavedBadge = true
        planSavedResetTask?.cancel()
        planSavedResetTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            showPlanSavedBadge = false
        }
    }

    private func openPreview(for server: DetectedDevServer) async {
        guard let port16 = UInt16(exactly: server.port), port16 > 0 else { return }
        let portString = String(server.port)

        // If we have an active SSHConnection, reuse an existing local forward or create an ephemeral -L tunnel.
        if let connection = activeSSHConnection {
            forwardingPort = server.port
            defer { forwardingPort = nil }
            do {
                let activeForwards = await connection.activePortForwards()
                let boundLocalPort: UInt16
                if let existing = AgentArtifactsHelper.matchingActiveLocalForward(
                    forRemotePort: port16,
                    in: activeForwards
                ) {
                    boundLocalPort = existing.boundLocalPort
                } else {
                    let remoteHost = server.address == "::1" ? "::1" : "127.0.0.1"
                    let rule = PortForwardRule(
                        name: "\(server.processName) :\(portString)",
                        localPort: 0,
                        remoteHost: remoteHost,
                        remotePort: port16
                    )
                    let active = try await connection.startLocalForward(rule)
                    ownedForwardIDs.insert(active.id)
                    boundLocalPort = active.boundLocalPort
                }

                if let url = URL(string: "http://127.0.0.1:\(String(boundLocalPort))") {
                    presentPreviewURL(url)
                }
                return
            } catch {
                previewActionError = error.localizedDescription
                return
            }
        }

        // Detached mode (no LiveSession): open directly if localhost or reachable host URL.
        let isLocalHost = ["127.0.0.1", "localhost", "::1"].contains(host.hostname.lowercased())
        let targetURLString = isLocalHost ? server.urlString : "http://\(host.hostname):\(portString)"
        if let url = URL(string: targetURLString) {
            presentPreviewURL(url)
        }
    }

    private func presentPreviewURL(_ url: URL) {
        if let onOpenPreviewURL {
            onOpenPreviewURL(url)
            return
        }
#if targetEnvironment(macCatalyst)
        openURL(url)
#else
        previewTarget = PreviewSheetTarget(url: url)
#endif
    }

    private func copyText(_ text: String, feedback: String) {
        UIPasteboard.general.string = text
        showCopyBanner(feedback)
    }

    private func copyImage(_ image: UIImage, feedback: String) {
        UIPasteboard.general.image = image
        showCopyBanner(feedback)
    }

    private func showCopyBanner(_ feedback: String) {
        AppHaptics.notify(.success)
        copiedBanner = feedback
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            copiedBanner = nil
        }
    }

    private var imageIconBadge: some View {
        Image(systemName: "photo")
            .font(.caption.weight(.semibold))
            .foregroundStyle(artifactsAccent)
            .frame(minWidth: 24)
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .background(
                palette.badgeFill(for: artifactsAccent),
                in: RoundedRectangle(cornerRadius: ProDesign.Radius.tagChip, style: .continuous)
            )
    }

    // MARK: - Styling Helpers

    private func statusBadge(_ badge: String) -> some View {
        let tint: Color = switch badge {
        case "A", "??": palette.healthy
        case "D": palette.critical
        case "R": palette.running
        default: artifactsAccent
        }

        return Text(badge)
            .font(.system(.caption2, design: .monospaced).weight(.bold))
            .foregroundStyle(tint)
            .frame(minWidth: 24)
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .background(
                palette.badgeFill(for: tint),
                in: RoundedRectangle(cornerRadius: ProDesign.Radius.tagChip, style: .continuous)
            )
    }

    private func diffLineForeground(for kind: GitDiffLineKind) -> Color {
        switch kind {
        case .added: p3.p31Mint
        case .removed: p3.avionicsVermilion
        case .hunk: p3.lavenderKeyword
        case .header: p3.schematicBlue
        case .context: p3.warmIvory
        }
    }

    private func diffLineBackground(for kind: GitDiffLineKind) -> Color {
        switch kind {
        case .added: p3.p31Mint.opacity(palette.isDark ? 0.14 : 0.10)
        case .removed: p3.avionicsVermilion.opacity(palette.isDark ? 0.14 : 0.10)
        case .hunk: p3.lavenderKeyword.opacity(palette.isDark ? 0.12 : 0.08)
        case .header: p3.schematicBlue.opacity(palette.isDark ? 0.09 : 0.06)
        case .context: .clear
        }
    }

    private func loadingPlaceholder(_ message: String) -> some View {
        VStack(spacing: 10) {
            ProgressView()
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func emptyPlaceholder(symbol: String, title: String, message: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorPlaceholder(title: String, message: String, retry: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button(action: retry) {
                Text("Retry")
                    .foregroundStyle(palette.proBrandAmberButtonInk)
            }
            .buttonStyle(.borderedProminent)
            .tint(artifactsAccent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Structured Markdown Renderer

/// Renders Markdown plans with headings, checklists, fenced code blocks, and inline `AttributedString(markdown:)`.
private struct ArtifactMarkdownRenderer: View {
    private enum Block: Identifiable {
        case heading(id: Int, level: Int, text: String)
        case checklist(id: Int, checked: Bool, text: String)
        case codeBlock(id: Int, language: String, code: String)
        case paragraph(id: Int, text: String)

        var id: Int {
            switch self {
            case .heading(let id, _, _),
                 .checklist(let id, _, _),
                 .codeBlock(let id, _, _),
                 .paragraph(let id, _):
                id
            }
        }
    }

    let markdown: String
    let palette: ProDesign.Palette
    let cardSurface: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(parsedBlocks) { block in
                switch block {
                case .heading(_, let level, let text):
                    inlineMarkdownText(text)
                        .font(headingFont(for: level))
                        .foregroundStyle(.primary)
                        .padding(.top, level == 1 ? 6 : 4)

                case .checklist(_, let checked, let text):
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .font(.subheadline)
                            .foregroundStyle(checked ? palette.healthy : .secondary)
                            .padding(.top, 1)

                        inlineMarkdownText(text)
                            .font(.subheadline)
                            .foregroundStyle(checked ? .secondary : .primary)
                            .strikethrough(checked, color: .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                case .codeBlock(_, let language, let code):
                    VStack(alignment: .leading, spacing: 4) {
                        if !language.isEmpty {
                            Text(language)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(code)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        P3PhosphorPalette(isDark: palette.isDark).recessedWell,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(P3PhosphorPalette(isDark: palette.isDark).hairlineBorder, lineWidth: 0.75)
                    )

                case .paragraph(_, let text):
                    inlineMarkdownText(text)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: .title3.weight(.bold)
        case 2: .headline.weight(.bold)
        default: .subheadline.weight(.semibold)
        }
    }

    private func inlineMarkdownText(_ raw: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(raw)
    }

    private var parsedBlocks: [Block] {
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(String.init)

        var blocks: [Block] = []
        var nextID = 0
        var inCodeFence = false
        var codeFenceLang = ""
        var codeLines: [String] = []
        var paragraphLines: [String] = []

        func flushParagraph() {
            let joined = paragraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphLines.removeAll()
            guard !joined.isEmpty else { return }
            blocks.append(.paragraph(id: nextID, text: joined))
            nextID += 1
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeFence {
                    blocks.append(.codeBlock(id: nextID, language: codeFenceLang, code: codeLines.joined(separator: "\n")))
                    nextID += 1
                    inCodeFence = false
                    codeFenceLang = ""
                    codeLines.removeAll()
                } else {
                    flushParagraph()
                    inCodeFence = true
                    codeFenceLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeLines.removeAll()
                }
                continue
            }

            if inCodeFence {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if trimmed.hasPrefix("### ") {
                flushParagraph()
                blocks.append(.heading(id: nextID, level: 3, text: String(trimmed.dropFirst(4))))
                nextID += 1
            } else if trimmed.hasPrefix("## ") {
                flushParagraph()
                blocks.append(.heading(id: nextID, level: 2, text: String(trimmed.dropFirst(3))))
                nextID += 1
            } else if trimmed.hasPrefix("# ") {
                flushParagraph()
                blocks.append(.heading(id: nextID, level: 1, text: String(trimmed.dropFirst(2))))
                nextID += 1
            } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                flushParagraph()
                blocks.append(.checklist(id: nextID, checked: true, text: String(trimmed.dropFirst(6))))
                nextID += 1
            } else if trimmed.hasPrefix("- [ ] ") {
                flushParagraph()
                blocks.append(.checklist(id: nextID, checked: false, text: String(trimmed.dropFirst(6))))
                nextID += 1
            } else {
                paragraphLines.append(line)
            }
        }

        if inCodeFence && !codeLines.isEmpty {
            blocks.append(.codeBlock(id: nextID, language: codeFenceLang, code: codeLines.joined(separator: "\n")))
        } else {
            flushParagraph()
        }

        return blocks
    }
}
