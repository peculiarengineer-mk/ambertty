import XCTest
@testable import VNCKit

final class VNCKeysymTests: XCTestCase {
    func testPrintableASCIIAndLatin1() {
        XCTAssertEqual(VNCKeysym.keysym(for: Character(" ")), 0x0020)
        XCTAssertEqual(VNCKeysym.keysym(for: Character("A")), 0x0041)
        XCTAssertEqual(VNCKeysym.keysym(for: Character("a")), 0x0061)
        XCTAssertEqual(VNCKeysym.keysym(for: Character("~")), 0x007E)
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x00E9)!), 0x00E9) // é
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x00FC)!), 0x00FC) // ü
    }

    func testUnicodeMapping() {
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x20AC)!), 0x0100_20AC) // €
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x1F600)!), 0x0101_F600) // 😀
    }

    func testControlCharacters() {
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x0A)!), 0xFF0D) // LF -> Return
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x0D)!), 0xFF0D) // CR -> Return
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x09)!), 0xFF09) // Tab
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x08)!), 0xFF08) // Backspace
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x7F)!), 0xFF08) // DEL -> Backspace
        XCTAssertEqual(VNCKeysym.keysym(for: Unicode.Scalar(0x1B)!), 0xFF1B) // Escape
    }

    func testSpecialKeysAndModifiers() {
        XCTAssertEqual(VNCKeysym.keysym(for: .escape), 0xFF1B)
        XCTAssertEqual(VNCKeysym.keysym(for: .returnKey), 0xFF0D)
        XCTAssertEqual(VNCKeysym.keysym(for: .tab), 0xFF09)
        XCTAssertEqual(VNCKeysym.keysym(for: .backspace), 0xFF08)
        XCTAssertEqual(VNCKeysym.keysym(for: .delete), 0xFFFF)

        XCTAssertEqual(VNCKeysym.keysym(for: .home), 0xFF50)
        XCTAssertEqual(VNCKeysym.keysym(for: .left), 0xFF51)
        XCTAssertEqual(VNCKeysym.keysym(for: .up), 0xFF52)
        XCTAssertEqual(VNCKeysym.keysym(for: .right), 0xFF53)
        XCTAssertEqual(VNCKeysym.keysym(for: .down), 0xFF54)
        XCTAssertEqual(VNCKeysym.keysym(for: .pageUp), 0xFF55)
        XCTAssertEqual(VNCKeysym.keysym(for: .pageDown), 0xFF56)
        XCTAssertEqual(VNCKeysym.keysym(for: .end), 0xFF57)

        XCTAssertEqual(VNCKeysym.keysym(for: .f1), 0xFFBE)
        XCTAssertEqual(VNCKeysym.keysym(for: .f12), 0xFFC9)

        XCTAssertEqual(VNCKeysym.keysym(for: .shiftLeft), 0xFFE1)
        XCTAssertEqual(VNCKeysym.keysym(for: .controlLeft), 0xFFE3)
        XCTAssertEqual(VNCKeysym.keysym(for: .altLeft), 0xFFE9)
        XCTAssertEqual(VNCKeysym.keysym(for: .superLeft), 0xFFEB)
    }

    func testKeysymsForString() {
        let keysyms = VNCKeysym.keysyms(for: "Hi\n")
        XCTAssertEqual(keysyms, [0x0048, 0x0069, 0xFF0D])
    }
}
