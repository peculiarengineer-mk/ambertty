#!/usr/bin/env swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Deterministic PRNG & 64x64 Void-and-Cluster Blue-Noise TPDF Dither

private struct SplitMix64 {
    var state: UInt64

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextFloat01() -> Float {
        Float(nextUInt64() >> 40) / Float(1 << 24)
    }
}

private struct BlueNoiseTile {
    static let size = 64
    let values: [Float]

    init(seed: UInt64 = 0x414D_4245_5254_5459) {
        let n = Self.size
        let count = n * n
        var rng = SplitMix64(state: seed)
        var field = (0..<count).map { _ in rng.nextFloat01() }
        let radius = 4
        let sigma: Float = 1.5
        var kernel = [Float](repeating: 0, count: 2 * radius + 1)
        var kSum: Float = 0
        for i in -radius...radius {
            let w = exp(-Float(i * i) / (2.0 * sigma * sigma))
            kernel[i + radius] = w
            kSum += w
        }
        for i in 0..<kernel.count {
            kernel[i] /= kSum
        }

        var temp = [Float](repeating: 0, count: count)
        var lowPass = [Float](repeating: 0, count: count)
        var indices = Array(0..<count)
        for _ in 0..<14 {
            for y in 0..<n {
                let rowOffset = y * n
                for x in 0..<n {
                    var acc: Float = 0
                    for k in -radius...radius {
                        let sx = (x + k + n) & (n - 1)
                        acc += field[rowOffset + sx] * kernel[k + radius]
                    }
                    temp[rowOffset + x] = acc
                }
            }
            for y in 0..<n {
                for x in 0..<n {
                    var acc: Float = 0
                    for k in -radius...radius {
                        let sy = (y + k + n) & (n - 1)
                        acc += temp[sy * n + x] * kernel[k + radius]
                    }
                    lowPass[y * n + x] = acc
                }
            }
            for i in 0..<count {
                field[i] -= lowPass[i]
            }
            indices.sort { field[$0] < field[$1] }
            for (rank, idx) in indices.enumerated() {
                field[idx] = (Float(rank) + 0.5) / Float(count)
            }
        }
        self.values = field
    }

    @inline(__always)
    func sample(x: Int, y: Int) -> Float {
        let mask = Self.size - 1
        return values[((y & mask) * Self.size) + (x & mask)]
    }

    @inline(__always)
    func tpdfDither(x: Int, y: Int, v255: Float) -> Float {
        let u1 = sample(x: x, y: y)
        let u2 = sample(x: x + 29, y: y + 37)
        let d1 = 0.5 * (u1 + u2 - 1.0)
        let d2 = u1 - u2
        let edgeScale = min(1.0, max(0.0, min(v255, 255.0 - v255)))
        return d1 * (1.0 - edgeScale) + d2 * edgeScale
    }
}

// MARK: - Math & Color Primitives

@inline(__always)
private func clamp(_ x: Float, _ a: Float, _ b: Float) -> Float {
    min(max(x, a), b)
}

@inline(__always)
private func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = clamp((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)
}

private struct Vec3 {
    var r: Float
    var g: Float
    var b: Float

    static let zero = Vec3(r: 0, g: 0, b: 0)

    static func + (a: Vec3, b: Vec3) -> Vec3 {
        Vec3(r: a.r + b.r, g: a.g + b.g, b: a.b + b.b)
    }

    static func * (a: Vec3, s: Float) -> Vec3 {
        Vec3(r: a.r * s, g: a.g * s, b: a.b * s)
    }

    static func mix(_ a: Vec3, _ b: Vec3, _ t: Float) -> Vec3 {
        let c = clamp(t, 0, 1)
        return Vec3(
            r: a.r + (b.r - a.r) * c,
            g: a.g + (b.g - a.g) * c,
            b: a.b + (b.b - a.b) * c
        )
    }
}

@inline(__always)
private func hex(_ v: UInt32) -> Vec3 {
    Vec3(
        r: Float((v >> 16) & 0xFF) / 255.0,
        g: Float((v >> 8) & 0xFF) / 255.0,
        b: Float(v & 0xFF) / 255.0
    )
}

// MARK: - Amber 3x3 Matrix Specification (1024x1024)

private let canvasWidth = 1024
private let canvasHeight = 1024

// Exact 3x3 Swiss Grid: cellSize = 148, gap = 46, totalSpan = 536, origin = 244, cornerRadius = 36
private let cellSize: Float = 148.0
private let cellHalf: Float = 74.0
private let cornerRadius: Float = 36.0
private let cellCenters: [Float] = [318.0, 512.0, 706.0]

private enum Variant {
    case light
    case dark
    case tinted
}

private enum CellRole {
    case activeChevron
    case activeCursor
    case inactive
}

@inline(__always)
private func roleForCell(col: Int, row: Int) -> CellRole {
    if (col == 0 && row == 0) || (col == 1 && row == 1) || (col == 0 && row == 2) {
        return .activeChevron
    }
    if col == 2 && row == 2 {
        return .activeCursor
    }
    return .inactive
}

@inline(__always)
private func sdRoundedSquare(px: Float, py: Float, cx: Float, cy: Float, half: Float, radius: Float) -> Float {
    let qx = abs(px - cx) - (half - radius)
    let qy = abs(py - cy) - (half - radius)
    return hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - radius
}

@inline(__always)
private func evalMatrixSample(px: Float, py: Float, variant: Variant) -> Vec3 {
    let ty = clamp(py / Float(canvasHeight), 0, 1)

    let bg: Vec3
    switch variant {
    case .light:
        bg = Vec3.mix(hex(0x171B23), hex(0x0E1117), ty)
    case .dark:
        bg = Vec3.mix(hex(0x0A0C10), hex(0x050609), ty)
    case .tinted:
        bg = .zero
    }

    if px < 241.0 || px > 783.0 || py < 241.0 || py > 783.0 {
        return bg
    }

    let col: Int = (px < 415.0) ? 0 : ((px < 609.0) ? 1 : 2)
    let row: Int = (py < 415.0) ? 0 : ((py < 609.0) ? 1 : 2)
    let cx = cellCenters[col]
    let cy = cellCenters[row]

    let d = sdRoundedSquare(px: px, py: py, cx: cx, cy: cy, half: cellHalf, radius: cornerRadius)
    if d >= 0.6 {
        return bg
    }

    let cov = 1.0 - smoothstep(-0.45, 0.45, d)
    let localT = clamp((py - (cy - cellHalf)) / cellSize, 0, 1)
    let role = roleForCell(col: col, row: row)

    let tileCol: Vec3
    switch variant {
    case .light:
        switch role {
        case .activeCursor:
            tileCol = Vec3.mix(hex(0xFFC857), hex(0xF59E0B), localT)
        case .activeChevron:
            tileCol = Vec3.mix(hex(0xF59E0B), hex(0xD97706), localT)
        case .inactive:
            tileCol = Vec3.mix(hex(0x252B37), hex(0x202530), localT)
        }
    case .dark:
        switch role {
        case .activeCursor:
            tileCol = Vec3.mix(hex(0xFFCE63), hex(0xF59E0B), localT)
        case .activeChevron:
            tileCol = Vec3.mix(hex(0xFFA818), hex(0xDE7A06), localT)
        case .inactive:
            tileCol = Vec3.mix(hex(0x181C24), hex(0x141820), localT)
        }
    case .tinted:
        switch role {
        case .activeCursor:
            tileCol = Vec3.mix(hex(0xFFFFFF), hex(0xEAEAEA), localT)
        case .activeChevron:
            tileCol = Vec3.mix(hex(0xEDEDED), hex(0xD2D2D2), localT)
        case .inactive:
            tileCol = Vec3.mix(hex(0x383838), hex(0x2C2C2C), localT)
        }
    }

    return Vec3.mix(bg, tileCol, cov)
}

// MARK: - 4x4 Supersampled Rendering & 24-Bit Opaque sRGB PNG Encoding

private func writeOpaqueRGBPNG(rgbBytes: [UInt8], width: Int, height: Int, to url: URL) throws {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let data = Data(rgbBytes) as CFData
    guard let provider = CGDataProvider(data: data) else {
        throw NSError(
            domain: "IconGenerator",
            code: 1,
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
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Failed to create 24-bit opaque RGB CGImage"]
        )
    }

    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(
            domain: "IconGenerator",
            code: 3,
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
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG at \(url.path)"]
        )
    }
}

private func renderVariant(_ variant: Variant, blueNoise: BlueNoiseTile, to url: URL) throws {
    let sub: [Float] = [-0.375, -0.125, 0.125, 0.375]
    var outBytes = [UInt8](repeating: 0, count: canvasWidth * canvasHeight * 3)

    for y in 0..<canvasHeight {
        for x in 0..<canvasWidth {
            let base = (y * canvasWidth + x) * 3
            if variant == .tinted && (x < 241 || x > 783 || y < 241 || y > 783) {
                outBytes[base] = 0
                outBytes[base + 1] = 0
                outBytes[base + 2] = 0
                continue
            }

            var acc = Vec3.zero
            for oy in sub {
                let py = Float(y) + 0.5 + oy
                for ox in sub {
                    let px = Float(x) + 0.5 + ox
                    acc = acc + evalMatrixSample(px: px, py: py, variant: variant)
                }
            }

            let c = acc * (1.0 / 16.0)
            let sr = c.r * 255.0
            let sg = c.g * 255.0
            let sb = c.b * 255.0
            let luma255 = 0.2126 * sr + 0.7152 * sg + 0.0722 * sb

            if luma255 <= 0.0 && sr <= 0.0 && sg <= 0.0 && sb <= 0.0 {
                outBytes[base] = 0
                outBytes[base + 1] = 0
                outBytes[base + 2] = 0
                continue
            }

            let dither = blueNoise.tpdfDither(x: x, y: y, v255: luma255)
            if variant == .tinted {
                let q = UInt8(min(255, max(0, Int((luma255 + dither).rounded()))))
                outBytes[base] = q
                outBytes[base + 1] = q
                outBytes[base + 2] = q
            } else {
                outBytes[base] = UInt8(min(255, max(0, Int((sr + dither).rounded()))))
                outBytes[base + 1] = UInt8(min(255, max(0, Int((sg + dither).rounded()))))
                outBytes[base + 2] = UInt8(min(255, max(0, Int((sb + dither).rounded()))))
            }
        }
    }

    try writeOpaqueRGBPNG(rgbBytes: outBytes, width: canvasWidth, height: canvasHeight, to: url)
}

private func main() throws {
    let scriptURL = URL(fileURLWithPath: #filePath).standardizedFileURL
    let scriptsDir = scriptURL.deletingLastPathComponent()
    let repoRoot = scriptsDir.deletingLastPathComponent()
    let iconsetDir = repoRoot.appendingPathComponent("App/Resources/Assets.xcassets/AppIcon.appiconset")

    let blueNoise = BlueNoiseTile()
    let variants: [(Variant, String)] = [
        (.light, "AppIcon-1024.png"),
        (.dark, "AppIcon-1024-Dark.png"),
        (.tinted, "AppIcon-1024-Tinted.png")
    ]

    for (variant, filename) in variants {
        let outURL = iconsetDir.appendingPathComponent(filename)
        print("Rendering 24-bit opaque sRGB \(filename)...")
        try renderVariant(variant, blueNoise: blueNoise, to: outURL)
    }

    print("Successfully rendered all 3 opaque 1024x1024 Amber 3x3 Matrix AppIcon variants.")
}

try main()
