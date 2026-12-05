import XCTest
import Foundation
import SSHKit
@testable import TermApp

final class SFTPStreamingTests: XCTestCase {
    func testFormatTransferStatusWithKnownTotal() {
        let formatted = SFTPBrowserView.formatTransferStatus(
            verb: "Uploading",
            fileName: "backup.tar.gz",
            transferredBytes: 50 * 1_000_000,
            totalBytes: 2_000_000_000
        )
        let expectedSent = ByteCountFormatter.string(fromByteCount: 50 * 1_000_000, countStyle: .file)
        let expectedTotal = ByteCountFormatter.string(fromByteCount: 2_000_000_000, countStyle: .file)
        XCTAssertEqual(formatted, "Uploading backup.tar.gz (\(expectedSent) / \(expectedTotal))")
    }

    func testFormatTransferStatusWithoutTotal() {
        let inProgress = SFTPBrowserView.formatTransferStatus(
            verb: "Downloading",
            fileName: "stream.log",
            transferredBytes: 12_500_000,
            totalBytes: nil
        )
        let expected = ByteCountFormatter.string(fromByteCount: 12_500_000, countStyle: .file)
        XCTAssertEqual(inProgress, "Downloading stream.log (\(expected))")

        let initial = SFTPBrowserView.formatTransferStatus(
            verb: "Uploading",
            fileName: "movie.mov",
            transferredBytes: 0,
            totalBytes: nil
        )
        XCTAssertEqual(initial, "Uploading movie.mov…")
    }

    func testInlinePreviewCapsSeparateFromUnlimitedStreaming() {
        XCTAssertEqual(SFTPBrowserView.previewByteLimit(for: "notes.txt"), SFTPBrowserView.textPreviewByteLimit)
        XCTAssertEqual(SFTPBrowserView.previewByteLimit(for: "photo.PNG"), SFTPBrowserView.imagePreviewByteLimit)

        let smallText = SFTPEntry(name: "README.md", path: "/README.md", isDirectory: false, size: 128 * 1024)
        XCTAssertTrue(SFTPBrowserView.canPreviewInline(entry: smallText))

        let hugeText = SFTPEntry(name: "app.log", path: "/app.log", isDirectory: false, size: 500 * 1024 * 1024)
        XCTAssertFalse(SFTPBrowserView.canPreviewInline(entry: hugeText))

        let mediumImage = SFTPEntry(name: "diagram.png", path: "/diagram.png", isDirectory: false, size: 8 * 1024 * 1024)
        XCTAssertTrue(SFTPBrowserView.canPreviewInline(entry: mediumImage))

        let hugeImage = SFTPEntry(name: "raw.png", path: "/raw.png", isDirectory: false, size: 25 * 1024 * 1024)
        XCTAssertFalse(SFTPBrowserView.canPreviewInline(entry: hugeImage))

        let hugeArchive = SFTPEntry(name: "dataset.tar.zst", path: "/dataset.tar.zst", isDirectory: false, size: 5 * 1024 * 1024 * 1024)
        XCTAssertFalse(SFTPBrowserView.canPreviewInline(entry: hugeArchive))

        let folder = SFTPEntry(name: "logs", path: "/logs", isDirectory: true, size: 0)
        XCTAssertFalse(SFTPBrowserView.canPreviewInline(entry: folder))
    }

    func testDownloadDestinationCreatesUniquePathsAndPreservesValidFilename() {
        let first = SFTPBrowserView.makeDownloadDestination(fileName: "archive.tar.gz")
        let second = SFTPBrowserView.makeDownloadDestination(fileName: "archive.tar.gz")
        XCTAssertNotEqual(first.cleanupDirectory, second.cleanupDirectory)
        XCTAssertEqual(first.url.lastPathComponent, "archive.tar.gz")
        XCTAssertEqual(second.url.lastPathComponent, "archive.tar.gz")

        let sanitized = SFTPBrowserView.makeDownloadDestination(fileName: "../evil")
        XCTAssertEqual(sanitized.url.lastPathComponent, "download")
    }

    func testPendingUploadReferencesLocalURLWithoutInMemoryData() {
        let url = URL(fileURLWithPath: "/tmp/huge-archive.iso")
        let pending = SFTPBrowserView.PendingUpload(
            localURL: url,
            fileName: "huge-archive.iso",
            targetDirectory: "/srv/uploads"
        )
        XCTAssertEqual(pending.localURL, url)
        XCTAssertEqual(pending.fileName, "huge-archive.iso")
        XCTAssertEqual(pending.targetDirectory, "/srv/uploads")
    }
}
