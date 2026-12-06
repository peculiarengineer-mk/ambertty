import CoreGraphics
import Foundation
import XCTest
import zlib
@testable import VNCKit

/// Test helper that maintains a persistent zlib deflate stream with `Z_SYNC_FLUSH`
/// matching real VNC servers (TightVNC, TigerVNC, x11vnc).
private final class TestZlibDeflater {
    private var stream = z_stream()

    init() {
        let status = deflateInit_(&stream, Z_DEFAULT_COMPRESSION, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        precondition(status == Z_OK)
    }

    deinit {
        deflateEnd(&stream)
    }

    func deflate(_ input: Data) -> Data {
        var output = Data()
        let chunkSize = 16_384
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        input.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: ptr)
            stream.avail_in = uInt(input.count)

            repeat {
                let status: Int32 = chunk.withUnsafeMutableBytes { outBuf in
                    guard let outPtr = outBuf.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_MEM_ERROR
                    }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    return zlib.deflate(&stream, Z_SYNC_FLUSH)
                }
                precondition(status == Z_OK || status == Z_BUF_ERROR)
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: chunk[0..<produced])
                }
            } while stream.avail_out == 0
        }

        return output
    }
}

final class VNCFramebufferTests: XCTestCase {
    func testRawUpdateAndCGImagePixelOrder() throws {
        let fb = VNCFramebuffer(width: 2, height: 2)
        // BGRA pixels:
        // (0,0) = Red   (B=0, G=0, R=255, A=0)
        // (1,0) = Green (B=0, G=255, R=0, A=0)
        // (0,1) = Blue  (B=255, G=0, R=0, A=0)
        // (1,1) = White (B=255, G=255, R=255, A=0)
        let raw = Data([
            0x00, 0x00, 0xFF, 0x00,   0x00, 0xFF, 0x00, 0x00,
            0xFF, 0x00, 0x00, 0x00,   0xFF, 0xFF, 0xFF, 0x00,
        ])
        fb.applyRaw(x: 0, y: 0, width: 2, height: 2, data: raw)

        let p00 = try XCTUnwrap(fb.pixel(atX: 0, y: 0))
        XCTAssertEqual(p00.r, 255)
        XCTAssertEqual(p00.g, 0)
        XCTAssertEqual(p00.b, 0)
        XCTAssertEqual(p00.a, 255)

        let p01 = try XCTUnwrap(fb.pixel(atX: 0, y: 1))
        XCTAssertEqual(p01.r, 0)
        XCTAssertEqual(p01.g, 0)
        XCTAssertEqual(p01.b, 255)

        // Verify CGImage renders with exact RGBA channels via a standard RGBA bitmap context
        let image = try XCTUnwrap(fb.makeCGImage())
        XCTAssertEqual(image.width, 2)
        XCTAssertEqual(image.height, 2)

        var rgba = [UInt8](repeating: 0, count: 2 * 2 * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &rgba,
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 2 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 2, height: 2))
        // Top-left pixel (0,0) in CGImage is Red (R=255, G=0, B=0, A=255)
        XCTAssertEqual(rgba[0], 255)
        XCTAssertEqual(rgba[1], 0)
        XCTAssertEqual(rgba[2], 0)
        XCTAssertEqual(rgba[3], 255)
        // Top-right pixel (1,0) is Green
        XCTAssertEqual(rgba[4], 0)
        XCTAssertEqual(rgba[5], 255)
        XCTAssertEqual(rgba[6], 0)
        // Bottom-left pixel (0,1) is Blue
        XCTAssertEqual(rgba[8], 0)
        XCTAssertEqual(rgba[9], 0)
        XCTAssertEqual(rgba[10], 255)
    }

    func testCopyRectOverlappingRegions() throws {
        let fb = VNCFramebuffer(width: 4, height: 4)
        // Fill 4x4 with distinct identifiable pixels: B=x, G=y, R=x+y
        var raw = Data()
        for y in 0..<4 {
            for x in 0..<4 {
                raw.append(contentsOf: [UInt8(x * 10), UInt8(y * 10), UInt8((x + y) * 10), 0xFF])
            }
        }
        fb.applyRaw(x: 0, y: 0, width: 4, height: 4, data: raw)

        // Overlapping shift right & down: copy (0,0, 3x3) -> (1,1)
        fb.applyCopyRect(destX: 1, destY: 1, width: 3, height: 3, srcX: 0, srcY: 0)

        for dy in 0..<3 {
            for dx in 0..<3 {
                let p = try XCTUnwrap(fb.pixel(atX: 1 + dx, y: 1 + dy))
                XCTAssertEqual(p.b, UInt8(dx * 10))
                XCTAssertEqual(p.g, UInt8(dy * 10))
                XCTAssertEqual(p.r, UInt8((dx + dy) * 10))
            }
        }

        // Overlapping shift left & up: copy (1,1, 3x3) -> (0,0)
        fb.applyCopyRect(destX: 0, destY: 0, width: 3, height: 3, srcX: 1, srcY: 1)
        for dy in 0..<3 {
            for dx in 0..<3 {
                let p = try XCTUnwrap(fb.pixel(atX: dx, y: dy))
                XCTAssertEqual(p.b, UInt8(dx * 10))
                XCTAssertEqual(p.g, UInt8(dy * 10))
            }
        }
    }

    func testZlibPersistentStreamAcrossRectangles() throws {
        let fb = VNCFramebuffer(width: 4, height: 2)
        let deflater = TestZlibDeflater()

        // First rectangle: 2x2 red at (0,0)
        let rect1 = Data([
            0, 0, 200, 255,   0, 0, 200, 255,
            0, 0, 200, 255,   0, 0, 200, 255,
        ])
        let comp1 = deflater.deflate(rect1)
        try fb.applyZlib(x: 0, y: 0, width: 2, height: 2, compressedData: comp1)

        // Second rectangle on the SAME persistent zlib stream: 2x2 blue at (2,0)
        let rect2 = Data([
            210, 0, 0, 255,   210, 0, 0, 255,
            210, 0, 0, 255,   210, 0, 0, 255,
        ])
        let comp2 = deflater.deflate(rect2)
        try fb.applyZlib(x: 2, y: 0, width: 2, height: 2, compressedData: comp2)

        XCTAssertEqual(fb.pixel(atX: 1, y: 1)?.r, 200)
        XCTAssertEqual(fb.pixel(atX: 3, y: 1)?.b, 210)
    }

    func testZRLESubencodingsAndMultiTile() throws {
        let fb = VNCFramebuffer(width: 70, height: 70)
        let deflater = TestZlibDeflater()

        // Build a 70x70 ZRLE rectangle (4 tiles: 64x64, 6x64, 64x6, 6x6):
        // Tile (0,0) 64x64: subencoding 1 (Solid BGR = 10, 20, 30)
        var zrle = Data()
        zrle.append(1) // solid
        zrle.append(contentsOf: [10, 20, 30])

        // Tile (64,0) 6x64: subencoding 128 (Plain RLE: 384 pixels = 256 + 128)
        // Run of 300 pixels: length = 1 + 255 + 44 = 300 -> bytes [255, 44]
        // Run of 84 pixels: length = 1 + 83 = 84 -> bytes [83]
        zrle.append(128)
        zrle.append(contentsOf: [40, 50, 60]) // color 1
        zrle.append(contentsOf: [255, 44])    // 300 pixels
        zrle.append(contentsOf: [70, 80, 90]) // color 2
        zrle.append(83)                       // 84 pixels

        // Tile (0,64) 64x6: subencoding 2 (1-bit packed palette, 2 colors)
        // Alternating 0,1 across each row: 0b01010101 = 0x55, 8 bytes per row * 6 rows
        zrle.append(2)
        zrle.append(contentsOf: [1, 2, 3])     // palette[0]
        zrle.append(contentsOf: [4, 5, 6])     // palette[1]
        zrle.append(Data(repeating: 0x55, count: 8 * 6))

        // Tile (64,64) 6x6 (36 pixels): subencoding 130 (Palette RLE, 2 colors)
        // 1 single pixel of palette[0] (0x00), then run of 35 pixels of palette[1] (0x81, 34)
        zrle.append(130)
        zrle.append(contentsOf: [11, 22, 33])  // palette[0]
        zrle.append(contentsOf: [44, 55, 66])  // palette[1]
        zrle.append(0x00)                      // 1 pixel of palette[0]
        zrle.append(contentsOf: [0x81, 34])    // 35 pixels of palette[1]

        let compressed1 = deflater.deflate(zrle)
        try fb.applyZRLE(x: 0, y: 0, width: 70, height: 70, compressedData: compressed1)

        // Verify Tile (0,0) solid
        let t00 = try XCTUnwrap(fb.pixel(atX: 32, y: 32))
        XCTAssertEqual(t00.b, 10)
        XCTAssertEqual(t00.g, 20)
        XCTAssertEqual(t00.r, 30)

        // Verify Tile (64,0) plain RLE (300th pixel is at index 299 -> row 49, col 5 -> x=69, y=49)
        let rleEnd1 = try XCTUnwrap(fb.pixel(atX: 69, y: 49))
        XCTAssertEqual(rleEnd1.b, 40)
        // 301st pixel is at index 300 -> row 50, col 0 -> x=64, y=50
        let rleStart2 = try XCTUnwrap(fb.pixel(atX: 64, y: 50))
        XCTAssertEqual(rleStart2.b, 70)

        // Verify Tile (0,64) packed palette (0x55 = 0,1,0,1...)
        XCTAssertEqual(fb.pixel(atX: 0, y: 64)?.b, 1)
        XCTAssertEqual(fb.pixel(atX: 1, y: 64)?.b, 4)

        // Verify Tile (64,64) palette RLE
        XCTAssertEqual(fb.pixel(atX: 64, y: 64)?.b, 11)
        XCTAssertEqual(fb.pixel(atX: 65, y: 64)?.b, 44)
        XCTAssertEqual(fb.pixel(atX: 69, y: 69)?.b, 44)

        // Second ZRLE rectangle on SAME persistent stream: subencoding 0 (raw 2x1 tile at 0,0)
        var zrle2 = Data()
        zrle2.append(0) // raw
        zrle2.append(contentsOf: [99, 88, 77, 66, 55, 44])
        let compressed2 = deflater.deflate(zrle2)
        try fb.applyZRLE(x: 0, y: 0, width: 2, height: 1, compressedData: compressed2)

        XCTAssertEqual(fb.pixel(atX: 0, y: 0)?.b, 99)
        XCTAssertEqual(fb.pixel(atX: 1, y: 0)?.r, 44)
    }

    func testZRLEPackedPalette2BitAnd4Bit() throws {
        let fb = VNCFramebuffer(width: 4, height: 2)
        let deflater = TestZlibDeflater()

        // 4x1 tile with 4-color packed palette (2 bpp): indices [0, 1, 2, 3] -> 0b00_01_10_11 = 0x1B
        var zrle2bpp = Data([4])
        zrle2bpp.append(contentsOf: [10, 0, 0,  20, 0, 0,  30, 0, 0,  40, 0, 0])
        zrle2bpp.append(0x1B)
        try fb.applyZRLE(x: 0, y: 0, width: 4, height: 1, compressedData: deflater.deflate(zrle2bpp))
        XCTAssertEqual(fb.pixel(atX: 0, y: 0)?.b, 10)
        XCTAssertEqual(fb.pixel(atX: 1, y: 0)?.b, 20)
        XCTAssertEqual(fb.pixel(atX: 2, y: 0)?.b, 30)
        XCTAssertEqual(fb.pixel(atX: 3, y: 0)?.b, 40)

        // 4x1 tile with 5-color packed palette (4 bpp): indices [0, 4, 2, 3] -> [0x04, 0x23]
        var zrle4bpp = Data([5])
        zrle4bpp.append(contentsOf: [1, 0, 0,  2, 0, 0,  3, 0, 0,  4, 0, 0,  5, 0, 0])
        zrle4bpp.append(contentsOf: [0x04, 0x23])
        try fb.applyZRLE(x: 0, y: 1, width: 4, height: 1, compressedData: deflater.deflate(zrle4bpp))
        XCTAssertEqual(fb.pixel(atX: 0, y: 1)?.b, 1)
        XCTAssertEqual(fb.pixel(atX: 1, y: 1)?.b, 5)
        XCTAssertEqual(fb.pixel(atX: 2, y: 1)?.b, 3)
        XCTAssertEqual(fb.pixel(atX: 3, y: 1)?.b, 4)
    }

    func testDesktopSizeResize() {
        let fb = VNCFramebuffer(width: 100, height: 80)
        XCTAssertEqual(fb.width, 100)
        XCTAssertEqual(fb.height, 80)

        fb.resize(width: 1280, height: 720)
        XCTAssertEqual(fb.width, 1280)
        XCTAssertEqual(fb.height, 720)
        XCTAssertNotNil(fb.pixel(atX: 1279, y: 719))
        XCTAssertNil(fb.pixel(atX: 1280, y: 720))

        let image = fb.makeCGImage()
        XCTAssertEqual(image?.width, 1280)
        XCTAssertEqual(image?.height, 720)
    }
}
