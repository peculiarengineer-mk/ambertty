import SwiftUI
import TermUI
import UIKit

/// Calibrated "P3 Phosphor & Smoked Carbon" developer-niche color palette.
struct P3PhosphorPalette: Sendable {
    let isDark: Bool

    static let dark = P3PhosphorPalette(isDark: true)
    static let light = P3PhosphorPalette(isDark: false)

    /// Conversation canvas & sidebar base (`#0C0E11` dark).
    var smokedCarbon: Color {
        isDark
            ? Color(red: 0x0C / 255.0, green: 0x0E / 255.0, blue: 0x11 / 255.0)
            : Color(uiColor: .systemGroupedBackground)
    }

    /// Assistant card & tool pill surface (`#13161B` dark).
    var machinedGraphite: Color {
        isDark
            ? Color(red: 0x13 / 255.0, green: 0x16 / 255.0, blue: 0x1B / 255.0)
            : Color(uiColor: .secondarySystemGroupedBackground)
    }

    /// Recessed code block, peek & unified diff wells (`#090B0E` dark).
    var recessedWell: Color {
        isDark
            ? Color(red: 0x09 / 255.0, green: 0x0B / 255.0, blue: 0x0E / 255.0)
            : Color(red: 0xF1 / 255.0, green: 0xF3 / 255.0, blue: 0xF6 / 255.0)
    }

    /// User message bubble fill (`#211A10` dark).
    var smokedAmber: Color {
        isDark
            ? Color(red: 0x21 / 255.0, green: 0x1A / 255.0, blue: 0x10 / 255.0)
            : Color(red: 0xFE / 255.0, green: 0xF3 / 255.0, blue: 0xC7 / 255.0)
    }

    /// User message bubble text (`#F5EFE6` dark).
    var smokedAmberInk: Color {
        isDark
            ? Color(red: 0xF5 / 255.0, green: 0xEF / 255.0, blue: 0xE6 / 255.0)
            : Color(red: 0x29 / 255.0, green: 0x15 / 255.0, blue: 0x04 / 255.0)
    }

    /// Body prose — zero halation (`#EAE6DF` dark).
    var warmIvory: Color {
        isDark
            ? Color(red: 0xEA / 255.0, green: 0xE6 / 255.0, blue: 0xDF / 255.0)
            : Color(red: 0x1C / 255.0, green: 0x1E / 255.0, blue: 0x21 / 255.0)
    }

    /// Bright crisp ivory for bold bullet lead-ins (`#FAF6F0` dark).
    var leadInIvory: Color {
        isDark
            ? Color(red: 0xFA / 255.0, green: 0xF6 / 255.0, blue: 0xF0 / 255.0)
            : Color(red: 0x11 / 255.0, green: 0x18 / 255.0, blue: 0x27 / 255.0)
    }

    /// Warm gold-ivory for numbered section headings (`#F6D59B` dark).
    var sectionHeadingGold: Color {
        isDark
            ? Color(red: 0xF6 / 255.0, green: 0xD5 / 255.0, blue: 0x9B / 255.0)
            : Color(red: 0x9A / 255.0, green: 0x4B / 255.0, blue: 0x08 / 255.0)
    }

    /// Primary signal, active rail, Needs Input (`#F2A93B` dark).
    var p3Phosphor: Color {
        isDark
            ? Color(red: 0xF2 / 255.0, green: 0xA9 / 255.0, blue: 0x3B / 255.0)
            : Color(red: 0xB4 / 255.0, green: 0x53 / 255.0, blue: 0x09 / 255.0)
    }

    /// Success, tests passed, diff `+` (`#4FD1A5` dark).
    var p31Mint: Color {
        isDark
            ? Color(red: 0x4F / 255.0, green: 0xD1 / 255.0, blue: 0xA5 / 255.0)
            : Color(red: 0x04 / 255.0, green: 0x78 / 255.0, blue: 0x57 / 255.0)
    }

    /// Inline code, paths, types (`#79B8FF` dark).
    var schematicBlue: Color {
        isDark
            ? Color(red: 0x79 / 255.0, green: 0xB8 / 255.0, blue: 0xFF / 255.0)
            : Color(red: 0x03 / 255.0, green: 0x69 / 255.0, blue: 0xA1 / 255.0)
    }

    /// Errors, deny, diff `-` (`#EF6F6C` dark).
    var avionicsVermilion: Color {
        isDark
            ? Color(red: 0xEF / 255.0, green: 0x6F / 255.0, blue: 0x6C / 255.0)
            : Color(red: 0xBE / 255.0, green: 0x12 / 255.0, blue: 0x3C / 255.0)
    }

    /// Syntax keywords only (`#B89BF0` dark).
    var lavenderKeyword: Color {
        isDark
            ? Color(red: 0xB8 / 255.0, green: 0x9B / 255.0, blue: 0xF0 / 255.0)
            : Color(red: 0x7E / 255.0, green: 0x22 / 255.0, blue: 0xCE / 255.0)
    }

    /// Comments & micro-telemetry metadata (`#6E7B91` dark).
    var mutedSlate: Color {
        isDark
            ? Color(red: 0x6E / 255.0, green: 0x7B / 255.0, blue: 0x91 / 255.0)
            : Color(red: 0x64 / 255.0, green: 0x74 / 255.0, blue: 0x8B / 255.0)
    }

    /// Subtle hairline border for cards and recessed wells.
    var hairlineBorder: Color {
        isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.08)
    }

    /// Elevated floating card edge stroke (`1pt`).
    var graphiteEdge: Color {
        isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
    }

    /// Calm muted disclosure text (`#7C8594` dark).
    var calmMutedText: Color {
        isDark
            ? Color(red: 0x7C / 255.0, green: 0x85 / 255.0, blue: 0x94 / 255.0)
            : Color(red: 0x64 / 255.0, green: 0x74 / 255.0, blue: 0x8B / 255.0)
    }

    /// Calm user message bubble fill (`#171B22` dark).
    var userBubbleFill: Color {
        isDark
            ? Color(red: 0x17 / 255.0, green: 0x1B / 255.0, blue: 0x22 / 255.0)
            : Color(uiColor: .secondarySystemGroupedBackground)
    }

    /// Calm user message bubble hairline border (`#262C36` dark).
    var userBubbleBorder: Color {
        isDark
            ? Color(red: 0x26 / 255.0, green: 0x2C / 255.0, blue: 0x36 / 255.0)
            : Color.black.opacity(0.10)
    }

    /// Subtle code block, table, and floating control hairline border (`#242933` dark).
    var subtleCardBorder: Color {
        isDark
            ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
            : Color.black.opacity(0.10)
    }
}

/// Maps known AI agent slugs and artifact kinds to bundled Replicate-generated asset catalog names.
enum AgentCustomIcons {
    static func assetName(forSlug slug: String) -> String? {
        let normalized = slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        if normalized == "claude" || normalized.contains("claude") {
            return "AgentIconClaude"
        }
        if normalized == "codex" || normalized.contains("codex") {
            return "AgentIconCodex"
        }
        if normalized == "agy"
            || normalized == "antigravity"
            || normalized.contains("antigravity")
            || containsStandaloneToken("agy", in: normalized)
        {
            return "AgentIconAntigravity"
        }
        if normalized == "aider" || normalized.contains("aider") {
            return "AgentIconAider"
        }
        if normalized == "opencode"
            || normalized.contains("opencode")
            || normalized.contains("open-code")
            || normalized.contains("open code")
        {
            return "AgentIconOpenCode"
        }
        return nil
    }

    static func assetName(
        forSlug slug: String,
        fallbackName: String? = nil,
        sessionName: String? = nil
    ) -> String? {
        if let match = assetName(forSlug: slug) {
            return match
        }
        if let fallbackName, let match = assetName(forSlug: fallbackName) {
            return match
        }
        if let sessionName, let match = assetName(forSlug: sessionName) {
            return match
        }
        return nil
    }

    private static func containsStandaloneToken(_ token: String, in text: String) -> Bool {
        text
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .contains(token)
    }

    static func artifactAssetName(for kind: ArtifactHintKind) -> String? {
        switch kind {
        case .file:
            return "ArtifactIconDiff"
        case .plan:
            return "ArtifactIconPlan"
        case .previewURL:
            return nil
        }
    }
}

/// Reusable squircle badge rendering a bundled Replicate-generated icon with graceful SF Symbol fallback.
struct AgentBadgeImageView: View {
    let assetName: String?
    let fallbackSymbol: String
    let tint: Color
    var size: CGFloat = 20
    var isDark: Bool = true
    var statusLED: Color? = nil
    var statusGlow: Bool = false

    private var cornerRadius: CGFloat {
        size * (10.0 / 36.0)
    }

    private var squircle: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    var body: some View {
        ZStack {
            ZStack {
                if let assetName,
                   let uiImage = UIImage(named: assetName, in: .main, compatibleWith: nil) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(squircle)
                        .overlay(
                            squircle
                                .strokeBorder(
                                    Color.white.opacity(isDark ? 0.14 : 0.18),
                                    lineWidth: 0.6
                                )
                        )
                } else {
                    squircle
                        .fill(tint.opacity(isDark ? 0.18 : 0.13))
                        .overlay(
                            squircle
                                .strokeBorder(tint.opacity(isDark ? 0.36 : 0.30), lineWidth: 0.6)
                        )
                    Image(systemName: fallbackSymbol)
                        .font(.system(size: max(10, size * 0.48), weight: .semibold))
                        .foregroundStyle(tint)
                }

                if statusLED != nil {
                    Circle()
                        .frame(width: 12, height: 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .offset(x: 2, y: 2)
                        .blendMode(.destinationOut)
                }
            }
            .compositingGroup()

            if let statusLED {
                ProStatusLED(color: statusLED, size: 7, glow: statusGlow)
                    .frame(width: 12, height: 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .offset(x: 2, y: 2)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Display mode for `AgentRemoteControlView`.
enum AgentRemoteDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case chat
    case raw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: "Chat"
        case .raw: "Raw"
        }
    }

    var systemImage: String {
        switch self {
        case .chat: "bubble.left.and.bubble.right"
        case .raw: "text.alignleft"
        }
    }
}

/// Sleek segmented `[ Chat | Raw ]` mode toggle styled with `ProDesign.Palette`.
struct AgentChatModeToggle: View {
    @Binding var mode: AgentRemoteDisplayMode
    let palette: ProDesign.Palette

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AgentRemoteDisplayMode.allCases) { item in
                let isSelected = mode == item
                Button {
                    guard mode != item else { return }
                    AppHaptics.impact(.light)
                    withAnimation(.easeInOut(duration: 0.16)) {
                        mode = item
                    }
                } label: {
                    Text(item.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isSelected ? palette.proBrandAmberButtonInk : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? palette.proBrandAmber : Color.clear,
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.title) view")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(palette.inputFill, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Right-aligned compact user message bubble in calm dark graphite with a subtle hairline border.
struct AgentUserMessageBubble: View {
    let text: String
    let palette: ProDesign.Palette

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var bubbleShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    var body: some View {
        HStack {
            Spacer(minLength: 48)

            SelectableRichTextView(
                plainText: text,
                baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline),
                baseColor: UIColor(p3.warmIvory),
                linkColor: UIColor(p3.schematicBlue),
                lineSpacing: 3,
                expandsToFullWidth: false
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(p3.userBubbleFill, in: bubbleShape)
            .overlay(
                bubbleShape
                    .strokeBorder(p3.userBubbleBorder, lineWidth: 1)
            )
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// Classified line kinds produced by `AgentRichMarkdownStyler`.
enum AgentMarkdownLineKind: Equatable, Sendable {
    case heading(level: Int, text: String)
    case sectionHeading(number: String, title: String)
    case blockquote(String)
    case horizontalRule
    case taskItem(indent: Int, isChecked: Bool, text: String)
    case bullet(indent: Int, text: String)
    case numbered(indent: Int, number: String, text: String)
    case statusSuccess(String)
    case statusError(String)
    case statusWarning(String)
    case paragraph(String)
    case blank
}

private final class AttributedStringCacheBox: NSObject {
    let value: AttributedString

    init(_ value: AttributedString) {
        self.value = value
    }
}

private struct AttributedStringCache: @unchecked Sendable {
    private let cache: NSCache<NSString, AttributedStringCacheBox>

    init(countLimit: Int) {
        let cache = NSCache<NSString, AttributedStringCacheBox>()
        cache.countLimit = countLimit
        self.cache = cache
    }

    func value(forKey key: String) -> AttributedString? {
        cache.object(forKey: key as NSString)?.value
    }

    func insert(_ value: AttributedString, forKey key: String) {
        cache.setObject(AttributedStringCacheBox(value), forKey: key as NSString)
    }
}

/// Pure, unit-testable rich markdown line classifier, terminal line reflower, and semantic inline styler.
enum AgentRichMarkdownStyler {
    static let fileLinkScheme = "ambertty-file"

    private static let inlineMarkdownCache = AttributedStringCache(countLimit: 256)

    /// Encodes a detected file path (with optional `:line` suffix) into an `ambertty-file://open?path=...` URL.
    static func makeFileLinkURL(for rawPath: String) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = fileLinkScheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "path", value: trimmed)]
        return components.url
    }

    /// Extracts the decoded file path from an `ambertty-file://` URL, returning `nil` for other schemes.
    static func extractFilePath(from url: URL) -> String? {
        guard url.scheme?.lowercased() == fileLinkScheme else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = components.queryItems?.first(where: { $0.name == "path" })?.value else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static let minorTitleWords: Set<String> = [
        "a", "an", "and", "as", "at", "by", "for", "from", "in", "into",
        "of", "on", "or", "per", "the", "to", "via", "vs", "vs.", "with",
    ]

    private static let urlRegex = try? NSRegularExpression(
        pattern: #"https?://[^\s<>()\"']+"#
    )

    private static let hexColorRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})(?![A-Za-z0-9_])"#
    )

    private static let htmlTagRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])</?[A-Za-z][A-Za-z0-9-]*(?:\s+[^<>]{1,60})?\s*/?>"#
    )

    private static let filePathWithSlashRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_:/.~-])(?:~/|\.\.?/|/)?(?:[A-Za-z0-9_.-]+/)+[A-Za-z0-9_.-]+\.[A-Za-z0-9]{1,10}(?::\d+(?:-\d+)?)?(?![A-Za-z0-9_])"#
    )

    private static let standaloneFileRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_./-])[A-Za-z0-9_-]+\.(?:swift|js|ts|tsx|jsx|css|scss|html|htm|json|yml|yaml|md|py|rb|go|rs|sh|zsh|sql|toml|xml|plist|xcodeproj|pbxproj)(?::\d+(?:-\d+)?)?(?![A-Za-z0-9_])"#
    )

    private static let lineRangeRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])L\d+(?:-L?\d+)?(?![A-Za-z0-9_])"#
    )

    private static let cssVarOrFlagRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_-])--[A-Za-z][A-Za-z0-9_-]*(?![A-Za-z0-9_-])"#
    )

    private static let functionCallRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])[A-Za-z_][A-Za-z0-9_]*\([^()\n]{0,48}\)"#
    )

    private static let dotSelectorOrMemberRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_./])\.[A-Za-z_][A-Za-z0-9_-]*(?![A-Za-z0-9_-])"#
    )

    /// Reflows hard-wrapped terminal lines into logical lines while preserving headings, bullets,
    /// numbered items, section headers, status lines, and blank lines.
    static func reflowLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var result: [String] = []
        result.reserveCapacity(rawLines.count)

        for rawLine in rawLines {
            if result.isEmpty || startsNewStructuralBlock(rawLine) {
                result.append(rawLine)
                continue
            }

            let previous = result[result.count - 1]
            if isPipeDelimitedLine(previous) {
                result.append(rawLine)
                continue
            }

            switch classifyLine(previous) {
            case .bullet, .taskItem, .paragraph, .numbered:
                let prevTrimmedRight = previous.replacingOccurrences(
                    of: #"[ \t]+$"#,
                    with: "",
                    options: .regularExpression
                )
                let continuation = rawLine.trimmingCharacters(in: .whitespaces)
                guard !continuation.isEmpty else {
                    result.append(rawLine)
                    continue
                }

                if shouldJoinHyphenated(previous: prevTrimmedRight, next: continuation)
                    || AgentTranscriptParser.shouldJoinWrappedPath(previous: prevTrimmedRight, next: continuation)
                {
                    result[result.count - 1] = prevTrimmedRight + continuation
                } else {
                    result[result.count - 1] = prevTrimmedRight + " " + continuation
                }

            case .heading, .sectionHeading, .blockquote, .horizontalRule, .statusSuccess, .statusError, .statusWarning, .blank:
                result.append(rawLine)
            }
        }

        return result
    }

    static func parseLines(_ text: String) -> [AgentMarkdownLineKind] {
        guard !text.isEmpty else { return [] }
        return reflowLines(text).map { classifyLine($0) }
    }

    static func classifyLine(_ rawLine: String) -> AgentMarkdownLineKind {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return .blank
        }

        // Headings (#, ##, ###, ####)
        if trimmed.hasPrefix("#### ") {
            return .heading(level: 4, text: String(trimmed.dropFirst(5)))
        }
        if trimmed.hasPrefix("### ") {
            return .heading(level: 3, text: String(trimmed.dropFirst(4)))
        }
        if trimmed.hasPrefix("## ") {
            return .heading(level: 2, text: String(trimmed.dropFirst(3)))
        }
        if trimmed.hasPrefix("# ") {
            return .heading(level: 1, text: String(trimmed.dropFirst(2)))
        }

        // Horizontal rules (---, ***, ___)
        if isHorizontalRule(trimmed) {
            return .horizontalRule
        }

        // Leading indentation level (2 spaces = 1 level)
        let leadingSpaces = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { acc, ch in
            acc + (ch == "\t" ? 2 : 1)
        }
        let indent = leadingSpaces / 2

        // Interactive cursor-prefixed numbered choice items (❯ 1. / › 1. / > 1.)
        if let (number, _, remainder) = parseCursorNumberedPrefix(trimmed) {
            return .numbered(indent: indent, number: number, text: remainder)
        }

        // Blockquotes (> ...)
        if trimmed.hasPrefix("> ") {
            return .blockquote(String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces))
        }
        if trimmed == ">" {
            return .blockquote("")
        }

        // Status lines
        if trimmed.hasPrefix("✓") || trimmed.hasPrefix("✔") {
            return .statusSuccess(trimmed)
        }
        let lower = trimmed.lowercased()
        if trimmed.hasPrefix("✗") || trimmed.hasPrefix("✘") {
            return .statusError(trimmed)
        }
        if lower.hasPrefix("error:") && !looksLikeCodePropertyValue(afterColonIn: trimmed) {
            return .statusError(trimmed)
        }
        if trimmed.hasPrefix("⚠") {
            return .statusWarning(trimmed)
        }
        if lower.hasPrefix("warning:") && !looksLikeCodePropertyValue(afterColonIn: trimmed) {
            return .statusWarning(trimmed)
        }

        // Task list items (- [x] / - [ ] / * [x] / * [ ] / • [x] / • [ ])
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
            let afterBullet = String(trimmed.dropFirst(2))
            if afterBullet.hasPrefix("[x] ") || afterBullet.hasPrefix("[X] ") {
                return .taskItem(indent: indent, isChecked: true, text: String(afterBullet.dropFirst(4)))
            }
            if afterBullet.hasPrefix("[ ] ") {
                return .taskItem(indent: indent, isChecked: false, text: String(afterBullet.dropFirst(4)))
            }
            return .bullet(indent: indent, text: afterBullet)
        }

        // Numbered lists & numbered section headings (1. , 2) )
        if let (number, delimiter, remainder) = parseNumberedPrefix(trimmed) {
            if indent == 0, delimiter == ".", isSectionHeadingTitle(remainder) {
                return .sectionHeading(number: number, title: remainder)
            }
            return .numbered(indent: indent, number: number, text: remainder)
        }

        return .paragraph(trimmed)
    }

    private static func looksLikeCodePropertyValue(afterColonIn trimmed: String) -> Bool {
        guard let colonIndex = trimmed.firstIndex(of: ":") else { return false }
        let value = String(trimmed[trimmed.index(after: colonIndex)...])
            .trimmingCharacters(in: .whitespaces)
        return value.hasPrefix("\"")
            || value.hasPrefix("'")
            || value.hasPrefix("`")
            || value.hasPrefix("{")
            || value.hasPrefix("[")
            || value.hasSuffix(",")
            || value.hasSuffix(";")
    }

    /// Parses inline markdown and styles literal inline code, optional bold bullet lead-ins,
    /// and automatic P3 Phosphor developer tokens (file paths, HTML tags, CSS/JS selectors & functions, hex colors).
    static func styledInlineMarkdown(
        _ text: String,
        isDark: Bool,
        highlightLeadIn: Bool = false,
        enableFileLinks: Bool = false
    ) -> AttributedString {
        let cacheKey = "\(isDark ? 1 : 0)|\(highlightLeadIn ? 1 : 0)|\(enableFileLinks ? 1 : 0)|\(text)"
        if let cached = inlineMarkdownCache.value(forKey: cacheKey) {
            return cached
        }

        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        var attributed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)

        let p3 = P3PhosphorPalette(isDark: isDark)
        let codeForeground = p3.schematicBlue
        let codeBackground = p3.schematicBlue.opacity(isDark ? 0.13 : 0.10)

        let plainString = String(attributed.characters)
        var claimedRanges: [NSRange] = []

        for run in attributed.runs {
            if let existingLink = run.link {
                if let swiftRange = Range(run.range, in: plainString) {
                    claimedRanges.append(NSRange(swiftRange, in: plainString))
                }
                if enableFileLinks,
                   existingLink.scheme?.lowercased() == "file" {
                    let rawFilePath = existingLink.path
                    if !rawFilePath.isEmpty,
                       let fileURL = makeFileLinkURL(for: rawFilePath) {
                        attributed[run.range].link = fileURL
                    }
                }
            }
            if run.inlinePresentationIntent?.contains(.code) == true {
                attributed[run.range].font = .system(.footnote, design: .monospaced).weight(.medium)
                attributed[run.range].foregroundColor = codeForeground
                attributed[run.range].backgroundColor = codeBackground

                if let swiftRange = Range(run.range, in: plainString) {
                    claimedRanges.append(NSRange(swiftRange, in: plainString))
                    if run.link == nil, enableFileLinks {
                        let codeText = String(plainString[swiftRange])
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if isLinkableFileToken(codeText),
                           let fileURL = makeFileLinkURL(for: codeText) {
                            attributed[run.range].link = fileURL
                        }
                    }
                }
            }
        }

        let fullNSRange = NSRange(plainString.startIndex..<plainString.endIndex, in: plainString)

        // Claim URL ranges so URLs are not partially recolored as file paths or CSS selectors.
        let urlRanges: [NSRange] = urlRegex?.matches(in: plainString, range: fullNSRange).map(\.range) ?? []

        // 1. Optional bold bullet lead-in (e.g., "Unguarded DOM listeners:")
        if highlightLeadIn, let leadInNSRange = detectLeadInRange(in: plainString),
           !overlaps(leadInNSRange, with: claimedRanges),
           !overlaps(leadInNSRange, with: urlRanges),
           let attrRange = attributedRange(for: leadInNSRange, in: plainString, attributed: attributed) {
            attributed[attrRange].font = .subheadline.weight(.semibold)
            attributed[attrRange].foregroundColor = p3.leadInIvory
            claimedRanges.append(leadInNSRange)
        }

        // 2. Hex colors (#03adfc, #F2A93B) -> p3Phosphor
        applyTokenRegex(
            hexColorRegex,
            to: &attributed,
            plainString: plainString,
            fullRange: fullNSRange,
            claimedRanges: &claimedRanges,
            excludedRanges: urlRanges,
            font: .system(.footnote, design: .monospaced).weight(.semibold),
            foreground: p3.p3Phosphor,
            background: nil
        )

        // 3. HTML / XML tags (<style>, <script>, </code>) -> lavenderKeyword
        applyTokenRegex(
            htmlTagRegex,
            to: &attributed,
            plainString: plainString,
            fullRange: fullNSRange,
            claimedRanges: &claimedRanges,
            excludedRanges: urlRanges,
            font: .system(.footnote, design: .monospaced),
            foreground: p3.lavenderKeyword,
            background: nil
        )

        // 4. File paths & line ranges (public/styles.css:8, L230-L236) -> schematicBlue + subtle pill
        let pathBackground = p3.schematicBlue.opacity(isDark ? 0.10 : 0.08)
        let fileLinkBuilder: ((String) -> URL?)? = enableFileLinks ? { makeFileLinkURL(for: $0) } : nil
        for regex in [filePathWithSlashRegex, standaloneFileRegex] {
            applyTokenRegex(
                regex,
                to: &attributed,
                plainString: plainString,
                fullRange: fullNSRange,
                claimedRanges: &claimedRanges,
                excludedRanges: urlRanges,
                font: .system(.footnote, design: .monospaced).weight(.medium),
                foreground: p3.schematicBlue,
                background: pathBackground,
                linkBuilder: fileLinkBuilder
            )
        }
        applyTokenRegex(
            lineRangeRegex,
            to: &attributed,
            plainString: plainString,
            fullRange: fullNSRange,
            claimedRanges: &claimedRanges,
            excludedRanges: urlRanges,
            font: .system(.footnote, design: .monospaced).weight(.medium),
            foreground: p3.schematicBlue,
            background: pathBackground
        )

        // 5. CSS custom properties, CLI flags, function calls & dot selectors/members -> p31Mint
        for regex in [cssVarOrFlagRegex, functionCallRegex, dotSelectorOrMemberRegex] {
            applyTokenRegex(
                regex,
                to: &attributed,
                plainString: plainString,
                fullRange: fullNSRange,
                claimedRanges: &claimedRanges,
                excludedRanges: urlRanges,
                font: .system(.footnote, design: .monospaced),
                foreground: p3.p31Mint,
                background: nil
            )
        }

        inlineMarkdownCache.insert(attributed, forKey: cacheKey)
        return attributed
    }

    private static func startsNewStructuralBlock(_ rawLine: String) -> Bool {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return true }
        if trimmed.hasPrefix("# ") || trimmed.hasPrefix("## ") || trimmed.hasPrefix("### ") || trimmed.hasPrefix("#### ") {
            return true
        }
        if isHorizontalRule(trimmed) { return true }
        if trimmed.hasPrefix("> ") || trimmed == ">" { return true }
        if isPipeDelimitedLine(trimmed) { return true }
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") { return true }
        if trimmed.hasPrefix("✓") || trimmed.hasPrefix("✔") { return true }
        let lower = trimmed.lowercased()
        if trimmed.hasPrefix("✗") || trimmed.hasPrefix("✘") || lower.hasPrefix("error:") { return true }
        if trimmed.hasPrefix("⚠") || lower.hasPrefix("warning:") { return true }
        if parseCursorNumberedPrefix(trimmed) != nil { return true }
        if parseNumberedPrefix(trimmed) != nil { return true }
        return false
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.filter { $0 != " " && $0 != "\t" }
        guard stripped.count >= 3 else { return false }
        guard let first = stripped.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return stripped.allSatisfy { $0 == first }
    }

    private static func isPipeDelimitedLine(_ rawLine: String) -> Bool {
        AgentTranscriptParser.splitTableRowCells(rawLine) != nil
    }

    private static func shouldJoinHyphenated(previous: String, next: String) -> Bool {
        guard previous.hasSuffix("-"),
              previous.count >= 2,
              let firstNext = next.first,
              firstNext.isLetter || firstNext.isNumber else {
            return false
        }
        let beforeHyphen = previous[previous.index(previous.endIndex, offsetBy: -2)]
        return beforeHyphen.isLetter || beforeHyphen.isNumber
    }

    private static func isSectionHeadingTitle(_ remainder: String) -> Bool {
        let trimmed = remainder.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 72 else { return false }
        guard !trimmed.contains("`"), !trimmed.contains("://") else { return false }

        if let last = trimmed.last, ".!,?;".contains(last) {
            return false
        }

        if let colonIndex = trimmed.firstIndex(of: ":") {
            let afterColon = trimmed[trimmed.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            if !afterColon.isEmpty {
                return false
            }
        }

        let rawWords = trimmed.split(whereSeparator: { $0.isWhitespace })
        var significantWordCount = 0

        for rawWord in rawWords {
            let cleaned = rawWord.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}\"'.,:;–—-/+&"))
            guard !cleaned.isEmpty else { continue }
            guard cleaned.contains(where: { $0.isLetter }) else { continue }

            let lowered = cleaned.lowercased()
            if significantWordCount > 0 && minorTitleWords.contains(lowered) {
                continue
            }

            // Require significant words to be capitalized (or mixed-case brand/tech terms like iOS/macOS).
            let hasLeadingUppercase = cleaned.first?.isUppercase == true
            let isMixedCaseTechTerm = cleaned.contains(where: { $0.isUppercase }) && !cleaned.contains(" ")
            guard hasLeadingUppercase || isMixedCaseTechTerm else {
                return false
            }

            significantWordCount += 1
        }

        return significantWordCount >= 2
    }

    private static func detectLeadInRange(in plainString: String) -> NSRange? {
        guard let colonIndex = plainString.firstIndex(of: ":") else { return nil }
        let prefixLength = plainString.distance(from: plainString.startIndex, to: colonIndex)
        guard prefixLength >= 2, prefixLength <= 55 else { return nil }

        let afterColon = plainString.index(after: colonIndex)
        if afterColon < plainString.endIndex {
            // Avoid matching URLs (`https://`) or file:line (`script.js:8`).
            if plainString[colonIndex...].hasPrefix("://") { return nil }
            guard plainString[afterColon].isWhitespace else { return nil }
        }

        let prefix = plainString[..<colonIndex]
        if prefix.contains("://") { return nil }
        // Avoid treating a bare file path before a colon as a prose lead-in.
        if !prefix.contains(" "), prefix.contains("/") || prefix.contains(".") {
            return nil
        }

        let inclusiveRange = plainString.startIndex..<afterColon
        return NSRange(inclusiveRange, in: plainString)
    }

    private static func isLinkableFileToken(_ token: String) -> Bool {
        guard !token.isEmpty, !token.contains("://") else { return false }
        let fullRange = NSRange(token.startIndex..<token.endIndex, in: token)
        for regex in [filePathWithSlashRegex, standaloneFileRegex] {
            guard let regex else { continue }
            if let match = regex.firstMatch(in: token, range: fullRange),
               match.range == fullRange {
                return true
            }
        }
        return false
    }

    private static func applyTokenRegex(
        _ regex: NSRegularExpression?,
        to attributed: inout AttributedString,
        plainString: String,
        fullRange: NSRange,
        claimedRanges: inout [NSRange],
        excludedRanges: [NSRange],
        font: Font,
        foreground: Color,
        background: Color?,
        linkBuilder: ((String) -> URL?)? = nil
    ) {
        guard let regex else { return }
        let matches = regex.matches(in: plainString, range: fullRange)
        for match in matches {
            let nsRange = match.range
            guard nsRange.length > 0,
                  !overlaps(nsRange, with: claimedRanges),
                  !overlaps(nsRange, with: excludedRanges),
                  let attrRange = attributedRange(for: nsRange, in: plainString, attributed: attributed) else {
                continue
            }
            attributed[attrRange].font = font
            attributed[attrRange].foregroundColor = foreground
            if let background {
                attributed[attrRange].backgroundColor = background
            }
            if let linkBuilder,
               let swiftRange = Range(nsRange, in: plainString),
               let url = linkBuilder(String(plainString[swiftRange])) {
                attributed[attrRange].link = url
            }
            claimedRanges.append(nsRange)
        }
    }

    private static func overlaps(_ range: NSRange, with others: [NSRange]) -> Bool {
        others.contains { NSIntersectionRange($0, range).length > 0 }
    }

    private static func attributedRange(
        for nsRange: NSRange,
        in plainString: String,
        attributed: AttributedString
    ) -> Range<AttributedString.Index>? {
        guard let swiftRange = Range(nsRange, in: plainString),
              let start = AttributedString.Index(swiftRange.lowerBound, within: attributed),
              let end = AttributedString.Index(swiftRange.upperBound, within: attributed),
              start < end else {
            return nil
        }
        return start..<end
    }

    private static func parseCursorNumberedPrefix(_ trimmed: String) -> (String, Character, String)? {
        guard let first = trimmed.first, first == "❯" || first == "›" || first == ">" else {
            return nil
        }
        let afterCursor = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !afterCursor.isEmpty else { return nil }
        return parseNumberedPrefix(afterCursor)
    }

    private static func parseNumberedPrefix(_ trimmed: String) -> (String, Character, String)? {
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx].isASCII, trimmed[idx].isNumber {
            idx = trimmed.index(after: idx)
        }
        guard idx > trimmed.startIndex, idx < trimmed.endIndex else { return nil }
        let delimiter = trimmed[idx]
        guard delimiter == "." || delimiter == ")" else { return nil }
        let afterDelimiter = trimmed.index(after: idx)
        guard afterDelimiter < trimmed.endIndex, trimmed[afterDelimiter] == " " else { return nil }
        let remainder = String(trimmed[trimmed.index(after: afterDelimiter)...])
        guard !remainder.isEmpty else { return nil }
        return (String(trimmed[..<idx]), delimiter, remainder)
    }
}

/// Pure, unit-testable Markdown exporter for 1-tap sharing of AI assistant responses.
enum AgentAssistantMarkdownExporter {
    /// Normalizes line endings, trims per-line trailing spaces/tabs, and strips leading/trailing blank lines
    /// while preserving internal blank lines, fenced code blocks, lists, and Markdown tables.
    static func cleanMarkdown(from raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { rawLine -> String in
                var line = String(rawLine)
                while let last = line.last, last == " " || last == "\t" {
                    line.removeLast()
                }
                return line
            }

        while let first = lines.first, first.isEmpty {
            lines.removeFirst()
        }
        while let last = lines.last, last.isEmpty {
            lines.removeLast()
        }

        return lines.joined(separator: "\n")
    }
}

/// Borderless editorial assistant message flowing directly on the Smoked Carbon canvas.
struct AgentAssistantMessageBlock: View {
    private static let nonLatestLineLimit = 12
    private static let nonLatestCharLimit = 700
    private static let latestLineLimit = 30
    private static let latestCharLimit = 2400
    private static let collapsedPreviewLineCount = 10
    private static let collapsedPreviewCharLimit = 560

    let text: String
    let agentName: String
    let agentSymbol: String
    let agentSlug: String
    let sessionName: String?
    let hostLabel: String?
    let agentTint: Color?
    let isLatestMessage: Bool
    let showHeader: Bool
    let palette: ProDesign.Palette
    let onOpenFilePath: ((String) -> Void)?

    @State private var isExpanded: Bool
    @State private var copied = false
    @State private var showingSelectTextSheet = false

    init(
        text: String,
        agentName: String = "Assistant",
        agentSymbol: String = "sparkles",
        agentSlug: String = "",
        sessionName: String? = nil,
        hostLabel: String? = nil,
        agentTint: Color? = nil,
        isLatestMessage: Bool = false,
        showHeader: Bool = false,
        palette: ProDesign.Palette,
        onOpenFilePath: ((String) -> Void)? = nil
    ) {
        self.text = text
        self.agentName = agentName
        self.agentSymbol = agentSymbol
        self.agentSlug = agentSlug
        self.sessionName = sessionName
        self.hostLabel = hostLabel
        self.agentTint = agentTint
        self.isLatestMessage = isLatestMessage
        self.showHeader = showHeader
        self.palette = palette
        self.onOpenFilePath = onOpenFilePath
        _isExpanded = State(initialValue: isLatestMessage)
    }

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var effectiveTint: Color {
        agentTint ?? p3.p3Phosphor
    }

    private var canvasFill: Color {
        p3.smokedCarbon
    }

    private var normalizedLines: [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    private var isCollapsible: Bool {
        let lineCount = normalizedLines.count
        if isLatestMessage {
            return lineCount > Self.latestLineLimit || text.count > Self.latestCharLimit
        }
        return lineCount > Self.nonLatestLineLimit || text.count > Self.nonLatestCharLimit
    }

    private var isShowingCollapsed: Bool {
        isCollapsible && !isExpanded
    }

    private var hiddenLineCount: Int {
        max(0, normalizedLines.count - Self.collapsedPreviewLineCount)
    }

    private var displayedText: String {
        guard isShowingCollapsed else { return text }
        let lines = normalizedLines
        var preview: String
        if lines.count > Self.collapsedPreviewLineCount {
            preview = lines.prefix(Self.collapsedPreviewLineCount).joined(separator: "\n")
        } else {
            preview = text
        }
        if preview.count > Self.collapsedPreviewCharLimit {
            let cutoff = preview.index(preview.startIndex, offsetBy: Self.collapsedPreviewCharLimit)
            let prefix = preview[..<cutoff]
            if let lastSpace = prefix.lastIndex(where: { $0.isWhitespace }) {
                preview = String(prefix[..<lastSpace]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
            } else {
                preview = String(prefix) + "…"
            }
        }
        return preview
    }

    private var segments: [MarkdownSegment] {
        AgentTranscriptParser.splitMarkdownSegments(displayedText)
    }

    private var toggleButtonTitle: String {
        if isExpanded {
            return "Show less"
        }
        if hiddenLineCount > 0 {
            let unit = hiddenLineCount == 1 ? "line" : "lines"
            return "Show more (\(hiddenLineCount) more \(unit))"
        }
        return "Show more"
    }

    private var shareMarkdownPayload: String {
        AgentAssistantMarkdownExporter.cleanMarkdown(from: text)
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = text
            AppHaptics.impact(.light)
            withAnimation(.easeInOut(duration: 0.15)) {
                copied = true
            }
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation(.easeInOut(duration: 0.15)) {
                    copied = false
                }
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(copied ? p3.p31Mint : p3.calmMutedText.opacity(0.85))
                .frame(width: 26, height: 26, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "Copied message" : "Copy message")
    }

    private func shareButton(markdown: String) -> some View {
        ShareLink(item: markdown) {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(p3.calmMutedText.opacity(0.85))
                .frame(width: 26, height: 26, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Share message as Markdown")
    }

    private var selectTextButton: some View {
        Button {
            AppHaptics.impact(.light)
            showingSelectTextSheet = true
        } label: {
            Image(systemName: "text.cursor")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(p3.calmMutedText.opacity(0.85))
                .frame(width: 26, height: 26, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Select text")
        .accessibilityHint("Open full message for continuous text selection")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .prose(let proseText):
                        AgentMarkdownProseView(
                            text: proseText,
                            agentTint: effectiveTint,
                            isDark: palette.isDark,
                            onOpenFilePath: onOpenFilePath
                        )
                    case .codeBlock(let language, let code):
                        AgentCodeBlockCard(language: language, code: code, palette: palette)
                    case .table(let headers, let rows):
                        AgentMarkdownTableView(
                            headers: headers,
                            rows: rows,
                            isDark: palette.isDark,
                            onOpenFilePath: onOpenFilePath
                        )
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if isShowingCollapsed {
                    LinearGradient(
                        colors: [
                            canvasFill.opacity(0),
                            canvasFill.opacity(0.88),
                            canvasFill,
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 36)
                    .allowsHitTesting(false)
                }
            }

            if isCollapsible {
                Button {
                    AppHaptics.impact(.light)
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                        Text(toggleButtonTitle)
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(p3.calmMutedText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        p3.machinedGraphite,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(p3.subtleCardBorder, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(toggleButtonTitle)
            }

            HStack(spacing: 6) {
                copyButton

                let markdown = shareMarkdownPayload
                if !markdown.isEmpty {
                    shareButton(markdown: markdown)
                    selectTextButton
                }
            }
            .padding(.top, 1)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showingSelectTextSheet) {
            AgentFullTurnTextSelectionSheet(
                text: text,
                palette: palette
            )
        }
    }
}

/// Renders assistant prose with Warm Ivory body text, Schematic Blue inline code, and P3 status lines.
private struct AgentMarkdownProseView: View {
    let text: String
    let agentTint: Color
    let isDark: Bool
    var onOpenFilePath: ((String) -> Void)? = nil

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: isDark)
    }

    private var enableFileLinks: Bool {
        onOpenFilePath != nil
    }

    private var lines: [AgentMarkdownLineKind] {
        AgentRichMarkdownStyler.parseLines(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, kind in
                lineView(for: kind, isFirst: index == 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(p3.schematicBlue)
        .environment(\.openURL, OpenURLAction { url in
            if let onOpenFilePath,
               let filePath = AgentRichMarkdownStyler.extractFilePath(from: url) {
                AppHaptics.impact(.light)
                onOpenFilePath(filePath)
                return .handled
            }
            return .systemAction
        })
    }

    @ViewBuilder
    private func lineView(for kind: AgentMarkdownLineKind, isFirst: Bool) -> some View {
        switch kind {
        case .heading(let level, let content):
            let headingFont: UIFont = level == 1
                ? SelectableRichTextView.scaledFont(textStyle: .headline, weight: .bold)
                : (level == 2
                    ? SelectableRichTextView.scaledFont(textStyle: .subheadline, weight: .bold)
                    : (level == 3
                        ? SelectableRichTextView.scaledFont(textStyle: .subheadline, weight: .semibold)
                        : SelectableRichTextView.scaledFont(textStyle: .footnote, weight: .bold)))
            let headingColor = level <= 2 ? p3.leadInIvory : (level == 3 ? p3.warmIvory : p3.sectionHeadingGold)

            SelectableRichTextView(
                attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                    content,
                    isDark: isDark,
                    enableFileLinks: enableFileLinks
                ),
                baseFont: headingFont,
                baseColor: UIColor(headingColor),
                linkColor: UIColor(p3.schematicBlue),
                lineSpacing: 2,
                expandsToFullWidth: true,
                onOpenFilePath: onOpenFilePath
            )
            .padding(.top, isFirst ? 2 : 6)

        case .blockquote(let content):
            HStack(alignment: .top, spacing: 9) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(agentTint.opacity(isDark ? 0.7 : 0.6))
                    .frame(width: 3)

                SelectableRichTextView(
                    attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                        content,
                        isDark: isDark,
                        enableFileLinks: enableFileLinks
                    ),
                    baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline),
                    baseColor: UIColor(p3.warmIvory.opacity(isDark ? 0.86 : 0.82)),
                    linkColor: UIColor(p3.schematicBlue),
                    lineSpacing: 3,
                    isItalic: true,
                    expandsToFullWidth: true,
                    onOpenFilePath: onOpenFilePath
                )
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 9)
            .background(
                (isDark ? Color.white.opacity(0.03) : Color.black.opacity(0.03)),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .fixedSize(horizontal: false, vertical: true)

        case .horizontalRule:
            Rectangle()
                .fill(p3.hairlineBorder)
                .frame(height: 1)
                .padding(.vertical, 4)

        case .taskItem(let indent, let isChecked, let content):
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isChecked ? p3.p31Mint : p3.mutedSlate)
                    .padding(.top, 2.5)

                SelectableRichTextView(
                    attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                        content,
                        isDark: isDark,
                        highlightLeadIn: true,
                        enableFileLinks: enableFileLinks
                    ),
                    baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline),
                    baseColor: UIColor(isChecked ? p3.warmIvory.opacity(0.68) : p3.warmIvory),
                    linkColor: UIColor(p3.schematicBlue),
                    lineSpacing: 4,
                    isStrikethrough: isChecked,
                    strikethroughColor: UIColor(p3.mutedSlate),
                    expandsToFullWidth: true,
                    onOpenFilePath: onOpenFilePath
                )
            }
            .padding(.leading, CGFloat(min(indent, 3)) * 12)

        case .sectionHeading(let number, let title):
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 7) {
                    Text(number)
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .foregroundStyle(p3.p3Phosphor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            p3.p3Phosphor.opacity(isDark ? 0.16 : 0.12),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(p3.p3Phosphor.opacity(isDark ? 0.34 : 0.28), lineWidth: 0.6)
                        )

                    SelectableRichTextView(
                        attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                            title,
                            isDark: isDark,
                            enableFileLinks: enableFileLinks
                        ),
                        baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline, weight: .bold),
                        baseColor: UIColor(p3.sectionHeadingGold),
                        linkColor: UIColor(p3.schematicBlue),
                        lineSpacing: 2,
                        expandsToFullWidth: true,
                        onOpenFilePath: onOpenFilePath
                    )
                    .padding(.top, 1)
                }

                Rectangle()
                    .fill(p3.p3Phosphor.opacity(isDark ? 0.20 : 0.16))
                    .frame(height: 0.75)
            }
            .padding(.top, isFirst ? 2 : 6)
            .padding(.bottom, 2)

        case .bullet(let indent, let content):
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(p3.warmIvory.opacity(isDark ? 0.65 : 0.55))
                    .frame(width: 4.5, height: 4.5)
                    .padding(.top, 7)

                SelectableRichTextView(
                    attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                        content,
                        isDark: isDark,
                        highlightLeadIn: true,
                        enableFileLinks: enableFileLinks
                    ),
                    baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline),
                    baseColor: UIColor(p3.warmIvory),
                    linkColor: UIColor(p3.schematicBlue),
                    lineSpacing: 4,
                    expandsToFullWidth: true,
                    onOpenFilePath: onOpenFilePath
                )
            }
            .padding(.leading, CGFloat(min(indent, 3)) * 12)

        case .numbered(let indent, let number, let content):
            HStack(alignment: .top, spacing: 6) {
                Text("\(number).")
                    .font(.system(.caption, design: .monospaced).weight(.bold))
                    .foregroundStyle(agentTint)
                    .padding(.top, 2)

                SelectableRichTextView(
                    attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                        content,
                        isDark: isDark,
                        enableFileLinks: enableFileLinks
                    ),
                    baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline),
                    baseColor: UIColor(p3.warmIvory),
                    linkColor: UIColor(p3.schematicBlue),
                    lineSpacing: 4,
                    expandsToFullWidth: true,
                    onOpenFilePath: onOpenFilePath
                )
            }
            .padding(.leading, CGFloat(min(indent, 3)) * 12)

        case .statusSuccess(let line):
            SelectableRichTextView(
                attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                    line,
                    isDark: isDark,
                    enableFileLinks: enableFileLinks
                ),
                baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline, weight: .medium),
                baseColor: UIColor(p3.p31Mint),
                linkColor: UIColor(p3.schematicBlue),
                lineSpacing: 3,
                expandsToFullWidth: true,
                onOpenFilePath: onOpenFilePath
            )

        case .statusError(let line):
            SelectableRichTextView(
                attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                    line,
                    isDark: isDark,
                    enableFileLinks: enableFileLinks
                ),
                baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline, weight: .medium),
                baseColor: UIColor(p3.avionicsVermilion),
                linkColor: UIColor(p3.schematicBlue),
                lineSpacing: 3,
                expandsToFullWidth: true,
                onOpenFilePath: onOpenFilePath
            )

        case .statusWarning(let line):
            SelectableRichTextView(
                attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                    line,
                    isDark: isDark,
                    enableFileLinks: enableFileLinks
                ),
                baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline, weight: .medium),
                baseColor: UIColor(p3.p3Phosphor),
                linkColor: UIColor(p3.schematicBlue),
                lineSpacing: 3,
                expandsToFullWidth: true,
                onOpenFilePath: onOpenFilePath
            )

        case .paragraph(let content):
            SelectableRichTextView(
                attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                    content,
                    isDark: isDark,
                    enableFileLinks: enableFileLinks
                ),
                baseFont: SelectableRichTextView.scaledFont(textStyle: .subheadline),
                baseColor: UIColor(p3.warmIvory),
                linkColor: UIColor(p3.schematicBlue),
                lineSpacing: 4,
                expandsToFullWidth: true,
                onOpenFilePath: onOpenFilePath
            )

        case .blank:
            Spacer()
                .frame(height: 3)
        }
    }
}

/// Recessed Smoked-Graphite Markdown table card supporting adaptive 2-column mobile layouts
/// and smooth horizontal scrolling for 3+ column tables.
struct AgentMarkdownTableView: View {
    let headers: [String]
    let rows: [[String]]
    let isDark: Bool
    var onOpenFilePath: ((String) -> Void)? = nil

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: isDark)
    }

    private var enableFileLinks: Bool {
        onOpenFilePath != nil
    }

    private var cardBorderColor: Color {
        p3.subtleCardBorder
    }

    private var headerBackground: Color {
        isDark ? Color.white.opacity(0.03) : Color.black.opacity(0.04)
    }

    private var alternatingRowBackground: Color {
        isDark ? Color.white.opacity(0.02) : Color.black.opacity(0.02)
    }

    private var isTwoColumnCompactKey: Bool {
        guard headers.count == 2 else { return false }
        let maxKeyLength = ([headers[0]] + rows.compactMap(\.first)).map(\.count).max() ?? 0
        return maxKeyLength <= 22
    }

    private func preferredMinWidth(forColumn col: Int) -> CGFloat {
        let headerLen = col < headers.count ? headers[col].count : 0
        let maxRowLen = rows.compactMap { col < $0.count ? $0[col].count : nil }.max() ?? 0
        let longest = max(headerLen, maxRowLen)
        if longest <= 10 { return 88 }
        if longest <= 20 { return 120 }
        return 160
    }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        Group {
            if headers.count <= 2 {
                tableGrid(isScrollable: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    tableGrid(isScrollable: true)
                }
            }
        }
        .background(p3.machinedGraphite, in: cardShape)
        .clipShape(cardShape)
        .overlay(
            cardShape
                .strokeBorder(cardBorderColor, lineWidth: 1)
        )
        .tint(p3.schematicBlue)
        .environment(\.openURL, OpenURLAction { url in
            if let onOpenFilePath,
               let filePath = AgentRichMarkdownStyler.extractFilePath(from: url) {
                AppHaptics.impact(.light)
                onOpenFilePath(filePath)
                return .handled
            }
            return .systemAction
        })
    }

    @ViewBuilder
    private func tableGrid(isScrollable: Bool) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(headers.enumerated()), id: \.offset) { colIndex, header in
                    headerCell(header, colIndex: colIndex, isScrollable: isScrollable)
                }
            }
            .background(headerBackground)

            Rectangle()
                .fill(cardBorderColor)
                .frame(height: 0.5)
                .gridCellUnsizedAxes(.horizontal)

            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                GridRow {
                    ForEach(0..<headers.count, id: \.self) { colIndex in
                        let cellText = colIndex < row.count ? row[colIndex] : ""
                        bodyCell(cellText, colIndex: colIndex, isScrollable: isScrollable)
                    }
                }
                .background(rowIndex % 2 == 1 ? alternatingRowBackground : Color.clear)

                if rowIndex < rows.count - 1 {
                    Rectangle()
                        .fill(cardBorderColor.opacity(isDark ? 0.65 : 0.75))
                        .frame(height: 0.5)
                        .gridCellUnsizedAxes(.horizontal)
                }
            }
        }
    }

    @ViewBuilder
    private func headerCell(_ text: String, colIndex: Int, isScrollable: Bool) -> some View {
        let expands = !isScrollable && !(headers.count == 2 && isTwoColumnCompactKey && colIndex == 0)
        let label = SelectableRichTextView(
            attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                text,
                isDark: isDark,
                enableFileLinks: enableFileLinks
            ),
            baseFont: SelectableRichTextView.scaledFont(textStyle: .caption1, weight: .bold),
            baseColor: UIColor(p3.leadInIvory),
            linkColor: UIColor(p3.schematicBlue),
            lineSpacing: 2,
            expandsToFullWidth: expands,
            onOpenFilePath: onOpenFilePath
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 8)

        applyColumnSizing(to: label, colIndex: colIndex, isScrollable: isScrollable)
    }

    @ViewBuilder
    private func bodyCell(_ text: String, colIndex: Int, isScrollable: Bool) -> some View {
        let expands = !isScrollable && !(headers.count == 2 && isTwoColumnCompactKey && colIndex == 0)
        let label = SelectableRichTextView(
            attributedText: AgentRichMarkdownStyler.styledInlineMarkdown(
                text,
                isDark: isDark,
                enableFileLinks: enableFileLinks
            ),
            baseFont: SelectableRichTextView.scaledFont(
                textStyle: .footnote,
                weight: colIndex == 0 && isTwoColumnCompactKey ? .semibold : .regular
            ),
            baseColor: UIColor(colIndex == 0 && headers.count == 2 ? p3.leadInIvory : p3.warmIvory),
            linkColor: UIColor(p3.schematicBlue),
            lineSpacing: 3,
            expandsToFullWidth: expands,
            onOpenFilePath: onOpenFilePath
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 8)

        applyColumnSizing(to: label, colIndex: colIndex, isScrollable: isScrollable)
    }

    @ViewBuilder
    private func applyColumnSizing<Content: View>(
        to content: Content,
        colIndex: Int,
        isScrollable: Bool
    ) -> some View {
        if isScrollable {
            content
                .frame(
                    minWidth: preferredMinWidth(forColumn: colIndex),
                    maxWidth: 240,
                    alignment: .leading
                )
        } else if headers.count == 2 && isTwoColumnCompactKey && colIndex == 0 {
            content
                .frame(minWidth: 72, maxWidth: 132, alignment: .leading)
        } else {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Pure, fast, zero-dependency syntax colorizer for fenced code blocks and diffs.
enum AgentCodeSyntaxHighlighter {
    private static let keywords: Set<String> = [
        "func", "struct", "class", "enum", "protocol", "extension", "actor",
        "let", "var", "if", "else", "guard", "switch", "case", "default",
        "for", "while", "repeat", "in", "return", "throw", "throws", "try",
        "catch", "do", "import", "async", "await", "public", "private",
        "internal", "fileprivate", "open", "static", "final", "override",
        "mutating", "weak", "unowned", "self", "Self", "super", "init",
        "deinit", "some", "any", "where", "as", "is", "typealias",
        "def", "lambda", "from", "pass", "with", "yield", "elif",
        "const", "function", "export", "interface", "type", "new", "this",
        "fn", "pub", "mod", "use", "impl", "match", "package", "defer",
        "true", "false", "nil", "null", "None", "True", "False", "undefined",
        "echo", "then", "fi", "done", "esac",
    ]

    private static let hashCommentLanguages: Set<String> = [
        "py", "python", "sh", "bash", "zsh", "shell", "yaml", "yml", "toml", "rb", "ruby", "r", "perl",
    ]

    private static let highlightCache = AttributedStringCache(countLimit: 128)

    static func highlight(_ code: String, language: String?, isDark: Bool) -> AttributedString {
        guard !code.isEmpty else { return AttributedString() }

        let normalizedLang = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cacheKey = "\(isDark ? 1 : 0)|\(normalizedLang ?? "")|\(code)"
        if let cached = highlightCache.value(forKey: cacheKey) {
            return cached
        }

        let isDiff = normalizedLang == "diff"
            || normalizedLang == "patch"
            || (normalizedLang == nil && looksLikeDiff(code))

        let highlighted: AttributedString
        if isDiff {
            highlighted = highlightDiff(code, isDark: isDark)
        } else {
            highlighted = highlightCode(code, language: normalizedLang, isDark: isDark)
        }
        highlightCache.insert(highlighted, forKey: cacheKey)
        return highlighted
    }

    private static func looksLikeDiff(_ code: String) -> Bool {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: true)
        guard !lines.isEmpty else { return false }
        if lines.contains(where: { $0.hasPrefix("@@ ") || $0.hasPrefix("diff --git") }) {
            return true
        }
        let hasPlus = lines.contains(where: { $0.hasPrefix("+") && !$0.hasPrefix("++") })
        let hasMinus = lines.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") })
        if hasPlus && hasMinus {
            let diffShapedCount = lines.filter { line in
                line.hasPrefix("+") || line.hasPrefix("-") || line.hasPrefix(" ") || line.hasPrefix("@@")
            }.count
            return diffShapedCount == lines.count
        }
        return false
    }

    private static func highlightDiff(_ code: String, isDark: Bool) -> AttributedString {
        let p3 = P3PhosphorPalette(isDark: isDark)
        let addedColor = p3.p31Mint
        let removedColor = p3.avionicsVermilion
        let hunkColor = p3.lavenderKeyword
        let headerColor = p3.schematicBlue
        let baseColor = p3.warmIvory

        var result = AttributedString()
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, rawLine) in lines.enumerated() {
            let lineStr = String(rawLine)
            var piece = AttributedString(lineStr)
            if lineStr.hasPrefix("@@") {
                piece.foregroundColor = hunkColor
            } else if lineStr.hasPrefix("+++") || lineStr.hasPrefix("---") || lineStr.hasPrefix("diff ") {
                piece.foregroundColor = headerColor
            } else if lineStr.hasPrefix("+") {
                piece.foregroundColor = addedColor
                piece.backgroundColor = addedColor.opacity(isDark ? 0.12 : 0.10)
            } else if lineStr.hasPrefix("-") {
                piece.foregroundColor = removedColor
                piece.backgroundColor = removedColor.opacity(isDark ? 0.12 : 0.10)
            } else {
                piece.foregroundColor = baseColor
            }
            result.append(piece)
            if index < lines.count - 1 {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    private static func highlightCode(_ code: String, language: String?, isDark: Bool) -> AttributedString {
        let p3 = P3PhosphorPalette(isDark: isDark)
        let commentColor = p3.mutedSlate
        let stringColor = p3.p31Mint
        let keywordColor = p3.lavenderKeyword
        let numberColor = p3.p3Phosphor
        let typeColor = p3.schematicBlue
        let baseColor = p3.warmIvory

        let allowHashComments = language == nil || hashCommentLanguages.contains(language ?? "")

        var result = AttributedString()
        let chars = Array(code)
        let count = chars.count
        var i = 0

        func appendToken(_ start: Int, _ end: Int, color: Color) {
            var token = AttributedString(String(chars[start..<end]))
            token.foregroundColor = color
            result.append(token)
        }

        while i < count {
            let ch = chars[i]

            // Multi-line block comment /* ... */
            if ch == "/", i + 1 < count, chars[i + 1] == "*" {
                let start = i
                i += 2
                while i + 1 < count, !(chars[i] == "*" && chars[i + 1] == "/") {
                    i += 1
                }
                i = min(count, i + 2)
                appendToken(start, i, color: commentColor)
                continue
            }

            // Single-line // comment
            if ch == "/", i + 1 < count, chars[i + 1] == "/" {
                let start = i
                while i < count, chars[i] != "\n" {
                    i += 1
                }
                appendToken(start, i, color: commentColor)
                continue
            }

            // Single-line # comment (shell/python/yaml or space-prefixed)
            if ch == "#", allowHashComments {
                let isDirective = (i + 1 < count && chars[i + 1].isLetter && language == "swift")
                if !isDirective {
                    let start = i
                    while i < count, chars[i] != "\n" {
                        i += 1
                    }
                    appendToken(start, i, color: commentColor)
                    continue
                }
            }

            // String literals ("..." or '...')
            if ch == "\"" || ch == "'" {
                let quote = ch
                let start = i
                i += 1
                while i < count, chars[i] != "\n" {
                    if chars[i] == "\\", i + 1 < count {
                        i += 2
                        continue
                    }
                    if chars[i] == quote {
                        i += 1
                        break
                    }
                    i += 1
                }
                appendToken(start, i, color: stringColor)
                continue
            }

            // Numeric literals
            if ch.isASCII && ch.isNumber {
                let start = i
                i += 1
                while i < count {
                    let c = chars[i]
                    if (c.isASCII && (c.isNumber || c.isHexDigit)) || c == "." || c == "_" || c == "x" || c == "X" {
                        i += 1
                    } else {
                        break
                    }
                }
                appendToken(start, i, color: numberColor)
                continue
            }

            // Identifiers (keywords & Capitalized types)
            if ch.isLetter || ch == "_" {
                let start = i
                i += 1
                while i < count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" {
                    i += 1
                }
                let word = String(chars[start..<i])
                if keywords.contains(word) {
                    appendToken(start, i, color: keywordColor)
                } else if let first = word.first, first.isUppercase, word.count > 1 {
                    appendToken(start, i, color: typeColor)
                } else {
                    appendToken(start, i, color: baseColor)
                }
                continue
            }

            // Punctuation / whitespace / operators
            let start = i
            i += 1
            while i < count {
                let next = chars[i]
                if next == "/" || next == "#" || next == "\"" || next == "'"
                    || (next.isASCII && next.isNumber)
                    || next.isLetter || next == "_" {
                    break
                }
                i += 1
            }
            appendToken(start, i, color: baseColor)
        }

        return result
    }
}

/// Crisp monospace code card in a Recessed Well (`#090B0E`) with technical header and 1-tap Copy button.
struct AgentCodeBlockCard: View {
    let language: String?
    let code: String
    let palette: ProDesign.Palette

    @State private var copied = false

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var normalizedLanguage: String {
        (language?.isEmpty == false ? language! : "code").lowercased()
    }

    private var lineCount: Int {
        guard !code.isEmpty else { return 0 }
        return code.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    private var headerMetadata: String {
        let unit = lineCount == 1 ? "LINE" : "LINES"
        return "\(normalizedLanguage.uppercased()) · \(lineCount) \(unit)"
    }

    private var languageTint: Color {
        switch normalizedLanguage {
        case "diff", "patch", "bash", "sh", "zsh", "shell":
            return p3.p3Phosphor
        default:
            return p3.schematicBlue
        }
    }

    private var headerFill: Color {
        palette.isDark
            ? Color.white.opacity(0.03)
            : Color.black.opacity(0.035)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(headerMetadata)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundStyle(languageTint.opacity(palette.isDark ? 0.88 : 0.92))

                Spacer(minLength: 8)

                Button {
                    UIPasteboard.general.string = code
                    AppHaptics.impact(.light)
                    withAnimation(.easeInOut(duration: 0.15)) {
                        copied = true
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        withAnimation(.easeInOut(duration: 0.15)) {
                            copied = false
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption2.weight(.semibold))
                        Text(copied ? "Copied" : "Copy")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(copied ? p3.p31Mint : p3.mutedSlate)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        palette.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.05),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy code block")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(headerFill)

            Rectangle()
                .fill(p3.hairlineBorder)
                .frame(height: 0.75)

            ScrollView(.horizontal, showsIndicators: false) {
                SelectableRichTextView(
                    attributedText: AgentCodeSyntaxHighlighter.highlight(code, language: language, isDark: palette.isDark),
                    baseFont: SelectableRichTextView.scaledFont(textStyle: .caption1, design: .monospaced),
                    baseColor: UIColor(p3.warmIvory),
                    linkColor: UIColor(p3.schematicBlue),
                    lineSpacing: 3,
                    expandsToFullWidth: false,
                    wrapsLines: false
                )
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(
            p3.machinedGraphite,
            in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                .strokeBorder(p3.subtleCardBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
    }
}

/// Semantic category for color-coding `AgentToolActivityPill`.
enum AgentToolActivityCategory: Equatable, Sendable {
    case error
    case edit
    case execution
    case inspect
    case neutral

    var systemImage: String {
        switch self {
        case .error: "exclamationmark.triangle.fill"
        case .edit: "pencil.and.outline"
        case .execution: "terminal.fill"
        case .inspect: "magnifyingglass"
        case .neutral: "wrench.and.screwdriver"
        }
    }

    func tintColor(isDark: Bool) -> Color {
        let p3 = P3PhosphorPalette(isDark: isDark)
        switch self {
        case .error: return p3.avionicsVermilion
        case .edit: return p3.p3Phosphor
        case .execution: return p3.p31Mint
        case .inspect: return p3.schematicBlue
        case .neutral: return p3.mutedSlate
        }
    }
}

/// Semantic tone for individual tool activity log entries inside an expanded pill.
enum AgentToolEntryTone: Equatable, Sendable {
    case addition
    case deletion
    case success
    case error
    case command
    case neutral

    func color(isDark: Bool) -> Color {
        let p3 = P3PhosphorPalette(isDark: isDark)
        switch self {
        case .addition, .success: return p3.p31Mint
        case .deletion, .error: return p3.avionicsVermilion
        case .command: return p3.schematicBlue
        case .neutral: return p3.mutedSlate
        }
    }
}

/// Pure, unit-testable semantic classifier for tool activity pills and entries.
enum AgentToolActivityClassifier {
    static func classify(summary: String, entries: [String]) -> AgentToolActivityCategory {
        let combined = ([summary] + entries).joined(separator: "\n")
        let lower = combined.lowercased()

        // 1. Error / Failed
        if lower.contains("error")
            || lower.contains("failed")
            || combined.contains("✗")
            || combined.contains("✘") {
            return .error
        }

        // 2. Edit / Write / Update
        if lower.contains("edited")
            || lower.contains("wrote")
            || lower.contains("update")
            || lower.contains("edit(")
            || lower.contains("write(") {
            return .edit
        }

        // 3. Test / Build / Success / Ran
        if lower.contains("passed")
            || lower.contains("succeeded")
            || combined.contains("✓")
            || combined.contains("✔")
            || lower.contains("ran ")
            || lower.contains("bash(") {
            return .execution
        }

        // 4. Read / Search / Inspect
        if lower.contains("read")
            || lower.contains("search")
            || lower.contains("grep")
            || lower.contains("glob")
            || lower.contains("inspect") {
            return .inspect
        }

        return .neutral
    }

    static func entryTone(for entry: String) -> AgentToolEntryTone {
        let trimmed = entry.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()

        if trimmed.hasPrefix("✗") || trimmed.hasPrefix("✘") || lower.contains("error") || lower.contains("failed") {
            return .error
        }
        if trimmed.hasPrefix("✓") || trimmed.hasPrefix("✔") || lower.contains("passed") || lower.contains("succeeded") {
            return .success
        }
        if trimmed.hasPrefix("+") || trimmed.hasPrefix("⎿  +") {
            return .addition
        }
        if trimmed.hasPrefix("-") || trimmed.hasPrefix("⎿  -") {
            return .deletion
        }
        if trimmed.hasPrefix("$") || trimmed.hasPrefix("● Bash") || trimmed.hasPrefix("● Run") {
            return .command
        }
        return .neutral
    }
}

/// Quiet, borderless inline thinking disclosure row styled directly on the Smoked Carbon canvas.
struct AgentThinkingPill: View {
    let summary: String
    let text: String
    let palette: ProDesign.Palette

    @State private var isExpanded = false

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var displaySummary: String {
        AgentChatActivityGrouper.compactThinkingLabel(summary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                AppHaptics.impact(.light)
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(p3.calmMutedText)

                    Text(displaySummary)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(p3.calmMutedText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(p3.calmMutedText.opacity(0.75))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(displaySummary)
            .accessibilityHint(isExpanded ? "Collapse reasoning" : "Expand reasoning")

            if isExpanded {
                HStack(alignment: .top, spacing: 10) {
                    Rectangle()
                        .fill(p3.subtleCardBorder)
                        .frame(width: 1.5)

                    SelectableRichTextView(
                        plainText: text,
                        baseFont: SelectableRichTextView.scaledFont(textStyle: .footnote),
                        baseColor: UIColor(palette.isDark ? p3.warmIvory.opacity(0.76) : p3.calmMutedText),
                        linkColor: UIColor(p3.schematicBlue),
                        lineSpacing: 3,
                        isItalic: true,
                        expandsToFullWidth: true
                    )
                }
                .padding(.leading, 5)
                .padding(.vertical, 2)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Quiet, borderless inline working / thinking status row rendered directly on `#0C0E11`.
struct AgentLiveWorkingRow: View {
    let label: String
    let agentTint: Color
    let isDark: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBreathing = false

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: isDark)
    }

    var body: some View {
        HStack(spacing: 8) {
            ProStatusLED(
                color: p3.p31Mint,
                size: 7,
                glow: true,
                pulse: true
            )
            .frame(width: 12, height: 12)

            Text(label)
                .font(.footnote.weight(.medium))
                .foregroundStyle(p3.calmMutedText)
                .opacity(reduceMotion ? 1.0 : (isBreathing ? 0.56 : 0.96))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true)) {
                isBreathing = true
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                withAnimation(.none) {
                    isBreathing = false
                }
            } else {
                withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true)) {
                    isBreathing = true
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Agent status: \(label)")
    }
}

/// Quiet, borderless inline disclosure row grouping consecutive thinking & tool/command steps
/// (e.g. `Thought 14s · 2 commands ›`) that expands inline on tap.
struct AgentActivityGroupRow: View {
    let steps: [AgentActivityStep]
    let palette: ProDesign.Palette

    @State private var isExpanded = false

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var summary: String {
        AgentChatActivityGrouper.summaryText(for: steps)
    }

    private var iconName: String {
        AgentChatActivityGrouper.leadingSymbol(for: steps)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                AppHaptics.impact(.light)
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: iconName)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(p3.calmMutedText)

                    Text(summary)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(p3.calmMutedText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(p3.calmMutedText.opacity(0.75))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(summary)
            .accessibilityHint(isExpanded ? "Collapse activity steps" : "Expand activity steps")

            if isExpanded {
                HStack(alignment: .top, spacing: 10) {
                    Rectangle()
                        .fill(p3.subtleCardBorder)
                        .frame(width: 1.5)

                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(steps) { step in
                            switch step {
                            case .thinking(_, let stepSummary, let stepText):
                                AgentThinkingPill(
                                    summary: stepSummary,
                                    text: stepText,
                                    palette: palette
                                )
                            case .toolActivity(_, let stepSummary, let entries):
                                AgentToolActivityPill(
                                    summary: stepSummary,
                                    entries: entries,
                                    palette: palette
                                )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 5)
                .padding(.vertical, 2)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Quiet, borderless inline tool/command disclosure row that expands on tap to reveal command output.
struct AgentToolActivityPill: View {
    let summary: String
    let entries: [String]
    let palette: ProDesign.Palette

    @State private var isExpanded = false

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var category: AgentToolActivityCategory {
        AgentToolActivityClassifier.classify(summary: summary, entries: entries)
    }

    private var leadingIcon: String {
        category == .error ? "exclamationmark.triangle" : "terminal"
    }

    private var leadingIconColor: Color {
        category == .error ? p3.avionicsVermilion : p3.calmMutedText
    }

    private var attributedEntries: AttributedString {
        var result = AttributedString()
        for (index, entry) in entries.enumerated() {
            let tone = AgentToolActivityClassifier.entryTone(for: entry)
            var piece = AttributedString(entry)
            piece.foregroundColor = tone.color(isDark: palette.isDark)
            result.append(piece)
            if index < entries.count - 1 {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                AppHaptics.impact(.light)
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: leadingIcon)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(leadingIconColor)

                    Text(summary)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(p3.calmMutedText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(p3.calmMutedText.opacity(0.75))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(summary), \(entries.count) actions")
            .accessibilityHint(isExpanded ? "Collapse tool details" : "Expand tool details")

            if isExpanded {
                SelectableRichTextView(
                    attributedText: attributedEntries,
                    baseFont: SelectableRichTextView.scaledFont(textStyle: .caption2, design: .monospaced),
                    baseColor: UIColor(p3.mutedSlate),
                    linkColor: UIColor(p3.schematicBlue),
                    lineSpacing: 4,
                    expandsToFullWidth: true
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    p3.machinedGraphite,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(p3.subtleCardBorder, lineWidth: 1)
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Clickable inline artifact chip for modified files, markdown plans, and localhost dev servers.
struct AgentArtifactChip: View {
    let kind: ArtifactHintKind
    let title: String
    let subtitle: String
    let palette: ProDesign.Palette
    let onTap: (() -> Void)?

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var iconName: String {
        switch kind {
        case .file: "doc.text.fill"
        case .plan: "list.bullet.clipboard.fill"
        case .previewURL: "globe"
        }
    }

    private var tint: Color {
        switch kind {
        case .file: p3.schematicBlue
        case .plan: p3.p3Phosphor
        case .previewURL: p3.p31Mint
        }
    }

    var body: some View {
        Button {
            AppHaptics.impact(.light)
            if let onTap {
                onTap()
            } else {
                UIPasteboard.general.string = subtitle
            }
        } label: {
            HStack(spacing: 8) {
                AgentBadgeImageView(
                    assetName: AgentCustomIcons.artifactAssetName(for: kind),
                    fallbackSymbol: iconName,
                    tint: tint,
                    size: 24,
                    isDark: palette.isDark
                )

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(p3.warmIvory)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if subtitle != title {
                        Text(subtitle)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(p3.mutedSlate)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: onTap != nil ? "chevron.right" : "doc.on.doc")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(p3.mutedSlate.opacity(0.8))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                p3.machinedGraphite,
                in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                    .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Artifact \(title)")
    }
}

/// Discrete TUI navigation keys dispatched inline from `AgentDecisionCard` and remote controls.
enum AgentRemoteNavigationKey: String, Equatable, Sendable, CaseIterable {
    case up = "Up"
    case down = "Down"
    case left = "Left"
    case right = "Right"
    case escape = "Escape"
    case enter = "Enter"

    var tmuxKeyName: String { rawValue }
}

/// Inline floating dark Question & Approval Card rendered above the composer when blocked or prompted.
struct AgentDecisionCard: View {
    struct LayoutMetrics: Equatable, Sendable {
        static let regularViewportFraction: CGFloat = 0.45
        static let compactViewportFraction: CGFloat = 0.43

        let maxCardHeight: CGFloat
        let maxOptionsScrollHeight: CGFloat
        let cardVerticalPadding: CGFloat
        let outerVerticalPadding: CGFloat
        let sectionSpacing: CGFloat
        let optionVerticalPadding: CGFloat

        static func resolve(
            availableViewportHeight: CGFloat?,
            isCompactVertical: Bool
        ) -> LayoutMetrics {
            let fallbackViewport: CGFloat = isCompactVertical ? 346 : 760
            let viewportHeight = (availableViewportHeight ?? 0) >= 160
                ? (availableViewportHeight ?? fallbackViewport)
                : fallbackViewport
            let fraction = isCompactVertical ? compactViewportFraction : regularViewportFraction
            let maxCard = max(isCompactVertical ? 120 : 168, floor(viewportHeight * fraction))
            let chromeOverhead: CGFloat = isCompactVertical ? 88 : 122
            let maxOptions = max(isCompactVertical ? 48 : 80, maxCard - chromeOverhead)
            return LayoutMetrics(
                maxCardHeight: maxCard,
                maxOptionsScrollHeight: maxOptions,
                cardVerticalPadding: isCompactVertical ? 8 : 12,
                outerVerticalPadding: isCompactVertical ? 3 : 6,
                sectionSpacing: isCompactVertical ? 8 : 12,
                optionVerticalPadding: isCompactVertical ? 8 : 10
            )
        }
    }

    let question: AgentInteractiveQuestion?
    let fallbackPrompt: String?
    let isDisabled: Bool
    let palette: ProDesign.Palette
    let isTUIPickerFallback: Bool
    var availableViewportHeight: CGFloat? = nil
    let onSelectOption: (AgentChoiceOption) -> Void
    let onApprove: () -> Void
    let onDeny: () -> Void
    var onDismiss: (() -> Void)? = nil
    var onSubmitCustomReply: ((String) -> Void)? = nil
    var onSelectMultipleOptions: (([AgentChoiceOption], String) -> Void)? = nil
    var onSendNavigationKey: ((AgentRemoteNavigationKey) -> Void)? = nil

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .footnote) private var badgeSize: CGFloat = 22
    @ScaledMetric(relativeTo: .footnote) private var controlButtonSize: CGFloat = 26
    @ScaledMetric(relativeTo: .footnote) private var tuiNavButtonHeight: CGFloat = 30
    @ScaledMetric(relativeTo: .footnote) private var tuiNavButtonWidth: CGFloat = 32

    @State private var isCollapsed = false
    @State private var selectedOptionNumber: Int?
    @State private var selectedOptionNumbers: Set<Int> = []
    @State private var customAnswerText = ""

    init(
        question: AgentInteractiveQuestion?,
        fallbackPrompt: String?,
        isDisabled: Bool,
        palette: ProDesign.Palette,
        isTUIPickerFallback: Bool = false,
        availableViewportHeight: CGFloat? = nil,
        onSelectOption: @escaping (AgentChoiceOption) -> Void,
        onApprove: @escaping () -> Void,
        onDeny: @escaping () -> Void,
        onDismiss: (() -> Void)? = nil,
        onSubmitCustomReply: ((String) -> Void)? = nil,
        onSelectMultipleOptions: (([AgentChoiceOption], String) -> Void)? = nil,
        onSendNavigationKey: ((AgentRemoteNavigationKey) -> Void)? = nil
    ) {
        self.question = question
        self.fallbackPrompt = fallbackPrompt
        self.isDisabled = isDisabled
        self.palette = palette
        self.isTUIPickerFallback = isTUIPickerFallback
        self.availableViewportHeight = availableViewportHeight
        self.onSelectOption = onSelectOption
        self.onApprove = onApprove
        self.onDeny = onDeny
        self.onDismiss = onDismiss
        self.onSubmitCustomReply = onSubmitCustomReply
        self.onSelectMultipleOptions = onSelectMultipleOptions
        self.onSendNavigationKey = onSendNavigationKey

        let initialSelection = question?.options.first(where: { $0.isSelected })?.number
            ?? question?.options.first?.number
        _selectedOptionNumber = State(initialValue: initialSelection)

        if question?.allowsMultipleSelection == true {
            let prechecked = question?.options.filter(\.isSelected).map(\.number) ?? []
            _selectedOptionNumbers = State(initialValue: Set(prechecked))
        } else {
            _selectedOptionNumbers = State(initialValue: [])
        }
    }

    private var isInteractiveTUIMode: Bool {
        question?.isInteractiveTUIPicker == true
            || (question == nil && isTUIPickerFallback)
    }

    private var isHorizontalPickerMode: Bool {
        question?.isHorizontalPicker == true && !options.isEmpty
    }

    private var promptText: String? {
        if let qPrompt = question?.prompt, !qPrompt.isEmpty {
            return qPrompt
        }
        if let fallbackPrompt,
           !fallbackPrompt.isEmpty,
           !AgentTranscriptParser.isPaginationFooterLine(fallbackPrompt),
           !(isInteractiveTUIMode && AgentTranscriptParser.containsPaginationFooter(fallbackPrompt))
        {
            return fallbackPrompt
        }
        return nil
    }

    private var options: [AgentChoiceOption] {
        question?.options ?? []
    }

    private var isApprovalMode: Bool {
        if isInteractiveTUIMode {
            return false
        }
        return question?.isApprovalPrompt == true || options.isEmpty
    }

    private var headerTitle: String {
        if let promptText {
            return promptText
        }
        if isInteractiveTUIMode {
            return "Interactive Menu"
        }
        return isApprovalMode ? "Waiting for Approval" : "Agent Question"
    }

    private var headerSymbolName: String {
        if isInteractiveTUIMode {
            return isHorizontalPickerMode ? "slider.horizontal.3" : "list.bullet.rectangle.portrait"
        }
        return isApprovalMode ? "exclamationmark.shield" : "questionmark.circle"
    }

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var accentColor: Color {
        (isApprovalMode || isInteractiveTUIMode) ? p3.p3Phosphor : p3.schematicBlue
    }

    private var accentInk: Color {
        if isApprovalMode || isInteractiveTUIMode {
            return palette.proBrandAmberButtonInk
        }
        return palette.isDark
            ? Color(red: 0x09 / 255.0, green: 0x0C / 255.0, blue: 0x10 / 255.0)
            : .white
    }

    private var cardBackground: Color {
        palette.isDark ? p3.machinedGraphite : palette.cardFill
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    private var trimmedCustomAnswer: String {
        customAnswerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isCustomAnswerActive: Bool {
        !trimmedCustomAnswer.isEmpty
    }

    private var isMultiSelectMode: Bool {
        question?.allowsMultipleSelection == true
    }

    private var multiSelectTotalCount: Int {
        selectedOptionNumbers.count + (isCustomAnswerActive ? 1 : 0)
    }

    private var showCustomAnswerRow: Bool {
        if isInteractiveTUIMode {
            return false
        }
        return !options.isEmpty || !isApprovalMode
    }

    private var primaryButtonTitle: String {
        if isMultiSelectMode {
            return multiSelectTotalCount > 0 ? "Continue (\(multiSelectTotalCount))" : "Continue"
        }
        if isApprovalMode && options.isEmpty && !isCustomAnswerActive {
            return "Approve"
        }
        return "Continue"
    }

    private var isPrimaryActionDisabled: Bool {
        isDisabled || (isMultiSelectMode && multiSelectTotalCount == 0)
    }

    private var secondaryButtonTitle: String {
        isApprovalMode ? "Decline" : "Skip"
    }

    private var isCompactVertical: Bool {
        verticalSizeClass == .compact
    }

    private var layoutMetrics: LayoutMetrics {
        LayoutMetrics.resolve(
            availableViewportHeight: availableViewportHeight,
            isCompactVertical: isCompactVertical
        )
    }

    var body: some View {
        let metrics = layoutMetrics
        VStack(alignment: .leading, spacing: isCollapsed ? 0 : metrics.sectionSpacing) {
            headerRow

            if !isCollapsed {
                if isHorizontalPickerMode {
                    horizontalPickerOptionsSection
                } else if !options.isEmpty || showCustomAnswerRow {
                    optionsSection
                }

                if isInteractiveTUIMode {
                    tuiControlsBar
                } else {
                    footerRow
                }
            }
        }
        .padding(.horizontal, isCompactVertical ? 12 : 14)
        .padding(.vertical, metrics.cardVerticalPadding)
        .frame(maxHeight: isCollapsed ? nil : metrics.maxCardHeight, alignment: .top)
        .background(cardBackground, in: cardShape)
        .overlay(
            cardShape.strokeBorder(p3.graphiteEdge, lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(palette.isDark ? 0.34 : 0.08),
            radius: isCompactVertical ? 6 : 10,
            x: 0,
            y: isCompactVertical ? 2 : 4
        )
        .padding(.horizontal, 12)
        .padding(.vertical, metrics.outerVerticalPadding)
        .onChange(of: question) { _, newQuestion in
            selectedOptionNumber = newQuestion?.options.first(where: { $0.isSelected })?.number
                ?? newQuestion?.options.first?.number
            if newQuestion?.allowsMultipleSelection == true {
                selectedOptionNumbers = Set(newQuestion?.options.filter(\.isSelected).map(\.number) ?? [])
            } else {
                selectedOptionNumbers = []
            }
            customAnswerText = ""
            isCollapsed = false
        }
        .onChange(of: customAnswerText) { _, newValue in
            if !isMultiSelectMode, !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                selectedOptionNumber = nil
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: headerSymbolName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accentColor)
                Circle()
                    .fill(accentColor)
                    .frame(width: 5, height: 5)
                    .offset(x: 2, y: -1)
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(headerTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.isDark ? .white : p3.leadInIvory)
                    .lineLimit(isCollapsed ? 1 : (isCompactVertical ? 2 : 3))
                    .multilineTextAlignment(.leading)

                if isMultiSelectMode && !isCollapsed {
                    Text("Select multiple")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(p3.mutedSlate)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            palette.isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.06),
                            in: Capsule()
                        )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Button {
                    AppHaptics.impact(.light)
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(p3.mutedSlate)
                        .frame(width: controlButtonSize, height: controlButtonSize)
                        .background(
                            palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05),
                            in: Circle()
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCollapsed ? "Expand question options" : "Collapse question options")

                if let onDismiss {
                    Button {
                        AppHaptics.impact(.light)
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(p3.mutedSlate)
                            .frame(width: controlButtonSize, height: controlButtonSize)
                            .background(
                                palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05),
                                in: Circle()
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss options")
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var horizontalPickerOptionsSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options) { option in
                    let isSelected = selectedOptionNumber == option.number
                    Button {
                        AppHaptics.impact(.medium)
                        selectedOptionNumber = option.number
                        onSelectOption(option)
                    } label: {
                        HStack(spacing: 6) {
                            if isSelected {
                                Circle()
                                    .fill(accentColor)
                                    .frame(width: 6, height: 6)
                            }
                            Text(option.label)
                                .font(.footnote.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? (palette.isDark ? .white : p3.leadInIvory) : p3.warmIvory.opacity(0.85))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, isCompactVertical ? 6 : 8)
                        .background(
                            isSelected
                                ? accentColor.opacity(palette.isDark ? 0.20 : 0.14)
                                : (palette.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.04)),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isSelected ? accentColor.opacity(0.75) : p3.hairlineBorder,
                                    lineWidth: isSelected ? 1.1 : 0.75
                                )
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                    .opacity(isDisabled ? 0.5 : 1)
                    .accessibilityLabel("Select \(option.label)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.vertical, 1)
        }
    }

    private var optionsSection: some View {
        let maxHeight = layoutMetrics.maxOptionsScrollHeight
        return ViewThatFits(in: .vertical) {
            optionsListContent
            ScrollView(.vertical, showsIndicators: true) {
                optionsListContent
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: maxHeight)
    }

    private var optionsListContent: some View {
        let rowVerticalPad = layoutMetrics.optionVerticalPadding
        return VStack(spacing: 6) {
            ForEach(options) { option in
                let isSelected = isMultiSelectMode
                    ? selectedOptionNumbers.contains(option.number)
                    : (selectedOptionNumber == option.number)
                Button {
                    AppHaptics.impact(isInteractiveTUIMode ? .medium : .light)
                    if isMultiSelectMode {
                        if selectedOptionNumbers.contains(option.number) {
                            selectedOptionNumbers.remove(option.number)
                        } else {
                            selectedOptionNumbers.insert(option.number)
                        }
                    } else if isInteractiveTUIMode {
                        selectedOptionNumber = option.number
                        onSelectOption(option)
                    } else {
                        selectedOptionNumber = option.number
                        customAnswerText = ""
                    }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        if isMultiSelectMode {
                            multiSelectCheckboxBadge(number: option.number, isChecked: isSelected)
                        } else if isInteractiveTUIMode {
                            tuiCursorBadge(isHighlighted: isSelected)
                        } else {
                            optionBadge(number: option.number, isHighlighted: isSelected)
                        }

                        Text(option.label)
                            .font(.subheadline.weight(isSelected ? .medium : .regular))
                            .foregroundStyle(p3.warmIvory)
                            .lineLimit(nil)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, rowVerticalPad)
                    .background(
                        isSelected ? accentColor.opacity(0.12) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isSelected ? accentColor.opacity(0.45) : p3.hairlineBorder,
                                lineWidth: isSelected ? 1.0 : 0.6
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .opacity(isDisabled ? 0.5 : 1)
                .accessibilityLabel("Option \(option.number): \(option.label)")
            }

            if showCustomAnswerRow {
                HStack(alignment: .center, spacing: 10) {
                    optionBadge(number: options.count + 1, isHighlighted: isCustomAnswerActive)

                    TextField("Other (write your answer)", text: $customAnswerText)
                        .font(.subheadline)
                        .foregroundStyle(p3.warmIvory)
                        .submitLabel(.send)
                        .onSubmit {
                            handlePrimaryAction()
                        }
                        .disabled(isDisabled)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, rowVerticalPad)
                .background(
                    isCustomAnswerActive ? accentColor.opacity(0.12) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isCustomAnswerActive ? accentColor.opacity(0.45) : p3.hairlineBorder,
                            lineWidth: isCustomAnswerActive ? 1.0 : 0.6
                        )
                )
            }
        }
    }

    private func multiSelectCheckboxBadge(number: Int, isChecked: Bool) -> some View {
        ZStack {
            if isChecked {
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(
                        palette.isDark
                            ? Color(red: 0x09 / 255.0, green: 0x0C / 255.0, blue: 0x10 / 255.0)
                            : .white
                    )
            } else {
                Text("\(number)")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundStyle(p3.mutedSlate)
            }
        }
        .frame(minWidth: badgeSize, minHeight: badgeSize)
        .background(
            isChecked
                ? p3.schematicBlue
                : (palette.isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    isChecked ? Color.clear : p3.hairlineBorder,
                    lineWidth: 0.75
                )
        )
    }

    private func tuiCursorBadge(isHighlighted: Bool) -> some View {
        Image(systemName: isHighlighted ? "arrowtriangle.right.fill" : "circle")
            .font(.caption2.weight(.bold))
            .scaleEffect(isHighlighted ? 0.85 : 0.68)
            .foregroundStyle(isHighlighted ? accentInk : p3.mutedSlate)
            .frame(minWidth: badgeSize, minHeight: badgeSize)
            .background(
                isHighlighted
                    ? accentColor
                    : (palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05)),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
    }

    private func optionBadge(number: Int, isHighlighted: Bool) -> some View {
        Text("\(number)")
            .font(.system(.caption, design: .monospaced).weight(.semibold))
            .foregroundStyle(isHighlighted ? accentInk : p3.mutedSlate)
            .frame(minWidth: badgeSize, minHeight: badgeSize)
            .background(
                isHighlighted
                    ? accentColor
                    : (palette.isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
    }

    private var tuiControlsBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    tuiNavKeyButton(systemImage: "arrow.up", label: "Up arrow") {
                        onSendNavigationKey?(.up)
                    }
                    tuiNavKeyButton(systemImage: "arrow.down", label: "Down arrow") {
                        onSendNavigationKey?(.down)
                    }
                    tuiNavKeyButton(systemImage: "arrow.left", label: "Left arrow") {
                        onSendNavigationKey?(.left)
                    }
                    tuiNavKeyButton(systemImage: "arrow.right", label: "Right arrow") {
                        onSendNavigationKey?(.right)
                    }
                    tuiNavTextButton(title: "Esc", label: "Escape") {
                        if let onSendNavigationKey {
                            onSendNavigationKey(.escape)
                        } else {
                            onDeny()
                        }
                    }
                }
            }

            Button {
                AppHaptics.impact(.medium)
                if let onSendNavigationKey {
                    onSendNavigationKey(.enter)
                } else {
                    handlePrimaryAction()
                }
            } label: {
                HStack(spacing: 5) {
                    Text("Select")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                    Image(systemName: "return")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(accentInk)
                .padding(.horizontal, 13)
                .padding(.vertical, isCompactVertical ? 6 : 8)
                .background(accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.5 : 1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Select highlighted menu option")
        }
    }

    private func tuiNavKeyButton(
        systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            AppHaptics.impact(.light)
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(p3.warmIvory.opacity(0.9))
                .frame(minWidth: tuiNavButtonWidth, minHeight: tuiNavButtonHeight)
                .background(
                    palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .accessibilityLabel(label)
    }

    private func tuiNavTextButton(
        title: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            AppHaptics.impact(.light)
            action()
        } label: {
            Text(title)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(p3.mutedSlate)
                .padding(.horizontal, 9)
                .frame(minHeight: tuiNavButtonHeight)
                .background(
                    palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .accessibilityLabel(label)
    }

    private var footerRow: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)

            Button {
                AppHaptics.impact(.light)
                onDeny()
            } label: {
                Text(secondaryButtonTitle)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(isApprovalMode ? p3.avionicsVermilion : p3.mutedSlate)
                    .padding(.horizontal, 12)
                    .padding(.vertical, isCompactVertical ? 6 : 8)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.5 : 1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(secondaryButtonTitle)

            Button {
                handlePrimaryAction()
            } label: {
                HStack(spacing: 5) {
                    Text(primaryButtonTitle)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                    Image(systemName: "return")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(accentInk)
                .padding(.horizontal, 14)
                .padding(.vertical, isCompactVertical ? 6 : 8)
                .background(accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isPrimaryActionDisabled)
            .opacity(isPrimaryActionDisabled ? 0.5 : 1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(primaryButtonTitle)
        }
    }

    private func handlePrimaryAction() {
        guard !isDisabled else { return }
        if isMultiSelectMode {
            let selectedOptions = options.filter { selectedOptionNumbers.contains($0.number) }
            let custom = trimmedCustomAnswer
            guard !selectedOptions.isEmpty || !custom.isEmpty else { return }
            AppHaptics.impact(.medium)
            customAnswerText = ""
            if let onSelectMultipleOptions {
                onSelectMultipleOptions(selectedOptions, custom)
            } else {
                let reply = AgentTranscriptParser.formatMultiSelectReply(
                    options: selectedOptions,
                    customText: custom
                )
                if let onSubmitCustomReply {
                    onSubmitCustomReply(reply)
                } else {
                    onDismiss?()
                }
            }
            return
        }
        if !trimmedCustomAnswer.isEmpty {
            let reply = trimmedCustomAnswer
            AppHaptics.impact(.medium)
            customAnswerText = ""
            if let onSubmitCustomReply {
                onSubmitCustomReply(reply)
            } else {
                onDismiss?()
            }
            return
        }
        if let selectedOptionNumber,
           let selectedOption = options.first(where: { $0.number == selectedOptionNumber })
        {
            AppHaptics.impact(.medium)
            onSelectOption(selectedOption)
            return
        }
        AppHaptics.impact(.medium)
        onApprove()
    }
}

/// Dedicated slash-command output/overlay card rendered at the bottom of the chat stream
/// so slash commands (`/status`, `/model`, `/help`, `/cost`, `/compact`, etc.) never wipe prior conversation history.
struct AgentSlashCommandCard: View {
    let result: AgentSlashCommandResult
    let isDisabled: Bool
    let palette: ProDesign.Palette
    let onDismiss: () -> Void

    @State private var copied = false

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous)
    }

    private var headerFill: Color {
        palette.isDark
            ? Color.white.opacity(0.03)
            : Color.black.opacity(0.035)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(result.command)
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .lineLimit(1)
                }
                .foregroundStyle(p3.p3Phosphor)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    p3.p3Phosphor.opacity(palette.isDark ? 0.16 : 0.12),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(p3.p3Phosphor.opacity(0.55), lineWidth: 0.75)
                )
                .shadow(
                    color: p3.p3Phosphor.opacity(palette.isDark ? 0.28 : 0.12),
                    radius: 5,
                    x: 0,
                    y: 0
                )

                Text(result.isInteractiveOverlay ? "OVERLAY" : "OUTPUT")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(p3.mutedSlate)

                Spacer(minLength: 6)

                Button {
                    UIPasteboard.general.string = result.output
                    AppHaptics.impact(.light)
                    withAnimation(.easeInOut(duration: 0.15)) {
                        copied = true
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        withAnimation(.easeInOut(duration: 0.15)) {
                            copied = false
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption2.weight(.semibold))
                        Text(copied ? "Copied" : "Copy")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(copied ? p3.p31Mint : p3.mutedSlate)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        palette.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.05),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy \(result.command) output")

                Button {
                    AppHaptics.impact(.light)
                    onDismiss()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                        Text("Dismiss (Esc)")
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(palette.proBrandAmberButtonInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(p3.p3Phosphor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .opacity(isDisabled ? 0.5 : 1)
                .accessibilityLabel("Dismiss \(result.command) and send Escape")
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(headerFill)

            Rectangle()
                .fill(p3.p3Phosphor.opacity(0.28))
                .frame(height: 0.75)

            ScrollView(.vertical, showsIndicators: true) {
                SelectableRichTextView(
                    plainText: result.output,
                    baseFont: SelectableRichTextView.scaledFont(textStyle: .caption1, design: .monospaced),
                    baseColor: UIColor(p3.warmIvory),
                    linkColor: UIColor(p3.schematicBlue),
                    lineSpacing: 3.5,
                    expandsToFullWidth: true
                )
                .padding(12)
            }
            .frame(maxHeight: 260)
        }
        .background(p3.recessedWell, in: cardShape)
        .clipShape(cardShape)
        .overlay(
            cardShape
                .strokeBorder(p3.p3Phosphor.opacity(palette.isDark ? 0.42 : 0.35), lineWidth: 1)
        )
        .shadow(
            color: p3.p3Phosphor.opacity(palette.isDark ? 0.14 : 0.08),
            radius: 8,
            x: 0,
            y: 2
        )
    }
}

/// Live slash-command, remote skill & prompt macro autocomplete picker displayed above the composer when typing `/` or tapping the `/` button.
struct AgentSlashCommandPickerStrip: View {
    let commands: [AgentSlashCommand]
    let skills: [RemoteAgentSkill]
    let macros: [AgentPromptMacro]
    let palette: ProDesign.Palette
    let onSelect: (AgentSlashCommand) -> Void
    let onSelectSkill: ((RemoteAgentSkill) -> Void)?
    let onSelectMacro: ((AgentPromptMacro) -> Void)?
    let onManageMacros: (() -> Void)?

    init(
        commands: [AgentSlashCommand],
        skills: [RemoteAgentSkill] = [],
        macros: [AgentPromptMacro] = [],
        palette: ProDesign.Palette,
        onSelect: @escaping (AgentSlashCommand) -> Void,
        onSelectSkill: ((RemoteAgentSkill) -> Void)? = nil,
        onSelectMacro: ((AgentPromptMacro) -> Void)? = nil,
        onManageMacros: (() -> Void)? = nil
    ) {
        self.commands = commands
        self.skills = skills
        self.macros = macros
        self.palette = palette
        self.onSelect = onSelect
        self.onSelectSkill = onSelectSkill
        self.onSelectMacro = onSelectMacro
        self.onManageMacros = onManageMacros
    }

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var sectionCount: Int {
        (commands.isEmpty ? 0 : 1) + (skills.isEmpty ? 0 : 1) + (macros.isEmpty ? 0 : 1)
    }

    private var hasMultipleSections: Bool {
        sectionCount > 1
    }

    private var estimatedHeight: CGFloat {
        let totalRows = commands.count + skills.count + macros.count
        let sectionOverhead: CGFloat = hasMultipleSections ? CGFloat(sectionCount) * 24 : 16
        return min(CGFloat(totalRows) * 46 + sectionOverhead, 270)
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(p3.p3Phosphor.opacity(0.32))
                .frame(height: 0.75)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    if !commands.isEmpty {
                        if hasMultipleSections {
                            sectionHeader(title: "COMMANDS", tint: p3.p3Phosphor)
                        }

                        ForEach(commands) { cmd in
                            Button {
                                AppHaptics.impact(.light)
                                onSelect(cmd)
                            } label: {
                                HStack(spacing: 10) {
                                    Text(cmd.command)
                                        .font(.system(.caption, design: .monospaced).weight(.bold))
                                        .foregroundStyle(cmd.clearsConversation ? p3.avionicsVermilion : p3.p3Phosphor)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            (cmd.clearsConversation ? p3.avionicsVermilion : p3.p3Phosphor)
                                                .opacity(palette.isDark ? 0.14 : 0.10),
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule()
                                                .strokeBorder(
                                                    (cmd.clearsConversation ? p3.avionicsVermilion : p3.p3Phosphor)
                                                        .opacity(0.38),
                                                    lineWidth: 0.75
                                                )
                                        )
                                        .fixedSize(horizontal: true, vertical: false)

                                    Text(cmd.description)
                                        .font(.caption)
                                        .foregroundStyle(p3.warmIvory.opacity(palette.isDark ? 0.85 : 0.88))
                                        .lineLimit(1)
                                        .truncationMode(.tail)

                                    Spacer(minLength: 4)

                                    Image(systemName: "arrow.up.left")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(p3.mutedSlate)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    p3.recessedWell.opacity(palette.isDark ? 0.85 : 0.75),
                                    in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                        .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(cmd.command), \(cmd.description)")
                        }
                    }

                    if !skills.isEmpty {
                        sectionHeader(title: "SKILLS", tint: p3.p31Mint)
                            .padding(.top, !commands.isEmpty ? 6 : 0)

                        ForEach(skills) { skill in
                            Button {
                                AppHaptics.impact(.light)
                                onSelectSkill?(skill)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(skill.slashTrigger)
                                        .font(.system(.caption, design: .monospaced).weight(.bold))
                                        .foregroundStyle(p3.p31Mint)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            p3.p31Mint.opacity(palette.isDark ? 0.14 : 0.10),
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule()
                                                .strokeBorder(p3.p31Mint.opacity(0.38), lineWidth: 0.75)
                                        )
                                        .fixedSize(horizontal: true, vertical: false)

                                    Text(skill.scope.displayName)
                                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(p3.mutedSlate)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(
                                            p3.mutedSlate.opacity(palette.isDark ? 0.16 : 0.11),
                                            in: Capsule()
                                        )
                                        .fixedSize(horizontal: true, vertical: false)

                                    if !skill.description.isEmpty {
                                        Text(skill.description)
                                            .font(.caption)
                                            .foregroundStyle(p3.warmIvory.opacity(palette.isDark ? 0.85 : 0.88))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }

                                    Spacer(minLength: 4)

                                    Image(systemName: "arrow.up.left")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(p3.mutedSlate)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    p3.recessedWell.opacity(palette.isDark ? 0.85 : 0.75),
                                    in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                        .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(skill.slashTrigger), \(skill.scope.displayName) skill, \(skill.description)")
                        }
                    }

                    if !macros.isEmpty {
                        HStack(spacing: 6) {
                            sectionHeader(title: "MACROS", tint: p3.schematicBlue)
                            Spacer(minLength: 4)
                            if let onManageMacros {
                                Button {
                                    AppHaptics.impact(.light)
                                    onManageMacros()
                                } label: {
                                    Label("New Macro", systemImage: "plus")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(p3.schematicBlue)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(
                                            p3.schematicBlue.opacity(palette.isDark ? 0.14 : 0.10),
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Create or manage prompt macros")
                            }
                        }
                        .padding(.top, (!commands.isEmpty || !skills.isEmpty) ? 6 : 0)

                        ForEach(macros) { macro in
                            Button {
                                AppHaptics.impact(.light)
                                onSelectMacro?(macro)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(p3.schematicBlue)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .background(
                                            p3.schematicBlue.opacity(palette.isDark ? 0.16 : 0.10),
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule()
                                                .strokeBorder(p3.schematicBlue.opacity(0.38), lineWidth: 0.75)
                                        )
                                        .fixedSize(horizontal: true, vertical: false)

                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(macro.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(p3.warmIvory)
                                            .lineLimit(1)

                                        Text(macro.prompt)
                                            .font(.caption2)
                                            .foregroundStyle(p3.mutedSlate)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }

                                    Spacer(minLength: 4)

                                    Image(systemName: "arrow.up.left")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(p3.mutedSlate)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    p3.recessedWell.opacity(palette.isDark ? 0.85 : 0.75),
                                    in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                        .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(macro.title), prompt macro")
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(maxHeight: estimatedHeight)
            .background(p3.machinedGraphite)
        }
    }

    private func sectionHeader(title: String, tint: Color) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(0.8)
            .foregroundStyle(tint.opacity(0.85))
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
    }
}

/// Live `@file` mention autocomplete picker displayed above the composer when typing `@` tokens.
struct AgentFileMentionPickerStrip: View {
    let query: String
    let files: [String]
    let palette: ProDesign.Palette
    let onSelect: (String) -> Void

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var estimatedHeight: CGFloat {
        if files.isEmpty {
            return 56
        }
        return min(CGFloat(files.count) * 44 + 34, 240)
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(p3.schematicBlue.opacity(0.36))
                .frame(height: 0.75)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("@FILE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .tracking(0.8)
                            .foregroundStyle(p3.schematicBlue.opacity(0.90))

                        if !query.isEmpty {
                            Text("matching \"\(query)\"")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(p3.mutedSlate)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: 4)

                        Text("\(files.count)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(p3.mutedSlate)
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)

                    if files.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.caption)
                                .foregroundStyle(p3.mutedSlate)
                            Text("No files matching \"@\(query)\"")
                                .font(.caption)
                                .foregroundStyle(p3.mutedSlate)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    } else {
                        ForEach(files, id: \.self) { filePath in
                            let split = splitPath(filePath)
                            Button {
                                AppHaptics.impact(.light)
                                onSelect(filePath)
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: fileIconName(for: split.basename))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(p3.schematicBlue)
                                        .frame(width: 16)

                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(split.basename)
                                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                                            .foregroundStyle(p3.warmIvory)
                                            .lineLimit(1)
                                            .truncationMode(.middle)

                                        if !split.directory.isEmpty {
                                            Text(split.directory)
                                                .font(.system(.caption2, design: .monospaced))
                                                .foregroundStyle(p3.mutedSlate)
                                                .lineLimit(1)
                                                .truncationMode(.head)
                                        }
                                    }

                                    Spacer(minLength: 4)

                                    Image(systemName: "arrow.up.left")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(p3.schematicBlue.opacity(0.75))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6.5)
                                .background(
                                    p3.recessedWell.opacity(palette.isDark ? 0.85 : 0.75),
                                    in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                        .strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Mention file \(filePath)")
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(maxHeight: estimatedHeight)
            .background(p3.machinedGraphite)
        }
    }

    private func splitPath(_ path: String) -> (basename: String, directory: String) {
        if let slashIndex = path.lastIndex(of: "/") {
            return (
                basename: String(path[path.index(after: slashIndex)...]),
                directory: String(path[..<slashIndex])
            )
        }
        return (basename: path, directory: "")
    }

    private func fileIconName(for basename: String) -> String {
        let lower = basename.lowercased()
        if lower.hasSuffix(".swift") || lower.hasSuffix(".ts") || lower.hasSuffix(".tsx")
            || lower.hasSuffix(".js") || lower.hasSuffix(".jsx") || lower.hasSuffix(".py")
            || lower.hasSuffix(".go") || lower.hasSuffix(".rs") || lower.hasSuffix(".rb") {
            return "chevron.left.forwardslash.chevron.right"
        }
        if lower.hasSuffix(".md") || lower.hasSuffix(".txt") {
            return "doc.plaintext"
        }
        if lower.hasSuffix(".json") || lower.hasSuffix(".yml") || lower.hasSuffix(".yaml")
            || lower.hasSuffix(".toml") || lower.hasSuffix(".plist") {
            return "curlybraces"
        }
        if lower.hasSuffix(".css") || lower.hasSuffix(".scss") || lower.hasSuffix(".html") {
            return "paintbrush"
        }
        return "doc.text"
    }
}

// MARK: - Resilience Banners, Failed Bubble Recovery & Exited Session Cards

/// Action footer rendered directly underneath an `OptimisticUserMessage` whose delivery failed,
/// guaranteeing zero prompt vaporization with 1-tap Retry, Restore to Composer, and Copy.
struct AgentFailedOptimisticBubbleFooter: View {
    let errorMessage: String
    let isDisabled: Bool
    let palette: ProDesign.Palette
    let onRetry: () -> Void
    let onRestoreToComposer: () -> Void
    let onCopy: () -> Void

    @State private var copied = false

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(p3.avionicsVermilion)
                Text(errorMessage.isEmpty ? "Not delivered" : errorMessage)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(p3.avionicsVermilion)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }

            HStack(spacing: 6) {
                Button {
                    AppHaptics.impact(.medium)
                    onRetry()
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.proBrandAmberButtonInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(p3.p3Phosphor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .opacity(isDisabled ? 0.5 : 1)
                .accessibilityLabel("Retry sending message")

                Button {
                    AppHaptics.impact(.light)
                    onRestoreToComposer()
                } label: {
                    Label("Restore to Composer", systemImage: "arrow.uturn.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(p3.warmIvory)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(p3.machinedGraphite, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Restore message to composer")

                Button {
                    AppHaptics.impact(.light)
                    onCopy()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.4))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(copied ? p3.p31Mint : p3.mutedSlate)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(p3.machinedGraphite, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy failed message")
            }
        }
        .padding(.trailing, 4)
    }
}

/// Compact top status bar pinned outside `ScrollView` when transcript polling encounters a connection/auth error.
struct AgentPinnedPollErrorBar: View {
    let message: String
    let needsInteractiveAuth: Bool
    let isReconnecting: Bool
    let palette: ProDesign.Palette
    let onReconnect: () -> Void

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: needsInteractiveAuth ? "lock.shield.fill" : "wifi.exclamationmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(p3.p3Phosphor)

                Text(message)
                    .font(.caption)
                    .foregroundStyle(p3.warmIvory.opacity(0.92))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    AppHaptics.impact(.medium)
                    onReconnect()
                } label: {
                    HStack(spacing: 5) {
                        if isReconnecting {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(palette.proBrandAmberButtonInk)
                        }
                        Text("Reconnect")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(palette.proBrandAmberButtonInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(p3.p3Phosphor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isReconnecting)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Reconnect to host")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(p3.machinedGraphite)

            Rectangle()
                .fill(p3.p3Phosphor.opacity(0.32))
                .frame(height: 0.75)
        }
    }
}

/// Dismissible transient action error banner pinned directly above the composer (never cleared by background polling).
struct AgentPinnedActionErrorBanner: View {
    let message: String
    let palette: ProDesign.Palette
    let onDismiss: () -> Void

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(p3.avionicsVermilion.opacity(0.38))
                .frame(height: 0.75)

            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(p3.avionicsVermilion)

                Text(message)
                    .font(.caption)
                    .foregroundStyle(p3.warmIvory)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    AppHaptics.impact(.light)
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(p3.mutedSlate)
                        .frame(width: 24, height: 24)
                        .background(palette.cardFill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss action error")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(p3.avionicsVermilion.opacity(palette.isDark ? 0.14 : 0.10))
        }
    }
}

/// Banner shown above the composer when a managed AI CLI has exited back to an interactive login shell.
struct AgentExitedToShellBanner: View {
    let agentName: String
    let isDisabled: Bool
    let palette: ProDesign.Palette
    let onRelaunch: () -> Void

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(p3.p3Phosphor.opacity(0.32))
                .frame(height: 0.75)

            HStack(spacing: 8) {
                Image(systemName: "terminal.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(p3.p3Phosphor)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Agent exited to shell")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(p3.warmIvory)
                        .lineLimit(1)
                    Text("Pane is running a login shell.")
                        .font(.caption2)
                        .foregroundStyle(p3.mutedSlate)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Button {
                    AppHaptics.impact(.medium)
                    onRelaunch()
                } label: {
                    Label("Relaunch \(agentName)", systemImage: "arrow.clockwise")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(palette.proBrandAmberButtonInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(p3.p3Phosphor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .opacity(isDisabled ? 0.5 : 1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Relaunch \(agentName)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(p3.machinedGraphite)
        }
    }
}

/// Clean recovery card shown when the underlying `tmux` session has ended or been killed externally.
struct AgentSessionEndedCard: View {
    let sessionName: String
    let hostLabel: String
    let agentName: String
    let isRelaunching: Bool
    let canRelaunch: Bool
    let palette: ProDesign.Palette
    let onRelaunchAgent: () -> Void
    let onBackToAgents: () -> Void

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.slash.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(p3.p3Phosphor)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Session Ended")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(p3.warmIvory)
                    Text("“\(sessionName)” is no longer running on \(hostLabel).")
                        .font(.caption)
                        .foregroundStyle(p3.mutedSlate)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button {
                    AppHaptics.impact(.light)
                    onBackToAgents()
                } label: {
                    Text("Back to Agents")
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(p3.warmIvory)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(p3.recessedWell, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(p3.hairlineBorder, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to Agents")

                Spacer(minLength: 4)

                Button {
                    AppHaptics.impact(.medium)
                    onRelaunchAgent()
                } label: {
                    HStack(spacing: 5) {
                        if isRelaunching {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(palette.proBrandAmberButtonInk)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.bold))
                        }
                        Text("Relaunch Agent")
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(palette.proBrandAmberButtonInk)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(p3.p3Phosphor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canRelaunch || isRelaunching)
                .opacity((!canRelaunch || isRelaunching) ? 0.5 : 1)
                .accessibilityLabel("Relaunch \(agentName)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(p3.machinedGraphite, in: shape)
        .overlay(shape.strokeBorder(p3.graphiteEdge, lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
