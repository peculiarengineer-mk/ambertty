import Foundation

/// RFB protocol errors.
public enum RFBError: Error, LocalizedError, Sendable, Equatable {
    case invalidHandshake(String)
    case unsupportedVersion(major: Int, minor: Int)
    case securityFailed(String)
    case unsupportedSecurityTypes([UInt8])
    case authenticationCancelled
    case authenticationFailed(String)
    case invalidServerInit
    case invalidRectangleHeader
    case unsupportedEncoding(Int32)
    case unsupportedServerMessage(UInt8)
    case decompressionFailed(String)
    case invalidZRLEData(String)
    case connectionClosed
    case connectionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHandshake(let raw):
            return "Invalid RFB handshake: \(raw)"
        case .unsupportedVersion(let major, let minor):
            return "Unsupported RFB protocol version: \(major).\(minor)"
        case .securityFailed(let reason):
            return "VNC security handshake failed: \(reason)"
        case .unsupportedSecurityTypes(let types):
            return "Server offered no supported VNC security types: \(types)"
        case .authenticationCancelled:
            return "VNC authentication was cancelled."
        case .authenticationFailed(let reason):
            return "VNC authentication failed: \(reason)"
        case .invalidServerInit:
            return "Invalid RFB ServerInit message."
        case .invalidRectangleHeader:
            return "Invalid RFB rectangle header."
        case .unsupportedEncoding(let encoding):
            return "Unsupported RFB encoding: \(encoding)"
        case .unsupportedServerMessage(let msgType):
            return "Unsupported RFB server message type: \(msgType)"
        case .decompressionFailed(let detail):
            return "RFB decompression failed: \(detail)"
        case .invalidZRLEData(let detail):
            return "Invalid ZRLE tile data: \(detail)"
        case .connectionClosed:
            return "VNC connection closed."
        case .connectionFailed(let detail):
            return "VNC connection failed: \(detail)"
        }
    }
}

/// Supported RFB protocol versions per RFC 6143 §7.1.1.
public enum RFBVersion: Sendable, Equatable, Comparable {
    case v3_3
    case v3_7
    case v3_8

    /// Exact 12-byte ASCII handshake string sent over the wire.
    public var wireString: String {
        switch self {
        case .v3_3: return "RFB 003.003\n"
        case .v3_7: return "RFB 003.007\n"
        case .v3_8: return "RFB 003.008\n"
        }
    }

    public var wireData: Data {
        Data(wireString.utf8)
    }

    /// Parses a 12-byte server version banner (`RFB XXX.YYY\n`) and negotiates
    /// the highest mutually supported version (`3.8`, `3.7`, or `3.3`).
    /// Apple Screen Sharing's `RFB 003.889\n` (and any `major == 3, minor >= 8`)
    /// cleanly negotiates `.v3_8` (`RFB 003.008\n`).
    public static func negotiate(serverBanner data: Data) throws -> RFBVersion {
        guard data.count == 12,
              let banner = String(data: data, encoding: .ascii),
              banner.hasPrefix("RFB "),
              banner.hasSuffix("\n")
        else {
            let repr = String(data: data, encoding: .ascii) ?? data.map { String(format: "%02x", $0) }.joined()
            throw RFBError.invalidHandshake(repr)
        }

        let start = banner.index(banner.startIndex, offsetBy: 4)
        let dot = banner.index(start, offsetBy: 3)
        let minorStart = banner.index(dot, offsetBy: 1)
        let minorEnd = banner.index(minorStart, offsetBy: 3)

        guard banner[dot] == ".",
              let major = Int(banner[start..<dot]),
              let minor = Int(banner[minorStart..<minorEnd])
        else {
            throw RFBError.invalidHandshake(banner)
        }

        if major < 3 || (major == 3 && minor < 3) {
            throw RFBError.unsupportedVersion(major: major, minor: minor)
        }
        if major > 3 || (major == 3 && minor >= 8) {
            return .v3_8
        }
        if minor == 7 {
            return .v3_7
        }
        return .v3_3
    }
}

/// RFB Security Types per RFC 6143 §7.1.2 and Apple Remote Desktop extension (type 30).
public enum RFBSecurityType: UInt8, Sendable, Equatable {
    case invalid = 0
    case none = 1
    case vncAuth = 2
    case appleRemoteDesktop = 30

    /// Selects the preferred supported security type from a server-offered list.
    /// Priority: `.none` (1) → `.vncAuth` (2) → `.appleRemoteDesktop` (30).
    public static func selectPreferred(from offered: [UInt8]) -> RFBSecurityType? {
        if offered.contains(RFBSecurityType.none.rawValue) {
            return RFBSecurityType.none
        }
        if offered.contains(RFBSecurityType.vncAuth.rawValue) {
            return RFBSecurityType.vncAuth
        }
        if offered.contains(RFBSecurityType.appleRemoteDesktop.rawValue) {
            return RFBSecurityType.appleRemoteDesktop
        }
        return nil
    }
}

/// RFB Pixel Format structure (16 bytes) per RFC 6143 §7.4.
public struct RFBPixelFormat: Sendable, Equatable {
    public let bitsPerPixel: UInt8
    public let depth: UInt8
    public let bigEndian: Bool
    public let trueColor: Bool
    public let redMax: UInt16
    public let greenMax: UInt16
    public let blueMax: UInt16
    public let redShift: UInt8
    public let greenShift: UInt8
    public let blueShift: UInt8

    public init(
        bitsPerPixel: UInt8,
        depth: UInt8,
        bigEndian: Bool,
        trueColor: Bool,
        redMax: UInt16,
        greenMax: UInt16,
        blueMax: UInt16,
        redShift: UInt8,
        greenShift: UInt8,
        blueShift: UInt8
    ) {
        self.bitsPerPixel = bitsPerPixel
        self.depth = depth
        self.bigEndian = bigEndian
        self.trueColor = trueColor
        self.redMax = redMax
        self.greenMax = greenMax
        self.blueMax = blueMax
        self.redShift = redShift
        self.greenShift = greenShift
        self.blueShift = blueShift
    }

    /// 32-bit BGRA little-endian pixel format matching CoreGraphics `byteOrder32Little | noneSkipFirst`.
    public static let bgra32LittleEndian = RFBPixelFormat(
        bitsPerPixel: 32,
        depth: 24,
        bigEndian: false,
        trueColor: true,
        redMax: 255,
        greenMax: 255,
        blueMax: 255,
        redShift: 16,
        greenShift: 8,
        blueShift: 0
    )

    public var bytesPerPixel: Int {
        Int(bitsPerPixel) / 8
    }

    /// Encodes this pixel format into its 16-byte RFB wire representation.
    public func encode() -> Data {
        var data = Data(capacity: 16)
        data.append(bitsPerPixel)
        data.append(depth)
        data.append(bigEndian ? 1 : 0)
        data.append(trueColor ? 1 : 0)
        data.appendBigEndian(redMax)
        data.appendBigEndian(greenMax)
        data.appendBigEndian(blueMax)
        data.append(redShift)
        data.append(greenShift)
        data.append(blueShift)
        data.append(contentsOf: [0, 0, 0]) // 3 padding bytes
        return data
    }

    /// Parses a 16-byte RFB pixel format structure.
    public static func decode(from data: Data) throws -> RFBPixelFormat {
        guard data.count >= 16 else { throw RFBError.invalidServerInit }
        let b = Array(data.prefix(16))
        return RFBPixelFormat(
            bitsPerPixel: b[0],
            depth: b[1],
            bigEndian: b[2] != 0,
            trueColor: b[3] != 0,
            redMax: UInt16(b[4]) << 8 | UInt16(b[5]),
            greenMax: UInt16(b[6]) << 8 | UInt16(b[7]),
            blueMax: UInt16(b[8]) << 8 | UInt16(b[9]),
            redShift: b[10],
            greenShift: b[11],
            blueShift: b[12]
        )
    }
}

/// RFB ServerInit message per RFC 6143 §7.3.2.
public struct RFBServerInit: Sendable, Equatable {
    public let width: UInt16
    public let height: UInt16
    public let pixelFormat: RFBPixelFormat
    public let desktopName: String

    public init(width: UInt16, height: UInt16, pixelFormat: RFBPixelFormat, desktopName: String) {
        self.width = width
        self.height = height
        self.pixelFormat = pixelFormat
        self.desktopName = desktopName
    }

    /// Parses the fixed 24-byte ServerInit header and returns `(width, height, pixelFormat, nameLength)`.
    public static func parseHeader(_ data: Data) throws -> (width: UInt16, height: UInt16, pixelFormat: RFBPixelFormat, nameLength: UInt32) {
        guard data.count == 24 else { throw RFBError.invalidServerInit }
        let b = Array(data)
        let width = UInt16(b[0]) << 8 | UInt16(b[1])
        let height = UInt16(b[2]) << 8 | UInt16(b[3])
        let format = try RFBPixelFormat.decode(from: Data(b[4..<20]))
        let nameLength = UInt32(b[20]) << 24 | UInt32(b[21]) << 16 | UInt32(b[22]) << 8 | UInt32(b[23])
        return (width, height, format, nameLength)
    }

    /// Parses a complete ServerInit payload (24-byte header + name bytes).
    public static func decode(from data: Data) throws -> RFBServerInit {
        guard data.count >= 24 else { throw RFBError.invalidServerInit }
        let header = try parseHeader(Data(data.prefix(24)))
        let nameLen = Int(header.nameLength)
        guard data.count >= 24 + nameLen else { throw RFBError.invalidServerInit }
        let nameData = data.subdata(in: 24..<(24 + nameLen))
        let name = String(data: nameData, encoding: .utf8)
            ?? String(data: nameData, encoding: .isoLatin1)
            ?? ""
        return RFBServerInit(
            width: header.width,
            height: header.height,
            pixelFormat: header.pixelFormat,
            desktopName: name
        )
    }
}

/// Supported RFB rectangle encodings and pseudo-encodings per RFC 6143 §7.7 & ExtendedDesktopSize.
public enum RFBEncoding: Int32, Sendable, Equatable {
    case raw = 0
    case copyRect = 1
    case zlib = 6
    case zrle = 16
    case desktopSize = -223
    case extendedDesktopSize = -308
}

/// RFB screen descriptor (16 bytes) used by ExtendedDesktopSize (-308) and SetDesktopSize (251).
public struct RFBScreen: Sendable, Equatable {
    public let id: UInt32
    public let x: UInt16
    public let y: UInt16
    public let width: UInt16
    public let height: UInt16
    public let flags: UInt32

    public init(id: UInt32, x: UInt16, y: UInt16, width: UInt16, height: UInt16, flags: UInt32) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.flags = flags
    }

    /// Encodes this screen entry into its 16-byte big-endian RFB wire representation.
    public func encode() -> Data {
        var data = Data(capacity: 16)
        data.appendBigEndian(id)
        data.appendBigEndian(x)
        data.appendBigEndian(y)
        data.appendBigEndian(width)
        data.appendBigEndian(height)
        data.appendBigEndian(flags)
        return data
    }

    /// Decodes a 16-byte big-endian RFB screen entry.
    public static func decode(from data: Data) throws -> RFBScreen {
        guard data.count >= 16 else { throw RFBError.invalidRectangleHeader }
        return RFBScreen(
            id: data.readUInt32BE(at: 0),
            x: data.readUInt16BE(at: 4),
            y: data.readUInt16BE(at: 6),
            width: data.readUInt16BE(at: 8),
            height: data.readUInt16BE(at: 10),
            flags: data.readUInt32BE(at: 12)
        )
    }
}

/// Header for a single rectangle inside a FramebufferUpdate message (12 bytes).
public struct RFBRectangleHeader: Sendable, Equatable {
    public let x: UInt16
    public let y: UInt16
    public let width: UInt16
    public let height: UInt16
    public let encodingRawValue: Int32

    public var encoding: RFBEncoding? {
        RFBEncoding(rawValue: encodingRawValue)
    }

    public init(x: UInt16, y: UInt16, width: UInt16, height: UInt16, encodingRawValue: Int32) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.encodingRawValue = encodingRawValue
    }

    public static func decode(from data: Data) throws -> RFBRectangleHeader {
        guard data.count == 12 else { throw RFBError.invalidRectangleHeader }
        let b = Array(data)
        let x = UInt16(b[0]) << 8 | UInt16(b[1])
        let y = UInt16(b[2]) << 8 | UInt16(b[3])
        let width = UInt16(b[4]) << 8 | UInt16(b[5])
        let height = UInt16(b[6]) << 8 | UInt16(b[7])
        let rawEnc = UInt32(b[8]) << 24 | UInt32(b[9]) << 16 | UInt32(b[10]) << 8 | UInt32(b[11])
        return RFBRectangleHeader(
            x: x,
            y: y,
            width: width,
            height: height,
            encodingRawValue: Int32(bitPattern: rawEnc)
        )
    }
}

/// Server-to-client message type identifiers per RFC 6143 §7.6.
public enum RFBServerMessageType: UInt8, Sendable, Equatable {
    case framebufferUpdate = 0
    case setColourMapEntries = 1
    case bell = 2
    case serverCutText = 3
}

/// Client-to-server wire message encoders per RFC 6143 §7.3.1 & §7.5.
public enum RFBClientMessage: Sendable {
    /// ClientInit (1 byte: shared-flag).
    public static func clientInit(shared: Bool = true) -> Data {
        Data([shared ? 1 : 0])
    }

    /// SetPixelFormat (message type 0, 20 bytes).
    public static func setPixelFormat(_ format: RFBPixelFormat) -> Data {
        var data = Data(capacity: 20)
        data.append(contentsOf: [0, 0, 0, 0]) // type 0 + 3 pad bytes
        data.append(format.encode())
        return data
    }

    /// SetEncodings (message type 2).
    public static func setEncodings(_ encodings: [RFBEncoding]) -> Data {
        var data = Data(capacity: 4 + encodings.count * 4)
        data.append(2)
        data.append(0) // padding
        data.appendBigEndian(UInt16(encodings.count))
        for enc in encodings {
            data.appendBigEndian(UInt32(bitPattern: enc.rawValue))
        }
        return data
    }

    /// FramebufferUpdateRequest (message type 3, 10 bytes).
    public static func framebufferUpdateRequest(
        incremental: Bool,
        x: UInt16,
        y: UInt16,
        width: UInt16,
        height: UInt16
    ) -> Data {
        var data = Data(capacity: 10)
        data.append(3)
        data.append(incremental ? 1 : 0)
        data.appendBigEndian(x)
        data.appendBigEndian(y)
        data.appendBigEndian(width)
        data.appendBigEndian(height)
        return data
    }

    /// KeyEvent (message type 4, 8 bytes).
    public static func keyEvent(down: Bool, keysym: UInt32) -> Data {
        var data = Data(capacity: 8)
        data.append(4)
        data.append(down ? 1 : 0)
        data.append(contentsOf: [0, 0]) // 2 padding bytes
        data.appendBigEndian(keysym)
        return data
    }

    /// PointerEvent (message type 5, 6 bytes).
    public static func pointerEvent(buttonMask: UInt8, x: UInt16, y: UInt16) -> Data {
        var data = Data(capacity: 6)
        data.append(5)
        data.append(buttonMask)
        data.appendBigEndian(x)
        data.appendBigEndian(y)
        return data
    }

    /// ClientCutText (message type 6, Latin-1 encoded per RFC 6143 §7.5.6).
    public static func clientCutText(_ text: String) -> Data {
        let textBytes = text.data(using: .isoLatin1) ?? Data(text.utf8)
        var data = Data(capacity: 8 + textBytes.count)
        data.append(contentsOf: [6, 0, 0, 0]) // type 6 + 3 pad bytes
        data.appendBigEndian(UInt32(textBytes.count))
        data.append(textBytes)
        return data
    }

    /// SetDesktopSize (message type 251) per RFB ExtendedDesktopSize specification.
    public static func setDesktopSize(width: UInt16, height: UInt16, screens: [RFBScreen]) -> Data {
        let clampedScreens = screens.prefix(Int(UInt8.max))
        var data = Data(capacity: 8 + clampedScreens.count * 16)
        data.append(251) // message type
        data.append(0) // padding
        data.appendBigEndian(width)
        data.appendBigEndian(height)
        data.append(UInt8(clampedScreens.count))
        data.append(0) // padding
        for screen in clampedScreens {
            data.append(screen.encode())
        }
        return data
    }
}

// MARK: - Big-Endian Data Helpers

extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    mutating func appendBigEndian(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    func readUInt16BE(at offset: Int) -> UInt16 {
        let i = index(startIndex, offsetBy: offset)
        return (UInt16(self[i]) << 8) | UInt16(self[index(after: i)])
    }

    func readUInt32BE(at offset: Int) -> UInt32 {
        let i0 = index(startIndex, offsetBy: offset)
        let i1 = index(after: i0)
        let i2 = index(after: i1)
        let i3 = index(after: i2)
        return (UInt32(self[i0]) << 24)
            | (UInt32(self[i1]) << 16)
            | (UInt32(self[i2]) << 8)
            | UInt32(self[i3])
    }
}
