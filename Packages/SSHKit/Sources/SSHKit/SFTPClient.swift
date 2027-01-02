import Foundation
import CLibSSH2

/// A single entry returned by SFTP directory listing.
public struct SFTPEntry: Sendable, Equatable, Identifiable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let size: UInt64
    public let permissions: UInt32
    public let modifiedAt: Date?

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        isSymlink: Bool = false,
        size: UInt64 = 0,
        permissions: UInt32 = 0,
        modifiedAt: Date? = nil
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.size = size
        self.permissions = permissions
        self.modifiedAt = modifiedAt
    }
}

extension SFTPEntry {
    /// Returns a copy of a symlink entry updated with resolved target metadata while preserving `isSymlink`.
    public func resolvingSymlinkTarget(
        isDirectory targetIsDirectory: Bool,
        size targetSize: UInt64? = nil,
        permissions targetPermissions: UInt32? = nil,
        modifiedAt targetModifiedAt: Date? = nil
    ) -> SFTPEntry {
        SFTPUtil.resolvingSymlinkTarget(
            entry: self,
            targetIsDirectory: targetIsDirectory,
            targetSize: targetSize,
            targetPermissions: targetPermissions,
            targetModifiedAt: targetModifiedAt
        )
    }
}

/// A trailing slice of a remote file read via SFTP `fstat` + `seek64`.
public struct SFTPTailSlice: Sendable, Equatable {
    public let data: Data
    public let totalSize: UInt64
    public let startOffset: UInt64

    public var wasTruncated: Bool { startOffset > 0 }

    public init(data: Data, totalSize: UInt64, startOffset: UInt64) {
        self.data = data
        self.totalSize = totalSize
        self.startOffset = startOffset
    }
}

/// Pure POSIX-style path helpers and entry sorting for SFTP paths.
public enum SFTPPath {
    /// Joins a directory path and a child entry name without duplicating slashes.
    public static func join(_ dir: String, _ name: String) -> String {
        let cleanName = name.hasPrefix("/") ? String(name.drop(while: { $0 == "/" })) : name
        if dir.isEmpty {
            return name
        }
        if cleanName.isEmpty {
            return dir
        }
        var base = dir
        while base.count > 1 && base.hasSuffix("/") {
            base.removeLast()
        }
        if base == "/" {
            return "/" + cleanName
        }
        return base + "/" + cleanName
    }

    /// Returns the parent directory of `path` using POSIX semantics.
    public static func parent(of path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        if p.isEmpty || p == "/" {
            return "/"
        }
        guard let slash = p.lastIndex(of: "/") else {
            return "."
        }
        let prefix = p[..<slash]
        if prefix.isEmpty || prefix.allSatisfy({ $0 == "/" }) {
            return "/"
        }
        return String(prefix)
    }

    /// Sorts entries with directories first, then case-insensitively by name.
    public static func sortEntries(_ entries: [SFTPEntry]) -> [SFTPEntry] {
        entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let cmp = lhs.name.caseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            if lhs.name != rhs.name {
                return lhs.name < rhs.name
            }
            return lhs.path < rhs.path
        }
    }
}

/// Errors produced by SFTP operations on `SSHConnection`.
public enum SFTPError: Error, Equatable, Sendable, LocalizedError {
    case notConnected
    case initFailed(String)
    case ioFailed(String)
    case fileTooLarge(Int)
    case notFound(String)
    case permissionDenied(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "SSH connection is not connected."
        case .initFailed(let message):
            return "Failed to initialize SFTP subsystem: \(message)"
        case .ioFailed(let message):
            return message
        case .fileTooLarge(let size):
            return "File exceeds maximum allowed size (\(size) bytes)."
        case .notFound(let path):
            return "Remote path not found: \(path)"
        case .permissionDenied(let path):
            return "Permission denied: \(path)"
        }
    }

    /// Maps a `LIBSSH2_FX_*` SFTP protocol status code to a clear, human-readable `SFTPError`.
    public static func fromStatus(_ status: UInt, context: String, isDirectoryDelete: Bool = false) -> SFTPError {
        switch status {
        case UInt(LIBSSH2_FX_OK):
            return .ioFailed("Operation completed with unexpected status for \(context).")
        case UInt(LIBSSH2_FX_EOF):
            return .ioFailed("Unexpected end of file while accessing \(context).")
        case UInt(LIBSSH2_FX_NO_SUCH_FILE), UInt(LIBSSH2_FX_NO_SUCH_PATH):
            return .notFound(context)
        case UInt(LIBSSH2_FX_PERMISSION_DENIED):
            return .permissionDenied(context)
        case UInt(LIBSSH2_FX_FAILURE):
            if isDirectoryDelete {
                return .ioFailed("Could not remove directory \"\(context)\" — ensure the directory is empty.")
            }
            return .ioFailed("Remote SFTP operation failed for \"\(context)\" (the target may already exist, be non-empty, or reject this change).")
        case UInt(LIBSSH2_FX_BAD_MESSAGE):
            return .ioFailed("Malformed SFTP message received from server while accessing \(context).")
        case UInt(LIBSSH2_FX_NO_CONNECTION):
            return .ioFailed("No active SFTP connection while accessing \(context).")
        case UInt(LIBSSH2_FX_CONNECTION_LOST):
            return .ioFailed("SFTP connection to the server was lost while accessing \(context).")
        case UInt(LIBSSH2_FX_OP_UNSUPPORTED):
            return .ioFailed("This SFTP operation is not supported by the remote server (\(context)).")
        case UInt(LIBSSH2_FX_INVALID_HANDLE):
            return .ioFailed("Invalid or expired SFTP file handle for \(context).")
        case UInt(LIBSSH2_FX_FILE_ALREADY_EXISTS):
            return .ioFailed("A file or folder already exists at \(context).")
        case UInt(LIBSSH2_FX_WRITE_PROTECT):
            return .ioFailed("Remote filesystem is write-protected (\(context)).")
        case UInt(LIBSSH2_FX_NO_MEDIA):
            return .ioFailed("No storage media is available on remote path \(context).")
        case UInt(LIBSSH2_FX_NO_SPACE_ON_FILESYSTEM):
            return .ioFailed("No space left on remote filesystem (\(context)).")
        case UInt(LIBSSH2_FX_QUOTA_EXCEEDED):
            return .ioFailed("Disk quota exceeded on remote server (\(context)).")
        case UInt(LIBSSH2_FX_UNKNOWN_PRINCIPAL):
            return .ioFailed("Unknown file owner or group principal for \(context).")
        case UInt(LIBSSH2_FX_LOCK_CONFLICT):
            return .ioFailed("Remote file is locked by another process (\(context)).")
        case UInt(LIBSSH2_FX_DIR_NOT_EMPTY):
            return .ioFailed("Directory is not empty: \(context).")
        case UInt(LIBSSH2_FX_NOT_A_DIRECTORY):
            return .ioFailed("Remote path is not a directory: \(context).")
        case UInt(LIBSSH2_FX_INVALID_FILENAME):
            return .ioFailed("Invalid remote filename: \(context).")
        case UInt(LIBSSH2_FX_LINK_LOOP):
            return .ioFailed("Too many levels of symbolic links (link loop) at \(context).")
        default:
            return .ioFailed("Remote SFTP error (code \(status)) while accessing \(context).")
        }
    }
}

enum SFTPUtil {
    /// Normalizes shorthand roots (`""`, `"."`, `"~"`, `"~/..."`) for SFTP `realpath`.
    static func realpathInput(for path: String) -> String {
        if path.isEmpty || path == "." || path == "~" {
            return "."
        }
        if path.hasPrefix("~/") {
            let rest = String(path.dropFirst(2))
            return rest.isEmpty ? "." : rest
        }
        return path
    }

    static func shouldResolveBeforeListing(_ path: String) -> Bool {
        path.isEmpty || path == "." || path == "~" || path.hasPrefix("~/")
    }

    /// Builds an `SFTPEntry` from a directory path, filename, and `LIBSSH2_SFTP_ATTRIBUTES`.
    static func makeEntry(directory: String, name: String, attrs: LIBSSH2_SFTP_ATTRIBUTES) -> SFTPEntry {
        let hasPerms = (attrs.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS)) != 0
        let perms = hasPerms ? UInt32(truncatingIfNeeded: attrs.permissions) : 0
        let fileType = perms & UInt32(LIBSSH2_SFTP_S_IFMT)
        let isDirectory = hasPerms && fileType == UInt32(LIBSSH2_SFTP_S_IFDIR)
        let isSymlink = hasPerms && fileType == UInt32(LIBSSH2_SFTP_S_IFLNK)
        let size = (attrs.flags & UInt(LIBSSH2_SFTP_ATTR_SIZE)) != 0 ? UInt64(attrs.filesize) : 0
        let modifiedAt: Date? = (attrs.flags & UInt(LIBSSH2_SFTP_ATTR_ACMODTIME)) != 0
            ? Date(timeIntervalSince1970: TimeInterval(attrs.mtime))
            : nil
        return SFTPEntry(
            name: name,
            path: SFTPPath.join(directory, name),
            isDirectory: isDirectory,
            isSymlink: isSymlink,
            size: size,
            permissions: perms,
            modifiedAt: modifiedAt
        )
    }

    /// Merges resolved `STAT` target attributes onto a symlink `SFTPEntry`, setting `isDirectory = true`
    /// for symlinked directories while preserving `isSymlink = true` for UI badge rendering.
    static func resolvingSymlinkTarget(
        entry: SFTPEntry,
        targetAttrs: LIBSSH2_SFTP_ATTRIBUTES
    ) -> SFTPEntry {
        let hasPerms = (targetAttrs.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS)) != 0
        let targetPerms = hasPerms ? UInt32(truncatingIfNeeded: targetAttrs.permissions) : nil
        let targetIsDir = hasPerms && ((targetPerms ?? 0) & UInt32(LIBSSH2_SFTP_S_IFMT)) == UInt32(LIBSSH2_SFTP_S_IFDIR)
        let targetSize: UInt64? = (targetAttrs.flags & UInt(LIBSSH2_SFTP_ATTR_SIZE)) != 0
            ? UInt64(targetAttrs.filesize)
            : nil
        let targetModifiedAt: Date? = (targetAttrs.flags & UInt(LIBSSH2_SFTP_ATTR_ACMODTIME)) != 0
            ? Date(timeIntervalSince1970: TimeInterval(targetAttrs.mtime))
            : nil
        return resolvingSymlinkTarget(
            entry: entry,
            targetIsDirectory: targetIsDir,
            targetSize: targetSize,
            targetPermissions: targetPerms,
            targetModifiedAt: targetModifiedAt
        )
    }

    static func resolvingSymlinkTarget(
        entry: SFTPEntry,
        targetIsDirectory: Bool,
        targetSize: UInt64? = nil,
        targetPermissions: UInt32? = nil,
        targetModifiedAt: Date? = nil
    ) -> SFTPEntry {
        SFTPEntry(
            name: entry.name,
            path: entry.path,
            isDirectory: targetIsDirectory,
            isSymlink: entry.isSymlink,
            size: targetSize ?? entry.size,
            permissions: targetPermissions ?? entry.permissions,
            modifiedAt: targetModifiedAt ?? entry.modifiedAt
        )
    }

    static func mapStatus(_ status: UInt, context: String, isDirectoryDelete: Bool = false) -> SFTPError {
        SFTPError.fromStatus(status, context: context, isDirectoryDelete: isDirectoryDelete)
    }

    static let streamChunkSize = 64 * 1024
    static let defaultProgressStride: Int64 = 256 * 1024

    static func uploadOpenFlags(exclusive: Bool) -> UInt {
        var flags = UInt(LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT | LIBSSH2_FXF_TRUNC)
        if exclusive {
            flags |= UInt(LIBSSH2_FXF_EXCL)
        }
        return flags
    }

    static func sftpLength(byteCount: Int) throws -> UInt32 {
        guard let len = UInt32(exactly: byteCount) else {
            throw SFTPError.ioFailed("Remote path exceeds maximum SFTP length")
        }
        return len
    }

    static func pathLength(_ path: String) throws -> UInt32 {
        try sftpLength(byteCount: path.utf8.count)
    }
}

/// Throttles streaming SFTP progress callbacks so UI updates fire every `stride` bytes plus the final byte count.
struct SFTPProgressThrottle: Sendable {
    let stride: Int64
    private(set) var lastReportedBytes: Int64 = -1

    init(stride: Int64 = SFTPUtil.defaultProgressStride) {
        self.stride = max(1, stride)
    }

    mutating func shouldReport(totalBytes: Int64, isFinal: Bool = false) -> Bool {
        if isFinal {
            guard lastReportedBytes != totalBytes else { return false }
            lastReportedBytes = totalBytes
            return true
        }
        let baseline = max(lastReportedBytes, 0)
        guard totalBytes - baseline >= stride else { return false }
        lastReportedBytes = totalBytes
        return true
    }
}
