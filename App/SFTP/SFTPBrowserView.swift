import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SSHKit
import TermUI

/// Sheet for browsing and managing remote files over SFTP on an active `SSHConnection`.
struct SFTPBrowserView: View {
    nonisolated static let textPreviewByteLimit: UInt64 = 1 * 1024 * 1024
    nonisolated static let imagePreviewByteLimit: UInt64 = 10 * 1024 * 1024

    struct PendingUpload {
        let localURL: URL
        let fileName: String
        let targetDirectory: String
    }

    let connection: SSHConnection
    let hostTitle: String

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    @State private var rootPath = ""
    @State private var navigationPath: [String] = []
    @State private var directoryRefreshTokens: [String: Int] = [:]
    @State private var loadedEntriesByDirectory: [String: [SFTPEntry]] = [:]
    @State private var workingStatus: String?
    @State private var activeTransferTask: Task<Void, Never>?
    @State private var mutationGeneration = 0
    @State private var previewEntry: SFTPEntry?
    @State private var shareFile: SFTPShareFile?
    @State private var showingImporter = false
    @State private var importerTargetDirectory = ""
    @State private var showingNewFolderAlert = false
    @State private var newFolderTargetDirectory = ""
    @State private var newFolderName = ""
    @State private var renamingEntry: SFTPEntry?
    @State private var renameSourceDirectory = ""
    @State private var renameText = ""
    @State private var showingRenameAlert = false
    @State private var deletingEntry: SFTPEntry?
    @State private var deleteSourceDirectory = ""
    @State private var pendingOverwriteUpload: PendingUpload?
    @State private var actionError: String?

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var listRowFill: Color {
        palette.isDark ? palette.cardFill : Color(uiColor: .secondarySystemGroupedBackground)
    }
    private var isMutating: Bool { workingStatus != nil }

    private static let textExtensions: Set<String> = [
        "log", "txt", "md", "markdown", "json", "yml", "yaml", "swift", "py", "sh",
        "bash", "zsh", "js", "ts", "jsx", "tsx", "html", "css", "xml", "toml", "ini",
        "conf", "cfg", "env", "c", "h", "cpp", "hpp", "rs", "go", "rb", "java", "kt",
        "sql", "csv",
    ]

    private static let archiveExtensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst", "lz4", "dmg", "pkg", "deb", "rpm",
    ]

    nonisolated static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "heif", "bmp", "tiff", "ico", "raw",
    ]

    var body: some View {
        NavigationStack(path: $navigationPath) {
            directoryScreen(path: rootPath, isRoot: true)
                .navigationDestination(for: String.self) { path in
                    directoryScreen(path: path, isRoot: false)
                }
        }
        .overlay {
            workingStatusOverlay
        }
        .sheet(item: $previewEntry) { entry in
            SFTPFileDetailSheet(entry: entry, connection: connection)
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
                .tint(palette.accent)
        }
        .sheet(item: $shareFile) { item in
            SFTPActivityShareSheet(url: item.url)
                .presentationDetents([.medium, .large])
                .onDisappear {
                    item.cleanup()
                }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.item]
        ) { result in
            handleFileImport(result, targetDirectory: importerTargetDirectory)
        }
        .modifier(
            SFTPAlertsModifier(
                currentPath: newFolderTargetDirectory,
                showingNewFolderAlert: $showingNewFolderAlert,
                newFolderName: $newFolderName,
                showingRenameAlert: $showingRenameAlert,
                renamingEntry: $renamingEntry,
                renameText: $renameText,
                deletingEntry: $deletingEntry,
                pendingOverwriteUpload: $pendingOverwriteUpload,
                actionError: $actionError,
                onCreateFolder: { name in createFolder(named: name, in: newFolderTargetDirectory) },
                onRename: { entry, name in renameEntry(entry, to: name, in: renameSourceDirectory) },
                onDelete: { entry in deleteEntry(entry, in: deleteSourceDirectory) },
                onConfirmOverwrite: { pending in
                    performUpload(
                        from: pending.localURL,
                        fileName: pending.fileName,
                        in: pending.targetDirectory,
                        exclusive: false
                    )
                }
            )
        )
        .onDisappear {
            activeTransferTask?.cancel()
            activeTransferTask = nil
            pendingOverwriteUpload = nil
            shareFile?.cleanup()
            shareFile = nil
        }
    }

    private func directoryScreen(path: String, isRoot: Bool) -> some View {
        SFTPDirectoryView(
            directoryPath: path,
            isRoot: isRoot,
            hostTitle: hostTitle,
            connection: connection,
            theme: theme,
            isMutating: isMutating,
            refreshToken: directoryRefreshTokens[path] ?? 0,
            onResolvedRootPath: { resolved in
                rootPath = resolved
            },
            onLoadedEntries: { dirPath, entries in
                loadedEntriesByDirectory[dirPath] = entries
            },
            onNavigateToDirectory: { targetPath in
                navigateToDirectory(targetPath)
            },
            onPreviewFile: { entry in
                previewEntry = entry
            },
            onDownloadFile: { entry in
                downloadAndShare(entry)
            },
            onNewFolder: { targetDir in
                newFolderTargetDirectory = targetDir
                newFolderName = ""
                showingNewFolderAlert = true
            },
            onUploadFile: { targetDir in
                importerTargetDirectory = targetDir
                showingImporter = true
            },
            onRenameEntry: { entry, currentDir in
                renameSourceDirectory = currentDir
                renamingEntry = entry
                renameText = entry.name
                showingRenameAlert = true
            },
            onDeleteEntry: { entry, currentDir in
                deleteSourceDirectory = currentDir
                deletingEntry = entry
            },
            onActionError: { message in
                actionError = message
            },
            onDismiss: {
                dismiss()
            }
        )
    }

    @ViewBuilder
    private var workingStatusOverlay: some View {
        if let workingStatus {
            ZStack {
                Color.black.opacity(0.28).ignoresSafeArea()
                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.large)
                    Text(workingStatus)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                    Button("Cancel", role: .cancel) {
                        cancelActiveTransfer()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .minTapTarget()
                }
                .padding(22)
                .frame(maxWidth: ProDesign.Layout.readableOverlayWidth)
                .background(
                    .ultraThinMaterial,
                    in: RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous)
                )
                .padding(.horizontal, 24)
            }
        }
    }

    private func navigateToDirectory(_ targetPath: String) {
        let normalized = targetPath.isEmpty ? "/" : targetPath
        if normalized == rootPath {
            navigationPath.removeAll()
        } else if let index = navigationPath.firstIndex(of: normalized) {
            navigationPath = Array(navigationPath.prefix(index + 1))
        } else {
            rootPath = normalized
            navigationPath.removeAll()
        }
    }

    private func triggerRefresh(for directory: String) {
        directoryRefreshTokens[directory, default: 0] += 1
    }

    private func cancelActiveTransfer() {
        AppHaptics.impact(.light)
        mutationGeneration += 1
        activeTransferTask?.cancel()
        activeTransferTask = nil
        workingStatus = nil
    }

    private func startMutation(
        status: String,
        failurePrefix: String,
        operation: @escaping @MainActor (@escaping @Sendable (String) -> Void) async throws -> Void
    ) {
        activeTransferTask?.cancel()
        mutationGeneration += 1
        let generation = mutationGeneration
        workingStatus = status

        let updateStatus: @Sendable (String) -> Void = { newStatus in
            Task { @MainActor in
                guard generation == mutationGeneration else { return }
                workingStatus = newStatus
            }
        }

        activeTransferTask = Task { @MainActor in
            defer {
                if generation == mutationGeneration {
                    workingStatus = nil
                    activeTransferTask = nil
                }
            }
            do {
                try await operation(updateStatus)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, generation == mutationGeneration else { return }
                AppHaptics.notify(.error)
                actionError = "\(failurePrefix): \(error.localizedDescription)"
            }
        }
    }

    private func handleFileImport(_ result: Result<URL, any Error>, targetDirectory: String) {
        switch result {
        case .success(let url):
            let fileName = url.lastPathComponent
            guard Self.isValidEntryName(fileName) else {
                actionError = "Selected file has an invalid filename."
                return
            }
            uploadFile(from: url, fileName: fileName, in: targetDirectory)
        case .failure(let error):
            actionError = "Could not import file: \(error.localizedDescription)"
        }
    }

    private func uploadFile(from localURL: URL, fileName: String, in targetDir: String) {
        guard !targetDir.isEmpty else { return }
        guard Self.isValidEntryName(fileName) else {
            actionError = "Selected file has an invalid filename."
            return
        }
        if let existing = loadedEntriesByDirectory[targetDir]?.first(where: { $0.name == fileName }) {
            if existing.isDirectory {
                AppHaptics.notify(.error)
                actionError = "A folder named \"\(fileName)\" already exists in \(targetDir)."
                return
            }
            pendingOverwriteUpload = PendingUpload(localURL: localURL, fileName: fileName, targetDirectory: targetDir)
            return
        }
        performUpload(from: localURL, fileName: fileName, in: targetDir, exclusive: true)
    }

    private func performUpload(from localURL: URL, fileName: String, in targetDir: String, exclusive: Bool) {
        let remotePath = SFTPPath.join(targetDir, fileName)
        startMutation(
            status: Self.formatTransferStatus(verb: "Uploading", fileName: fileName, transferredBytes: 0, totalBytes: nil),
            failurePrefix: "Upload failed"
        ) { updateStatus in
            let didStart = localURL.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    localURL.stopAccessingSecurityScopedResource()
                }
            }
            _ = try await connection.sftpUploadFile(
                from: localURL,
                remotePath: remotePath,
                exclusive: exclusive,
                onProgress: { sent, total in
                    updateStatus(
                        Self.formatTransferStatus(
                            verb: "Uploading",
                            fileName: fileName,
                            transferredBytes: sent,
                            totalBytes: total
                        )
                    )
                }
            )
            guard !Task.isCancelled else { return }
            AppHaptics.notify(.success)
            triggerRefresh(for: targetDir)
        }
    }

    private func downloadAndShare(_ entry: SFTPEntry) {
        let expectedTotal: Int64? = entry.size > 0 ? Int64(clamping: entry.size) : nil
        let destination = Self.makeDownloadDestination(fileName: entry.name)
        startMutation(
            status: Self.formatTransferStatus(
                verb: "Downloading",
                fileName: entry.name,
                transferredBytes: 0,
                totalBytes: expectedTotal
            ),
            failurePrefix: "Download failed"
        ) { updateStatus in
            do {
                _ = try await connection.sftpDownloadFile(
                    remotePath: entry.path,
                    to: destination.url,
                    onProgress: { received in
                        updateStatus(
                            Self.formatTransferStatus(
                                verb: "Downloading",
                                fileName: entry.name,
                                transferredBytes: received,
                                totalBytes: expectedTotal
                            )
                        )
                    }
                )
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: destination.cleanupDirectory)
                    return
                }
                AppHaptics.notify(.success)
                shareFile?.cleanup()
                shareFile = SFTPShareFile(url: destination.url, cleanupDirectory: destination.cleanupDirectory)
            } catch {
                try? FileManager.default.removeItem(at: destination.cleanupDirectory)
                throw error
            }
        }
    }

    private func createFolder(named rawName: String, in targetDir: String) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidEntryName(trimmed) else {
            actionError = "Please enter a valid folder name without '/'."
            return
        }
        guard !targetDir.isEmpty else { return }
        let folderPath = SFTPPath.join(targetDir, trimmed)
        startMutation(status: "Creating folder…", failurePrefix: "Could not create folder") { _ in
            try await connection.sftpMakeDirectory(path: folderPath)
            guard !Task.isCancelled else { return }
            AppHaptics.notify(.success)
            triggerRefresh(for: targetDir)
        }
    }

    private func renameEntry(_ entry: SFTPEntry, to rawName: String, in targetDir: String) {
        renamingEntry = nil
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidEntryName(trimmed) else {
            actionError = "Please enter a valid name without '/'."
            return
        }
        guard trimmed != entry.name else { return }
        let destination = SFTPPath.join(SFTPPath.parent(of: entry.path), trimmed)
        startMutation(status: "Renaming…", failurePrefix: "Rename failed") { _ in
            try await connection.sftpRename(from: entry.path, to: destination)
            guard !Task.isCancelled else { return }
            AppHaptics.notify(.success)
            triggerRefresh(for: targetDir)
        }
    }

    private func deleteEntry(_ entry: SFTPEntry, in targetDir: String) {
        startMutation(status: "Deleting…", failurePrefix: "Delete failed") { _ in
            try await connection.sftpDelete(path: entry.path, isDirectory: entry.isDirectory)
            guard !Task.isCancelled else { return }
            AppHaptics.notify(.warning)
            triggerRefresh(for: targetDir)
        }
    }

    nonisolated static func previewByteLimit(for fileName: String) -> UInt64 {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        return imageExtensions.contains(ext) ? imagePreviewByteLimit : textPreviewByteLimit
    }

    nonisolated static func canPreviewInline(entry: SFTPEntry) -> Bool {
        !entry.isDirectory && entry.size <= previewByteLimit(for: entry.name)
    }

    nonisolated static func formatTransferStatus(
        verb: String,
        fileName: String,
        transferredBytes: Int64,
        totalBytes: Int64?
    ) -> String {
        let clampedTransferred = max(0, transferredBytes)
        if let totalBytes, totalBytes > 0 {
            let sentText = ByteCountFormatter.string(fromByteCount: clampedTransferred, countStyle: .file)
            let totalText = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            return "\(verb) \(fileName) (\(sentText) / \(totalText))"
        }
        if clampedTransferred > 0 {
            let sentText = ByteCountFormatter.string(fromByteCount: clampedTransferred, countStyle: .file)
            return "\(verb) \(fileName) (\(sentText))"
        }
        return "\(verb) \(fileName)…"
    }

    nonisolated static func makeDownloadDestination(fileName: String) -> (url: URL, cleanupDirectory: URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sftp-downloads", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let safeName = isValidEntryName(fileName) ? fileName : "download"
        return (tempDir.appendingPathComponent(safeName), tempDir)
    }

    nonisolated static func isValidEntryName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
            return false
        }
        return !name.unicodeScalars.contains { scalar in
            scalar == "\0" || CharacterSet.controlCharacters.contains(scalar)
        }
    }

    static func iconName(for entry: SFTPEntry) -> String {
        if entry.isDirectory {
            return "folder.fill"
        }
        let ext = URL(fileURLWithPath: entry.name).pathExtension.lowercased()
        if textExtensions.contains(ext) {
            return "doc.text"
        }
        if archiveExtensions.contains(ext) {
            return "doc.zipper"
        }
        if imageExtensions.contains(ext) {
            return "photo"
        }
        return "doc"
    }

    static func pathComponents(for path: String) -> [(name: String, path: String)] {
        if path == "/" || path.isEmpty {
            return [("/", "/")]
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var components: [(name: String, path: String)] = []
        var running = ""
        if path.hasPrefix("/") {
            components.append(("/", "/"))
            running = "/"
        }
        for part in parts {
            running = running == "/" ? "/\(part)" : (running.isEmpty ? part : "\(running)/\(part)")
            components.append((part, running))
        }
        return components
    }
}

/// Directory listing page pushed on `SFTPBrowserView`'s `NavigationStack` for native swipe-back navigation.
private struct SFTPDirectoryView: View {
    let directoryPath: String
    let isRoot: Bool
    let hostTitle: String
    let connection: SSHConnection
    let theme: TerminalTheme
    let isMutating: Bool
    let refreshToken: Int
    let onResolvedRootPath: (String) -> Void
    let onLoadedEntries: (String, [SFTPEntry]) -> Void
    let onNavigateToDirectory: (String) -> Void
    let onPreviewFile: (SFTPEntry) -> Void
    let onDownloadFile: (SFTPEntry) -> Void
    let onNewFolder: (String) -> Void
    let onUploadFile: (String) -> Void
    let onRenameEntry: (SFTPEntry, String) -> Void
    let onDeleteEntry: (SFTPEntry, String) -> Void
    let onActionError: (String) -> Void
    let onDismiss: () -> Void

    @State private var loadedPath = ""
    @State private var entries: [SFTPEntry] = []
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var loadGeneration = 0
    @State private var searchQuery = ""

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private var palette: ProDesign.Palette {
        ProDesign.Palette(theme: theme)
    }

    private var listRowFill: Color {
        palette.isDark ? palette.cardFill : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var displayPath: String {
        if !directoryPath.isEmpty {
            return directoryPath
        }
        return loadedPath
    }

    private var navigationTitleText: String {
        if isRoot {
            return hostTitle.isEmpty ? "SFTP Files" : hostTitle
        }
        let leaf = URL(fileURLWithPath: displayPath).lastPathComponent
        return leaf.isEmpty ? "/" : leaf
    }

    private var filteredEntries: [SFTPEntry] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            ForEach(filteredEntries) { entry in
                entryRowView(entry)
                    .listRowBackground(listRowFill)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.surfaceCanvas)
        .searchable(text: $searchQuery, prompt: "Filter files")
        .overlay {
            stateOverlay
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !displayPath.isEmpty {
                breadcrumbBar(for: displayPath)
            }
        }
        .refreshable {
            if displayPath.isEmpty {
                await loadInitialDirectory()
            } else {
                await loadDirectory(path: displayPath, isRefresh: true)
            }
        }
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isRoot {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { onDismiss() }
                }
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    AppHaptics.impact(.light)
                    onNewFolder(displayPath)
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .disabled(displayPath.isEmpty || isLoading || isMutating)

                Button {
                    AppHaptics.impact(.light)
                    onUploadFile(displayPath)
                } label: {
                    Label("Upload File", systemImage: "arrow.up.doc")
                }
                .disabled(displayPath.isEmpty || isLoading || isMutating)
            }
        }
        .task(id: directoryPath) {
            if directoryPath.isEmpty {
                guard loadedPath.isEmpty else { return }
                await loadInitialDirectory()
            } else {
                guard loadedPath != directoryPath else { return }
                await loadDirectory(path: directoryPath, isRefresh: false)
            }
        }
        .onChange(of: refreshToken) { _, _ in
            guard !displayPath.isEmpty else { return }
            Task { await loadDirectory(path: displayPath, isRefresh: true) }
        }
    }

    private func entryRowView(_ entry: SFTPEntry) -> some View {
        entryRow(entry)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    onDeleteEntry(entry, displayPath)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button {
                    onRenameEntry(entry, displayPath)
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                .tint(.blue)
            }
            .contextMenu {
                if !entry.isDirectory {
                    Button("Preview", systemImage: "doc.text.magnifyingglass") {
                        onPreviewFile(entry)
                    }
                    Button("Download / Share", systemImage: "square.and.arrow.up") {
                        onDownloadFile(entry)
                    }
                }
                Button("Rename", systemImage: "pencil") {
                    onRenameEntry(entry, displayPath)
                }
                Button("Copy Path", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = entry.path
                    AppHaptics.notify(.success)
                }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) {
                    onDeleteEntry(entry, displayPath)
                }
            }
    }

    @ViewBuilder
    private func entryRow(_ entry: SFTPEntry) -> some View {
        if entry.isDirectory {
            NavigationLink(value: entry.path) {
                entryLabelContent(entry)
            }
            .disabled(isMutating)
        } else {
            Button {
                AppHaptics.impact(.light)
                onPreviewFile(entry)
            } label: {
                entryLabelContent(entry)
            }
            .buttonStyle(.plain)
            .disabled(isMutating)
        }
    }

    private func entryLabelContent(_ entry: SFTPEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: SFTPBrowserView.iconName(for: entry))
                .font(.title3)
                .foregroundStyle(entry.isDirectory ? palette.accent : Color.secondary)
                .frame(width: 28, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                let subtitle = entrySubtitle(for: entry)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var stateOverlay: some View {
        if isLoading && entries.isEmpty {
            ProgressView("Loading directory…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let loadError, entries.isEmpty {
            ContentUnavailableView {
                Label("Could Not Load Directory", systemImage: "exclamationmark.triangle")
            } description: {
                Text(loadError)
            } actions: {
                Button("Retry") {
                    Task {
                        if displayPath.isEmpty {
                            await loadInitialDirectory()
                        } else {
                            await loadDirectory(path: displayPath, isRefresh: false)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
            }
        } else if !isLoading && entries.isEmpty && !displayPath.isEmpty {
            ContentUnavailableView {
                Label("Empty Directory", systemImage: "folder")
            } description: {
                Text("There are no files in \(displayPath).")
            }
        } else if !isLoading && !entries.isEmpty && filteredEntries.isEmpty {
            ContentUnavailableView.search(text: searchQuery)
        }
    }

    private func breadcrumbBar(for path: String) -> some View {
        let components = SFTPBrowserView.pathComponents(for: path)

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                if path != "/" {
                    Button {
                        AppHaptics.impact(.light)
                        let parent = SFTPPath.parent(of: path)
                        onNavigateToDirectory(parent)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.turn.up.left")
                                .font(.caption2.weight(.semibold))
                            Text("..")
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .foregroundStyle(palette.accent)
                        .background(
                            palette.pillFill(for: palette.accent),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isMutating)
                    .accessibilityLabel("Parent directory")
                }

                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(Array(components.enumerated()), id: \.element.path) { index, component in
                                if index > 0 {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                }

                                let isCurrent = component.path == path
                                Button {
                                    guard !isCurrent else { return }
                                    AppHaptics.impact(.light)
                                    onNavigateToDirectory(component.path)
                                } label: {
                                    Text(component.name)
                                        .font(.system(.caption, design: .monospaced).weight(isCurrent ? .semibold : .regular))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .foregroundStyle(isCurrent ? palette.accent : Color.primary)
                                        .background(
                                            isCurrent
                                                ? palette.pillFill(for: palette.accent)
                                                : Color.secondary.opacity(0.10),
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                                .disabled(isCurrent || isMutating)
                                .id(component.path)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .onChange(of: path) { _, newPath in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(newPath, anchor: .trailing)
                        }
                    }
                    .onAppear {
                        proxy.scrollTo(path, anchor: .trailing)
                    }
                }
            }
            .padding(.horizontal, 12)
            .background {
                if palette.isDark {
                    palette.surfaceCanvas
                } else {
                    Rectangle().fill(.bar)
                }
            }

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
        }
    }

    private func entrySubtitle(for entry: SFTPEntry) -> String {
        var parts: [String] = []
        if !entry.isDirectory {
            parts.append(Self.byteFormatter.string(fromByteCount: Int64(clamping: entry.size)))
        } else {
            parts.append("Folder")
        }
        if entry.isSymlink {
            parts.append("Symlink")
        }
        if let modifiedAt = entry.modifiedAt {
            parts.append(Self.relativeDateFormatter.localizedString(for: modifiedAt, relativeTo: .now))
        }
        return parts.joined(separator: " · ")
    }

    private func loadInitialDirectory() async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        loadError = nil

        do {
            let resolved = try await connection.sftpResolvePath(".")
            guard !Task.isCancelled, generation == loadGeneration else { return }
            let listing = try await connection.sftpListDirectory(path: resolved)
            guard !Task.isCancelled, generation == loadGeneration else { return }
            loadedPath = resolved
            entries = listing
            isLoading = false
            onLoadedEntries(resolved, listing)
            onResolvedRootPath(resolved)
        } catch is CancellationError {
            if generation == loadGeneration {
                isLoading = false
            }
        } catch {
            guard generation == loadGeneration else { return }
            isLoading = false
            loadError = error.localizedDescription
        }
    }

    private func loadDirectory(path: String, isRefresh: Bool) async {
        loadGeneration += 1
        let generation = loadGeneration
        let targetPath = path.isEmpty ? "/" : path

        if !isRefresh {
            loadedPath = targetPath
            entries = []
        }
        isLoading = true
        loadError = nil

        do {
            let listing = try await connection.sftpListDirectory(path: targetPath)
            guard !Task.isCancelled, generation == loadGeneration else { return }
            loadedPath = targetPath
            entries = listing
            isLoading = false
            onLoadedEntries(targetPath, listing)
        } catch is CancellationError {
            if generation == loadGeneration {
                isLoading = false
            }
        } catch {
            guard generation == loadGeneration else { return }
            isLoading = false
            if isRefresh && !entries.isEmpty {
                onActionError(error.localizedDescription)
            } else {
                loadError = error.localizedDescription
            }
        }
    }
}

/// Represents a downloaded temporary file ready to hand to the system Share Sheet, with automatic cleanup.
private struct SFTPShareFile: Identifiable {
    let id = UUID()
    let url: URL
    let cleanupDirectory: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: cleanupDirectory)
    }
}

/// Presents `UIActivityViewController` directly for a file URL on disk without buffering the file in RAM.
private struct SFTPActivityShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// File detail / image & text preview / streaming download & share sheet opened when tapping a remote file in `SFTPBrowserView`.
private struct SFTPFileDetailSheet: View {
    let entry: SFTPEntry
    let connection: SSHConnection

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    @State private var downloadedData: Data?
    @State private var previewImage: UIImage?
    @State private var previewText: String?
    @State private var previewTooLarge = false
    @State private var isLoadingPreview = false
    @State private var isDownloadingForExport = false
    @State private var downloadProgressStatus: String?
    @State private var errorMessage: String?
    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var previewTask: Task<Void, Never>?
    @State private var exportTask: Task<Void, Never>?
    @State private var shareFile: SFTPShareFile?
    @State private var didStartInitialLoad = false

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var listRowFill: Color {
        palette.isDark ? palette.cardFill : Color(uiColor: .secondarySystemGroupedBackground)
    }
    private var fileExtension: String { URL(fileURLWithPath: entry.name).pathExtension.lowercased() }
    private var isImageFile: Bool { SFTPBrowserView.imageExtensions.contains(fileExtension) }
    private var previewByteLimit: UInt64 { SFTPBrowserView.previewByteLimit(for: entry.name) }
    private var canPreviewInline: Bool { SFTPBrowserView.canPreviewInline(entry: entry) && !previewTooLarge }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    var body: some View {
        NavigationStack {
            Group {
                if let previewImage {
                    imagePreviewContent(previewImage)
                } else if let previewText {
                    textPreviewContent(previewText)
                } else {
                    metadataView
                }
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let previewText {
                        Button {
                            copyText(previewText)
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                    }

                    Button {
                        startExport()
                    } label: {
                        if isDownloadingForExport {
                            ProgressView()
                        } else {
                            Label("Download / Share", systemImage: "square.and.arrow.up")
                        }
                    }
                    .disabled(isLoadingPreview || isDownloadingForExport)
                }
            }
            .task {
                guard !didStartInitialLoad else { return }
                didStartInitialLoad = true
                if canPreviewInline {
                    await loadInlinePreview()
                }
            }
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
                previewTask?.cancel()
                previewTask = nil
                exportTask?.cancel()
                exportTask = nil
                shareFile?.cleanup()
                shareFile = nil
            }
            .sheet(item: $shareFile) { item in
                SFTPActivityShareSheet(url: item.url)
                    .presentationDetents([.medium, .large])
                    .onDisappear {
                        item.cleanup()
                    }
            }
        }
    }

    private func imagePreviewContent(_ image: UIImage) -> some View {
        VStack(spacing: 0) {
            metadataBanner
            Divider()
            ScrollView {
                VStack(spacing: 12) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
                        .padding(14)
                        .background(
                            Color(red: 0x0E / 255.0, green: 0x10 / 255.0, blue: 0x15 / 255.0),
                            in: RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                        )

                    Text("\(Int((image.size.width * image.scale).rounded())) × \(Int((image.size.height * image.scale).rounded())) px")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
        }
    }

    private func textPreviewContent(_ text: String) -> some View {
        VStack(spacing: 0) {
            metadataBanner
            Divider()
            ScrollView {
                Text(text.isEmpty ? "(Empty file)" : text)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(text.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .background(theme.backgroundColor)
        }
    }

    private var metadataBanner: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.path)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)

                Text(formattedSizeAndDate)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                startExport()
            } label: {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isDownloadingForExport)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var metadataView: some View {
        List {
            Section("File Details") {
                LabeledContent("Name", value: entry.name)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Remote Path")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(entry.path)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                }
                LabeledContent("Size", value: Self.byteFormatter.string(fromByteCount: Int64(clamping: entry.size)))
                if entry.permissions != 0 {
                    LabeledContent("Permissions", value: String(format: "%04o", entry.permissions & 0o7777))
                }
                if let modifiedAt = entry.modifiedAt {
                    LabeledContent("Modified", value: modifiedAt.formatted(date: .abbreviated, time: .shortened))
                }
            }
            .listRowBackground(listRowFill)

            Section {
                if isLoadingPreview {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading preview…")
                            .foregroundStyle(.secondary)
                    }
                } else if let errorMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(palette.critical)
                        if canPreviewInline {
                            Button("Retry") {
                                previewTask?.cancel()
                                previewTask = Task { @MainActor in
                                    defer { previewTask = nil }
                                    await loadInlinePreview()
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                } else if canPreviewInline {
                    Text("Binary file — inline text preview is not available.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Files larger than \(Self.byteFormatter.string(fromByteCount: Int64(previewByteLimit))) are not previewed inline. Tap Download / Share below to stream the full file at unlimited size.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .listRowBackground(listRowFill)

            Section {
                if isDownloadingForExport {
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(downloadProgressStatus ?? "Downloading…")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Button("Cancel Download", role: .cancel) {
                            cancelExport()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                } else {
                    Button {
                        startExport()
                    } label: {
                        HStack {
                            Spacer()
                            Label("Download / Share…", systemImage: "square.and.arrow.up")
                            Spacer()
                        }
                        .fontWeight(.semibold)
                    }
                    .disabled(isLoadingPreview)
                }
            }
            .listRowBackground(listRowFill)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.surfaceCanvas)
    }

    private var formattedSizeAndDate: String {
        var parts = [Self.byteFormatter.string(fromByteCount: Int64(clamping: entry.size))]
        if let modifiedAt = entry.modifiedAt {
            parts.append(modifiedAt.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }

    private func loadInlinePreview() async {
        isLoadingPreview = true
        errorMessage = nil
        defer { isLoadingPreview = false }

        do {
            let data = try await connection.sftpDownloadFile(
                remotePath: entry.path,
                maxBytes: Int(previewByteLimit)
            )
            guard !Task.isCancelled else { return }
            downloadedData = data
            previewTooLarge = false
            if isImageFile, let image = UIImage(data: data) {
                previewImage = image
                previewText = nil
            } else if !data.contains(0), let text = String(data: data, encoding: .utf8) {
                previewImage = nil
                previewText = text
            } else {
                previewImage = nil
                previewText = nil
            }
        } catch is CancellationError {
            return
        } catch SFTPError.fileTooLarge {
            guard !Task.isCancelled else { return }
            previewTooLarge = true
            errorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func startExport() {
        guard exportTask == nil else { return }
        exportTask = Task { @MainActor in
            defer { exportTask = nil }
            await exportFile()
        }
    }

    private func cancelExport() {
        AppHaptics.impact(.light)
        exportTask?.cancel()
        exportTask = nil
        isDownloadingForExport = false
        downloadProgressStatus = nil
    }

    private func exportFile() async {
        let destination = SFTPBrowserView.makeDownloadDestination(fileName: entry.name)
        let expectedTotal: Int64? = entry.size > 0 ? Int64(clamping: entry.size) : nil

        if let downloadedData {
            do {
                try FileManager.default.createDirectory(
                    at: destination.cleanupDirectory,
                    withIntermediateDirectories: true
                )
                try downloadedData.write(to: destination.url, options: .atomic)
                shareFile?.cleanup()
                shareFile = SFTPShareFile(url: destination.url, cleanupDirectory: destination.cleanupDirectory)
            } catch {
                try? FileManager.default.removeItem(at: destination.cleanupDirectory)
                AppHaptics.notify(.error)
                errorMessage = "Export failed: \(error.localizedDescription)"
            }
            return
        }

        isDownloadingForExport = true
        downloadProgressStatus = SFTPBrowserView.formatTransferStatus(
            verb: "Downloading",
            fileName: entry.name,
            transferredBytes: 0,
            totalBytes: expectedTotal
        )
        errorMessage = nil
        defer {
            isDownloadingForExport = false
            downloadProgressStatus = nil
        }

        do {
            _ = try await connection.sftpDownloadFile(
                remotePath: entry.path,
                to: destination.url,
                onProgress: { received in
                    let formatted = SFTPBrowserView.formatTransferStatus(
                        verb: "Downloading",
                        fileName: entry.name,
                        transferredBytes: received,
                        totalBytes: expectedTotal
                    )
                    Task { @MainActor in
                        downloadProgressStatus = formatted
                    }
                }
            )
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: destination.cleanupDirectory)
                return
            }
            AppHaptics.notify(.success)
            shareFile?.cleanup()
            shareFile = SFTPShareFile(url: destination.url, cleanupDirectory: destination.cleanupDirectory)
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: destination.cleanupDirectory)
            return
        } catch {
            try? FileManager.default.removeItem(at: destination.cleanupDirectory)
            guard !Task.isCancelled else { return }
            AppHaptics.notify(.error)
            errorMessage = "Download failed: \(error.localizedDescription)"
        }
    }

    private func copyText(_ text: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(120)
            ]
        )
        AppHaptics.notify(.success)
        copied = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

private struct SFTPAlertsModifier: ViewModifier {
    private enum ActiveAlert {
        case newFolder
        case rename(SFTPEntry)
        case delete(SFTPEntry)
        case overwrite(SFTPBrowserView.PendingUpload)
        case error(String)

        var title: String {
            switch self {
            case .newFolder: "New Folder"
            case .rename: "Rename"
            case .delete(let entry): "Delete \"\(entry.name)\"?"
            case .overwrite(let upload): "Replace \"\(upload.fileName)\"?"
            case .error: "SFTP Error"
            }
        }
    }

    let currentPath: String
    @Binding var showingNewFolderAlert: Bool
    @Binding var newFolderName: String
    @Binding var showingRenameAlert: Bool
    @Binding var renamingEntry: SFTPEntry?
    @Binding var renameText: String
    @Binding var deletingEntry: SFTPEntry?
    @Binding var pendingOverwriteUpload: SFTPBrowserView.PendingUpload?
    @Binding var actionError: String?
    let onCreateFolder: (String) -> Void
    let onRename: (SFTPEntry, String) -> Void
    let onDelete: (SFTPEntry) -> Void
    let onConfirmOverwrite: (SFTPBrowserView.PendingUpload) -> Void

    @State private var presentedAlert: ActiveAlert?
    @State private var syncAlertTask: Task<Void, Never>?

    private var isNewFolderNameValid: Bool {
        SFTPBrowserView.isValidEntryName(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var isRenameTextValid: Bool {
        SFTPBrowserView.isValidEntryName(renameText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func body(content: Content) -> some View {
        content
            .alert(
                presentedAlert?.title ?? "",
                isPresented: Binding(
                    get: { presentedAlert != nil },
                    set: { isPresented in
                        if !isPresented {
                            dismissCurrentAlert()
                        }
                    }
                ),
                presenting: presentedAlert
            ) { alert in
                switch alert {
                case .newFolder:
                    TextField("Folder name", text: $newFolderName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Create") {
                        onCreateFolder(newFolderName)
                    }
                    .disabled(!isNewFolderNameValid)
                    Button("Cancel", role: .cancel) {}

                case .rename(let entry):
                    TextField("New name", text: $renameText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Rename") {
                        onRename(entry, renameText)
                    }
                    .disabled(!isRenameTextValid)
                    Button("Cancel", role: .cancel) {
                        renamingEntry = nil
                    }

                case .delete(let entry):
                    Button("Delete", role: .destructive) {
                        deletingEntry = nil
                        onDelete(entry)
                    }
                    Button("Cancel", role: .cancel) {
                        deletingEntry = nil
                    }

                case .overwrite(let upload):
                    Button("Replace", role: .destructive) {
                        pendingOverwriteUpload = nil
                        onConfirmOverwrite(upload)
                    }
                    Button("Cancel", role: .cancel) {
                        pendingOverwriteUpload = nil
                    }

                case .error:
                    Button("OK") {}
                }
            } message: { alert in
                switch alert {
                case .newFolder:
                    Text("Create a new directory inside \(currentPath).")
                case .rename(let entry):
                    Text("Enter a new name for \"\(entry.name)\".")
                case .delete(let entry):
                    if entry.isDirectory {
                        Text("This removes the empty directory \"\(entry.name)\" from the remote server.")
                    } else {
                        Text("This permanently deletes \"\(entry.name)\" from the remote server.")
                    }
                case .overwrite(let upload):
                    Text("A file named \"\(upload.fileName)\" already exists in \(upload.targetDirectory). Replacing it will overwrite its contents.")
                case .error(let message):
                    Text(message)
                }
            }
            .onAppear {
                syncAlertPresentation()
            }
            .onChange(of: showingNewFolderAlert) { _, _ in
                syncAlertPresentation()
            }
            .onChange(of: showingRenameAlert) { _, _ in
                syncAlertPresentation()
            }
            .onChange(of: deletingEntry != nil) { _, _ in
                syncAlertPresentation()
            }
            .onChange(of: pendingOverwriteUpload != nil) { _, _ in
                syncAlertPresentation()
            }
            .onChange(of: actionError) { _, _ in
                syncAlertPresentation()
            }
            .onDisappear {
                syncAlertTask?.cancel()
                syncAlertTask = nil
            }
    }

    private func desiredAlert() -> ActiveAlert? {
        if showingNewFolderAlert {
            return .newFolder
        }
        if showingRenameAlert, let renamingEntry {
            return .rename(renamingEntry)
        }
        if let deletingEntry {
            return .delete(deletingEntry)
        }
        if let pendingOverwriteUpload {
            return .overwrite(pendingOverwriteUpload)
        }
        if let actionError {
            return .error(actionError)
        }
        return nil
    }

    private func syncAlertPresentation() {
        let next = desiredAlert()
        if presentedAlert == nil {
            presentedAlert = next
        } else if next == nil {
            presentedAlert = nil
        }
    }

    private func dismissCurrentAlert() {
        switch presentedAlert {
        case .newFolder:
            showingNewFolderAlert = false
        case .rename:
            showingRenameAlert = false
            renamingEntry = nil
        case .delete:
            deletingEntry = nil
        case .overwrite:
            pendingOverwriteUpload = nil
        case .error:
            actionError = nil
        case nil:
            break
        }
        presentedAlert = nil
        guard desiredAlert() != nil else { return }
        syncAlertTask?.cancel()
        syncAlertTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            syncAlertPresentation()
        }
    }
}
