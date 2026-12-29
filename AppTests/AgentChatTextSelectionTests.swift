import SwiftUI
import UIKit
import XCTest
@testable import TermApp

@MainActor
final class AgentChatTextSelectionTests: XCTestCase {

    // MARK: - SelectableRichTextView.makeNSAttributedString

    func testMakeNSAttributedStringPreservesFileLinksInlineStylesColorsAndLineSpacing() throws {
        let markdown = "Check **important** and *italic* in `App/RootView.swift:42` with flag --verbose"
        let styled = AgentRichMarkdownStyler.styledInlineMarkdown(
            markdown,
            isDark: true,
            enableFileLinks: true
        )
        let baseFont = SelectableRichTextView.scaledFont(textStyle: .subheadline)
        let baseColor = UIColor(P3PhosphorPalette.dark.warmIvory)

        let ns = SelectableRichTextView.makeNSAttributedString(
            attributedString: styled,
            baseFont: baseFont,
            baseColor: baseColor,
            lineSpacing: 4
        )
        let fullText = ns.string as NSString

        // 1. Plain run receives baseColor and lineSpacing.
        let checkRange = fullText.range(of: "Check")
        XCTAssertNotEqual(checkRange.location, NSNotFound)
        let checkParagraph = try XCTUnwrap(ns.attribute(.paragraphStyle, at: checkRange.location, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(checkParagraph.lineSpacing, 4, accuracy: 0.01)
        let checkColor = try XCTUnwrap(ns.attribute(.foregroundColor, at: checkRange.location, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(rgba(checkColor), rgba(baseColor))

        // 2. Bold markdown run preserves .traitBold.
        let boldRange = fullText.range(of: "important")
        XCTAssertNotEqual(boldRange.location, NSNotFound)
        let boldFont = try XCTUnwrap(ns.attribute(.font, at: boldRange.location, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(boldFont.fontDescriptor.symbolicTraits.contains(.traitBold))

        // 3. Italic markdown run preserves .traitItalic.
        let italicRange = fullText.range(of: "italic")
        XCTAssertNotEqual(italicRange.location, NSNotFound)
        let italicFont = try XCTUnwrap(ns.attribute(.font, at: italicRange.location, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(italicFont.fontDescriptor.symbolicTraits.contains(.traitItalic))

        // 4. Inline code file path preserves monospace font, foreground/background color, and ambertty-file:// link.
        let fileRange = fullText.range(of: "App/RootView.swift:42")
        XCTAssertNotEqual(fileRange.location, NSNotFound)
        let fileFont = try XCTUnwrap(ns.attribute(.font, at: fileRange.location, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(fileFont.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        let fileColor = try XCTUnwrap(ns.attribute(.foregroundColor, at: fileRange.location, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(rgba(fileColor), rgba(UIColor(P3PhosphorPalette.dark.schematicBlue)))
        XCTAssertNotNil(ns.attribute(.backgroundColor, at: fileRange.location, effectiveRange: nil) as? UIColor)
        let fileURL = try XCTUnwrap(ns.attribute(.link, at: fileRange.location, effectiveRange: nil) as? URL)
        XCTAssertEqual(fileURL.scheme, AgentRichMarkdownStyler.fileLinkScheme)
        XCTAssertEqual(AgentRichMarkdownStyler.extractFilePath(from: fileURL), "App/RootView.swift:42")

        // 5. CLI flag token preserves mint color and monospace font.
        let flagRange = fullText.range(of: "--verbose")
        XCTAssertNotEqual(flagRange.location, NSNotFound)
        let flagFont = try XCTUnwrap(ns.attribute(.font, at: flagRange.location, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(flagFont.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        let flagColor = try XCTUnwrap(ns.attribute(.foregroundColor, at: flagRange.location, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(rgba(flagColor), rgba(UIColor(P3PhosphorPalette.dark.p31Mint)))
    }

    func testMakeNSAttributedStringPreservesSyntaxHighlightingAndDiffBackgrounds() throws {
        let diff = """
        +let added = true
        -let removed = false
        """
        let highlighted = AgentCodeSyntaxHighlighter.highlight(diff, language: "diff", isDark: true)
        let monoFont = SelectableRichTextView.scaledFont(textStyle: .caption1, design: .monospaced)
        let ns = SelectableRichTextView.makeNSAttributedString(
            attributedString: highlighted,
            baseFont: monoFont,
            baseColor: UIColor(P3PhosphorPalette.dark.warmIvory),
            lineSpacing: 3,
            wrapsLines: false
        )
        let text = ns.string as NSString

        let addedRange = text.range(of: "+let added = true")
        XCTAssertNotEqual(addedRange.location, NSNotFound)
        let addedColor = try XCTUnwrap(ns.attribute(.foregroundColor, at: addedRange.location, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(rgba(addedColor), rgba(UIColor(P3PhosphorPalette.dark.p31Mint)))
        XCTAssertNotNil(ns.attribute(.backgroundColor, at: addedRange.location, effectiveRange: nil) as? UIColor)

        let removedRange = text.range(of: "-let removed = false")
        XCTAssertNotEqual(removedRange.location, NSNotFound)
        let removedColor = try XCTUnwrap(ns.attribute(.foregroundColor, at: removedRange.location, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(rgba(removedColor), rgba(UIColor(P3PhosphorPalette.dark.avionicsVermilion)))
        XCTAssertNotNil(ns.attribute(.backgroundColor, at: removedRange.location, effectiveRange: nil) as? UIColor)
    }

    func testMakeNSAttributedStringPlainTextAppliesItalicStrikethroughAndLineSpacing() throws {
        let baseFont = SelectableRichTextView.scaledFont(textStyle: .subheadline)
        let baseColor = UIColor.label
        let strikeColor = UIColor.secondaryLabel

        let ns = SelectableRichTextView.makeNSAttributedString(
            plainText: "Completed task item 🚀 with emoji",
            baseFont: baseFont,
            baseColor: baseColor,
            lineSpacing: 5,
            isItalic: true,
            isStrikethrough: true,
            strikethroughColor: strikeColor
        )

        XCTAssertEqual(ns.string, "Completed task item 🚀 with emoji")
        let appliedFont = try XCTUnwrap(ns.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(appliedFont.fontDescriptor.symbolicTraits.contains(.traitItalic))
        let strikeStyle = try XCTUnwrap(ns.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) as? Int)
        XCTAssertEqual(strikeStyle, NSUnderlineStyle.single.rawValue)
        let appliedStrikeColor = try XCTUnwrap(ns.attribute(.strikethroughColor, at: 0, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(appliedStrikeColor, strikeColor)
        let paragraph = try XCTUnwrap(ns.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(paragraph.lineSpacing, 5, accuracy: 0.01)
    }

    // MARK: - NonScrollingSelectableTextView Configuration & Auto-Sizing

    func testNonScrollingSelectableTextViewDefaultsAndAutoSizing() {
        let textView = NonScrollingSelectableTextView()

        XCTAssertTrue(textView.isSelectable)
        XCTAssertFalse(textView.isEditable)
        XCTAssertFalse(textView.isScrollEnabled)
        XCTAssertEqual(textView.backgroundColor, .clear)
        XCTAssertEqual(textView.textContainerInset, .zero)
        XCTAssertEqual(textView.textContainer.lineFragmentPadding, 0)
        XCTAssertTrue(textView.adjustsFontForContentSizeCategory)
        XCTAssertEqual(textView.dataDetectorTypes, [])

        // 1. Multi-line wrapped prose produces non-zero height that grows when constrained narrower.
        let longProse = "This assistant response explains how granular native iOS text selection works inside a LazyVStack without interfering with smooth scrolling or clickable file path links."
        textView.attributedText = SelectableRichTextView.makeNSAttributedString(
            plainText: longProse,
            baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline),
            baseColor: .label,
            lineSpacing: 4
        )

        let wideSize = textView.fittedSize(forProposedWidth: 320, expandsToFullWidth: true)
        let narrowSize = textView.fittedSize(forProposedWidth: 160, expandsToFullWidth: true)
        XCTAssertEqual(wideSize.width, 320, accuracy: 0.5)
        XCTAssertEqual(narrowSize.width, 160, accuracy: 0.5)
        XCTAssertGreaterThan(wideSize.height, 24)
        XCTAssertGreaterThan(narrowSize.height, wideSize.height)

        // 2. Compact user bubble shrinks snugly around short text when expandsToFullWidth == false.
        textView.attributedText = SelectableRichTextView.makeNSAttributedString(
            plainText: "Ship it!",
            baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline),
            baseColor: .label,
            lineSpacing: 3
        )
        let compactSize = textView.fittedSize(forProposedWidth: 300, expandsToFullWidth: false)
        XCTAssertGreaterThan(compactSize.width, 20)
        XCTAssertLessThan(compactSize.width, 120)
        XCTAssertGreaterThan(compactSize.height, 12)

        // 3. Non-wrapping code line extends horizontally beyond a narrow width instead of wrapping.
        let longCodeLine = "xcodebuild -project TermApp.xcodeproj -scheme TermApp -destination 'platform=iOS Simulator,name=iPhone 16e' test"
        textView.attributedText = SelectableRichTextView.makeNSAttributedString(
            plainText: longCodeLine,
            baseFont: SelectableRichTextView.scaledFont(textStyle: .caption1, design: .monospaced),
            baseColor: .label,
            lineSpacing: 3,
            wrapsLines: false
        )
        let unwrappedSize = textView.fittedSize(
            forProposedWidth: nil,
            expandsToFullWidth: false,
            wrapsLines: false
        )
        XCTAssertGreaterThan(unwrappedSize.width, 300)
        XCTAssertLessThan(unwrappedSize.height, 36)
    }

    // MARK: - UITextViewDelegate Link Routing

    func testCoordinatorRoutesFileLinkTapsToOnOpenFilePathAndWebLinksToOpenURL() throws {
        let coordinator = SelectableRichTextView.Coordinator()
        var openedFilePaths: [String] = []
        var openedExternalURLs: [URL] = []

        coordinator.onOpenFilePath = { path in
            openedFilePaths.append(path)
        }
        coordinator.onOpenExternalURL = { url in
            openedExternalURLs.append(url)
        }

        let fileURL = try XCTUnwrap(AgentRichMarkdownStyler.makeFileLinkURL(for: "App/Agents/SelectableRichTextView.swift:12"))
        XCTAssertTrue(coordinator.handleLinkTap(fileURL))
        XCTAssertEqual(openedFilePaths, ["App/Agents/SelectableRichTextView.swift:12"])
        XCTAssertTrue(openedExternalURLs.isEmpty)

        // Primary action should wrap ambertty-file:// links rather than returning the fallback default action.
        let fallbackAction = UIAction(title: "Default") { _ in }
        let resolvedAction = coordinator.primaryAction(for: fileURL, defaultAction: fallbackAction)
        XCTAssertNotNil(resolvedAction)
        XCTAssertFalse(resolvedAction === fallbackAction)

        let webURL = try XCTUnwrap(URL(string: "https://example.com/docs"))
        XCTAssertTrue(coordinator.handleLinkTap(webURL))
        XCTAssertEqual(openedExternalURLs, [webURL])
    }

    func testCoordinatorIgnoresFileLinkTapWhenNoHandlerRegistered() throws {
        let coordinator = SelectableRichTextView.Coordinator()
        let fileURL = try XCTUnwrap(AgentRichMarkdownStyler.makeFileLinkURL(for: "README.md"))
        XCTAssertFalse(coordinator.handleLinkTap(fileURL))
    }

    // MARK: - AgentFullTurnTextSelectionSheet Text Preparation

    func testFullTurnSheetPreparesCleanSelectableTextAcrossSections() {
        let raw = """
        \r
        # Release Summary   \r
        \r
        \r
        \r
        - Updated `SelectableRichTextView.swift`  \t
        - Verified **granular** selection\r
        \r
        ```swift
        let selectionEnabled = true
        ```   \r
        \r
        | Platform | Status |
        | --- | --- |
        | iOS | Ready |
        \r
        """

        let prepared = AgentFullTurnTextSelectionSheet.prepareSelectableText(from: raw)
        let expected = """
        # Release Summary


        - Updated `SelectableRichTextView.swift`
        - Verified **granular** selection

        ```swift
        let selectionEnabled = true
        ```

        | Platform | Status |
        | --- | --- |
        | iOS | Ready |
        """

        XCTAssertEqual(prepared, expected)
        XCTAssertEqual(AgentFullTurnTextSelectionSheet.prepareSelectableText(from: "   \n\n  "), "")
    }

    func testFullTurnSheetMakeAttributedTextStylesHeadingsAndCodeFencesVerbatim() throws {
        let raw = """
        ## Overview
        Body line here.
        ```bash
        git status --short
        ```
        """
        let attributed = AgentFullTurnTextSelectionSheet.makeAttributedText(from: raw, isDark: true)
        XCTAssertEqual(attributed.string, AgentFullTurnTextSelectionSheet.prepareSelectableText(from: raw))

        let text = attributed.string as NSString
        let headingRange = text.range(of: "## Overview")
        let headingFont = try XCTUnwrap(attributed.attribute(.font, at: headingRange.location, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(headingFont.fontDescriptor.symbolicTraits.contains(.traitBold))

        let codeRange = text.range(of: "git status --short")
        let codeFont = try XCTUnwrap(attributed.attribute(.font, at: codeRange.location, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(codeFont.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
    }

    func testStyledInlineMarkdownPreservesFullPathForBacktickFileLinks() throws {
        let fullPath = "/Users/dev/.gemini/brain/conv-1234/plan.md"
        let markdown = "Review [`plan.md`](file://\(fullPath)) and [`README.md`](https://example.com/README.md) plus `App/RootView.swift`."
        let styled = AgentRichMarkdownStyler.styledInlineMarkdown(
            markdown,
            isDark: true,
            enableFileLinks: true
        )
        let ns = SelectableRichTextView.makeNSAttributedString(
            attributedString: styled,
            baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline),
            baseColor: UIColor(P3PhosphorPalette.dark.warmIvory)
        )
        let text = ns.string as NSString

        let planRange = text.range(of: "plan.md")
        XCTAssertNotEqual(planRange.location, NSNotFound)
        let planURL = try XCTUnwrap(ns.attribute(.link, at: planRange.location, effectiveRange: nil) as? URL)
        XCTAssertEqual(planURL.scheme, AgentRichMarkdownStyler.fileLinkScheme)
        XCTAssertEqual(AgentRichMarkdownStyler.extractFilePath(from: planURL), fullPath)

        let webRange = text.range(of: "README.md")
        XCTAssertNotEqual(webRange.location, NSNotFound)
        let webURL = try XCTUnwrap(ns.attribute(.link, at: webRange.location, effectiveRange: nil) as? URL)
        XCTAssertEqual(webURL.absoluteString, "https://example.com/README.md")

        let inlineCodeRange = text.range(of: "App/RootView.swift")
        XCTAssertNotEqual(inlineCodeRange.location, NSNotFound)
        let inlineCodeFont = try XCTUnwrap(ns.attribute(.font, at: inlineCodeRange.location, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(inlineCodeFont.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        let inlineCodeURL = try XCTUnwrap(ns.attribute(.link, at: inlineCodeRange.location, effectiveRange: nil) as? URL)
        XCTAssertEqual(AgentRichMarkdownStyler.extractFilePath(from: inlineCodeURL), "App/RootView.swift")
    }

    func testNonScrollingSelectableTextViewLayoutSubviewsSynchronizesTextContainerWidth() {
        let wrappingView = NonScrollingSelectableTextView()
        wrappingView.textContainer.lineBreakMode = .byWordWrapping
        wrappingView.frame = CGRect(x: 0, y: 0, width: 420, height: 80)
        wrappingView.layoutSubviews()
        XCTAssertEqual(wrappingView.textContainer.size.width, 420, accuracy: 0.5)

        wrappingView.frame = CGRect(x: 0, y: 0, width: 640, height: 80)
        wrappingView.layoutSubviews()
        XCTAssertEqual(wrappingView.textContainer.size.width, 640, accuracy: 0.5)

        let unwrappedCodeView = NonScrollingSelectableTextView()
        unwrappedCodeView.textContainer.lineBreakMode = .byClipping
        unwrappedCodeView.frame = CGRect(x: 0, y: 0, width: 320, height: 40)
        unwrappedCodeView.layoutSubviews()
        XCTAssertEqual(
            unwrappedCodeView.textContainer.size.width,
            NonScrollingSelectableTextView.unboundedLayoutExtent,
            accuracy: 0.5
        )
    }

    // MARK: - Helpers

    private struct RGBA: Equatable {
        let r: Int
        let g: Int
        let b: Int
        let a: Int
    }

    private func rgba(_ color: UIColor) -> RGBA {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGBA(
            r: Int((r * 255).rounded()),
            g: Int((g * 255).rounded()),
            b: Int((b * 255).rounded()),
            a: Int((a * 255).rounded())
        )
    }
}
