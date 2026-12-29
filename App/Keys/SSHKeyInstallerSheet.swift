import Foundation
import Observation
import Security
import SSHKit
import Store
import SwiftData
import SwiftUI
import TermUI
import UIKit

/// Errors produced when validating an OpenSSH public key or installing it onto a remote host.
enum SSHKeyInstallError: LocalizedError, Equatable, Sendable {
    case emptyPublicKey
    case privateKeyProvided
    case multilinePublicKey
    case invalidPublicKeyFormat
    case invalidTargetEndpoint(String)
    case missingAuthentication(String)
    case remoteCommandFailed(exitCode: Int32, detail: String)

    var errorDescription: String? {
        switch self {
        case .emptyPublicKey:
            "This SSH key does not contain a public key line to install."
        case .privateKeyProvided:
            "Refusing to install private key data into authorized_keys."
        case .multilinePublicKey:
            "Public key must be a single line without newline or control characters."
        case .invalidPublicKeyFormat:
            "Public key must be a valid single-line OpenSSH key (ssh-* or ecdsa-*)."
        case .invalidTargetEndpoint(let message),
             .missingAuthentication(let message):
            message
        case .remoteCommandFailed(let exitCode, let detail):
            if detail.isEmpty {
                "Remote authorized_keys update exited with status \(exitCode)."
            } else {
                "Could not update ~/.ssh/authorized_keys (exit \(exitCode)): \(detail)"
            }
        }
    }
}

/// Result of running `SSHKeyInstaller.authorizedKeysInstallCommand(publicKey:)` on a remote POSIX host.
enum SSHKeyInstallOutcome: Equatable, Sendable {
    case installed
    case alreadyPresent
}

/// Pure command builder, public-key validator, and post-install `Host` binder for 1-Tap `ssh-copy-id`.
enum SSHKeyInstaller {
    nonisolated static let installedMarker = "INSTALLED"
    nonisolated static let alreadyPresentMarker = "ALREADY_PRESENT"

    /// Validates that `rawPublicKey` is a single-line, non-empty OpenSSH public key (`ssh-*` or `ecdsa-*`)
    /// containing no newline, NUL, or control characters.
    nonisolated static func validatePublicKey(_ rawPublicKey: String) throws -> String {
        let leadingTrimmed = rawPublicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if leadingTrimmed.hasPrefix("-----BEGIN") {
            throw SSHKeyInstallError.privateKeyProvided
        }

        for scalar in rawPublicKey.unicodeScalars {
            if scalar == "\n"
                || scalar == "\r"
                || scalar == "\0"
                || scalar == "\u{0085}"
                || scalar == "\u{2028}"
                || scalar == "\u{2029}"
                || (scalar.value < 0x20 && scalar != " " && scalar != "\t")
                || scalar.value == 0x7F {
                throw SSHKeyInstallError.multilinePublicKey
            }
        }

        let trimmed = rawPublicKey.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard !trimmed.isEmpty else {
            throw SSHKeyInstallError.emptyPublicKey
        }

        let fields = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard fields.count >= 2 else {
            throw SSHKeyInstallError.invalidPublicKeyFormat
        }

        let keyType = String(fields[0])
        let hasValidPrefix =
            (keyType.hasPrefix("ssh-") && keyType.count > 4)
            || (keyType.hasPrefix("ecdsa-") && keyType.count > 6)
        guard hasValidPrefix,
              keyType.unicodeScalars.allSatisfy({ isAllowedAlgorithmScalar($0) }) else {
            throw SSHKeyInstallError.invalidPublicKeyFormat
        }

        let keyBlob = String(fields[1])
        guard !keyBlob.isEmpty,
              keyBlob.unicodeScalars.allSatisfy({ isBase64Scalar($0) }) else {
            throw SSHKeyInstallError.invalidPublicKeyFormat
        }

        return trimmed
    }

    /// Escapes an arbitrary string as a single POSIX shell single-quoted literal (`'...'`).
    nonisolated static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Builds a pure, POSIX-safe, idempotent `ssh-copy-id` command that:
    /// 1. Validates the single-line `ssh-*` / `ecdsa-*` public key,
    /// 2. Creates `~/.ssh` with mode `700` under `umask 077`,
    /// 3. Ensures `~/.ssh/authorized_keys` exists and ends with a newline when non-empty,
    /// 4. Appends the public key only when not already present (`grep -qxF`), and
    /// 5. Enforces `chmod 600 ~/.ssh/authorized_keys`.
    nonisolated static func authorizedKeysInstallCommand(publicKey: String) throws -> String {
        let validated = try validatePublicKey(publicKey)
        let quotedKey = shellSingleQuote(validated)
        return [
            "umask 077",
            "mkdir -p ~/.ssh",
            "chmod 700 ~/.ssh",
            "touch ~/.ssh/authorized_keys",
            "if [ -s ~/.ssh/authorized_keys ] && [ -n \"$(tail -c 1 ~/.ssh/authorized_keys)\" ]; then printf '\\n' >> ~/.ssh/authorized_keys; fi",
            "if grep -qxF -- \(quotedKey) ~/.ssh/authorized_keys; then chmod 600 ~/.ssh/authorized_keys && printf '\(alreadyPresentMarker)\\n'; else printf '%s\\n' \(quotedKey) >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && printf '\(installedMarker)\\n'; fi",
        ].joined(separator: " && ")
    }

    /// Parses the `SSHExecResult` from `authorizedKeysInstallCommand(publicKey:)`.
    nonisolated static func parseInstallOutcome(from result: SSHExecResult) throws -> SSHKeyInstallOutcome {
        guard result.exitCode == 0 else {
            let errText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let outText = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = !errText.isEmpty ? errText : outText
            throw SSHKeyInstallError.remoteCommandFailed(exitCode: result.exitCode, detail: detail)
        }
        let lines = result.stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains(alreadyPresentMarker) {
            return .alreadyPresent
        }
        return .installed
    }

    /// Updates an existing saved `Host` to authenticate with `key` when `useKeyForFutureLogins` is enabled.
    @MainActor
    static func applySavedHostBinding(
        host: Host,
        key: StoredKey,
        useKeyForFutureLogins: Bool,
        in modelContext: ModelContext
    ) throws -> Bool {
        guard useKeyForFutureLogins else { return false }
        host.authMethod = "key"
        host.keyID = key.id
        host.touch()
        try modelContext.save()
        return true
    }

    /// Creates and persists a new `Host` after an ad-hoc key install when `useKeyForFutureLogins` or `saveAsNewHost` is enabled.
    @MainActor
    @discardableResult
    static func applyAdHocHostPersistence(
        label: String,
        hostname: String,
        port: Int,
        username: String,
        key: StoredKey,
        saveAsNewHost: Bool,
        useKeyForFutureLogins: Bool,
        in modelContext: ModelContext
    ) throws -> Host? {
        guard saveAsNewHost || useKeyForFutureLogins else {
            return nil
        }
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)

        let created = Host(
            label: cleanLabel,
            hostname: cleanHost,
            port: port,
            username: cleanUser,
            authMethod: useKeyForFutureLogins ? "key" : "password",
            keyID: useKeyForFutureLogins ? key.id : nil
        )
        modelContext.insert(created)
        try modelContext.save()
        return created
    }

    /// Builds a single-round keyboard-interactive handler for servers (such as macOS Remote Login PAM `sshd`)
    /// that prompt for a password via `keyboard-interactive` instead of `ssh-userauth` `password`.
    nonisolated static func makeSingleRoundPasswordKbdAuth(password: String) -> SSHAuth {
        let tracker = SingleRoundKbdTracker(password: password)
        return .keyboardInteractive { prompt in
            tracker.respond(to: prompt)
        }
    }

    private nonisolated static func isAllowedAlgorithmScalar(_ scalar: UnicodeScalar) -> Bool {
        (scalar.value >= 0x30 && scalar.value <= 0x39)
            || (scalar.value >= 0x41 && scalar.value <= 0x5A)
            || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            || scalar == "-"
            || scalar == "."
            || scalar == "@"
            || scalar == "_"
    }

    private nonisolated static func isBase64Scalar(_ scalar: UnicodeScalar) -> Bool {
        (scalar.value >= 0x30 && scalar.value <= 0x39)
            || (scalar.value >= 0x41 && scalar.value <= 0x5A)
            || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            || scalar == "+"
            || scalar == "/"
            || scalar == "="
    }
}

/// Thread-safe one-shot responder ensuring a one-time password is sent at most once to a single non-echo password prompt.
private final class SingleRoundKbdTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let password: String
    private var used = false

    init(password: String) {
        self.password = password
    }

    func respond(to prompt: Prompt) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard !used,
              prompt.items.count == 1,
              !prompt.items[0].echo else {
            return []
        }
        used = true
        return [password]
    }
}

/// Request snapshot passed to an `SSHKeyInstallCommandExecuting` transport.
struct SSHKeyInstallExecRequest: Sendable {
    let host: String
    let port: UInt16
    let username: String
    let auth: SSHAuth
    let command: String
    let timeout: Duration
    let jumpHops: [SSHJumpHop]
    let verifyHostKey: @Sendable (HostKey) async -> HostKeyDecision
}

/// Transport seam wrapping `SSHExec.runCommand` (backed by `SSHConnection`) for deterministic unit testing.
protocol SSHKeyInstallCommandExecuting: Sendable {
    func execute(_ request: SSHKeyInstallExecRequest) async throws -> SSHExecResult
}

/// Production transport executing `authorizedKeysInstallCommand` over `SSHConnection` via `SSHExec.runCommand`.
struct LiveSSHKeyInstallCommandExecutor: SSHKeyInstallCommandExecuting {
    func execute(_ request: SSHKeyInstallExecRequest) async throws -> SSHExecResult {
        try await SSHExec.runCommand(
            host: request.host,
            port: request.port,
            username: request.username,
            auth: request.auth,
            command: request.command,
            timeout: request.timeout,
            jumpHops: request.jumpHops,
            verifyHostKey: request.verifyHostKey
        )
    }
}

/// Observable state machine driving `SSHKeyInstallerSheet`, including TOFU / host-key mismatch prompts,
/// password + PAM keyboard-interactive fallback, saved-host credential reuse, and post-install `Host` binding.
@MainActor @Observable
final class SSHKeyInstallerModel {
    enum TargetMode: String, CaseIterable, Identifiable, Sendable {
        case savedHost
        case adHoc

        var id: String { rawValue }
    }

    struct CompletionSummary: Equatable, Sendable {
        let outcome: SSHKeyInstallOutcome
        let endpointDisplay: String
        let hostTitle: String
        let boundKeyForFutureLogins: Bool
        let createdNewHost: Bool
    }

    enum Phase {
        case form
        case installing
        case hostKeyPrompt(hostname: String, port: Int, key: HostKey)
        case hostKeyMismatch(hostname: String, port: Int, stored: String, presented: HostKey)
        case succeeded(CompletionSummary)
    }

    let key: StoredKey
    var targetMode: TargetMode {
        didSet {
            if !isSyncingHosts {
                hasUserCustomizedTargetMode = true
            }
        }
    }
    var selectedHostID: UUID?
    var savedHostUsernameOverride: String = ""

    var adHocLabel: String = ""
    var adHocHostname: String = ""
    var adHocPort: String = "22"
    var adHocUsername: String = ""
    var oneTimePassword: String = ""
    var currentKeyPassphrase: String = ""

    var saveAsNewHost: Bool = true
    var useKeyForFutureLogins: Bool = true

    private(set) var phase: Phase = .form
    var errorMessage: String?

    @ObservationIgnored private let executor: any SSHKeyInstallCommandExecuting
    @ObservationIgnored private let keyStore: KeyStore
    @ObservationIgnored private let knownHosts: KnownHostsStore
    @ObservationIgnored private let knownHostsService: String
    @ObservationIgnored private let passwordReader: (UUID) -> String?
    @ObservationIgnored private let initialPreselectedHostID: UUID?
    @ObservationIgnored private var hasUserCustomizedTargetMode: Bool = false
    @ObservationIgnored private var isSyncingHosts: Bool = false
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var pendingHostKeyDecision: CheckedContinuation<HostKeyDecision, Never>?
    @ObservationIgnored private var pendingTrustEndpoint: (hostname: String, port: Int)?
    @ObservationIgnored private var attemptGeneration: Int = 0

    init(
        key: StoredKey,
        initialHosts: [Host] = [],
        preselectedHostID: UUID? = nil,
        executor: any SSHKeyInstallCommandExecuting = LiveSSHKeyInstallCommandExecutor(),
        keyStore: KeyStore = KeyStore(),
        knownHosts: KnownHostsStore = KnownHostsStore(),
        knownHostsService: String = KeychainService.knownHosts,
        passwordReader: @escaping (UUID) -> String? = { HostSecrets.password(for: $0) }
    ) {
        self.key = key
        self.executor = executor
        self.keyStore = keyStore
        self.knownHosts = knownHosts
        self.knownHostsService = knownHostsService
        self.passwordReader = passwordReader
        self.initialPreselectedHostID = preselectedHostID

        if let preselectedHostID, initialHosts.contains(where: { $0.id == preselectedHostID }) {
            self.targetMode = .savedHost
            self.selectedHostID = preselectedHostID
        } else if let first = initialHosts.first {
            self.targetMode = .savedHost
            self.selectedHostID = first.id
        } else {
            self.targetMode = .adHoc
            self.selectedHostID = nil
        }
    }

    func syncAvailableHosts(_ hosts: [Host]) {
        isSyncingHosts = true
        defer { isSyncingHosts = false }

        if hosts.isEmpty {
            if targetMode == .savedHost {
                targetMode = .adHoc
            }
            selectedHostID = nil
            return
        }

        let hasTypedAdHocInput = !adHocHostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !adHocUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hasUserCustomizedTargetMode && !hasTypedAdHocInput {
            targetMode = .savedHost
        }

        if selectedHostID == nil || !hosts.contains(where: { $0.id == selectedHostID }) {
            if let preselected = initialPreselectedHostID,
               hosts.contains(where: { $0.id == preselected }) {
                selectedHostID = preselected
            } else {
                selectedHostID = hosts.first?.id
            }
        }
    }

    func setSaveAsNewHost(_ enabled: Bool) {
        saveAsNewHost = enabled
        if !enabled {
            useKeyForFutureLogins = false
        }
    }

    func setUseKeyForFutureLogins(_ enabled: Bool) {
        useKeyForFutureLogins = enabled
        if enabled && targetMode == .adHoc {
            saveAsNewHost = true
        }
    }

    func applyDiscoveredHost(_ discovered: DiscoveredLANHost) {
        targetMode = .adHoc
        adHocLabel = discovered.serviceName
        adHocHostname = discovered.suggestedHostname
        adHocPort = String(discovered.port)
    }

    func matchingSavedHost(for discovered: DiscoveredLANHost, in hosts: [Host]) -> Host? {
        let targetHost = discovered.suggestedHostname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetHost.isEmpty else { return nil }
        let targetPort = Int(discovered.port)
        let hostnameMatches = hosts.filter { candidate in
            candidate.hostname
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(targetHost) == .orderedSame
        }
        return hostnameMatches.first(where: { $0.port == targetPort }) ?? hostnameMatches.first
    }

    @discardableResult
    func selectDiscoveredHost(_ discovered: DiscoveredLANHost, in hosts: [Host]) -> Host? {
        if let matched = matchingSavedHost(for: discovered, in: hosts) {
            targetMode = .savedHost
            selectedHostID = matched.id
            return matched
        }
        applyDiscoveredHost(discovered)
        if useKeyForFutureLogins {
            saveAsNewHost = true
        }
        return nil
    }

    func isDiscoveredHostSelected(_ discovered: DiscoveredLANHost, in hosts: [Host]) -> Bool {
        switch targetMode {
        case .savedHost:
            guard let selected = selectedHost(in: hosts) else { return false }
            return matchingSavedHost(for: discovered, in: hosts)?.id == selected.id
        case .adHoc:
            let cleanAdHocHost = adHocHostname.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleanAdHocHost.caseInsensitiveCompare(discovered.suggestedHostname) == .orderedSame
                && (parsedAdHocPort ?? 22) == Int(discovered.port)
        }
    }

    func selectedHost(in hosts: [Host]) -> Host? {
        guard let selectedHostID else { return nil }
        return hosts.first { $0.id == selectedHostID }
    }

    var parsedAdHocPort: Int? {
        let trimmed = adHocPort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Int(trimmed), (1...65535).contains(raw) else { return nil }
        return raw
    }

    func savedHostNeedsEncryptedKeyPassphrase(host: Host) -> Bool {
        guard oneTimePassword.isEmpty, host.authMethod == "key", let hostKeyID = host.keyID else {
            return false
        }
        guard let storedKey = (try? keyStore.list())?.first(where: { $0.id == hostKeyID }) else {
            return false
        }
        guard storedKey.isEncrypted else { return false }
        return ((try? keyStore.passphrase(for: storedKey)) ?? nil) == nil
    }

    func savedHostHasStoredAuth(host: Host, sessionManager: SessionManager?) -> Bool {
        if sessionManager?.connectedSession(for: host.id) != nil {
            return true
        }
        switch host.authMethod {
        case "key":
            guard let hostKeyID = host.keyID,
                  let stored = (try? keyStore.list())?.first(where: { $0.id == hostKeyID }) else {
                return false
            }
            if stored.type == .secureEnclaveP256 {
                return SecureEnclaveKey.isAvailable
            }
            guard ((try? keyStore.privateKey(for: stored)) ?? nil) != nil else {
                return false
            }
            if stored.isEncrypted {
                let hasSaved = ((try? keyStore.passphrase(for: stored)) ?? nil) != nil
                return hasSaved || !currentKeyPassphrase.isEmpty
            }
            return true
        case "password":
            return passwordReader(host.id) != nil
        default:
            return passwordReader(host.id) != nil
        }
    }

    func validationError(hosts: [Host], sessionManager: SessionManager?) -> String? {
        if (try? SSHKeyInstaller.validatePublicKey(key.publicKey)) == nil {
            return (try? SSHKeyInstaller.validatePublicKey(key.publicKey)).map { _ in "" }
                ?? "This key does not have a valid OpenSSH public key line."
        }

        switch targetMode {
        case .savedHost:
            guard let host = selectedHost(in: hosts) else {
                return "Select a saved host."
            }
            let cleanHost = host.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanHost.isEmpty || cleanHost.contains(where: \.isWhitespace) {
                return "Selected host has an invalid hostname."
            }
            let effectiveUser = effectiveUsername(for: host)
            if effectiveUser.isEmpty || effectiveUser.contains(where: \.isWhitespace) {
                return "Enter a username for \(SSHOptionsBuilder.displayName(for: host))."
            }
            if !(1...65535).contains(host.port) {
                return "Selected host has an invalid port."
            }
            if oneTimePassword.isEmpty && !savedHostHasStoredAuth(host: host, sessionManager: sessionManager) {
                return "Enter a one-time password to sign in and install this key."
            }
            return nil

        case .adHoc:
            let cleanHost = adHocHostname.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanUser = adHocUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanHost.isEmpty && cleanUser.isEmpty {
                return "Enter a hostname, username, and one-time password."
            }
            if cleanHost.isEmpty {
                return "Enter a hostname or IP address."
            }
            if cleanHost.contains(where: \.isWhitespace) {
                return "Hostname cannot contain spaces."
            }
            if parsedAdHocPort == nil {
                return "Port must be between 1 and 65535."
            }
            if cleanUser.isEmpty {
                return "Enter a username."
            }
            if cleanUser.contains(where: \.isWhitespace) {
                return "Username cannot contain spaces."
            }
            if oneTimePassword.isEmpty {
                return "Enter a one-time password to authenticate."
            }
            return nil
        }
    }

    func canInstall(hosts: [Host], sessionManager: SessionManager?) -> Bool {
        if case .installing = phase { return false }
        return validationError(hosts: hosts, sessionManager: sessionManager) == nil
    }

    private func effectiveUsername(for host: Host) -> String {
        let existing = host.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !existing.isEmpty {
            return existing
        }
        return savedHostUsernameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Starts the async key installation task.
    func startInstall(
        hosts: [Host],
        modelContext: ModelContext,
        sessionManager: SessionManager?
    ) {
        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performInstall(
                hosts: hosts,
                modelContext: modelContext,
                sessionManager: sessionManager
            )
        }
    }

    /// Executes the full key installation and post-install `Host` binding flow.
    func performInstall(
        hosts: [Host],
        modelContext: ModelContext,
        sessionManager: SessionManager?
    ) async {
        attemptGeneration += 1
        let currentAttempt = attemptGeneration
        resolvePendingHostKey(.reject)
        errorMessage = nil

        let command: String
        do {
            command = try SSHKeyInstaller.authorizedKeysInstallCommand(publicKey: key.publicKey)
        } catch {
            errorMessage = error.localizedDescription
            phase = .form
            return
        }

        phase = .installing

        do {
            switch targetMode {
            case .savedHost:
                guard let host = selectedHost(in: hosts) else {
                    throw SSHKeyInstallError.invalidTargetEndpoint("Select a saved host.")
                }
                let outcome = try await installOnSavedHost(
                    host: host,
                    allHosts: hosts,
                    command: command,
                    sessionManager: sessionManager,
                    attempt: currentAttempt
                )
                guard !Task.isCancelled, currentAttempt == attemptGeneration else { return }

                let trimmedExistingUser = host.username.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedExistingUser.isEmpty {
                    let overrideUser = savedHostUsernameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !overrideUser.isEmpty {
                        host.username = overrideUser
                    }
                }
                let didBind = try SSHKeyInstaller.applySavedHostBinding(
                    host: host,
                    key: key,
                    useKeyForFutureLogins: useKeyForFutureLogins,
                    in: modelContext
                )
                oneTimePassword = ""
                currentKeyPassphrase = ""
                AppHaptics.notify(.success)
                let endpoint = Self.formatEndpoint(
                    username: effectiveUsername(for: host),
                    hostname: host.hostname,
                    port: host.port
                )
                phase = .succeeded(
                    CompletionSummary(
                        outcome: outcome,
                        endpointDisplay: endpoint,
                        hostTitle: SSHOptionsBuilder.displayName(for: host),
                        boundKeyForFutureLogins: didBind,
                        createdNewHost: false
                    )
                )

            case .adHoc:
                let cleanHost = adHocHostname.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanUser = adHocUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanLabel = adHocLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanHost.isEmpty,
                      !cleanHost.contains(where: \.isWhitespace),
                      !cleanUser.isEmpty,
                      !cleanUser.contains(where: \.isWhitespace),
                      let port = parsedAdHocPort else {
                    throw SSHKeyInstallError.invalidTargetEndpoint("Enter a valid hostname, username, and port.")
                }
                guard !oneTimePassword.isEmpty else {
                    throw SSHKeyInstallError.missingAuthentication("Enter a one-time password to authenticate.")
                }

                let outcome = try await executeWithPasswordAndPAMFallback(
                    host: cleanHost,
                    port: UInt16(port),
                    username: cleanUser,
                    password: oneTimePassword,
                    command: command,
                    jumpHops: [],
                    attempt: currentAttempt
                )
                guard !Task.isCancelled, currentAttempt == attemptGeneration else { return }

                let createdHost = try SSHKeyInstaller.applyAdHocHostPersistence(
                    label: cleanLabel,
                    hostname: cleanHost,
                    port: port,
                    username: cleanUser,
                    key: key,
                    saveAsNewHost: saveAsNewHost,
                    useKeyForFutureLogins: useKeyForFutureLogins,
                    in: modelContext
                )
                oneTimePassword = ""
                AppHaptics.notify(.success)
                let endpoint = Self.formatEndpoint(username: cleanUser, hostname: cleanHost, port: port)
                phase = .succeeded(
                    CompletionSummary(
                        outcome: outcome,
                        endpointDisplay: endpoint,
                        hostTitle: cleanLabel.isEmpty ? cleanHost : cleanLabel,
                        boundKeyForFutureLogins: createdHost?.authMethod == "key" && createdHost?.keyID == key.id,
                        createdNewHost: createdHost != nil
                    )
                )
            }
        } catch is CancellationError {
            if currentAttempt == attemptGeneration {
                phase = .form
            }
        } catch {
            guard currentAttempt == attemptGeneration else { return }
            if case .hostKeyMismatch = phase {
                return
            }
            AppHaptics.notify(.error)
            errorMessage = Self.describeError(error)
            phase = .form
        }
    }

    // MARK: - Host Key Trust & Mismatch Actions

    func trustPresentedHostKey(_ presented: HostKey) {
        guard let target = pendingTrustEndpoint else {
            resolvePendingHostKey(.reject)
            return
        }
        do {
            let sync = try shouldSynchronizeFingerprint(host: target.hostname, port: target.port)
            try knownHosts.trust(
                host: target.hostname,
                port: target.port,
                fingerprint: presented.fingerprint,
                synchronizable: sync
            )
            pendingTrustEndpoint = nil
            phase = .installing
            resolvePendingHostKey(.trust)
        } catch {
            pendingTrustEndpoint = nil
            errorMessage = "Could not store trusted host key: \(error.localizedDescription)"
            phase = .form
            resolvePendingHostKey(.reject)
        }
    }

    func cancelHostKeyPrompt() {
        pendingTrustEndpoint = nil
        errorMessage = "Host key was not trusted."
        phase = .form
        resolvePendingHostKey(.reject)
    }

    func replaceMismatchedHostKey(
        with presented: HostKey,
        hosts: [Host],
        modelContext: ModelContext,
        sessionManager: SessionManager?
    ) {
        guard let target = pendingTrustEndpoint else {
            phase = .form
            return
        }
        do {
            let sync = try shouldSynchronizeFingerprint(host: target.hostname, port: target.port)
            try knownHosts.trust(
                host: target.hostname,
                port: target.port,
                fingerprint: presented.fingerprint,
                synchronizable: sync
            )
            pendingTrustEndpoint = nil
            startInstall(hosts: hosts, modelContext: modelContext, sessionManager: sessionManager)
        } catch {
            pendingTrustEndpoint = nil
            errorMessage = "Could not replace stored host key: \(error.localizedDescription)"
            phase = .form
        }
    }

    func dismissHostKeyMismatch() {
        pendingTrustEndpoint = nil
        errorMessage = "Connection blocked because the server's host key changed."
        phase = .form
    }

    func cancel() {
        attemptGeneration += 1
        resolvePendingHostKey(.reject)
        pendingTrustEndpoint = nil
        activeTask?.cancel()
        activeTask = nil
        if case .installing = phase {
            phase = .form
        }
    }

    // MARK: - Private Execution Helpers

    private func installOnSavedHost(
        host: Host,
        allHosts: [Host],
        command: String,
        sessionManager: SessionManager?,
        attempt: Int
    ) async throws -> SSHKeyInstallOutcome {
        let cleanHostname = host.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUsername = effectiveUsername(for: host)
        guard !cleanHostname.isEmpty,
              !cleanHostname.contains(where: \.isWhitespace),
              !cleanUsername.isEmpty,
              !cleanUsername.contains(where: \.isWhitespace),
              (1...65535).contains(host.port) else {
            throw SSHKeyInstallError.invalidTargetEndpoint("Selected host has an incomplete hostname, username, or port.")
        }

        // Reuse an already-connected live SSH session when no override password was entered.
        if oneTimePassword.isEmpty,
           let liveSession = sessionManager?.connectedSession(for: host.id)?.session {
            do {
                let liveResult = try await liveSession.exec(command, timeout: .seconds(20))
                return try SSHKeyInstaller.parseInstallOutcome(from: liveResult)
            } catch SSHError.notConnected, SSHError.closed {
                // Fall through to opening a dedicated exec connection.
            }
        }

        let known = self.knownHosts
        let jumpHops = try SSHOptionsBuilder.buildJumpHops(
            for: host,
            allHosts: allHosts,
            keyStore: keyStore,
            passwordProvider: passwordReader
        ) { [weak self] hopHost, hopPort, _ in
            Self.makeHostKeyVerifier(
                owner: self,
                knownHosts: known,
                hostname: hopHost,
                port: hopPort,
                attempt: attempt
            )
        }

        if !oneTimePassword.isEmpty {
            return try await executeWithPasswordAndPAMFallback(
                host: cleanHostname,
                port: UInt16(host.port),
                username: cleanUsername,
                password: oneTimePassword,
                command: command,
                jumpHops: jumpHops,
                attempt: attempt
            )
        }

        switch host.authMethod {
        case "key":
            let auth = try buildSavedKeyAuth(for: host)
            let result = try await executor.execute(
                SSHKeyInstallExecRequest(
                    host: cleanHostname,
                    port: UInt16(host.port),
                    username: cleanUsername,
                    auth: auth,
                    command: command,
                    timeout: .seconds(20),
                    jumpHops: jumpHops,
                    verifyHostKey: makeHostKeyVerifier(hostname: cleanHostname, port: host.port, attempt: attempt)
                )
            )
            return try SSHKeyInstaller.parseInstallOutcome(from: result)

        default:
            guard let savedPassword = passwordReader(host.id), !savedPassword.isEmpty else {
                throw SSHKeyInstallError.missingAuthentication(
                    "Enter a one-time password for \(cleanUsername)@\(cleanHostname) to install this key."
                )
            }
            return try await executeWithPasswordAndPAMFallback(
                host: cleanHostname,
                port: UInt16(host.port),
                username: cleanUsername,
                password: savedPassword,
                command: command,
                jumpHops: jumpHops,
                attempt: attempt
            )
        }
    }

    private func buildSavedKeyAuth(for host: Host) throws -> SSHAuth {
        guard let hostKeyID = host.keyID,
              let storedKey = try keyStore.list().first(where: { $0.id == hostKeyID }) else {
            throw SSHKeyInstallError.missingAuthentication(
                "The saved SSH key for \(SSHOptionsBuilder.displayName(for: host)) is missing. Enter a one-time password instead."
            )
        }
        if storedKey.type == .secureEnclaveP256 {
            let signer = try SecureEnclaveKey.signer(for: storedKey, store: keyStore)
            return .signer(publicKeyBlob: signer.publicKeyBlob, sign: signer.sign)
        }
        guard let pem = try keyStore.privateKey(for: storedKey) else {
            throw SSHKeyInstallError.missingAuthentication(
                "Private key data is missing for \"\(storedKey.name)\". Enter a one-time password instead."
            )
        }
        let savedPhrase = try keyStore.passphrase(for: storedKey)
        let effectivePhrase = !currentKeyPassphrase.isEmpty ? currentKeyPassphrase : savedPhrase
        if storedKey.isEncrypted && (effectivePhrase == nil || effectivePhrase?.isEmpty == true) {
            throw SSHKeyInstallError.missingAuthentication(
                "Enter the passphrase for \"\(storedKey.name)\" or provide a one-time server password."
            )
        }
        return .privateKey(pem: pem, passphrase: effectivePhrase)
    }

    private func executeWithPasswordAndPAMFallback(
        host: String,
        port: UInt16,
        username: String,
        password: String,
        command: String,
        jumpHops: [SSHJumpHop],
        attempt: Int
    ) async throws -> SSHKeyInstallOutcome {
        do {
            let result = try await executor.execute(
                SSHKeyInstallExecRequest(
                    host: host,
                    port: port,
                    username: username,
                    auth: .password(password),
                    command: command,
                    timeout: .seconds(20),
                    jumpHops: jumpHops,
                    verifyHostKey: makeHostKeyVerifier(hostname: host, port: Int(port), attempt: attempt)
                )
            )
            return try SSHKeyInstaller.parseInstallOutcome(from: result)
        } catch let error as SSHError {
            guard case .authenticationFailed = error, !Task.isCancelled else {
                throw error
            }
            // Many macOS and PAM-backed OpenSSH servers disable `password` in favor of `keyboard-interactive`.
            let fallbackResult = try await executor.execute(
                SSHKeyInstallExecRequest(
                    host: host,
                    port: port,
                    username: username,
                    auth: SSHKeyInstaller.makeSingleRoundPasswordKbdAuth(password: password),
                    command: command,
                    timeout: .seconds(20),
                    jumpHops: jumpHops,
                    verifyHostKey: makeHostKeyVerifier(hostname: host, port: Int(port), attempt: attempt)
                )
            )
            return try SSHKeyInstaller.parseInstallOutcome(from: fallbackResult)
        }
    }

    private func makeHostKeyVerifier(
        hostname: String,
        port: Int,
        attempt: Int
    ) -> @Sendable (HostKey) async -> HostKeyDecision {
        Self.makeHostKeyVerifier(
            owner: self,
            knownHosts: knownHosts,
            hostname: hostname,
            port: port,
            attempt: attempt
        )
    }

    private nonisolated static func makeHostKeyVerifier(
        owner: SSHKeyInstallerModel?,
        knownHosts known: KnownHostsStore,
        hostname: String,
        port: Int,
        attempt: Int
    ) -> @Sendable (HostKey) async -> HostKeyDecision {
        { [weak owner] presented in
            let storedFingerprint: String?
            do {
                storedFingerprint = try known.fingerprint(host: hostname, port: port)
            } catch let error as KeychainError where error.status == errSecItemNotFound {
                storedFingerprint = nil
            } catch {
                return .reject
            }

            if let storedFingerprint {
                if storedFingerprint == presented.fingerprint {
                    return .trust
                }
                await owner?.presentHostKeyMismatch(
                    hostname: hostname,
                    port: port,
                    stored: storedFingerprint,
                    presented: presented,
                    attempt: attempt
                )
                return .reject
            }

            guard let owner else { return .reject }
            return await owner.promptForHostKeyTrust(
                hostname: hostname,
                port: port,
                key: presented,
                attempt: attempt
            )
        }
    }

    private func presentHostKeyMismatch(
        hostname: String,
        port: Int,
        stored: String,
        presented: HostKey,
        attempt: Int
    ) {
        guard !Task.isCancelled, attempt == attemptGeneration else { return }
        pendingTrustEndpoint = (hostname, port)
        phase = .hostKeyMismatch(hostname: hostname, port: port, stored: stored, presented: presented)
    }

    private func promptForHostKeyTrust(
        hostname: String,
        port: Int,
        key: HostKey,
        attempt: Int
    ) async -> HostKeyDecision {
        guard !Task.isCancelled, attempt == attemptGeneration else { return .reject }
        resolvePendingHostKey(.reject)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || attempt != attemptGeneration {
                    continuation.resume(returning: .reject)
                    return
                }
                pendingHostKeyDecision = continuation
                pendingTrustEndpoint = (hostname, port)
                phase = .hostKeyPrompt(hostname: hostname, port: port, key: key)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolvePendingHostKey(.reject)
            }
        }
    }

    private func resolvePendingHostKey(_ decision: HostKeyDecision) {
        pendingHostKeyDecision?.resume(returning: decision)
        pendingHostKeyDecision = nil
    }

    private func shouldSynchronizeFingerprint(host: String, port: Int) throws -> Bool {
        if AppContainer.syncEnabledAtLaunch { return true }
        let account = "\(host.lowercased()):\(port)"
        return try KeychainStore().accountExists(
            service: knownHostsService,
            account: account,
            synchronizable: true
        )
    }

    private static func formatEndpoint(username: String, hostname: String, port: Int) -> String {
        let cleanHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let userPrefix = cleanUser.isEmpty ? "" : "\(cleanUser)@"
        let portSuffix = port == 22 ? "" : ":\(port)"
        return "\(userPrefix)\(cleanHost)\(portSuffix)"
    }

    private static func describeError(_ error: Error) -> String {
        if let sshError = error as? SSHError {
            switch sshError {
            case .connectionFailed(let msg):
                return "Could not connect: \(msg)"
            case .timeout:
                return "The connection timed out."
            case .hostKeyRejected:
                return "The server's host key was not accepted."
            case .authenticationFailed(let msg):
                return msg.isEmpty || msg == "Authentication failed"
                    ? "Authentication failed. Check your username and password."
                    : "Authentication failed: \(msg)"
            case .protocolError(_, let msg):
                return "SSH protocol error: \(msg)"
            case .channelFailed(let msg):
                return "Remote session failed: \(msg)"
            case .notConnected:
                return "Not connected."
            case .closed:
                return "The connection was closed."
            }
        }
        return error.localizedDescription
    }
}

/// Calm Smoked Carbon (`#0C0E11` / `#13161B`) 1-Tap `ssh-copy-id` sheet for installing a `StoredKey` onto a saved or new SSH host.
struct SSHKeyInstallerSheet: View {
    private enum Field: Hashable {
        case savedHostUsername
        case adHocLabel
        case adHocHostname
        case adHocPort
        case adHocUsername
        case oneTimePassword
        case keyPassphrase
    }

    let key: StoredKey

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(SessionManager.self) private var sessionManager: SessionManager?
    @Query(sort: \Host.label) private var hosts: [Host]
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    @State private var model: SSHKeyInstallerModel
    @State private var bonjourBrowser = BonjourServiceBrowser(kind: .ssh)
    @FocusState private var focusedField: Field?

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var cardFillColor: Color {
        palette.isDark
            ? Color(red: 0x13 / 255.0, green: 0x16 / 255.0, blue: 0x1B / 255.0)
            : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var cardBorderColor: Color {
        palette.isDark
            ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
            : palette.borderSubtle
    }

    private var cardDividerColor: Color {
        palette.isDark
            ? Color(red: 0x1F / 255.0, green: 0x24 / 255.0, blue: 0x2D / 255.0)
            : palette.hairline
    }

    private var primaryInk: Color {
        palette.isDark
            ? Color(red: 0xF1 / 255.0, green: 0xF5 / 255.0, blue: 0xF9 / 255.0)
            : .primary
    }

    private var secondaryInk: Color {
        palette.isDark
            ? Color(red: 0x94 / 255.0, green: 0xA3 / 255.0, blue: 0xB8 / 255.0)
            : .secondary
    }

    private var sectionHeaderInk: Color {
        palette.isDark
            ? Color(red: 0x8B / 255.0, green: 0x95 / 255.0, blue: 0xA5 / 255.0)
            : .secondary
    }

    init(key: StoredKey, preselectedHostID: UUID? = nil) {
        self.key = key
        _model = State(initialValue: SSHKeyInstallerModel(key: key, preselectedHostID: preselectedHostID))
    }

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .form, .installing:
                    installerFormScrollView

                case .hostKeyPrompt(let hostname, let port, let presentedKey):
                    HostKeyPromptView(
                        hostname: hostname,
                        port: port,
                        key: presentedKey,
                        onTrust: { model.trustPresentedHostKey(presentedKey) },
                        onCancel: { model.cancelHostKeyPrompt() }
                    )

                case .hostKeyMismatch(let hostname, let port, let stored, let presented):
                    HostKeyMismatchView(
                        hostname: hostname,
                        port: port,
                        stored: stored,
                        presented: presented,
                        onReplace: {
                            model.replaceMismatchedHostKey(
                                with: presented,
                                hosts: hosts,
                                modelContext: modelContext,
                                sessionManager: sessionManager
                            )
                        },
                        onClose: {
                            model.dismissHostKeyMismatch()
                        }
                    )

                case .succeeded(let summary):
                    completionView(summary)
                }
            }
            .background(palette.surfaceCanvas.ignoresSafeArea())
            .navigationTitle("Install SSH Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if case .succeeded = model.phase {
                        EmptyView()
                    } else {
                        Button("Cancel") {
                            model.cancel()
                            bonjourBrowser.stop()
                            dismiss()
                        }
                        .foregroundStyle(secondaryInk)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    switch model.phase {
                    case .form, .installing:
                        let ready = model.canInstall(hosts: hosts, sessionManager: sessionManager)
                        Button {
                            focusedField = nil
                            AppHaptics.impact(.medium)
                            model.startInstall(
                                hosts: hosts,
                                modelContext: modelContext,
                                sessionManager: sessionManager
                            )
                        } label: {
                            if isInstalling {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("Install Key")
                                    .fontWeight(.semibold)
                            }
                        }
                        .tint(palette.proBrandAmber)
                        .disabled(!ready || isInstalling)
                    default:
                        EmptyView()
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
        }
        .onAppear {
            model.syncAvailableHosts(hosts)
        }
        .onChange(of: hosts.map(\.id)) { _, _ in
            model.syncAvailableHosts(hosts)
        }
        .onDisappear {
            bonjourBrowser.stop()
            model.cancel()
        }
    }

    // MARK: - Form View

    private var isInstalling: Bool {
        if case .installing = model.phase { return true }
        return false
    }

    private var installerFormScrollView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                keyHeaderBadge
                nearbyBonjourSection
                targetAndAuthSection
                optionsSection

                if let errorMessage = model.errorMessage {
                    errorBanner(errorMessage)
                }

                installActionButton
            }
            .frame(maxWidth: ProDesign.Layout.readableFormWidth)
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(isInstalling)
    }

    private var keyHeaderBadge: some View {
        let isEnclave = key.type == .secureEnclaveP256
        let preview = Self.abbreviatedPublicKeyPreview(key.publicKey)

        return HStack(spacing: 8) {
            Image(systemName: isEnclave ? "cpu" : "key.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isEnclave ? palette.healthy : palette.proBrandAmber)
                .accessibilityHidden(true)

            Text(key.name)
                .font(.system(.footnote, design: .monospaced).weight(.semibold))
                .foregroundStyle(primaryInk)
                .lineLimit(1)

            if !preview.isEmpty {
                Text(preview)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            cardFillColor,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: 1)
        )
    }

    private static func abbreviatedPublicKeyPreview(_ publicKey: String) -> String {
        let trimmed = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let parts = trimmed.split(whereSeparator: \.isWhitespace)
        guard let algorithm = parts.first else { return "" }
        guard parts.count >= 2 else { return "(\(algorithm))" }
        let blob = parts[1]
        if blob.count > 15 {
            let prefix = blob.prefix(9)
            let suffix = blob.suffix(4)
            return "(\(algorithm) \(prefix)…\(suffix))"
        }
        return "(\(algorithm) \(blob))"
    }

    private var nearbyBonjourSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "wifi")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(sectionHeaderInk)
                    .accessibilityHidden(true)

                sectionHeader("NEARBY ON LOCAL NETWORK (_ssh._tcp)")

                Spacer(minLength: 8)

                if bonjourBrowser.isScanning {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.mini)
                        Button("Stop") {
                            AppHaptics.impact(.light)
                            bonjourBrowser.stop()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.proBrandAmber)
                        .buttonStyle(.plain)
                    }
                } else if !bonjourBrowser.discoveredHosts.isEmpty {
                    Button {
                        AppHaptics.impact(.light)
                        bonjourBrowser.start()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                            Text("Rescan")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.proBrandAmber)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                if !bonjourBrowser.discoveredHosts.isEmpty {
                    let items = bonjourBrowser.discoveredHosts
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        discoveredLANHostRow(item)
                        if index < items.count - 1 {
                            groupedRowDivider(leadingInset: 48)
                        }
                    }
                } else if bonjourBrowser.status == .permissionDenied {
                    HStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.warning)
                            .frame(width: 22)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Local Network Access Disabled")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(primaryInk)
                            Text("Allow Local Network in Settings to discover nearby SSH hosts.")
                                .font(.caption)
                                .foregroundStyle(secondaryInk)
                        }

                        Spacer(minLength: 8)

                        Button("Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.proBrandAmber)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                } else if bonjourBrowser.isScanning {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 22)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Scanning local network…")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(primaryInk)
                            Text("Looking for Macs & Linux servers advertising _ssh._tcp")
                                .font(.caption)
                                .foregroundStyle(secondaryInk)
                        }

                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                } else {
                    Button {
                        AppHaptics.impact(.light)
                        bonjourBrowser.start()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(palette.proBrandAmber)
                                .frame(width: 22)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Scan Local Network")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(primaryInk)

                                Text(scanPromptSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(secondaryInk)
                            }

                            Spacer(minLength: 8)

                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(secondaryInk.opacity(0.75))
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .smokedGroupedContainer(fill: cardFillColor, border: cardBorderColor)
        }
    }

    private var scanPromptSubtitle: String {
        switch bonjourBrowser.status {
        case .stopped:
            "No nearby SSH hosts responded. Tap to scan again."
        case .failed(let message) where !message.isEmpty:
            "Scan failed (\(message)). Tap to retry."
        default:
            "Discover nearby Macs & Linux servers via Bonjour"
        }
    }

    private func discoveredLANHostRow(_ item: DiscoveredLANHost) -> some View {
        let isSelected = model.isDiscoveredHostSelected(item, in: hosts)

        return Button {
            AppHaptics.impact(.light)
            let matchedSavedHost = model.selectDiscoveredHost(item, in: hosts)
            if let matchedSavedHost {
                if matchedSavedHost.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    focusedField = .savedHostUsername
                }
            } else if model.adHocUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                focusedField = .adHocUsername
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isSelected ? primaryInk : secondaryInk)
                    .frame(width: 22)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.serviceName)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(primaryInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

                    Text(item.endpointSummary)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(secondaryInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.proBrandAmber)
                        .accessibilityLabel("Selected")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var targetAndAuthSection: some View {
        let selectedSaved = model.targetMode == .savedHost ? model.selectedHost(in: hosts) : nil
        let hasExistingAuth = selectedSaved.map { model.savedHostHasStoredAuth(host: $0, sessionManager: sessionManager) } ?? false
        let needsKeyPassphrase = selectedSaved.map { model.savedHostNeedsEncryptedKeyPassphrase(host: $0) } ?? false
        let passwordPlaceholder = (model.targetMode == .savedHost && hasExistingAuth)
            ? "Optional (uses saved login)"
            : "Required"

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                sectionHeader("TARGET & ONE-TIME AUTH")
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 4)

            if !hosts.isEmpty {
                Picker("Target", selection: $model.targetMode) {
                    Text("Saved Host").tag(SSHKeyInstallerModel.TargetMode.savedHost)
                    Text("New Host").tag(SSHKeyInstallerModel.TargetMode.adHoc)
                }
                .pickerStyle(.segmented)
                .onChange(of: model.targetMode) { _, newMode in
                    if newMode == .adHoc && model.useKeyForFutureLogins {
                        model.saveAsNewHost = true
                    }
                }
            }

            VStack(spacing: 0) {
                if model.targetMode == .savedHost, !hosts.isEmpty {
                    savedHostRowsContent(
                        selectedSaved: selectedSaved,
                        passwordPlaceholder: passwordPlaceholder,
                        needsKeyPassphrase: needsKeyPassphrase
                    )
                } else {
                    adHocHostRowsContent
                }
            }
            .smokedGroupedContainer(fill: cardFillColor, border: cardBorderColor)
        }
    }

    @ViewBuilder
    private func savedHostRowsContent(
        selectedSaved: Host?,
        passwordPlaceholder: String,
        needsKeyPassphrase: Bool
    ) -> some View {
        let selectedHostTitle = selectedSaved.map { SSHOptionsBuilder.displayName(for: $0) } ?? "Select Host"

        AdaptiveKeyValueRow {
            Text("Saved Host")
                .font(.subheadline)
                .foregroundStyle(primaryInk)
                .fixedSize(horizontal: true, vertical: false)
        } trailing: {
            Menu {
                ForEach(hosts) { candidate in
                    Button {
                        AppHaptics.impact(.light)
                        model.selectedHostID = candidate.id
                    } label: {
                        if candidate.id == selectedSaved?.id {
                            Label(savedHostOptionLabel(candidate), systemImage: "checkmark")
                        } else {
                            Text(savedHostOptionLabel(candidate))
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(selectedHostTitle)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(palette.proBrandAmber)
            }
            .accessibilityLabel("Saved Host")
            .accessibilityValue(selectedHostTitle)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)

        if let selected = selectedSaved {
            groupedRowDivider()

            savedHostStatusRow(for: selected)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            let existingUser = selected.username.trimmingCharacters(in: .whitespacesAndNewlines)
            groupedRowDivider()

            if existingUser.isEmpty {
                inlineFormTextFieldRow(
                    title: "Username",
                    placeholder: "e.g. root or ubuntu",
                    text: $model.savedHostUsernameOverride,
                    field: .savedHostUsername,
                    monospaced: true,
                    submitLabel: .next,
                    onSubmit: { focusedField = .oneTimePassword }
                )
            } else {
                AdaptiveKeyValueRow {
                    Text("Username")
                        .font(.subheadline)
                        .foregroundStyle(primaryInk)
                } trailing: {
                    Text(existingUser)
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(secondaryInk)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            groupedRowDivider()

            AdaptiveKeyValueRow {
                Text("Hostname")
                    .font(.subheadline)
                    .foregroundStyle(primaryInk)
            } trailing: {
                Text("\(selected.hostname) · Port \(selected.port)")
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }

        groupedRowDivider()

        inlineFormSecureFieldRow(
            title: "One-Time Password",
            placeholder: passwordPlaceholder,
            text: $model.oneTimePassword,
            field: .oneTimePassword
        )

        if needsKeyPassphrase {
            groupedRowDivider()

            inlineFormSecureFieldRow(
                title: "Key Passphrase",
                placeholder: "Saved key passphrase",
                text: $model.currentKeyPassphrase,
                field: .keyPassphrase
            )
        }
    }

    @ViewBuilder
    private var adHocHostRowsContent: some View {
        inlineFormTextFieldRow(
            title: "Username",
            placeholder: "e.g. dev or ubuntu",
            text: $model.adHocUsername,
            field: .adHocUsername,
            monospaced: true,
            submitLabel: .next,
            onSubmit: { focusedField = .adHocHostname }
        )

        groupedRowDivider()

        inlineFormTextFieldRow(
            title: "Hostname",
            placeholder: "host.local or IP",
            text: $model.adHocHostname,
            field: .adHocHostname,
            keyboardType: .URL,
            monospaced: true,
            submitLabel: .next,
            onSubmit: { focusedField = .adHocPort }
        )

        groupedRowDivider()

        inlineFormTextFieldRow(
            title: "Port",
            placeholder: "22",
            text: $model.adHocPort,
            field: .adHocPort,
            keyboardType: .numberPad,
            monospaced: true,
            submitLabel: .next,
            onSubmit: { focusedField = .oneTimePassword }
        )

        groupedRowDivider()

        inlineFormSecureFieldRow(
            title: "One-Time Password",
            placeholder: "Server password",
            text: $model.oneTimePassword,
            field: .oneTimePassword
        )

        groupedRowDivider()

        inlineFormTextFieldRow(
            title: "Label",
            placeholder: "Optional (e.g. Mac mini)",
            text: $model.adHocLabel,
            field: .adHocLabel,
            capitalization: .words,
            monospaced: false,
            submitLabel: .done,
            onSubmit: { focusedField = nil }
        )
    }

    private func savedHostStatusRow(for host: Host) -> some View {
        let isConnected = sessionManager?.connectedSession(for: host.id) != nil
        let alreadyUsesThisKey = host.authMethod == "key" && host.keyID == key.id
        let userPrefix = host.username.isEmpty ? "" : "\(host.username)@"
        let portSuffix = host.port == 22 ? "" : ":\(host.port)"
        let endpoint = "\(userPrefix)\(host.hostname)\(portSuffix)"

        let statusText: String
        let statusTint: Color
        if isConnected {
            statusText = "Active Session"
            statusTint = palette.healthy
        } else if alreadyUsesThisKey {
            statusText = "Bound to Key"
            statusTint = palette.healthy
        } else if model.savedHostHasStoredAuth(host: host, sessionManager: sessionManager) {
            statusText = host.authMethod == "key" ? "Saved Key Auth" : "Saved Password"
            statusTint = palette.proBrandAmber
        } else {
            statusText = "Password Needed"
            statusTint = palette.neutral
        }

        return HStack(spacing: 10) {
            HostEnvironmentIcon(host: host)

            VStack(alignment: .leading, spacing: 2) {
                Text(SSHOptionsBuilder.displayName(for: host))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(primaryInk)
                    .lineLimit(1)

                Text(endpoint)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            HStack(spacing: 5) {
                if isConnected {
                    ProStatusLED(color: palette.healthy, size: 6, glow: true)
                }
                Text(statusText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusTint)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(palette.pillFill(for: statusTint), in: Capsule())
        }
    }

    private var optionsSection: some View {
        let selectedSaved = model.targetMode == .savedHost ? model.selectedHost(in: hosts) : nil
        let footerCopy: String = {
            if let selectedSaved, model.useKeyForFutureLogins {
                return "Appends an idempotent 0600 entry to ~/.ssh/authorized_keys and binds \"\(SSHOptionsBuilder.displayName(for: selectedSaved))\" to key auth. One-time passwords are never stored."
            }
            if model.useKeyForFutureLogins {
                return "Appends an idempotent 0600 entry to ~/.ssh/authorized_keys and saves this host bound to key auth. One-time passwords are never stored."
            }
            return "Appends an idempotent 0600 entry to ~/.ssh/authorized_keys. One-time passwords are never stored."
        }()

        return VStack(alignment: .leading, spacing: 8) {
            sectionHeader("OPTIONS")
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                Toggle(
                    "Use this key for future logins on this host",
                    isOn: Binding(
                        get: { model.useKeyForFutureLogins },
                        set: { model.setUseKeyForFutureLogins($0) }
                    )
                )
                .font(.subheadline)
                .foregroundStyle(primaryInk)
                .tint(palette.proBrandAmber)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                if model.targetMode == .adHoc && !model.useKeyForFutureLogins {
                    groupedRowDivider()

                    Toggle(
                        "Save as a new Host",
                        isOn: Binding(
                            get: { model.saveAsNewHost },
                            set: { model.setSaveAsNewHost($0) }
                        )
                    )
                    .font(.subheadline)
                    .foregroundStyle(primaryInk)
                    .tint(palette.proBrandAmber)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
            }
            .smokedGroupedContainer(fill: cardFillColor, border: cardBorderColor)

            Text(footerCopy)
                .font(.caption)
                .foregroundStyle(secondaryInk)
                .padding(.horizontal, 4)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.critical)
                .padding(.top, 1)

            Text(message)
                .font(.footnote)
                .foregroundStyle(palette.critical)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            palette.badgeFill(for: palette.critical),
            in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                .strokeBorder(palette.critical.opacity(0.45), lineWidth: 1)
        )
    }

    private var installActionButton: some View {
        let ready = model.canInstall(hosts: hosts, sessionManager: sessionManager)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                focusedField = nil
                AppHaptics.impact(.medium)
                model.startInstall(
                    hosts: hosts,
                    modelContext: modelContext,
                    sessionManager: sessionManager
                )
            } label: {
                HStack(spacing: 8) {
                    if isInstalling {
                        ProgressView()
                            .controlSize(.small)
                        Text("Installing Public Key…")
                    } else {
                        Image(systemName: "server.rack")
                        Text("Install Public Key")
                    }
                }
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 24)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(palette.proBrandAmber)
            .foregroundStyle(ready ? palette.proBrandAmberButtonInk : .secondary)
            .disabled(!ready)

            if !isInstalling,
               let hint = model.validationError(hosts: hosts, sessionManager: sessionManager) {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Completion View

    private func completionView(_ summary: SSHKeyInstallerModel.CompletionSummary) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 12) {
                    ProSquircleIcon(
                        symbolName: "checkmark.shield.fill",
                        tint: palette.healthy,
                        size: .hero,
                        emphasis: .hero,
                        theme: theme
                    )

                    Text(
                        summary.outcome == .installed
                            ? "Public Key Installed"
                            : "Public Key Already Installed"
                    )
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)

                    Text(summary.endpointDisplay)
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 12) {
                    completionDetailRow(
                        symbol: "lock.doc.fill",
                        tint: palette.healthy,
                        title: "~/.ssh/authorized_keys ready",
                        detail: summary.outcome == .installed
                            ? "\"\(key.name)\" was appended with strict 700 / 600 permissions."
                            : "\"\(key.name)\" was already present; 700 / 600 permissions were verified."
                    )

                    if summary.boundKeyForFutureLogins {
                        Divider()
                            .overlay(palette.hairline)

                        completionDetailRow(
                            symbol: "key.horizontal.fill",
                            tint: palette.accent,
                            title: summary.createdNewHost
                                ? "Saved \"\(summary.hostTitle)\" with Key Auth"
                                : "Updated \"\(summary.hostTitle)\" to Key Auth",
                            detail: "Future logins to this host will authenticate using \"\(key.name)\"."
                        )
                    } else if summary.createdNewHost {
                        Divider()
                            .overlay(palette.hairline)

                        completionDetailRow(
                            symbol: "server.rack",
                            tint: palette.proBrandAmber,
                            title: "Saved \"\(summary.hostTitle)\" to Hosts",
                            detail: "Added to your Hosts list."
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .proSurfaceCard(theme: theme)

                Button {
                    AppHaptics.impact(.light)
                    dismiss()
                } label: {
                    Text("Done")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(palette.accent)
            }
            .frame(maxWidth: ProDesign.Layout.readableHeroWidth)
            .padding(.horizontal, 20)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
    }

    private func completionDetailRow(
        symbol: String,
        tint: Color,
        title: String,
        detail: String
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ProSquircleIcon(
                symbolName: symbol,
                tint: tint,
                size: .compact,
                theme: theme
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Field & Label Styling

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(sectionHeaderInk)
    }

    private func groupedRowDivider(leadingInset: CGFloat = 14) -> some View {
        Rectangle()
            .fill(cardDividerColor)
            .frame(height: 1)
            .padding(.leading, leadingInset)
            .padding(.trailing, 1)
    }

    private func savedHostOptionLabel(_ candidate: Host) -> String {
        let name = SSHOptionsBuilder.displayName(for: candidate)
        let endpoint = candidate.port == 22 ? candidate.hostname : "\(candidate.hostname):\(candidate.port)"
        if name.caseInsensitiveCompare(candidate.hostname) == .orderedSame {
            return endpoint
        }
        return "\(name) (\(endpoint))"
    }

    private func inlineFormTextFieldRow(
        title: String,
        placeholder: String,
        text: Binding<String>,
        field: Field,
        keyboardType: UIKeyboardType = .default,
        capitalization: TextInputAutocapitalization = .never,
        monospaced: Bool = false,
        submitLabel: SubmitLabel = .next,
        onSubmit: @escaping () -> Void = {}
    ) -> some View {
        AdaptiveKeyValueRow {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(primaryInk)
        } trailing: {
            TextField(placeholder, text: text)
                .keyboardType(keyboardType)
                .textInputAutocapitalization(capitalization)
                .autocorrectionDisabled()
                .font(monospaced ? .system(.subheadline, design: .monospaced) : .subheadline)
                .foregroundStyle(primaryInk)
                .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                .focused($focusedField, equals: field)
                .submitLabel(submitLabel)
                .onSubmit(onSubmit)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedField = field
        }
    }

    private func inlineFormSecureFieldRow(
        title: String,
        placeholder: String,
        text: Binding<String>,
        field: Field
    ) -> some View {
        AdaptiveKeyValueRow {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(primaryInk)
        } trailing: {
            SecureField(placeholder, text: text)
                .textContentType(.password)
                .font(.subheadline)
                .foregroundStyle(primaryInk)
                .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                .focused($focusedField, equals: field)
                .submitLabel(.go)
                .onSubmit {
                    focusedField = nil
                    if model.canInstall(hosts: hosts, sessionManager: sessionManager) {
                        model.startInstall(
                            hosts: hosts,
                            modelContext: modelContext,
                            sessionManager: sessionManager
                        )
                    }
                }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedField = field
        }
    }
}

private extension View {
    func smokedGroupedContainer(fill: Color, border: Color) -> some View {
        background(
            fill,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(border, lineWidth: 1)
        )
    }
}
