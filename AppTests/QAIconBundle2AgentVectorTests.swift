import CoreGraphics
import Foundation
import Store
import SwiftUI
import UIKit
import XCTest
@testable import TermApp

@MainActor
final class QAIconBundle2AgentVectorTests: XCTestCase {

    // MARK: - 1. Brand & Artifact Vector Token Resolution

    func testAgentVectorBrandResolvesAllSlugsAndLegacyTokens() {
        // Canonical slugs & variants
        XCTAssertEqual(AgentVectorBrand.resolve(slug: "claude"), .claude)
        XCTAssertEqual(AgentVectorBrand.resolve(slug: "Claude-Code"), .claude)
        XCTAssertEqual(AgentVectorBrand.resolve(slug: "  claude  "), .claude)

        XCTAssertEqual(AgentVectorBrand.resolve(slug: "agy"), .antigravity)
        XCTAssertEqual(AgentVectorBrand.resolve(slug: "antigravity"), .antigravity)
        XCTAssertEqual(AgentVectorBrand.resolve(slug: "Antigravity-Agent"), .antigravity)
        XCTAssertEqual(AgentVectorBrand.resolve(slug: "termapp-ai-agy-web"), .antigravity)

        XCTAssertEqual(AgentVectorBrand.resolve(slug: "codex"), .codex)
        XCTAssertEqual(AgentVectorBrand.resolve(slug: "CODEX-CLI"), .codex)

        XCTAssertEqual(AgentVectorBrand.resolve(slug: "aider"), .aider)
        XCTAssertEqual(AgentVectorBrand.resolve(slug: "Aider-Chat"), .aider)

        XCTAssertEqual(AgentVectorBrand.resolve(slug: "opencode"), .opencode)
        XCTAssertEqual(AgentVectorBrand.resolve(slug: "Open-Code"), .opencode)
        XCTAssertEqual(AgentVectorBrand.resolve(slug: "Open Code"), .opencode)

        // Legacy AgentIcon* tokens
        XCTAssertEqual(AgentVectorBrand.resolve(assetToken: "AgentIconClaude"), .claude)
        XCTAssertEqual(AgentVectorBrand.resolve(assetToken: "AgentIconAntigravity"), .antigravity)
        XCTAssertEqual(AgentVectorBrand.resolve(assetToken: "AgentIconCodex"), .codex)
        XCTAssertEqual(AgentVectorBrand.resolve(assetToken: "AgentIconAider"), .aider)
        XCTAssertEqual(AgentVectorBrand.resolve(assetToken: "AgentIconOpenCode"), .opencode)

        for brand in AgentVectorBrand.allCases {
            XCTAssertEqual(AgentVectorBrand.resolve(tokenOrSlug: brand.legacyAssetToken), brand)
            XCTAssertEqual(
                AgentCustomIcons.assetName(forSlug: brand == .antigravity ? "agy" : brand.rawValue),
                brand.legacyAssetToken
            )
        }

        // Fallback chain (slug -> fallbackName -> sessionName)
        XCTAssertEqual(
            AgentVectorBrand.resolve(slug: "", fallbackName: "Claude Code", sessionName: nil),
            .claude
        )
        XCTAssertEqual(
            AgentVectorBrand.resolve(slug: "custom", fallbackName: "AI Agent", sessionName: "termapp-ai-codex-api"),
            .codex
        )

        // Negative cases (must not match substrings like "agy" inside "shaggy")
        XCTAssertNil(AgentVectorBrand.resolve(slug: ""))
        XCTAssertNil(AgentVectorBrand.resolve(slug: "   "))
        XCTAssertNil(AgentVectorBrand.resolve(slug: "zsh"))
        XCTAssertNil(AgentVectorBrand.resolve(slug: "shaggy"))
        XCTAssertNil(AgentVectorBrand.resolve(assetToken: "ArtifactIconDiff"))
        XCTAssertNil(AgentVectorBrand.resolve(tokenOrSlug: nil))
    }

    func testArtifactVectorKindResolvesTokensAndSlugs() {
        XCTAssertEqual(ArtifactVectorKind.resolve(assetToken: "ArtifactIconDiff"), .diff)
        XCTAssertEqual(ArtifactVectorKind.resolve(assetToken: "ArtifactIconPlan"), .plan)
        XCTAssertEqual(ArtifactVectorKind.resolve(slug: "diff"), .diff)
        XCTAssertEqual(ArtifactVectorKind.resolve(slug: "plan"), .plan)
        XCTAssertEqual(ArtifactVectorKind.resolve(tokenOrSlug: "ArtifactIconDiff"), .diff)
        XCTAssertEqual(ArtifactVectorKind.resolve(tokenOrSlug: "ArtifactIconPlan"), .plan)

        XCTAssertEqual(AgentCustomIcons.artifactAssetName(for: .file), ArtifactVectorKind.diff.legacyAssetToken)
        XCTAssertEqual(AgentCustomIcons.artifactAssetName(for: .plan), ArtifactVectorKind.plan.legacyAssetToken)
        XCTAssertNil(AgentCustomIcons.artifactAssetName(for: .previewURL))

        XCTAssertNil(ArtifactVectorKind.resolve(slug: ""))
        XCTAssertNil(ArtifactVectorKind.resolve(slug: "preview"))
        XCTAssertNil(ArtifactVectorKind.resolve(assetToken: "AgentIconClaude"))
        XCTAssertNil(ArtifactVectorKind.resolve(tokenOrSlug: nil))
    }

    func testObsoleteOpaqueRasterImagesetsAreRemovedFromMainBundle() {
        let deletedTokens = [
            "AgentIconClaude",
            "AgentIconAntigravity",
            "AgentIconCodex",
            "AgentIconAider",
            "AgentIconOpenCode",
            "ArtifactIconDiff",
            "ArtifactIconPlan",
        ]
        for token in deletedTokens {
            XCTAssertNil(
                UIImage(named: token, in: .main, compatibleWith: nil),
                "Expected obsolete @1x opaque PNG asset \(token) to be deleted from Assets.xcassets"
            )
        }
    }

    // MARK: - 2. ImageRenderer Pixel Verification Across Sizes & Dark/Light Modes

    func testAgentAndArtifactBadgesRenderCrispVectorsWithTransparentCornersInDarkAndLightMode() {
        let tokens: [String] = AgentVectorBrand.allCases.map(\.legacyAssetToken)
            + ArtifactVectorKind.allCases.map(\.legacyAssetToken)
        let sizes: [CGFloat] = [20, 34, 60]
        let modes: [Bool] = [true, false]

        for token in tokens {
            for size in sizes {
                for isDark in modes {
                    let view = AgentBadgeImageView(
                        assetName: token,
                        fallbackSymbol: "terminal",
                        tint: .gray,
                        size: size,
                        isDark: isDark
                    )
                    assertSmokedGlassVectorRender(
                        view,
                        size: size,
                        label: "\(token) @ \(Int(size))pt (\(isDark ? "dark" : "light"))"
                    )
                }
            }
        }
    }

    func testWidgetSquircleBadgeAndStatusLEDVariantsRenderCleanly() {
        for brand in AgentVectorBrand.allCases {
            let widgetBadge = AgentVectorSquircleBadgeView(
                brand: brand,
                fallbackSymbol: "terminal",
                fallbackTint: .gray,
                size: 34,
                isDark: true
            )
            assertSmokedGlassVectorRender(
                widgetBadge,
                size: 34,
                label: "Widget-\(brand.rawValue) @ 34pt"
            )
        }

        // Custom user-defined agent fallback (SF Symbol) + status LED cutout
        let fallbackWithLED = AgentBadgeImageView(
            assetName: nil,
            fallbackSymbol: "terminal",
            tint: .orange,
            size: 34,
            isDark: false,
            statusLED: .green,
            statusGlow: true
        )
        assertSmokedGlassVectorRender(
            fallbackWithLED,
            size: 34,
            checkBottomRightCornerTransparent: false,
            label: "FallbackSymbol+StatusLED @ 34pt (light)"
        )
    }

    // MARK: - Pixel Inspection Helpers

    private struct RGBAPixel {
        let r: UInt8
        let g: UInt8
        let b: UInt8
        let a: UInt8
    }

    private func assertSmokedGlassVectorRender<V: View>(
        _ view: V,
        size: CGFloat,
        scale: CGFloat = 3.0,
        checkBottomRightCornerTransparent: Bool = true,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.isOpaque = false

        guard let uiImage = renderer.uiImage, let cgImage = uiImage.cgImage else {
            XCTFail("ImageRenderer returned nil image for \(label)", file: file, line: line)
            return
        }

        let width = cgImage.width
        let height = cgImage.height
        XCTAssertEqual(width, Int((size * scale).rounded()), "Unexpected pixel width for \(label)", file: file, line: line)
        XCTAssertEqual(height, Int((size * scale).rounded()), "Unexpected pixel height for \(label)", file: file, line: line)

        guard let pixels = extractRGBAPixels(from: cgImage) else {
            XCTFail("Could not extract RGBA buffer for \(label)", file: file, line: line)
            return
        }

        func pixel(_ x: Int, _ y: Int) -> RGBAPixel {
            let offset = (y * width + x) * 4
            return RGBAPixel(
                r: pixels[offset],
                g: pixels[offset + 1],
                b: pixels[offset + 2],
                a: pixels[offset + 3]
            )
        }

        // 1. Outer corners outside the continuous squircle MUST be completely transparent (alpha == 0).
        XCTAssertEqual(pixel(0, 0).a, 0, "Top-left outer corner not transparent for \(label)", file: file, line: line)
        XCTAssertEqual(pixel(width - 1, 0).a, 0, "Top-right outer corner not transparent for \(label)", file: file, line: line)
        XCTAssertEqual(pixel(0, height - 1).a, 0, "Bottom-left outer corner not transparent for \(label)", file: file, line: line)
        if checkBottomRightCornerTransparent {
            XCTAssertEqual(
                pixel(width - 1, height - 1).a,
                0,
                "Bottom-right outer corner not transparent for \(label)",
                file: file,
                line: line
            )
        }

        // 2. Interior Smoked-Glass fill near the top padding must be translucent (not an opaque dark box!).
        let glassSampleY = max(3, Int((Double(height) * 0.10).rounded()))
        let glassSample = pixel(width / 2, glassSampleY)
        XCTAssertGreaterThan(glassSample.a, 0, "Expected tinted Smoked-Glass fill inside squircle for \(label)", file: file, line: line)
        XCTAssertLessThan(
            glassSample.a,
            140,
            "Expected translucent Smoked-Glass fill rather than opaque background for \(label) (got alpha=\(glassSample.a))",
            file: file,
            line: line
        )

        // 3. Center glyph area must contain crisp high-opacity vector mark pixels well above the translucent glass fill.
        let minX = Int((Double(width) * 0.20).rounded())
        let maxX = Int((Double(width) * 0.80).rounded())
        let minY = Int((Double(height) * 0.20).rounded())
        let maxY = Int((Double(height) * 0.80).rounded())

        var crispGlyphPixelCount = 0
        for y in minY..<maxY {
            for x in minX..<maxX {
                if pixel(x, y).a >= 190 {
                    crispGlyphPixelCount += 1
                }
            }
        }
        XCTAssertGreaterThan(
            crispGlyphPixelCount,
            12,
            "Expected crisp foreground vector mark pixels inside \(label), found \(crispGlyphPixelCount)",
            file: file,
            line: line
        )
    }

    private func extractRGBAPixels(from cgImage: CGImage) -> [UInt8]? {
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let drew = buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                return false
            }
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drew ? buffer : nil
    }
}
