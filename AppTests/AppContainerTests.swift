import Foundation
import Store
import SwiftData
import XCTest
@testable import TermApp

final class AppContainerTests: XCTestCase {
    private enum SampleCloudKitError: Error {
        case unavailable
    }

    private enum SampleLocalStoreError: Error {
        case corrupted
    }

    private final class PartiallyFailingFileManager: FileManager {
        let failingPath: String

        init(failingPath: String) {
            self.failingPath = failingPath
        }

        override func removeItem(at URL: URL) throws {
            if URL.path == failingPath {
                throw CocoaError(.fileWriteNoPermission)
            }
            try super.removeItem(at: URL)
        }
    }

    private func makeIsolatedDefaults(prefix: String) throws -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "com.peculiarengineer.termapp.tests.\(prefix).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    private func resetSyncEnabledAtLaunchIfNeeded() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-reset")
        defer { cleanup() }
        _ = AppContainer.make(defaults: defaults, localContainer: makeInMemoryLocalContainer)
    }

    private func makeInMemoryLocalContainer(_ schema: Schema) throws -> ModelContainer {
        try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
    }

    func testMakeFallsBackToLocalWhenCloudKitThrowsObjCException() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-objc")
        defer {
            cleanup()
            try? resetSyncEnabledAtLaunchIfNeeded()
        }

        defaults.set(true, forKey: "sync.enabled")
        defaults.set(true, forKey: SyncCoordinator.resaveKey)

        var localCalled = false
        let container = AppContainer.make(
            defaults: defaults,
            syncedContainer: { _ in
                NSException(
                    name: .internalInconsistencyException,
                    reason: "Application is missing entitlement iCloud.com.peculiarengineer.termapp",
                    userInfo: nil
                ).raise()
                return try self.makeInMemoryLocalContainer(Schema([Host.self]))
            },
            localContainer: { schema in
                localCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            }
        )

        XCTAssertTrue(localCalled)
        XCTAssertFalse(AppContainer.syncEnabledAtLaunch)
        XCTAssertFalse(defaults.bool(forKey: "sync.enabled"))
        XCTAssertFalse(defaults.bool(forKey: SyncCoordinator.resaveKey))
        XCTAssertNotNil(defaults.object(forKey: SyncCoordinator.disabledAtKey) as? Date)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Host>()).count, 0)
    }

    func testMakeFallsBackToLocalWhenCloudKitThrowsSwiftError() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-swift")
        defer {
            cleanup()
            try? resetSyncEnabledAtLaunchIfNeeded()
        }

        defaults.set(true, forKey: "sync.enabled")
        defaults.set(true, forKey: SyncCoordinator.resaveKey)

        var localCalled = false
        let container = AppContainer.make(
            defaults: defaults,
            syncedContainer: { _ in
                throw SampleCloudKitError.unavailable
            },
            localContainer: { schema in
                localCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            }
        )

        XCTAssertTrue(localCalled)
        XCTAssertFalse(AppContainer.syncEnabledAtLaunch)
        XCTAssertFalse(defaults.bool(forKey: "sync.enabled"))
        XCTAssertFalse(defaults.bool(forKey: SyncCoordinator.resaveKey))
        XCTAssertNotNil(defaults.object(forKey: SyncCoordinator.disabledAtKey) as? Date)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Host>()).count, 0)
    }

    func testMakeSkipsCloudKitWhenSyncDisabled() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-disabled")
        defer {
            cleanup()
            try? resetSyncEnabledAtLaunchIfNeeded()
        }

        defaults.set(false, forKey: "sync.enabled")

        var syncedCalled = false
        var localCalled = false
        let container = AppContainer.make(
            defaults: defaults,
            syncedContainer: { schema in
                syncedCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            },
            localContainer: { schema in
                localCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            }
        )

        XCTAssertFalse(syncedCalled)
        XCTAssertTrue(localCalled)
        XCTAssertFalse(AppContainer.syncEnabledAtLaunch)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Host>()).count, 0)
    }

    @MainActor
    func testWidgetSyncAgentsToleratesDuplicateStoredSnapshots() throws {
        let (cacheDefaults, cleanupCache) = try makeIsolatedDefaults(prefix: "widget-dup-cache")
        let (widgetDefaults, cleanupWidget) = try makeIsolatedDefaults(prefix: "widget-dup-store")
        defer {
            cleanupCache()
            cleanupWidget()
        }

        let hostID = UUID()
        let duplicateA = WidgetAgentSnapshot(
            hostID: hostID,
            hostLabel: "Box",
            sessionName: "termapp-ai-claude-app",
            agentSlug: "claude",
            agentName: "Claude Code",
            projectSlug: "app",
            status: .idle
        )
        let duplicateB = WidgetAgentSnapshot(
            hostID: hostID,
            hostLabel: "Box",
            sessionName: "termapp-ai-claude-app",
            agentSlug: "claude",
            agentName: "Claude Code",
            projectSlug: "app",
            status: .running
        )
        WidgetSnapshotStore.saveAgents([duplicateA, duplicateB], defaults: widgetDefaults)

        WidgetSyncCoordinator.syncAgents(
            liveSessions: [],
            cacheDefaults: cacheDefaults,
            widgetDefaults: widgetDefaults,
            reloadTimelines: false
        )

        let stored = WidgetSnapshotStore.loadAgents(defaults: widgetDefaults)
        XCTAssertTrue(stored.isEmpty)
    }

    func testMakeResetsStoreAndRetriesWhenFirstLocalContainerFails() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-local-retry")
        defer {
            cleanup()
            try? resetSyncEnabledAtLaunchIfNeeded()
        }

        defaults.set(false, forKey: "sync.enabled")

        var localAttempts = 0
        var resetCount = 0
        var inMemoryCalled = false

        let container = AppContainer.make(
            defaults: defaults,
            localContainer: { schema in
                localAttempts += 1
                if localAttempts == 1 {
                    throw SampleLocalStoreError.corrupted
                }
                return try self.makeInMemoryLocalContainer(schema)
            },
            resetStore: {
                XCTAssertEqual(localAttempts, 1)
                resetCount += 1
            },
            inMemoryContainer: { schema in
                inMemoryCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            }
        )

        XCTAssertEqual(localAttempts, 2)
        XCTAssertEqual(resetCount, 1)
        XCTAssertFalse(inMemoryCalled)
        XCTAssertFalse(AppContainer.syncEnabledAtLaunch)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Host>()).count, 0)
    }

    func testMakeResetsStoreAndRetriesWhenFirstLocalContainerThrowsObjCException() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-local-objc")
        defer {
            cleanup()
            try? resetSyncEnabledAtLaunchIfNeeded()
        }

        defaults.set(false, forKey: "sync.enabled")

        var localAttempts = 0
        var resetCount = 0
        var inMemoryCalled = false

        let container = AppContainer.make(
            defaults: defaults,
            localContainer: { schema in
                localAttempts += 1
                if localAttempts == 1 {
                    NSException(
                        name: .internalInconsistencyException,
                        reason: "Simulated CoreData/SQLite Obj-C exception",
                        userInfo: nil
                    ).raise()
                }
                return try self.makeInMemoryLocalContainer(schema)
            },
            resetStore: {
                XCTAssertEqual(localAttempts, 1)
                resetCount += 1
            },
            inMemoryContainer: { schema in
                inMemoryCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            }
        )

        XCTAssertEqual(localAttempts, 2)
        XCTAssertEqual(resetCount, 1)
        XCTAssertFalse(inMemoryCalled)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Host>()).count, 0)
    }

    func testMakeFallsBackToInMemoryContainerWhenLocalContainerFailsAfterReset() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-local-inmemory")
        defer {
            cleanup()
            try? resetSyncEnabledAtLaunchIfNeeded()
        }

        defaults.set(false, forKey: "sync.enabled")

        var localAttempts = 0
        var resetCount = 0
        var inMemoryAttempts = 0

        let container = AppContainer.make(
            defaults: defaults,
            localContainer: { _ in
                localAttempts += 1
                throw SampleLocalStoreError.corrupted
            },
            resetStore: {
                resetCount += 1
            },
            inMemoryContainer: { schema in
                inMemoryAttempts += 1
                return try self.makeInMemoryLocalContainer(schema)
            }
        )

        XCTAssertEqual(localAttempts, 2)
        XCTAssertEqual(resetCount, 1)
        XCTAssertEqual(inMemoryAttempts, 1)
        XCTAssertFalse(AppContainer.syncEnabledAtLaunch)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Host>()).count, 0)
    }

    func testMakeRecoversFromCorruptSQLiteStoreOnDisk() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-corrupt-sqlite")
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("appcontainer-sqlite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            cleanup()
            try? resetSyncEnabledAtLaunchIfNeeded()
        }

        let storeURL = tempDir.appendingPathComponent("default.store")
        let walURL = URL(fileURLWithPath: storeURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: storeURL.path + "-shm")
        try Data("corrupt-sqlite-header".utf8).write(to: storeURL)
        try Data("corrupt-wal".utf8).write(to: walURL)
        try Data("corrupt-shm".utf8).write(to: shmURL)

        defaults.set(false, forKey: "sync.enabled")

        var localAttempts = 0
        var inMemoryCalled = false
        let container = AppContainer.make(
            defaults: defaults,
            localContainer: { schema in
                localAttempts += 1
                let config = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
                return try ModelContainer(for: schema, configurations: [config])
            },
            resetStore: {
                AppContainer.removeStoreFiles(at: storeURL)
            },
            inMemoryContainer: { schema in
                inMemoryCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            }
        )

        XCTAssertEqual(localAttempts, 2)
        XCTAssertFalse(inMemoryCalled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeURL.path))
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Host>()).count, 0)
    }

    func testRemoveStoreFilesRemovesStoreAndSidecarsInTempDirectory() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("appcontainer-remove-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURL = tempDir.appendingPathComponent("default.store")
        let walURL = URL(fileURLWithPath: storeURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: storeURL.path + "-shm")
        let unrelatedURL = tempDir.appendingPathComponent("keep.txt")

        try Data("store".utf8).write(to: storeURL)
        try Data("wal".utf8).write(to: walURL)
        try Data("shm".utf8).write(to: shmURL)
        try Data("keep".utf8).write(to: unrelatedURL)

        AppContainer.removeStoreFiles(at: storeURL)

        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: walURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shmURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedURL.path))
    }

    func testRemoveStoreFilesSucceedsWhenSidecarsOrFilesAreAbsent() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("appcontainer-remove-absent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURL = tempDir.appendingPathComponent("default.store")
        try Data("store-only".utf8).write(to: storeURL)

        AppContainer.removeStoreFiles(at: storeURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path))

        // Repeating when all files are already absent must also complete cleanly.
        AppContainer.removeStoreFiles(at: storeURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path))
    }

    func testRemoveStoreFilesLogsAndContinuesOnRemovalError() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("appcontainer-remove-error-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURL = tempDir.appendingPathComponent("default.store")
        let walURL = URL(fileURLWithPath: storeURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: storeURL.path + "-shm")
        try Data("store".utf8).write(to: storeURL)
        try Data("wal".utf8).write(to: walURL)
        try Data("shm".utf8).write(to: shmURL)

        let failingFM = PartiallyFailingFileManager(failingPath: storeURL.path)
        AppContainer.removeStoreFiles(at: storeURL, fileManager: failingFM)

        XCTAssertTrue(FileManager.default.fileExists(atPath: storeURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: walURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shmURL.path))
    }

    // MARK: - CloudKit Entitlements Parser, Preflight & Crash-Loop Circuit Breaker

    func testHasCloudKitEntitlementsValidStrippedAndWrongContainer() {
        let validPlist: [String: Any] = [
            "application-identifier": "TEAMID1234.com.peculiarengineer.termapp",
            "com.apple.developer.team-identifier": "TEAMID1234",
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-identifiers": [AppContainer.cloudKitContainerID],
            "com.apple.security.application-groups": ["group.com.peculiarengineer.termapp"],
            "keychain-access-groups": ["TEAMID1234.com.peculiarengineer.termapp"],
        ]
        XCTAssertTrue(
            AppContainer.hasCloudKitEntitlements(
                inEntitlementsPlist: validPlist,
                containerID: AppContainer.cloudKitContainerID
            )
        )

        // Case-insensitive "cloudkit" service value is accepted.
        let lowercaseServicePlist: [String: Any] = [
            "com.apple.developer.icloud-services": ["CloudDocuments", "cloudkit"],
            "com.apple.developer.icloud-container-identifiers": [AppContainer.cloudKitContainerID],
        ]
        XCTAssertTrue(
            AppContainer.hasCloudKitEntitlements(
                inEntitlementsPlist: lowercaseServicePlist,
                containerID: AppContainer.cloudKitContainerID
            )
        )

        // Stripped bare plist (e.g. Free Personal Apple ID signing without CloudKit capability).
        let strippedPlist: [String: Any] = [
            "application-identifier": "PERSONAL12.com.peculiarengineer.termapp",
            "com.apple.developer.team-identifier": "PERSONAL12",
            "get-task-allow": true,
        ]
        XCTAssertFalse(
            AppContainer.hasCloudKitEntitlements(
                inEntitlementsPlist: strippedPlist,
                containerID: AppContainer.cloudKitContainerID
            )
        )

        // Wrong CloudKit container ID.
        let wrongContainerPlist: [String: Any] = [
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.example.wrongcontainer"],
        ]
        XCTAssertFalse(
            AppContainer.hasCloudKitEntitlements(
                inEntitlementsPlist: wrongContainerPlist,
                containerID: AppContainer.cloudKitContainerID
            )
        )

        // Container ID present, but CloudKit service missing from icloud-services.
        let missingServicePlist: [String: Any] = [
            "com.apple.developer.icloud-services": ["CloudDocuments"],
            "com.apple.developer.icloud-container-identifiers": [AppContainer.cloudKitContainerID],
        ]
        XCTAssertFalse(
            AppContainer.hasCloudKitEntitlements(
                inEntitlementsPlist: missingServicePlist,
                containerID: AppContainer.cloudKitContainerID
            )
        )
    }

    func testParseEmbeddedEntitlementsFromSuperBlobThinMachOAndUniversalFatBinary() throws {
        let validPlist: [String: Any] = [
            "application-identifier": "TEAMID1234.com.peculiarengineer.termapp",
            "com.apple.developer.team-identifier": "TEAMID1234",
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-identifiers": [AppContainer.cloudKitContainerID],
        ]
        let strippedPlist: [String: Any] = [
            "application-identifier": "PERSONAL12.com.peculiarengineer.termapp",
            "com.apple.developer.team-identifier": "PERSONAL12",
        ]
        let wrongContainerPlist: [String: Any] = [
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.example.other"],
        ]

        // 1. Standalone 0xFADE0CC0 SuperBlob + 0xFADE7171 XML entitlements blob extraction.
        let validSuperBlob = try makeSyntheticSuperBlob(entitlements: validPlist)
        let parsedFromSuperBlob = try XCTUnwrap(
            AppContainer.parseEmbeddedEntitlements(fromExecutableData: validSuperBlob)
        )
        XCTAssertTrue(
            AppContainer.hasCloudKitEntitlements(
                inEntitlementsPlist: parsedFromSuperBlob,
                containerID: AppContainer.cloudKitContainerID
            )
        )

        // 2. Thin 64-bit Mach-O with LC_CODE_SIGNATURE (valid, stripped, wrong container, and unsigned).
        let validMachO = try makeSyntheticMachO64(entitlements: validPlist)
        let parsedValidMachO = try XCTUnwrap(
            AppContainer.parseEmbeddedEntitlements(fromExecutableData: validMachO)
        )
        XCTAssertTrue(
            AppContainer.hasCloudKitEntitlements(
                inEntitlementsPlist: parsedValidMachO,
                containerID: AppContainer.cloudKitContainerID
            )
        )
        XCTAssertTrue(
            AppContainer.evaluateExecutableCloudKitEntitlement(
                executableData: validMachO,
                containerID: AppContainer.cloudKitContainerID,
                isSimulator: false
            )
        )

        let strippedMachO = try makeSyntheticMachO64(entitlements: strippedPlist)
        let parsedStrippedMachO = try XCTUnwrap(
            AppContainer.parseEmbeddedEntitlements(fromExecutableData: strippedMachO)
        )
        XCTAssertFalse(
            AppContainer.hasCloudKitEntitlements(
                inEntitlementsPlist: parsedStrippedMachO,
                containerID: AppContainer.cloudKitContainerID
            )
        )
        XCTAssertFalse(
            AppContainer.evaluateExecutableCloudKitEntitlement(
                executableData: strippedMachO,
                containerID: AppContainer.cloudKitContainerID,
                isSimulator: false
            )
        )

        let wrongContainerMachO = try makeSyntheticMachO64(entitlements: wrongContainerPlist)
        XCTAssertFalse(
            AppContainer.evaluateExecutableCloudKitEntitlement(
                executableData: wrongContainerMachO,
                containerID: AppContainer.cloudKitContainerID,
                isSimulator: false
            )
        )

        let unsignedMachO = try makeSyntheticMachO64(entitlements: nil)
        XCTAssertNil(AppContainer.parseEmbeddedEntitlements(fromExecutableData: unsignedMachO))
        XCTAssertFalse(
            AppContainer.evaluateExecutableCloudKitEntitlement(
                executableData: unsignedMachO,
                containerID: AppContainer.cloudKitContainerID,
                isSimulator: false
            )
        )
        // Simulator without 0xFADE7171 blob is allowed to fall through to Layer 2 CKContainer probe.
        XCTAssertTrue(
            AppContainer.evaluateExecutableCloudKitEntitlement(
                executableData: unsignedMachO,
                containerID: AppContainer.cloudKitContainerID,
                isSimulator: true
            )
        )

        // 3. Universal Fat binary (0xCAFEBABE) wrapping a Thin Mach-O slice at a non-zero file offset.
        let fatBinary = makeSyntheticFatBinary(slice: validMachO, cpuType: 0x0100_000C, sliceOffset: 256)
        let parsedFat = try XCTUnwrap(
            AppContainer.parseEmbeddedEntitlements(fromExecutableData: fatBinary)
        )
        XCTAssertTrue(
            AppContainer.hasCloudKitEntitlements(
                inEntitlementsPlist: parsedFat,
                containerID: AppContainer.cloudKitContainerID
            )
        )
        XCTAssertTrue(
            AppContainer.evaluateExecutableCloudKitEntitlement(
                executableData: fatBinary,
                containerID: AppContainer.cloudKitContainerID,
                isSimulator: false
            )
        )
    }

    func testMakeFallsBackToLocalWithoutCallingSyncedContainerWhenCloudKitPreflightThrowsObjCExceptionError() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-preflight-objc")
        defer {
            cleanup()
            try? resetSyncEnabledAtLaunchIfNeeded()
        }

        defaults.set(true, forKey: "sync.enabled")
        defaults.set(true, forKey: SyncCoordinator.resaveKey)

        var preflightCalled = false
        var syncedCalled = false
        var localCalled = false

        let container = AppContainer.make(
            defaults: defaults,
            cloudKitPreflight: {
                preflightCalled = true
                throw ObjCExceptionError(
                    name: NSExceptionName.internalInconsistencyException.rawValue,
                    reason: "Invalid container identifier iCloud.com.peculiarengineer.termapp"
                )
            },
            syncedContainer: { schema in
                syncedCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            },
            localContainer: { schema in
                localCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            }
        )

        XCTAssertTrue(preflightCalled)
        XCTAssertFalse(syncedCalled)
        XCTAssertTrue(localCalled)
        XCTAssertFalse(AppContainer.syncEnabledAtLaunch)
        XCTAssertFalse(defaults.bool(forKey: "sync.enabled"))
        XCTAssertFalse(defaults.bool(forKey: AppContainer.cloudKitBootInProgressKey))
        XCTAssertFalse(defaults.bool(forKey: SyncCoordinator.resaveKey))
        XCTAssertNotNil(defaults.object(forKey: SyncCoordinator.disabledAtKey) as? Date)
        let fallbackMessage = defaults.string(forKey: AppContainer.lastFallbackMessageKey) ?? ""
        XCTAssertFalse(fallbackMessage.isEmpty)
        XCTAssertTrue(SettingsView.shouldShowSyncFallbackNotice(fallbackMessage))
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Host>()).count, 0)
    }

    func testMakeCircuitBreakerSkipsSyncedContainerWhenCloudKitBootInProgressFromPreviousCrash() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-circuit-breaker")
        defer {
            cleanup()
            try? resetSyncEnabledAtLaunchIfNeeded()
        }

        defaults.set(true, forKey: "sync.enabled")
        defaults.set(true, forKey: AppContainer.cloudKitBootInProgressKey)
        defaults.set(true, forKey: SyncCoordinator.resaveKey)

        var preflightCalled = false
        var syncedCalled = false
        var localCalled = false

        let container = AppContainer.make(
            defaults: defaults,
            cloudKitPreflight: {
                preflightCalled = true
            },
            syncedContainer: { schema in
                syncedCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            },
            localContainer: { schema in
                localCalled = true
                return try self.makeInMemoryLocalContainer(schema)
            }
        )

        XCTAssertFalse(preflightCalled)
        XCTAssertFalse(syncedCalled)
        XCTAssertTrue(localCalled)
        XCTAssertFalse(AppContainer.syncEnabledAtLaunch)
        XCTAssertFalse(defaults.bool(forKey: "sync.enabled"))
        XCTAssertFalse(defaults.bool(forKey: AppContainer.cloudKitBootInProgressKey))
        XCTAssertFalse(defaults.bool(forKey: SyncCoordinator.resaveKey))
        XCTAssertNotNil(defaults.object(forKey: SyncCoordinator.disabledAtKey) as? Date)
        let fallbackMessage = defaults.string(forKey: AppContainer.lastFallbackMessageKey) ?? ""
        XCTAssertFalse(fallbackMessage.isEmpty)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Host>()).count, 0)
    }

    func testMakeMarksCloudKitBootInProgressDuringSyncedBootAndClearsViaScheduledHook() throws {
        let (defaults, cleanup) = try makeIsolatedDefaults(prefix: "appcontainer-boot-guard-lifecycle")
        defer {
            cleanup()
            try? resetSyncEnabledAtLaunchIfNeeded()
        }

        defaults.set(true, forKey: "sync.enabled")

        var bootFlagInsideSyncedInit = false
        var scheduledClearCallback: (@Sendable () -> Void)?

        let container = AppContainer.make(
            defaults: defaults,
            cloudKitPreflight: {},
            scheduleBootGuardClear: { clearAction in
                scheduledClearCallback = clearAction
            },
            syncedContainer: { schema in
                bootFlagInsideSyncedInit = defaults.bool(forKey: AppContainer.cloudKitBootInProgressKey)
                return try self.makeInMemoryLocalContainer(schema)
            },
            localContainer: { schema in
                XCTFail("localContainer should not run when syncedContainer succeeds")
                return try self.makeInMemoryLocalContainer(schema)
            }
        )

        XCTAssertTrue(AppContainer.syncEnabledAtLaunch)
        XCTAssertTrue(bootFlagInsideSyncedInit)
        // Before the post-boot clear timer fires, the persistent guard remains armed to catch async crashes.
        XCTAssertTrue(defaults.bool(forKey: AppContainer.cloudKitBootInProgressKey))

        scheduledClearCallback?()
        XCTAssertFalse(defaults.bool(forKey: AppContainer.cloudKitBootInProgressKey))
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Host>()).count, 0)
    }

    // MARK: - Synthetic Mach-O / CodeSignature Builders

    private func makeSyntheticSuperBlob(entitlements: [String: Any]?) throws -> Data {
        var blobs: [(type: UInt32, data: Data)] = []

        // Slot 0: minimal dummy CodeDirectory blob (0xFADE0C02) so multi-slot SuperBlob indexing is exercised.
        var codeDir = Data()
        appendUInt32BE(0xFADE_0C02, to: &codeDir)
        appendUInt32BE(16, to: &codeDir)
        appendUInt32BE(0x0002_0400, to: &codeDir)
        appendUInt32BE(0, to: &codeDir)
        blobs.append((type: 0, data: codeDir))

        if let entitlements {
            let xmlData = try PropertyListSerialization.data(
                fromPropertyList: entitlements,
                format: .xml,
                options: 0
            )
            var entBlob = Data()
            appendUInt32BE(0xFADE_7171, to: &entBlob)
            appendUInt32BE(UInt32(8 + xmlData.count), to: &entBlob)
            entBlob.append(xmlData)
            blobs.append((type: 5, data: entBlob))
        }

        let headerAndIndexSize = 12 + blobs.count * 8
        let totalLength = headerAndIndexSize + blobs.reduce(0) { $0 + $1.data.count }

        var superBlob = Data()
        appendUInt32BE(0xFADE_0CC0, to: &superBlob)
        appendUInt32BE(UInt32(totalLength), to: &superBlob)
        appendUInt32BE(UInt32(blobs.count), to: &superBlob)

        var runningOffset = headerAndIndexSize
        for blob in blobs {
            appendUInt32BE(blob.type, to: &superBlob)
            appendUInt32BE(UInt32(runningOffset), to: &superBlob)
            runningOffset += blob.data.count
        }
        for blob in blobs {
            superBlob.append(blob.data)
        }
        return superBlob
    }

    private func makeSyntheticMachO64(entitlements: [String: Any]?) throws -> Data {
        var machO = Data()
        let hasCodeSig = (entitlements != nil)
        let ncmds: UInt32 = hasCodeSig ? 1 : 0
        let sizeofcmds: UInt32 = hasCodeSig ? 16 : 0

        // mach_header_64 (32 bytes, little-endian)
        appendUInt32LE(0xFEED_FACF, to: &machO) // magic = MH_MAGIC_64
        appendUInt32LE(0x0100_000C, to: &machO) // cputype = CPU_TYPE_ARM64
        appendUInt32LE(0, to: &machO)           // cpusubtype
        appendUInt32LE(2, to: &machO)           // filetype = MH_EXECUTE
        appendUInt32LE(ncmds, to: &machO)       // ncmds
        appendUInt32LE(sizeofcmds, to: &machO)  // sizeofcmds
        appendUInt32LE(0, to: &machO)           // flags
        appendUInt32LE(0, to: &machO)           // reserved

        if let entitlements {
            let superBlob = try makeSyntheticSuperBlob(entitlements: entitlements)
            let sigOffset: UInt32 = 64
            // LC_CODE_SIGNATURE linkedit_data_command (16 bytes, little-endian)
            appendUInt32LE(0x0000_001D, to: &machO)            // cmd = LC_CODE_SIGNATURE
            appendUInt32LE(16, to: &machO)                     // cmdsize
            appendUInt32LE(sigOffset, to: &machO)              // dataoff
            appendUInt32LE(UInt32(superBlob.count), to: &machO) // datasize

            if machO.count < Int(sigOffset) {
                machO.append(Data(repeating: 0, count: Int(sigOffset) - machO.count))
            }
            machO.append(superBlob)
        }

        return machO
    }

    private func makeSyntheticFatBinary(slice: Data, cpuType: UInt32, sliceOffset: UInt32) -> Data {
        var fat = Data()
        appendUInt32BE(0xCAFE_BABE, to: &fat) // FAT_MAGIC
        appendUInt32BE(1, to: &fat)           // nfat_arch = 1

        // fat_arch (20 bytes, big-endian)
        appendUInt32BE(cpuType, to: &fat)
        appendUInt32BE(0, to: &fat)
        appendUInt32BE(sliceOffset, to: &fat)
        appendUInt32BE(UInt32(slice.count), to: &fat)
        appendUInt32BE(14, to: &fat)

        if fat.count < Int(sliceOffset) {
            fat.append(Data(repeating: 0, count: Int(sliceOffset) - fat.count))
        }
        fat.append(slice)
        return fat
    }

    private func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
