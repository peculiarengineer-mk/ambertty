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

        let outerHousingSamplePoints: [(Int, Int)] = [
            (20, 20),
            (1003, 20),
            (20, 1003),
            (1003, 1003),
            (512, 20),
            (20, 512),
            (1003, 512)
        ]

        for (x, y) in outerHousingSamplePoints {
            let lightLuma = light.pixel(x: x, y: y).luminance
            let darkLuma = dark.pixel(x: x, y: y).luminance
            XCTAssertGreaterThan(
                lightLuma,
                darkLuma + 10.0,
                "Expected Light outer CRT slate housing at (\(x), \(y)) (\(lightLuma)) to exceed Dark (\(darkLuma)) by > 10.0"
            )
            XCTAssertGreaterThan(
                darkLuma,
                2.0,
                "Dark outer CRT slate housing should preserve dry-brush grain without clipping to zero at (\(x), \(y))"
            )
        }
    }

    func testTintedIconHasPureBlackPerimeterAchromaticGrayscaleAndBrushedTerminalRows() throws {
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
            (512, 48),
            (512, 976),
            (48, 512),
            (976, 512)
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

        // Bright specular luminance (> 230.0) across all 7 hand-brushed terminal landmarks
        let terminalLandmarks: [(String, Int, Int)] = [
            ("prompt chevron", 242, 290),
            ("command bar", 480, 295),
            ("output row 1", 420, 392),
            ("output row 2", 400, 438),
            ("output row 3", 400, 480),
            ("output row 4", 380, 578),
            ("block cursor", 306, 650)
        ]

        for (label, x, y) in terminalLandmarks {
            let luma = tinted.pixel(x: x, y: y).luminance
            XCTAssertGreaterThan(
                luma,
                230.0,
                "Expected Tinted \(label) at (\(x), \(y)) luminance (\(luma)) > 230.0"
            )
        }

        // Deep CRT glass contrast (< 35.0) in the dark screen cavity
        let cavityLuma = tinted.pixel(x: 680, y: 500).luminance
        XCTAssertLessThan(
            cavityLuma,
            35.0,
            "Expected Tinted dark CRT screen cavity at (680, 500) luminance (\(cavityLuma)) < 35.0"
        )
    }

    func testLightAndDarkIconsFeatureWarmAmberCommandStrokesAndGouacheBrushTexture() throws {
        let light = try loadPNG(named: "AppIcon-1024.png")
        let dark = try loadPNG(named: "AppIcon-1024-Dark.png")

        let amberCommandLandmarks: [(String, Int, Int)] = [
            ("prompt chevron", 242, 290),
            ("command bar", 480, 295),
            ("output row 1", 420, 392),
            ("output row 2", 400, 438),
            ("output row 3", 400, 480),
            ("output row 4", 380, 578)
        ]

        for (variantName, image) in [("Light", light), ("Dark", dark)] {
            for (label, x, y) in amberCommandLandmarks {
                let px = image.pixel(x: x, y: y)
                XCTAssertGreaterThan(
                    px.r,
                    220,
                    "Expected \(variantName) \(label) at (\(x), \(y)) red channel (\(px.r)) > 220"
                )
                XCTAssertGreaterThan(
                    px.r,
                    px.g,
                    "Expected \(variantName) \(label) at (\(x), \(y)) red (\(px.r)) > green (\(px.g))"
                )
                XCTAssertGreaterThan(
                    px.g,
                    px.b,
                    "Expected \(variantName) \(label) at (\(x), \(y)) green (\(px.g)) > blue (\(px.b))"
                )
            }

            let cursorLuma = image.pixel(x: 306, y: 650).luminance
            XCTAssertGreaterThan(
                cursorLuma,
                210.0,
                "Expected \(variantName) cream-gold block cursor at (306, 650) luminance (\(cursorLuma)) > 210.0"
            )

            var luminances: [Double] = []
            luminances.reserveCapacity((760 - 220 + 1) * (680 - 240 + 1))

            for y in 240...680 {
                for x in 220...760 {
                    luminances.append(image.pixel(x: x, y: y).luminance)
                }
            }

            let count = Double(luminances.count)
            let meanLuma = luminances.reduce(0.0, +) / count
            let variance = luminances.reduce(0.0) { acc, l in
                let d = l - meanLuma
                return acc + d * d
            } / count
            let stdDev = sqrt(variance)

            XCTAssertGreaterThan(
                stdDev,
                8.0,
                "Expected \(variantName) CRT screen gouache brush/scanline luminance stdDev (\(stdDev)) > 8.0"
            )
        }
    }
}
