import Foundation
import PhotosUI
import SwiftUI
import UIKit

/// Errors raised when preparing or uploading an image attachment from the agent chat composer.
enum AgentComposerMediaError: LocalizedError, Equatable, Sendable {
    case hostUnavailable
    case loadFailed
    case invalidImage
    case fileTooLarge
    case encodingFailed
    case uploadFailed(String)

    var errorDescription: String? {
        switch self {
        case .hostUnavailable:
            "Host is unavailable for image upload."
        case .loadFailed:
            "Could not load the selected image."
        case .invalidImage:
            "The selected item is not a valid image."
        case .fileTooLarge:
            "The selected image exceeds the 50 MB size limit."
        case .encodingFailed:
            "Could not encode the image for upload."
        case .uploadFailed(let detail):
            detail.isEmpty ? "Failed to upload image over SSH." : detail
        }
    }
}

/// Metadata for an image successfully uploaded to the remote host.
struct AgentRemoteImageAttachment: Equatable, Sendable {
    let remotePath: String
    let byteCount: Int
    let fileExtension: String
}

/// Pure, unit-testable helper for resizing, encoding, and uploading images over SSH
/// via `AgentAuthHelper.exec` so attachments work for both live and detached tmux sessions.
enum AgentComposerMedia {
    static let maxLongestEdge: CGFloat = 2048
    static let maxPNGBytes = 2 * 1024 * 1024
    static let maxRawBytes = 50 * 1024 * 1024
    static let defaultChunkSize = 48_000

    /// Generates a safe POSIX temporary path under `/tmp/ambertty-attach-...`.
    static func makeRemotePath(
        timestamp: TimeInterval = Date().timeIntervalSince1970,
        suffix: String = String(UUID().uuidString.prefix(6)).lowercased(),
        fileExtension: String = "png"
    ) -> String {
        let ts = max(0, Int(timestamp))
        let safeSuffix = sanitizeToken(suffix)
        let rawExt = sanitizeToken(fileExtension.lowercased())
        let safeExt = rawExt.isEmpty ? "png" : rawExt
        if safeSuffix.isEmpty {
            return "/tmp/ambertty-attach-\(ts).\(safeExt)"
        }
        return "/tmp/ambertty-attach-\(ts)-\(safeSuffix).\(safeExt)"
    }

    /// POSIX single-quote shell escaping.
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Builds a single-shot POSIX command that decodes `base64Payload` into `remotePath` with `0600` permissions.
    static func uploadCommand(base64Payload: String, remotePath: String) -> String {
        let quotedPayload = shellQuote(base64Payload)
        let quotedPath = shellQuote(remotePath)
        return "umask 077 && printf '%s' \(quotedPayload) | (base64 -d 2>/dev/null || base64 -D) > \(quotedPath)"
    }

    /// Splits large base64 payloads into safe argv-sized SSH exec commands when needed.
    static func uploadCommands(
        base64Payload: String,
        remotePath: String,
        chunkSize: Int = defaultChunkSize
    ) -> [String] {
        let effectiveChunkSize = max(1024, chunkSize)
        if base64Payload.count <= effectiveChunkSize {
            return [uploadCommand(base64Payload: base64Payload, remotePath: remotePath)]
        }

        let stagingPath = "\(remotePath).b64"
        let quotedStaging = shellQuote(stagingPath)
        let quotedPath = shellQuote(remotePath)

        var commands: [String] = []
        var cursor = base64Payload.startIndex
        var isFirst = true

        while cursor < base64Payload.endIndex {
            let end = base64Payload.index(cursor, offsetBy: effectiveChunkSize, limitedBy: base64Payload.endIndex)
                ?? base64Payload.endIndex
            let chunk = String(base64Payload[cursor..<end])
            let quotedChunk = shellQuote(chunk)
            if isFirst {
                commands.append("umask 077 && printf '%s' \(quotedChunk) > \(quotedStaging)")
                isFirst = false
            } else {
                commands.append("printf '%s' \(quotedChunk) >> \(quotedStaging)")
            }
            cursor = end
        }

        commands.append(
            "umask 077 && (base64 -d \(quotedStaging) 2>/dev/null || base64 -D \(quotedStaging)) > \(quotedPath) && rm -f \(quotedStaging)"
        )
        return commands
    }

    /// Cleanly appends a remote image path into a composer draft string with surrounding spacing.
    static func appendRemotePath(_ remotePath: String, to draft: String) -> String {
        let trimmedPath = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return draft }
        if draft.isEmpty {
            return "\(trimmedPath) "
        }
        if draft.last?.isWhitespace == true {
            return "\(draft)\(trimmedPath) "
        }
        return "\(draft) \(trimmedPath) "
    }

    /// Resizes `image` if its longest edge exceeds `maxLongestEdge` and encodes as PNG (falling back to JPEG if > 2 MB).
    nonisolated static func encodeImage(_ image: UIImage) throws -> (data: Data, fileExtension: String) {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        guard pixelWidth > 0, pixelHeight > 0 else {
            throw AgentComposerMediaError.invalidImage
        }

        let longestEdge = max(pixelWidth, pixelHeight)
        let scaleFactor = longestEdge > maxLongestEdge ? (maxLongestEdge / longestEdge) : 1.0
        let targetSize = CGSize(
            width: max(1, (pixelWidth * scaleFactor).rounded()),
            height: max(1, (pixelHeight * scaleFactor).rounded())
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false

        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        let pngData = rendered.pngData()
        if let pngData, pngData.count <= maxPNGBytes {
            return (pngData, "png")
        }
        if let jpegData = rendered.jpegData(compressionQuality: 0.85) {
            return (jpegData, "jpg")
        }
        if let pngData {
            return (pngData, "png")
        }
        throw AgentComposerMediaError.encodingFailed
    }

    /// Loads a `PhotosPickerItem`, resizes/encodes off the main actor, and uploads it to `/tmp/ambertty-attach-...`.
    static func upload(
        item: PhotosPickerItem,
        target: AgentHostTarget
    ) async throws -> AgentRemoteImageAttachment {
        guard let rawData = try await item.loadTransferable(type: Data.self) else {
            throw AgentComposerMediaError.loadFailed
        }
        guard rawData.count <= maxRawBytes else {
            throw AgentComposerMediaError.fileTooLarge
        }

        let prepared = try await Task.detached(priority: .userInitiated) {
            let attachment = try PhotoAttachmentUploader.prepareAttachment(from: rawData)
            let ext = (attachment.filename as NSString).pathExtension.lowercased()
            return (data: attachment.data, fileExtension: ext.isEmpty ? "png" : ext)
        }.value

        return try await uploadEncoded(
            data: prepared.data,
            fileExtension: prepared.fileExtension,
            target: target
        )
    }

    /// Resizes/encodes a `UIImage` (e.g. from clipboard) and uploads it to `/tmp/ambertty-attach-...`.
    static func upload(
        image: UIImage,
        target: AgentHostTarget
    ) async throws -> AgentRemoteImageAttachment {
        let prepared = try await Task.detached(priority: .userInitiated) {
            try encodeImage(image)
        }.value

        return try await uploadEncoded(
            data: prepared.data,
            fileExtension: prepared.fileExtension,
            target: target
        )
    }

    // MARK: - Private Helpers

    private static func uploadEncoded(
        data: Data,
        fileExtension: String,
        target: AgentHostTarget
    ) async throws -> AgentRemoteImageAttachment {
        let remotePath = makeRemotePath(fileExtension: fileExtension)
        let base64 = data.base64EncodedString()
        let commands = uploadCommands(base64Payload: base64, remotePath: remotePath)

        for command in commands {
            let result = try await AgentAuthHelper.exec(command, on: target, timeout: .seconds(15))
            guard result.exitCode == 0 else {
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw AgentComposerMediaError.uploadFailed(
                    stderr.isEmpty ? "Image upload failed (exit \(result.exitCode))." : stderr
                )
            }
        }

        return AgentRemoteImageAttachment(
            remotePath: remotePath,
            byteCount: data.count,
            fileExtension: fileExtension
        )
    }

    private static func sanitizeToken(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics
        return String(raw.unicodeScalars.filter { allowed.contains($0) })
    }
}
