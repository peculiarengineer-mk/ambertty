import CoreGraphics
import Foundation
import Network
import os

/// Credentials supplied for VNC authentication.
/// `username` is used for Apple Remote Desktop (`ARD`, security type `30`) and ignored for standard `VNCAuth` (`2`).
public struct VNCCredentials: Sendable, Equatable {
    public let username: String
    public let password: String

    public init(username: String = "", password: String) {
        self.username = username
        self.password = password
    }
}

/// Connection lifecycle state for `VNCClient`.
public enum VNCClientState: Sendable, Equatable {
    case disconnected
    case connecting
    case awaitingPassword
    case awaitingCredentials(requiresUsername: Bool)
    case connected(desktopName: String, width: Int, height: Int)
    case failed(String)
}

/// Events emitted by `VNCClient.events`.
public enum VNCClientEvent: @unchecked Sendable {
    case stateChanged(VNCClientState)
    case framebufferUpdated(CGImage)
    case clipboardReceived(String)
    case bell
}

/// Async RFB 3.8 VNC client actor backed by `Network.framework` (`NWConnection`).
public actor VNCClient {
    /// Single-consumer event stream emitting state changes, framebuffer snapshots, clipboard text, and bell events.
    /// Finishes cleanly on `disconnect()`.
    public nonisolated let events: AsyncStream<VNCClientEvent>

    private let eventContinuation: AsyncStream<VNCClientEvent>.Continuation
    private var connection: RFBConnection?
    private var receiveTask: Task<Void, Never>?
    private var framebuffer = VNCFramebuffer(width: 0, height: 0)
    private var desktopName: String = ""
    private var supportsExtendedDesktopSize = false
    private var remoteScreens: [RFBScreen] = []

    public private(set) var state: VNCClientState = .disconnected

    /// Whether the connected VNC server advertised `ExtendedDesktopSize` (`-308`) support.
    public var supportsRemoteResize: Bool { supportsExtendedDesktopSize }

    public init() {
        var continuation: AsyncStream<VNCClientEvent>.Continuation!
        self.events = AsyncStream { cont in
            continuation = cont
        }
        self.eventContinuation = continuation
    }

    deinit {
        receiveTask?.cancel()
        connection?.cancel()
        eventContinuation.finish()
    }

    /// Connects to a VNC server, completes the RFB handshake and authentication,
    /// and starts the background framebuffer update loop.
    ///
    /// - Parameters:
    ///   - host: Hostname or IP address (defaults to `"127.0.0.1"` for SSH `-L` tunnels).
    ///   - port: TCP port (e.g. `5900` or local forwarded port).
    ///   - passwordProvider: Optional async closure invoked if the server requires `VNCAuth` (security type `2`).
    public func connect(
        host: String = "127.0.0.1",
        port: UInt16,
        passwordProvider: (@Sendable () async -> String?)? = nil
    ) async throws {
        let provider: (@Sendable (_ requiresUsername: Bool) async -> VNCCredentials?)?
        if let passwordProvider {
            provider = { _ in
                guard let password = await passwordProvider() else { return nil }
                return VNCCredentials(username: "", password: password)
            }
        } else {
            provider = nil
        }
        try await connect(host: host, port: port, credentialsProvider: provider)
    }

    /// Connects to a VNC server, completes the RFB handshake and authentication (including
    /// Apple Remote Desktop security type `30`), and starts the background framebuffer update loop.
    ///
    /// - Parameters:
    ///   - host: Hostname or IP address (defaults to `"127.0.0.1"` for SSH `-L` tunnels).
    ///   - port: TCP port (e.g. `5900` or local forwarded port).
    ///   - credentialsProvider: Async closure invoked when the server requires authentication.
    ///     `requiresUsername` is `true` for Apple Remote Desktop (`30`) and `false` for `VNCAuth` (`2`).
    public func connect(
        host: String = "127.0.0.1",
        port: UInt16,
        credentialsProvider: (@Sendable (_ requiresUsername: Bool) async -> VNCCredentials?)?
    ) async throws {
        // Tear down any previous connection without finishing the event stream
        receiveTask?.cancel()
        receiveTask = nil
        connection?.cancel()
        connection = nil
        framebuffer.resetStreams()
        supportsExtendedDesktopSize = false
        remoteScreens = []

        updateState(.connecting)

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            let err = RFBError.connectionFailed("Invalid port \(port)")
            updateState(.failed(err.localizedDescription))
            throw err
        }

        let conn = RFBConnection(host: NWEndpoint.Host(host), port: nwPort)
        self.connection = conn

        do {
            try await conn.start()

            // 1. ProtocolVersion handshake (RFC 6143 §7.1.1)
            let serverBanner = try await conn.readExact(12)
            let version = try RFBVersion.negotiate(serverBanner: serverBanner)
            try await conn.send(version.wireData)

            // 2. Security handshake (RFC 6143 §7.1.2 & §7.1.3 + Apple Remote Desktop)
            try await performSecurityHandshake(
                conn: conn,
                version: version,
                credentialsProvider: credentialsProvider
            )

            // 3. ClientInit & ServerInit (RFC 6143 §7.3)
            try await conn.send(RFBClientMessage.clientInit(shared: true))
            let initHeaderData = try await conn.readExact(24)
            let header = try RFBServerInit.parseHeader(initHeaderData)
            let nameData = header.nameLength > 0 ? try await conn.readExact(Int(header.nameLength)) : Data()
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""

            let width = Int(header.width)
            let height = Int(header.height)
            self.desktopName = name
            self.framebuffer.resize(width: width, height: height)

            // 4. Configure 32-bit BGRA little-endian pixel format and supported encodings
            try await conn.send(RFBClientMessage.setPixelFormat(.bgra32LittleEndian))
            try await conn.send(RFBClientMessage.setEncodings([
                .zrle,
                .zlib,
                .copyRect,
                .raw,
                .desktopSize,
                .extendedDesktopSize,
            ]))

            updateState(.connected(desktopName: name, width: width, height: height))

            // 5. Request initial full framebuffer update
            if width > 0 && height > 0 {
                try await conn.send(RFBClientMessage.framebufferUpdateRequest(
                    incremental: false,
                    x: 0,
                    y: 0,
                    width: header.width,
                    height: header.height
                ))
            }

            // 6. Start background server message loop
            self.receiveTask = Task { [weak self] in
                await self?.runReceiveLoop(conn: conn)
            }
        } catch {
            conn.cancel()
            if self.connection === conn {
                self.connection = nil
            }
            updateState(.failed(error.localizedDescription))
            throw error
        }
    }

    /// Sends a pointer movement / button event to the server.
    public func sendPointerEvent(x: Int, y: Int, buttonMask: UInt8) async {
        guard let conn = connection, case .connected = state else { return }
        let clampedX = UInt16(clamping: max(0, x))
        let clampedY = UInt16(clamping: max(0, y))
        try? await conn.send(RFBClientMessage.pointerEvent(buttonMask: buttonMask, x: clampedX, y: clampedY))
    }

    /// Sends a key press or release event using an X11 keysym.
    public func sendKeyEvent(keysym: UInt32, down: Bool) async {
        guard let conn = connection, case .connected = state else { return }
        try? await conn.send(RFBClientMessage.keyEvent(down: down, keysym: keysym))
    }

    /// Sends clipboard text (`ClientCutText`) to the server.
    public func sendClipboard(_ text: String) async {
        guard let conn = connection, case .connected = state else { return }
        try? await conn.send(RFBClientMessage.clientCutText(text))
    }

    /// Requests a remote framebuffer resize via RFB `SetDesktopSize` (message type `251`).
    /// No-op unless connected and the server advertised `ExtendedDesktopSize` (`-308`).
    public func requestDesktopSize(width: Int, height: Int) async {
        guard let conn = connection, case .connected = state, supportsExtendedDesktopSize else { return }
        let clampedW = min(max(width, 320), 7680) & ~1
        let clampedH = min(max(height, 320), 7680) & ~1
        let targetW = UInt16(clamping: clampedW)
        let targetH = UInt16(clamping: clampedH)
        let existingPrimary = remoteScreens.first
        let primaryScreen = RFBScreen(
            id: existingPrimary?.id ?? 1,
            x: 0,
            y: 0,
            width: targetW,
            height: targetH,
            flags: existingPrimary?.flags ?? 0
        )
        try? await conn.send(RFBClientMessage.setDesktopSize(
            width: targetW,
            height: targetH,
            screens: [primaryScreen]
        ))
    }

    /// Requests a full (non-incremental) framebuffer refresh from the server.
    public func requestFullRefresh() async {
        guard let conn = connection, case .connected = state else { return }
        let w = framebuffer.width
        let h = framebuffer.height
        guard w > 0, h > 0 else { return }
        try? await conn.send(RFBClientMessage.framebufferUpdateRequest(
            incremental: false,
            x: 0,
            y: 0,
            width: UInt16(clamping: w),
            height: UInt16(clamping: h)
        ))
    }

    /// Disconnects cleanly, cancels background I/O, and finishes the `events` stream.
    public func disconnect() async {
        receiveTask?.cancel()
        receiveTask = nil
        connection?.cancel()
        connection = nil
        framebuffer.resetStreams()
        supportsExtendedDesktopSize = false
        remoteScreens = []
        if state != .disconnected {
            updateState(.disconnected)
        }
        eventContinuation.finish()
    }

    // MARK: - Handshake Helpers

    private func performSecurityHandshake(
        conn: RFBConnection,
        version: RFBVersion,
        credentialsProvider: (@Sendable (_ requiresUsername: Bool) async -> VNCCredentials?)?
    ) async throws {
        let chosenSecurity: RFBSecurityType

        if version == .v3_3 {
            let secData = try await conn.readExact(4)
            let secValue = secData.readUInt32BE(at: 0)
            switch secValue {
            case 0:
                let reason = try await readReasonString(conn: conn)
                throw RFBError.securityFailed(reason)
            case 1:
                chosenSecurity = .none
            case 2:
                chosenSecurity = .vncAuth
            default:
                throw RFBError.unsupportedSecurityTypes([UInt8(clamping: secValue)])
            }
        } else {
            let countData = try await conn.readExact(1)
            let count = Int(countData[0])
            if count == 0 {
                let reason = try await readReasonString(conn: conn)
                throw RFBError.securityFailed(reason)
            }
            let offered = Array(try await conn.readExact(count))
            guard let selected = RFBSecurityType.selectPreferred(from: offered) else {
                throw RFBError.unsupportedSecurityTypes(offered)
            }
            chosenSecurity = selected
            try await conn.send(Data([chosenSecurity.rawValue]))
        }

        if chosenSecurity == .vncAuth {
            let challenge = try await conn.readExact(16)
            updateState(.awaitingPassword)
            guard let credentials = await credentialsProvider?(false) else {
                throw RFBError.authenticationCancelled
            }
            guard let response = VNCAuthDES.encryptChallenge(challenge, password: credentials.password) else {
                throw RFBError.authenticationFailed("Invalid VNC challenge length")
            }
            try await conn.send(response)
        } else if chosenSecurity == .appleRemoteDesktop {
            let header = try await conn.readExact(4)
            let generator = header.readUInt16BE(at: 0)
            let keyLength = Int(header.readUInt16BE(at: 2))
            guard (1...512).contains(keyLength) else {
                throw RFBError.authenticationFailed("Invalid ARD key length: \(keyLength)")
            }
            let payload = try await conn.readExact(2 * keyLength)
            let prime = Data(payload.prefix(keyLength))
            let serverPublicKey = Data(payload.suffix(keyLength))
            let challenge = try VNCARDChallenge(
                generator: generator,
                keyLength: keyLength,
                prime: prime,
                serverPublicKey: serverPublicKey
            )

            updateState(.awaitingCredentials(requiresUsername: true))
            guard let credentials = await credentialsProvider?(true) else {
                throw RFBError.authenticationCancelled
            }
            let response = try VNCAuthARD.makeResponse(
                challenge: challenge,
                username: credentials.username,
                password: credentials.password
            )
            try await conn.send(response)
        }

        // SecurityResult is always sent in RFB 3.8, and for VNCAuth / ARD in 3.3 / 3.7.
        if version == .v3_8 || chosenSecurity == .vncAuth || chosenSecurity == .appleRemoteDesktop {
            let resultData = try await conn.readExact(4)
            let result = resultData.readUInt32BE(at: 0)
            if result != 0 {
                if version == .v3_8 {
                    let reason = try await readReasonString(conn: conn)
                    throw RFBError.authenticationFailed(reason)
                } else {
                    throw RFBError.authenticationFailed("Authentication rejected by server")
                }
            }
        }
    }

    private func readReasonString(conn: RFBConnection) async throws -> String {
        let lenData = try await conn.readExact(4)
        let len = Int(lenData.readUInt32BE(at: 0))
        guard len > 0, len <= 65_536 else { return "Unknown error" }
        let strData = try await conn.readExact(len)
        return String(data: strData, encoding: .utf8)
            ?? String(data: strData, encoding: .isoLatin1)
            ?? "Unknown error"
    }

    // MARK: - Server Message Loop

    private func runReceiveLoop(conn: RFBConnection) async {
        do {
            while !Task.isCancelled {
                let typeData = try await conn.readExact(1)
                let rawType = typeData[0]
                guard let msgType = RFBServerMessageType(rawValue: rawType) else {
                    throw RFBError.unsupportedServerMessage(rawType)
                }

                switch msgType {
                case .framebufferUpdate:
                    try await handleFramebufferUpdate(conn: conn)

                case .setColourMapEntries:
                    // 1 pad byte + 2 firstColour + 2 numberOfColours
                    let header = try await conn.readExact(5)
                    let numColours = Int(header.readUInt16BE(at: 3))
                    if numColours > 0 {
                        _ = try await conn.readExact(numColours * 6)
                    }

                case .bell:
                    eventContinuation.yield(.bell)

                case .serverCutText:
                    // 3 pad bytes + 4 length
                    let header = try await conn.readExact(7)
                    let length = Int(header.readUInt32BE(at: 3))
                    let textData = length > 0 ? try await conn.readExact(length) : Data()
                    let text = String(data: textData, encoding: .isoLatin1)
                        ?? String(data: textData, encoding: .utf8)
                        ?? ""
                    eventContinuation.yield(.clipboardReceived(text))
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled && self.connection === conn {
                conn.cancel()
                self.connection = nil
                updateState(.failed(error.localizedDescription))
            }
        }
    }

    private func handleFramebufferUpdate(conn: RFBConnection) async throws {
        // 1 pad byte + 2 numberOfRectangles
        let header = try await conn.readExact(3)
        let rectCount = Int(header.readUInt16BE(at: 1))
        var resized = false

        for _ in 0..<rectCount {
            let rectHeaderData = try await conn.readExact(12)
            let rect = try RFBRectangleHeader.decode(from: rectHeaderData)
            guard let encoding = rect.encoding else {
                throw RFBError.unsupportedEncoding(rect.encodingRawValue)
            }

            let rx = Int(rect.x)
            let ry = Int(rect.y)
            let rw = Int(rect.width)
            let rh = Int(rect.height)

            switch encoding {
            case .raw:
                let byteCount = rw * rh * 4
                let pixelData = byteCount > 0 ? try await conn.readExact(byteCount) : Data()
                framebuffer.applyRaw(x: rx, y: ry, width: rw, height: rh, data: pixelData)

            case .copyRect:
                let srcData = try await conn.readExact(4)
                let srcX = Int(srcData.readUInt16BE(at: 0))
                let srcY = Int(srcData.readUInt16BE(at: 2))
                framebuffer.applyCopyRect(destX: rx, destY: ry, width: rw, height: rh, srcX: srcX, srcY: srcY)

            case .zlib:
                let lenData = try await conn.readExact(4)
                let len = Int(lenData.readUInt32BE(at: 0))
                let compressed = len > 0 ? try await conn.readExact(len) : Data()
                try framebuffer.applyZlib(x: rx, y: ry, width: rw, height: rh, compressedData: compressed)

            case .zrle:
                let lenData = try await conn.readExact(4)
                let len = Int(lenData.readUInt32BE(at: 0))
                let compressed = len > 0 ? try await conn.readExact(len) : Data()
                try framebuffer.applyZRLE(x: rx, y: ry, width: rw, height: rh, compressedData: compressed)

            case .desktopSize:
                framebuffer.resize(width: rw, height: rh)
                resized = true
                updateState(.connected(desktopName: desktopName, width: rw, height: rh))

            case .extendedDesktopSize:
                // 1 byte number-of-screens + 3 pad bytes
                let extHeader = try await conn.readExact(4)
                let numberOfScreens = Int(extHeader[0])
                var decodedScreens: [RFBScreen] = []
                if numberOfScreens > 0 {
                    let screensData = try await conn.readExact(numberOfScreens * 16)
                    decodedScreens.reserveCapacity(numberOfScreens)
                    for i in 0..<numberOfScreens {
                        let start = i * 16
                        let slice = screensData.subdata(in: start..<(start + 16))
                        decodedScreens.append(try RFBScreen.decode(from: slice))
                    }
                }
                supportsExtendedDesktopSize = true
                remoteScreens = decodedScreens
                if rw > 0 && rh > 0 {
                    framebuffer.resize(width: rw, height: rh)
                    resized = true
                    updateState(.connected(desktopName: desktopName, width: rw, height: rh))
                }
            }
        }

        if let image = framebuffer.makeCGImage() {
            eventContinuation.yield(.framebufferUpdated(image))
        }

        let w = framebuffer.width
        let h = framebuffer.height
        if w > 0 && h > 0 {
            try await conn.send(RFBClientMessage.framebufferUpdateRequest(
                incremental: !resized,
                x: 0,
                y: 0,
                width: UInt16(clamping: w),
                height: UInt16(clamping: h)
            ))
        }
    }

    private func updateState(_ newState: VNCClientState) {
        self.state = newState
        eventContinuation.yield(.stateChanged(newState))
    }
}

// MARK: - Buffered NWConnection Transport

/// Internal buffered TCP transport over `Network.framework` (`NWConnection`).
final class RFBConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.ambertty.vnckit.connection")
    private var readBuffer: [UInt8] = []
    private var readOffset: Int = 0

    init(host: NWEndpoint.Host, port: NWEndpoint.Port) {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        self.connection = NWConnection(host: host, port: port, using: params)
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            @Sendable func finish(_ result: Result<Void, Error>) {
                let shouldResume = resumed.withLock { already in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldResume {
                    continuation.resume(with: result)
                }
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.success(()))
                case .failed(let error):
                    finish(.failure(RFBError.connectionFailed(error.localizedDescription)))
                case .cancelled:
                    finish(.failure(RFBError.connectionClosed))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: RFBError.connectionFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func readExact(_ count: Int) async throws -> Data {
        guard count > 0 else { return Data() }

        while (readBuffer.count - readOffset) < count {
            let chunk = try await receiveChunk()
            if chunk.isEmpty {
                throw RFBError.connectionClosed
            }
            readBuffer.append(contentsOf: chunk)
        }

        let end = readOffset + count
        let result = Data(readBuffer[readOffset..<end])
        readOffset = end

        // Periodically compact consumed prefix
        if readOffset >= 65_536 && readOffset >= readBuffer.count / 2 {
            readBuffer.removeFirst(readOffset)
            readOffset = 0
        } else if readOffset == readBuffer.count {
            readBuffer.removeAll(keepingCapacity: true)
            readOffset = 0
        }

        return result
    }

    func cancel() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    private func receiveChunk() async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: RFBError.connectionFailed(error.localizedDescription))
                    return
                }
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                    return
                }
                if isComplete {
                    continuation.resume(throwing: RFBError.connectionClosed)
                    return
                }
                continuation.resume(returning: Data())
            }
        }
    }
}
