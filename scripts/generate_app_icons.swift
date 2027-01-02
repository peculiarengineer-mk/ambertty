#!/usr/bin/env swift

import Accelerate
import CoreGraphics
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

        // 1D periodic Gaussian weights (sigma = 1.5) for torus low-pass subtraction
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

        // Iterative high-pass + exact uniform rank equalization produces an
        // isotropic periodic blue-noise tile with an exact uniform [0, 1) CDF.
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
        // 1-LSB centered triangular noise [-0.5, +0.5) keeps pure 0.0 -> 0 and 255.0 -> 255 unbiased
        let d1 = 0.5 * (u1 + u2 - 1.0)
        // Full 2-LSB triangular PDF (-1.0, +1.0) eliminates both value and variance banding
        let d2 = u1 - u2
        let edgeScale = min(1.0, max(0.0, min(v255, 255.0 - v255)))
        return d1 * (1.0 - edgeScale) + d2 * edgeScale
    }
}

// MARK: - Color Space & Linear Light Primitives

private struct RGBf {
    var r: Float
    var g: Float
    var b: Float

    static let zero = RGBf(r: 0, g: 0, b: 0)

    static func fromHex(_ hex: UInt32) -> RGBf {
        let sr = Float((hex >> 16) & 0xFF) / 255.0
        let sg = Float((hex >> 8) & 0xFF) / 255.0
        let sb = Float(hex & 0xFF) / 255.0
        return RGBf(r: srgbToLinear(sr), g: srgbToLinear(sg), b: srgbToLinear(sb))
    }

    @inline(__always)
    static func lerp(_ a: RGBf, _ b: RGBf, _ t: Float) -> RGBf {
        let c = min(max(t, 0.0), 1.0)
        return RGBf(
            r: a.r + (b.r - a.r) * c,
            g: a.g + (b.g - a.g) * c,
            b: a.b + (b.b - a.b) * c
        )
    }

    @inline(__always)
    func adding(_ other: RGBf, scale: Float = 1.0) -> RGBf {
        RGBf(r: r + other.r * scale, g: g + other.g * scale, b: b + other.b * scale)
    }
}

@inline(__always)
private func srgbToLinear(_ c: Float) -> Float {
    if c <= 0.04045 { return c / 12.92 }
    return pow((c + 0.055) / 1.055, 2.4)
}

@inline(__always)
private func linearToSRGB(_ c: Float) -> Float {
    let clamped = min(max(c, 0.0), 1.0)
    if clamped <= 0.0031308 { return clamped * 12.92 }
    return 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
}

@inline(__always)
private func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
    let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
    return t * t * (3.0 - 2.0 * t)
}

// MARK: - Precision Vector SDF Geometry (`>_` + D4-Symmetric `✦`)

private struct SymmetricStarSDF {
    let cx: Float
    let cy: Float
    let rOuter: Float
    let waistCoord: Float
    // Monotonically decreasing u from rOuter down to waistCoord in canonical octant 0 <= v <= u
    let points: [SIMD2<Float>]

    init(cx: Float, cy: Float, rOuter: Float = 86.0, rTip: Float = 5.0, taperDegrees: Float = 11.0, waistCoord: Float = 21.6) {
        self.cx = cx
        self.cy = cy
        self.rOuter = rOuter
        self.waistCoord = waistCoord

        let rc = rOuter - rTip
        let phi = taperDegrees * (.pi / 180.0)
        let alpha = (.pi * 0.5) - phi

        // Tangency point P0 on right micro-tip circle and D4 mirror P3 on top micro-tip circle
        let p0 = SIMD2<Float>(rc + rTip * cos(alpha), rTip * sin(alpha))
        let p3 = SIMD2<Float>(p0.y, p0.x)
        let t0 = SIMD2<Float>(-cos(phi), sin(phi))
        let t3 = SIMD2<Float>(sin(phi), -cos(phi))

        // Solve symmetric cubic Bezier handle length L so B(0.5) lands directly on (waistCoord, waistCoord)
        let midEndpoints = 0.5 * (p0.x + p3.x)
        let midTangents = 0.375 * (t0.x + t3.x) // negative
        let handleLen = (waistCoord - midEndpoints) / midTangents

        let p1 = p0 + handleLen * t0
        let p2 = p3 + handleLen * t3

        var samples: [SIMD2<Float>] = []
        let arcSteps = 18
        for i in 0...arcSteps {
            let a = alpha * (Float(i) / Float(arcSteps))
            samples.append(SIMD2<Float>(rc + rTip * cos(a), rTip * sin(a)))
        }

        let bezierSteps = 64
        for i in 1...bezierSteps {
            let t = 0.5 * (Float(i) / Float(bezierSteps))
            let omt = 1.0 - t
            let b = (omt * omt * omt) * p0
                + (3.0 * omt * omt * t) * p1
                + (3.0 * omt * t * t) * p2
                + (t * t * t) * p3
            samples.append(b)
        }
        self.points = samples
    }

    func signedDistance(_ px: Float, _ py: Float) -> Float {
        let dx = abs(px - cx)
        let dy = abs(py - cy)
        let u = max(dx, dy)
        let v = min(dx, dy)

        // Fast far-field bounding check outside star bounding square
        if u > rOuter + 6.0 {
            return hypot(u - rOuter, v)
        }

        var minDistSq: Float = .greatestFiniteMagnitude
        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            let abx = b.x - a.x
            let aby = b.y - a.y
            let apx = u - a.x
            let apy = v - a.y
            let denom = abx * abx + aby * aby
            let t = denom > 1e-8 ? min(max((apx * abx + apy * aby) / denom, 0.0), 1.0) : 0.0
            let dxSeg = apx - t * abx
            let dySeg = apy - t * aby
            let dSq = dxSeg * dxSeg + dySeg * dySeg
            if dSq < minDistSq { minDistSq = dSq }
        }

        // Exact inside/outside sign via monotonic curve v_boundary(u) in canonical octant
        let isInside: Bool
        if u <= waistCoord {
            isInside = true
        } else if u > rOuter {
            isInside = false
        } else {
            // Binary search points where points[lo].x >= u >= points[hi].x
            var lo = 0
            var hi = points.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) >> 1
                if points[mid].x >= u {
                    lo = mid
                } else {
                    hi = mid
                }
            }
            let a = points[lo]
            let b = points[hi]
            let span = a.x - b.x
            let frac = span > 1e-7 ? (a.x - u) / span : 0.0
            let vBoundary = a.y + (b.y - a.y) * min(max(frac, 0.0), 1.0)
            isInside = (v <= vBoundary)
        }

        let dist = sqrt(minDistSq)
        return isInside ? -dist : dist
    }
}

private struct PromptGeometry {
    let star = SymmetricStarSDF(
        cx: 586.0,
        cy: 384.0,
        rOuter: 88.0,
        rTip: 5.2,
        taperDegrees: 17.5,
        waistCoord: 27.2
    )

    @inline(__always)
    func sdChevron(_ px: Float, _ py: Float) -> Float {
        let vx: Float = 490.0
        let vy: Float = 518.0
        let arm: Float = 148.0
        let r: Float = 38.0
        let rf: Float = 4.0
        let sqrt2: Float = 1.41421356
        let invSqrt2: Float = 0.70710678

        let u = px - vx
        let w = abs(py - vy)
        let ox = -(r + rf) * sqrt2

        if u - ox >= w && (u + w) <= 0.0 {
            let dInnerFillet = rf - hypot(u - ox, w)
            let dOuterPlane = (u + w) * invSqrt2 - r
            return max(dInnerFillet, dOuterPlane)
        }

        let dx = -arm
        let dy = arm
        let lenSq = dx * dx + dy * dy
        let proj = min(max((u * dx + w * dy) / lenSq, 0.0), 1.0)
        return hypot(u - proj * dx, w - proj * dy) - r
    }

    @inline(__always)
    func sdCursorBar(_ px: Float, _ py: Float) -> Float {
        // 236x72 horizontal capsule (corner radius 36) spanning x in [484, 720], y in [632, 704]
        let yCenter: Float = 668.0
        let r: Float = 36.0
        let ax: Float = 484.0 + r // 520
        let bx: Float = 720.0 - r // 684
        let clampedX = min(max(px, ax), bx)
        return hypot(px - clampedX, py - yCenter) - r
    }

    @inline(__always)
    func signedDistance(_ px: Float, _ py: Float) -> Float {
        let dChev = sdChevron(px, py)
        let dBar = sdCursorBar(px, py)
        let dStar = star.signedDistance(px, py)
        return min(dChev, min(dBar, dStar))
    }
}

// MARK: - Exact Separable Float32 Gaussian Convolution (Accelerate vDSP)

private func gaussianBlurPlanar(input: [Float], width: Int, height: Int, sigma: Float) -> [Float] {
    let radius = max(1, Int(ceil(sigma * 3.25)))
    let kLen = 2 * radius + 1
    var kernel = [Float](repeating: 0, count: kLen)
    var sum: Float = 0
    for i in -radius...radius {
        let w = exp(-Float(i * i) / (2.0 * sigma * sigma))
        kernel[i + radius] = w
        sum += w
    }
    for i in 0..<kLen { kernel[i] /= sum }

    var horiz = [Float](repeating: 0, count: width * height)
    var transposed = [Float](repeating: 0, count: width * height)
    var blurredTransposed = [Float](repeating: 0, count: width * height)
    var output = [Float](repeating: 0, count: width * height)

    let paddedRowLen = width + 2 * radius
    var paddedRow = [Float](repeating: 0, count: paddedRowLen)

    input.withUnsafeBufferPointer { inPtr in
        kernel.withUnsafeBufferPointer { kPtr in
            horiz.withUnsafeMutableBufferPointer { hPtr in
                paddedRow.withUnsafeMutableBufferPointer { pPtr in
                    for y in 0..<height {
                        let rowBase = y * width
                        let leftVal = inPtr[rowBase]
                        let rightVal = inPtr[rowBase + width - 1]
                        for i in 0..<radius { pPtr[i] = leftVal }
                        for x in 0..<width { pPtr[radius + x] = inPtr[rowBase + x] }
                        for i in 0..<radius { pPtr[radius + width + i] = rightVal }

                        vDSP_conv(
                            pPtr.baseAddress!, 1,
                            kPtr.baseAddress!, 1,
                            hPtr.baseAddress! + rowBase, 1,
                            vDSP_Length(width),
                            vDSP_Length(kLen)
                        )
                    }
                }
            }
        }
    }

    vDSP_mtrans(horiz, 1, &transposed, 1, vDSP_Length(width), vDSP_Length(height))

    let paddedColLen = height + 2 * radius
    var paddedCol = [Float](repeating: 0, count: paddedColLen)

    transposed.withUnsafeBufferPointer { tPtr in
        kernel.withUnsafeBufferPointer { kPtr in
            blurredTransposed.withUnsafeMutableBufferPointer { btPtr in
                paddedCol.withUnsafeMutableBufferPointer { pPtr in
                    for x in 0..<width {
                        let colBase = x * height
                        let topVal = tPtr[colBase]
                        let botVal = tPtr[colBase + height - 1]
                        for i in 0..<radius { pPtr[i] = topVal }
                        for y in 0..<height { pPtr[radius + y] = tPtr[colBase + y] }
                        for i in 0..<radius { pPtr[radius + height + i] = botVal }

                        vDSP_conv(
                            pPtr.baseAddress!, 1,
                            kPtr.baseAddress!, 1,
                            btPtr.baseAddress! + colBase, 1,
                            vDSP_Length(height),
                            vDSP_Length(kLen)
                        )
                    }
                }
            }
        }
    }

    vDSP_mtrans(blurredTransposed, 1, &output, 1, vDSP_Length(height), vDSP_Length(width))
    return output
}

// MARK: - Precomputed Vector Geometry & Bloom Field

private struct RasterizedPromptField {
    let width: Int
    let height: Int
    let sdf: [Float]
    let coverage: [Float]
    let normalX: [Float]
    let normalY: [Float]

    init(width: Int = 1024, height: Int = 1024, geometry: PromptGeometry = PromptGeometry()) {
        self.width = width
        self.height = height
        let count = width * height
        var sdfBuf = [Float](repeating: 0, count: count)
        var covBuf = [Float](repeating: 0, count: count)
        var nxBuf = [Float](repeating: 0, count: count)
        var nyBuf = [Float](repeating: 0, count: count)

        // 4x4 subpixel supersampling offsets (-0.375, -0.125, +0.125, +0.375)
        let subOffsets: [Float] = [-0.375, -0.125, 0.125, 0.375]

        for y in 0..<height {
            let py = Float(y) + 0.5
            let row = y * width
            for x in 0..<width {
                let px = Float(x) + 0.5
                let d = geometry.signedDistance(px, py)
                sdfBuf[row + x] = d

                if d <= -1.4 {
                    covBuf[row + x] = 1.0
                } else if d >= 1.4 {
                    covBuf[row + x] = 0.0
                } else {
                    var subSum: Float = 0
                    for oy in subOffsets {
                        for ox in subOffsets {
                            let sd = geometry.signedDistance(px + ox, py + oy)
                            subSum += 1.0 - smoothstep(-0.35, 0.35, sd)
                        }
                    }
                    covBuf[row + x] = subSum / 16.0
                }

                // Compute smooth outward surface normal inside and near the glyph edge for rim highlight
                if d < 2.0 {
                    let eps: Float = 0.75
                    let gx = geometry.signedDistance(px + eps, py) - geometry.signedDistance(px - eps, py)
                    let gy = geometry.signedDistance(px, py + eps) - geometry.signedDistance(px, py - eps)
                    let len = hypot(gx, gy)
                    if len > 1e-6 {
                        nxBuf[row + x] = gx / len
                        nyBuf[row + x] = gy / len
                    }
                }
            }
        }

        self.sdf = sdfBuf
        self.coverage = covBuf
        self.normalX = nxBuf
        self.normalY = nyBuf
    }
}

// MARK: - Icon Variants Rendering (32-Bit Linear Float + Blue-Noise Dithered Quantization)

private enum IconAppearanceVariant {
    case light
    case dark
    case tinted
}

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
    field: RasterizedPromptField,
    blooms: (tight: [Float], mid: [Float], wide: [Float], tintedTight: [Float]),
    blueNoise: BlueNoiseTile
) -> [UInt8] {
    let w = field.width
    let h = field.height
    var floatRGB = [Float](repeating: 0, count: w * h * 3)

    // Palette in linear RGB
    // Light background: Smoked Graphite #161B24 upper-center -> #0B0E13 outer corners
    let lightCenter = RGBf.fromHex(0x161B24)
    let lightCorner = RGBf.fromHex(0x0B0E13)
    let lightTopSheen = RGBf.fromHex(0x1D2430)

    // Dark background: Deep OLED Obsidian #0A0C10 center -> #040507 outer edges
    let darkCenter = RGBf.fromHex(0x0A0C10)
    let darkCorner = RGBf.fromHex(0x040507)

    // Amber-to-Tangerine foreground gradient (#FFC952 top-left -> #FF9F0A mid -> #EA580C bottom-right)
    let fgAmberTop = RGBf.fromHex(0xFFC952)
    let fgAmberMid = RGBf.fromHex(0xFF9F0A)
    let fgTangerineBot = RGBf.fromHex(0xEA580C)
    let fgRimSpec = RGBf.fromHex(0xFFF0B8)
    let fgLowerDepth = RGBf.fromHex(0xB83B06)

    // Phosphor bloom tints
    let bloomHotCore = RGBf.fromHex(0xFFB32B)
    let bloomMidPhosphor = RGBf.fromHex(0xF97316)
    let bloomWideAmbient = RGBf.fromHex(0xEA580C)

    // Tinted specular silver-white foreground (#FFFFFF top-left -> #D8DCE3 bottom-right)
    let tintedTop = RGBf.fromHex(0xFFFFFF)
    let tintedMid = RGBf.fromHex(0xEAEFF5)
    let tintedBot = RGBf.fromHex(0xD8DCE3)
    let tintedBloomColor = RGBf.fromHex(0xE8ECF2)

    // Top-left overhead rim light vector
    let lightDirX: Float = -0.34
    let lightDirY: Float = -0.94

    for y in 0..<h {
        let py = Float(y) + 0.5
        let ny = py / Float(h)
        let row = y * w

        for x in 0..<w {
            let px = Float(x) + 0.5
            let idx = row + x

            let d = field.sdf[idx]
            let cov = field.coverage[idx]

            // 1. Background surface + multi-radius phosphor bloom in linear RGB
            var bg: RGBf
            switch variant {
            case .light:
                // Focal point at upper-center (512, 340) -> outer corners (~820px max distance)
                let dx = (px - 512.0) / 760.0
                let dy = (py - 340.0) / 790.0
                let radial = min(1.0, hypot(dx, dy))
                let vignette = smoothstep(0.0, 1.0, radial)
                bg = RGBf.lerp(lightCenter, lightCorner, vignette)

                // Subtle top anodized metallic sheen
                let sheen = max(0.0, 1.0 - ny * 1.9) * (1.0 - radial * 0.65) * 0.22
                bg = RGBf.lerp(bg, lightTopSheen, sheen)

                // Multi-radius phosphor bloom
                bg = bg.adding(bloomWideAmbient, scale: blooms.wide[idx] * 0.14)
                bg = bg.adding(bloomMidPhosphor, scale: blooms.mid[idx] * 0.26)
                bg = bg.adding(bloomHotCore, scale: blooms.tight[idx] * 0.34)

            case .dark:
                // Focal point near center (512, 460) -> deep OLED obsidian outer edges
                let dx = (px - 512.0) / 670.0
                let dy = (py - 460.0) / 670.0
                let radial = min(1.0, hypot(dx, dy))
                let vignette = smoothstep(0.0, 1.0, radial)
                bg = RGBf.lerp(darkCenter, darkCorner, vignette)

                // Tighter, deeper phosphor glow for dark OLED wallpapers
                bg = bg.adding(bloomWideAmbient, scale: blooms.wide[idx] * 0.085)
                bg = bg.adding(bloomMidPhosphor, scale: blooms.mid[idx] * 0.24)
                bg = bg.adding(bloomHotCore, scale: blooms.tight[idx] * 0.36)

            case .tinted:
                // Pure #000000 black canvas across background and corners, plus ultra-tight ~12px edge bloom
                // Compactly window the bloom to exact 0.0 beyond 46px from any glyph so background is 100% #000000
                if d >= 46.0 {
                    bg = .zero
                } else {
                    let window = 1.0 - smoothstep(28.0, 46.0, max(0.0, d))
                    let bloomAmt = blooms.tintedTight[idx] * window * 0.20
                    bg = tintedBloomColor.adding(.zero, scale: 0)
                    bg = RGBf(r: bg.r * bloomAmt, g: bg.g * bloomAmt, b: bg.b * bloomAmt)
                }
            }

            // 2. Foreground precision vector glyph fill + tactile top-edge inner highlight
            var finalLinear = bg
            if cov > 0.0 {
                let diagT = min(max(((px - 300.0) * 0.56 + (py - 296.0) * 0.82) / 560.0, 0.0), 1.0)
                var fg: RGBf

                let normX = field.normalX[idx]
                let normY = field.normalY[idx]
                let ndotl = normX * lightDirX + normY * lightDirY
                let innerDepth = max(0.0, -d)
                // Crisp inner rim hugging the top-facing glyph edge without an inset double-line gap
                let rimBand = exp(-pow(innerDepth - 0.65, 2.0) / (2.0 * 2.1 * 2.1))

                switch variant {
                case .light, .dark:
                    if diagT < 0.5 {
                        fg = RGBf.lerp(fgAmberTop, fgAmberMid, diagT * 2.0)
                    } else {
                        fg = RGBf.lerp(fgAmberMid, fgTangerineBot, (diagT - 0.5) * 2.0)
                    }
                    // Subtle warm internal core fullness so thick strokes feel luminous
                    let coreLift = smoothstep(2.0, 22.0, innerDepth) * 0.08
                    fg = RGBf.lerp(fg, fgAmberTop, coreLift)

                    // Top-edge inner specular highlight & subtle lower-edge bevel grounding
                    let topHighlight = max(0.0, ndotl) * rimBand * 0.36
                    let botBevel = max(0.0, -ndotl) * rimBand * 0.11
                    fg = RGBf.lerp(fg, fgLowerDepth, botBevel)
                    fg = RGBf.lerp(fg, fgRimSpec, topHighlight)

                case .tinted:
                    if diagT < 0.5 {
                        fg = RGBf.lerp(tintedTop, tintedMid, diagT * 2.0)
                    } else {
                        fg = RGBf.lerp(tintedMid, tintedBot, (diagT - 0.5) * 2.0)
                    }
                    let topHighlight = max(0.0, ndotl) * rimBand * 0.48
                    fg = RGBf.lerp(fg, tintedTop, topHighlight)
                }

                finalLinear = RGBf.lerp(bg, fg, cov)
            }

            let outBase = idx * 3
            floatRGB[outBase] = linearToSRGB(finalLinear.r)
            floatRGB[outBase + 1] = linearToSRGB(finalLinear.g)
            floatRGB[outBase + 2] = linearToSRGB(finalLinear.b)
        }
    }

    // 3. Blue-noise TPDF dithering in 32-bit Float sRGB -> 8-bit UInt8 RGB quantization
    var outBytes = [UInt8](repeating: 0, count: w * h * 3)
    for y in 0..<h {
        let row = y * w
        for x in 0..<w {
            let idx = row + x
            let base = idx * 3
            let sr = floatRGB[base] * 255.0
            let sg = floatRGB[base + 1] * 255.0
            let sb = floatRGB[base + 2] * 255.0

            // Achromatic blue-noise TPDF keeps dark neutral surfaces free of chroma speckle
            let luma255 = 0.2126 * sr + 0.7152 * sg + 0.0722 * sb
            if luma255 <= 0.0 && sr <= 0.0 && sg <= 0.0 && sb <= 0.0 {
                outBytes[base] = 0
                outBytes[base + 1] = 0
                outBytes[base + 2] = 0
                continue
            }

            let dither = blueNoise.tpdfDither(x: x, y: y, v255: luma255)
            outBytes[base] = UInt8(min(255, max(0, Int((sr + dither).rounded()))))
            outBytes[base + 1] = UInt8(min(255, max(0, Int((sg + dither).rounded()))))
            outBytes[base + 2] = UInt8(min(255, max(0, Int((sb + dither).rounded()))))
        }
    }

    return outBytes
}

// MARK: - Main Entrypoint

private func main() throws {
    let scriptURL = URL(fileURLWithPath: #filePath)
    let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
    let iconsetDir = repoRoot.appendingPathComponent("App/Resources/Assets.xcassets/AppIcon.appiconset")

    let width = 1024
    let height = 1024

    print("Generating 64x64 deterministic blue-noise tile...")
    let blueNoise = BlueNoiseTile()

    print("Evaluating precision vector SDF & 4x4 supersampled glyph field (1024x1024)...")
    let field = RasterizedPromptField(width: width, height: height)

    print("Computing multi-radius 32-bit float Gaussian phosphor bloom fields...")
    let bloomTight = gaussianBlurPlanar(input: field.coverage, width: width, height: height, sigma: 9.5)
    let bloomMid = gaussianBlurPlanar(input: field.coverage, width: width, height: height, sigma: 28.0)
    let bloomWide = gaussianBlurPlanar(input: field.coverage, width: width, height: height, sigma: 88.0)
    let bloomTinted = gaussianBlurPlanar(input: field.coverage, width: width, height: height, sigma: 8.0)

    let blooms = (tight: bloomTight, mid: bloomMid, wide: bloomWide, tintedTight: bloomTinted)

    let targets: [(IconAppearanceVariant, String)] = [
        (.light, "AppIcon-1024.png"),
        (.dark, "AppIcon-1024-Dark.png"),
        (.tinted, "AppIcon-1024-Tinted.png")
    ]

    for (variant, filename) in targets {
        let outURL = iconsetDir.appendingPathComponent(filename)
        print("Rendering & dithering \(filename)...")
        let bytes = renderVariant(variant, field: field, blooms: blooms, blueNoise: blueNoise)
        try writeOpaqueRGBPNG(rgbBytes: bytes, width: width, height: height, to: outURL)
    }

    print("Successfully generated all 3 opaque 1024x1024 AppIcon variants.")
}

try main()
