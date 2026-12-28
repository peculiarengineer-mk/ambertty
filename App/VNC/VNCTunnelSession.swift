import CoreGraphics
import Foundation
import Observation
import os
import SSHKit
import Store
import VNCKit

/// Orchestrates an ephemeral SSH `-L` local port forward and a `VNCClient` session for a remote desktop.
@MainActor
@Observable
final class VNCTunnelSession {
    enum State: Equatable {
        case idle
        case tunneling
        case connecting
        case awaitingPassword
        case connected(desktopName: String, width: Int, height: Int)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var currentImage: CGImage?
    private(set) var remotePort: UInt16 = 5900
    private(set) var remoteHost: String = "127.0.0.1"
    private(set) var username: String = ""
    private(set) var authRequiresUsername: Bool = false
    var viewOnly: Bool = false
    private(set) var isPostQuantumTunnel: Bool = false
    private(set) var isDirectConnection: Bool = false
    private(set) var supportsRemoteResize: Bool = false
    private(set) var lastClipboardText: String?

    var ctrlLatched: Bool = false
    var altLatched: Bool = false
    var cmdLatched: Bool = false

    /// Thread-safe box holding resources that must be torn down even from nonisolated `deinit`.
    private final class TeardownBox: @unchecked Sendable {
        struct Resources {
            var connection: SSHConnection?
            var activeForwardID: UUID?
            var client: VNCClient?
            var connectTask: Task<Void, Never>?
            var eventTask: Task<Void, Never>?
        }

        let lock = OSAllocatedUnfairLock(initialState: Resources())

        func takeAll() -> Resources {
            lock.withLock { state in
                let copy = state
                state = Resources()
                return copy
            }
        }
    }

    private let teardownBox = TeardownBox()
    private var activeHostID: UUID?
    private var activeSavedConnection: VNCSavedConnection?
    private var credentialsContinuation: CheckedContinuation<VNCCredentials?, Never>?
    private var skipKeychainOnNextAuth: Bool = false
    private var lastAuthUsedKeychain: Bool = false

    deinit {
        let resources = teardownBox.takeAll()
        resources.connectTask?.cancel()
        resources.eventTask?.cancel()
        if resources.client != nil || (resources.connection != nil && resources.activeForwardID != nil) {
            let client = resources.client
            let connection = resources.connection
            let forwardID = resources.activeForwardID
            Task.detached(priority: .utility) {
                if let client {
                    await client.disconnect()
                }
                if let connection, let forwardID {
                    await connection.stopLocalForward(id: forwardID)
                }
            }
        }
    }

    /// Starts an ephemeral SSH `-L` tunnel and connects `VNCClient` through `127.0.0.1`.
    func connect(
        connection: SSHConnection,
        hostID: UUID,
        hostLabel: String,
        config: VNCHostConfig,
        savedConnection: VNCSavedConnection? = nil,
        defaultUsername: String = ""
    ) {
        let connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performConnect(
                connection: connection,
                hostID: hostID,
                hostLabel: hostLabel,
                config: config,
                savedConnection: savedConnection,
                defaultUsername: defaultUsername
            )
        }
        teardownBox.lock.withLock { $0.connectTask?.cancel(); $0.connectTask = connectTask }
    }

    /// Connects `VNCClient` directly to `(hostname, port)` without creating an SSH `-L` tunnel.
    func connectDirect(
        hostID: UUID,
        hostLabel: String,
        hostname: String,
        port: UInt16,
        username: String = "",
        viewOnly: Bool,
        savedConnection: VNCSavedConnection? = nil
    ) {
        let trimmedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        activeHostID = hostID
        activeSavedConnection = savedConnection
        remoteHost = trimmedHost
        remotePort = port
        self.username = trimmedUser
        self.authRequiresUsername = false
        self.viewOnly = viewOnly
        isPostQuantumTunnel = false
        isDirectConnection = true
        supportsRemoteResize = false
        currentImage = nil
        state = .connecting

        let connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performConnectDirect(
                hostID: hostID,
                hostLabel: hostLabel,
                hostname: trimmedHost,
                port: port,
                username: trimmedUser,
                viewOnly: viewOnly,
                savedConnection: savedConnection
            )
        }
        teardownBox.lock.withLock { $0.connectTask?.cancel(); $0.connectTask = connectTask }
    }

    /// Disconnects the VNC client and always tears down the active SSH `-L` local port forward.
    func disconnect() async {
        resolvePendingCredentials(with: nil)
        clearModifierLatches()

        let resources = teardownBox.takeAll()
        resources.connectTask?.cancel()
        resources.eventTask?.cancel()

        if let client = resources.client {
            await client.disconnect()
        }
        if let connection = resources.connection, let forwardID = resources.activeForwardID {
            await connection.stopLocalForward(id: forwardID)
        }

        currentImage = nil
        isPostQuantumTunnel = false
        isDirectConnection = false
        supportsRemoteResize = false
        authRequiresUsername = false
        if state != .idle {
            state = .idle
        }
    }

    /// Submits credentials (optional username for ARD + password) to an awaiting VNC authentication challenge.
    func submitCredentials(username: String, password: String, saveCredentials: Bool) {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if authRequiresUsername || !trimmedUser.isEmpty {
            self.username = trimmedUser
        }

        if saveCredentials, let hostID = activeHostID {
            if !password.isEmpty {
                try? KeychainStore().saveVNCPassword(
                    password,
                    for: hostID,
                    synchronizable: AppContainer.syncEnabledAtLaunch
                )
            }
            if authRequiresUsername && !trimmedUser.isEmpty {
                if var saved = activeSavedConnection {
                    saved.username = trimmedUser
                    saved.updatedAt = Date()
                    VNCSavedConnectionStore.upsert(saved)
                    activeSavedConnection = saved
                } else {
                    var prefs = VNCPreferencesStore.load(for: hostID)
                    prefs.username = trimmedUser
                    VNCPreferencesStore.save(prefs, for: hostID)
                }
            }
        }

        skipKeychainOnNextAuth = false
        if state == .awaitingPassword {
            state = .connecting
        }
        resolvePendingCredentials(with: VNCCredentials(username: trimmedUser, password: password))
    }

    /// Submits a password to an awaiting VNC authentication challenge.
    func submitPassword(_ password: String, saveToKeychain: Bool) {
        submitCredentials(username: username, password: password, saveCredentials: saveToKeychain)
    }

    /// Cancels an awaiting VNC credential prompt.
    func cancelPasswordPrompt() {
        resolvePendingCredentials(with: nil)
    }

    // MARK: - Input Forwarding (no-op when viewOnly == true)

    func sendPointer(x: UInt16, y: UInt16, buttonMask: UInt8) {
        guard !viewOnly, let client = activeClient else { return }
        Task {
            await client.sendPointerEvent(x: Int(x), y: Int(y), buttonMask: buttonMask)
        }
    }

    func sendKey(keysym: UInt32, down: Bool) {
        guard !viewOnly, let client = activeClient else { return }
        Task {
            await client.sendKeyEvent(keysym: keysym, down: down)
        }
    }

    func sendText(_ text: String) {
        guard !viewOnly, let client = activeClient else { return }
        let keysyms = VNCKeysym.keysyms(for: text)
        guard !keysyms.isEmpty else { return }
        let modifiers = consumeLatchedModifiers()

        Task {
            for mod in modifiers {
                await client.sendKeyEvent(keysym: mod.keysym, down: true)
            }
            for keysym in keysyms {
                await client.sendKeyEvent(keysym: keysym, down: true)
                await client.sendKeyEvent(keysym: keysym, down: false)
            }
            for mod in modifiers.reversed() {
                await client.sendKeyEvent(keysym: mod.keysym, down: false)
            }
        }
    }

    func sendSpecialKey(_ key: VNCSpecialKey) {
        guard !viewOnly, let client = activeClient else { return }
        let modifiers = consumeLatchedModifiers()

        Task {
            for mod in modifiers {
                await client.sendKeyEvent(keysym: mod.keysym, down: true)
            }
            await client.sendKeyEvent(keysym: key.keysym, down: true)
            await client.sendKeyEvent(keysym: key.keysym, down: false)
            for mod in modifiers.reversed() {
                await client.sendKeyEvent(keysym: mod.keysym, down: false)
            }
        }
    }

    /// Sends a special key chord with explicit modifiers (e.g. `Ctrl+Left` for switching Spaces)
    /// without altering latched toolbar modifier keys.
    func sendModifiedSpecialKey(_ key: VNCSpecialKey, modifiers: [VNCSpecialKey]) {
        guard !viewOnly, let client = activeClient else { return }

        Task {
            for mod in modifiers {
                await client.sendKeyEvent(keysym: mod.keysym, down: true)
            }
            await client.sendKeyEvent(keysym: key.keysym, down: true)
            await client.sendKeyEvent(keysym: key.keysym, down: false)
            for mod in modifiers.reversed() {
                await client.sendKeyEvent(keysym: mod.keysym, down: false)
            }
        }
    }

    func sendCtrlAltDel() {
        guard !viewOnly, let client = activeClient else { return }
        clearModifierLatches()

        Task {
            await client.sendKeyEvent(keysym: VNCSpecialKey.controlLeft.keysym, down: true)
            await client.sendKeyEvent(keysym: VNCSpecialKey.altLeft.keysym, down: true)
            await client.sendKeyEvent(keysym: VNCSpecialKey.delete.keysym, down: true)
            await client.sendKeyEvent(keysym: VNCSpecialKey.delete.keysym, down: false)
            await client.sendKeyEvent(keysym: VNCSpecialKey.altLeft.keysym, down: false)
            await client.sendKeyEvent(keysym: VNCSpecialKey.controlLeft.keysym, down: false)
        }
    }

    func sendClipboard(_ text: String) {
        guard !viewOnly, let client = activeClient else { return }
        Task {
            await client.sendClipboard(text)
        }
    }

    func requestFullRefresh() {
        guard let client = activeClient else { return }
        Task {
            await client.requestFullRefresh()
        }
    }

    func requestDesktopSize(width: Int, height: Int) {
        guard let client = activeClient else { return }
        Task {
            await client.requestDesktopSize(width: width, height: height)
        }
    }

    // MARK: - Private Connection Lifecycle

    private var activeClient: VNCClient? {
        teardownBox.lock.withLock { $0.client }
    }

    private func teardownPreviousSession() async {
        resolvePendingCredentials(with: nil)
        clearModifierLatches()
        let previous = teardownBox.lock.withLock { state -> TeardownBox.Resources in
            let copy = TeardownBox.Resources(
                connection: state.connection,
                activeForwardID: state.activeForwardID,
                client: state.client,
                connectTask: nil,
                eventTask: state.eventTask
            )
            state.connection = nil
            state.activeForwardID = nil
            state.client = nil
            state.eventTask = nil
            return copy
        }
        previous.eventTask?.cancel()
        if let prevClient = previous.client {
            await prevClient.disconnect()
        }
        if let prevConn = previous.connection, let prevID = previous.activeForwardID {
            await prevConn.stopLocalForward(id: prevID)
        }
    }

    private func performConnect(
        connection: SSHConnection,
        hostID: UUID,
        hostLabel: String,
        config: VNCHostConfig,
        savedConnection: VNCSavedConnection?,
        defaultUsername: String
    ) async {
        // Tear down any prior session/tunnel before opening a new one.
        await teardownPreviousSession()

        guard !Task.isCancelled else { return }

        let resolvedUsername: String = {
            let configUser = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !configUser.isEmpty { return configUser }
            let savedUser = savedConnection?.username.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !savedUser.isEmpty { return savedUser }
            return defaultUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        }()

        activeHostID = hostID
        activeSavedConnection = savedConnection
        remoteHost = config.remoteHost
        remotePort = config.remotePort
        username = resolvedUsername
        authRequiresUsername = false
        viewOnly = config.viewOnly
        isDirectConnection = false
        supportsRemoteResize = false
        currentImage = nil
        state = .tunneling

        let algorithms = await connection.negotiatedAlgorithms()
        isPostQuantumTunnel = algorithms?.isPostQuantum ?? false

        let rule = PortForwardRule(
            name: "VNC (\(hostLabel))",
            localPort: 0,
            remoteHost: config.remoteHost,
            remotePort: config.remotePort
        )

        let activeForward: ActivePortForward
        do {
            activeForward = try await connection.startLocalForward(rule)
        } catch {
            if !Task.isCancelled {
                state = .failed("SSH tunnel failed: \(error.localizedDescription)")
            }
            return
        }

        if Task.isCancelled {
            await connection.stopLocalForward(id: activeForward.id)
            return
        }

        let client = VNCClient()
        teardownBox.lock.withLock {
            $0.connection = connection
            $0.activeForwardID = activeForward.id
            $0.client = client
        }

        state = .connecting

        let eventTask = Task { @MainActor [weak self] in
            for await event in client.events {
                guard let self, !Task.isCancelled else { break }
                self.handleClientEvent(event)
            }
        }
        teardownBox.lock.withLock { $0.eventTask = eventTask }

        lastAuthUsedKeychain = false
        do {
            try await client.connect(
                host: "127.0.0.1",
                port: activeForward.boundLocalPort,
                credentialsProvider: { [weak self] requiresUsername in
                    guard let self else { return nil }
                    return await self.requestCredentials(for: hostID, requiresUsername: requiresUsername)
                }
            )
        } catch {
            if case RFBError.authenticationFailed = error, lastAuthUsedKeychain {
                skipKeychainOnNextAuth = true
            }

            let cancelled = Task.isCancelled || (error as? RFBError) == .authenticationCancelled
            let failureMessage = error.localizedDescription

            // Always tear down the local forward and VNC client on connect failure so no tunnel leaks.
            eventTask.cancel()
            await client.disconnect()
            await connection.stopLocalForward(id: activeForward.id)
            teardownBox.lock.withLock {
                if $0.activeForwardID == activeForward.id {
                    $0.connection = nil
                    $0.activeForwardID = nil
                    $0.client = nil
                    $0.eventTask = nil
                }
            }

            if !Task.isCancelled {
                state = cancelled ? .idle : .failed(failureMessage)
            }
        }
    }

    private func performConnectDirect(
        hostID: UUID,
        hostLabel: String,
        hostname: String,
        port: UInt16,
        username: String,
        viewOnly: Bool,
        savedConnection: VNCSavedConnection?
    ) async {
        _ = hostLabel
        await teardownPreviousSession()

        guard !Task.isCancelled else { return }

        guard !hostname.isEmpty else {
            state = .failed("Hostname cannot be empty.")
            return
        }

        activeHostID = hostID
        activeSavedConnection = savedConnection
        remoteHost = hostname
        remotePort = port
        self.username = username
        self.authRequiresUsername = false
        self.viewOnly = viewOnly
        isPostQuantumTunnel = false
        isDirectConnection = true
        supportsRemoteResize = false
        currentImage = nil
        state = .connecting

        let client = VNCClient()
        teardownBox.lock.withLock {
            $0.connection = nil
            $0.activeForwardID = nil
            $0.client = client
        }

        let eventTask = Task { @MainActor [weak self] in
            for await event in client.events {
                guard let self, !Task.isCancelled else { break }
                self.handleClientEvent(event)
            }
        }
        teardownBox.lock.withLock { $0.eventTask = eventTask }

        lastAuthUsedKeychain = false
        do {
            try await client.connect(
                host: hostname,
                port: port,
                credentialsProvider: { [weak self] requiresUsername in
                    guard let self else { return nil }
                    return await self.requestCredentials(for: hostID, requiresUsername: requiresUsername)
                }
            )
        } catch {
            if case RFBError.authenticationFailed = error, lastAuthUsedKeychain {
                skipKeychainOnNextAuth = true
            }

            let cancelled = Task.isCancelled || (error as? RFBError) == .authenticationCancelled
            let failureMessage = error.localizedDescription

            eventTask.cancel()
            await client.disconnect()
            teardownBox.lock.withLock {
                if $0.client === client {
                    $0.client = nil
                    $0.eventTask = nil
                }
            }

            if !Task.isCancelled {
                state = cancelled ? .idle : .failed(failureMessage)
            }
        }
    }

    private func handleClientEvent(_ event: VNCClientEvent) {
        switch event {
        case .stateChanged(let clientState):
            switch clientState {
            case .disconnected:
                if case .connected = state {
                    state = .idle
                }
            case .connecting:
                if state != .awaitingPassword {
                    state = .connecting
                }
            case .awaitingPassword:
                if credentialsContinuation != nil {
                    authRequiresUsername = false
                    state = .awaitingPassword
                }
            case .awaitingCredentials(let requiresUsername):
                if credentialsContinuation != nil {
                    authRequiresUsername = requiresUsername
                    state = .awaitingPassword
                }
            case .connected(let desktopName, let width, let height):
                state = .connected(desktopName: desktopName, width: width, height: height)
                if let client = activeClient {
                    Task { @MainActor [weak self] in
                        let supported = await client.supportsRemoteResize
                        guard let self, self.activeClient === client else { return }
                        self.supportsRemoteResize = supported
                    }
                }
            case .failed(let message):
                state = .failed(message)
            }
        case .framebufferUpdated(let image):
            currentImage = image
        case .clipboardReceived(let text):
            lastClipboardText = text
        case .bell:
            AppHaptics.notify(.warning)
        }
    }

    private func requestCredentials(for hostID: UUID, requiresUsername: Bool) async -> VNCCredentials? {
        authRequiresUsername = requiresUsername

        if !skipKeychainOnNextAuth,
           let savedPassword = try? KeychainStore().readVNCPassword(for: hostID),
           !savedPassword.isEmpty {
            if requiresUsername {
                let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedUser.isEmpty {
                    lastAuthUsedKeychain = true
                    return VNCCredentials(username: trimmedUser, password: savedPassword)
                }
            } else {
                lastAuthUsedKeychain = true
                return VNCCredentials(username: "", password: savedPassword)
            }
        }

        lastAuthUsedKeychain = false
        state = .awaitingPassword
        return await withCheckedContinuation { (continuation: CheckedContinuation<VNCCredentials?, Never>) in
            self.credentialsContinuation = continuation
        }
    }

    private func resolvePendingCredentials(with credentials: VNCCredentials?) {
        guard let continuation = credentialsContinuation else { return }
        credentialsContinuation = nil
        continuation.resume(returning: credentials)
    }

    private func consumeLatchedModifiers() -> [VNCSpecialKey] {
        var mods: [VNCSpecialKey] = []
        if ctrlLatched { mods.append(.controlLeft) }
        if altLatched { mods.append(.altLeft) }
        if cmdLatched { mods.append(.superLeft) }
        clearModifierLatches()
        return mods
    }

    private func clearModifierLatches() {
        ctrlLatched = false
        altLatched = false
        cmdLatched = false
    }
}
