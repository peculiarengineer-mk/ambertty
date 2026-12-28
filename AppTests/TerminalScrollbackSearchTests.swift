import Foundation
import os
import SSHKit
import Store
import SwiftUI
import TermUI
import UIKit
import XCTest
@testable import TermApp

final class TerminalScrollbackSearchTests: XCTestCase {
    // MARK: - ANSI & Control Sequence Stripping

    func testStripANSIRemovesSGRTruecolorOSCAndCarriageOverwrites() {
        let colored = "\u{1B}[38;2;245;158;11m\u{1B}[1mWARNING:\u{1B}[0m high memory on \u{1B}[36mprod-db-01\u{1B}[0m"
        XCTAssertEqual(
            TerminalScrollbackSearcher.stripANSI(colored),
            "WARNING: high memory on prod-db-01"
        )

        // OSC 8 hyperlink + OSC 0 title + BEL/ST terminators
        let oscLine = "\u{1B}]0;keith@server:~/app\u{07}See \u{1B}]8;;https://example.com/logs\u{1B}\\server.log\u{1B}]8;;\u{1B}\\ now"
        XCTAssertEqual(
            TerminalScrollbackSearcher.stripANSI(oscLine),
            "See server.log now"
        )

        // Spinner carriage-return overwrite + CSI K erase-to-end-of-line
        let spinner = "⠋ Running test suite (12/80)...\r\u{1B}[K✓ All 80 tests passed in 1.42s"
        XCTAssertEqual(
            TerminalScrollbackSearcher.stripANSI(spinner),
            "✓ All 80 tests passed in 1.42s"
        )

        // Cursor forward (CSI C) + backspace overwrite
        let cursorMoves = "PID\u{1B}[3CCMD\nabx\u{08}c"
        XCTAssertEqual(
            TerminalScrollbackSearcher.stripANSI(cursorMoves),
            "PID   CMD\nabc"
        )
    }

    func testLinesFromRawOutputSplitsAndTrimsTrailingBlankLinesOnly() {
        let raw = "\u{1B}[32m$ git status\u{1B}[0m\r\n\r\nOn branch main\r\n\r\n\r\n"
        let lines = TerminalScrollbackSearcher.lines(fromRawOutput: raw)
        XCTAssertEqual(lines, ["$ git status", "", "On branch main"])
    }

    // MARK: - Case-Insensitive Matching, Line Numbers, Context & Highlight Ranges

    func testCaseInsensitiveSearchReturnsLineNumbersNeighborsAndHighlightRanges() {
        let rawLines = [
            "\u{1B}[90m[12:00:01]\u{1B}[0m Starting worker pool",
            "\u{1B}[31m[12:00:02] Error:\u{1B}[0m failed to bind port 5432 (address in use; fatal error)",
            "[12:00:03] Retrying with fallback port 5433",
            "",
            "\u{1B}[33m[12:00:05] eRrOr:\u{1B}[0m timeout contacting upstream",
        ]

        let matches = TerminalScrollbackSearcher.search(lines: rawLines, query: "error")
        XCTAssertEqual(matches.count, 3)

        // First match on line 2 ("Error")
        let first = matches[0]
        XCTAssertEqual(first.lineIndex, 1)
        XCTAssertEqual(first.lineNumber, 2)
        XCTAssertEqual(first.columnOffset, 11)
        XCTAssertEqual(first.matchLength, 5)
        XCTAssertEqual(first.previousLineText, "[12:00:01] Starting worker pool")
        XCTAssertEqual(first.nextLineText, "[12:00:03] Retrying with fallback port 5433")
        XCTAssertEqual(first.matchedSubstring, "Error")
        if let lineRange = first.highlightRangeInLine {
            XCTAssertEqual(String(first.lineText[lineRange]), "Error")
        } else {
            XCTFail("Expected non-nil highlightRangeInLine")
        }

        // Second match on the same line 2 ("error" at the end)
        let second = matches[1]
        XCTAssertEqual(second.lineIndex, 1)
        XCTAssertEqual(second.lineNumber, 2)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(second.matchedSubstring, "error")

        // Third match on last line 5 ("eRrOr") — previous line is intentional empty string, next line is nil
        let third = matches[2]
        XCTAssertEqual(third.lineIndex, 4)
        XCTAssertEqual(third.lineNumber, 5)
        XCTAssertEqual(third.previousLineText, "")
        XCTAssertNil(third.nextLineText)
        XCTAssertEqual(third.matchedSubstring, "eRrOr")
    }

    func testLongLinePreviewWindowsAroundMatchWithAccurateHighlightRange() {
        let prefix = String(repeating: "a", count: 90)
        let suffix = String(repeating: "z", count: 90)
        let longLine = "\(prefix)NEEDLE_TOKEN\(suffix)"

        let matches = TerminalScrollbackSearcher.search(
            lines: [longLine],
            query: "needle_token",
            maxPreviewLength: 40
        )
        XCTAssertEqual(matches.count, 1)
        let match = matches[0]
        XCTAssertTrue(match.previewText.hasPrefix("…"))
        XCTAssertTrue(match.previewText.hasSuffix("…"))
        XCTAssertLessThanOrEqual(match.previewText.count, 42)
        XCTAssertEqual(match.matchedSubstring, "NEEDLE_TOKEN")
    }

    func testUnicodeAndEmojiLinesSliceHighlightRangesSafely() {
        let lines = [
            "🚀 Deploying service — status: Ready",
            "İstanbul gateway 🚀 timeout warning",
        ]
        let matches = TerminalScrollbackSearcher.search(lines: lines, query: "timeout")
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[0].lineNumber, 2)
        XCTAssertEqual(matches[0].matchedSubstring, "timeout")
    }

    // MARK: - Wrap-Around Navigation & Match Count Display

    func testWrapAroundNavigationAndMatchCountDisplay() {
        let lines = (1...7).map { "row \($0): token match" }
        var searcher = TerminalScrollbackSearcher(lines: lines, query: "")
        XCTAssertEqual(searcher.matchCountDisplay, "")
        XCTAssertNil(searcher.currentMatch)
        XCTAssertNil(searcher.selectNext())
        XCTAssertNil(searcher.selectPrevious())

        // Zero matches displays "0"
        searcher.updateQuery("nonexistent")
        XCTAssertEqual(searcher.matchCountDisplay, "0")
        XCTAssertTrue(searcher.matches.isEmpty)
        XCTAssertNil(searcher.currentMatch)

        // 7 matches: defaults to latest (7/7), wraps forward to 1/7 -> 2/7, and wraps backward 1/7 -> 7/7
        searcher.updateQuery("token")
        XCTAssertEqual(searcher.matches.count, 7)
        XCTAssertEqual(searcher.currentMatchIndex, 6)
        XCTAssertEqual(searcher.matchCountDisplay, "7/7")
        XCTAssertEqual(searcher.currentMatch?.lineNumber, 7)

        let wrappedToFirst = searcher.selectNext()
        XCTAssertEqual(wrappedToFirst?.lineNumber, 1)
        XCTAssertEqual(searcher.currentMatchIndex, 0)
        XCTAssertEqual(searcher.matchCountDisplay, "1/7")

        let second = searcher.selectNext()
        XCTAssertEqual(second?.lineNumber, 2)
        XCTAssertEqual(searcher.matchCountDisplay, "2/7")

        _ = searcher.selectPrevious()
        XCTAssertEqual(searcher.matchCountDisplay, "1/7")

        let wrappedToLast = searcher.selectPrevious()
        XCTAssertEqual(wrappedToLast?.lineNumber, 7)
        XCTAssertEqual(searcher.currentMatchIndex, 6)
        XCTAssertEqual(searcher.matchCountDisplay, "7/7")
    }

    func testUpdateLinesPreservesActiveMatchWhenNewOutputAppends() {
        var searcher = TerminalScrollbackSearcher(
            lines: [
                "boot ok",
                "WARN: cache miss",
                "WARN: slow query",
            ],
            query: "warn",
            initialSelection: .first
        )
        XCTAssertEqual(searcher.matchCountDisplay, "1/2")
        _ = searcher.selectNext()
        XCTAssertEqual(searcher.matchCountDisplay, "2/2")
        XCTAssertEqual(searcher.currentMatch?.lineText, "WARN: slow query")

        // Append new lines including a third WARN; active match stays anchored on line 3 ("2/3")
        searcher.updateLines([
            "boot ok",
            "WARN: cache miss",
            "WARN: slow query",
            "request 200 ok",
            "WARN: retry scheduled",
        ])
        XCTAssertEqual(searcher.matches.count, 3)
        XCTAssertEqual(searcher.matchCountDisplay, "2/3")
        XCTAssertEqual(searcher.currentMatch?.lineText, "WARN: slow query")
    }

    // MARK: - TerminalController + SwiftTerm Buffer + SessionBridge + Quick Snippet Delivery

    @MainActor
    func testControllerExtractsScrollbackScrollsViewportAndSendsQuickSnippet() async throws {
        let session = RecordingMockSession()
        let bridge = SessionBridge(session: session)
        let controller = TerminalController(fontSize: 13)

        let hostController = UIHostingController(
            rootView: TerminalHostView(
                io: bridge,
                theme: .appleProDark,
                fontSize: 13,
                controller: controller,
                autoFocus: false
            )
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 320))
        window.rootViewController = hostController
        window.makeKeyAndVisible()
        hostController.view.frame = window.bounds
        hostController.view.setNeedsLayout()
        hostController.view.layoutIfNeeded()

        // Emit 90 lines of ANSI output so scrollback exceeds the ~18-row visible viewport.
        var payload = ""
        for idx in 1...90 {
            if idx == 12 {
                payload += "\u{1B}[31m[line-\(idx)] PANIC: kernel watchdog triggered\u{1B}[0m\r\n"
            } else {
                payload += "[line-\(idx)] normal heartbeat ok\r\n"
            }
        }
        session.emitOutput(Data(payload.utf8))

        // Wait briefly for async bridge -> SwiftTerm pump to feed the output.
        let deadline = ContinuousClock.now + .seconds(2)
        while controller.scrollbackLines().count < 90 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertTrue(bridge.bufferedOutputText().contains("PANIC: kernel watchdog triggered"))

        let extracted = controller.scrollbackLines()
        XCTAssertEqual(extracted.count, 90)
        XCTAssertEqual(extracted[11], "[line-12] PANIC: kernel watchdog triggered")

        let searcher = TerminalScrollbackSearcher(lines: extracted, query: "panic")
        XCTAssertEqual(searcher.matches.count, 1)
        let match = try XCTUnwrap(searcher.currentMatch)
        XCTAssertEqual(match.lineIndex, 11)
        XCTAssertEqual(match.lineNumber, 12)
        XCTAssertEqual(match.previousLineText, "[line-11] normal heartbeat ok")
        XCTAssertEqual(match.nextLineText, "[line-13] normal heartbeat ok")

        // Verify scrolling toward row 11 succeeds in normal scrollback buffer.
        XCTAssertTrue(controller.scrollToBufferRow(match.lineIndex, animated: false))

        // Verify quick-snippet dispatch sends command + carriage return through controller -> bridge -> session.
        let snippet = CommandSnippet(name: "Git Status", command: "git status -sb", appendNewline: true)
        controller.send(snippet.payloadBytes)

        let writeDeadline = ContinuousClock.now + .seconds(2)
        while session.writtenString != "git status -sb\r" && ContinuousClock.now < writeDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.writtenString, "git status -sb\r")

        window.isHidden = true
        window.rootViewController = nil
    }
}

private final class RecordingMockSession: Session, @unchecked Sendable {
    let output: AsyncStream<Data>
    let state: AsyncStream<SessionState> = AsyncStream { _ in }
    private let outputContinuation: AsyncStream<Data>.Continuation
    private let writtenLock = OSAllocatedUnfairLock(initialState: Data())

    init() {
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        self.output = stream
        self.outputContinuation = continuation
    }

    var writtenString: String {
        let snapshot = writtenLock.withLock { $0 }
        return String(decoding: snapshot, as: UTF8.self)
    }

    func emitOutput(_ data: Data) {
        outputContinuation.yield(data)
    }

    func connect(verifyHostKey: @Sendable (HostKey) async -> HostKeyDecision) async throws {}

    func write(_ data: Data) async throws {
        writtenLock.withLock { $0.append(data) }
    }

    func resize(cols: Int, rows: Int) async throws {}

    func close() async {
        outputContinuation.finish()
    }
}
