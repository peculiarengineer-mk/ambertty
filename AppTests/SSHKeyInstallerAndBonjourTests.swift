import Foundation
import Network
import SSHKit
import Store
import SwiftData
import XCTest
@testable import TermApp

final class SSHKeyInstallerAndBonjourTests: XCTestCase {
    private static let sampleEd25519Pub =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFIXqLXEbfHT1+1yBPxZtw+vrdZ+3Q1hBJY+ycVtjPKo keith@iphone"
    private static let sampleEnclavePub =
        "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBFX2 enclave@device"

    // MARK: - Info.plist Local Network & Bonjour Compliance

    func testInfoPlistContainsLocalNetworkUsageDescriptionAndBonjourServices() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let usage = try XCTUnwrap(info["NSLocalNetworkUsageDescription"] as? String)
        XCTAssertEqual(
            usage,
            "AmberTTY discovers nearby SSH servers and VNC desktops on your local network so you can connect without typing IP addresses."
        )

        let services = try XCTUnwrap(info["NSBonjourServices"] as? [String])
        XCTAssertTrue(services.contains("_ssh._tcp"))
        XCTAssertTrue(services.contains("_rfb._tcp"))
    }

    // MARK: - BonjourServiceBrowser Cold-Launch Safety & Lifecycle

    @MainActor
    func testBonjourServiceBrowserStaysIdleUntilExplicitlyStarted() {
        var createdDrivers: [SpyBonjourBrowseDriver] = []
        let sshBrowser = BonjourServiceBrowser(kind: .ssh) {
            let driver = SpyBonjourBrowseDriver()
            createdDrivers.append(driver)
            return driver
        }
        let vncBrowser = BonjourServiceBrowser(kind: .vnc) {
            let driver = SpyBonjourBrowseDriver()
            createdDrivers.append(driver)
            return driver
        }

        // Cold instantiation must never construct or start an NWBrowser.
        XCTAssertEqual(sshBrowser.status, .idle)
        XCTAssertFalse(sshBrowser.isScanning)
        XCTAssertTrue(sshBrowser.discoveredHosts.isEmpty)
        XCTAssertEqual(sshBrowser.defaultPort, 22)

        XCTAssertEqual(vncBrowser.status, .idle)
        XCTAssertFalse(vncBrowser.isScanning)
        XCTAssertEqual(vncBrowser.defaultPort, 5900)
        XCTAssertTrue(createdDrivers.isEmpty)

        // Starting begins scanning once for `_ssh._tcp`.
        sshBrowser.start()
        XCTAssertEqual(createdDrivers.count, 1)
        XCTAssertEqual(createdDrivers[0].startCallCount, 1)
        XCTAssertEqual(createdDrivers[0].startedServiceType, "_ssh._tcp")
        XCTAssertEqual(sshBrowser.status, .scanning)
        XCTAssertTrue(sshBrowser.isScanning)

        // Repeated start() while already scanning is a no-op.
        sshBrowser.start()
        XCTAssertEqual(createdDrivers.count, 1)
        XCTAssertEqual(createdDrivers[0].startCallCount, 1)

        // Stopping cancels the underlying driver.
        sshBrowser.stop()
        XCTAssertEqual(createdDrivers[0].stopCallCount, 1)
        XCTAssertEqual(sshBrowser.status, .stopped)
        XCTAssertFalse(sshBrowser.isScanning)
    }

    func testBonjourHostnameSanitizationHandlesApostrophesDiacriticsAvahiAndEdgeCases() {
        XCTAssertEqual(
            BonjourServiceBrowser.sanitizeHostname("Keith's Mac mini"),
            "Keiths-Mac-mini.local"
        )
        XCTAssertEqual(
            BonjourServiceBrowser.sanitizeHostname("Keith\u{2019}s Mac mini"),
            "Keiths-Mac-mini.local"
        )
        XCTAssertEqual(
            BonjourServiceBrowser.sanitizeHostname("Mac Studio (2)"),
            "Mac-Studio-2.local"
        )
        XCTAssertEqual(
            BonjourServiceBrowser.sanitizeHostname("ubuntu-dev [00:1a:2b:3c:4d:5e]"),
            "ubuntu-dev.local"
        )
        XCTAssertEqual(
            BonjourServiceBrowser.cleanServiceDisplayName("ubuntu-dev [00:1a:2b:3c:4d:5e]"),
            "ubuntu-dev"
        )
        XCTAssertEqual(
            BonjourServiceBrowser.sanitizeHostname("René’s Café Mac"),
            "Renes-Cafe-Mac.local"
        )
        XCTAssertEqual(
            BonjourServiceBrowser.sanitizeHostname("homelab.local."),
            "homelab.local"
        )
        XCTAssertEqual(
            BonjourServiceBrowser.sanitizeHostname("   ---   "),
            "host.local"
        )

        let veryLongName = String(repeating: "macbook-", count: 12)
        let sanitizedLong = BonjourServiceBrowser.sanitizeHostname(veryLongName)
        XCTAssertTrue(sanitizedLong.hasSuffix(".local"))
        let labelPart = String(sanitizedLong.dropLast(".local".count))
        XCTAssertLessThanOrEqual(labelPart.count, 63)
        XCTAssertFalse(labelPart.hasSuffix("-"))
    }

    @MainActor
    func testBonjourEndpointNormalizationDeduplicatesInterfacesAndHandlesPolicyDenied() {
        let driver = SpyBonjourBrowseDriver()
        let browser = BonjourServiceBrowser(kind: .vnc) { driver }

        browser.start()
        driver.emitResults([
            // Duplicate advertisement across two interfaces (e.g. Wi-Fi + Ethernet):
            BonjourDiscoveredEndpoint(name: "Keith's Mac mini", type: "_rfb._tcp", domain: "local."),
            BonjourDiscoveredEndpoint(name: "Keith's Mac mini", type: "_rfb._tcp", domain: "local."),
            BonjourDiscoveredEndpoint(
                name: "Studio Display Box [AA:BB:CC:DD:EE:FF]",
                type: "_rfb._tcp",
                domain: "local.",
                txtHost: "studio-box.local.",
                txtPort: 5901
            ),
        ])

        XCTAssertEqual(browser.discoveredHosts.count, 2)
        XCTAssertEqual(browser.discoveredHosts[0].serviceName, "Keith's Mac mini")
        XCTAssertEqual(browser.discoveredHosts[0].suggestedHostname, "Keiths-Mac-mini.local")
        XCTAssertEqual(browser.discoveredHosts[0].port, 5900)

        XCTAssertEqual(browser.discoveredHosts[1].serviceName, "Studio Display Box")
        XCTAssertEqual(browser.discoveredHosts[1].suggestedHostname, "studio-box.local")
        XCTAssertEqual(browser.discoveredHosts[1].port, 5901)

        // PolicyDenied (-65570) transitions cleanly to .permissionDenied and stops the driver.
        XCTAssertTrue(BonjourServiceBrowser.isPolicyDenied(.dns(DNSServiceErrorType(BonjourServiceBrowser.policyDeniedDNSErrorCode))))
        driver.emitState(.waitingPolicyDenied)
        XCTAssertEqual(browser.status, .permissionDenied)
        XCTAssertEqual(driver.stopCallCount, 1)
    }

    func testHostEditorAndVNCEditorPrefillFromDiscoveredLANHost() {
        let sshDiscovered = DiscoveredLANHost(
            id: "keiths-mac-mini|_ssh._tcp|local",
            serviceName: "Keith's Mac mini",
            serviceType: "_ssh._tcp",
            domain: "local.",
            suggestedHostname: "Keiths-Mac-mini.local",
            port: 22
        )
        let sshFields = HostEditorView.prefilledFields(from: sshDiscovered)
        XCTAssertEqual(sshFields.label, "Keith's Mac mini")
        XCTAssertEqual(sshFields.hostname, "Keiths-Mac-mini.local")
        XCTAssertEqual(sshFields.port, "22")

        let vncDiscovered = DiscoveredLANHost(
            id: "keiths-mac-mini|_rfb._tcp|local",
            serviceName: "Keith's Mac mini",
            serviceType: "_rfb._tcp",
            domain: "local.",
            suggestedHostname: "Keiths-Mac-mini.local",
            port: 5900
        )
        let vncFields = VNCEditorView.prefilledFields(from: vncDiscovered)
        XCTAssertEqual(vncFields.label, "Keith's Mac mini")
        XCTAssertEqual(vncFields.hostname, "Keiths-Mac-mini.local")
        XCTAssertEqual(vncFields.port, "5900")
    }

    // MARK: - POSIX authorized_keys Command & Validation

    func testAuthorizedKeysInstallCommandValidationAndPOSIXIdempotencyStructure() throws {
        let trickyCommentKey =
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFIXqLXEbfHT1+1yBPxZtw+vrdZ+3Q1hBJY+ycVtjPKo Keith's iPhone $(whoami) `id`"
        let cmd = try SSHKeyInstaller.authorizedKeysInstallCommand(publicKey: trickyCommentKey)

        XCTAssertTrue(cmd.contains("umask 077"))
        XCTAssertTrue(cmd.contains("mkdir -p ~/.ssh"))
        XCTAssertTrue(cmd.contains("chmod 700 ~/.ssh"))
        XCTAssertTrue(cmd.contains("tail -c 1 ~/.ssh/authorized_keys"))
        XCTAssertTrue(cmd.contains("grep -qxF --"))
        XCTAssertTrue(cmd.contains("chmod 600 ~/.ssh/authorized_keys"))
        // Single quote inside comment must be escaped with '\'' so $(whoami) and `id` remain inert inside single quotes.
        XCTAssertTrue(cmd.contains("Keith'\\''s iPhone $(whoami) `id`"))

        let enclaveCmd = try SSHKeyInstaller.authorizedKeysInstallCommand(publicKey: Self.sampleEnclavePub)
        XCTAssertTrue(enclaveCmd.contains("ecdsa-sha2-nistp256"))

        // Reject invalid inputs.
        XCTAssertThrowsError(try SSHKeyInstaller.authorizedKeysInstallCommand(publicKey: "   ")) { err in
            XCTAssertEqual(err as? SSHKeyInstallError, .emptyPublicKey)
        }
        XCTAssertThrowsError(
            try SSHKeyInstaller.authorizedKeysInstallCommand(
                publicKey: "\(Self.sampleEd25519Pub)\n\(Self.sampleEnclavePub)"
            )
        ) { err in
            XCTAssertEqual(err as? SSHKeyInstallError, .multilinePublicKey)
        }
        XCTAssertThrowsError(
            try SSHKeyInstaller.authorizedKeysInstallCommand(publicKey: "\(Self.sampleEd25519Pub)\n")
        ) { err in
            XCTAssertEqual(err as? SSHKeyInstallError, .multilinePublicKey)
        }
        XCTAssertThrowsError(
            try SSHKeyInstaller.authorizedKeysInstallCommand(
                publicKey: "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----"
            )
        ) { err in
            XCTAssertEqual(err as? SSHKeyInstallError, .privateKeyProvided)
        }
        XCTAssertThrowsError(
            try SSHKeyInstaller.authorizedKeysInstallCommand(publicKey: "rsa-2048 AAAAB3Nza comment")
        ) { err in
            XCTAssertEqual(err as? SSHKeyInstallError, .invalidPublicKeyFormat)
        }
        XCTAssertThrowsError(
            try SSHKeyInstaller.authorizedKeysInstallCommand(publicKey: "ssh-ed25519 $(reboot)")
        ) { err in
            XCTAssertEqual(err as? SSHKeyInstallError, .invalidPublicKeyFormat)
        }
    }

    // MARK: - SSHKeyInstallerModel End-to-End Flows & Host Binding

    @MainActor
    func testSSHKeyInstallerModelUpdatesSavedHostAndCreatesBoundAdHocHost() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Host.self, configurations: config)
        let context = container.mainContext

        let key = StoredKey(
            name: "iPhone Secure Enclave",
            type: .secureEnclaveP256,
            publicKey: Self.sampleEnclavePub
        )
        let savedHost = Host(
            label: "Mac mini",
            hostname: "Keiths-Mac-mini.local",
            port: 22,
            username: "keith",
            authMethod: "password",
            keyID: nil
        )
        context.insert(savedHost)
        try context.save()

        // 1. Install on saved Host with default `useKeyForFutureLogins == true`.
        let executor = MockSSHKeyInstallExecutor { request in
            XCTAssertEqual(request.host, "Keiths-Mac-mini.local")
            XCTAssertEqual(request.port, 22)
            XCTAssertEqual(request.username, "keith")
            XCTAssertTrue(request.command.contains("ecdsa-sha2-nistp256"))
            return SSHExecResult(stdout: "INSTALLED\n", stderr: "", exitCode: 0)
        }

        let savedModel = SSHKeyInstallerModel(
            key: key,
            initialHosts: [savedHost],
            executor: executor
        )
        XCTAssertTrue(savedModel.useKeyForFutureLogins)
        XCTAssertEqual(savedModel.targetMode, .savedHost)
        savedModel.oneTimePassword = "one-time-secret"

        await savedModel.performInstall(hosts: [savedHost], modelContext: context, sessionManager: nil)

        XCTAssertEqual(savedHost.authMethod, "key")
        XCTAssertEqual(savedHost.keyID, key.id)
        XCTAssertEqual(savedModel.oneTimePassword, "")
        if case .succeeded(let summary) = savedModel.phase {
            XCTAssertEqual(summary.outcome, .installed)
            XCTAssertTrue(summary.boundKeyForFutureLogins)
            XCTAssertFalse(summary.createdNewHost)
        } else {
            XCTFail("Expected .succeeded phase, got \(savedModel.phase)")
        }

        // 2. Install on a second saved Host with `useKeyForFutureLogins == false` (idempotent ALREADY_PRESENT).
        let untouchedHost = Host(
            label: "Staging",
            hostname: "staging.internal",
            port: 22,
            username: "deploy",
            authMethod: "password",
            keyID: nil
        )
        context.insert(untouchedHost)
        try context.save()

        let alreadyExecutor = MockSSHKeyInstallExecutor { _ in
            SSHExecResult(stdout: "ALREADY_PRESENT\n", stderr: "", exitCode: 0)
        }
        let noBindModel = SSHKeyInstallerModel(
            key: key,
            initialHosts: [untouchedHost],
            executor: alreadyExecutor
        )
        noBindModel.setUseKeyForFutureLogins(false)
        noBindModel.oneTimePassword = "pw2"

        await noBindModel.performInstall(hosts: [untouchedHost], modelContext: context, sessionManager: nil)

        XCTAssertEqual(untouchedHost.authMethod, "password")
        XCTAssertNil(untouchedHost.keyID)
        if case .succeeded(let summary) = noBindModel.phase {
            XCTAssertEqual(summary.outcome, .alreadyPresent)
            XCTAssertFalse(summary.boundKeyForFutureLogins)
        } else {
            XCTFail("Expected .succeeded phase")
        }

        // 3. Ad-hoc install with `useKeyForFutureLogins == true` creates a saved Host pre-bound to `key.id`.
        let adHocModel = SSHKeyInstallerModel(
            key: key,
            initialHosts: [],
            executor: executor
        )
        XCTAssertEqual(adHocModel.targetMode, .adHoc)
        XCTAssertTrue(adHocModel.useKeyForFutureLogins)
        XCTAssertTrue(adHocModel.saveAsNewHost)

        let discovered = DiscoveredLANHost(
            id: "studio|_ssh._tcp|local",
            serviceName: "Mac Studio",
            serviceType: "_ssh._tcp",
            domain: "local.",
            suggestedHostname: "Mac-Studio.local",
            port: 2222
        )
        adHocModel.applyDiscoveredHost(discovered)
        adHocModel.adHocUsername = "keith"
        adHocModel.oneTimePassword = "studio-pw"

        let adHocExecutor = MockSSHKeyInstallExecutor { req in
            XCTAssertEqual(req.host, "Mac-Studio.local")
            XCTAssertEqual(req.port, 2222)
            XCTAssertEqual(req.username, "keith")
            return SSHExecResult(stdout: "INSTALLED\n", stderr: "", exitCode: 0)
        }
        let adHocBoundModel = SSHKeyInstallerModel(
            key: key,
            initialHosts: [],
            executor: adHocExecutor
        )
        adHocBoundModel.applyDiscoveredHost(discovered)
        adHocBoundModel.adHocUsername = "keith"
        adHocBoundModel.oneTimePassword = "studio-pw"

        await adHocBoundModel.performInstall(hosts: [], modelContext: context, sessionManager: nil)

        let allSavedHosts = try context.fetch(FetchDescriptor<Host>())
        let createdStudio = try XCTUnwrap(allSavedHosts.first(where: { $0.hostname == "Mac-Studio.local" }))
        XCTAssertEqual(createdStudio.label, "Mac Studio")
        XCTAssertEqual(createdStudio.port, 2222)
        XCTAssertEqual(createdStudio.username, "keith")
        XCTAssertEqual(createdStudio.authMethod, "key")
        XCTAssertEqual(createdStudio.keyID, key.id)

        // 4. Ad-hoc install with `setSaveAsNewHost(false)` installs key without creating a Host record.
        let countBeforeEphemeral = try context.fetch(FetchDescriptor<Host>()).count
        let ephemeralModel = SSHKeyInstallerModel(
            key: key,
            initialHosts: [],
            executor: alreadyExecutor
        )
        ephemeralModel.adHocHostname = "temp-box.local"
        ephemeralModel.adHocUsername = "root"
        ephemeralModel.oneTimePassword = "temp-pw"
        ephemeralModel.setSaveAsNewHost(false)
        XCTAssertFalse(ephemeralModel.saveAsNewHost)
        XCTAssertFalse(ephemeralModel.useKeyForFutureLogins)

        await ephemeralModel.performInstall(hosts: [], modelContext: context, sessionManager: nil)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Host>()).count, countBeforeEphemeral)
    }

    @MainActor
    func testSSHKeyInstallerModelFallsBackToSingleRoundKeyboardInteractivePAM() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Host.self, configurations: config)
        let context = container.mainContext

        let key = StoredKey(
            name: "Ed25519 Primary",
            type: .ed25519,
            publicKey: Self.sampleEd25519Pub
        )

        let pamExecutor = MockSSHKeyInstallExecutor { request in
            switch request.auth {
            case .password:
                throw SSHError.authenticationFailed("Authentication failed")
            case .keyboardInteractive(let handler):
                let pamPrompt = Prompt(
                    name: "PAM Authentication",
                    instruction: "",
                    items: [.init(text: "Password:", echo: false)]
                )
                let firstRound = await handler(pamPrompt)
                XCTAssertEqual(firstRound, ["pam-secret"])
                // Subsequent rounds must return empty answers so the password is never re-sent in a loop.
                let secondRound = await handler(pamPrompt)
                XCTAssertTrue(secondRound.isEmpty)
                return SSHExecResult(stdout: "INSTALLED\n", stderr: "", exitCode: 0)
            default:
                XCTFail("Unexpected auth method")
                throw SSHError.authenticationFailed("Unexpected auth")
            }
        }

        let model = SSHKeyInstallerModel(
            key: key,
            initialHosts: [],
            executor: pamExecutor
        )
        model.adHocHostname = "mac-mini.local"
        model.adHocUsername = "keith"
        model.oneTimePassword = "pam-secret"

        await model.performInstall(hosts: [], modelContext: context, sessionManager: nil)

        if case .succeeded(let summary) = model.phase {
            XCTAssertEqual(summary.outcome, .installed)
            XCTAssertTrue(summary.boundKeyForFutureLogins)
            XCTAssertTrue(summary.createdNewHost)
        } else {
            XCTFail("Expected PAM fallback install to succeed, got \(model.phase)")
        }
    }

    @MainActor
    func testSSHKeyInstallerModelPromptsTOFUAndBlocksHostKeyMismatch() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Host.self, configurations: config)
        let context = container.mainContext

        let testService = "com.peculiarengineer.termapp.tests.installer-kh.\(UUID().uuidString)"
        let known = KnownHostsStore(service: testService)
        defer { try? known.forget(host: "fresh-pi.local", port: 22) }

        let serverKey1 = HostKey(
            type: .ed25519,
            sha256: Data(repeating: 0x11, count: 32),
            keyData: Data([1, 2, 3, 4])
        )
        let serverKey2 = HostKey(
            type: .ed25519,
            sha256: Data(repeating: 0x22, count: 32),
            keyData: Data([5, 6, 7, 8])
        )

        let key = StoredKey(
            name: "Homelab Key",
            type: .ed25519,
            publicKey: Self.sampleEd25519Pub
        )

        // First connect to unknown host pauses at .hostKeyPrompt until trusted.
        let tofuExecutor = MockSSHKeyInstallExecutor { req in
            let decision = await req.verifyHostKey(serverKey1)
            guard decision == .trust else {
                throw SSHError.hostKeyRejected
            }
            return SSHExecResult(stdout: "INSTALLED\n", stderr: "", exitCode: 0)
        }

        let tofuModel = SSHKeyInstallerModel(
            key: key,
            initialHosts: [],
            executor: tofuExecutor,
            knownHosts: known,
            knownHostsService: testService
        )
        tofuModel.adHocHostname = "fresh-pi.local"
        tofuModel.adHocUsername = "pi"
        tofuModel.oneTimePassword = "raspberry"

        let installTask = Task { @MainActor in
            await tofuModel.performInstall(hosts: [], modelContext: context, sessionManager: nil)
        }

        for _ in 0..<100 {
            if case .hostKeyPrompt = tofuModel.phase { break }
            if tofuModel.errorMessage != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        if case .hostKeyPrompt(let host, let port, let presented) = tofuModel.phase {
            XCTAssertEqual(host, "fresh-pi.local")
            XCTAssertEqual(port, 22)
            XCTAssertEqual(presented.fingerprint, serverKey1.fingerprint)
            tofuModel.trustPresentedHostKey(presented)
        } else {
            XCTFail("Expected .hostKeyPrompt phase, got \(tofuModel.phase)")
        }

        await installTask.value
        XCTAssertEqual(try known.fingerprint(host: "fresh-pi.local", port: 22), serverKey1.fingerprint)
        if case .succeeded = tofuModel.phase {
            // Expected
        } else {
            XCTFail("Expected .succeeded after trusting TOFU prompt, got \(tofuModel.phase)")
        }

        // Changed server host key must reject and enter .hostKeyMismatch.
        let mismatchExecutor = MockSSHKeyInstallExecutor { req in
            let decision = await req.verifyHostKey(serverKey2)
            XCTAssertEqual(decision, .reject)
            throw SSHError.hostKeyRejected
        }

        let mismatchModel = SSHKeyInstallerModel(
            key: key,
            initialHosts: [],
            executor: mismatchExecutor,
            knownHosts: known,
            knownHostsService: testService
        )
        mismatchModel.adHocHostname = "fresh-pi.local"
        mismatchModel.adHocUsername = "pi"
        mismatchModel.oneTimePassword = "raspberry"

        await mismatchModel.performInstall(hosts: [], modelContext: context, sessionManager: nil)
        if case .hostKeyMismatch(let host, let port, let stored, let presented) = mismatchModel.phase {
            XCTAssertEqual(host, "fresh-pi.local")
            XCTAssertEqual(port, 22)
            XCTAssertEqual(stored, serverKey1.fingerprint)
            XCTAssertEqual(presented.fingerprint, serverKey2.fingerprint)
        } else {
            XCTFail("Expected .hostKeyMismatch phase when server fingerprint changes, got \(mismatchModel.phase)")
        }
    }

    @MainActor
    func testSyncAvailableHostsSwitchesToSavedHostAndRestoresPreselectedHost() {
        let key = StoredKey(
            name: "Dev Key",
            type: .ed25519,
            publicKey: Self.sampleEd25519Pub
        )
        let hostA = Host(label: "Alpha", hostname: "alpha.internal", username: "dev")
        let hostB = Host(label: "Beta", hostname: "beta.internal", username: "dev")

        // Simulates SSHKeyInstallerSheet cold init before SwiftData @Query populates hosts.
        let model = SSHKeyInstallerModel(key: key, initialHosts: [], preselectedHostID: hostB.id)
        XCTAssertEqual(model.targetMode, .adHoc)
        XCTAssertNil(model.selectedHostID)

        model.syncAvailableHosts([hostA, hostB])
        XCTAssertEqual(model.targetMode, .savedHost)
        XCTAssertEqual(model.selectedHostID, hostB.id)

        // Once the user explicitly switches to New Host (adHoc), subsequent syncs respect their choice.
        model.targetMode = .adHoc
        model.syncAvailableHosts([hostA, hostB])
        XCTAssertEqual(model.targetMode, .adHoc)

        // Missing preselectedHostID falls back to the first available host.
        let fallbackModel = SSHKeyInstallerModel(key: key, initialHosts: [], preselectedHostID: UUID())
        fallbackModel.syncAvailableHosts([hostA, hostB])
        XCTAssertEqual(fallbackModel.targetMode, .savedHost)
        XCTAssertEqual(fallbackModel.selectedHostID, hostA.id)
    }
}

// MARK: - Test Doubles

@MainActor
private final class SpyBonjourBrowseDriver: BonjourBrowseDriving {
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var startedServiceType: String?
    private var stateHandler: (@MainActor (BonjourBrowseStateEvent) -> Void)?
    private var resultsHandler: (@MainActor ([BonjourDiscoveredEndpoint]) -> Void)?

    func start(
        serviceType: String,
        onStateChange: @escaping @MainActor (BonjourBrowseStateEvent) -> Void,
        onResultsChange: @escaping @MainActor ([BonjourDiscoveredEndpoint]) -> Void
    ) {
        startCallCount += 1
        startedServiceType = serviceType
        stateHandler = onStateChange
        resultsHandler = onResultsChange
    }

    func stop() {
        stopCallCount += 1
        stateHandler = nil
        resultsHandler = nil
    }

    func emitState(_ event: BonjourBrowseStateEvent) {
        stateHandler?(event)
    }

    func emitResults(_ endpoints: [BonjourDiscoveredEndpoint]) {
        resultsHandler?(endpoints)
    }
}

private struct MockSSHKeyInstallExecutor: SSHKeyInstallCommandExecuting {
    let handler: @Sendable (SSHKeyInstallExecRequest) async throws -> SSHExecResult

    func execute(_ request: SSHKeyInstallExecRequest) async throws -> SSHExecResult {
        try await handler(request)
    }
}
