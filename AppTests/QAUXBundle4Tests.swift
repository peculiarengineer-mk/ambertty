import Foundation
import SSHKit
import Store
import SwiftData
import SwiftUI
import XCTest
@testable import TermApp

final class QAUXBundle4Tests: XCTestCase {
    // Test fixture from `ssh-keygen -t ed25519 -N secret` (aes256-ctr + bcrypt)
    private static let encryptedOpenSSHCTRKey = """
    -----BEGIN OPENSSH PRIVATE KEY-----
    b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABBUsJJQXD
    ux6Ijt2wsssnW0AAAAGAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIHQSKvNocJRNyv9b
    FBGPySnN7UC5wdwymmrGFlHVQQ8KAAAAkBcw/Y8e3z491UVfkfhK9s5mllvrpxQVuaNWnV
    RdxW0CbbWR1JRsOYLUG+IuSPvk6hJmz4lEa9ATwLpwnSMpd7a/Ef9xi+FjudZcho91JP1T
    OUMKdXz+ONQkuvWX0/NkxDzmeU/hIPKA9HIkv0tvMuIrrEfxXPK8+aA9p8JZ39/CBNDDNm
    BO1hEgor+/vV/2tQ==
    -----END OPENSSH PRIVATE KEY-----
    """

    // Test fixture from `ssh-keygen -t ed25519 -Z aes256-cbc -N secret -C cbc`
    private static let encryptedOpenSSHCBCKey = """
    -----BEGIN OPENSSH PRIVATE KEY-----
    b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jYmMAAAAGYmNyeXB0AAAAGAAAABBxVXAk/c
    Gw3YrlA6JUngewAAAAGAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIFIXqLXEbfHT1+1y
    BPxZtw+vrdZ+3Q1hBJY+ycVtjPKoAAAAkG0jE7myIVztY1ptXEZqPZ1xMt21nS341Wl3qf
    UPlOB6alR/5Prt2tWcUaWMaGdho+ShLqU6UHThMeVknjaluonW2pgDw6hcxRh+oaWd8fb9
    9l9eKXLCD2Y1aaWYJi4NNcdWr2giXUPgtzGDF9//7Rza5W32K9zqxdeQWQmEYnWBc2etWN
    BcJdPCMjBBLBkLug==
    -----END OPENSSH PRIVATE KEY-----
    """

    // Legacy encrypted RSA PEM (`Proc-Type: 4,ENCRYPTED`, `DEK-Info: AES-128-CBC`, passphrase: `secret`)
    private static let encryptedRSAPEMKey = """
    -----BEGIN RSA PRIVATE KEY-----
    Proc-Type: 4,ENCRYPTED
    DEK-Info: AES-128-CBC,AA573708555CB617D062BCEA53A4A85F

    VP5pWYJrIh2PFX3kK58R82tacoUTHHgTDK3O96H57B2L+cv6f1ha/4qKkf+BuZ4o
    1i0VmLjKlZLOtB6YmakYRL81kGj2qWaqB/xkvTED2rpxb127Irl4C6ZZNOYcYUmE
    HMCjrFJidRTLc9RzzHoT3OaTceTvdN3GKxn6T3YShGyYSTypKFVtMT19T5Z9KB6W
    onLTrtNxS+k1BJcp5sNmasrg9eB3gb2oDcE8bJulzrf9A8sDjuBIaTJqeLyxLtHl
    wVGFirkoq5s5VTYp258BBV8xzG+EIkx7Q15YE1yI5RXwSinnu31OozsstRVQqW2T
    6IoptH6Zg6VdYsM4Jn0yGcsol2AjUCCwjBHy8iopiu6MZTKEw59jS3gL35JG+HAr
    PN81CQcyQ8MKrVw9ZzQ++nzSNpSeoObB5fVQJUssxVZcuoCKUQmf8Af9f4LHV3oG
    xtriENkfzcaPomupMPC+G3peDAGiwa6HOZEe/jxmFBYUXarx4hNGdtIkmVLhWV3y
    A0Zb8zW15fJ1n9d4osOg9OpzkVyi+gAwnEEpWMwuBOkUfOnaEPdWd0MQOBn9UxdK
    2DLK76+7CtasgsUnE6HZ/0N34nJvp5SMHmQN08hqCjQGE6lc3RpU0mrDaKtXNSqR
    o5qnDr+cUhlQYvx8BctG7TIK2ER479TThwHkIcWAIWiuYeZFxYjUkdWswqsSpo1Y
    SPj/z3qYOuxrkXDVBpgPVrUFemtZCoujoFysHIWQZAr5BtaF+Ca5XXwdJuVbGlq+
    KznNBv2et43xWTZrrJhKKgMB3Ji4ILjSc3xcF2lfHVvDYmyR6wnnax3e6AnbeBnH
    hF2hZI6J2n+XSvvVhkhKUnjBKmF3ji7h7VL0FxCOXsavAgF7IOgK6RZNo7AzjLx+
    mJtE4We7ynFZ5FBlK2HJ+q4yWh/lL+brTZVWjRPzFZcgD8PYhEWB1MPpMx1yEZUB
    07awm/eZ7ZIwC77XKhF34p/J+66GBH9LFh4BMZ6QofljCLRq1Ecx1tLeGgK/mPhb
    P3R3Ip7BN793y9V8o72Dt6C7x8QS95Q6od+e9ZCYiha9wubrOEbAwQ0rsZqRBZ+J
    3UtH7qGG9HSUl7sTmxBPw5ruVV6uY9QeM97550KngDeMuFadfTSj297t1XIaiRQC
    oSNS4iIBR3C3uarRgR60ASTlbMXdMthtvrdPr8zayjB2VQsU+DpIOOWfZSZAjmmU
    KmdjugegbLSdQeR9mbnaVvV7gGjbCDQjMvPrMOkIVmKxPO8v8II9RVNjOcF0I+ko
    hzv8gN33tMN/DJDPaMx1OJ+N+4C+ZW/+ad6j85hlm+vRomMBZx9appuY6/2FjOvl
    ef1yPe3hMj9jjbO3IaA/DMgn+4q6imdr/qHYndB0hz2ZbfftYuyCb5icPjr+B8hY
    9GIe5mZ7rDnXoD+h0Ec6W3t9I98nkCu9Qk3FzlqLlelm6vH8xFtHKaO3Fnukx18S
    kKNiNIXNnSyNnow1wSkJBE5EDH+hybVwTUPD2fKgCHBzuCl+c/KIjBbxLV+Jp7x5
    whZTR9iNJBqA4jw/5o9t6I7QmYE+CnsJkZ8pD0QIgoCj4NChYWweNbLky9VZM6ee
    -----END RSA PRIVATE KEY-----
    """

    // MARK: - 1. P0-9 & P1-10: Encrypted Key Passphrase Validation & Inline Auth Retry

    func testKeyImporterValidatesEncryptedOpenSSHAndPEMPassphrasesBeforeSaving() throws {
        // OpenSSH CTR & CBC validation
        XCTAssertNoThrow(try KeyImporter.validatePassphrase("secret", for: Self.encryptedOpenSSHCTRKey))
        XCTAssertNoThrow(try KeyImporter.validatePassphrase("secret", for: Self.encryptedOpenSSHCBCKey))
        XCTAssertThrowsError(try KeyImporter.validatePassphrase("wrong-pass", for: Self.encryptedOpenSSHCTRKey)) { err in
            XCTAssertEqual(err as? KeyImportError, .incorrectPassphrase)
        }
        XCTAssertThrowsError(try KeyImporter.validatePassphrase("", for: Self.encryptedOpenSSHCBCKey)) { err in
            XCTAssertEqual(err as? KeyImportError, .incorrectPassphrase)
        }

        // Encrypted legacy RSA PEM validation
        XCTAssertNoThrow(try KeyImporter.validatePassphrase("secret", for: Self.encryptedRSAPEMKey))
        XCTAssertThrowsError(try KeyImporter.validatePassphrase("bad-pem-pass", for: Self.encryptedRSAPEMKey)) { err in
            XCTAssertEqual(err as? KeyImportError, .incorrectPassphrase)
        }

        let store = KeyStore()
        let uniqueBadName = "qa-bad-pass-\(UUID().uuidString)"
        XCTAssertThrowsError(
            try KeyImporter.importKey(
                name: uniqueBadName,
                text: Self.encryptedOpenSSHCTRKey,
                passphrase: "typo",
                savePassphrase: true,
                store: store
            )
        ) { err in
            XCTAssertEqual(err as? KeyImportError, .incorrectPassphrase)
        }
        // Verify nothing was saved to Keychain on failed passphrase validation.
        XCTAssertFalse((try store.list()).contains { $0.name == uniqueBadName })

        XCTAssertThrowsError(
            try KeyImporter.importKey(
                name: uniqueBadName,
                text: Self.encryptedOpenSSHCTRKey,
                passphrase: nil,
                savePassphrase: true,
                store: store
            )
        ) { err in
            XCTAssertEqual(err as? KeyImportError, .passphraseRequired)
        }

        // Valid passphrase imports and persists passphrase cleanly.
        let validName = "qa-valid-pass-\(UUID().uuidString)"
        let imported = try KeyImporter.importKey(
            name: validName,
            text: Self.encryptedRSAPEMKey,
            passphrase: "secret",
            savePassphrase: true,
            store: store
        )
        defer { try? store.delete(imported) }
        XCTAssertEqual(try store.passphrase(for: imported), "secret")
    }

    func testAuthAndKeyDecryptionErrorClassification() {
        XCTAssertTrue(
            HostConnectionModel.isAuthenticationOrKeyDecryptionError(
                SSHError.authenticationFailed("Authentication failed")
            )
        )
        XCTAssertTrue(
            HostConnectionModel.isAuthenticationOrKeyDecryptionError(
                SSHError.protocolError(code: -16, message: "Unable to extract public key from private key file")
            )
        )
        XCTAssertTrue(
            HostConnectionModel.isAuthenticationOrKeyDecryptionError(
                SSHError.protocolError(code: -19, message: "Publickey unverified")
            )
        )
        XCTAssertTrue(
            HostConnectionModel.isAuthenticationOrKeyDecryptionError(
                SSHError.protocolError(code: -1, message: "Failed to decrypt PEM passphrase")
            )
        )
        XCTAssertFalse(
            HostConnectionModel.isAuthenticationOrKeyDecryptionError(
                SSHError.connectionFailed("Connection refused")
            )
        )
        XCTAssertFalse(
            HostConnectionModel.isAuthenticationOrKeyDecryptionError(
                SSHError.timeout
            )
        )
        XCTAssertFalse(
            HostConnectionModel.isAuthenticationOrKeyDecryptionError(
                SSHError.protocolError(code: -7, message: "Unable to send socket data")
            )
        )
    }

    @MainActor
    func testConnectFlowBypassesBadSavedPassphraseAndRepromptsInlineAfterInteractiveAuthFailure() throws {
        let store = KeyStore()
        let key = try KeyImporter.importKey(
            name: "qa-flow-key-\(UUID().uuidString)",
            text: Self.encryptedOpenSSHCTRKey,
            passphrase: "secret",
            savePassphrase: false,
            store: store
        )
        defer { try? store.delete(key) }
        // Simulate a stale/wrong passphrase previously saved in Keychain.
        try store.savePassphrase("stale-wrong-passphrase", for: key)

        let keyHost = Host(
            label: "KeyBox",
            hostname: "10.20.30.40",
            port: 22,
            username: "ops",
            authMethod: "key",
            keyID: key.id
        )
        let keyModel = HostConnectionModel(host: keyHost)
        // Non-interactive failure with libssh2 `-16` key decryption error marks `lastFailedWithAuth = true`.
        keyModel.handleConnectFailure(
            SSHError.protocolError(code: -16, message: "Wrong passphrase or invalid private key file"),
            submittedInteractivePurpose: nil
        )
        XCTAssertTrue(keyModel.lastFailedWithAuth)

        // Tapping Retry now bypasses the bad saved passphrase and prompts for passphrase instead of looping!
        keyModel.retry()
        XCTAssertTrue(keyModel.bypassSavedSecrets)
        guard case .input(let passphraseRequest) = keyModel.phase else {
            return XCTFail("Expected .input(.passphrase) on retry, got \(keyModel.phase)")
        }
        XCTAssertEqual(passphraseRequest.purpose, .passphrase)

        // Interactive passphrase submission failing with decryption error stays in `.input` with inline error!
        keyModel.handleConnectFailure(
            SSHError.protocolError(code: -16, message: "Unable to decrypt private key"),
            submittedInteractivePurpose: .passphrase
        )
        XCTAssertNotNil(keyModel.authErrorMessage)
        guard case .input(let retryPassphraseRequest) = keyModel.phase else {
            return XCTFail("Expected inline .input(.passphrase) after interactive failure, got \(keyModel.phase)")
        }
        XCTAssertEqual(retryPassphraseRequest.purpose, .passphrase)
        XCTAssertEqual(retryPassphraseRequest.errorMessage, keyModel.authErrorMessage)

        // Interactive password submission failing with authenticationFailed stays in `.input` with inline error!
        let pwHost = Host(label: "PWBox", hostname: "10.20.30.41", username: "root", authMethod: "password")
        let pwModel = HostConnectionModel(host: pwHost)
        pwModel.start()
        pwModel.updateUsername("ubuntu")
        XCTAssertEqual(pwModel.username, "ubuntu")
        XCTAssertEqual(pwHost.username, "ubuntu")

        pwModel.handleConnectFailure(
            SSHError.authenticationFailed("Permission denied"),
            submittedInteractivePurpose: .password
        )
        XCTAssertTrue(pwModel.bypassSavedSecrets)
        XCTAssertNotNil(pwModel.authErrorMessage)
        guard case .input(let pwRetryRequest) = pwModel.phase else {
            return XCTFail("Expected inline .input(.password) after wrong password, got \(pwModel.phase)")
        }
        XCTAssertEqual(pwRetryRequest.purpose, .password)
        XCTAssertTrue(pwRetryRequest.title.contains("ubuntu@10.20.30.41"))
        XCTAssertEqual(pwRetryRequest.errorMessage, pwModel.authErrorMessage)
    }

    // MARK: - 2. P0-10: SSHConfigParser & SSHConfigImportView Reliability

    func testSSHConfigParserWildcardInheritanceNegationAndSingleLabelAliases() {
        let config = """
        Host *
            Port 2200
            ForwardAgent no

        Host *.corp.internal !bastion.corp.internal
            User corpdev
            ProxyJump ops@bastion.corp.internal:2222
            ForwardAgent yes

        Host prod-*
            User deploy
            IdentityFile ~/.ssh/id_prod_ed25519
            Port 2222

        Host api.corp.internal
            HostName 10.10.1.15

        Host bastion.corp.internal
            User ops
            Port 2222

        Host prod-worker
            ForwardAgent yes

        Host devbox
            User tailscale
            Port 22
        """

        let entries = SSHConfigParser.parse(config)
        XCTAssertEqual(entries.map(\.alias), [
            "api.corp.internal",
            "bastion.corp.internal",
            "prod-worker",
            "devbox",
        ])

        let api = entries[0]
        XCTAssertEqual(api.hostname, "10.10.1.15")
        XCTAssertEqual(api.username, "corpdev")
        XCTAssertEqual(api.port, 2200)
        XCTAssertEqual(api.proxyJump, "ops@bastion.corp.internal:2222")
        XCTAssertTrue(api.forwardAgent)

        // Negated `!bastion.corp.internal` does not inherit ProxyJump from `*.corp.internal`.
        let bastion = entries[1]
        XCTAssertEqual(bastion.hostname, "bastion.corp.internal")
        XCTAssertEqual(bastion.username, "ops")
        XCTAssertEqual(bastion.port, 2222)
        XCTAssertNil(bastion.proxyJump)
        XCTAssertFalse(bastion.forwardAgent)

        // Single-label `prod-worker` inherits `prod-*` directives and defaults `hostname = alias`.
        let prodWorker = entries[2]
        XCTAssertEqual(prodWorker.hostname, "prod-worker")
        XCTAssertEqual(prodWorker.username, "deploy")
        XCTAssertEqual(prodWorker.port, 2222)
        XCTAssertEqual(prodWorker.identityFile, "~/.ssh/id_prod_ed25519")
        XCTAssertTrue(prodWorker.forwardAgent)

        // Single-label Tailscale/LAN `devbox` with `User` defaults `hostname = "devbox"`.
        let devbox = entries[3]
        XCTAssertEqual(devbox.hostname, "devbox")
        XCTAssertEqual(devbox.username, "tailscale")
        XCTAssertEqual(devbox.port, 22)
    }

    @MainActor
    func testSSHConfigImportMatchesKeysWarnsUnmatchedAppliesDefaultUserAndAutoCreatesProxyJump() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Host.self, configurations: config)
        let context = container.mainContext

        let matchedKey = StoredKey(
            name: "id_prod_ed25519",
            type: .ed25519,
            publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey1 prod@laptop"
        )
        let commentMatchedKey = StoredKey(
            name: "Work Laptop",
            type: .ed25519,
            publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey2 ~/.ssh/id_corp_bastion"
        )
        let deviceKeys = [matchedKey, commentMatchedKey]

        let entryWithMatchedKey = SSHConfigEntry(
            alias: "prod-api",
            hostname: "10.0.1.10",
            port: 22,
            username: "",
            identityFile: "~/.ssh/id_prod_ed25519",
            proxyJump: "jumpuser@bastion.example.org:2222"
        )
        let entryWithMissingKey = SSHConfigEntry(
            alias: "staging-api",
            hostname: "10.0.2.10",
            port: 22,
            username: "ubuntu",
            identityFile: "~/.ssh/id_missing_staging.pem",
            proxyJump: "jumpuser@bastion.example.org:2222"
        )
        let entryMatchedByComment = SSHConfigEntry(
            alias: "corp-db",
            hostname: "10.0.3.10",
            port: 22,
            username: "",
            identityFile: "~/.ssh/id_corp_bastion.pub"
        )

        // Verify unmatched IdentityFile reports basename and falls back to `"password"`, never broken key/nil.
        let missingAuth = SSHConfigImportHelper.resolveAuth(for: entryWithMissingKey, deviceKeys: deviceKeys)
        XCTAssertEqual(missingAuth.authMethod, "password")
        XCTAssertNil(missingAuth.keyID)
        XCTAssertEqual(missingAuth.unmatchedKeyBasename, "id_missing_staging.pem")

        let created = try SSHConfigImportHelper.importEntries(
            [entryWithMatchedKey, entryWithMissingKey, entryMatchedByComment],
            defaultUsername: "ec2-user",
            deviceKeys: deviceKeys,
            existingHosts: [],
            in: context
        )

        // 3 selected hosts + 1 deduplicated auto-created inline ProxyJump bastion = 4 hosts.
        XCTAssertEqual(created.count, 4)

        let prodHost = try XCTUnwrap(created.first { $0.label == "prod-api" })
        XCTAssertEqual(prodHost.username, "ec2-user")
        XCTAssertEqual(prodHost.authMethod, "key")
        XCTAssertEqual(prodHost.keyID, matchedKey.id)

        let stagingHost = try XCTUnwrap(created.first { $0.label == "staging-api" })
        XCTAssertEqual(stagingHost.username, "ubuntu")
        XCTAssertEqual(stagingHost.authMethod, "password")
        XCTAssertNil(stagingHost.keyID)

        let dbHost = try XCTUnwrap(created.first { $0.label == "corp-db" })
        XCTAssertEqual(dbHost.username, "ec2-user")
        XCTAssertEqual(dbHost.authMethod, "key")
        XCTAssertEqual(dbHost.keyID, commentMatchedKey.id)

        let autoBastion = try XCTUnwrap(created.first { $0.hostname == "bastion.example.org" })
        XCTAssertEqual(autoBastion.username, "jumpuser")
        XCTAssertEqual(autoBastion.port, 2222)
        XCTAssertEqual(prodHost.proxyJumpHostID, autoBastion.id)
        XCTAssertEqual(stagingHost.proxyJumpHostID, autoBastion.id)
    }

    // MARK: - 3. P0-11 & P1-12: Quick Connect & HostEditorView Fixes

    @MainActor
    func testHostEditorPersistsUnsavedQuickConnectHostAndAutoCommitsPendingTag() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Host.self, configurations: config)
        let context = container.mainContext

        // Ephemeral Quick Connect host (`modelContext == nil`).
        let quickConnectHost = Host(
            label: "203.0.113.42",
            hostname: "203.0.113.42",
            port: 22,
            username: "root",
            authMethod: "password"
        )
        XCTAssertNil(quickConnectHost.modelContext)

        let result = try HostEditorView.persistHostRecord(
            existingHost: quickConnectHost,
            previouslyCreated: nil,
            label: "Edge Box",
            hostname: "203.0.113.42",
            port: 2222,
            username: "deploy",
            authMethod: "password",
            keyID: nil,
            tags: ["prod"],
            pendingTagInput: "  edge  ",
            tmuxOn: false,
            tmux: "",
            proxyJumpHostID: nil,
            forwardAgent: false,
            in: context
        )
        XCTAssertTrue(result.insertedNewRecord)
        XCTAssertNotNil(quickConnectHost.modelContext)

        let fetched = try context.fetch(FetchDescriptor<Host>())
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].id, quickConnectHost.id)
        XCTAssertEqual(fetched[0].label, "Edge Box")
        XCTAssertEqual(fetched[0].port, 2222)
        XCTAssertEqual(fetched[0].username, "deploy")
        XCTAssertEqual(fetched[0].tags, ["prod", "edge"])
    }

    @MainActor
    func testHostEditorAutoSplitsPastedEndpointsRejectsStrayCharsAndFindsDuplicates() {
        XCTAssertEqual(
            HostEditorView.parsePastedHostnameEndpoint("ssh deploy@192.168.1.25:2222"),
            .init(user: "deploy", hostname: "192.168.1.25", port: 2222)
        )
        XCTAssertEqual(
            HostEditorView.parsePastedHostnameEndpoint("ssh://ubuntu@example.org:2200/"),
            .init(user: "ubuntu", hostname: "example.org", port: 2200)
        )
        XCTAssertEqual(
            HostEditorView.parsePastedHostnameEndpoint("admin@10.0.0.9:2201"),
            .init(user: "admin", hostname: "10.0.0.9", port: 2201)
        )
        XCTAssertNil(HostEditorView.parsePastedHostnameEndpoint("plain.example.com"))

        // Reject stray `@` or `/` in hostname validation.
        XCTAssertNotNil(HostEditorView.validateHostFields(hostname: "bad@host@two", user: "root", port: 22))
        XCTAssertNotNil(HostEditorView.validateHostFields(hostname: "example.com/path", user: "root", port: 22))
        XCTAssertNil(HostEditorView.validateHostFields(hostname: "clean.example.com", user: "root", port: 22))

        // Duplicate host detection is case-insensitive on hostname and excludes self.
        let existing = Host(label: "Prod", hostname: "API.Example.com", port: 2222, username: "deploy")
        XCTAssertEqual(
            HostEditorView.findDuplicateHost(
                username: "deploy",
                hostname: "api.example.com",
                port: 2222,
                excludingID: nil,
                in: [existing]
            )?.id,
            existing.id
        )
        XCTAssertNil(
            HostEditorView.findDuplicateHost(
                username: "deploy",
                hostname: "api.example.com",
                port: 2222,
                excludingID: existing.id,
                in: [existing]
            )
        )
    }

    func testQuickConnectParseHandlesSchemesFlagsAndDefaultRootUser() {
        // Plain search word must NOT trigger Quick Connect.
        XCTAssertNil(QuickConnectTarget.parse("production"))

        // `ssh <ip-or-host>` omitting `user@` defaults to `root`.
        XCTAssertEqual(
            QuickConnectTarget.parse("ssh 203.0.113.9"),
            QuickConnectTarget(user: "root", host: "203.0.113.9", port: 22)
        )

        // `ssh://` scheme + trailing `/`
        XCTAssertEqual(
            QuickConnectTarget.parse("ssh://198.51.100.7:2222/"),
            QuickConnectTarget(user: "root", host: "198.51.100.7", port: 2222)
        )
        XCTAssertEqual(
            QuickConnectTarget.parse("ssh://ops@bastion.example.com:2202/"),
            QuickConnectTarget(user: "ops", host: "bastion.example.com", port: 2202)
        )
        // Non-root URL path is rejected.
        XCTAssertNil(QuickConnectTarget.parse("ssh://bastion.example.com/ unexpected/path"))
        XCTAssertNil(QuickConnectTarget.parse("ssh://bastion.example.com/subpath"))

        // `-l <user>`, `-p <port>`, and benign flags (`-A`, `-a`, `-v`, `-C`, `-t`, `-i`, `-J`, `-o`)
        XCTAssertEqual(
            QuickConnectTarget.parse(
                "ssh -A -v -C -t -i ~/.ssh/id_ed25519 -J jump@bastion -o StrictHostKeyChecking=no -l ubuntu -p 2222 10.0.4.12"
            ),
            QuickConnectTarget(user: "ubuntu", host: "10.0.4.12", port: 2222)
        )
        XCTAssertEqual(
            QuickConnectTarget(user: "ubuntu", host: "10.0.4.12", port: 2222).display,
            "ubuntu@10.0.4.12:2222"
        )
    }

    // MARK: - 4. P1-5: Free-Tier Upfront Gating on HostListView VNC & CloudTabView Tokens

    func testFreeTierUpfrontGatingForVNCAndCloudTokens() {
        XCTAssertFalse(HostListView.canPresentVNCEditorUpfront(isProUnlocked: false))
        XCTAssertTrue(HostListView.canPresentVNCEditorUpfront(isProUnlocked: true))
        XCTAssertTrue(HostListView.addVNCMenuTitle(isProUnlocked: false).contains("PRO"))
        XCTAssertEqual(HostListView.addVNCMenuTitle(isProUnlocked: true), "Add VNC Desktop")

        XCTAssertFalse(CloudTabView.shouldShowCloudTokensToolbarButton(isProUnlocked: false))
        XCTAssertTrue(CloudTabView.shouldShowCloudTokensToolbarButton(isProUnlocked: true))
    }

    // MARK: - 5. P1-9 & P2-3: DigitalOcean Sync to Hosts & Cloudflare DNS Upsert Safety

    @MainActor
    func testCloudHostSyncPreservesUserCustomizationsMergesTagsAndMatchesOnlyAccountKeys() throws {
        let homePiKey = StoredKey(
            name: "Home Pi",
            type: .ed25519,
            publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHomePiKeyOnly pi@lan"
        )
        let doCloudKey = StoredKey(
            name: "Cloud Prod",
            type: .ed25519,
            publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICloudAccountKey ops@cloud"
        )
        let unrelatedDOAccountKey = DOSSHKey(
            id: 101,
            name: "Other Laptop",
            fingerprint: "aa:bb:cc",
            publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOtherDeviceKey laptop"
        )
        let matchingDOAccountKey = DOSSHKey(
            id: 102,
            name: "Cloud Prod",
            fingerprint: "dd:ee:ff",
            publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICloudAccountKey different-comment"
        )

        // Unrelated local key must NOT be bound when accountKeys is empty or unmatched!
        let noAccountAuth = CloudHostSync.preferredSSHAuth(matchingAccountKeys: [], localKeys: [homePiKey])
        XCTAssertEqual(noAccountAuth.authMethod, "password")
        XCTAssertNil(noAccountAuth.keyID)

        let unmatchedAuth = CloudHostSync.preferredSSHAuth(
            matchingAccountKeys: [unrelatedDOAccountKey],
            localKeys: [homePiKey]
        )
        XCTAssertEqual(unmatchedAuth.authMethod, "password")
        XCTAssertNil(unmatchedAuth.keyID)

        let matchedAuth = CloudHostSync.preferredSSHAuth(
            matchingAccountKeys: [unrelatedDOAccountKey, matchingDOAccountKey],
            localKeys: [homePiKey, doCloudKey]
        )
        XCTAssertEqual(matchedAuth.authMethod, "key")
        XCTAssertEqual(matchedAuth.keyID, doCloudKey.id)

        // SwiftData sync preserves custom label, custom domain hostname, and user-added tags.
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Host.self, configurations: config)
        let context = container.mainContext

        let customizedIPHost = Host(
            label: "My Custom API Label",
            hostname: "203.0.113.10",
            port: 22,
            username: "deploy",
            authMethod: "password",
            tags: ["prod", "backend"],
            source: "droplet"
        )
        let customizedDomainHost = Host(
            label: "web-node-1",
            hostname: "web.example.com",
            port: 22,
            username: "root",
            authMethod: "password",
            tags: ["edge"],
            source: "droplet"
        )
        context.insert(customizedIPHost)
        context.insert(customizedDomainHost)
        try context.save()

        let droplets = [
            DODroplet(
                id: 1,
                name: "raw-droplet-1",
                status: "active",
                memory: 1024,
                vcpus: 1,
                disk: 25,
                regionSlug: "nyc3",
                regionName: "New York 3",
                sizeSlug: "s-1vcpu-1gb",
                imageName: "Ubuntu 24.04",
                publicIPv4: "203.0.113.10"
            ),
            DODroplet(
                id: 2,
                name: "web-node-1",
                status: "active",
                memory: 2048,
                vcpus: 2,
                disk: 50,
                regionSlug: "sfo3",
                regionName: "San Francisco 3",
                sizeSlug: "s-2vcpu-2gb",
                imageName: "Ubuntu 24.04",
                publicIPv4: "198.51.100.55"
            ),
        ]

        let syncResult = try CloudHostSync.sync(
            droplets: droplets,
            accountKeys: [],
            localKeys: [homePiKey],
            in: context
        )
        XCTAssertEqual(syncResult, .init(upserted: 2, removed: 0))

        XCTAssertEqual(customizedIPHost.label, "My Custom API Label")
        XCTAssertEqual(customizedIPHost.username, "deploy")
        XCTAssertEqual(customizedIPHost.tags, ["prod", "backend", "do", "nyc3"])

        XCTAssertEqual(customizedDomainHost.hostname, "web.example.com")
        XCTAssertEqual(customizedDomainHost.tags, ["edge", "do", "sfo3"])
    }

    func testDigitalOceanPollingAndNoSSHKeysConfirmationHelpers() {
        let pendingDroplet = DODroplet(
            id: 10,
            name: "new-box",
            status: "new",
            memory: 1024,
            vcpus: 1,
            disk: 25,
            regionSlug: "nyc3",
            regionName: "NYC3",
            sizeSlug: "s-1vcpu-1gb",
            imageName: "Ubuntu",
            publicIPv4: nil
        )
        let readyDroplet = DODroplet(
            id: 10,
            name: "new-box",
            status: "active",
            memory: 1024,
            vcpus: 1,
            disk: 25,
            regionSlug: "nyc3",
            regionName: "NYC3",
            sizeSlug: "s-1vcpu-1gb",
            imageName: "Ubuntu",
            publicIPv4: "203.0.113.88"
        )

        XCTAssertTrue(DigitalOceanView.dropletsNeedIPv4Polling([pendingDroplet]))
        XCTAssertFalse(DigitalOceanView.dropletsNeedIPv4Polling([readyDroplet]))
        XCTAssertTrue(CreateDropletSheet.requiresNoSSHKeyConfirmation(selectedKeyIDs: []))
        XCTAssertFalse(CreateDropletSheet.requiresNoSSHKeyConfirmation(selectedKeyIDs: [42]))
        XCTAssertTrue(CreateDropletSheet.noSSHKeysWarningMessage.contains("DigitalOcean will email a root password"))
        XCTAssertTrue(CloudflareDNSFormatter.proxySSHWarningMessage.contains("Disable Cloudflare proxy (DNS-only)"))
    }

    func testCloudflareUpsertARecordUpdatesExistingSubdomainInsteadOfFailing() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockCloudflareURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = CloudflareClient(token: "cf_test_token_123", session: session)

        // Case 1: Existing `A` record for `dev.example.com` is updated via PATCH.
        MockCloudflareURLProtocol.handler = { request in
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            if method == "GET", path.hasSuffix("/zones/zone-1/dns_records") {
                let json = """
                {
                  "success": true,
                  "errors": [],
                  "result": [
                    {
                      "id": "rec-existing-1",
                      "zone_id": "zone-1",
                      "type": "A",
                      "name": "dev.example.com",
                      "content": "198.51.100.10",
                      "proxied": false,
                      "ttl": 1
                    }
                  ],
                  "result_info": { "page": 1, "total_pages": 1 }
                }
                """
                return (200, Data(json.utf8))
            }
            if method == "PATCH", path.hasSuffix("/zones/zone-1/dns_records/rec-existing-1") {
                let json = """
                {
                  "success": true,
                  "errors": [],
                  "result": {
                    "id": "rec-existing-1",
                    "zone_id": "zone-1",
                    "type": "A",
                    "name": "dev.example.com",
                    "content": "203.0.113.99",
                    "proxied": false,
                    "ttl": 1
                  }
                }
                """
                return (200, Data(json.utf8))
            }
            return (500, Data("{\"success\":false}".utf8))
        }

        let updated = try await CloudflareDNSFormatter.upsertARecord(
            client: client,
            zoneID: "zone-1",
            fqdn: "dev.example.com",
            ipv4: "203.0.113.99",
            proxied: false
        )
        XCTAssertTrue(updated.wasUpdated)
        XCTAssertEqual(updated.record.id, "rec-existing-1")
        XCTAssertEqual(updated.record.content, "203.0.113.99")

        // Case 2: Brand-new subdomain creates a new `A` record via POST.
        MockCloudflareURLProtocol.handler = { request in
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            if method == "GET", path.hasSuffix("/zones/zone-1/dns_records") {
                let json = """
                {
                  "success": true,
                  "errors": [],
                  "result": [],
                  "result_info": { "page": 1, "total_pages": 1 }
                }
                """
                return (200, Data(json.utf8))
            }
            if method == "POST", path.hasSuffix("/zones/zone-1/dns_records") {
                let json = """
                {
                  "success": true,
                  "errors": [],
                  "result": {
                    "id": "rec-created-2",
                    "zone_id": "zone-1",
                    "type": "A",
                    "name": "fresh.example.com",
                    "content": "203.0.113.100",
                    "proxied": false,
                    "ttl": 1
                  }
                }
                """
                return (200, Data(json.utf8))
            }
            return (500, Data("{\"success\":false}".utf8))
        }

        let created = try await CloudflareDNSFormatter.upsertARecord(
            client: client,
            zoneID: "zone-1",
            fqdn: "fresh.example.com",
            ipv4: "203.0.113.100",
            proxied: false
        )
        XCTAssertFalse(created.wasUpdated)
        XCTAssertEqual(created.record.id, "rec-created-2")
    }

    // MARK: - 6. P1-11: KeyMissingView Inline Recovery & KeyListView Named Host Delete Warning

    @MainActor
    func testKeyMissingInlineRecoveryAndKeyListNamedHostDeleteWarning() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Host.self, configurations: config)
        let context = container.mainContext

        let replacementKey = StoredKey(name: "Laptop Ed25519", type: .ed25519, publicKey: "ssh-ed25519 AAAA")
        let host = Host(
            label: "Staging Web",
            hostname: "10.0.5.5",
            username: "deploy",
            authMethod: "key",
            keyID: UUID()
        )
        context.insert(host)
        try context.save()

        try KeyMissingView.applyExistingKey(replacementKey, to: host, in: context)
        XCTAssertEqual(host.authMethod, "key")
        XCTAssertEqual(host.keyID, replacementKey.id)

        try KeyMissingView.applyPasswordFallback(to: host, in: context)
        XCTAssertEqual(host.authMethod, "password")
        XCTAssertNil(host.keyID)

        // Verify KeyListView delete warning lists up to 5 actual host names + "+N more" and flags ProxyJump bastions.
        let sharedKey = StoredKey(name: "Ops Key", type: .ed25519, publicKey: "ssh-ed25519 AAAA")
        let bastion = Host(label: "Corp Bastion", hostname: "bastion.example.com", authMethod: "key", keyID: sharedKey.id)
        let h1 = Host(label: "App 1", hostname: "10.0.0.1", authMethod: "key", keyID: sharedKey.id, proxyJumpHostID: bastion.id)
        let h2 = Host(label: "App 2", hostname: "10.0.0.2", authMethod: "key", keyID: sharedKey.id)
        let h3 = Host(label: "App 3", hostname: "10.0.0.3", authMethod: "key", keyID: sharedKey.id)
        let h4 = Host(label: "App 4", hostname: "10.0.0.4", authMethod: "key", keyID: sharedKey.id)
        let h5 = Host(label: "App 5", hostname: "10.0.0.5", authMethod: "key", keyID: sharedKey.id)
        let h6 = Host(label: "App 6", hostname: "10.0.0.6", authMethod: "key", keyID: sharedKey.id)

        // Put bastion last in input array to prove bastions are prioritized into the top-5 preview!
        let warning = KeyListView.deleteWarningMessage(
            for: sharedKey,
            hosts: [h1, h2, h3, h4, h5, h6, bastion]
        )
        XCTAssertTrue(warning.contains("Corp Bastion (ProxyJump bastion)"), "Unexpected warning: \(warning)")
        XCTAssertTrue(warning.contains("Used by 7 saved hosts:"), "Unexpected warning: \(warning)")
        XCTAssertTrue(warning.contains("+2 more"), "Unexpected warning: \(warning)")
    }

    // MARK: - 7. P1-14 & P2-6: Landscape Unpinning, Port Comma Formatting & Multi-Line Snippet Confirmation

    func testLandscapeDockUnpinningPortFormattingAndSnippetConfirmationDefaults() {
        // Port 2222 must never contain locale thousands separator comma `2,222`.
        let promptText = HostKeyPromptView.authenticityMessage(hostname: "server.example.com", port: 2222)
        XCTAssertTrue(promptText.contains("server.example.com:2222"))
        XCTAssertFalse(promptText.contains("2,222"))

        let mismatchText = HostKeyMismatchView.warningMessage(hostname: "server.example.com", port: 2222)
        XCTAssertTrue(mismatchText.contains("server.example.com:2222"))
        XCTAssertFalse(mismatchText.contains("2,222"))
        XCTAssertEqual(HostKeyMismatchView.hostDisplay(hostname: "server.example.com", port: 2222), "server.example.com:2222")

        // Landscape compact vertical size class unpins the bottom button dock.
        XCTAssertFalse(HostKeyPromptView.shouldPinBottomDock(verticalSizeClass: .compact))
        XCTAssertTrue(HostKeyPromptView.shouldPinBottomDock(verticalSizeClass: .regular))
        XCTAssertFalse(HostKeyMismatchView.shouldPinBottomDock(verticalSizeClass: .compact))
        XCTAssertTrue(HostKeyMismatchView.shouldPinBottomDock(verticalSizeClass: .regular))

        // ServerPulseSheet stacks Memory/Disk bottom stats vertically at large Dynamic Type.
        XCTAssertFalse(ServerPulseSheet.shouldStackCapacityStatsVertically(for: .large))
        XCTAssertTrue(ServerPulseSheet.shouldStackCapacityStatsVertically(for: .xLarge))
        XCTAssertTrue(ServerPulseSheet.shouldStackCapacityStatsVertically(for: .accessibility3))

        // SnippetConfirmationPreferences defaults multi-line snippets to `true` and single-line to `false`.
        let suiteName = "termapp.tests.snippetConfirm.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let singleLine = CommandSnippet(name: "Status", command: "git status")
        let multiLine = CommandSnippet(name: "Deploy", command: "git pull\nsystemctl restart app")

        XCTAssertFalse(SnippetConfirmationPreferences.shouldConfirm(for: singleLine, defaults: defaults))
        XCTAssertTrue(SnippetConfirmationPreferences.shouldConfirm(for: multiLine, defaults: defaults))

        // Explicit user overrides persist for both single-line and multi-line snippets.
        SnippetConfirmationPreferences.setConfirm(true, for: singleLine.id, defaults: defaults)
        SnippetConfirmationPreferences.setConfirm(false, for: multiLine.id, defaults: defaults)
        XCTAssertTrue(SnippetConfirmationPreferences.shouldConfirm(for: singleLine, defaults: defaults))
        XCTAssertFalse(SnippetConfirmationPreferences.shouldConfirm(for: multiLine, defaults: defaults))

        SnippetConfirmationPreferences.removeOverride(for: multiLine.id, defaults: defaults)
        XCTAssertTrue(SnippetConfirmationPreferences.shouldConfirm(for: multiLine, defaults: defaults))
    }
}

private final class MockCloudflareURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (status, data) = handler(request)
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
