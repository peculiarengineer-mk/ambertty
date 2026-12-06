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
    var viewOnly: Bool = false
    private(set) var isPostQuantumTunnel: Bool = false
    private(set) var isDirectConnection: Bool = false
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
    private var passwordContinuation: CheckedContinuation<String?, Never>?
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
        config: VNCHostConfig
    ) {
        let connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performConnect(
                connection: connection,
                hostID: hostID,
                hostLabel: hostLabel,
                config: config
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
        viewOnly: Bool
    ) {
        let trimmedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        activeHostID = hostID
        remoteHost = trimmedHost
        remotePort = port
        self.viewOnly = viewOnly
        isPostQuantumTunnel = false
        isDirectConnection = true
        currentImage = nil
        state = .connecting

        let connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performConnectDirect(
                hostID: hostID,
                hostLabel: hostLabel,
                hostname: trimmedHost,
                port: port,
                viewOnly: viewOnly
            )
        }
        teardownBox.lock.withLock { $0.connectTask?.cancel(); $0.connectTask = connectTask }
    }

    /// Disconnects the VNC client and always tears down the active SSH `-L` local port forward.
    func disconnect() async {
        resolvePendingPassword(with: nil)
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
        if state != .idle {
            state = .idle
        }
    }

    /// Submits a password to an awaiting VNC authentication challenge.
    func submitPassword(_ password: String, saveToKeychain: Bool) {
        if saveToKeychain, let hostID = activeHostID, !password.isEmpty {
            try? KeychainStore().saveVNCPassword(
                password,
                for: hostID,
                synchronizable: AppContainer.syncEnabledAtLaunch
            )
        }
        skipKeychainOnNextAuth = false
        if state == .awaitingPassword {
            state = .connecting
        }
        resolvePendingPassword(with: password)
    }

    /// Cancels an awaiting VNC password prompt.
    func cancelPasswordPrompt() {
        resolvePendingPassword(with: nil)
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

    // MARK: - Private Connection Lifecycle

    private var activeClient: VNCClient? {
        teardownBox.lock.withLock { $0.client }
    }

    private func teardownPreviousSession() async {
        resolvePendingPassword(with: nil)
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
        config: VNCHostConfig
    ) async {
        // Tear down any prior session/tunnel before opening a new one.
        await teardownPreviousSession()

        guard !Task.isCancelled else { return }

        activeHostID = hostID
        remoteHost = config.remoteHost
        remotePort = config.remotePort
        viewOnly = config.viewOnly
        isDirectConnection = false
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
                passwordProvider: { [weak self] in
                    guard let self else { return nil }
                    return await self.requestPassword(for: hostID)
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
        viewOnly: Bool
    ) async {
        _ = hostLabel
        await teardownPreviousSession()

        guard !Task.isCancelled else { return }

        guard !hostname.isEmpty else {
            state = .failed("Hostname cannot be empty.")
            return
        }

        activeHostID = hostID
        remoteHost = hostname
        remotePort = port
        self.viewOnly = viewOnly
        isPostQuantumTunnel = false
        isDirectConnection = true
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
                passwordProvider: { [weak self] in
                    guard let self else { return nil }
                    return await self.requestPassword(for: hostID)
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
                state = .awaitingPassword
            case .connected(let desktopName, let width, let height):
                state = .connected(desktopName: desktopName, width: width, height: height)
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

    private func requestPassword(for hostID: UUID) async -> String? {
        if !skipKeychainOnNextAuth,
           let saved = try? KeychainStore().readVNCPassword(for: hostID),
           !saved.isEmpty {
            lastAuthUsedKeychain = true
            return saved
        }

        lastAuthUsedKeychain = false
        state = .awaitingPassword
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            self.passwordContinuation = continuation
        }
    }

    private func resolvePendingPassword(with password: String?) {
        guard let continuation = passwordContinuation else { return }
        passwordContinuation = nil
        continuation.resume(returning: password)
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
