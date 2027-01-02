import ObjectiveC
import SwiftUI
import TermUI
import UIKit

private nonisolated(unsafe) var unscaledFontBaseSizeAssociationKey: UInt8 = 0
private nonisolated(unsafe) var unscaledFontTextStyleAssociationKey: UInt8 = 0

/// Non-scrolling, read-only `UITextView` subclass that provides native iOS granular word/phrase
/// text selection handles without stealing scroll gestures from outer `ScrollView` / `LazyVStack` containers.
final class NonScrollingSelectableTextView: UITextView {
    static let unboundedLayoutExtent: CGFloat = 100_000

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configureDefaults()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        adjustsFontForContentSizeCategory = true
        dataDetectorTypes = []
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        bounces = false
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        scrollsToTop = false
        clipsToBounds = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let targetWidth: CGFloat
        if textContainer.lineBreakMode == .byClipping {
            targetWidth = Self.unboundedLayoutExtent
        } else {
            targetWidth = bounds.width > 0 ? bounds.width : Self.unboundedLayoutExtent
        }
        let targetSize = CGSize(width: targetWidth, height: Self.unboundedLayoutExtent)
        if abs(textContainer.size.width - targetSize.width) > 0.5
            || abs(textContainer.size.height - targetSize.height) > 0.5 {
            textContainer.size = targetSize
            invalidateIntrinsicContentSize()
        }
    }

    /// Computes the exact fitted size for SwiftUI `sizeThatFits(_:uiView:context:)`.
    func fittedSize(
        forProposedWidth proposedWidth: CGFloat?,
        expandsToFullWidth: Bool,
        wrapsLines: Bool = true
    ) -> CGSize {
        if !wrapsLines {
            textContainer.lineBreakMode = .byClipping
            let fitted = sizeThatFits(
                CGSize(
                    width: Self.unboundedLayoutExtent,
                    height: Self.unboundedLayoutExtent
                )
            )
            let intrinsicWidth = max(1, ceil(fitted.width) + 1)
            let intrinsicHeight = max(1, ceil(fitted.height))
            if let proposedWidth, proposedWidth.isFinite, proposedWidth > 0, expandsToFullWidth {
                return CGSize(width: max(proposedWidth, intrinsicWidth), height: intrinsicHeight)
            }
            return CGSize(width: intrinsicWidth, height: intrinsicHeight)
        }

        textContainer.lineBreakMode = .byWordWrapping

        guard let proposedWidth else {
            let fitted = sizeThatFits(
                CGSize(
                    width: Self.unboundedLayoutExtent,
                    height: Self.unboundedLayoutExtent
                )
            )
            return CGSize(
                width: max(1, ceil(fitted.width) + 1),
                height: max(1, ceil(fitted.height))
            )
        }

        if !proposedWidth.isFinite {
            let fitted = sizeThatFits(
                CGSize(
                    width: Self.unboundedLayoutExtent,
                    height: Self.unboundedLayoutExtent
                )
            )
            return CGSize(
                width: max(1, ceil(fitted.width) + 1),
                height: max(1, ceil(fitted.height))
            )
        }

        if proposedWidth <= 0 {
            let fallbackHeight = max(1, ceil(font?.lineHeight ?? 18))
            return CGSize(width: 0, height: fallbackHeight)
        }

        let fitted = sizeThatFits(
            CGSize(
                width: proposedWidth,
                height: Self.unboundedLayoutExtent
            )
        )
        let targetHeight = max(1, ceil(fitted.height))
        if expandsToFullWidth {
            return CGSize(width: proposedWidth, height: targetHeight)
        }
        let compactWidth = min(proposedWidth, max(1, ceil(fitted.width) + 1))
        return CGSize(width: compactWidth, height: targetHeight)
    }
}

/// High-performance `UIViewRepresentable` wrapping `NonScrollingSelectableTextView` for granular
/// native iOS text selection across chat bubbles, rich markdown prose, code blocks, and tool logs.
struct SelectableRichTextView: UIViewRepresentable {
    fileprivate enum SourceContent: Equatable {
        case attributed(AttributedString)
        case plain(String)
    }

    struct ResolvedRGBA: Equatable {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        let a: CGFloat

        init(_ color: UIColor, traitCollection: UITraitCollection) {
            let resolved = color.resolvedColor(with: traitCollection)
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            var alpha: CGFloat = 0
            if resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
                self.r = red
                self.g = green
                self.b = blue
                self.a = alpha
            } else {
                var white: CGFloat = 0
                resolved.getWhite(&white, alpha: &alpha)
                self.r = white
                self.g = white
                self.b = white
                self.a = alpha
            }
        }
    }

    struct ContentFingerprint: Equatable {
        fileprivate let content: SourceContent
        let baseFontName: String
        let baseFontSize: CGFloat
        let preferredContentSizeCategory: UIContentSizeCategory
        let baseColor: ResolvedRGBA
        let linkColor: ResolvedRGBA
        let lineSpacing: CGFloat
        let isItalic: Bool
        let isStrikethrough: Bool
        let strikethroughColor: ResolvedRGBA?
        let wrapsLines: Bool
    }

    private let source: SourceContent
    let baseFont: UIFont
    let baseColor: UIColor
    let linkColor: UIColor
    let lineSpacing: CGFloat
    let isItalic: Bool
    let isStrikethrough: Bool
    let strikethroughColor: UIColor?
    let expandsToFullWidth: Bool
    let wrapsLines: Bool
    let onOpenFilePath: ((String) -> Void)?

    @Environment(\.openURL) private var openURL

    init(
        attributedText: AttributedString,
        baseFont: UIFont,
        baseColor: UIColor,
        linkColor: UIColor = UIColor(P3PhosphorPalette.dark.schematicBlue),
        lineSpacing: CGFloat = 0,
        isItalic: Bool = false,
        isStrikethrough: Bool = false,
        strikethroughColor: UIColor? = nil,
        expandsToFullWidth: Bool = true,
        wrapsLines: Bool = true,
        onOpenFilePath: ((String) -> Void)? = nil
    ) {
        self.source = .attributed(attributedText)
        self.baseFont = baseFont
        self.baseColor = baseColor
        self.linkColor = linkColor
        self.lineSpacing = lineSpacing
        self.isItalic = isItalic
        self.isStrikethrough = isStrikethrough
        self.strikethroughColor = strikethroughColor
        self.expandsToFullWidth = expandsToFullWidth
        self.wrapsLines = wrapsLines
        self.onOpenFilePath = onOpenFilePath
    }

    init(
        plainText: String,
        baseFont: UIFont,
        baseColor: UIColor,
        linkColor: UIColor = UIColor(P3PhosphorPalette.dark.schematicBlue),
        lineSpacing: CGFloat = 0,
        isItalic: Bool = false,
        isStrikethrough: Bool = false,
        strikethroughColor: UIColor? = nil,
        expandsToFullWidth: Bool = true,
        wrapsLines: Bool = true,
        onOpenFilePath: ((String) -> Void)? = nil
    ) {
        self.source = .plain(plainText)
        self.baseFont = baseFont
        self.baseColor = baseColor
        self.linkColor = linkColor
        self.lineSpacing = lineSpacing
        self.isItalic = isItalic
        self.isStrikethrough = isStrikethrough
        self.strikethroughColor = strikethroughColor
        self.expandsToFullWidth = expandsToFullWidth
        self.wrapsLines = wrapsLines
        self.onOpenFilePath = onOpenFilePath
    }

    // MARK: - Dynamic Type Font Helpers

    private static let knownStandardTextStyles: Set<UIFont.TextStyle> = [
        .largeTitle,
        .title1,
        .title2,
        .title3,
        .headline,
        .subheadline,
        .body,
        .callout,
        .footnote,
        .caption1,
        .caption2,
    ]

    /// Returns a Dynamic-Type-scaled `UIFont` matching SwiftUI's text styles, weights, and designs without double-scaling.
    static func scaledFont(
        textStyle: UIFont.TextStyle,
        weight: UIFont.Weight? = nil,
        design: UIFontDescriptor.SystemDesign = .default,
        italic: Bool = false,
        compatibleWith traitCollection: UITraitCollection? = nil
    ) -> UIFont {
        let largeTraits = UITraitCollection(preferredContentSizeCategory: .large)
        let baseSize = UIFontDescriptor
            .preferredFontDescriptor(withTextStyle: textStyle, compatibleWith: largeTraits)
            .pointSize

        let resolvedWeight: UIFont.Weight = weight ?? (textStyle == .headline ? .semibold : .regular)

        var font: UIFont
        if design == .monospaced {
            font = UIFont.monospacedSystemFont(ofSize: baseSize, weight: resolvedWeight)
        } else {
            let systemFont = UIFont.systemFont(ofSize: baseSize, weight: resolvedWeight)
            if design != .default,
               let designedDescriptor = systemFont.fontDescriptor.withDesign(design) {
                font = UIFont(descriptor: designedDescriptor, size: baseSize)
            } else {
                font = systemFont
            }
        }

        if italic {
            let combined = font.fontDescriptor.symbolicTraits.union(.traitItalic)
            if let italicDescriptor = font.fontDescriptor.withSymbolicTraits(combined) {
                font = UIFont(descriptor: italicDescriptor, size: baseSize)
            }
        }

        let scaled: UIFont
        if let traitCollection {
            scaled = UIFontMetrics(forTextStyle: textStyle).scaledFont(for: font, compatibleWith: traitCollection)
        } else {
            scaled = UIFontMetrics(forTextStyle: textStyle).scaledFont(for: font)
        }
        recordUnscaledMetadata(on: scaled, baseSize: baseSize, textStyle: textStyle)
        return scaled
    }

    /// Re-scales an existing `UIFont` for `traitCollection` without losing traits or double-scaling.
    static func rescaledFont(
        _ font: UIFont,
        compatibleWith traitCollection: UITraitCollection?
    ) -> UIFont {
        guard let traitCollection,
              traitCollection.preferredContentSizeCategory != .unspecified else {
            return font
        }
        let baseSize = unscaledBasePointSize(of: font)
        let associatedStyle = associatedTextStyle(of: font)
        let traits = font.fontDescriptor.symbolicTraits
        let existingTraitsDict = font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
        let weightRaw = (existingTraitsDict?[.weight] as? CGFloat) ?? UIFont.Weight.regular.rawValue
        var unscaled: UIFont = traits.contains(.traitMonoSpace)
            ? UIFont.monospacedSystemFont(ofSize: baseSize, weight: UIFont.Weight(rawValue: weightRaw))
            : UIFont.systemFont(ofSize: baseSize, weight: UIFont.Weight(rawValue: weightRaw))
        if !traits.isEmpty, let desc = unscaled.fontDescriptor.withSymbolicTraits(traits) {
            unscaled = UIFont(descriptor: desc, size: baseSize)
        }
        let scaled: UIFont
        if let style = associatedStyle ?? (font.fontDescriptor.object(forKey: .textStyle) as? UIFont.TextStyle),
           knownStandardTextStyles.contains(style) {
            scaled = UIFontMetrics(forTextStyle: style).scaledFont(for: unscaled, compatibleWith: traitCollection)
            recordUnscaledMetadata(on: scaled, baseSize: baseSize, textStyle: style)
        } else {
            scaled = UIFontMetrics.default.scaledFont(for: unscaled, compatibleWith: traitCollection)
            recordUnscaledMetadata(on: scaled, baseSize: baseSize, textStyle: nil)
        }
        return scaled
    }

    /// Applies symbolic traits (e.g. `.traitBold`, `.traitItalic`) while wrapping the resulting `UIFont`
    /// with `UIFontMetrics.default.scaledFont(for:)` so bold and italic Markdown spans scale dynamically with Dynamic Type.
    static func applyingSymbolicTraits(
        _ traits: UIFontDescriptor.SymbolicTraits,
        to font: UIFont,
        compatibleWith traitCollection: UITraitCollection? = nil
    ) -> UIFont {
        guard !traits.isEmpty else { return font }
        let combined = font.fontDescriptor.symbolicTraits.union(traits)
        let baseSize = unscaledBasePointSize(of: font)

        let existingTraitsDict = font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
        let existingWeightRaw = (existingTraitsDict?[.weight] as? CGFloat) ?? UIFont.Weight.regular.rawValue
        let resolvedWeight: UIFont.Weight = combined.contains(.traitBold)
            ? UIFont.Weight(rawValue: max(existingWeightRaw, UIFont.Weight.bold.rawValue))
            : UIFont.Weight(rawValue: existingWeightRaw)

        var unscaledFont: UIFont = combined.contains(.traitMonoSpace)
            ? UIFont.monospacedSystemFont(ofSize: baseSize, weight: resolvedWeight)
            : UIFont.systemFont(ofSize: baseSize, weight: resolvedWeight)

        if let descriptor = unscaledFont.fontDescriptor.withSymbolicTraits(combined) {
            unscaledFont = UIFont(descriptor: descriptor, size: baseSize)
        } else if let fallbackDescriptor = font.fontDescriptor.withSymbolicTraits(combined) {
            var cleanAttributes = fallbackDescriptor.fontAttributes
            cleanAttributes.removeValue(forKey: .textStyle)
            let stripped = UIFontDescriptor(fontAttributes: cleanAttributes)
            unscaledFont = UIFont(descriptor: stripped, size: baseSize)
        }

        let scaled: UIFont
        if let traitCollection {
            scaled = UIFontMetrics.default.scaledFont(for: unscaledFont, compatibleWith: traitCollection)
        } else {
            scaled = UIFontMetrics.default.scaledFont(for: unscaledFont)
        }
        recordUnscaledMetadata(on: scaled, baseSize: baseSize, textStyle: associatedTextStyle(of: font))
        return scaled
    }

    private static func recordUnscaledMetadata(
        on font: UIFont,
        baseSize: CGFloat,
        textStyle: UIFont.TextStyle?
    ) {
        objc_setAssociatedObject(
            font,
            &unscaledFontBaseSizeAssociationKey,
            NSNumber(value: Double(baseSize)),
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        if let textStyle {
            objc_setAssociatedObject(
                font,
                &unscaledFontTextStyleAssociationKey,
                textStyle.rawValue as NSString,
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }

    private static func associatedTextStyle(of font: UIFont) -> UIFont.TextStyle? {
        guard let raw = objc_getAssociatedObject(font, &unscaledFontTextStyleAssociationKey) as? String else {
            return nil
        }
        return UIFont.TextStyle(rawValue: raw)
    }

    private static func unscaledBasePointSize(of font: UIFont) -> CGFloat {
        if let number = objc_getAssociatedObject(font, &unscaledFontBaseSizeAssociationKey) as? NSNumber {
            return CGFloat(number.doubleValue)
        }

        let largeTraits = UITraitCollection(preferredContentSizeCategory: .large)

        if let style = font.fontDescriptor.object(forKey: .textStyle) as? UIFont.TextStyle,
           knownStandardTextStyles.contains(style) {
            return UIFontDescriptor
                .preferredFontDescriptor(withTextStyle: style, compatibleWith: largeTraits)
                .pointSize
        }

        let hasDynamicScaleMetadata = font.fontDescriptor.object(forKey: .textStyle) != nil
            || font.fontDescriptor.fontAttributes.keys.contains(where: {
                let lower = $0.rawValue.lowercased()
                return lower.contains("textstyle") || lower.contains("uiusage")
            })
        guard hasDynamicScaleMetadata else {
            return font.pointSize
        }

        let metrics = UIFontMetrics.default
        let reference: CGFloat = 100
        let largeValue = metrics.scaledValue(for: reference, compatibleWith: largeTraits)
        let currentValue = metrics.scaledValue(for: reference)
        guard largeValue > 0, currentValue > 0 else {
            return font.pointSize
        }
        return (font.pointSize * (largeValue / currentValue)).rounded()
    }

    private static func resolveUIFont(
        for swiftUIFont: Font,
        baseFont: UIFont,
        compatibleWith traitCollection: UITraitCollection? = nil
    ) -> UIFont {
        if swiftUIFont == .system(.footnote, design: .monospaced).weight(.medium) {
            return scaledFont(textStyle: .footnote, weight: .medium, design: .monospaced, compatibleWith: traitCollection)
        }
        if swiftUIFont == .system(.footnote, design: .monospaced).weight(.semibold) {
            return scaledFont(textStyle: .footnote, weight: .semibold, design: .monospaced, compatibleWith: traitCollection)
        }
        if swiftUIFont == .system(.footnote, design: .monospaced).weight(.bold) {
            return scaledFont(textStyle: .footnote, weight: .bold, design: .monospaced, compatibleWith: traitCollection)
        }
        if swiftUIFont == .system(.footnote, design: .monospaced) {
            return scaledFont(textStyle: .footnote, weight: .regular, design: .monospaced, compatibleWith: traitCollection)
        }
        if swiftUIFont == .subheadline.weight(.semibold) {
            return scaledFont(textStyle: .subheadline, weight: .semibold, compatibleWith: traitCollection)
        }
        if swiftUIFont == .subheadline.weight(.bold) {
            return scaledFont(textStyle: .subheadline, weight: .bold, compatibleWith: traitCollection)
        }
        if swiftUIFont == .subheadline.weight(.medium) {
            return scaledFont(textStyle: .subheadline, weight: .medium, compatibleWith: traitCollection)
        }
        if swiftUIFont == .subheadline {
            return scaledFont(textStyle: .subheadline, compatibleWith: traitCollection)
        }
        if swiftUIFont == .footnote.weight(.bold) {
            return scaledFont(textStyle: .footnote, weight: .bold, compatibleWith: traitCollection)
        }
        if swiftUIFont == .footnote.weight(.semibold) {
            return scaledFont(textStyle: .footnote, weight: .semibold, compatibleWith: traitCollection)
        }
        if swiftUIFont == .footnote {
            return scaledFont(textStyle: .footnote, compatibleWith: traitCollection)
        }
        if swiftUIFont == .system(.caption, design: .monospaced).weight(.bold) {
            return scaledFont(textStyle: .caption1, weight: .bold, design: .monospaced, compatibleWith: traitCollection)
        }
        if swiftUIFont == .system(.caption, design: .monospaced).weight(.semibold) {
            return scaledFont(textStyle: .caption1, weight: .semibold, design: .monospaced, compatibleWith: traitCollection)
        }
        if swiftUIFont == .system(.caption, design: .monospaced).weight(.medium) {
            return scaledFont(textStyle: .caption1, weight: .medium, design: .monospaced, compatibleWith: traitCollection)
        }
        if swiftUIFont == .system(.caption, design: .monospaced) {
            return scaledFont(textStyle: .caption1, weight: .regular, design: .monospaced, compatibleWith: traitCollection)
        }
        if swiftUIFont == .system(.caption2, design: .monospaced) {
            return scaledFont(textStyle: .caption2, weight: .regular, design: .monospaced, compatibleWith: traitCollection)
        }
        if swiftUIFont == .caption.weight(.bold) {
            return scaledFont(textStyle: .caption1, weight: .bold, compatibleWith: traitCollection)
        }
        if swiftUIFont == .caption.weight(.semibold) {
            return scaledFont(textStyle: .caption1, weight: .semibold, compatibleWith: traitCollection)
        }
        if swiftUIFont == .caption {
            return scaledFont(textStyle: .caption1, compatibleWith: traitCollection)
        }
        if swiftUIFont == .headline.weight(.bold) {
            return scaledFont(textStyle: .headline, weight: .bold, compatibleWith: traitCollection)
        }
        if swiftUIFont == .headline {
            return scaledFont(textStyle: .headline, compatibleWith: traitCollection)
        }
        if swiftUIFont == .body {
            return scaledFont(textStyle: .body, compatibleWith: traitCollection)
        }

        // Fallback heuristic for arbitrary SwiftUI fonts.
        let desc = String(describing: swiftUIFont).lowercased()
        let isMono = desc.contains("monospaced")
        let weight: UIFont.Weight?
        if desc.contains("bold") && !desc.contains("semibold") {
            weight = .bold
        } else if desc.contains("semibold") {
            weight = .semibold
        } else if desc.contains("medium") {
            weight = .medium
        } else {
            weight = nil
        }
        let isItalicDesc = desc.contains("italic")
        let basePointSize = unscaledBasePointSize(of: baseFont)
        if isMono {
            let rawMono = UIFont.monospacedSystemFont(ofSize: basePointSize, weight: weight ?? .regular)
            if let traitCollection {
                return UIFontMetrics.default.scaledFont(for: rawMono, compatibleWith: traitCollection)
            }
            return UIFontMetrics.default.scaledFont(for: rawMono)
        }
        var derived = rescaledFont(baseFont, compatibleWith: traitCollection)
        if let weight {
            let rawSys = UIFont.systemFont(ofSize: basePointSize, weight: weight)
            if let traitCollection {
                derived = UIFontMetrics.default.scaledFont(for: rawSys, compatibleWith: traitCollection)
            } else {
                derived = UIFontMetrics.default.scaledFont(for: rawSys)
            }
        }
        if isItalicDesc {
            derived = applyingSymbolicTraits(.traitItalic, to: derived, compatibleWith: traitCollection)
        }
        return derived
    }

    // MARK: - Pure NSAttributedString Conversion Helpers

    /// Converts a Swift `AttributedString` into an `NSAttributedString`, preserving all per-run
    /// SwiftUI/UIKit/Markdown inline styles (bold, italic, monospace, colors, backgrounds, links)
    /// while filling defaults only where a run does not already specify them.
    static func makeNSAttributedString(
        attributedString: AttributedString,
        baseFont: UIFont,
        baseColor: UIColor,
        lineSpacing: CGFloat = 0,
        isItalic: Bool = false,
        isStrikethrough: Bool = false,
        strikethroughColor: UIColor? = nil,
        wrapsLines: Bool = true,
        compatibleWith traitCollection: UITraitCollection? = nil
    ) -> NSAttributedString {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.lineBreakMode = wrapsLines ? .byWordWrapping : .byClipping

        let effectiveBaseFont = rescaledFont(baseFont, compatibleWith: traitCollection)
        let result = NSMutableAttributedString()

        for run in attributedString.runs {
            let slice = AttributedString(attributedString[run.range])
            let piece = NSMutableAttributedString(attributedString: NSAttributedString(slice))
            let pieceLength = piece.length
            guard pieceLength > 0 else { continue }
            let fullRange = NSRange(location: 0, length: pieceLength)

            let intent = run.inlinePresentationIntent ?? []

            // 1. Font: preserve explicit UIKit or SwiftUI font, otherwise derive from baseFont + markdown intent.
            var resolvedFont: UIFont
            if let existingUIKitFont = piece.attribute(.font, at: 0, effectiveRange: nil) as? UIFont {
                resolvedFont = rescaledFont(existingUIKitFont, compatibleWith: traitCollection)
            } else if let swiftUIFont = run.font {
                resolvedFont = resolveUIFont(for: swiftUIFont, baseFont: effectiveBaseFont, compatibleWith: traitCollection)
            } else if intent.contains(.code) {
                resolvedFont = scaledFont(
                    textStyle: .footnote,
                    weight: .medium,
                    design: .monospaced,
                    compatibleWith: traitCollection
                )
            } else {
                resolvedFont = effectiveBaseFont
            }

            var neededTraits: UIFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) {
                neededTraits.insert(.traitBold)
            }
            if intent.contains(.emphasized) {
                neededTraits.insert(.traitItalic)
            } else if isItalic && !resolvedFont.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) {
                neededTraits.insert(.traitItalic)
            }
            if !neededTraits.isEmpty {
                resolvedFont = applyingSymbolicTraits(
                    neededTraits,
                    to: resolvedFont,
                    compatibleWith: traitCollection
                )
            }
            piece.addAttribute(.font, value: resolvedFont, range: fullRange)

            // 2. Foreground color: preserve explicit UIKit or SwiftUI color, otherwise use baseColor.
            if piece.attribute(.foregroundColor, at: 0, effectiveRange: nil) == nil {
                if let uiKitColor = run.uiKit.foregroundColor {
                    piece.addAttribute(.foregroundColor, value: uiKitColor, range: fullRange)
                } else if let swiftUIColor = run.foregroundColor {
                    piece.addAttribute(.foregroundColor, value: UIColor(swiftUIColor), range: fullRange)
                } else {
                    piece.addAttribute(.foregroundColor, value: baseColor, range: fullRange)
                }
            }

            // 3. Background color: preserve explicit UIKit or SwiftUI background color (inline code pills, diffs, search highlights).
            if piece.attribute(.backgroundColor, at: 0, effectiveRange: nil) == nil {
                if let uiKitBg = run.uiKit.backgroundColor {
                    piece.addAttribute(.backgroundColor, value: uiKitBg, range: fullRange)
                } else if let swiftUIBg = run.backgroundColor {
                    piece.addAttribute(.backgroundColor, value: UIColor(swiftUIBg), range: fullRange)
                }
            }

            // 4. Link: preserve Foundation/Markdown link attribute (`ambertty-file://` or `https://`).
            if let linkURL = run.link,
               piece.attribute(.link, at: 0, effectiveRange: nil) == nil {
                piece.addAttribute(.link, value: linkURL, range: fullRange)
            }

            // 5. Strikethrough: apply from parameter or markdown `~~...~~` intent.
            if isStrikethrough || intent.contains(.strikethrough) {
                if piece.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) == nil {
                    piece.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: fullRange)
                }
                if let strikethroughColor,
                   piece.attribute(.strikethroughColor, at: 0, effectiveRange: nil) == nil {
                    piece.addAttribute(.strikethroughColor, value: strikethroughColor, range: fullRange)
                }
            }

            // 6. Paragraph style: fill default line spacing only if not already set.
            if piece.attribute(.paragraphStyle, at: 0, effectiveRange: nil) == nil {
                piece.addAttribute(.paragraphStyle, value: paragraphStyle, range: fullRange)
            }

            result.append(piece)
        }

        return result
    }

    /// Builds an `NSAttributedString` from plain text with consistent font, color, italic, strikethrough, and line spacing.
    static func makeNSAttributedString(
        plainText: String,
        baseFont: UIFont,
        baseColor: UIColor,
        lineSpacing: CGFloat = 0,
        isItalic: Bool = false,
        isStrikethrough: Bool = false,
        strikethroughColor: UIColor? = nil,
        wrapsLines: Bool = true,
        compatibleWith traitCollection: UITraitCollection? = nil
    ) -> NSAttributedString {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.lineBreakMode = wrapsLines ? .byWordWrapping : .byClipping

        let effectiveBase = rescaledFont(baseFont, compatibleWith: traitCollection)
        let resolvedFont = isItalic
            ? applyingSymbolicTraits(.traitItalic, to: effectiveBase, compatibleWith: traitCollection)
            : effectiveBase

        var attributes: [NSAttributedString.Key: Any] = [
            .font: resolvedFont,
            .foregroundColor: baseColor,
            .paragraphStyle: paragraphStyle,
        ]
        if isStrikethrough {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            if let strikethroughColor {
                attributes[.strikethroughColor] = strikethroughColor
            }
        }
        return NSAttributedString(string: plainText, attributes: attributes)
    }

    // MARK: - UIViewRepresentable

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> NonScrollingSelectableTextView {
        let textView = NonScrollingSelectableTextView()
        textView.delegate = context.coordinator
        textView.linkTextAttributes = [.foregroundColor: linkColor]
        return textView
    }

    func updateUIView(_ uiView: NonScrollingSelectableTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onOpenFilePath = onOpenFilePath
        coordinator.onOpenExternalURL = { url in
            openURL(url)
        }

        let traits = uiView.traitCollection
        let fingerprint = ContentFingerprint(
            content: source,
            baseFontName: baseFont.fontName,
            baseFontSize: baseFont.pointSize,
            preferredContentSizeCategory: traits.preferredContentSizeCategory,
            baseColor: ResolvedRGBA(baseColor, traitCollection: traits),
            linkColor: ResolvedRGBA(linkColor, traitCollection: traits),
            lineSpacing: lineSpacing,
            isItalic: isItalic,
            isStrikethrough: isStrikethrough,
            strikethroughColor: strikethroughColor.map { ResolvedRGBA($0, traitCollection: traits) },
            wrapsLines: wrapsLines
        )

        // Avoid resetting attributedText on redraws/scrolls when unchanged so active selection handles stay intact.
        guard coordinator.lastFingerprint != fingerprint else { return }

        uiView.textContainer.lineBreakMode = wrapsLines ? .byWordWrapping : .byClipping
        uiView.linkTextAttributes = [.foregroundColor: linkColor]

        let rendered: NSAttributedString
        switch source {
        case .attributed(let attributedString):
            rendered = Self.makeNSAttributedString(
                attributedString: attributedString,
                baseFont: baseFont,
                baseColor: baseColor,
                lineSpacing: lineSpacing,
                isItalic: isItalic,
                isStrikethrough: isStrikethrough,
                strikethroughColor: strikethroughColor,
                wrapsLines: wrapsLines,
                compatibleWith: traits
            )
        case .plain(let plainText):
            rendered = Self.makeNSAttributedString(
                plainText: plainText,
                baseFont: baseFont,
                baseColor: baseColor,
                lineSpacing: lineSpacing,
                isItalic: isItalic,
                isStrikethrough: isStrikethrough,
                strikethroughColor: strikethroughColor,
                wrapsLines: wrapsLines,
                compatibleWith: traits
            )
        }

        let previousSelection = uiView.selectedRange
        let shouldRestoreSelection = previousSelection.length > 0
            && previousSelection.location + previousSelection.length <= rendered.length

        uiView.attributedText = rendered
        if shouldRestoreSelection {
            uiView.selectedRange = previousSelection
        }
        coordinator.lastFingerprint = fingerprint
        uiView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: NonScrollingSelectableTextView,
        context: Context
    ) -> CGSize? {
        uiView.fittedSize(
            forProposedWidth: proposal.width,
            expandsToFullWidth: expandsToFullWidth,
            wrapsLines: wrapsLines
        )
    }

    // MARK: - Coordinator (UITextViewDelegate)

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var lastFingerprint: ContentFingerprint?
        var onOpenFilePath: ((String) -> Void)?
        var onOpenExternalURL: ((URL) -> Void)?

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            guard case .link(let url) = textItem.content else {
                return defaultAction
            }
            return primaryAction(for: url, defaultAction: defaultAction)
        }

        func textView(
            _ textView: UITextView,
            menuConfigurationFor textItem: UITextItem,
            defaultMenu: UIMenu
        ) -> UITextItem.MenuConfiguration? {
            guard case .link(let url) = textItem.content,
                  let filePath = AgentRichMarkdownStyler.extractFilePath(from: url) else {
                return UITextItem.MenuConfiguration(menu: defaultMenu)
            }
            var actions: [UIAction] = []
            if let onOpenFilePath {
                actions.append(
                    UIAction(title: "Open File", image: UIImage(systemName: "doc.text")) { _ in
                        AppHaptics.impact(.light)
                        onOpenFilePath(filePath)
                    }
                )
            }
            actions.append(
                UIAction(title: "Copy Path", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = filePath
                    AppHaptics.impact(.light)
                }
            )
            return UITextItem.MenuConfiguration(menu: UIMenu(children: actions))
        }

        /// Builds the primary tap action for a tapped URL, routing `ambertty-file://` links to `onOpenFilePath`
        /// and standard web links to `onOpenExternalURL`.
        func primaryAction(for url: URL, defaultAction: UIAction) -> UIAction? {
            if AgentRichMarkdownStyler.extractFilePath(from: url) != nil {
                return UIAction { [weak self] _ in
                    self?.handleLinkTap(url)
                }
            }
            if onOpenExternalURL != nil {
                return UIAction { [weak self] _ in
                    self?.handleLinkTap(url)
                }
            }
            return defaultAction
        }

        /// Routes a tapped URL to `onOpenFilePath` (for `ambertty-file://`) or `onOpenExternalURL`.
        @discardableResult
        func handleLinkTap(_ url: URL) -> Bool {
            if let filePath = AgentRichMarkdownStyler.extractFilePath(from: url) {
                guard let onOpenFilePath else { return false }
                AppHaptics.impact(.light)
                onOpenFilePath(filePath)
                return true
            }
            if let onOpenExternalURL {
                onOpenExternalURL(url)
                return true
            }
            return false
        }
    }
}

/// Scrollable, read-only, selectable `UITextView` used inside `AgentFullTurnTextSelectionSheet` so
/// users can drag-select continuously across headings, bullets, tables, and code blocks in one sweep.
private struct ScrollableSelectableTextView: UIViewRepresentable {
    let attributedText: NSAttributedString

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 28, right: 16)
        textView.textContainer.lineFragmentPadding = 0
        textView.adjustsFontForContentSizeCategory = true
        textView.dataDetectorTypes = []
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.attributedText != attributedText && uiView.selectedRange.length == 0 {
            uiView.attributedText = attributedText
        }
    }
}

/// Sleek Smoked Carbon modal sheet displaying an entire assistant turn inside a single scrollable,
/// selectable `UITextView` for effortless cross-section text selection.
struct AgentFullTurnTextSelectionSheet: View {
    let text: String
    let palette: ProDesign.Palette

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    /// Prepares clean, normalized text/markdown for full-turn continuous selection while preserving
    /// headings, bullets, tables, and fenced code blocks verbatim.
    static func prepareSelectableText(from rawText: String) -> String {
        let cleaned = AgentAssistantMarkdownExporter.cleanMarkdown(from: rawText)
        guard !cleaned.isEmpty else { return "" }

        let lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var compacted: [String] = []
        compacted.reserveCapacity(lines.count)
        var consecutiveBlanks = 0

        for line in lines {
            if line.isEmpty {
                consecutiveBlanks += 1
                if consecutiveBlanks <= 2 {
                    compacted.append(line)
                }
            } else {
                consecutiveBlanks = 0
                compacted.append(line)
            }
        }
        return compacted.joined(separator: "\n")
    }

    /// Builds a single continuous `NSAttributedString` styled in Smoked Carbon typography while
    /// keeping every character of `prepareSelectableText(from:)` intact for exact copy/selection.
    static func makeAttributedText(from rawText: String, isDark: Bool) -> NSAttributedString {
        let prepared = prepareSelectableText(from: rawText)
        guard !prepared.isEmpty else { return NSAttributedString() }

        let p3 = P3PhosphorPalette(isDark: isDark)
        let bodyFont = SelectableRichTextView.scaledFont(textStyle: .subheadline)
        let headingFont = SelectableRichTextView.scaledFont(textStyle: .subheadline, weight: .bold)
        let codeFont = SelectableRichTextView.scaledFont(textStyle: .footnote, design: .monospaced)

        let bodyColor = UIColor(p3.warmIvory)
        let headingColor = UIColor(p3.leadInIvory)
        let fenceColor = UIColor(p3.mutedSlate)
        let codeColor = UIColor(p3.schematicBlue)

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 4.5
        paragraphStyle.lineBreakMode = .byWordWrapping

        let result = NSMutableAttributedString()
        let lines = prepared.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var insideCodeFence = false

        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isFenceDelimiter = trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")

            let font: UIFont
            let color: UIColor

            if isFenceDelimiter {
                font = codeFont
                color = fenceColor
                insideCodeFence.toggle()
            } else if insideCodeFence {
                font = codeFont
                color = codeColor
            } else if trimmed.hasPrefix("# ") || trimmed.hasPrefix("## ") || trimmed.hasPrefix("### ") || trimmed.hasPrefix("#### ") {
                font = headingFont
                color = headingColor
            } else {
                font = bodyFont
                color = bodyColor
            }

            let lineSuffix = index < lines.count - 1 ? "\n" : ""
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraphStyle,
            ]
            result.append(NSAttributedString(string: line + lineSuffix, attributes: attrs))
        }

        return result
    }

    private var preparedText: String {
        Self.prepareSelectableText(from: text)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Select Text")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(p3.leadInIvory)

                    Text("Drag to select across sections")
                        .font(.caption2)
                        .foregroundStyle(p3.calmMutedText)
                }

                Spacer(minLength: 8)

                Button {
                    UIPasteboard.general.string = preparedText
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
                            .font(.caption.weight(.semibold))
                        Text(copied ? "Copied" : "Copy All")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(copied ? p3.p31Mint : p3.warmIvory)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(p3.subtleCardBorder, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Copied all text" : "Copy all text")

                Button {
                    AppHaptics.impact(.light)
                    dismiss()
                } label: {
                    Text("Done")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.proBrandAmberButtonInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(p3.p3Phosphor, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Done selecting text")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(p3.machinedGraphite)

            Rectangle()
                .fill(p3.subtleCardBorder)
                .frame(height: 0.75)

            ScrollableSelectableTextView(
                attributedText: Self.makeAttributedText(from: text, isDark: palette.isDark)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(p3.smokedCarbon)
        }
        .background(p3.smokedCarbon.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
