#!/usr/bin/env swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Math & Color Helpers

@inline(__always)
private func clamp(_ x: Float, _ a: Float, _ b: Float) -> Float {
    min(max(x, a), b)
}

@inline(__always)
private func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = clamp((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)
}

private struct RGBSample {
    var r: Float
    var g: Float
    var b: Float
}

// MARK: - Master Loading & 24-Bit Opaque sRGB PNG Encoding

private func loadMasterSamples(from url: URL, expectedWidth: Int, expectedHeight: Int) throws -> [RGBSample] {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
        throw NSError(
            domain: "IconGenerator",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Failed to decode gouache CRT master PNG at \(url.path)"]
        )
    }

    guard cgImage.width == expectedWidth, cgImage.height == expectedHeight else {
        throw NSError(
            domain: "IconGenerator",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Expected \(expectedWidth)x\(expectedHeight) master, got \(cgImage.width)x\(cgImage.height)"]
        )
    }

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    var rgba = [UInt8](repeating: 0, count: expectedWidth * expectedHeight * 4)
    guard let context = CGContext(
        data: &rgba,
        width: expectedWidth,
        height: expectedHeight,
        bitsPerComponent: 8,
        bytesPerRow: expectedWidth * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else {
        throw NSError(
            domain: "IconGenerator",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "Failed to create sRGB bitmap context for gouache CRT master"]
        )
    }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: expectedWidth, height: expectedHeight))

    let pixelCount = expectedWidth * expectedHeight
    var samples = [RGBSample](repeating: RGBSample(r: 0, g: 0, b: 0), count: pixelCount)
    for i in 0..<pixelCount {
        samples[i] = RGBSample(
            r: Float(rgba[i * 4 + 0]) / 255.0,
            g: Float(rgba[i * 4 + 1]) / 255.0,
            b: Float(rgba[i * 4 + 2]) / 255.0
        )
    }
    return samples
}

private func writeOpaqueRGBPNG(rgbBytes: [UInt8], width: Int, height: Int, to url: URL) throws {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let data = Data(rgbBytes) as CFData
    guard let provider = CGDataProvider(data: data) else {
        throw NSError(
            domain: "IconGenerator",
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: "Failed to create CGDataProvider"]
        )
    }
    guard let cgImage = CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 24,
        bytesPerRow: width * 3,
        space: colorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    ) else {
        throw NSError(
            domain: "IconGenerator",
            code: 5,
            userInfo: [NSLocalizedDescriptionKey: "Failed to create 24-bit opaque RGB CGImage"]
        )
    }

    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(
            domain: "IconGenerator",
            code: 6,
            userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination at \(url.path)"]
        )
    }
    let props: [CFString: Any] = [
        kCGImagePropertyDPIWidth: 144,
        kCGImagePropertyDPIHeight: 144
    ]
    CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(
            domain: "IconGenerator",
            code: 7,
            userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG at \(url.path)"]
        )
    }
}

// MARK: - Hand-Painted Gouache Curved CRT Terminal Screen Mastering Pipeline

private func main() throws {
    let scriptURL = URL(fileURLWithPath: #filePath).standardizedFileURL
    let scriptsDir = scriptURL.deletingLastPathComponent()
    let repoRoot = scriptsDir.deletingLastPathComponent()
    let masterURL = scriptsDir.appendingPathComponent("assets/AppIcon-GouacheMaster-1024.png")
    let iconsetDir = repoRoot.appendingPathComponent("App/Resources/Assets.xcassets/AppIcon.appiconset")

    let width = 1024
    let height = 1024
    let pixelCount = width * height

    print("Loading hand-painted gouache curved CRT terminal screen master...")
    let master = try loadMasterSamples(from: masterURL, expectedWidth: width, expectedHeight: height)

    var lightBytes = [UInt8](repeating: 0, count: pixelCount * 3)
    var darkBytes = [UInt8](repeating: 0, count: pixelCount * 3)
    var tintedBytes = [UInt8](repeating: 0, count: pixelCount * 3)

    for y in 0..<height {
        let ny = (Float(y) + 0.5) / Float(height) * 2.0 - 1.0
        for x in 0..<width {
            let nx = (Float(x) + 0.5) / Float(width) * 2.0 - 1.0
            let i = y * width + x
            let p = master[i]
            let warmth = p.r - p.b

            // 1. Light: Hand-painted gouache curved CRT bezel and warm amber terminal screen
            lightBytes[i * 3 + 0] = UInt8(clamp(p.r * 255.0 + 0.5, 0, 255))
            lightBytes[i * 3 + 1] = UInt8(clamp(p.g * 255.0 + 0.5, 0, 255))
            lightBytes[i * 3 + 2] = UInt8(clamp(p.b * 255.0 + 0.5, 0, 255))

            // 2. Dark: Smoothly deepens cool blue-slate outer housing and dark indigo CRT glass (~0.34x)
            // while preserving dry-brush texture, warm ochre/amber strokes, and bright cream-white gouache highlights
            let pLuma = 0.2126 * p.r + 0.7152 * p.g + 0.0722 * p.b
            let inInnerScreenOrBezel = (nx > -0.84 && nx < 0.84 && ny > -0.84 && ny < 0.84) ? smoothstep(0.44, 0.68, pLuma) : Float(0.0)
            let warmPreserve = max(smoothstep(0.02, 0.22, warmth), inInnerScreenOrBezel)
            let coolScale: Float = 0.34 + 0.66 * warmPreserve
            let amberLift = smoothstep(0.28, 0.58, warmth)
            let floorBoost: Float = 0.014 * (1.0 - warmPreserve)
            let dr = clamp(p.r * coolScale + amberLift * 0.040 + floorBoost, 0, 1)
            let dg = clamp(p.g * coolScale + amberLift * 0.020 + floorBoost, 0, 1)
            let db = clamp(p.b * coolScale * (1.0 - 0.14 * (1.0 - warmPreserve)) + floorBoost, 0, 1)
            darkBytes[i * 3 + 0] = UInt8(clamp(dr * 255.0 + 0.5, 0, 255))
            darkBytes[i * 3 + 1] = UInt8(clamp(dg * 255.0 + 0.5, 0, 255))
            darkBytes[i * 3 + 2] = UInt8(clamp(db * 255.0 + 0.5, 0, 255))

            // 3. Tinted: Pure #000000 outside the inner recessed CRT bezel frame so all corners and outer
            // perimeter are exact (0, 0, 0), while the inner CRT bezel chamfer, dry-brush scanline stipples,
            // '>' prompt chevron, command bars, and block cursor render in pure achromatic grayscale
            let superR = pow(pow(abs(nx), 5.2) + pow(abs(ny), 5.2), 1.0 / 5.2)
            let borderDist = min(min(x, width - 1 - x), min(y, height - 1 - y))
            let outerMask = (1.0 - smoothstep(0.835, 0.875, superR)) * smoothstep(52.0, 68.0, Float(borderDist))

            if outerMask <= 0.002 {
                tintedBytes[i * 3 + 0] = 0
                tintedBytes[i * 3 + 1] = 0
                tintedBytes[i * 3 + 2] = 0
            } else {
                let baseLuma = 0.35 * p.r + 0.53 * p.g + 0.12 * p.b
                let warmSignal = clamp(warmth, 0, 1)
                let coolDamp = 0.24 + 0.76 * max(smoothstep(-0.01, 0.14, warmth), smoothstep(0.50, 0.74, baseLuma))
                var signal = baseLuma * coolDamp + warmSignal * 0.38
                signal = smoothstep(0.045, 0.84, signal)
                let q = UInt8(clamp(pow(signal, 0.86) * outerMask * 255.0 + 0.5, 0, 255))
                tintedBytes[i * 3 + 0] = q
                tintedBytes[i * 3 + 1] = q
                tintedBytes[i * 3 + 2] = q
            }
        }
    }

    let outputs: [(String, [UInt8])] = [
        ("AppIcon-1024.png", lightBytes),
        ("AppIcon-1024-Dark.png", darkBytes),
        ("AppIcon-1024-Tinted.png", tintedBytes)
    ]

    for (filename, bytes) in outputs {
        let outURL = iconsetDir.appendingPathComponent(filename)
        print("Writing 24-bit opaque sRGB \(filename)...")
        try writeOpaqueRGBPNG(rgbBytes: bytes, width: width, height: height, to: outURL)
    }

    print("Successfully mastered all 3 opaque 1024x1024 gouache curved CRT terminal screen AppIcon variants.")
}

try main()
