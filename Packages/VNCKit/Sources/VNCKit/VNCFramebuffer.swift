import CoreGraphics
import Foundation
import os
import zlib

/// Persistent zlib inflate stream for RFB Zlib (6) and ZRLE (16) encodings.
/// Per RFC 6143, each encoding maintains a single zlib stream across the lifetime of a connection.
final class ZlibInflater {
    private var stream = z_stream()
    private var isInitialized = false

    init() throws {
        let status = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else {
            throw RFBError.decompressionFailed("inflateInit_ failed with status \(status)")
        }
        isInitialized = true
    }

    deinit {
        if isInitialized {
            inflateEnd(&stream)
        }
    }

    func inflate(_ compressed: Data) throws -> Data {
        guard !compressed.isEmpty else { return Data() }

        var output = Data()
        let chunkSize = 65_536
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        try compressed.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: basePtr)
            stream.avail_in = uInt(compressed.count)

            while true {
                let status: Int32 = chunk.withUnsafeMutableBytes { outBuf in
                    guard let outPtr = outBuf.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_MEM_ERROR
                    }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    return zlib.inflate(&stream, Z_SYNC_FLUSH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: chunk[0..<produced])
                }

                switch status {
                case Z_OK:
                    if stream.avail_in == 0 && stream.avail_out > 0 {
                        return
                    }
                case Z_STREAM_END:
                    return
                case Z_BUF_ERROR:
                    // No more input available to produce output; normal for Z_SYNC_FLUSH
                    if stream.avail_in == 0 {
                        return
                    }
                    throw RFBError.decompressionFailed("zlib Z_BUF_ERROR with remaining input")
                default:
                    throw RFBError.decompressionFailed("zlib inflate failed with status \(status)")
                }
            }
        }

        return output
    }
}

/// Thread-safe 32-bit BGRA framebuffer supporting RFB Raw, CopyRect, Zlib, ZRLE, and DesktopSize encodings.
public final class VNCFramebuffer: Sendable {
    private struct State: @unchecked Sendable {
        var width: Int
        var height: Int
        var pixels: [UInt8]
        var zlibInflater: ZlibInflater?
        var zrleInflater: ZlibInflater?
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(width: Int, height: Int) {
        let safeW = max(0, width)
        let safeH = max(0, height)
        let byteCount = safeW * safeH * 4
        let initialState = State(
            width: safeW,
            height: safeH,
            pixels: [UInt8](repeating: 0, count: byteCount),
            zlibInflater: nil,
            zrleInflater: nil
        )
        self.lock = OSAllocatedUnfairLock(initialState: initialState)
    }

    public var width: Int {
        lock.withLock { $0.width }
    }

    public var height: Int {
        lock.withLock { $0.height }
    }

    /// Resizes the framebuffer (used for DesktopSize `-223` pseudo-encoding).
    public func resize(width: Int, height: Int) {
        let safeW = max(0, width)
        let safeH = max(0, height)
        lock.withLock { state in
            state.width = safeW
            state.height = safeH
            state.pixels = [UInt8](repeating: 0, count: safeW * safeH * 4)
        }
    }

    /// Resets persistent zlib/ZRLE inflate streams (call when starting a new connection).
    public func resetStreams() {
        lock.withLock { state in
            state.zlibInflater = nil
            state.zrleInflater = nil
        }
    }

    /// Returns the BGRA pixel at `(x, y)` or `nil` if out of bounds.
    public func pixel(atX x: Int, y: Int) -> (b: UInt8, g: UInt8, r: UInt8, a: UInt8)? {
        lock.withLock { state in
            guard x >= 0, y >= 0, x < state.width, y < state.height else { return nil }
            let idx = (y * state.width + x) * 4
            return (state.pixels[idx], state.pixels[idx + 1], state.pixels[idx + 2], state.pixels[idx + 3])
        }
    }

    /// Applies a `Raw` (encoding `0`) rectangle of 32-bit BGRA little-endian pixels.
    public func applyRaw(x: Int, y: Int, width rectW: Int, height rectH: Int, data: Data) {
        guard rectW > 0, rectH > 0 else { return }
        lock.withLock { state in
            Self.applyRawLocked(state: &state, x: x, y: y, width: rectW, height: rectH, data: data)
        }
    }

    /// Applies a `CopyRect` (encoding `1`) rectangle, safely handling overlapping source and destination regions.
    public func applyCopyRect(destX: Int, destY: Int, width rectW: Int, height rectH: Int, srcX: Int, srcY: Int) {
        guard rectW > 0, rectH > 0 else { return }
        lock.withLock { state in
            let fbW = state.width
            let fbH = state.height
            guard fbW > 0, fbH > 0 else { return }

            // Copy source rectangle into a temporary buffer so overlapping regions never corrupt each other.
            var temp = [UInt8](repeating: 0, count: rectW * rectH * 4)
            for row in 0..<rectH {
                let sy = srcY + row
                guard sy >= 0, sy < fbH else { continue }
                let copyStartCol = max(0, -srcX)
                let copyEndCol = min(rectW, fbW - srcX)
                guard copyStartCol < copyEndCol else { continue }

                let countBytes = (copyEndCol - copyStartCol) * 4
                let srcOffset = (sy * fbW + (srcX + copyStartCol)) * 4
                let tmpOffset = (row * rectW + copyStartCol) * 4
                for i in 0..<countBytes {
                    temp[tmpOffset + i] = state.pixels[srcOffset + i]
                }
            }

            // Blit temporary buffer to destination rectangle with bounds checks.
            for row in 0..<rectH {
                let dy = destY + row
                guard dy >= 0, dy < fbH else { continue }
                let copyStartCol = max(0, -destX)
                let copyEndCol = min(rectW, fbW - destX)
                guard copyStartCol < copyEndCol else { continue }

                let countBytes = (copyEndCol - copyStartCol) * 4
                let dstOffset = (dy * fbW + (destX + copyStartCol)) * 4
                let tmpOffset = (row * rectW + copyStartCol) * 4
                for i in 0..<countBytes {
                    state.pixels[dstOffset + i] = temp[tmpOffset + i]
                }
            }
        }
    }

    /// Applies a `Zlib` (encoding `6`) rectangle using the persistent connection inflate stream.
    public func applyZlib(x: Int, y: Int, width rectW: Int, height rectH: Int, compressedData: Data) throws {
        guard rectW > 0, rectH > 0 else { return }
        try lock.withLock { state in
            if state.zlibInflater == nil {
                state.zlibInflater = try ZlibInflater()
            }
            guard let inflater = state.zlibInflater else { return }
            let rawData = try inflater.inflate(compressedData)
            Self.applyRawLocked(state: &state, x: x, y: y, width: rectW, height: rectH, data: rawData)
        }
    }

    /// Applies a `ZRLE` (encoding `16`) rectangle using the persistent connection inflate stream
    /// and 64x64 tile decoding with 3-byte CPIXELs (BGR little-endian) per RFC 6143 §7.7.6.
    public func applyZRLE(x: Int, y: Int, width rectW: Int, height rectH: Int, compressedData: Data) throws {
        guard rectW > 0, rectH > 0 else { return }
        try lock.withLock { state in
            if state.zrleInflater == nil {
                state.zrleInflater = try ZlibInflater()
            }
            guard let inflater = state.zrleInflater else { return }
            let inflated = try inflater.inflate(compressedData)
            try Self.decodeZRLETilesLocked(
                state: &state,
                rectX: x,
                rectY: y,
                rectW: rectW,
                rectH: rectH,
                bytes: Array(inflated)
            )
        }
    }

    /// Creates a thread-safe `CGImage` snapshot of the current framebuffer.
    public func makeCGImage() -> CGImage? {
        let snapshot: (width: Int, height: Int, data: Data) = lock.withLock { state in
            (state.width, state.height, Data(state.pixels))
        }
        guard snapshot.width > 0, snapshot.height > 0,
              snapshot.data.count == snapshot.width * snapshot.height * 4
        else {
            return nil
        }

        guard let provider = CGDataProvider(data: snapshot.data as CFData) else {
            return nil
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        )

        return CGImage(
            width: snapshot.width,
            height: snapshot.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: snapshot.width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // MARK: - Internal Locked Decoders

    private static func applyRawLocked(state: inout State, x: Int, y: Int, width rectW: Int, height rectH: Int, data: Data) {
        let fbW = state.width
        let fbH = state.height
        guard fbW > 0, fbH > 0 else { return }

        let expectedBytes = rectW * rectH * 4
        let availableBytes = min(data.count, expectedBytes)
        guard availableBytes > 0 else { return }

        data.withUnsafeBytes { rawBuf in
            guard let src = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }

            for row in 0..<rectH {
                let dy = y + row
                guard dy >= 0, dy < fbH else { continue }
                let rowStartCol = max(0, -x)
                let rowEndCol = min(rectW, fbW - x)
                guard rowStartCol < rowEndCol else { continue }

                for col in rowStartCol..<rowEndCol {
                    let srcIdx = (row * rectW + col) * 4
                    guard srcIdx + 3 < availableBytes else { return }
                    let dstIdx = (dy * fbW + (x + col)) * 4
                    state.pixels[dstIdx] = src[srcIdx]
                    state.pixels[dstIdx + 1] = src[srcIdx + 1]
                    state.pixels[dstIdx + 2] = src[srcIdx + 2]
                    state.pixels[dstIdx + 3] = 0xFF
                }
            }
        }
    }

    private static func setPixelLocked(
        state: inout State,
        x: Int,
        y: Int,
        b: UInt8,
        g: UInt8,
        r: UInt8
    ) {
        guard x >= 0, y >= 0, x < state.width, y < state.height else { return }
        let idx = (y * state.width + x) * 4
        state.pixels[idx] = b
        state.pixels[idx + 1] = g
        state.pixels[idx + 2] = r
        state.pixels[idx + 3] = 0xFF
    }

    private static func decodeZRLETilesLocked(
        state: inout State,
        rectX: Int,
        rectY: Int,
        rectW: Int,
        rectH: Int,
        bytes: [UInt8]
    ) throws {
        var cursor = 0

        func readByte() throws -> UInt8 {
            guard cursor < bytes.count else {
                throw RFBError.invalidZRLEData("Unexpected end of ZRLE stream at offset \(cursor)")
            }
            let b = bytes[cursor]
            cursor += 1
            return b
        }

        func readCPixel() throws -> (b: UInt8, g: UInt8, r: UInt8) {
            guard cursor + 3 <= bytes.count else {
                throw RFBError.invalidZRLEData("Unexpected end of ZRLE CPIXEL at offset \(cursor)")
            }
            let b = bytes[cursor]
            let g = bytes[cursor + 1]
            let r = bytes[cursor + 2]
            cursor += 3
            return (b, g, r)
        }

        func readRunLength() throws -> Int {
            var length = 1
            while true {
                let b = try readByte()
                length += Int(b)
                if b != 255 {
                    break
                }
            }
            return length
        }

        for tileY in stride(from: 0, to: rectH, by: 64) {
            let th = min(64, rectH - tileY)
            for tileX in stride(from: 0, to: rectW, by: 64) {
                let tw = min(64, rectW - tileX)
                let subencoding = try readByte()
                let totalPixels = tw * th

                switch subencoding {
                case 0:
                    // Raw tile
                    for py in 0..<th {
                        for px in 0..<tw {
                            let c = try readCPixel()
                            setPixelLocked(state: &state, x: rectX + tileX + px, y: rectY + tileY + py, b: c.b, g: c.g, r: c.r)
                        }
                    }

                case 1:
                    // Solid tile
                    let c = try readCPixel()
                    for py in 0..<th {
                        for px in 0..<tw {
                            setPixelLocked(state: &state, x: rectX + tileX + px, y: rectY + tileY + py, b: c.b, g: c.g, r: c.r)
                        }
                    }

                case 2...16:
                    // Packed palette
                    let paletteSize = Int(subencoding)
                    var palette: [(b: UInt8, g: UInt8, r: UInt8)] = []
                    palette.reserveCapacity(paletteSize)
                    for _ in 0..<paletteSize {
                        palette.append(try readCPixel())
                    }

                    let bitsPerPixel: Int
                    let mask: UInt8
                    if paletteSize == 2 {
                        bitsPerPixel = 1
                        mask = 0x01
                    } else if paletteSize <= 4 {
                        bitsPerPixel = 2
                        mask = 0x03
                    } else {
                        bitsPerPixel = 4
                        mask = 0x0F
                    }

                    for py in 0..<th {
                        var currentByte: UInt8 = 0
                        var bitsRemaining = 0
                        for px in 0..<tw {
                            if bitsRemaining == 0 {
                                currentByte = try readByte()
                                bitsRemaining = 8
                            }
                            bitsRemaining -= bitsPerPixel
                            let index = Int((currentByte >> bitsRemaining) & mask)
                            guard index < paletteSize else {
                                throw RFBError.invalidZRLEData("Palette index \(index) out of bounds (\(paletteSize))")
                            }
                            let c = palette[index]
                            setPixelLocked(state: &state, x: rectX + tileX + px, y: rectY + tileY + py, b: c.b, g: c.g, r: c.r)
                        }
                    }

                case 128:
                    // Plain RLE
                    var written = 0
                    while written < totalPixels {
                        let c = try readCPixel()
                        let runLen = try readRunLength()
                        guard written + runLen <= totalPixels else {
                            throw RFBError.invalidZRLEData("Plain RLE run exceeds tile size")
                        }
                        for _ in 0..<runLen {
                            let py = written / tw
                            let px = written % tw
                            setPixelLocked(state: &state, x: rectX + tileX + px, y: rectY + tileY + py, b: c.b, g: c.g, r: c.r)
                            written += 1
                        }
                    }

                case 130...255:
                    // Palette RLE
                    let paletteSize = Int(subencoding) - 128
                    var palette: [(b: UInt8, g: UInt8, r: UInt8)] = []
                    palette.reserveCapacity(paletteSize)
                    for _ in 0..<paletteSize {
                        palette.append(try readCPixel())
                    }

                    var written = 0
                    while written < totalPixels {
                        let indexByte = try readByte()
                        let isRun = (indexByte & 0x80) != 0
                        let paletteIndex = Int(indexByte & 0x7F)
                        guard paletteIndex < paletteSize else {
                            throw RFBError.invalidZRLEData("Palette RLE index \(paletteIndex) out of bounds (\(paletteSize))")
                        }
                        let c = palette[paletteIndex]
                        let runLen = isRun ? try readRunLength() : 1
                        guard written + runLen <= totalPixels else {
                            throw RFBError.invalidZRLEData("Palette RLE run exceeds tile size")
                        }
                        for _ in 0..<runLen {
                            let py = written / tw
                            let px = written % tw
                            setPixelLocked(state: &state, x: rectX + tileX + px, y: rectY + tileY + py, b: c.b, g: c.g, r: c.r)
                            written += 1
                        }
                    }

                default:
                    throw RFBError.invalidZRLEData("Unsupported ZRLE subencoding: \(subencoding)")
                }
            }
        }
    }
}
