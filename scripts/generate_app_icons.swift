#!/usr/bin/env swift

import CoreGraphics
import Dispatch
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Deterministic SplitMix64 & 64x64 Periodic Blue-Noise Field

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
        for i in 0..<kernel.count { kernel[i] /= kSum }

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

    @inline(__always)
    static func + (a: Vec3, b: Vec3) -> Vec3 {
        Vec3(r: a.r + b.r, g: a.g + b.g, b: a.b + b.b)
    }

    @inline(__always)
    static func * (a: Vec3, s: Float) -> Vec3 {
        Vec3(r: a.r * s, g: a.g * s, b: a.b * s)
    }

    @inline(__always)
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

@inline(__always)
private func sdSegment(_ px: Float, _ py: Float, _ ax: Float, _ ay: Float, _ bx: Float, _ by: Float) -> Float {
    let pax = px - ax
    let pay = py - ay
    let bax = bx - ax
    let bay = by - ay
    let h = clamp((pax * bax + pay * bay) / max(1e-6, bax * bax + bay * bay), 0, 1)
    return hypot(pax - bax * h, pay - bay * h)
}

// MARK: - Phosphor Radar Scope Procedural Shader

private enum IconAppearanceVariant {
    case light
    case dark
    case tinted
}

private let sweepAngle: Float = -0.68
private let sweepEndX: Float = cos(sweepAngle) * 0.61
private let sweepEndY: Float = sin(sweepAngle) * 0.61
private let rangeRings: (Float, Float, Float) = (0.22, 0.42, 0.60)
private let radarNodes: [(Float, Float, Float)] = [
    (0.24, -0.19, 0.040),
    (-0.27, -0.14, 0.028),
    (0.10, 0.31, 0.030)
]

@inline(__always)
private func evalRadarSample(nx: Float, ny: Float, variant: IconAppearanceVariant) -> Vec3 {
    let r = hypot(nx, ny)

    // 1. Canvas background outside the circular bezel
    var col: Vec3
    switch variant {
    case .light:
        let bgTop = hex(0x171D26)
        let bgBot = hex(0x0E121A)
        col = Vec3.mix(bgTop, bgBot, clamp((ny + 1.0) * 0.5, 0, 1))
        let subtleSheen = clamp((-nx * 0.45 - ny * 0.65) * 0.050, -0.014, 0.045)
        col = col + Vec3(r: subtleSheen, g: subtleSheen, b: subtleSheen * 1.08)
        let bezelShadow = (1.0 - smoothstep(0.718, 0.755, r)) * smoothstep(0.700, 0.724, r)
        col = col * (1.0 - bezelShadow * 0.26)
    case .dark:
        let bgTop = hex(0x0A0D12)
        let bgBot = hex(0x050609)
        col = Vec3.mix(bgTop, bgBot, clamp((ny + 1.0) * 0.5, 0, 1))
        let subtleSheen = clamp((-nx * 0.45 - ny * 0.65) * 0.025, -0.010, 0.025)
        col = col + Vec3(r: subtleSheen, g: subtleSheen, b: subtleSheen * 1.05)
    case .tinted:
        if r >= 0.728 {
            return .zero
        }
        col = .zero
    }

    let bezelDark: Vec3
    let bezelLight: Vec3
    let amberDeep: Vec3
    let amber: Vec3
    let goldHot: Vec3
    let scopeBg: Vec3

    switch variant {
    case .light:
        bezelDark = hex(0x0E1219)
        bezelLight = hex(0x3A4354)
        amberDeep = hex(0xC25400)
        amber = hex(0xFF9F0A)
        goldHot = hex(0xFFEBA8)
        scopeBg = hex(0x080A0D)
    case .dark:
        bezelDark = hex(0x090B10)
        bezelLight = hex(0x282F3D)
        amberDeep = hex(0xCC5800)
        amber = hex(0xFFA61A)
        goldHot = hex(0xFFF0BA)
        scopeBg = hex(0x05070A)
    case .tinted:
        bezelDark = hex(0x262626)
        bezelLight = hex(0x8A8A8A)
        amberDeep = hex(0x787878)
        amber = hex(0xD4D4D4)
        goldHot = hex(0xFFFFFF)
        scopeBg = hex(0x070707)
    }

    // 2. Machined outer bezel (r <= 0.720)
    let bezelOuter = 1.0 - smoothstep(0.7188, 0.7204, r)
    if bezelOuter > 0 {
        let bezelGrad = clamp(-nx * 0.45 - ny * 0.75 + 0.5, 0, 1)
        var bezelCol = Vec3.mix(bezelDark, bezelLight, bezelGrad)
        let outerRim = (1.0 - smoothstep(0.710, 0.719, r)) * smoothstep(0.701, 0.710, r)
        bezelCol = Vec3.mix(bezelCol, Vec3.mix(bezelLight, goldHot, 0.35), outerRim * bezelGrad * 0.55)
        col = Vec3.mix(col, bezelCol, bezelOuter)
    }

    // 3. Inner brass / specular accent ring (r = 0.642..0.666)
    let innerRim = (1.0 - smoothstep(0.661, 0.666, r)) * smoothstep(0.642, 0.648, r)
    if innerRim > 0 {
        let rimTone = Vec3.mix(amberDeep, goldHot, clamp(-ny * 0.6 - nx * 0.25 + 0.52, 0, 1))
        col = Vec3.mix(col, rimTone, innerRim * (variant == .tinted ? 0.85 : 0.72))
    }

    // 4. Curved CRT radar scope interior (r <= 0.648)
    let inScope = 1.0 - smoothstep(0.644, 0.649, r)
    if inScope > 0 {
        var sc = scopeBg + amberDeep * (exp(-r * r * 4.0) * (variant == .tinted ? 0.10 : 0.20))

        let ang = atan2(ny, nx)
        var delta = sweepAngle - ang
        while delta < 0 { delta += 2.0 * Float.pi }
        while delta >= 2.0 * Float.pi { delta -= 2.0 * Float.pi }

        let arcSpan: Float = 1.55
        if delta < arcSpan && r < 0.62 {
            let trail = pow(1.0 - delta / arcSpan, 2.2)
            let radialFade = smoothstep(0.63, 0.52, r) * smoothstep(0.02, 0.10, r)
            sc = sc + Vec3.mix(amberDeep, amber, trail) * (trail * radialFade * (variant == .tinted ? 0.44 : 0.58))
        }

        // 3 concentric range rings (0.22, 0.42, 0.60)
        let ringBlend: Float = (variant == .tinted) ? 0.34 : 0.27
        let ring0 = 1.0 - smoothstep(0.0025, 0.0065, abs(r - rangeRings.0))
        let ring1 = 1.0 - smoothstep(0.0025, 0.0065, abs(r - rangeRings.1))
        let ring2 = 1.0 - smoothstep(0.0025, 0.0065, abs(r - rangeRings.2))
        sc = Vec3.mix(sc, amber, max(ring0, max(ring1, ring2)) * ringBlend)

        // 12 precision 30-degree watchmaker azimuth ticks
        if r > 0.568 && r < 0.600 {
            let sector = Float.pi / 6.0
            let nearest = round(ang / sector) * sector
            let arcDist = abs(ang - nearest) * r
            let tickMask = 1.0 - smoothstep(0.0025, 0.006, arcDist)
            sc = Vec3.mix(sc, amber, tickMask * (variant == .tinted ? 0.42 : 0.35))
        }

        // Crosshair axes
        let crossD = min(abs(nx), abs(ny))
        if r < 0.61 && r > 0.08 {
            let crossMask = 1.0 - smoothstep(0.002, 0.0055, crossD)
            sc = Vec3.mix(sc, amber, crossMask * (variant == .tinted ? 0.24 : 0.19))
        }

        // Blazing radar sweep beam (-0.68 rad)
        let beamD = sdSegment(nx, ny, 0, 0, sweepEndX, sweepEndY)
        let beamGlow = exp(-beamD * 36.0) * (variant == .tinted ? 0.42 : 0.55)
        let beamCore = 1.0 - smoothstep(0.0065, 0.0115, beamD)
        sc = sc + amber * beamGlow
        sc = Vec3.mix(sc, goldHot, beamCore * 0.96)

        // Central command core
        let centerGlow = exp(-r * 22.0) * (variant == .tinted ? 0.50 : 0.65)
        let centerCore = 1.0 - smoothstep(0.036, 0.043, r)
        sc = sc + amber * centerGlow
        sc = Vec3.mix(sc, goldHot, centerCore)

        // 3 orbiting remote agent / server pips
        for (px, py, pr) in radarNodes {
            let nd = hypot(nx - px, ny - py)
            let nHalo = exp(-nd * 22.0) * (variant == .tinted ? 0.52 : 0.70)
            let nRing = 1.0 - smoothstep(0.003, 0.007, abs(nd - pr * 1.9))
            let nCore = 1.0 - smoothstep(pr - 0.004, pr + 0.004, nd)
            sc = sc + amber * nHalo
            sc = Vec3.mix(sc, amber, nRing * (variant == .tinted ? 0.60 : 0.50))
            sc = Vec3.mix(sc, goldHot, nCore)
        }

        // Curved CRT glass dome specular reflection
        let specDist = hypot(nx + 0.20, ny + 0.26)
        let glassSpec = smoothstep(0.55, 0.15, specDist) * smoothstep(0.15, -0.35, ny) * (variant == .tinted ? 0.07 : 0.09)
        let specTint: Float = (variant == .tinted) ? 1.0 : 1.05
        sc = sc + Vec3(r: glassSpec, g: glassSpec, b: glassSpec * specTint)

        // Recessed inner bezel shadow
        let edgeShadow = smoothstep(0.54, 0.648, r)
        sc = sc * (1.0 - edgeShadow * 0.45)

        col = Vec3.mix(col, sc, inScope)
    }

    if variant == .tinted {
        let gray = clamp(0.2126 * col.r + 0.7152 * col.g + 0.0722 * col.b, 0, 1)
        return Vec3(r: gray, g: gray, b: gray)
    }
    return Vec3(r: clamp(col.r, 0, 1), g: clamp(col.g, 0, 1), b: clamp(col.b, 0, 1))
}

// MARK: - 4x4 Supersampled Rasterizer & 24-Bit Opaque RGB PNG Encoder

private func writeOpaqueRGBPNG(rgbBytes: [UInt8], width: Int, height: Int, to url: URL) throws {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let data = Data(rgbBytes) as CFData
    guard let provider = CGDataProvider(data: data) else {
        throw NSError(domain: "IconGenerator", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGDataProvider"])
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
        throw NSError(domain: "IconGenerator", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create 24-bit RGB CGImage"])
    }

    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "IconGenerator", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination at \(url.path)"])
    }
    let props: [CFString: Any] = [
        kCGImagePropertyDPIWidth: 144,
        kCGImagePropertyDPIHeight: 144
    ]
    CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "IconGenerator", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG at \(url.path)"])
    }
}

private func renderVariant(
    _ variant: IconAppearanceVariant,
    width: Int,
    height: Int,
    blueNoise: BlueNoiseTile
) -> [UInt8] {
    // 4x4 subpixel supersampling grid on both axes (16 taps per pixel), centered on (512, 512)
    let subOffsets: [Float] = [-0.375, -0.125, 0.125, 0.375]
    let invTapCount: Float = 1.0 / 16.0
    let halfW: Float = Float(width) * 0.5
    let halfH: Float = Float(height) * 0.5
    let invHalfW: Float = 1.0 / halfW
    let invHalfH: Float = 1.0 / halfH

    var outBytes = [UInt8](repeating: 0, count: width * height * 3)
    outBytes.withUnsafeMutableBufferPointer { buf in
        let basePtr = buf.baseAddress!
        DispatchQueue.concurrentPerform(iterations: height) { y in
            let rowBase = y * width * 3
            for x in 0..<width {
                let base = rowBase + x * 3

                if variant == .tinted {
                    // Fast conservative outer pure-black guard when entire pixel footprint is >= 0.728
                    let cx = (Float(x) - halfW) * invHalfW
                    let cy = (Float(y) - halfH) * invHalfH
                    if hypot(cx, cy) >= 0.732 {
                        basePtr[base] = 0
                        basePtr[base + 1] = 0
                        basePtr[base + 2] = 0
                        continue
                    }
                }

                var acc = Vec3.zero
                for oy in subOffsets {
                    let ny = (Float(y) - halfH + oy) * invHalfH
                    for ox in subOffsets {
                        let nx = (Float(x) - halfW + ox) * invHalfW
                        acc = acc + evalRadarSample(nx: nx, ny: ny, variant: variant)
                    }
                }

                let c = acc * invTapCount
                let sr = c.r * 255.0
                let sg = c.g * 255.0
                let sb = c.b * 255.0
                let luma255 = 0.2126 * sr + 0.7152 * sg + 0.0722 * sb

                if luma255 <= 0.0 && sr <= 0.0 && sg <= 0.0 && sb <= 0.0 {
                    basePtr[base] = 0
                    basePtr[base + 1] = 0
                    basePtr[base + 2] = 0
                    continue
                }

                let dither = blueNoise.tpdfDither(x: x, y: y, v255: luma255)
                if variant == .tinted {
                    let q = UInt8(min(255, max(0, Int((luma255 + dither).rounded()))))
                    basePtr[base] = q
                    basePtr[base + 1] = q
                    basePtr[base + 2] = q
                } else {
                    basePtr[base] = UInt8(min(255, max(0, Int((sr + dither).rounded()))))
                    basePtr[base + 1] = UInt8(min(255, max(0, Int((sg + dither).rounded()))))
                    basePtr[base + 2] = UInt8(min(255, max(0, Int((sb + dither).rounded()))))
                }
            }
        }
    }
    return outBytes
}

// MARK: - Main Entrypoint

private func main() throws {
    let scriptURL = URL(fileURLWithPath: #filePath).standardizedFileURL
    let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
    let iconsetDir = repoRoot.appendingPathComponent("App/Resources/Assets.xcassets/AppIcon.appiconset")

    let width = 1024
    let height = 1024

    print("Generating 64x64 deterministic blue-noise tile...")
    let blueNoise = BlueNoiseTile()

    let targets: [(IconAppearanceVariant, String)] = [
        (.light, "AppIcon-1024.png"),
        (.dark, "AppIcon-1024-Dark.png"),
        (.tinted, "AppIcon-1024-Tinted.png")
    ]

    for (variant, filename) in targets {
        let outURL = iconsetDir.appendingPathComponent(filename)
        print("Rendering 4x4 supersampled Phosphor Radar Scope \(filename)...")
        let bytes = renderVariant(variant, width: width, height: height, blueNoise: blueNoise)
        try writeOpaqueRGBPNG(rgbBytes: bytes, width: width, height: height, to: outURL)
    }

    print("Successfully generated all 3 opaque 1024x1024 Phosphor Radar Scope AppIcon variants.")
}

try main()
