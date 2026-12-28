import Foundation
import XCTest
@testable import TermApp

final class AgentFileMentionTests: XCTestCase {
    // MARK: - Repo File Discovery Command & Parsing

    func testListRepoFilesCommandIncludesGitAndFindFallback() {
        let cmd = AgentFileMentionHelper.listRepoFilesCommand(workingDirectory: "~/projects/my'app")
        XCTAssertTrue(cmd.contains("git ls-files 2>/dev/null | head -n 500"))
        XCTAssertTrue(cmd.contains("find . -maxdepth 4 -type f"))
        XCTAssertTrue(cmd.contains("node_modules"))
        XCTAssertTrue(cmd.contains(".build"))
        XCTAssertTrue(cmd.contains("head -n 300"))
        XCTAssertTrue(cmd.contains("'~/projects/my'\\''app'"))
    }

    func testParseFileListTrimsStripsDotSlashAndDeduplicatesInOrder() {
        let stdout = """
          ./App/RootView.swift  
        public/styles.css\r
        ././App/RootView.swift
        
        tools/portcleaner.html
        public/styles.css
           
        README.md
        """
        let parsed = AgentFileMentionHelper.parseFileList(from: stdout)
        XCTAssertEqual(parsed, [
            "App/RootView.swift",
            "public/styles.css",
            "tools/portcleaner.html",
            "README.md",
        ])
    }

    // MARK: - Active Mention Query Detection

    func testActiveMentionQueryDetectsTrailingAtTokens() {
        XCTAssertEqual(AgentFileMentionHelper.activeMentionQuery(in: "@"), "")
        XCTAssertEqual(AgentFileMentionHelper.activeMentionQuery(in: "fix @styles"), "styles")
        XCTAssertEqual(AgentFileMentionHelper.activeMentionQuery(in: "check @App/Root"), "App/Root")
        XCTAssertEqual(AgentFileMentionHelper.activeMentionQuery(in: "compare @a.swift and @b.sw"), "b.sw")
        XCTAssertEqual(AgentFileMentionHelper.activeMentionQuery(in: "inspect (@Root"), "Root")
    }

    func testActiveMentionQueryRejectsEmailsAndCompletedTokens() {
        XCTAssertNil(AgentFileMentionHelper.activeMentionQuery(in: ""))
        XCTAssertNil(AgentFileMentionHelper.activeMentionQuery(in: "no mentions here"))
        XCTAssertNil(AgentFileMentionHelper.activeMentionQuery(in: "dev@example.com"))
        XCTAssertNil(AgentFileMentionHelper.activeMentionQuery(in: "email dev@example.com"))
        XCTAssertNil(AgentFileMentionHelper.activeMentionQuery(in: "@file done"))
        XCTAssertNil(AgentFileMentionHelper.activeMentionQuery(in: "@file "))
        XCTAssertNil(AgentFileMentionHelper.activeMentionQuery(in: "@ "))
    }

    // MARK: - File Matching & Ranking

    func testMatchingFilesRanksBasenamePrefixOverSubstringOverPathOverFuzzy() {
        let files = [
            "docs/archive/my_root_host_view_notes.md", // fuzzy / path
            "App/Views/RootHostView.swift",            // basename prefix for "root" & fuzzy for "rhv"
            "App/Components/SubRootPanel.swift",       // basename substring for "root"
            "root/Config.swift",                       // full-path substring for "root"
            "App/Helpers/RouterObjectTest.swift",      // ordered subsequence for "root" (r-o-o-t)
        ]

        let rootMatches = AgentFileMentionHelper.matchingFiles(in: files, query: "root")
        XCTAssertEqual(rootMatches.first, "App/Views/RootHostView.swift")

        guard let prefixIdx = rootMatches.firstIndex(of: "App/Views/RootHostView.swift"),
              let basenameSubIdx = rootMatches.firstIndex(of: "App/Components/SubRootPanel.swift"),
              let pathSubIdx = rootMatches.firstIndex(of: "root/Config.swift"),
              let fuzzyIdx = rootMatches.firstIndex(of: "App/Helpers/RouterObjectTest.swift") else {
            return XCTFail("Expected all 4 ranking tiers to be present in \(rootMatches)")
        }

        XCTAssertLessThan(prefixIdx, basenameSubIdx)
        XCTAssertLessThan(basenameSubIdx, pathSubIdx)
        XCTAssertLessThan(pathSubIdx, fuzzyIdx)
    }

    func testMatchingFilesSupportsFuzzySubsequenceAndLimit() {
        let files = [
            "App/RootHostView.swift",
            "App/OtherFile.swift",
            "Packages/SSHKit/Client.swift",
        ]
        XCTAssertEqual(
            AgentFileMentionHelper.matchingFiles(in: files, query: "rhv"),
            ["App/RootHostView.swift"]
        )
        XCTAssertEqual(
            AgentFileMentionHelper.matchingFiles(in: files, query: "", limit: 2),
            ["App/RootHostView.swift", "App/OtherFile.swift"]
        )
    }

    // MARK: - Applying Mention

    func testApplyingMentionReplacesTrailingQueryCleanly() {
        XCTAssertEqual(
            AgentFileMentionHelper.applyingMention("public/styles.css", to: "fix @styles"),
            "fix @public/styles.css "
        )
        XCTAssertEqual(
            AgentFileMentionHelper.applyingMention("App/RootView.swift", to: "@"),
            "@App/RootView.swift "
        )
        XCTAssertEqual(
            AgentFileMentionHelper.applyingMention("App/RootView.swift", to: "compare @a.swift and @Root"),
            "compare @a.swift and @App/RootView.swift "
        )
    }

    // MARK: - Clickable File Path Links in AgentRichMarkdownStyler

    func testMakeAndExtractFileLinkURLRoundTrip() throws {
        let raw = "public/styles.css:8"
        let url = try XCTUnwrap(AgentRichMarkdownStyler.makeFileLinkURL(for: raw))
        XCTAssertEqual(url.scheme, AgentRichMarkdownStyler.fileLinkScheme)
        XCTAssertEqual(AgentRichMarkdownStyler.extractFilePath(from: url), raw)

        let spacedPath = "docs/My Notes/plan.md:12-24"
        let spacedURL = try XCTUnwrap(AgentRichMarkdownStyler.makeFileLinkURL(for: spacedPath))
        XCTAssertEqual(AgentRichMarkdownStyler.extractFilePath(from: spacedURL), spacedPath)

        XCTAssertNil(AgentRichMarkdownStyler.makeFileLinkURL(for: "   "))
        let httpsURL = try XCTUnwrap(URL(string: "https://example.com/open?path=foo.swift"))
        XCTAssertNil(AgentRichMarkdownStyler.extractFilePath(from: httpsURL))
    }

    func testStyledInlineMarkdownAttachesLinksToFilePathsAndSkipsBareLineRanges() {
        let text = "Check public/styles.css:8 and App/RootView.swift around L230-L236"
        let linked = AgentRichMarkdownStyler.styledInlineMarkdown(
            text,
            isDark: true,
            enableFileLinks: true
        )

        var linkedTokens: [String: String] = [:]
        for run in linked.runs {
            if let url = run.link,
               let extracted = AgentRichMarkdownStyler.extractFilePath(from: url) {
                let tokenText = String(linked[run.range].characters)
                linkedTokens[tokenText] = extracted
            }
        }

        XCTAssertEqual(linkedTokens["public/styles.css:8"], "public/styles.css:8")
        XCTAssertEqual(linkedTokens["App/RootView.swift"], "App/RootView.swift")
        XCTAssertNil(linkedTokens["L230-L236"])

        // Default enableFileLinks == false attaches no ambertty-file links.
        let unlinked = AgentRichMarkdownStyler.styledInlineMarkdown(text, isDark: true)
        let hasAnyFileLink = unlinked.runs.contains { run in
            guard let url = run.link else { return false }
            return AgentRichMarkdownStyler.extractFilePath(from: url) != nil
        }
        XCTAssertFalse(hasAnyFileLink)
    }

    func testStyledInlineMarkdownAttachesLinksToInlineCodeFilePaths() {
        let text = "Updated `tools/portcleaner.html` and `L10-L20`."
        let linked = AgentRichMarkdownStyler.styledInlineMarkdown(
            text,
            isDark: true,
            enableFileLinks: true
        )

        var linkedPaths: [String] = []
        for run in linked.runs {
            if let url = run.link,
               let extracted = AgentRichMarkdownStyler.extractFilePath(from: url) {
                linkedPaths.append(extracted)
            }
        }

        XCTAssertEqual(linkedPaths, ["tools/portcleaner.html"])
    }
}
