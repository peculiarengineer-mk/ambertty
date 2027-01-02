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

        let paperMarginSamplePoints: [(Int, Int)] = [
            (24, 24),
            (1000, 24),
            (24, 1000),
            (1000, 1000),
            (48, 256),
            (976, 256),
            (48, 512),
            (976, 512)
        ]

        for (x, y) in paperMarginSamplePoints {
            let lightLuma = light.pixel(x: x, y: y).luminance
            let darkLuma = dark.pixel(x: x, y: y).luminance
            XCTAssertGreaterThan(
                lightLuma,
                darkLuma + 10.0,
                "Expected Light cold-press paper margin at (\(x), \(y)) (\(lightLuma)) to exceed Dark (\(darkLuma)) by > 10.0"
            )
            XCTAssertGreaterThan(
                darkLuma,
                2.0,
                "Dark India-ink obsidian paper margin should preserve paper tooth without clipping to zero at (\(x), \(y))"
            )
        }
    }

    func testTintedIconHasPureBlackPerimeterAchromaticGrayscaleAndEtchedGouacheContrast() throws {
        let tinted = try loadPNG(named: "AppIcon-1024-Tinted.png")

        // All 12 outer perimeter points must be exact pure #000000 (R == 0, G == 0, B == 0)
        let pureBlackPerimeterPoints: [(Int, Int)] = [
            (0, 0),
            (1023, 0),
            (0, 1023),
            (1023, 1023),
            (32, 32),
            (991, 32),
            (32, 991),
            (991, 991),
            (512, 24),
            (512, 1000),
            (24, 512),
            (1000, 512)
        ]

        for (x, y) in pureBlackPerimeterPoints {
            let px = tinted.pixel(x: x, y: y)
            XCTAssertEqual(px, RGBPixel(r: 0, g: 0, b: 0), "Expected pure #000000 at (\(x), \(y)), got \(px)")
        }

        // Every pixel on a 32x32 stride grid across AppIcon-1024-Tinted.png must be pure achromatic grayscale
        for y in stride(from: 0, to: tinted.height, by: 32) {
            for x in stride(from: 0, to: tinted.width, by: 32) {
                let px = tinted.pixel(x: x, y: y)
                XCTAssertTrue(
                    px.r == px.g && px.g == px.b,
                    "Expected pure achromatic grayscale at (\(x), \(y)), got \(px)"
                )
            }
        }

        // Verify both crisp specular gouache highlights and preserved dark sable-ink linework
        // inside the central terminal bounding box (x in 260...780, y in 200...820)
        var maxLuma = -Double.infinity
        var minLuma = Double.infinity
        var brightPixelCount = 0
        var totalSampled = 0

        for y in 200...820 {
            for x in 260...780 {
                let luma = tinted.pixel(x: x, y: y).luminance
                if luma > maxLuma { maxLuma = luma }
                if luma < minLuma { minLuma = luma }
                if luma > 150.0 { brightPixelCount += 1 }
                totalSampled += 1
            }
        }

        let brightRatio = Double(brightPixelCount) / Double(totalSampled)
        XCTAssertGreaterThan(maxLuma, 220.0, "Expected peak gouache highlight luminance > 220.0, got \(maxLuma)")
        XCTAssertGreaterThan(brightRatio, 0.25, "Expected bright painted gouache pixel ratio > 0.25, got \(brightRatio)")
        XCTAssertLessThan(minLuma, 25.0, "Expected dark sable-ink groove luminance < 25.0, got \(minLuma)")
    }

    func testLightAndDarkIconsPreserveWarmAmberScreenAndHandPaintedBrushTexture() throws {
        let light = try loadPNG(named: "AppIcon-1024.png")
        let dark = try loadPNG(named: "AppIcon-1024-Dark.png")

        for (variantName, image) in [("Light", light), ("Dark", dark)] {
            var sumR = 0.0
            var sumG = 0.0
            var sumB = 0.0
            var luminances: [Double] = []
            luminances.reserveCapacity((630 - 400 + 1) * (440 - 280 + 1))

            for y in 280...440 {
                for x in 400...630 {
                    let px = image.pixel(x: x, y: y)
                    sumR += Double(px.r)
                    sumG += Double(px.g)
                    sumB += Double(px.b)
                    luminances.append(px.luminance)
                }
            }

            let count = Double(luminances.count)
            let avgR = sumR / count
            let avgG = sumG / count
            let avgB = sumB / count
            let meanLuma = luminances.reduce(0.0, +) / count
            let variance = luminances.reduce(0.0) { acc, l in
                let d = l - meanLuma
                return acc + d * d
            } / count
            let stdDev = sqrt(variance)

            XCTAssertGreaterThan(
                avgR,
                avgG + 25.0,
                "Expected \(variantName) amber CRT screen avgR (\(avgR)) > avgG (\(avgG)) + 25.0"
            )
            XCTAssertGreaterThan(
                avgG,
                avgB + 40.0,
                "Expected \(variantName) amber CRT screen avgG (\(avgG)) > avgB (\(avgB)) + 40.0"
            )
            XCTAssertGreaterThan(
                avgR,
                165.0,
                "Expected \(variantName) amber CRT screen avgR (\(avgR)) > 165.0"
            )
            XCTAssertGreaterThan(
                stdDev,
                6.0,
                "Expected \(variantName) hand-painted brushstroke luminance stdDev (\(stdDev)) > 6.0"
            )
        }
    }
}
