import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SSHKit
import TermUI

/// Sheet for browsing and managing remote files over SFTP on an active `SSHConnection`.
struct SFTPBrowserView: View {
    nonisolated static let textPreviewByteLimit: UInt64 = 1 * 1024 * 1024
    nonisolated static let imagePreviewByteLimit: UInt64 = 10 * 1024 * 1024
    nonisolated static let inlineEditByteLimit: UInt64 = 512 * 1024
    nonisolated static let logTailByteCount: Int = 64 * 1024

    enum SortField: String, CaseIterable, Sendable {
        case name
        case modifiedDate
        case size

        var title: String {
            switch self {
            case .name: "Name"
            case .modifiedDate: "Date Modified"
            case .size: "Size"
            }
        }

        var defaultAscending: Bool {
            switch self {
            case .name: true
            case .modifiedDate: false
            case .size: false
            }
        }
    }

    struct PendingUpload {
        let localURL: URL
        let fileName: String
        let targetDirectory: String
    }

    let connection: SSHConnection
    let hostTitle: String
    let liveSession: LiveSession?

    init(
        connection: SSHConnection,
        hostTitle: String,
        liveSession: LiveSession? = nil
    ) {
        self.connection = connection
        self.hostTitle = hostTitle
        self.liveSession = liveSession
    }

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @AppStorage("sftp.showHiddenFiles") private var showHiddenFiles = true
    @AppStorage("sftp.sortField") private var sortFieldRaw = SortField.name.rawValue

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
    @State private var showingGoToFolderAlert = false
    @State private var goToFolderSourceDirectory = ""
    @State private var goToFolderText = ""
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
    private var activeConnection: SSHConnection {
        (liveSession?.session as? SSHConnection) ?? connection
    }
    private var bridgeIdentity: ObjectIdentifier? {
        liveSession.map { ObjectIdentifier($0.bridge) }
    }
    private var sortField: SortField {
        get { SortField(rawValue: sortFieldRaw) ?? .name }
        nonmutating set { sortFieldRaw = newValue.rawValue }
    }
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
            SFTPFileDetailSheet(
                entry: entry,
                connection: activeConnection,
                liveSession: liveSession,
                onDidSaveFile: {
                    let parentDir = SFTPPath.parent(of: entry.path)
                    triggerRefresh(for: parentDir)
                }
            )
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
                showingGoToFolderAlert: $showingGoToFolderAlert,
                goToFolderText: $goToFolderText,
                showingRenameAlert: $showingRenameAlert,
                renamingEntry: $renamingEntry,
                renameText: $renameText,
                deletingEntry: $deletingEntry,
                pendingOverwriteUpload: $pendingOverwriteUpload,
                actionError: $actionError,
                onCreateFolder: { name in createFolder(named: name, in: newFolderTargetDirectory) },
                onGoToFolder: { rawPath in jumpToFolder(rawPath, from: goToFolderSourceDirectory) },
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
            connection: activeConnection,
            bridgeIdentity: bridgeIdentity,
            theme: theme,
            isMutating: isMutating,
            refreshToken: directoryRefreshTokens[path] ?? 0,
            sortField: sortField,
            showHiddenFiles: showHiddenFiles,
            onSelectSortField: { selected in
                sortField = selected
            },
            onToggleShowHiddenFiles: {
                showHiddenFiles.toggle()
            },
            onRequestGoToFolder: { currentDir in
                goToFolderSourceDirectory = currentDir
                goToFolderText = currentDir.isEmpty ? "~" : currentDir
                showingGoToFolderAlert = true
            },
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
            do {
                _ = try await activeConnection.sftpUploadFile(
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
            } catch is CancellationError {
                triggerRefresh(for: targetDir)
                throw CancellationError()
            }
            guard !Task.isCancelled else {
                triggerRefresh(for: targetDir)
                return
            }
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
                _ = try await activeConnection.sftpDownloadFile(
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
            try await activeConnection.sftpMakeDirectory(path: folderPath)
            guard !Task.isCancelled else { return }
            AppHaptics.notify(.success)
            triggerRefresh(for: targetDir)
        }
    }

    private func jumpToFolder(_ rawPath: String, from currentDir: String) {
        guard let targetInput = Self.resolveGoToFolderInput(rawPath, currentDirectory: currentDir) else {
            return
        }
        startMutation(status: "Opening folder…", failurePrefix: "Could not open folder") { _ in
            let resolved = try await activeConnection.sftpResolvePath(targetInput)
            guard !Task.isCancelled else { return }
            let listing = try await activeConnection.sftpListDirectory(path: resolved)
            guard !Task.isCancelled else { return }
            loadedEntriesByDirectory[resolved] = listing
            navigateToDirectory(resolved)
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
            try await activeConnection.sftpRename(from: entry.path, to: destination)
            guard !Task.isCancelled else { return }
            AppHaptics.notify(.success)
            triggerRefresh(for: targetDir)
        }
    }

    private func deleteEntry(_ entry: SFTPEntry, in targetDir: String) {
        startMutation(status: "Deleting…", failurePrefix: "Delete failed") { _ in
            // Symlinks (even symlinked directories) must be removed via UNLINK, not RMDIR.
            try await activeConnection.sftpDelete(
                path: entry.path,
                isDirectory: entry.isDirectory && !entry.isSymlink
            )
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

    nonisolated static func canEditInline(
        entry: SFTPEntry,
        isUTF8Text: Bool,
        loadedByteCount: Int? = nil,
        isTailPreview: Bool = false
    ) -> Bool {
        guard !entry.isDirectory, !isTailPreview, isUTF8Text else { return false }
        let ext = URL(fileURLWithPath: entry.name).pathExtension.lowercased()
        guard !imageExtensions.contains(ext) else { return false }
        guard entry.size <= inlineEditByteLimit else { return false }
        if let loadedByteCount, UInt64(max(0, loadedByteCount)) > inlineEditByteLimit {
            return false
        }
        return true
    }

    nonisolated static func canLoadLogTail(entry: SFTPEntry, previewTooLarge: Bool = false) -> Bool {
        guard !entry.isDirectory else { return false }
        let ext = URL(fileURLWithPath: entry.name).pathExtension.lowercased()
        guard !imageExtensions.contains(ext) else { return false }
        return entry.size > textPreviewByteLimit || previewTooLarge
    }

    /// Decodes a trailing UTF-8 file slice safely even when `seek64` landed mid-multi-byte codepoint.
    nonisolated static func decodeUTF8Tail(_ data: Data, wasTruncatedFromStart: Bool) -> String? {
        if data.isEmpty { return "" }
        guard !data.contains(0) else { return nil }
        if !wasTruncatedFromStart, let full = String(data: data, encoding: .utf8) {
            return full
        }

        let bytes = Array(data)
        var initialTrim = 0
        if wasTruncatedFromStart {
            while initialTrim < min(3, bytes.count) && (bytes[initialTrim] & 0xC0) == 0x80 {
                initialTrim += 1
            }
        }

        for headSkip in initialTrim...min(initialTrim + 3, bytes.count) {
            for tailTrim in 0...min(3, bytes.count - headSkip) {
                let end = bytes.count - tailTrim
                if let decoded = String(bytes: bytes[headSkip..<end], encoding: .utf8) {
                    return decoded
                }
            }
        }
        return nil
    }

    /// Normalizes a user-entered `"Go to Folder…"` target against `currentDirectory`.
    nonisolated static func resolveGoToFolderInput(_ rawInput: String, currentDirectory: String) -> String? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "~" || trimmed.hasPrefix("~/") || trimmed.hasPrefix("/") {
            return trimmed
        }
        let base = currentDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        return SFTPPath.join(base.isEmpty ? "." : base, trimmed)
    }

    /// Pure filtering (hidden dotfiles + search query) and sorting (directories first, then Name, Date Modified, or Size).
    nonisolated static func filterAndSortEntries(
        _ entries: [SFTPEntry],
        query: String = "",
        showHiddenFiles: Bool = true,
        sortField: SortField = .name,
        ascending: Bool? = nil
    ) -> [SFTPEntry] {
        let isAscending = ascending ?? sortField.defaultAscending
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        let filtered = entries.filter { entry in
            if !showHiddenFiles && entry.name.hasPrefix(".") {
                return false
            }
            if !trimmedQuery.isEmpty && !entry.name.localizedCaseInsensitiveContains(trimmedQuery) {
                return false
            }
            return true
        }

        return filtered.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            switch sortField {
            case .name:
                return compareNames(lhs, rhs, ascending: isAscending)
            case .modifiedDate:
                switch (lhs.modifiedAt, rhs.modifiedAt) {
                case let (d1?, d2?) where d1 != d2:
                    return isAscending ? (d1 < d2) : (d1 > d2)
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return compareNames(lhs, rhs, ascending: true)
                }
            case .size:
                if !lhs.isDirectory && !rhs.isDirectory && lhs.size != rhs.size {
                    return isAscending ? (lhs.size < rhs.size) : (lhs.size > rhs.size)
                }
                return compareNames(lhs, rhs, ascending: true)
            }
        }
    }

    private nonisolated static func compareNames(_ lhs: SFTPEntry, _ rhs: SFTPEntry, ascending: Bool) -> Bool {
        let cmp = lhs.name.caseInsensitiveCompare(rhs.name)
        if cmp != .orderedSame {
            return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
        if lhs.name != rhs.name {
            return ascending ? (lhs.name < rhs.name) : (lhs.name > rhs.name)
        }
        return lhs.path < rhs.path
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
    let bridgeIdentity: ObjectIdentifier?
    let theme: TerminalTheme
    let isMutating: Bool
    let refreshToken: Int
    let sortField: SFTPBrowserView.SortField
    let showHiddenFiles: Bool
    let onSelectSortField: (SFTPBrowserView.SortField) -> Void
    let onToggleShowHiddenFiles: () -> Void
    let onRequestGoToFolder: (String) -> Void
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
        SFTPBrowserView.filterAndSortEntries(
            entries,
            query: searchQuery,
            showHiddenFiles: showHiddenFiles,
            sortField: sortField
        )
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

                Menu {
                    Section("Sort By") {
                        ForEach(SFTPBrowserView.SortField.allCases, id: \.self) { field in
                            Button {
                                AppHaptics.impact(.light)
                                onSelectSortField(field)
                            } label: {
                                if sortField == field {
                                    Label(field.title, systemImage: "checkmark")
                                } else {
                                    Text(field.title)
                                }
                            }
                        }
                    }

                    Section("View") {
                        Button {
                            AppHaptics.impact(.light)
                            onToggleShowHiddenFiles()
                        } label: {
                            Label(
                                "Show Hidden Files",
                                systemImage: showHiddenFiles ? "checkmark" : "eye"
                            )
                        }
                    }

                    Section {
                        Button {
                            AppHaptics.impact(.light)
                            onRequestGoToFolder(displayPath)
                        } label: {
                            Label("Go to Folder…", systemImage: "arrow.right.doc.on.clipboard")
                        }
                        .disabled(isLoading || isMutating)
                    }
                } label: {
                    Label("View & Sort Options", systemImage: "ellipsis.circle")
                }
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
        .onChange(of: bridgeIdentity) { oldBridge, newBridge in
            guard oldBridge != nil, newBridge != nil, oldBridge != newBridge else { return }
            Task {
                if displayPath.isEmpty {
                    await loadInitialDirectory()
                } else {
                    await loadDirectory(path: displayPath, isRefresh: true)
                }
            }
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
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: SFTPBrowserView.iconName(for: entry))
                    .font(.title3)
                    .foregroundStyle(entry.isDirectory ? palette.accent : Color.secondary)
                    .frame(width: 28, alignment: .center)

                if entry.isSymlink {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(palette.accent)
                        .padding(2)
                        .background(listRowFill, in: Circle())
                        .offset(x: 3, y: 3)
                }
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if entry.isSymlink {
                        Image(systemName: "link")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Symlink")
                    }
                }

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
            if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView.search(text: searchQuery)
            } else {
                ContentUnavailableView {
                    Label("Only Hidden Files", systemImage: "eye.slash")
                } description: {
                    Text("Hidden dotfiles in \(displayPath) are currently filtered out.")
                } actions: {
                    Button("Show Hidden Files") {
                        onToggleShowHiddenFiles()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                }
            }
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

/// Monospaced `UITextView` wrapper disabling Smart Quotes, Smart Dashes, and Autocorrection so editing
/// `.env`, `nginx.conf`, `.json`, or scripts over SFTP never corrupts ASCII quotes or hyphens.
private struct SFTPMonospacedTextEditor: UIViewRepresentable {
    @Binding var text: String
    let isDark: Bool
    let backgroundColor: UIColor
    let textColor: UIColor

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SFTPMonospacedTextEditor

        init(_ parent: SFTPMonospacedTextEditor) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            if parent.text != textView.text {
                parent.text = textView.text
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.font = UIFont.monospacedSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize,
            weight: .regular
        )
        tv.adjustsFontForContentSizeCategory = true
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.spellCheckingType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.keyboardAppearance = isDark ? .dark : .light
        tv.backgroundColor = backgroundColor
        tv.textColor = textColor
        tv.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 20, right: 12)
        tv.alwaysBounceVertical = true
        tv.text = text
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        if uiView.text != text {
            uiView.text = text
        }
        uiView.keyboardAppearance = isDark ? .dark : .light
        uiView.backgroundColor = backgroundColor
        uiView.textColor = textColor
    }
}

/// File detail / image & text preview / in-place UTF-8 editor / log tail / streaming download & share sheet.
private struct SFTPFileDetailSheet: View {
    let entry: SFTPEntry
    let connection: SSHConnection
    var liveSession: LiveSession? = nil
    var onDidSaveFile: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    @State private var downloadedData: Data?
    @State private var previewImage: UIImage?
    @State private var previewText: String?
    @State private var isTailPreview = false
    @State private var tailStartOffset: UInt64 = 0
    @State private var effectiveFileSize: UInt64?
    @State private var isEditing = false
    @State private var draftText = ""
    @State private var isSavingEdit = false
    @State private var saveErrorMessage: String?
    @State private var previewTooLarge = false
    @State private var isLoadingPreview = false
    @State private var isDownloadingForExport = false
    @State private var downloadProgressStatus: String?
    @State private var errorMessage: String?
    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var previewTask: Task<Void, Never>?
    @State private var saveTask: Task<Void, Never>?
    @State private var exportTask: Task<Void, Never>?
    @State private var shareFile: SFTPShareFile?
    @State private var didStartInitialLoad = false

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var activeConnection: SSHConnection {
        (liveSession?.session as? SSHConnection) ?? connection
    }
    private var bridgeIdentity: ObjectIdentifier? {
        liveSession.map { ObjectIdentifier($0.bridge) }
    }
    private var listRowFill: Color {
        palette.isDark ? palette.cardFill : Color(uiColor: .secondarySystemGroupedBackground)
    }
    private var fileExtension: String { URL(fileURLWithPath: entry.name).pathExtension.lowercased() }
    private var isImageFile: Bool { SFTPBrowserView.imageExtensions.contains(fileExtension) }
    private var previewByteLimit: UInt64 { SFTPBrowserView.previewByteLimit(for: entry.name) }
    private var canPreviewInline: Bool { SFTPBrowserView.canPreviewInline(entry: entry) && !previewTooLarge }
    private var canEditInline: Bool {
        SFTPBrowserView.canEditInline(
            entry: entry,
            isUTF8Text: previewText != nil,
            loadedByteCount: downloadedData?.count,
            isTailPreview: isTailPreview
        )
    }
    private var canLoadLogTail: Bool {
        SFTPBrowserView.canLoadLogTail(entry: entry, previewTooLarge: previewTooLarge)
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    var body: some View {
        NavigationStack {
            Group {
                if isEditing {
                    inlineEditorContent
                } else if let previewImage {
                    imagePreviewContent(previewImage)
                } else if let previewText {
                    textPreviewContent(previewText)
                } else {
                    metadataView
                }
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isEditing && draftText != (previewText ?? ""))
            .toolbar {
                if isEditing {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            cancelEditing()
                        }
                        .disabled(isSavingEdit)
                    }

                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            saveEditedFile()
                        } label: {
                            if isSavingEdit {
                                ProgressView()
                            } else {
                                Text("Save")
                                    .fontWeight(.semibold)
                            }
                        }
                        .disabled(isSavingEdit || draftText == (previewText ?? ""))
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if canEditInline {
                            Button {
                                beginEditing()
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            .disabled(isLoadingPreview || isDownloadingForExport)
                        } else if isTailPreview {
                            Button {
                                startLoadLogTail()
                            } label: {
                                Label("Reload Tail", systemImage: "arrow.clockwise")
                            }
                            .disabled(isLoadingPreview || isDownloadingForExport)
                        }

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
            }
            .task {
                guard !didStartInitialLoad else { return }
                didStartInitialLoad = true
                if canPreviewInline {
                    await loadInlinePreview()
                }
            }
            .onChange(of: bridgeIdentity) { oldBridge, newBridge in
                guard oldBridge != nil, newBridge != nil, oldBridge != newBridge else { return }
                guard !isEditing, previewImage == nil, previewText == nil, canPreviewInline else { return }
                previewTask?.cancel()
                previewTask = Task { @MainActor in
                    defer { previewTask = nil }
                    await loadInlinePreview()
                }
            }
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
                previewTask?.cancel()
                previewTask = nil
                saveTask?.cancel()
                saveTask = nil
                exportTask?.cancel()
                exportTask = nil
                shareFile?.cleanup()
                shareFile = nil
            }
            .alert(
                "Could Not Save File",
                isPresented: Binding(
                    get: { saveErrorMessage != nil },
                    set: { if !$0 { saveErrorMessage = nil } }
                )
            ) {
                Button("OK") {}
            } message: {
                Text(saveErrorMessage ?? "")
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

    private var inlineEditorContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "pencil.line")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.accent)
                Text("Editing \(entry.path)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Text(Self.byteFormatter.string(fromByteCount: Int64(draftText.utf8.count)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)

            Divider()

            SFTPMonospacedTextEditor(
                text: $draftText,
                isDark: theme.isDark,
                backgroundColor: UIColor(theme.backgroundColor),
                textColor: UIColor(theme.foregroundColor)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.backgroundColor)
        }
    }

    private func textPreviewContent(_ text: String) -> some View {
        VStack(spacing: 0) {
            metadataBanner
            if isTailPreview {
                HStack(spacing: 8) {
                    Image(systemName: "text.append")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    Text(
                        tailStartOffset > 0
                            ? "Showing last \(Self.byteFormatter.string(fromByteCount: Int64(text.utf8.count))) (Log Tail · Read-only)"
                            : "Log Tail Preview"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(palette.pillFill(for: palette.accent))
            }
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

            if canEditInline {
                Button {
                    beginEditing()
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isDownloadingForExport)
            }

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
                        } else if canLoadLogTail {
                            Button {
                                startLoadLogTail()
                            } label: {
                                Label("Load Last 64 KB (Log Tail)", systemImage: "text.append")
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
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Files larger than \(Self.byteFormatter.string(fromByteCount: Int64(previewByteLimit))) are not previewed in full inline. Load the last 64 KB to inspect recent log lines, or tap Download / Share below to stream the full file.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        if canLoadLogTail {
                            Button {
                                startLoadLogTail()
                            } label: {
                                Label("Load Last 64 KB (Log Tail)", systemImage: "text.append")
                                    .fontWeight(.medium)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.accent)
                            .controlSize(.small)
                        }
                    }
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
        let byteCount = effectiveFileSize ?? entry.size
        var parts = [Self.byteFormatter.string(fromByteCount: Int64(clamping: byteCount))]
        if let modifiedAt = entry.modifiedAt {
            parts.append(modifiedAt.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }

    private func beginEditing() {
        guard let previewText, canEditInline else { return }
        AppHaptics.impact(.light)
        draftText = previewText
        isEditing = true
    }

    private func cancelEditing() {
        AppHaptics.impact(.light)
        isEditing = false
        draftText = previewText ?? ""
    }

    private func saveEditedFile() {
        guard !isSavingEdit else { return }
        let updatedText = draftText
        let payload = Data(updatedText.utf8)
        let mode = (entry.permissions & 0o7777) != 0 ? Int(entry.permissions & 0o7777) : 0o644
        isSavingEdit = true
        saveErrorMessage = nil

        saveTask?.cancel()
        saveTask = Task { @MainActor in
            defer {
                isSavingEdit = false
                saveTask = nil
            }
            do {
                try await activeConnection.sftpUploadFile(
                    data: payload,
                    remotePath: entry.path,
                    permissions: mode,
                    exclusive: false
                )
                guard !Task.isCancelled else { return }
                downloadedData = payload
                previewText = updatedText
                effectiveFileSize = UInt64(payload.count)
                isTailPreview = false
                isEditing = false
                AppHaptics.notify(.success)
                onDidSaveFile?()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                AppHaptics.notify(.error)
                saveErrorMessage = error.localizedDescription
            }
        }
    }

    private func startLoadLogTail() {
        previewTask?.cancel()
        previewTask = Task { @MainActor in
            defer { previewTask = nil }
            await loadLogTailPreview()
        }
    }

    private func loadLogTailPreview() async {
        isLoadingPreview = true
        errorMessage = nil
        defer { isLoadingPreview = false }

        do {
            let slice = try await activeConnection.sftpReadFileTail(
                remotePath: entry.path,
                maxBytes: SFTPBrowserView.logTailByteCount
            )
            guard !Task.isCancelled else { return }
            if let text = SFTPBrowserView.decodeUTF8Tail(slice.data, wasTruncatedFromStart: slice.wasTruncated) {
                downloadedData = nil
                previewImage = nil
                previewText = text
                isTailPreview = true
                tailStartOffset = slice.startOffset
                effectiveFileSize = slice.totalSize > 0 ? slice.totalSize : entry.size
            } else {
                previewImage = nil
                previewText = nil
                isTailPreview = false
                errorMessage = "Binary file — log tail preview is only available for UTF-8 text files."
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func loadInlinePreview() async {
        isLoadingPreview = true
        errorMessage = nil
        defer { isLoadingPreview = false }

        do {
            let data = try await activeConnection.sftpDownloadFile(
                remotePath: entry.path,
                maxBytes: Int(previewByteLimit)
            )
            guard !Task.isCancelled else { return }
            downloadedData = data
            effectiveFileSize = UInt64(data.count)
            isTailPreview = false
            tailStartOffset = 0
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
            _ = try await activeConnection.sftpDownloadFile(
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
        case goToFolder
        case rename(SFTPEntry)
        case delete(SFTPEntry)
        case overwrite(SFTPBrowserView.PendingUpload)
        case error(String)

        var title: String {
            switch self {
            case .newFolder: "New Folder"
            case .goToFolder: "Go to Folder"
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
    @Binding var showingGoToFolderAlert: Bool
    @Binding var goToFolderText: String
    @Binding var showingRenameAlert: Bool
    @Binding var renamingEntry: SFTPEntry?
    @Binding var renameText: String
    @Binding var deletingEntry: SFTPEntry?
    @Binding var pendingOverwriteUpload: SFTPBrowserView.PendingUpload?
    @Binding var actionError: String?
    let onCreateFolder: (String) -> Void
    let onGoToFolder: (String) -> Void
    let onRename: (SFTPEntry, String) -> Void
    let onDelete: (SFTPEntry) -> Void
    let onConfirmOverwrite: (SFTPBrowserView.PendingUpload) -> Void

    @State private var presentedAlert: ActiveAlert?
    @State private var syncAlertTask: Task<Void, Never>?

    private var isNewFolderNameValid: Bool {
        SFTPBrowserView.isValidEntryName(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var isGoToFolderValid: Bool {
        !goToFolderText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

                case .goToFolder:
                    TextField("/etc/nginx or ~/projects", text: $goToFolderText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Go") {
                        onGoToFolder(goToFolderText)
                    }
                    .disabled(!isGoToFolderValid)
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
                case .goToFolder:
                    Text("Enter an absolute remote path (such as /var/log) or ~/ path.")
                case .rename(let entry):
                    Text("Enter a new name for \"\(entry.name)\".")
                case .delete(let entry):
                    if entry.isSymlink {
                        Text("This removes the symbolic link \"\(entry.name)\" without deleting its target.")
                    } else if entry.isDirectory {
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
            .onChange(of: showingGoToFolderAlert) { _, _ in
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
        if showingGoToFolderAlert {
            return .goToFolder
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
        case .goToFolder:
            showingGoToFolderAlert = false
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
