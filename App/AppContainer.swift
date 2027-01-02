import Foundation
import SwiftData
import os
import Store

enum AppContainer {
    private static let log = Logger(subsystem: "com.peculiarengineer.termapp", category: "AppContainer")
    static let cloudKitContainerID = "iCloud.com.peculiarengineer.termapp"
    private static let syncState = OSAllocatedUnfairLock(initialState: false)

    /// Read once per launch; Keychain callers use it so they match the container until the next launch.
    private(set) static var syncEnabledAtLaunch: Bool {
        get { syncState.withLock { $0 } }
        set { syncState.withLock { $0 = newValue } }
    }

    /// Moves an existing SQLite-backed SwiftData store and any `-wal`/`-shm` sidecars to a
    /// `.backup-<timestamp>` path before recovery resets the store, returning the backup base URL
    /// if at least one file existed on disk.
    @discardableResult
    static func backupStoreFiles(
        at storeURL: URL,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) -> URL? {
        let suffixes = ["", "-wal", "-shm"]
        let existingSuffixes = suffixes.filter { suffix in
            fileManager.fileExists(atPath: storeURL.path + suffix)
        }
        guard !existingSuffixes.isEmpty else { return nil }

        let timestamp = Int64(now.timeIntervalSince1970)
        var candidateBasePath = "\(storeURL.path).backup-\(timestamp)"
        var collisionIndex = 1
        while suffixes.contains(where: { fileManager.fileExists(atPath: candidateBasePath + $0) }) {
            candidateBasePath = "\(storeURL.path).backup-\(timestamp)-\(collisionIndex)"
            collisionIndex += 1
        }
        let backupBaseURL = URL(fileURLWithPath: candidateBasePath)

        var backedUpAny = false
        for suffix in existingSuffixes {
            let sourceURL = URL(fileURLWithPath: storeURL.path + suffix)
            let destinationURL = URL(fileURLWithPath: backupBaseURL.path + suffix)
            do {
                try fileManager.moveItem(at: sourceURL, to: destinationURL)
                backedUpAny = true
            } catch {
                do {
                    try fileManager.copyItem(at: sourceURL, to: destinationURL)
                    backedUpAny = true
                } catch {
                    log.error(
                        "Failed to back up SwiftData store file \(sourceURL.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)"
                    )
                }
            }
        }
        return backedUpAny ? backupBaseURL : nil
    }

    /// Backs up any existing SQLite store files to `.backup-<timestamp>` and removes remaining originals/sidecars.
    @discardableResult
    static func backupAndRemoveStoreFiles(
        at storeURL: URL,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) -> URL? {
        let backupURL = backupStoreFiles(at: storeURL, now: now, fileManager: fileManager)
        removeStoreFiles(at: storeURL, fileManager: fileManager)
        return backupURL
    }

    /// Removes a SQLite-backed SwiftData store and its `-wal`/`-shm` sidecars, ignoring missing files.
    static func removeStoreFiles(at storeURL: URL, fileManager: FileManager = .default) {
        let urls = [
            storeURL,
            URL(fileURLWithPath: storeURL.path + "-wal"),
            URL(fileURLWithPath: storeURL.path + "-shm"),
        ]
        for url in urls {
            do {
                try fileManager.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
                continue
            } catch let error as POSIXError where error.code == .ENOENT {
                continue
            } catch {
                log.error(
                    "Failed to remove SwiftData store file \(url.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)"
                )
            }
        }
    }

    /// Builds the Host container. CloudKit is on only when `syncEnabledAtLaunch` is true.
    static func make() -> ModelContainer {
        make(defaults: .standard)
    }

    static func make(
        defaults: UserDefaults,
        syncedContainer: (Schema) throws -> ModelContainer = { schema in
            let synced = ModelConfiguration(schema: schema, cloudKitDatabase: .private(cloudKitContainerID))
            return try ModelContainer(for: schema, configurations: [synced])
        },
        localContainer: (Schema) throws -> ModelContainer = { schema in
            let local = ModelConfiguration(schema: schema, cloudKitDatabase: .none)
            return try ModelContainer(for: schema, configurations: [local])
        },
        resetStore: () -> Void = {
            let local = ModelConfiguration(schema: Schema([Host.self]), cloudKitDatabase: .none)
            backupAndRemoveStoreFiles(at: local.url)
        },
        inMemoryContainer: (Schema) throws -> ModelContainer = { schema in
            let inMemory = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            return try ModelContainer(for: schema, configurations: [inMemory])
        }
    ) -> ModelContainer {
        let schema = Schema([Host.self])
        let requested = defaults.bool(forKey: "sync.enabled")
        syncEnabledAtLaunch = requested
        if requested {
            do {
                return try catchingObjCException {
                    try syncedContainer(schema)
                }
            } catch {
                // A CloudKit setup failure (including Obj-C NSException from CKContainer) must not crash every launch:
                // turn sync off and open the local store.
                log.error("CloudKit container failed, sync disabled: \(String(describing: error), privacy: .public)")
                syncEnabledAtLaunch = false
                defaults.set(false, forKey: "sync.enabled")
                SyncCoordinator.syncTurnedOff(defaults: defaults)
            }
        }

        do {
            return try catchingObjCException {
                try localContainer(schema)
            }
        } catch {
            // Recover from a corrupt local store or failed migration by resetting the store files and retrying once.
            log.error("Local ModelContainer failed, resetting store and retrying: \(String(describing: error), privacy: .public)")
            resetStore()
        }

        do {
            return try catchingObjCException {
                try localContainer(schema)
            }
        } catch {
            log.error("Local ModelContainer retry failed, falling back to in-memory store: \(String(describing: error), privacy: .public)")
        }

        do {
            return try catchingObjCException {
                try inMemoryContainer(schema)
            }
        } catch {
            fatalError("Could not create in-memory ModelContainer: \(error)")
        }
    }
}
