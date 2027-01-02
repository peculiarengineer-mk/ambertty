import CoreGraphics
import Foundation
import ImageIO
import XCTest

final class QAIconBundle1AppIconTests: XCTestCase {
    private struct ContentsManifest: Decodable {
        struct Appearance: Decodable, Equatable {
            let appearance: String
            let value: String
        }

        struct ImageEntry: Decodable {
            let appearances: [Appearance]?
            let filename: String?
            let idiom: String
            let platform: String?
            let size: String
        }

        let images: [ImageEntry]
    }

    private struct RGBPixel: Equatable {
        let r: UInt8
        let g: UInt8
        let b: UInt8

        var luminance: Double {
            0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
        }
    }

    private struct LoadedPNG {
        let width: Int
        let height: Int
        let hasAlphaProperty: Bool
        let pngColorType: UInt8
        let rgbaBytes: [UInt8]

        func pixel(x: Int, y: Int) -> RGBPixel {
            let offset = (y * width + x) * 4
            return RGBPixel(
                r: rgbaBytes[offset],
                g: rgbaBytes[offset + 1],
                b: rgbaBytes[offset + 2]
            )
        }
    }

    private func appIconsetDirectory(file: StaticString = #filePath) -> URL {
        URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App/Resources/Assets.xcassets/AppIcon.appiconset")
    }

    private func loadPNG(named filename: String, file: StaticString = #filePath, line: UInt = #line) throws -> LoadedPNG {
        let url = appIconsetDirectory(file: file).appendingPathComponent(filename)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: url.path),
            "Missing expected AppIcon file: \(filename)",
            file: file,
            line: line
        )

        let rawData = try Data(contentsOf: url)
        // Verify PNG signature (8 bytes) + IHDR chunk (length 13, 'IHDR', width 4, height 4, bitDepth 1, colorType 1)
        XCTAssertGreaterThan(rawData.count, 33, "Invalid PNG data for \(filename)", file: file, line: line)
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        XCTAssertEqual(Array(rawData.prefix(8)), pngSignature, "Invalid PNG header in \(filename)", file: file, line: line)
        let ihdrColorType = rawData[25]

        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            XCTFail("Failed to decode CGImage for \(filename)", file: file, line: line)
            throw NSError(domain: "QAIconBundle1AppIconTests", code: 1)
        }

        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let hasAlphaProp = (props[kCGImagePropertyHasAlpha] as? Bool) ?? false

        let alphaInfo = cgImage.alphaInfo
        let hasAlphaChannel = !(alphaInfo == .none || alphaInfo == .noneSkipLast || alphaInfo == .noneSkipFirst)
        XCTAssertFalse(hasAlphaChannel, "\(filename) CGImage must not contain an active alpha channel", file: file, line: line)

        let width = cgImage.width
        let height = cgImage.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            XCTFail("Failed to create inspection bitmap context for \(filename)", file: file, line: line)
            throw NSError(domain: "QAIconBundle1AppIconTests", code: 2)
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        return LoadedPNG(
            width: width,
            height: height,
            hasAlphaProperty: hasAlphaProp,
            pngColorType: ihdrColorType,
            rgbaBytes: rgba
        )
    }

    func testContentsJSONReferencesLightDarkAndTintedVariants() throws {
        let contentsURL = appIconsetDirectory().appendingPathComponent("Contents.json")
        let data = try Data(contentsOf: contentsURL)
        let manifest = try JSONDecoder().decode(ContentsManifest.self, from: data)

        XCTAssertEqual(manifest.images.count, 3)

        let lightEntry = manifest.images.first { ($0.appearances ?? []).isEmpty }
        XCTAssertEqual(lightEntry?.filename, "AppIcon-1024.png")
        XCTAssertEqual(lightEntry?.idiom, "universal")
        XCTAssertEqual(lightEntry?.platform, "ios")
        XCTAssertEqual(lightEntry?.size, "1024x1024")

        let darkEntry = manifest.images.first {
            $0.appearances == [.init(appearance: "luminosity", value: "dark")]
        }
        XCTAssertEqual(darkEntry?.filename, "AppIcon-1024-Dark.png")
        XCTAssertEqual(darkEntry?.idiom, "universal")
        XCTAssertEqual(darkEntry?.platform, "ios")
        XCTAssertEqual(darkEntry?.size, "1024x1024")

        let tintedEntry = manifest.images.first {
            $0.appearances == [.init(appearance: "luminosity", value: "tinted")]
        }
        XCTAssertEqual(tintedEntry?.filename, "AppIcon-1024-Tinted.png")
        XCTAssertEqual(tintedEntry?.idiom, "universal")
        XCTAssertEqual(tintedEntry?.platform, "ios")
        XCTAssertEqual(tintedEntry?.size, "1024x1024")
    }

    func testAllThreeAppIconsAre1024x1024OpaqueRGBWithoutAlpha() throws {
        let filenames = [
            "AppIcon-1024.png",
            "AppIcon-1024-Dark.png",
            "AppIcon-1024-Tinted.png"
        ]

        for filename in filenames {
            let png = try loadPNG(named: filename)
            XCTAssertEqual(png.width, 1024, "\(filename) width must be 1024")
            XCTAssertEqual(png.height, 1024, "\(filename) height must be 1024")
            XCTAssertFalse(png.hasAlphaProperty, "\(filename) must have hasAlpha == false")
            // PNG color type 2 = 24-bit truecolor RGB without alpha
            XCTAssertEqual(png.pngColorType, 2, "\(filename) must be encoded as opaque 24-bit RGB PNG (colorType 2)")
        }
    }

    func testLightAndDarkBackgroundLuminanceDiffersCleanly() throws {
        let light = try loadPNG(named: "AppIcon-1024.png")
        let dark = try loadPNG(named: "AppIcon-1024-Dark.png")

        let backgroundSamplePoints: [(Int, Int)] = [
            (16, 16),
            (1007, 16),
            (16, 1007),
            (1007, 1007),
            (512, 80),
            (120, 512),
            (904, 512),
            (512, 940)
        ]

        for (x, y) in backgroundSamplePoints {
            let lightLuma = light.pixel(x: x, y: y).luminance
            let darkLuma = dark.pixel(x: x, y: y).luminance
            XCTAssertGreaterThan(
                lightLuma,
                darkLuma + 5.5,
                "Expected Light background at (\(x), \(y)) (\(lightLuma)) to be cleanly brighter than Dark (\(darkLuma))"
            )
            XCTAssertLessThan(lightLuma, 45.0, "Light smoked-graphite background should remain dark-toned at (\(x), \(y))")
            XCTAssertGreaterThan(darkLuma, 2.0, "Dark OLED obsidian canvas should not clip to pure zero at (\(x), \(y))")
        }
    }

    func testTintedIconHasPureBlackCanvasCornersAchromaticGrayscaleAndBrightRadarNodes() throws {
        let tinted = try loadPNG(named: "AppIcon-1024-Tinted.png")

        // All 12 outer perimeter points must be exact pure #000000 (R == 0, G == 0, B == 0)
        let pureBlackCanvasPoints: [(Int, Int)] = [
            (0, 0),
            (1023, 0),
            (0, 1023),
            (1023, 1023),
            (32, 32),
            (991, 32),
            (32, 991),
            (991, 991),
            (512, 48),
            (512, 976),
            (48, 512),
            (976, 512)
        ]

        for (x, y) in pureBlackCanvasPoints {
            let px = tinted.pixel(x: x, y: y)
            XCTAssertEqual(px, RGBPixel(r: 0, g: 0, b: 0), "Expected pure #000000 at (\(x), \(y)), got \(px)")
        }

        // Every sampled pixel on a 32x32 stride grid across AppIcon-1024-Tinted.png must be pure achromatic grayscale
        for y in stride(from: 0, to: tinted.height, by: 32) {
            for x in stride(from: 0, to: tinted.width, by: 32) {
                let px = tinted.pixel(x: x, y: y)
                XCTAssertTrue(
                    px.r == px.g && px.g == px.b,
                    "Expected pure achromatic grayscale at (\(x), \(y)), got \(px)"
                )
            }
        }

        // Bright specular luminance (> 210.0) at central command core, 3 orbiting pips, and sweep beam
        let radarBrightPoints: [(String, Int, Int)] = [
            ("central command core", 512, 512),
            ("orbiting pip 1", 635, 415),
            ("orbiting pip 2", 374, 440),
            ("orbiting pip 3", 563, 671),
            ("sweep beam", 703, 357)
        ]

        for (label, x, y) in radarBrightPoints {
            let luma = tinted.pixel(x: x, y: y).luminance
            XCTAssertGreaterThan(
                luma,
                210.0,
                "Expected bright specular luminance > 210.0 at \(label) (\(x), \(y)), got \(luma)"
            )
        }
    }

    func testRadarScopeBezelSymmetryAndAmberPhosphorChromaticity() throws {
        let tinted = try loadPNG(named: "AppIcon-1024-Tinted.png")
        let cx = 512
        let cy = 512

        func outerBezelReach(dx: Int, dy: Int) -> Int {
            var reach = 0
            for step in 1...480 {
                if tinted.pixel(x: cx + dx * step, y: cy + dy * step).luminance > 25.0 {
                    reach = step
                }
            }
            return reach
        }

        let leftReach = outerBezelReach(dx: -1, dy: 0)
        let rightReach = outerBezelReach(dx: 1, dy: 0)
        let upReach = outerBezelReach(dx: 0, dy: -1)
        let downReach = outerBezelReach(dx: 0, dy: 1)

        let reaches = [leftReach, rightReach, upReach, downReach]
        for reach in reaches {
            XCTAssertGreaterThan(reach, 360, "Expected outer bezel reach > 360, got \(reaches)")
        }
        if let minReach = reaches.min(), let maxReach = reaches.max() {
            XCTAssertLessThanOrEqual(
                maxReach - minReach,
                1,
                "All 4 cardinal outer bezel reaches around (512, 512) must agree within <= 1 pixel, got L=\(leftReach), R=\(rightReach), U=\(upReach), D=\(downReach)"
            )
        }

        // Warm amber/gold phosphor chromaticity (R > G > B and R > 210) on Light and Dark variants
        let light = try loadPNG(named: "AppIcon-1024.png")
        let dark = try loadPNG(named: "AppIcon-1024-Dark.png")
        let radarPhosphorPoints: [(String, Int, Int)] = [
            ("central command core", 512, 512),
            ("orbiting pip 1", 635, 415),
            ("orbiting pip 2", 374, 440),
            ("orbiting pip 3", 563, 671),
            ("sweep beam", 703, 357)
        ]

        for (variantName, image) in [("Light", light), ("Dark", dark)] {
            for (label, x, y) in radarPhosphorPoints {
                let px = image.pixel(x: x, y: y)
                XCTAssertGreaterThan(
                    px.r,
                    210,
                    "Expected \(variantName) \(label) at (\(x), \(y)) to have R > 210, got \(px)"
                )
                XCTAssertGreaterThan(
                    px.r,
                    px.g,
                    "Expected \(variantName) \(label) at (\(x), \(y)) to have warm amber R > G, got \(px)"
                )
                XCTAssertGreaterThan(
                    px.g,
                    px.b,
                    "Expected \(variantName) \(label) at (\(x), \(y)) to have warm amber G > B, got \(px)"
                )
            }
        }
    }
}
