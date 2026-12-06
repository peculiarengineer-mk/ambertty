import Foundation

/// Special non-character keys and modifiers mapped to X11 keysyms per RFC 6143 §7.5.4.
public enum VNCSpecialKey: Sendable, Equatable, Hashable, CaseIterable {
    case escape
    case returnKey
    case tab
    case backspace
    case delete
    case insert

    case up
    case down
    case left
    case right

    case home
    case end
    case pageUp
    case pageDown

    case f1
    case f2
    case f3
    case f4
    case f5
    case f6
    case f7
    case f8
    case f9
    case f10
    case f11
    case f12

    case shiftLeft
    case shiftRight
    case controlLeft
    case controlRight
    case altLeft
    case altRight
    case superLeft
    case superRight
    case capsLock

    /// Standard X11 keysym (`UInt32`) value for this special key.
    public var keysym: UInt32 {
        switch self {
        case .backspace:    return 0xFF08
        case .tab:          return 0xFF09
        case .returnKey:    return 0xFF0D
        case .escape:       return 0xFF1B
        case .delete:       return 0xFFFF
        case .insert:       return 0xFF63

        case .home:         return 0xFF50
        case .left:         return 0xFF51
        case .up:           return 0xFF52
        case .right:        return 0xFF53
        case .down:         return 0xFF54
        case .pageUp:       return 0xFF55
        case .pageDown:     return 0xFF56
        case .end:          return 0xFF57

        case .f1:           return 0xFFBE
        case .f2:           return 0xFFBF
        case .f3:           return 0xFFC0
        case .f4:           return 0xFFC1
        case .f5:           return 0xFFC2
        case .f6:           return 0xFFC3
        case .f7:           return 0xFFC4
        case .f8:           return 0xFFC5
        case .f9:           return 0xFFC6
        case .f10:          return 0xFFC7
        case .f11:          return 0xFFC8
        case .f12:          return 0xFFC9

        case .shiftLeft:    return 0xFFE1
        case .shiftRight:   return 0xFFE2
        case .controlLeft:  return 0xFFE3
        case .controlRight: return 0xFFE4
        case .capsLock:     return 0xFFE5
        case .altLeft:      return 0xFFE9
        case .altRight:     return 0xFFEA
        case .superLeft:    return 0xFFEB
        case .superRight:   return 0xFFEC
        }
    }
}

/// Pure-Swift X11 keysym mapper for RFB KeyEvent messages.
public enum VNCKeysym: Sendable {
    /// Returns the X11 keysym for a special key or modifier.
    public static func keysym(for specialKey: VNCSpecialKey) -> UInt32 {
        specialKey.keysym
    }

    /// Maps a single Unicode scalar to its X11 keysym value.
    ///
    /// - Printable ASCII (`0x0020...0x007E`) and Latin-1 Supplement (`0x00A0...0x00FF`) map 1:1.
    /// - Common ASCII control characters map to their X11 keysyms (`\n`/`\r`, `\t`, `\b`/`0x7F`, ESC).
    /// - Unicode scalars `U+0100...U+10FFFF` use the X11 direct Unicode encoding (`0x0100_0000 | codepoint`).
    public static func keysym(for scalar: Unicode.Scalar) -> UInt32? {
        let value = scalar.value
        switch value {
        case 0x0008, 0x007F:
            return VNCSpecialKey.backspace.keysym
        case 0x0009:
            return VNCSpecialKey.tab.keysym
        case 0x000A, 0x000D:
            return VNCSpecialKey.returnKey.keysym
        case 0x001B:
            return VNCSpecialKey.escape.keysym
        case 0x0020...0x007E, 0x00A0...0x00FF:
            return value
        case 0x0100...0x10FFFF:
            return 0x0100_0000 | value
        default:
            return nil
        }
    }

    /// Maps a Swift `Character` to its X11 keysym (using its first Unicode scalar).
    public static func keysym(for character: Character) -> UInt32? {
        guard let scalar = character.unicodeScalars.first else { return nil }
        return keysym(for: scalar)
    }

    /// Maps all mappable Unicode scalars in a string to X11 keysyms.
    public static func keysyms(for string: String) -> [UInt32] {
        string.unicodeScalars.compactMap { keysym(for: $0) }
    }
}
