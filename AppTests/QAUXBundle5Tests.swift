import CLibSSH2
import Foundation
import os
import SSHKit
import Store
import SwiftData
import SwiftUI
import TermUI
import UIKit
import XCTest
@testable import TermApp

@MainActor
final class QAUXBundle5Tests: XCTestCase {
    private func makeIsolatedDefaults(prefix: String) -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "com.peculiarengineer.termapp.tests.ux5.\(prefix).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    // MARK: - 1. SFTP Symlinked Directories & Human-Readable Status Mapping

    func testSymlinkedDirectoryResolvesIsDirectoryWhilePreservingSymlinkBadge() {
        let modified = Date(timeIntervalSince1970: 1_760_000_000)
        let rawSymlink = SFTPEntry(
            name: "sites-enabled",
            path: "/etc/nginx/sites-enabled",
            isDirectory: false,
            isSymlink: true,
            size: 24,
            permissions: 0o120777,
            modifiedAt: nil
        )

        let resolvedDir = rawSymlink.resolvingSymlinkTarget(
            isDirectory: true,
            size: 4096,
            permissions: 0o040755,
            modifiedAt: modified
        )
        XCTAssertTrue(resolvedDir.isDirectory)
        XCTAssertTrue(resolvedDir.isSymlink)
        XCTAssertEqual(resolvedDir.path, "/etc/nginx/sites-enabled")
        XCTAssertEqual(resolvedDir.permissions, 0o040755)
        XCTAssertEqual(resolvedDir.modifiedAt, modified)
        XCTAssertEqual(SFTPBrowserView.iconName(for: resolvedDir), "folder.fill")

        // Symlinked regular file keeps isDirectory == false, preserves isSymlink == true, and adopts target size.
        let rawFileLink = SFTPEntry(
            name: ".env",
            path: "/var/www/current/.env",
            isDirectory: false,
            isSymlink: true,
            size: 15,
            permissions: 0o120777
        )
        let resolvedFile = rawFileLink.resolvingSymlinkTarget(
            isDirectory: false,
            size: 2048,
            permissions: 0o100600,
            modifiedAt: modified
        )
        XCTAssertFalse(resolvedFile.isDirectory)
        XCTAssertTrue(resolvedFile.isSymlink)
        XCTAssertEqual(resolvedFile.size, 2048)
        XCTAssertTrue(SFTPBrowserView.canEditInline(entry: resolvedFile, isUTF8Text: true, loadedByteCount: 2048))

        // Symlinked directories sort alongside real directories ahead of files.
        let plainFile = SFTPEntry(name: "alpha.conf", path: "/etc/nginx/alpha.conf", isDirectory: false, size: 120)
        let sorted = SFTPPath.sortEntries([plainFile, resolvedDir, resolvedFile])
        XCTAssertEqual(sorted.map(\.name), ["sites-enabled", ".env", "alpha.conf"])
    }

    func testAllSFTPStatusCodesMapToHumanReadableDescriptions() {
        let codes: [(UInt, Bool, String)] = [
            (UInt(LIBSSH2_FX_EOF), false, "end of file"),
            (UInt(LIBSSH2_FX_NO_SUCH_FILE), false, "not found"),
            (UInt(LIBSSH2_FX_PERMISSION_DENIED), false, "Permission denied"),
            (UInt(LIBSSH2_FX_FAILURE), false, "failed"),
            (UInt(LIBSSH2_FX_FAILURE), true, "empty"),
            (UInt(LIBSSH2_FX_BAD_MESSAGE), false, "Malformed"),
            (UInt(LIBSSH2_FX_NO_CONNECTION), false, "connection"),
            (UInt(LIBSSH2_FX_CONNECTION_LOST), false, "lost"),
            (UInt(LIBSSH2_FX_OP_UNSUPPORTED), false, "not supported"),
            (UInt(LIBSSH2_FX_INVALID_HANDLE), false, "handle"),
            (UInt(LIBSSH2_FX_NO_SUCH_PATH), false, "not found"),
            (UInt(LIBSSH2_FX_FILE_ALREADY_EXISTS), false, "already exists"),
            (UInt(LIBSSH2_FX_WRITE_PROTECT), false, "write-protected"),
            (UInt(LIBSSH2_FX_NO_MEDIA), false, "media"),
            (UInt(LIBSSH2_FX_NO_SPACE_ON_FILESYSTEM), false, "No space left"),
            (UInt(LIBSSH2_FX_QUOTA_EXCEEDED), false, "quota"),
            (UInt(LIBSSH2_FX_UNKNOWN_PRINCIPAL), false, "principal"),
            (UInt(LIBSSH2_FX_LOCK_CONFLICT), false, "locked"),
            (UInt(LIBSSH2_FX_DIR_NOT_EMPTY), false, "not empty"),
            (UInt(LIBSSH2_FX_NOT_A_DIRECTORY), false, "not a directory"),
            (UInt(LIBSSH2_FX_INVALID_FILENAME), false, "Invalid remote filename"),
            (UInt(LIBSSH2_FX_LINK_LOOP), false, "symbolic links"),
        ]

        for (code, isRmdir, expectedSubstring) in codes {
            let err = SFTPError.fromStatus(code, context: "/srv/app", isDirectoryDelete: isRmdir)
            let desc = err.localizedDescription
            XCTAssertFalse(desc.contains("SFTP status"), "Raw status leaked for code \(code): \(desc)")
            XCTAssertTrue(
                desc.localizedCaseInsensitiveContains(expectedSubstring),
                "Expected '\(expectedSubstring)' in '\(desc)' for code \(code) (rmdir=\(isRmdir))"
            )
        }
    }

    func testSFTPReadFileTailThrowsNotConnectedBeforeConnect() async {
        let conn = SSHConnection(host: "127.0.0.1", username: "ops", auth: .password("secret"))
        do {
            _ = try await conn.sftpReadFileTail(remotePath: "/var/log/app.log")
            XCTFail("Expected SFTPError.notConnected")
        } catch let error as SFTPError {
            XCTAssertEqual(error, .notConnected)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await conn.close()
    }

    // MARK: - 2. SFTP Inline Editor, Log Tail Decoder, Sort/Dotfiles & Go-to-Folder

    func testSFTPInlineEditAndLogTailEligibilityAndUTF8TailDecoding() {
        let envEntry = SFTPEntry(name: ".env", path: "/srv/.env", isDirectory: false, size: 1024)
        XCTAssertTrue(SFTPBrowserView.canEditInline(entry: envEntry, isUTF8Text: true, loadedByteCount: 1024))
        XCTAssertFalse(SFTPBrowserView.canEditInline(entry: envEntry, isUTF8Text: true, isTailPreview: true))
        XCTAssertFalse(SFTPBrowserView.canEditInline(entry: envEntry, isUTF8Text: false))

        let maxEditable = SFTPEntry(
            name: "nginx.conf",
            path: "/etc/nginx/nginx.conf",
            isDirectory: false,
            size: SFTPBrowserView.inlineEditByteLimit
        )
        XCTAssertTrue(SFTPBrowserView.canEditInline(entry: maxEditable, isUTF8Text: true))

        let overEditLimit = SFTPEntry(
            name: "large.json",
            path: "/srv/large.json",
            isDirectory: false,
            size: SFTPBrowserView.inlineEditByteLimit + 1
        )
        XCTAssertFalse(SFTPBrowserView.canEditInline(entry: overEditLimit, isUTF8Text: true))
        XCTAssertFalse(SFTPBrowserView.canLoadLogTail(entry: overEditLimit))

        let hugeLog = SFTPEntry(
            name: "production.log",
            path: "/var/log/production.log",
            isDirectory: false,
            size: 12 * 1024 * 1024
        )
        XCTAssertTrue(SFTPBrowserView.canLoadLogTail(entry: hugeLog))

        let hugeImage = SFTPEntry(
            name: "banner.png",
            path: "/srv/banner.png",
            isDirectory: false,
            size: 15 * 1024 * 1024
        )
        XCTAssertFalse(SFTPBrowserView.canLoadLogTail(entry: hugeImage))

        // Mid-codepoint UTF-8 slice: drop first 2 bytes of a 4-byte emoji ("🚀") at startOffset > 0.
        let fullBytes = Array("🚀 [INFO] Server ready on :8080\n".utf8)
        let slicedMidEmoji = Data(fullBytes.dropFirst(2))
        XCTAssertEqual(
            SFTPBrowserView.decodeUTF8Tail(slicedMidEmoji, wasTruncatedFromStart: true),
            " [INFO] Server ready on :8080\n"
        )

        // Binary data with NUL byte returns nil.
        let binarySlice = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0A])
        XCTAssertNil(SFTPBrowserView.decodeUTF8Tail(binarySlice, wasTruncatedFromStart: true))
    }

    func testSFTPFilterAndSortEntriesAndGoToFolderResolution() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_500)
        let t3 = Date(timeIntervalSince1970: 1_700_000_900)

        let entries = [
            SFTPEntry(name: ".env", path: "/app/.env", isDirectory: false, size: 200, modifiedAt: t3),
            SFTPEntry(name: "README.md", path: "/app/README.md", isDirectory: false, size: 4_000, modifiedAt: t1),
            SFTPEntry(name: "bundle.js", path: "/app/bundle.js", isDirectory: false, size: 250_000, modifiedAt: t2),
            SFTPEntry(name: ".git", path: "/app/.git", isDirectory: true, modifiedAt: t1),
            SFTPEntry(name: "src", path: "/app/src", isDirectory: true, modifiedAt: t2),
        ]

        let hiddenOffByName = SFTPBrowserView.filterAndSortEntries(
            entries,
            showHiddenFiles: false,
            sortField: .name
        )
        XCTAssertEqual(hiddenOffByName.map(\.name), ["src", "bundle.js", "README.md"])

        let hiddenOnBySize = SFTPBrowserView.filterAndSortEntries(
            entries,
            showHiddenFiles: true,
            sortField: .size
        )
        XCTAssertEqual(hiddenOnBySize.map(\.name), [".git", "src", "bundle.js", "README.md", ".env"])

        let hiddenOnByDate = SFTPBrowserView.filterAndSortEntries(
            entries,
            showHiddenFiles: true,
            sortField: .modifiedDate
        )
        XCTAssertEqual(hiddenOnByDate.map(\.name), ["src", ".git", ".env", "bundle.js", "README.md"])

        XCTAssertEqual(
            SFTPBrowserView.resolveGoToFolderInput("  /etc/nginx  ", currentDirectory: "/home/ops"),
            "/etc/nginx"
        )
        XCTAssertEqual(
            SFTPBrowserView.resolveGoToFolderInput("~/logs", currentDirectory: "/etc"),
            "~/logs"
        )
        XCTAssertEqual(
            SFTPBrowserView.resolveGoToFolderInput("sites-enabled", currentDirectory: "/etc/nginx"),
            "/etc/nginx/sites-enabled"
        )
        XCTAssertNil(SFTPBrowserView.resolveGoToFolderInput("   ", currentDirectory: "/etc"))
    }

    // MARK: - 3. SSHKit Auth Passphrase Error Mapping & PAM Keyboard-Interactive Fallback

    func testPrivateKeyDecryptionFailuresMapToAuthenticationFailedInsteadOfProtocolError() {
        let errFile = SSHConnection.mapAuthenticationFailure(
            rc: Int(LIBSSH2_ERROR_FILE),
            isPrivateKeyAuth: true,
            opError: .protocolError(code: Int(LIBSSH2_ERROR_FILE), message: "Unable to initialize private key from memory")
        )
        XCTAssertEqual(errFile, .authenticationFailed("Incorrect key passphrase or unreadable private key"))

        let errNeg19 = SSHConnection.mapAuthenticationFailure(
            rc: -19,
            isPrivateKeyAuth: true,
            opError: .protocolError(code: -19, message: "Invalid key")
        )
        XCTAssertEqual(errNeg19, .authenticationFailed("Incorrect key passphrase or unreadable private key"))

        let errKeyfile = SSHConnection.mapAuthenticationFailure(
            rc: Int(LIBSSH2_ERROR_KEYFILE_AUTH_FAILED),
            isPrivateKeyAuth: true,
            opError: nil
        )
        XCTAssertEqual(errKeyfile, .authenticationFailed("Incorrect key passphrase or unreadable private key"))

        // Server rejection of a valid key (-18 without local decryption failure) still reports Authentication failed.
        let serverRejected = SSHConnection.mapAuthenticationFailure(
            rc: Int(LIBSSH2_ERROR_AUTHENTICATION_FAILED),
            isPrivateKeyAuth: true,
            opError: .protocolError(code: -18, message: "Username/PublicKey combination invalid")
        )
        XCTAssertEqual(serverRejected, .authenticationFailed("Authentication failed"))

        // Non-private-key transport error preserves opError.
        let transportErr = SSHConnection.mapAuthenticationFailure(
            rc: Int(LIBSSH2_ERROR_SOCKET_DISCONNECT),
            isPrivateKeyAuth: false,
            opError: .protocolError(code: Int(LIBSSH2_ERROR_SOCKET_DISCONNECT), message: "Socket disconnected")
        )
        XCTAssertEqual(transportErr, .protocolError(code: Int(LIBSSH2_ERROR_SOCKET_DISCONNECT), message: "Socket disconnected"))
    }

    func testSingleRoundPasswordKbdResponderFeedsPasswordOnceOnlyToSingleNonEchoPrompt() {
        let responder = SingleRoundPasswordKbdResponder(password: "hunter2!")

        // Echoed prompt (e.g. OTP / username) must never receive the password.
        let echoedPrompt = Prompt(name: "", instruction: "", items: [.init(text: "Verification code:", echo: true)])
        XCTAssertEqual(responder.respond(to: echoedPrompt), [])

        // Multi-item prompt must not blindly feed the single password.
        let multiPrompt = Prompt(
            name: "",
            instruction: "",
            items: [
                .init(text: "Password:", echo: false),
                .init(text: "OTP:", echo: false),
            ]
        )
        XCTAssertEqual(responder.respond(to: multiPrompt), [])

        // Standard PAM / macOS Remote Login single non-echo password prompt receives password once.
        let pamPrompt = Prompt(name: "PAM", instruction: "", items: [.init(text: "Password:", echo: false)])
        XCTAssertEqual(responder.respond(to: pamPrompt), ["hunter2!"])

        // Second round (wrong password retry) returns empty immediately to avoid lockouts.
        XCTAssertEqual(responder.respond(to: pamPrompt), [])
    }

    // MARK: - 4. 320pt Slide Over Terminal Dock Fit, 844x390 Landscape Search & Scene Deep Links

    func testCalmTerminalFloatingDockFitsWithin320ptSlideOverWithoutOverflow() {
        let stub = MockUX5Session()
        let live = LiveSession(
            hostID: UUID(),
            title: "Prod API",
            session: stub,
            bridge: SessionBridge(session: stub)
        )

        let dock = CalmTerminalFloatingDock(
            live: live,
            theme: .appleProDark,
            isKeyboardActive: false,
            onToggleKeyboard: {},
            onTriggerAI: {},
            onOpenSnippets: {},
            onRequestMultilinePaste: { _ in }
        )
        .frame(width: 320)

        let host = UIHostingController(rootView: dock)
        let measured = host.sizeThatFits(in: CGSize(width: 320, height: 780))
        XCTAssertLessThanOrEqual(measured.width, 320.5, "CalmTerminalFloatingDock overflowed 320pt Slide Over: \(measured.width)")
        XCTAssertLessThanOrEqual(measured.height, 80.0)

        XCTAssertFalse(TerminalPane.shouldExpandSearchContextByDefault(isCompactVerticalSize: true))
        XCTAssertTrue(TerminalPane.shouldExpandSearchContextByDefault(isCompactVerticalSize: false))
    }

    func testSessionSceneViewParsesBothTermAppAndAmberTTYExternalDeepLinks() throws {
        let hostID = UUID()
        let termURL = try XCTUnwrap(URL(string: "termapp://host/\(hostID.uuidString)"))
        let amberURL = try XCTUnwrap(URL(string: "ambertty://agent/\(hostID.uuidString)?agent=claude&session=dev-pane"))
        let webURL = try XCTUnwrap(URL(string: "https://example.com/host/\(hostID.uuidString)"))

        XCTAssertEqual(SessionSceneView.parseExternalDeepLink(termURL), .connectHost(hostID: hostID))
        XCTAssertEqual(
            SessionSceneView.parseExternalDeepLink(amberURL),
            .launchAgent(hostID: hostID, agentSlug: "claude", sessionName: "dev-pane")
        )
        XCTAssertNil(SessionSceneView.parseExternalDeepLink(webURL))
    }

    // MARK: - 5. Live Reconnect Tool Sheet Backward-Compat & Active Tunnel Restoration

    func testToolViewsMaintainBackwardCompatibleAndLiveSessionInitializers() async {
        let conn = SSHConnection(host: "127.0.0.1", username: "ops", auth: .password("pw"))
        let stub = MockUX5Session()
        let live = LiveSession(
            hostID: UUID(),
            title: "Bastion",
            session: stub,
            bridge: SessionBridge(session: stub)
        )
        let savedVNC = VNCSavedConnection(label: "Desktop", hostname: "10.0.0.5", port: 5900)

        _ = SFTPBrowserView(connection: conn, hostTitle: "Bastion")
        _ = SFTPBrowserView(connection: conn, hostTitle: "Bastion", liveSession: live)

        _ = PortForwardsView(connection: conn, hostID: live.hostID, hostTitle: "Bastion")
        _ = PortForwardsView(connection: conn, hostID: live.hostID, hostTitle: "Bastion", liveSession: live)

        _ = VNCViewerView(connection: conn, hostID: live.hostID, hostTitle: "Bastion")
        _ = VNCViewerView(connection: conn, hostID: live.hostID, hostTitle: "Bastion", liveSession: live)
        _ = VNCViewerView(savedConnection: savedVNC, tunnelSSHConnection: conn)
        _ = VNCViewerView(savedConnection: savedVNC, tunnelSSHConnection: conn, liveSession: live)

        await conn.close()
    }

    func testSessionManagerReplaceRestoresAutoStartAndActiveManualForwardsAfterClosingOldAndRecordsEADDRINUSE() async throws {
        let (defaults, cleanup) = makeIsolatedDefaults(prefix: "forwards")
        defer { cleanup() }

        let hostID = UUID()
        // Clean up any saved rules for this unique hostID on exit.
        defer {
            for rule in PortForwardStore.list(for: hostID) {
                PortForwardStore.delete(id: rule.id)
            }
        }

        let autoRule = SavedPortForward(
            hostID: hostID,
            name: "Grafana",
            localPort: 13_000,
            remoteHost: "127.0.0.1",
            remotePort: 3000,
            autoStart: true
        )
        let manualSavedRule = SavedPortForward(
            hostID: hostID,
            name: "Postgres",
            localPort: 15_432,
            remoteHost: "127.0.0.1",
            remotePort: 5432,
            autoStart: false
        )
        PortForwardStore.upsert(autoRule)
        PortForwardStore.upsert(manualSavedRule)

        let events = OrderRecorder()
        let firstConn = MockPortForwardSession(name: "conn1", recorder: events)
        let manager = SessionManager(cacheDefaults: defaults)
        let live = manager.open(
            hostID: hostID,
            title: "DB Host",
            session: firstConn,
            bridge: SessionBridge(session: firstConn)
        )

        let initialStarted = await waitUntil {
            await firstConn.activePortForwards().count == 1
        }
        XCTAssertTrue(initialStarted)

        // User starts manual saved rule + ad-hoc rule + an internal VNC ephemeral rule (which should NOT duplicate).
        _ = try await firstConn.startLocalForward(
            PortForwardRule(
                id: manualSavedRule.id,
                name: manualSavedRule.name,
                localPort: manualSavedRule.localPort,
                remoteHost: manualSavedRule.remoteHost,
                remotePort: manualSavedRule.remotePort
            )
        )
        let adHocRule = PortForwardRule(name: "Redis", localPort: 16_379, remoteHost: "127.0.0.1", remotePort: 6379)
        _ = try await firstConn.startLocalForward(adHocRule)
        let vncEphemeral = PortForwardRule(name: "VNC (DB Host)", localPort: 0, remoteHost: "127.0.0.1", remotePort: 5900)
        _ = try await firstConn.startLocalForward(vncEphemeral)

        // Simulate disconnect + replace where port 16379 hits EADDRINUSE on the new connection.
        let secondConn = MockPortForwardSession(
            name: "conn2",
            recorder: events,
            failingLocalPorts: [16_379: NSError(domain: NSPOSIXErrorDomain, code: Int(EADDRINUSE), userInfo: [NSLocalizedDescriptionKey: "Address already in use"])]
        )
        manager.replace(
            live.id,
            session: secondConn,
            bridge: SessionBridge(session: secondConn)
        )

        let restored = await waitUntil {
            let count = await secondConn.activePortForwards().count
            return count == 2 && live.portForwardRestoreError != nil
        }
        XCTAssertTrue(restored)

        // Old connection must close BEFORE new connection binds any restored local ports.
        let log = events.entries
        let closeIdx = try XCTUnwrap(log.firstIndex(of: "close:conn1"))
        let firstBindOnConn2 = try XCTUnwrap(log.firstIndex(where: { $0.hasPrefix("start:conn2:") }))
        XCTAssertLessThan(closeIdx, firstBindOnConn2)

        let activeOnSecond = await secondConn.activePortForwards()
        XCTAssertEqual(Set(activeOnSecond.map(\.rule.localPort)), Set([13_000, 15_432]))
        XCTAssertTrue(live.portForwardRestoreError?.contains("EADDRINUSE") == true)
        XCTAssertTrue(live.portForwardRestoreError?.contains("16379") == true)
    }

    // MARK: - 6. Ephemeral Host Save, Notifications, Deep Links, Review Guard, Reconnect & VNC

    func testSaveEphemeralHostInsertsIntoSwiftDataAndClearsLiveEphemeralReference() throws {
        let (defaults, cleanup) = makeIsolatedDefaults(prefix: "ephemeral")
        defer { cleanup() }

        let schema = Schema([Host.self])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])

        let ephemeral = Host(
            label: "203.0.113.42",
            hostname: "203.0.113.42",
            port: 22,
            username: "ubuntu",
            authMethod: "password"
        )
        let manager = SessionManager(cacheDefaults: defaults)
        let stub = MockUX5Session()
        let live = manager.open(
            hostID: ephemeral.id,
            title: ephemeral.label,
            session: stub,
            bridge: SessionBridge(session: stub),
            ephemeralHost: ephemeral
        )
        XCTAssertNotNil(live.ephemeralHost)

        let saved = manager.saveEphemeralHost(
            for: live.id,
            customLabel: "Staging Gateway",
            in: container.mainContext
        )
        XCTAssertTrue(saved)
        XCTAssertNil(live.ephemeralHost)
        XCTAssertEqual(live.title, "Staging Gateway")

        let fetched = try container.mainContext.fetch(FetchDescriptor<Host>())
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.id, ephemeral.id)
        XCTAssertEqual(fetched.first?.label, "Staging Gateway")
    }

    func testLiveSessionNotificationsIncludeHostIDAndSessionName() async throws {
        let (defaults, cleanup) = makeIsolatedDefaults(prefix: "notify")
        defer { cleanup() }
        defaults.set(true, forKey: AgentNotificationManager.notificationsEnabledKey)

        var captured: [AgentNotificationManager.DispatchedNotification] = []
        let notificationManager = AgentNotificationManager(
            defaults: defaults,
            deliveryHandler: { note in
                captured.append(note)
            }
        )

        let hostID = UUID()
        let claude = AIAgentDescriptor(builtIn: .claude)
        let context = AIAgentLaunchContext(
            agent: claude,
            sessionName: "termapp-ai-claude-webapp",
            workingDirectory: "~/webapp",
            hostID: hostID
        )
        let stub = MockUX5Session()
        let bridge = SessionBridge(session: stub)
        let live = LiveSession(
            hostID: hostID,
            title: "Claude Code · Staging",
            session: stub,
            bridge: bridge,
            aiAgentContext: context,
            completionDebounceDuration: .milliseconds(60),
            outputCoalesceInterval: .milliseconds(15),
            notificationManager: notificationManager
        )
        _ = live

        // 1. Approval prompt carries hostID + sessionName.
        stub.emitOutput("Allow command execution? [y/N]")
        let sawApproval = await waitUntil { captured.count == 1 }
        XCTAssertTrue(sawApproval)
        XCTAssertEqual(captured.first?.hostID, hostID)
        XCTAssertEqual(captured.first?.sessionName, "termapp-ai-claude-webapp")

        // 2. Completed turn also carries hostID + sessionName.
        bridge.send(Array("run test suite\r".utf8))
        try await Task.sleep(for: .milliseconds(25))
        stub.emitOutput("Executed 28 unit tests across all modules with 0 failures.")
        let sawCompleted = await waitUntil { captured.count == 2 }
        XCTAssertTrue(sawCompleted)
        XCTAssertEqual(captured.last?.state, .completed)
        XCTAssertEqual(captured.last?.hostID, hostID)
        XCTAssertEqual(captured.last?.sessionName, "termapp-ai-claude-webapp")
    }

    func testAgentDeepLinkRoutesToAgentRemoteControlWhenNoLiveSessionExists() {
        let (defaults, cleanup) = makeIsolatedDefaults(prefix: "deeplink")
        defer { cleanup() }

        let hostID = UUID()
        let claude = AIAgentDescriptor(builtIn: .claude)

        // No live session -> routes to .openAgentRemoteControl instead of opening a raw PTY tab.
        let nonLiveRoute = SessionTabsPolicy.resolveLaunchAgentDeepLink(
            hostID: hostID,
            hostExists: true,
            isProUnlocked: true,
            agentSlug: "claude",
            sessionName: "termapp-ai-claude-api",
            liveSessions: [],
            cacheDefaults: defaults
        )
        XCTAssertEqual(
            nonLiveRoute,
            .openAgentRemoteControl(
                hostID: hostID,
                sessionName: "termapp-ai-claude-api",
                agentSlug: "claude"
            )
        )

        // Verify exact notification payload posted for AgentsDashboardView.
        let center = NotificationCenter()
        var receivedUserInfo: [AnyHashable: Any]?
        let token = center.addObserver(forName: .termOpenAgentControl, object: nil, queue: nil) { note in
            receivedUserInfo = note.userInfo
        }
        defer { center.removeObserver(token) }

        SessionTabsPolicy.postOpenAgentControl(
            hostID: hostID,
            sessionName: "termapp-ai-claude-api",
            agentSlug: "claude",
            center: center
        )
        XCTAssertEqual(receivedUserInfo?["hostID"] as? UUID, hostID)
        XCTAssertEqual(receivedUserInfo?["sessionName"] as? String, "termapp-ai-claude-api")
        XCTAssertEqual(receivedUserInfo?["agentSlug"] as? String, "claude")

        // Existing live session -> focuses existing live session tab directly.
        let stub = MockUX5Session()
        let live = LiveSession(
            hostID: hostID,
            title: "Claude Code · API",
            session: stub,
            bridge: SessionBridge(session: stub),
            aiAgentContext: AIAgentLaunchContext(
                agent: claude,
                sessionName: "termapp-ai-claude-api",
                workingDirectory: "~/api",
                hostID: hostID
            )
        )
        let liveRoute = SessionTabsPolicy.resolveLaunchAgentDeepLink(
            hostID: hostID,
            hostExists: true,
            isProUnlocked: true,
            agentSlug: "claude",
            sessionName: "termapp-ai-claude-api",
            liveSessions: [live],
            cacheDefaults: defaults
        )
        XCTAssertEqual(liveRoute, .focusExistingLiveSession(live.id))
    }

    func testAppReviewPrompterSessionCloseGuard() {
        // Never when other live tabs or pending connections are open.
        XCTAssertFalse(
            SessionTabsPolicy.shouldRecordSuccessfulSessionOnClose(
                connectionStatusAtClose: .connected,
                wasEverConnected: true,
                lastDisconnectWasError: false,
                remainingLiveSessionCount: 1,
                remainingPendingConnectionCount: 0
            )
        )
        XCTAssertFalse(
            SessionTabsPolicy.shouldRecordSuccessfulSessionOnClose(
                connectionStatusAtClose: .connected,
                wasEverConnected: true,
                lastDisconnectWasError: false,
                remainingLiveSessionCount: 0,
                remainingPendingConnectionCount: 1
            )
        )
        // Never when session never connected or right after a failed connection/reconnect error.
        XCTAssertFalse(
            SessionTabsPolicy.shouldRecordSuccessfulSessionOnClose(
                connectionStatusAtClose: .disconnected,
                wasEverConnected: false,
                lastDisconnectWasError: false,
                remainingLiveSessionCount: 0,
                remainingPendingConnectionCount: 0
            )
        )
        XCTAssertFalse(
            SessionTabsPolicy.shouldRecordSuccessfulSessionOnClose(
                connectionStatusAtClose: .disconnected,
                wasEverConnected: true,
                lastDisconnectWasError: true,
                remainingLiveSessionCount: 0,
                remainingPendingConnectionCount: 0
            )
        )
        // Allowed when last session had connected and closed cleanly (either while connected or after clean `exit`).
        XCTAssertTrue(
            SessionTabsPolicy.shouldRecordSuccessfulSessionOnClose(
                connectionStatusAtClose: .connected,
                wasEverConnected: true,
                lastDisconnectWasError: false,
                remainingLiveSessionCount: 0,
                remainingPendingConnectionCount: 0
            )
        )
        XCTAssertTrue(
            SessionTabsPolicy.shouldRecordSuccessfulSessionOnClose(
                connectionStatusAtClose: .disconnected,
                wasEverConnected: true,
                lastDisconnectWasError: false,
                remainingLiveSessionCount: 0,
                remainingPendingConnectionCount: 0
            )
        )
    }

    func testReconnectCoordinatorBackgroundGraceAppLockDeferralAndOtherTmuxRetention() async throws {
        let (defaults, cleanup) = makeIsolatedDefaults(prefix: "reconnect")
        defer { cleanup() }

        let schema = Schema([Host.self])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])

        var beganTaskIDs: [UIBackgroundTaskIdentifier] = []
        var endedTaskIDs: [UIBackgroundTaskIdentifier] = []
        var capturedExpireHandler: (@Sendable () -> Void)?
        var nextRawID = 700
        var locked = false

        let hooks = ReconnectCoordinator.BackgroundTaskHooks(
            begin: { _, onExpire in
                nextRawID += 1
                let id = UIBackgroundTaskIdentifier(rawValue: nextRawID)
                beganTaskIDs.append(id)
                capturedExpireHandler = onExpire
                return id
            },
            end: { id in
                endedTaskIDs.append(id)
            }
        )

        let manager = SessionManager(cacheDefaults: defaults)
        let monitor = AppPhaseMonitor()
        let coordinator = ReconnectCoordinator(
            manager: manager,
            monitor: monitor,
            container: container,
            backgroundTaskHooks: hooks,
            graceDuration: .seconds(25),
            isAppLockedOverride: { locked }
        )
        coordinator.start()

        // No sessions or pending connections -> no background task acquired.
        coordinator.appBecameBackground()
        XCTAssertTrue(beganTaskIDs.isEmpty)

        // Open a general non-AI "OTHER TMUX SESSIONS" tab.
        let attachCmd = TMuxSessionHelper.attachCommand(sessionName: "ops-logs")
        let probeSession = MockUX5Session()
        let live = manager.open(
            hostID: UUID(),
            title: "Ops Box",
            session: probeSession,
            bridge: SessionBridge(session: probeSession),
            pendingLaunchCommand: attachCmd
        )
        XCTAssertEqual(live.attachedTmuxCommand, attachCmd)

        // Package install one-shot command must NOT be remembered as a tmux reattach command.
        XCTAssertNil(
            LiveSession.reattachableTmuxCommand(
                from: "sudo apt-get update && sudo apt-get install -y tmux",
                aiAgentContext: nil
            )
        )

        // Entering background with active session acquires ~28s background grace assertion.
        coordinator.appBecameBackground()
        XCTAssertEqual(beganTaskIDs.count, 1)
        XCTAssertEqual(coordinator.activeBackgroundTaskID, beganTaskIDs[0])

        // Expiration handler ends the background task synchronously.
        capturedExpireHandler?()
        XCTAssertEqual(endedTaskIDs, [beganTaskIDs[0]])
        XCTAssertEqual(coordinator.activeBackgroundTaskID, .invalid)

        // Re-enter background, then become active WHILE AppLock is locked -> ends grace task, defers probe!
        locked = true
        coordinator.appBecameBackground()
        XCTAssertEqual(beganTaskIDs.count, 2)
        coordinator.appBecameActive()
        XCTAssertEqual(endedTaskIDs.count, 2)
        XCTAssertTrue(coordinator.hasDeferredActivePassWhileLocked)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(probeSession.probeCallCount, 0)

        // Unlocking runs the deferred probe pass immediately!
        locked = false
        coordinator.handleAppLockStateChanged(isLocked: false)
        XCTAssertFalse(coordinator.hasDeferredActivePassWhileLocked)
        let probed = await waitUntil { probeSession.probeCallCount == 1 }
        XCTAssertTrue(probed)
    }

    func testVNCTopBarResolutionCompactionAndBottomToolbarTrailingFade() {
        // 320pt Slide Over hides resolution pill so hostTitle is never crushed; >= 375pt shows it.
        XCTAssertFalse(VNCViewerView.shouldShowTopBarResolutionPill(containerWidth: 320, resolutionText: "1920×1080"))
        XCTAssertFalse(VNCViewerView.shouldShowTopBarResolutionPill(containerWidth: 360, resolutionText: "1920×1080"))
        XCTAssertTrue(VNCViewerView.shouldShowTopBarResolutionPill(containerWidth: 390, resolutionText: "1920×1080"))
        XCTAssertFalse(VNCViewerView.shouldShowTopBarResolutionPill(containerWidth: 430, resolutionText: nil))

        // Bottom toolbar shows trailing edge fade when scrollable and not yet scrolled to the end.
        XCTAssertTrue(
            VNCViewerView.shouldShowBottomToolbarTrailingFade(
                contentWidth: 410,
                viewportWidth: 300,
                contentOffsetX: 0
            )
        )
        XCTAssertFalse(
            VNCViewerView.shouldShowBottomToolbarTrailingFade(
                contentWidth: 410,
                viewportWidth: 300,
                contentOffsetX: 108
            )
        )
        XCTAssertFalse(
            VNCViewerView.shouldShowBottomToolbarTrailingFade(
                contentWidth: 280,
                viewportWidth: 390,
                contentOffsetX: 0
            )
        )
    }

    // MARK: - Helpers

    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @escaping @MainActor () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }
}

// MARK: - Test Doubles

private final class OrderRecorder: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [String]())

    func record(_ entry: String) {
        storage.withLock { $0.append(entry) }
    }

    var entries: [String] {
        storage.withLock { $0 }
    }
}

private final class MockUX5Session: Session, Sendable {
    let output: AsyncStream<Data>
    let state: AsyncStream<SessionState>
    private let outputCont: AsyncStream<Data>.Continuation
    private let stateCont: AsyncStream<SessionState>.Continuation
    private let probeCounter = OSAllocatedUnfairLock(initialState: 0)

    var probeCallCount: Int {
        probeCounter.withLock { $0 }
    }

    init() {
        (output, outputCont) = AsyncStream.makeStream(of: Data.self)
        (state, stateCont) = AsyncStream.makeStream(of: SessionState.self)
        stateCont.yield(.connected)
    }

    func emitOutput(_ text: String) {
        outputCont.yield(Data(text.utf8))
    }

    func connect(verifyHostKey _: @Sendable (HostKey) async -> HostKeyDecision) async throws {}
    func write(_: Data) async throws {}
    func resize(cols _: Int, rows _: Int) async throws {}

    func probe(timeout _: Duration) async -> Bool {
        probeCounter.withLock { $0 += 1 }
        return true
    }

    func close() async {
        outputCont.finish()
        stateCont.finish()
    }
}

private actor MockPortForwardSession: PortForwardCapableSession {
    nonisolated let output: AsyncStream<Data>
    nonisolated let state: AsyncStream<SessionState>
    private let outputCont: AsyncStream<Data>.Continuation
    private let stateCont: AsyncStream<SessionState>.Continuation

    private let name: String
    private let recorder: OrderRecorder
    private let failingLocalPorts: [UInt16: NSError]
    private var active: [UUID: ActivePortForward] = [:]
    private var snapshottedBeforeClose: [PortForwardRule] = []

    init(
        name: String,
        recorder: OrderRecorder,
        failingLocalPorts: [UInt16: NSError] = [:]
    ) {
        self.name = name
        self.recorder = recorder
        self.failingLocalPorts = failingLocalPorts
        (output, outputCont) = AsyncStream.makeStream(of: Data.self)
        (state, stateCont) = AsyncStream.makeStream(of: SessionState.self)
        stateCont.yield(.connected)
    }

    func connect(verifyHostKey _: @Sendable (HostKey) async -> HostKeyDecision) async throws {}
    func write(_: Data) async throws {}
    func resize(cols _: Int, rows _: Int) async throws {}
    func probe(timeout _: Duration) async -> Bool { true }

    func startLocalForward(_ rule: PortForwardRule) async throws -> ActivePortForward {
        recorder.record("start:\(name):\(rule.localPort)")
        if let err = failingLocalPorts[rule.localPort] {
            throw err
        }
        let boundPort = rule.localPort == 0 ? 55_000 : rule.localPort
        let started = ActivePortForward(rule: rule, boundLocalPort: boundPort)
        active[rule.id] = started
        return started
    }

    func stopLocalForward(id: UUID) async {
        active.removeValue(forKey: id)
    }

    func activePortForwards() async -> [ActivePortForward] {
        Array(active.values)
    }

    func activeOrSnapshottedPortForwardRules() async -> [PortForwardRule] {
        if !active.isEmpty {
            return active.values.map(\.rule)
        }
        return snapshottedBeforeClose
    }

    func close() async {
        if !active.isEmpty {
            snapshottedBeforeClose = active.values.map(\.rule)
            active.removeAll()
        }
        recorder.record("close:\(name)")
        outputCont.finish()
        stateCont.finish()
    }
}
