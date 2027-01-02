import SwiftUI

/// Canonical built-in AI coding agent brands rendered as crisp pure-SwiftUI vector marks.
public enum AgentVectorBrand: String, CaseIterable, Sendable, Equatable, Hashable {
    case claude
    case antigravity
    case codex
    case aider
    case opencode

    /// Legacy asset-catalog token preserved for backwards compatibility with `AgentCustomIcons`.
    public var legacyAssetToken: String {
        switch self {
        case .claude: "AgentIconClaude"
        case .antigravity: "AgentIconAntigravity"
        case .codex: "AgentIconCodex"
        case .aider: "AgentIconAider"
        case .opencode: "AgentIconOpenCode"
        }
    }

    /// Primary calibrated brand tint for Dark Mode and Light Mode Smoked-Glass containers and strokes.
    public func brandTint(isDark: Bool = true) -> Color {
        switch self {
        case .claude:
            return isDark
                ? Color(red: 0xF2 / 255.0, green: 0x8B / 255.0, blue: 0x30 / 255.0) // #F28B30
                : Color(red: 0xC4 / 255.0, green: 0x59 / 255.0, blue: 0x0A / 255.0) // #C4590A
        case .antigravity:
            return isDark
                ? Color(red: 0x64 / 255.0, green: 0xD2 / 255.0, blue: 0xFF / 255.0) // #64D2FF
                : Color(red: 0x02 / 255.0, green: 0x84 / 255.0, blue: 0xC7 / 255.0) // #0284C7
        case .codex:
            return isDark
                ? Color(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0) // #34D399
                : Color(red: 0x05 / 255.0, green: 0x96 / 255.0, blue: 0x69 / 255.0) // #059669
        case .aider:
            return isDark
                ? Color(red: 0x38 / 255.0, green: 0xBD / 255.0, blue: 0xF8 / 255.0) // #38BDF8
                : Color(red: 0x02 / 255.0, green: 0x84 / 255.0, blue: 0xC7 / 255.0) // #0284C7
        case .opencode:
            return isDark
                ? Color(red: 0xC0 / 255.0, green: 0x84 / 255.0, blue: 0xFC / 255.0) // #C084FC
                : Color(red: 0x7C / 255.0, green: 0x3A / 255.0, blue: 0xED / 255.0) // #7C3AED
        }
    }

    /// Secondary gradient stop used for multi-stop prism marks (`.antigravity`: `#64D2FF -> #818CF8`).
    public func secondaryBrandTint(isDark: Bool = true) -> Color {
        switch self {
        case .antigravity:
            return isDark
                ? Color(red: 0x81 / 255.0, green: 0x8C / 255.0, blue: 0xF8 / 255.0) // #818CF8
                : Color(red: 0x4F / 255.0, green: 0x46 / 255.0, blue: 0xE5 / 255.0) // #4F46E5
        case .claude, .codex, .aider, .opencode:
            return brandTint(isDark: isDark)
        }
    }

    /// Resolves an exact or case-insensitive legacy asset token (`"AgentIcon*"`).
    public static func resolve(assetToken: String) -> AgentVectorBrand? {
        let normalized = assetToken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "agenticonclaude": return .claude
        case "agenticonantigravity": return .antigravity
        case "agenticoncodex": return .codex
        case "agenticonaider": return .aider
        case "agenticonopencode": return .opencode
        default: return nil
        }
    }

    /// Resolves an agent slug, display name, session token, or legacy `"AgentIcon*"` token.
    public static func resolve(slug: String) -> AgentVectorBrand? {
        if let tokenMatch = resolve(assetToken: slug) {
            return tokenMatch
        }
        let normalized = slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }

        if normalized == "claude" || normalized.contains("claude") {
            return .claude
        }
        if normalized == "codex" || normalized.contains("codex") {
            return .codex
        }
        if normalized == "agy"
            || normalized == "antigravity"
            || normalized.contains("antigravity")
            || containsStandaloneToken("agy", in: normalized)
        {
            return .antigravity
        }
        if normalized == "aider" || normalized.contains("aider") {
            return .aider
        }
        if normalized == "opencode"
            || normalized.contains("opencode")
            || normalized.contains("open-code")
            || normalized.contains("open code")
        {
            return .opencode
        }
        return nil
    }

    /// Resolves from `slug`, falling back to `fallbackName` and `sessionName`.
    public static func resolve(
        slug: String,
        fallbackName: String?,
        sessionName: String? = nil
    ) -> AgentVectorBrand? {
        if let match = resolve(slug: slug) {
            return match
        }
        if let fallbackName, let match = resolve(slug: fallbackName) {
            return match
        }
        if let sessionName, let match = resolve(slug: sessionName) {
            return match
        }
        return nil
    }

    /// Convenience resolver accepting an optional legacy asset token or agent slug.
    public static func resolve(tokenOrSlug: String?) -> AgentVectorBrand? {
        guard let tokenOrSlug else { return nil }
        return resolve(slug: tokenOrSlug)
    }

    private static func containsStandaloneToken(_ token: String, in text: String) -> Bool {
        text
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .contains(token)
    }
}

/// Canonical artifact mark kinds rendered as crisp pure-SwiftUI vector marks.
public enum ArtifactVectorKind: String, CaseIterable, Sendable, Equatable, Hashable {
    case diff
    case plan

    /// Legacy asset-catalog token preserved for backwards compatibility with `AgentCustomIcons`.
    public var legacyAssetToken: String {
        switch self {
        case .diff: "ArtifactIconDiff"
        case .plan: "ArtifactIconPlan"
        }
    }

    /// Calibrated Smoked-Glass container tint for Dark Mode and Light Mode.
    public func brandTint(isDark: Bool = true) -> Color {
        switch self {
        case .diff:
            return isDark
                ? Color(red: 0x79 / 255.0, green: 0xB8 / 255.0, blue: 0xFF / 255.0) // #79B8FF
                : Color(red: 0x03 / 255.0, green: 0x69 / 255.0, blue: 0xA1 / 255.0) // #0369A1
        case .plan:
            return isDark
                ? Color(red: 0xF2 / 255.0, green: 0xA9 / 255.0, blue: 0x3B / 255.0) // #F2A93B
                : Color(red: 0xB4 / 255.0, green: 0x53 / 255.0, blue: 0x09 / 255.0) // #B45309
        }
    }

    /// Resolves an exact or case-insensitive legacy asset token (`"ArtifactIcon*"`).
    public static func resolve(assetToken: String) -> ArtifactVectorKind? {
        let normalized = assetToken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "artifacticondiff": return .diff
        case "artifacticonplan": return .plan
        default: return nil
        }
    }

    /// Resolves an artifact kind slug (`"diff"`, `"plan"`) or legacy `"ArtifactIcon*"` token.
    public static func resolve(slug: String) -> ArtifactVectorKind? {
        if let tokenMatch = resolve(assetToken: slug) {
            return tokenMatch
        }
        let normalized = slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "diff": return .diff
        case "plan": return .plan
        default: return nil
        }
    }

    /// Convenience resolver accepting an optional legacy asset token or kind slug.
    public static func resolve(tokenOrSlug: String?) -> ArtifactVectorKind? {
        guard let tokenOrSlug else { return nil }
        return resolve(slug: tokenOrSlug)
    }
}

/// Pure-SwiftUI vector glyph rendering calibrated geometric AI agent marks from `14pt` up to `60pt`.
public struct AgentVectorMarkView: View {
    public let brand: AgentVectorBrand
    public var isDark: Bool
    public var tintOverride: Color?

    public init(
        brand: AgentVectorBrand,
        isDark: Bool = true,
        tintOverride: Color? = nil
    ) {
        self.brand = brand
        self.isDark = isDark
        self.tintOverride = tintOverride
    }

    public var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            guard s > 0 else { return }
            let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let primary = tintOverride ?? brand.brandTint(isDark: isDark)
            let secondary = tintOverride ?? brand.secondaryBrandTint(isDark: isDark)

            switch brand {
            case .claude:
                Self.drawClaudeSunburst(in: &context, center: center, side: s, color: primary)
            case .antigravity:
                Self.drawAntigravityPrism(
                    in: &context,
                    center: center,
                    side: s,
                    topColor: primary,
                    bottomColor: secondary
                )
            case .codex:
                Self.drawCodexHexCube(in: &context, center: center, side: s, color: primary, isDark: isDark)
            case .aider:
                Self.drawAiderPromptSpanner(in: &context, center: center, side: s, color: primary)
            case .opencode:
                Self.drawOpenCodeBracketFrame(in: &context, center: center, side: s, color: primary)
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Brand Vector Renderers

    private static func proportionalStroke(for side: CGFloat, factor: CGFloat, minWidth: CGFloat) -> CGFloat {
        max(minWidth, side * factor)
    }

    /// 12-ray geometric sunburst/asterisk with tapered rounded rays and open center aperture.
    private static func drawClaudeSunburst(
        in context: inout GraphicsContext,
        center: CGPoint,
        side: CGFloat,
        color: Color
    ) {
        let r = side * 0.47
        let rayCount = 12
        let k: CGFloat = 0.5522847498

        var combined = Path()
        for i in 0..<rayCount {
            let isPrimary = i.isMultiple(of: 2)
            let dIn = 0.31 * r
            let wIn = 0.043 * r
            let dOut = (isPrimary ? 0.90 : 0.79) * r
            let wOut = (isPrimary ? 0.080 : 0.068) * r

            var ray = Path()
            ray.move(to: CGPoint(x: dIn, y: -wIn))
            ray.addLine(to: CGPoint(x: dOut, y: -wOut))
            // Semicircular rounded outer tip around (dOut, 0)
            ray.addCurve(
                to: CGPoint(x: dOut + wOut, y: 0),
                control1: CGPoint(x: dOut + k * wOut, y: -wOut),
                control2: CGPoint(x: dOut + wOut, y: -k * wOut)
            )
            ray.addCurve(
                to: CGPoint(x: dOut, y: wOut),
                control1: CGPoint(x: dOut + wOut, y: k * wOut),
                control2: CGPoint(x: dOut + k * wOut, y: wOut)
            )
            ray.addLine(to: CGPoint(x: dIn, y: wIn))
            // Semicircular rounded inner base around (dIn, 0)
            ray.addCurve(
                to: CGPoint(x: dIn - wIn, y: 0),
                control1: CGPoint(x: dIn - k * wIn, y: wIn),
                control2: CGPoint(x: dIn - wIn, y: k * wIn)
            )
            ray.addCurve(
                to: CGPoint(x: dIn, y: -wIn),
                control1: CGPoint(x: dIn - wIn, y: -k * wIn),
                control2: CGPoint(x: dIn - k * wIn, y: -wIn)
            )
            ray.closeSubpath()

            let angle = CGFloat(i) * (.pi * 2.0 / CGFloat(rayCount)) - (.pi * 0.5)
            let transform = CGAffineTransform(translationX: center.x, y: center.y)
                .rotated(by: angle)
            combined.addPath(ray.applying(transform))
        }

        context.fill(combined, with: .color(color))
    }

    /// Geometric delta/A-frame prism with upward vector chevron core and elliptical horizon arc below.
    private static func drawAntigravityPrism(
        in context: inout GraphicsContext,
        center: CGPoint,
        side: CGFloat,
        topColor: Color,
        bottomColor: Color
    ) {
        let r = side * 0.45
        let sw = proportionalStroke(for: side, factor: 0.114, minWidth: 1.45)

        func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: center.x + nx * r, y: center.y + ny * r)
        }

        let gradient = Gradient(colors: [topColor, bottomColor])
        let shading = GraphicsContext.Shading.linearGradient(
            gradient,
            startPoint: pt(-0.4, -0.92),
            endPoint: pt(0.5, 0.86)
        )

        var prismAndChevron = Path()
        // Outer A-frame delta prism
        prismAndChevron.move(to: pt(-0.82, 0.36))
        prismAndChevron.addLine(to: pt(0.0, -0.92))
        prismAndChevron.addLine(to: pt(0.82, 0.36))

        // Inner upward vector chevron core
        prismAndChevron.move(to: pt(-0.33, 0.29))
        prismAndChevron.addLine(to: pt(0.0, -0.12))
        prismAndChevron.addLine(to: pt(0.33, 0.29))

        context.stroke(
            prismAndChevron,
            with: shading,
            style: StrokeStyle(lineWidth: sw, lineCap: .round, lineJoin: .round)
        )

        // Subtle elliptical horizon arc cradling the floating prism from below
        var horizon = Path()
        let steps = 28
        let startAngle: CGFloat = -0.05 * .pi
        let endAngle: CGFloat = 1.05 * .pi
        let rx = 0.74 * r
        let ry = 0.16 * r
        let cyArc = center.y + 0.71 * r

        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let a = startAngle + t * (endAngle - startAngle)
            let p = CGPoint(x: center.x + rx * cos(a), y: cyArc + ry * sin(a))
            if step == 0 {
                horizon.move(to: p)
            } else {
                horizon.addLine(to: p)
            }
        }

        let arcShading = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [topColor.opacity(0.86), bottomColor.opacity(0.90)]),
            startPoint: pt(-0.75, 0.69),
            endPoint: pt(0.75, 0.69)
        )
        context.stroke(
            horizon,
            with: arcShading,
            style: StrokeStyle(lineWidth: max(1.2, sw * 0.82), lineCap: .round, lineJoin: .round)
        )
    }

    /// Bold isometric hexagon + inner Y-axis cube facets.
    private static func drawCodexHexCube(
        in context: inout GraphicsContext,
        center: CGPoint,
        side: CGFloat,
        color: Color,
        isDark: Bool
    ) {
        let r = side * 0.45
        let sw = proportionalStroke(for: side, factor: 0.106, minWidth: 1.38)
        let rad = 0.90 * r
        let dx = rad * 0.8660254
        let dy = rad * 0.5

        let v0 = CGPoint(x: center.x, y: center.y - rad)
        let v1 = CGPoint(x: center.x + dx, y: center.y - dy)
        let v2 = CGPoint(x: center.x + dx, y: center.y + dy)
        let v3 = CGPoint(x: center.x, y: center.y + rad)
        let v4 = CGPoint(x: center.x - dx, y: center.y + dy)
        let v5 = CGPoint(x: center.x - dx, y: center.y - dy)

        // Subtle dimensional facet fills
        var topFacet = Path()
        topFacet.move(to: v0)
        topFacet.addLine(to: v1)
        topFacet.addLine(to: center)
        topFacet.addLine(to: v5)
        topFacet.closeSubpath()
        context.fill(topFacet, with: .color(color.opacity(isDark ? 0.18 : 0.13)))

        var rightFacet = Path()
        rightFacet.move(to: center)
        rightFacet.addLine(to: v1)
        rightFacet.addLine(to: v2)
        rightFacet.addLine(to: v3)
        rightFacet.closeSubpath()
        context.fill(rightFacet, with: .color(color.opacity(isDark ? 0.08 : 0.06)))

        // Outer hexagon
        var hexagon = Path()
        hexagon.move(to: v0)
        hexagon.addLine(to: v1)
        hexagon.addLine(to: v2)
        hexagon.addLine(to: v3)
        hexagon.addLine(to: v4)
        hexagon.addLine(to: v5)
        hexagon.closeSubpath()

        context.stroke(
            hexagon,
            with: .color(color),
            style: StrokeStyle(lineWidth: sw, lineCap: .round, lineJoin: .round)
        )

        // Inner Y-axis spokes
        var spokes = Path()
        spokes.move(to: v5)
        spokes.addLine(to: center)
        spokes.addLine(to: v1)
        spokes.move(to: center)
        spokes.addLine(to: v3)

        context.stroke(
            spokes,
            with: .color(color),
            style: StrokeStyle(lineWidth: sw * 0.92, lineCap: .round, lineJoin: .round)
        )
    }

    /// Minimalist precision developer mark: `>_` prompt paired with a clean geometric open-end wrench silhouette.
    private static func drawAiderPromptSpanner(
        in context: inout GraphicsContext,
        center: CGPoint,
        side: CGFloat,
        color: Color
    ) {
        let r = side * 0.46
        let sw = proportionalStroke(for: side, factor: 0.108, minWidth: 1.38)

        func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: center.x + nx * r, y: center.y + ny * r)
        }

        // 1. Left `>` terminal prompt chevron + bottom-right `_` cursor bar
        var promptPath = Path()
        promptPath.move(to: pt(-0.90, -0.40))
        promptPath.addLine(to: pt(-0.46, 0.0))
        promptPath.addLine(to: pt(-0.90, 0.40))

        promptPath.move(to: pt(0.16, 0.66))
        promptPath.addLine(to: pt(0.80, 0.66))

        context.stroke(
            promptPath,
            with: .color(color),
            style: StrokeStyle(lineWidth: sw, lineCap: .round, lineJoin: .round)
        )

        // 2. Diagonal 45° open-end precision spanner silhouette
        let rHead = 0.36 * r
        let wJaw = 0.14 * r
        let wShaft = 0.112 * r
        let alpha = asin(min(0.95, wJaw / rHead))
        let beta = asin(min(0.95, wShaft / rHead))
        let xJaw = 0.03 * r
        let xEnd = -0.98 * r

        var localWrench = Path()
        localWrench.move(to: CGPoint(x: xJaw, y: -wJaw))
        localWrench.addLine(to: CGPoint(x: rHead * cos(alpha), y: -wJaw))

        let arcSteps = 14
        for step in 1...arcSteps {
            let t = CGFloat(step) / CGFloat(arcSteps)
            let a = -alpha - t * (.pi - alpha - beta)
            localWrench.addLine(to: CGPoint(x: rHead * cos(a), y: rHead * sin(a)))
        }

        localWrench.addLine(to: CGPoint(x: xEnd, y: -wShaft))
        let capSteps = 10
        for step in 1...capSteps {
            let t = CGFloat(step) / CGFloat(capSteps)
            let a = -(.pi * 0.5) - t * .pi
            localWrench.addLine(to: CGPoint(x: xEnd + wShaft * cos(a), y: wShaft * sin(a)))
        }

        localWrench.addLine(to: CGPoint(x: -rHead * cos(beta), y: wShaft))
        for step in 1...arcSteps {
            let t = CGFloat(step) / CGFloat(arcSteps)
            let a = (.pi - beta) - t * (.pi - beta - alpha)
            localWrench.addLine(to: CGPoint(x: rHead * cos(a), y: rHead * sin(a)))
        }

        localWrench.addLine(to: CGPoint(x: xJaw, y: wJaw))
        localWrench.addLine(to: CGPoint(x: xJaw - 0.06 * r, y: 0))
        localWrench.closeSubpath()

        let headCenter = pt(0.42, -0.30)
        let wrenchTransform = CGAffineTransform(translationX: headCenter.x, y: headCenter.y)
            .rotated(by: -.pi * 0.25)
        context.fill(localWrench.applying(wrenchTransform), with: .color(color))
    }

    /// Clean geometric corner-bracket code frame `[ / ]` with split diagonal slash and center focal dot.
    private static func drawOpenCodeBracketFrame(
        in context: inout GraphicsContext,
        center: CGPoint,
        side: CGFloat,
        color: Color
    ) {
        let r = side * 0.45
        let sw = proportionalStroke(for: side, factor: 0.112, minWidth: 1.42)

        func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: center.x + nx * r, y: center.y + ny * r)
        }

        var brackets = Path()
        // Left corner-bracket `[`
        brackets.move(to: pt(-0.34, -0.78))
        brackets.addLine(to: pt(-0.64, -0.78))
        brackets.addQuadCurve(to: pt(-0.80, -0.62), control: pt(-0.80, -0.78))
        brackets.addLine(to: pt(-0.80, 0.62))
        brackets.addQuadCurve(to: pt(-0.64, 0.78), control: pt(-0.80, 0.78))
        brackets.addLine(to: pt(-0.34, 0.78))

        // Right corner-bracket `]`
        brackets.move(to: pt(0.34, -0.78))
        brackets.addLine(to: pt(0.64, -0.78))
        brackets.addQuadCurve(to: pt(0.80, -0.62), control: pt(0.80, -0.78))
        brackets.addLine(to: pt(0.80, 0.62))
        brackets.addQuadCurve(to: pt(0.64, 0.78), control: pt(0.80, 0.78))
        brackets.addLine(to: pt(0.34, 0.78))

        // Diagonal slash rays flanking center focal dot
        brackets.move(to: pt(0.21, -0.27))
        brackets.addLine(to: pt(0.39, -0.52))
        brackets.move(to: pt(-0.21, 0.27))
        brackets.addLine(to: pt(-0.39, 0.52))

        context.stroke(
            brackets,
            with: .color(color),
            style: StrokeStyle(lineWidth: sw, lineCap: .round, lineJoin: .round)
        )

        let dotRadius = max(0.95, 0.115 * r)
        let dotRect = CGRect(
            x: center.x - dotRadius,
            y: center.y - dotRadius,
            width: dotRadius * 2,
            height: dotRadius * 2
        )
        context.fill(Path(ellipseIn: dotRect), with: .color(color))
    }
}

/// Pure-SwiftUI vector glyph rendering calibrated geometric Artifact marks (`.diff` and `.plan`).
public struct ArtifactVectorMarkView: View {
    public let kind: ArtifactVectorKind
    public var isDark: Bool

    public init(kind: ArtifactVectorKind, isDark: Bool = true) {
        self.kind = kind
        self.isDark = isDark
    }

    public var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            guard s > 0 else { return }
            let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)

            switch kind {
            case .diff:
                Self.drawDiffSplitMark(in: &context, center: center, side: s, isDark: isDark)
            case .plan:
                Self.drawPlanDocumentMark(in: &context, center: center, side: s, isDark: isDark)
            }
        }
        .accessibilityHidden(true)
    }

    private static func drawDiffSplitMark(
        in context: inout GraphicsContext,
        center: CGPoint,
        side: CGFloat,
        isDark: Bool
    ) {
        let r = side * 0.46
        let sw = max(1.42, side * 0.114)

        func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: center.x + nx * r, y: center.y + ny * r)
        }

        let mint = isDark
            ? Color(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0) // #34D399
            : Color(red: 0x05 / 255.0, green: 0x96 / 255.0, blue: 0x69 / 255.0) // #059669
        let coral = isDark
            ? Color(red: 0xFB / 255.0, green: 0x71 / 255.0, blue: 0x85 / 255.0) // #FB7185
            : Color(red: 0xDC / 255.0, green: 0x26 / 255.0, blue: 0x26 / 255.0) // #DC2626
        let dividerColor = isDark
            ? Color.white.opacity(0.38)
            : Color.black.opacity(0.28)

        // Left `+` in mint
        var plus = Path()
        plus.move(to: pt(-0.82, 0.0))
        plus.addLine(to: pt(-0.22, 0.0))
        plus.move(to: pt(-0.52, -0.30))
        plus.addLine(to: pt(-0.52, 0.30))
        context.stroke(
            plus,
            with: .color(mint),
            style: StrokeStyle(lineWidth: sw, lineCap: .round)
        )

        // Center vertical divider
        var divider = Path()
        divider.move(to: pt(0.0, -0.68))
        divider.addLine(to: pt(0.0, 0.68))
        context.stroke(
            divider,
            with: .color(dividerColor),
            style: StrokeStyle(lineWidth: max(1.0, sw * 0.72), lineCap: .round)
        )

        // Right `−` in coral
        var minus = Path()
        minus.move(to: pt(0.22, 0.0))
        minus.addLine(to: pt(0.82, 0.0))
        context.stroke(
            minus,
            with: .color(coral),
            style: StrokeStyle(lineWidth: sw, lineCap: .round)
        )
    }

    private static func drawPlanDocumentMark(
        in context: inout GraphicsContext,
        center: CGPoint,
        side: CGFloat,
        isDark: Bool
    ) {
        let r = side * 0.46
        let sw = max(1.36, side * 0.105)

        func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: center.x + nx * r, y: center.y + ny * r)
        }

        let docColor = ArtifactVectorKind.plan.brandTint(isDark: isDark)
        let emerald = isDark
            ? Color(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0) // #34D399
            : Color(red: 0x05 / 255.0, green: 0x96 / 255.0, blue: 0x69 / 255.0) // #059669

        let x0: CGFloat = -0.68
        let y0: CGFloat = -0.84
        let x1: CGFloat = 0.54
        let y1: CGFloat = 0.78
        let cr: CGFloat = 0.16
        let fold: CGFloat = 0.36

        var outline = Path()
        outline.move(to: pt(0.02, y1))
        outline.addLine(to: pt(x0 + cr, y1))
        outline.addQuadCurve(to: pt(x0, y1 - cr), control: pt(x0, y1))
        outline.addLine(to: pt(x0, y0 + cr))
        outline.addQuadCurve(to: pt(x0 + cr, y0), control: pt(x0, y0))
        outline.addLine(to: pt(x1 - fold, y0))
        outline.addLine(to: pt(x1, y0 + fold))
        outline.addLine(to: pt(x1, 0.14))

        context.stroke(
            outline,
            with: .color(docColor),
            style: StrokeStyle(lineWidth: sw, lineCap: .round, lineJoin: .round)
        )

        // Folded corner inner crease
        var crease = Path()
        crease.move(to: pt(x1 - fold, y0))
        crease.addLine(to: pt(x1 - fold, y0 + fold - 0.08))
        crease.addQuadCurve(
            to: pt(x1 - fold + 0.08, y0 + fold),
            control: pt(x1 - fold, y0 + fold)
        )
        crease.addLine(to: pt(x1, y0 + fold))

        context.stroke(
            crease,
            with: .color(docColor),
            style: StrokeStyle(lineWidth: sw * 0.86, lineCap: .round, lineJoin: .round)
        )

        // 2 clean horizontal text lines
        var lines = Path()
        lines.move(to: pt(-0.38, -0.18))
        lines.addLine(to: pt(0.24, -0.18))
        lines.move(to: pt(-0.38, 0.14))
        lines.addLine(to: pt(0.08, 0.14))

        context.stroke(
            lines,
            with: .color(docColor),
            style: StrokeStyle(lineWidth: sw * 0.90, lineCap: .round)
        )

        // Emerald checkmark accent at bottom-right
        var check = Path()
        check.move(to: pt(0.20, 0.52))
        check.addLine(to: pt(0.42, 0.74))
        check.addLine(to: pt(0.84, 0.28))

        context.stroke(
            check,
            with: .color(emerald),
            style: StrokeStyle(lineWidth: sw * 1.12, lineCap: .round, lineJoin: .round)
        )
    }
}

/// Shared Smoked-Glass continuous squircle badge seating `AgentVectorMarkView` (with SF Symbol fallback for custom agents).
public struct AgentVectorSquircleBadgeView: View {
    public let brand: AgentVectorBrand?
    public let fallbackSymbol: String
    public let fallbackTint: Color
    public var size: CGFloat
    public var isDark: Bool

    public init(
        brand: AgentVectorBrand?,
        fallbackSymbol: String,
        fallbackTint: Color,
        size: CGFloat = 32,
        isDark: Bool = true
    ) {
        self.brand = brand
        self.fallbackSymbol = fallbackSymbol
        self.fallbackTint = fallbackTint
        self.size = size
        self.isDark = isDark
    }

    public init(
        slug: String,
        fallbackName: String? = nil,
        sessionName: String? = nil,
        fallbackSymbol: String,
        fallbackTint: Color,
        size: CGFloat = 32,
        isDark: Bool = true
    ) {
        self.brand = AgentVectorBrand.resolve(
            slug: slug,
            fallbackName: fallbackName,
            sessionName: sessionName
        )
        self.fallbackSymbol = fallbackSymbol
        self.fallbackTint = fallbackTint
        self.size = size
        self.isDark = isDark
    }

    public var body: some View {
        let resolvedTint = brand?.brandTint(isDark: isDark) ?? fallbackTint
        let cornerRadius = size * (10.0 / 36.0)
        let squircle = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            squircle
                .fill(resolvedTint.opacity(isDark ? 0.18 : 0.12))
            squircle
                .strokeBorder(
                    LinearGradient(
                        colors: [resolvedTint.opacity(0.40), resolvedTint.opacity(0.16)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.6
                )

            if let brand {
                AgentVectorMarkView(brand: brand, isDark: isDark)
                    .frame(width: size * 0.64, height: size * 0.64)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: max(10, size * 0.44), weight: .semibold))
                    .foregroundStyle(resolvedTint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
