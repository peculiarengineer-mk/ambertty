#!/usr/bin/env swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Math & Image Processing Helpers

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

private func morphDilate(_ srcMask: [Bool], width: Int, height: Int, radius: Int) -> [Bool] {
    var horiz = [Int](repeating: 0, count: width * height)
    for y in 0..<height {
        var run = 0
        for x in 0..<width {
            if srcMask[y * width + x] {
                run = radius + 1
            } else if run > 0 {
                run -= 1
            }
            if run > 0 {
                horiz[y * width + x] = 1
            }
        }
        run = 0
        for x in stride(from: width - 1, through: 0, by: -1) {
            if srcMask[y * width + x] {
                run = radius + 1
            } else if run > 0 {
                run -= 1
            }
            if run > 0 {
                horiz[y * width + x] = 1
            }
        }
    }

    var out = [Bool](repeating: false, count: width * height)
    for x in 0..<width {
        var run = 0
        for y in 0..<height {
            if horiz[y * width + x] == 1 {
                run = radius + 1
            } else if run > 0 {
                run -= 1
            }
            if run > 0 {
                out[y * width + x] = true
            }
        }
        run = 0
        for y in stride(from: height - 1, through: 0, by: -1) {
            if horiz[y * width + x] == 1 {
                run = radius + 1
            } else if run > 0 {
                run -= 1
            }
            if run > 0 {
                out[y * width + x] = true
            }
        }
    }
    return out
}

private func morphErode(_ srcMask: [Bool], width: Int, height: Int, radius: Int) -> [Bool] {
    let inverted = srcMask.map { !$0 }
    let dilated = morphDilate(inverted, width: width, height: height, radius: radius)
    return dilated.map { !$0 }
}

private func boxBlur(_ field: [Float], width: Int, height: Int, radius: Int) -> [Float] {
    let scale = 1.0 / Float(2 * radius + 1)
    var temp = [Float](repeating: 0, count: width * height)
    for y in 0..<height {
        var acc: Float = 0
        for k in -radius...radius {
            acc += field[y * width + min(width - 1, max(0, k))]
        }
        for x in 0..<width {
            temp[y * width + x] = acc * scale
            let xOut = min(width - 1, max(0, x - radius))
            let xIn = min(width - 1, max(0, x + radius + 1))
            acc += field[y * width + xIn] - field[y * width + xOut]
        }
    }

    var out = [Float](repeating: 0, count: width * height)
    for x in 0..<width {
        var acc: Float = 0
        for k in -radius...radius {
            acc += temp[min(height - 1, max(0, k)) * width + x]
        }
        for y in 0..<height {
            out[y * width + x] = acc * scale
            let yOut = min(height - 1, max(0, y - radius))
            let yIn = min(height - 1, max(0, y + radius + 1))
            acc += temp[yIn * width + x] - temp[yOut * width + x]
        }
    }
    return out
}

// MARK: - Master Loading & 24-Bit Opaque sRGB PNG Encoding

private func loadMasterSamples(from url: URL, expectedWidth: Int, expectedHeight: Int) throws -> [RGBSample] {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
        throw NSError(
            domain: "IconGenerator",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Failed to decode gouache master PNG at \(url.path)"]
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
            userInfo: [NSLocalizedDescriptionKey: "Failed to create sRGB bitmap context for gouache master"]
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

// MARK: - Hand-Painted Gouache Retro Terminal Mastering Pipeline

private func buildTerminalSilhouetteMask(master: [RGBSample], width: Int, height: Int) -> [Float] {
    let pixelCount = width * height
    var isWarmCore = [Bool](repeating: false, count: pixelCount)
    for y in 24..<(height - 24) {
        for x in 24..<(width - 24) {
            let p = master[y * width + x]
            let warmth = p.r - p.b
            if warmth > 0.055 && p.r > 0.16 {
                isWarmCore[y * width + x] = true
            }
        }
    }

    // Close internal sable-ink line gaps (top vents, bezel contours, keycap grooves),
    // then flood-fill from the canvas border to isolate the exterior cold-press paper.
    let closed = morphErode(
        morphDilate(isWarmCore, width: width, height: height, radius: 18),
        width: width,
        height: height,
        radius: 16
    )

    var visitedOutside = [Bool](repeating: false, count: pixelCount)
    var queue = [Int]()
    queue.reserveCapacity(pixelCount / 2)

    for x in 0..<width {
        let top = x
        let bottom = (height - 1) * width + x
        visitedOutside[top] = true
        visitedOutside[bottom] = true
        queue.append(top)
        queue.append(bottom)
    }
    for y in 1..<(height - 1) {
        let left = y * width
        let right = y * width + (width - 1)
        visitedOutside[left] = true
        visitedOutside[right] = true
        queue.append(left)
        queue.append(right)
    }

    var head = 0
    while head < queue.count {
        let cur = queue[head]
        head += 1
        let cx = cur % width
        let cy = cur / width

        if cx > 0 {
            let n = cur - 1
            if !visitedOutside[n] && !closed[n] {
                visitedOutside[n] = true
                queue.append(n)
            }
        }
        if cx + 1 < width {
            let n = cur + 1
            if !visitedOutside[n] && !closed[n] {
                visitedOutside[n] = true
                queue.append(n)
            }
        }
        if cy > 0 {
            let n = cur - width
            if !visitedOutside[n] && !closed[n] {
                visitedOutside[n] = true
                queue.append(n)
            }
        }
        if cy + 1 < height {
            let n = cur + width
            if !visitedOutside[n] && !closed[n] {
                visitedOutside[n] = true
                queue.append(n)
            }
        }
    }

    var mask = [Float](repeating: 0, count: pixelCount)
    for i in 0..<pixelCount {
        mask[i] = visitedOutside[i] ? 0.0 : 1.0
    }
    mask = boxBlur(mask, width: width, height: height, radius: 2)
    mask = boxBlur(mask, width: width, height: height, radius: 2)
    return mask
}

private func main() throws {
    let scriptURL = URL(fileURLWithPath: #filePath).standardizedFileURL
    let scriptsDir = scriptURL.deletingLastPathComponent()
    let repoRoot = scriptsDir.deletingLastPathComponent()
    let masterURL = scriptsDir.appendingPathComponent("assets/AppIcon-GouacheMaster-1024.png")
    let iconsetDir = repoRoot.appendingPathComponent("App/Resources/Assets.xcassets/AppIcon.appiconset")

    let width = 1024
    let height = 1024
    let pixelCount = width * height

    print("Loading hand-painted gouache retro terminal master...")
    let master = try loadMasterSamples(from: masterURL, expectedWidth: width, expectedHeight: height)

    print("Building morphological silhouette mask for Dark and Tinted variants...")
    let terminalMask = buildTerminalSilhouetteMask(master: master, width: width, height: height)

    var lightBytes = [UInt8](repeating: 0, count: pixelCount * 3)
    var darkBytes = [UInt8](repeating: 0, count: pixelCount * 3)
    var tintedBytes = [UInt8](repeating: 0, count: pixelCount * 3)

    for y in 0..<height {
        for x in 0..<width {
            let i = y * width + x
            let p = master[i]
            let mask = terminalMask[i]
            let warmth = smoothstep(0.015, 0.110, p.r - p.b)
            let preserve = max(mask, warmth)

            // 1. Light: Full charcoal-slate cold-press paper texture + impasto gouache terminal
            lightBytes[i * 3 + 0] = UInt8(clamp(p.r * 255.0 + 0.5, 0, 255))
            lightBytes[i * 3 + 1] = UInt8(clamp(p.g * 255.0 + 0.5, 0, 255))
            lightBytes[i * 3 + 2] = UInt8(clamp(p.b * 255.0 + 0.5, 0, 255))

            // 2. Dark: Smoothly deepens cool charcoal paper ~0.34x into rich India-ink obsidian
            // while preserving paper tooth and 100% of warm gouache brushwork
            let paperDim: Float = 0.34 + 0.66 * preserve
            let isAmberScreen = smoothstep(0.18, 0.36, p.r - p.b) * mask
            let dr = clamp(p.r * paperDim + isAmberScreen * 0.035, 0, 1)
            let dg = clamp(p.g * paperDim + isAmberScreen * 0.018, 0, 1)
            let db = clamp(p.b * paperDim * (1.0 - 0.12 * (1.0 - preserve)), 0, 1)
            darkBytes[i * 3 + 0] = UInt8(clamp(dr * 255.0 + 0.5, 0, 255))
            darkBytes[i * 3 + 1] = UInt8(clamp(dg * 255.0 + 0.5, 0, 255))
            darkBytes[i * 3 + 2] = UInt8(clamp(db * 255.0 + 0.5, 0, 255))

            // 3. Tinted: Pure achromatic R == G == B gouache/ink etching over an exact #000000 perimeter
            let borderDist = min(min(x, width - 1 - x), min(y, height - 1 - y))
            let edgeGuard = smoothstep(38.0, 56.0, Float(borderDist))
            let m = mask * edgeGuard
            if m <= 0.002 {
                tintedBytes[i * 3 + 0] = 0
                tintedBytes[i * 3 + 1] = 0
                tintedBytes[i * 3 + 2] = 0
            } else {
                let rawLuma = 0.38 * p.r + 0.52 * p.g + 0.10 * p.b
                let etched = smoothstep(0.08, 0.88, rawLuma)
                let lifted = pow(etched, 0.82)
                let q = UInt8(clamp((lifted * m) * 255.0 + 0.5, 0, 255))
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

    print("Successfully mastered all 3 opaque 1024x1024 gouache retro terminal AppIcon variants.")
}

try main()
