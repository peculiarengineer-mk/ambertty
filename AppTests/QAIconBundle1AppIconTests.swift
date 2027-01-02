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

        let perimeterBackgroundPoints: [(Int, Int)] = [
            (16, 16),
            (1007, 16),
            (16, 1007),
            (1007, 1007),
            (512, 80),
            (120, 512),
            (904, 512),
            (512, 940)
        ]

        for (x, y) in perimeterBackgroundPoints {
            let lightLuma = light.pixel(x: x, y: y).luminance
            let darkLuma = dark.pixel(x: x, y: y).luminance
            XCTAssertGreaterThan(
                lightLuma,
                darkLuma + 7.5,
                "Expected Light matte graphite background at (\(x), \(y)) (\(lightLuma)) to exceed Dark (\(darkLuma)) by > 7.5"
            )
            XCTAssertLessThan(
                lightLuma,
                45.0,
                "Expected Light matte graphite background at (\(x), \(y)) (\(lightLuma)) < 45.0"
            )
            XCTAssertGreaterThan(
                darkLuma,
                2.0,
                "Expected Dark OLED background at (\(x), \(y)) (\(darkLuma)) > 2.0"
            )
        }
    }

    func testTintedIconHasPureBlackCanvasGuttersAndTwoTierAchromaticMatrix() throws {
        let tinted = try loadPNG(named: "AppIcon-1024-Tinted.png")

        let pureBlackPerimeterPoints: [(Int, Int)] = [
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

        for (x, y) in pureBlackPerimeterPoints {
            let px = tinted.pixel(x: x, y: y)
            XCTAssertEqual(px, RGBPixel(r: 0, g: 0, b: 0), "Expected pure #000000 perimeter at (\(x), \(y)), got \(px)")
        }

        let gutterMidpoints: [(Int, Int)] = [
            (415, 318),
            (609, 318),
            (318, 415),
            (512, 609)
        ]

        for (x, y) in gutterMidpoints {
            let px = tinted.pixel(x: x, y: y)
            XCTAssertEqual(px, RGBPixel(r: 0, g: 0, b: 0), "Expected pure #000000 gutter midpoint at (\(x), \(y)), got \(px)")
        }

        for y in stride(from: 0, to: tinted.height, by: 32) {
            for x in stride(from: 0, to: tinted.width, by: 32) {
                let px = tinted.pixel(x: x, y: y)
                XCTAssertTrue(
                    px.r == px.g && px.g == px.b,
                    "Expected pure achromatic grayscale at (\(x), \(y)), got \(px)"
                )
            }
        }

        let activeCells: [(Int, Int)] = [
            (318, 318),
            (512, 512),
            (318, 706),
            (706, 706)
        ]

        for (x, y) in activeCells {
            let luma = tinted.pixel(x: x, y: y).luminance
            XCTAssertGreaterThan(
                luma,
                210.0,
                "Expected Tinted active matrix cell at (\(x), \(y)) luminance (\(luma)) > 210.0"
            )
        }

        let cursorLuma = tinted.pixel(x: 706, y: 706).luminance
        let bottomChevronLuma = tinted.pixel(x: 318, y: 706).luminance
        XCTAssertGreaterThan(
            cursorLuma,
            bottomChevronLuma,
            "Expected Tinted cursor cell (706, 706) (\(cursorLuma)) to be brighter than chevron cell (318, 706) (\(bottomChevronLuma))"
        )

        let inactiveCells: [(Int, Int)] = [
            (512, 318),
            (706, 318),
            (318, 512),
            (706, 512),
            (512, 706)
        ]

        for (x, y) in inactiveCells {
            let luma = tinted.pixel(x: x, y: y).luminance
            XCTAssertTrue(
                (35.0...65.0).contains(luma),
                "Expected Tinted inactive matrix cell at (\(x), \(y)) luminance (\(luma)) in 35.0...65.0"
            )
        }
    }

    func testAmberMatrixGridSymmetryAndChromaticity() throws {
        let tinted = try loadPNG(named: "AppIcon-1024-Tinted.png")
        let light = try loadPNG(named: "AppIcon-1024.png")
        let dark = try loadPNG(named: "AppIcon-1024-Dark.png")

        let cardinalDirections: [(Int, Int)] = [
            (-1, 0),
            (1, 0),
            (0, -1),
            (0, 1)
        ]

        var reaches: [Int] = []
        for (dx, dy) in cardinalDirections {
            var reach = 0
            while true {
                let nx = 512 + dx * (reach + 1)
                let ny = 512 + dy * (reach + 1)
                guard nx >= 0, nx < tinted.width, ny >= 0, ny < tinted.height else { break }
                if tinted.pixel(x: nx, y: ny).luminance > 128.0 {
                    reach += 1
                } else {
                    break
                }
            }
            XCTAssertTrue(
                (73...75).contains(reach),
                "Expected center tile reach along (\(dx), \(dy)) (\(reach)) to be in 73...75"
            )
            reaches.append(reach)
        }

        if let minReach = reaches.min(), let maxReach = reaches.max() {
            XCTAssertLessThanOrEqual(
                maxReach - minReach,
                1,
                "Expected 4-way cardinal reaches \(reaches) around (512, 512) to agree within <= 1 pixel"
            )
        }

        let activeCells: [(Int, Int)] = [
            (318, 318),
            (512, 512),
            (318, 706),
            (706, 706)
        ]

        let inactiveCells: [(Int, Int)] = [
            (512, 318),
            (706, 318),
            (318, 512),
            (706, 512),
            (512, 706)
        ]

        for (variantName, image) in [("Light", light), ("Dark", dark)] {
            for (x, y) in activeCells {
                let px = image.pixel(x: x, y: y)
                XCTAssertGreaterThan(
                    px.r,
                    220,
                    "Expected \(variantName) active cell at (\(x), \(y)) red (\(px.r)) > 220"
                )
                XCTAssertGreaterThan(
                    px.r,
                    px.g,
                    "Expected \(variantName) active cell at (\(x), \(y)) red (\(px.r)) > green (\(px.g))"
                )
                XCTAssertGreaterThan(
                    px.g,
                    px.b,
                    "Expected \(variantName) active cell at (\(x), \(y)) green (\(px.g)) > blue (\(px.b))"
                )
            }

            for (x, y) in inactiveCells {
                let px = image.pixel(x: x, y: y)
                XCTAssertGreaterThanOrEqual(
                    px.b,
                    px.r,
                    "Expected \(variantName) inactive cool-slate cell at (\(x), \(y)) blue (\(px.b)) >= red (\(px.r))"
                )
                let luma = px.luminance
                XCTAssertTrue(
                    (15.0...55.0).contains(luma),
                    "Expected \(variantName) inactive cell at (\(x), \(y)) luminance (\(luma)) in 15.0...55.0"
                )
            }
        }
    }
}
