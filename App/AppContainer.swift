import CloudKit
import CoreFoundation
import Foundation
import SwiftData
import os
import Store

enum AppContainer {
    private static let log = Logger(subsystem: "com.peculiarengineer.termapp", category: "AppContainer")
    static let cloudKitContainerID = "iCloud.com.peculiarengineer.termapp"
    static let syncEnabledKey = "sync.enabled"
    static let cloudKitBootInProgressKey = "sync.cloudKitBootInProgress"
    static let lastFallbackMessageKey = "sync.lastFallbackMessage"

    static let defaultFallbackMessage =
        "iCloud sync was turned off automatically because CloudKit wasn’t available on the previous launch. Your saved hosts remain on this device."
    static let crashLoopFallbackMessage =
        "iCloud sync was turned off automatically after CloudKit failed to start on the previous launch. Your saved hosts remain on this device."

    private static let cloudKitBootGuardClearDelay: TimeInterval = 2.5
    private static let syncState = OSAllocatedUnfairLock(initialState: false)

    // Mach-O & Code Signing magic numbers
    private static let csMagicEmbeddedSignature: UInt32 = 0xFADE_0CC0
    private static let csMagicEmbeddedEntitlements: UInt32 = 0xFADE_7171
    private static let fatMagic: UInt32 = 0xCAFE_BABE
    private static let fatMagic64: UInt32 = 0xCAFE_BABF
    private static let mhMagic64: UInt32 = 0xFEED_FACF
    private static let mhMagic32: UInt32 = 0xFEED_FACE
    private static let lcCodeSignature: UInt32 = 0x0000_001D
    private static let lcSegment64: UInt32 = 0x0000_0019

    private static var preferredHostCPUType: UInt32 {
        #if arch(arm64)
        return 0x0100_000C // CPU_TYPE_ARM64
        #elseif arch(x86_64)
        return 0x0100_0007 // CPU_TYPE_X86_64
        #else
        return 0
        #endif
    }

    // @unchecked Sendable wrapper for thread-safe UserDefaults across post-boot clear scheduling.
    private struct UncheckedSendableBox<Value>: @unchecked Sendable {
        let value: Value
    }

    enum CloudKitPreflightError: LocalizedError, Equatable {
        case missingEntitlements(containerID: String)

        var errorDescription: String? {
            switch self {
            case .missingEntitlements(let containerID):
                return "Executable is missing required CloudKit entitlements for \(containerID)."
            }
        }
    }

    /// Read once per launch; Keychain callers use it so they match the container until the next launch.
    private(set) static var syncEnabledAtLaunch: Bool {
        get { syncState.withLock { $0 } }
        set { syncState.withLock { $0 = newValue } }
    }

    // MARK: - Layer 1: Embedded Mach-O Code-Signature Entitlements Validator

    /// Returns `true` iff the parsed entitlements dictionary includes `"CloudKit"` (case-insensitive)
    /// in `com.apple.developer.icloud-services` AND `containerID` in
    /// `com.apple.developer.icloud-container-identifiers`.
    static func hasCloudKitEntitlements(
        inEntitlementsPlist plist: [String: Any],
        containerID: String = cloudKitContainerID
    ) -> Bool {
        guard let rawServices = plist["com.apple.developer.icloud-services"] as? [Any],
              let rawContainers = plist["com.apple.developer.icloud-container-identifiers"] as? [Any]
        else {
            return false
        }

        let hasCloudKitService = rawServices.contains { item in
            guard let service = item as? String else { return false }
            return service.caseInsensitiveCompare("CloudKit") == .orderedSame
        }
        guard hasCloudKitService else { return false }

        return rawContainers.contains { item in
            (item as? String) == containerID
        }
    }

    /// Parses the embedded XML entitlements plist (`0xFADE7171` `CSMAGIC_EMBEDDED_ENTITLEMENTS`) from
    /// a Thin Mach-O binary, a Universal Fat (`0xCAFEBABE` / `0xCAFEBABF`) binary, a raw
    /// `LC_CODE_SIGNATURE` SuperBlob (`0xFADE0CC0`), or a standalone `0xFADE7171` entitlements blob.
    static func parseEmbeddedEntitlements(fromExecutableData data: Data) -> [String: Any]? {
        guard let firstMagicBE = readUInt32BE(data, at: 0) else { return nil }

        if firstMagicBE == csMagicEmbeddedSignature {
            return parseEntitlementsFromSuperBlob(data)
        }
        if firstMagicBE == csMagicEmbeddedEntitlements {
            return parseEntitlementsFromGenericBlob(data)
        }

        for slice in extractMachOSlices(from: data) {
            if let plist = parseEntitlementsFromMachOSlice(slice) {
                return plist
            }
        }
        return nil
    }

    /// Inspects the running process executable (`Bundle.main.executableURL` by default) to verify
    /// that CloudKit and `containerID` are present in its signed entitlements before touching
    /// `CKContainer` or `NSPersistentCloudKitContainer`.
    static func processHasCloudKitEntitlement(
        containerID: String = cloudKitContainerID,
        executableURL: URL? = Bundle.main.executableURL
    ) -> Bool {
        #if targetEnvironment(simulator)
        let isSimulator = true
        #else
        let isSimulator = false
        #endif

        guard let executableURL,
              let data = try? Data(contentsOf: executableURL, options: .mappedIfSafe)
        else {
            return isSimulator
        }
        return evaluateExecutableCloudKitEntitlement(
            executableData: data,
            containerID: containerID,
            isSimulator: isSimulator
        )
    }

    /// Evaluates extracted binary entitlements under device/Mac rules (`isSimulator == false` strictly
    /// requires a valid `0xFADE7171` entitlements plist containing CloudKit + `containerID`) or
    /// Simulator rules (`isSimulator == true` checks `0xFADE7171`, then `__TEXT,__entitlements`, and
    /// allows ad-hoc Simulator binaries lacking embedded app entitlements to fall through to Layer 2).
    static func evaluateExecutableCloudKitEntitlement(
        executableData: Data,
        containerID: String = cloudKitContainerID,
        isSimulator: Bool
    ) -> Bool {
        let embeddedPlist = parseEmbeddedEntitlements(fromExecutableData: executableData)

        if !isSimulator {
            guard let embeddedPlist else { return false }
            return hasCloudKitEntitlements(inEntitlementsPlist: embeddedPlist, containerID: containerID)
        }

        if let embeddedPlist,
           hasCloudKitEntitlements(inEntitlementsPlist: embeddedPlist, containerID: containerID) {
            return true
        }

        if let simulatorSectionPlist = parseSimulatorSectionEntitlements(fromExecutableData: executableData) {
            return hasCloudKitEntitlements(inEntitlementsPlist: simulatorSectionPlist, containerID: containerID)
        }

        if let embeddedPlist {
            // Ad-hoc Simulator code signatures typically embed only `com.apple.security.get-task-allow`.
            // If full app/team identifiers are present without CloudKit, reject; otherwise fall through to Layer 2.
            let hasExplicitAppIdentity =
                embeddedPlist["application-identifier"] != nil
                || embeddedPlist["com.apple.application-identifier"] != nil
                || embeddedPlist["com.apple.developer.team-identifier"] != nil
            if hasExplicitAppIdentity {
                return false
            }
        }

        return true
    }

    private static func extractMachOSlices(from data: Data) -> [Data] {
        guard let magicBE = readUInt32BE(data, at: 0) else { return [] }

        if magicBE == fatMagic || magicBE == fatMagic64 {
            guard let nfatArch = readUInt32BE(data, at: 4), nfatArch > 0, nfatArch <= 64 else {
                return []
            }
            let is64BitFat = (magicBE == fatMagic64)
            let entryStride = is64BitFat ? 32 : 20
            guard data.count >= 8 + Int(nfatArch) * entryStride else { return [] }

            var preferredSlices: [Data] = []
            var otherSlices: [Data] = []
            let hostCPU = preferredHostCPUType

            for index in 0..<Int(nfatArch) {
                let entryBase = 8 + index * entryStride
                guard let cpuType = readUInt32BE(data, at: entryBase) else { continue }
                let sliceOffset: Int
                let sliceSize: Int
                if is64BitFat {
                    guard let off64 = readUInt64BE(data, at: entryBase + 8),
                          let sz64 = readUInt64BE(data, at: entryBase + 16),
                          let off = Int(exactly: off64),
                          let sz = Int(exactly: sz64)
                    else { continue }
                    sliceOffset = off
                    sliceSize = sz
                } else {
                    guard let off32 = readUInt32BE(data, at: entryBase + 8),
                          let sz32 = readUInt32BE(data, at: entryBase + 12)
                    else { continue }
                    sliceOffset = Int(off32)
                    sliceSize = Int(sz32)
                }

                guard sliceOffset >= 0, sliceSize > 0, sliceOffset <= data.count - sliceSize else {
                    continue
                }
                let start = data.startIndex + sliceOffset
                let slice = data.subdata(in: start..<(start + sliceSize))
                if hostCPU != 0 && cpuType == hostCPU {
                    preferredSlices.append(slice)
                } else {
                    otherSlices.append(slice)
                }
            }
            return preferredSlices + otherSlices
        }

        if isMachOSlice(data) {
            return [data]
        }
        return []
    }

    private static func isMachOSlice(_ data: Data) -> Bool {
        if let le = readUInt32LE(data, at: 0), le == mhMagic64 || le == mhMagic32 {
            return true
        }
        if let be = readUInt32BE(data, at: 0), be == mhMagic64 || be == mhMagic32 {
            return true
        }
        return false
    }

    private static func parseEntitlementsFromMachOSlice(_ slice: Data) -> [String: Any]? {
        let is64: Bool
        let isLE: Bool
        if readUInt32LE(slice, at: 0) == mhMagic64 {
            is64 = true
            isLE = true
        } else if readUInt32BE(slice, at: 0) == mhMagic64 {
            is64 = true
            isLE = false
        } else if readUInt32LE(slice, at: 0) == mhMagic32 {
            is64 = false
            isLE = true
        } else if readUInt32BE(slice, at: 0) == mhMagic32 {
            is64 = false
            isLE = false
        } else {
            return nil
        }

        let headerSize = is64 ? 32 : 28
        guard slice.count >= headerSize,
              let ncmds = readUInt32(slice, at: 16, littleEndian: isLE),
              let sizeofcmds = readUInt32(slice, at: 20, littleEndian: isLE),
              ncmds <= 16_384
        else {
            return nil
        }

        let cmdsEnd = min(slice.count, headerSize + Int(sizeofcmds))
        var cursor = headerSize
        for _ in 0..<ncmds {
            guard cursor <= cmdsEnd - 8,
                  let cmd = readUInt32(slice, at: cursor, littleEndian: isLE),
                  let cmdsizeU32 = readUInt32(slice, at: cursor + 4, littleEndian: isLE)
            else {
                break
            }
            let cmdsize = Int(cmdsizeU32)
            guard cmdsize >= 8, cursor <= cmdsEnd - cmdsize else { break }

            if cmd == lcCodeSignature, cmdsize >= 16,
               let dataoffU32 = readUInt32(slice, at: cursor + 8, littleEndian: isLE),
               let datasizeU32 = readUInt32(slice, at: cursor + 12, littleEndian: isLE) {
                let dataoff = Int(dataoffU32)
                let datasize = Int(datasizeU32)
                if dataoff >= 0, datasize >= 12, dataoff <= slice.count - datasize {
                    let start = slice.startIndex + dataoff
                    let sigBlob = slice.subdata(in: start..<(start + datasize))
                    return parseEntitlementsFromSuperBlob(sigBlob)
                }
            }
            cursor += cmdsize
        }
        return nil
    }

    private static func parseSimulatorSectionEntitlements(fromExecutableData data: Data) -> [String: Any]? {
        for slice in extractMachOSlices(from: data) {
            let isLE: Bool
            if readUInt32LE(slice, at: 0) == mhMagic64 {
                isLE = true
            } else if readUInt32BE(slice, at: 0) == mhMagic64 {
                isLE = false
            } else {
                continue
            }

            let headerSize = 32
            guard slice.count >= headerSize,
                  let ncmds = readUInt32(slice, at: 16, littleEndian: isLE),
                  let sizeofcmds = readUInt32(slice, at: 20, littleEndian: isLE),
                  ncmds <= 16_384
            else {
                continue
            }

            let cmdsEnd = min(slice.count, headerSize + Int(sizeofcmds))
            var cursor = headerSize
            for _ in 0..<ncmds {
                guard cursor <= cmdsEnd - 8,
                      let cmd = readUInt32(slice, at: cursor, littleEndian: isLE),
                      let cmdsizeU32 = readUInt32(slice, at: cursor + 4, littleEndian: isLE)
                else {
                    break
                }
                let cmdsize = Int(cmdsizeU32)
                guard cmdsize >= 8, cursor <= cmdsEnd - cmdsize else { break }

                if cmd == lcSegment64, cmdsize >= 72,
                   let nsectsU32 = readUInt32(slice, at: cursor + 64, littleEndian: isLE) {
                    let nsects = Int(nsectsU32)
                    let sectionsBytes = nsects * 80
                    if nsects >= 0, nsects <= 4096, 72 + sectionsBytes <= cmdsize {
                        for sectIdx in 0..<nsects {
                            let sectBase = cursor + 72 + sectIdx * 80
                            let sectName = readFixedCString(slice, at: sectBase, length: 16)
                            let segName = readFixedCString(slice, at: sectBase + 16, length: 16)
                            if segName == "__TEXT", sectName == "__entitlements",
                               let sizeU64 = readUInt64(slice, at: sectBase + 40, littleEndian: isLE),
                               let offsetU32 = readUInt32(slice, at: sectBase + 48, littleEndian: isLE),
                               let size = Int(exactly: sizeU64) {
                                let offset = Int(offsetU32)
                                if offset >= 0, size > 0, offset <= slice.count - size {
                                    let start = slice.startIndex + offset
                                    let rawSection = slice.subdata(in: start..<(start + size))
                                    if let plist = parseEntitlementsFromGenericOrRawPlist(rawSection) {
                                        return plist
                                    }
                                }
                            }
                        }
                    }
                }
                cursor += cmdsize
            }
        }
        return nil
    }

    private static func parseEntitlementsFromSuperBlob(_ superBlob: Data) -> [String: Any]? {
        guard let magic = readUInt32BE(superBlob, at: 0),
              magic == csMagicEmbeddedSignature,
              let rawLength = readUInt32BE(superBlob, at: 4),
              let countU32 = readUInt32BE(superBlob, at: 8)
        else {
            return nil
        }

        let superLength = min(superBlob.count, Int(rawLength))
        let blobCount = Int(countU32)
        guard superLength >= 12, blobCount >= 0, blobCount <= 4096 else { return nil }
        guard 12 + blobCount * 8 <= superLength else { return nil }

        for index in 0..<blobCount {
            let indexOffset = 12 + index * 8
            guard let blobOffsetU32 = readUInt32BE(superBlob, at: indexOffset + 4) else { continue }
            let blobOffset = Int(blobOffsetU32)
            guard blobOffset >= 12, blobOffset <= superLength - 8,
                  let blobMagic = readUInt32BE(superBlob, at: blobOffset),
                  blobMagic == csMagicEmbeddedEntitlements,
                  let blobLengthU32 = readUInt32BE(superBlob, at: blobOffset + 4)
            else {
                continue
            }

            let blobLength = Int(blobLengthU32)
            guard blobLength >= 8, blobOffset <= superLength - blobLength else { return nil }
            let start = superBlob.startIndex + blobOffset
            let blobData = superBlob.subdata(in: start..<(start + blobLength))
            return parseEntitlementsFromGenericBlob(blobData)
        }
        return nil
    }

    private static func parseEntitlementsFromGenericBlob(_ blob: Data) -> [String: Any]? {
        guard let magic = readUInt32BE(blob, at: 0),
              magic == csMagicEmbeddedEntitlements,
              let lengthU32 = readUInt32BE(blob, at: 4)
        else {
            return nil
        }
        let length = Int(lengthU32)
        guard length >= 8, length <= blob.count else { return nil }
        let start = blob.startIndex + 8
        let end = blob.startIndex + length
        return deserializePlistDictionary(blob.subdata(in: start..<end))
    }

    private static func parseEntitlementsFromGenericOrRawPlist(_ data: Data) -> [String: Any]? {
        if readUInt32BE(data, at: 0) == csMagicEmbeddedEntitlements {
            return parseEntitlementsFromGenericBlob(data)
        }
        return deserializePlistDictionary(data)
    }

    private static func deserializePlistDictionary(_ rawPlist: Data) -> [String: Any]? {
        guard !rawPlist.isEmpty else { return nil }
        if let dict = (try? PropertyListSerialization.propertyList(from: rawPlist, options: [], format: nil)) as? [String: Any] {
            return dict
        }
        if rawPlist.last == 0 {
            var trimmed = rawPlist
            while trimmed.last == 0 {
                trimmed.removeLast()
            }
            if !trimmed.isEmpty,
               let dict = (try? PropertyListSerialization.propertyList(from: trimmed, options: [], format: nil)) as? [String: Any] {
                return dict
            }
        }
        return nil
    }

    private static func readFixedCString(_ data: Data, at offset: Int, length: Int) -> String? {
        guard offset >= 0, length >= 0, data.count >= length, offset <= data.count - length else {
            return nil
        }
        let start = data.startIndex + offset
        let slice = data[start..<(start + length)]
        let prefix = slice.prefix { $0 != 0 }
        return String(bytes: prefix, encoding: .utf8)
    }

    private static func readUInt32(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt32? {
        littleEndian ? readUInt32LE(data, at: offset) : readUInt32BE(data, at: offset)
    }

    private static func readUInt64(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt64? {
        littleEndian ? readUInt64LE(data, at: offset) : readUInt64BE(data, at: offset)
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, data.count >= 4, offset <= data.count - 4 else { return nil }
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, data.count >= 4, offset <= data.count - 4 else { return nil }
        let i = data.startIndex + offset
        return UInt32(data[i])
            | (UInt32(data[i + 1]) << 8)
            | (UInt32(data[i + 2]) << 16)
            | (UInt32(data[i + 3]) << 24)
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64? {
        guard let hi = readUInt32BE(data, at: offset),
              let lo = readUInt32BE(data, at: offset + 4)
        else {
            return nil
        }
        return (UInt64(hi) << 32) | UInt64(lo)
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64? {
        guard let lo = readUInt32LE(data, at: offset),
              let hi = readUInt32LE(data, at: offset + 4)
        else {
            return nil
        }
        return (UInt64(hi) << 32) | UInt64(lo)
    }

    // MARK: - Layer 2 & Layer 3: Synchronous CKContainer Probe & Crash-Loop Circuit Breaker

    /// Default CloudKit preflight combining Layer 1 (embedded Mach-O entitlements check) and Layer 2
    /// (synchronous calling-thread `CKContainer(identifier:)` probe inside `catchingObjCException`).
    static func performDefaultCloudKitPreflight(containerID: String = cloudKitContainerID) throws {
        guard processHasCloudKitEntitlement(containerID: containerID) else {
            throw CloudKitPreflightError.missingEntitlements(containerID: containerID)
        }
        try catchingObjCException {
            let container = CKContainer(identifier: containerID)
            _ = container.containerIdentifier
        }
    }

    /// Clears the persistent CloudKit boot circuit-breaker flag and flushes preferences.
    static func clearCloudKitBootInProgress(defaults: UserDefaults = .standard) {
        defaults.set(false, forKey: cloudKitBootInProgressKey)
        flushDefaults(defaults)
    }

    private static func markCloudKitBootStarted(defaults: UserDefaults) {
        defaults.set(true, forKey: cloudKitBootInProgressKey)
        flushDefaults(defaults)
    }

    private static func flushDefaults(_ defaults: UserDefaults) {
        _ = defaults.synchronize()
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }

    private static func disableSyncAfterFallback(defaults: UserDefaults, message: String) {
        syncEnabledAtLaunch = false
        defaults.set(false, forKey: syncEnabledKey)
        SyncCoordinator.syncTurnedOff(defaults: defaults)
        defaults.set(message, forKey: lastFallbackMessageKey)
        flushDefaults(defaults)
    }

    private static func defaultScheduleBootGuardClear(_ clearAction: @escaping @Sendable () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + cloudKitBootGuardClearDelay) {
            clearAction()
        }
    }

    // MARK: - Store Backup & Reset Helpers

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

    // MARK: - Container Construction

    /// Builds the Host container. CloudKit is on only when `syncEnabledAtLaunch` is true.
    static func make() -> ModelContainer {
        make(defaults: .standard)
    }

    static func make(
        defaults: UserDefaults,
        cloudKitPreflight: (() throws -> Void)? = nil,
        scheduleBootGuardClear: ((@escaping @Sendable () -> Void) -> Void)? = nil,
        syncedContainer: ((Schema) throws -> ModelContainer)? = nil,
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

        // Layer 3: If a previous launch crashed asynchronously while NSCloudKitMirroringDelegate was
        // initializing CloudKit on its background queue, trip the circuit breaker immediately.
        if defaults.bool(forKey: cloudKitBootInProgressKey) {
            log.error(
                "Previous launch did not complete CloudKit container boot; disabling iCloud sync and opening local store."
            )
            clearCloudKitBootInProgress(defaults: defaults)
            disableSyncAfterFallback(defaults: defaults, message: crashLoopFallbackMessage)
        }

        let requested = defaults.bool(forKey: syncEnabledKey)
        syncEnabledAtLaunch = requested
        if requested {
            let effectivePreflight: () throws -> Void
            if let cloudKitPreflight {
                effectivePreflight = cloudKitPreflight
            } else if syncedContainer == nil {
                effectivePreflight = {
                    try performDefaultCloudKitPreflight(containerID: cloudKitContainerID)
                }
            } else {
                effectivePreflight = {}
            }

            let effectiveSyncedContainer: (Schema) throws -> ModelContainer = syncedContainer ?? { schema in
                let synced = ModelConfiguration(schema: schema, cloudKitDatabase: .private(cloudKitContainerID))
                return try ModelContainer(for: schema, configurations: [synced])
            }

            var markedBootInProgress = false
            do {
                try catchingObjCException {
                    try effectivePreflight()
                }
                markCloudKitBootStarted(defaults: defaults)
                markedBootInProgress = true
                let container = try catchingObjCException {
                    try effectiveSyncedContainer(schema)
                }
                let bootGuardClear = scheduleBootGuardClear ?? defaultScheduleBootGuardClear
                let defaultsBox = UncheckedSendableBox(value: defaults)
                bootGuardClear {
                    clearCloudKitBootInProgress(defaults: defaultsBox.value)
                }
                return container
            } catch {
                // A CloudKit setup failure (including missing entitlements or Obj-C NSException from CKContainer)
                // must not crash every launch: turn sync off and open the local store.
                log.error("CloudKit container failed, sync disabled: \(String(describing: error), privacy: .public)")
                if markedBootInProgress {
                    clearCloudKitBootInProgress(defaults: defaults)
                }
                disableSyncAfterFallback(defaults: defaults, message: defaultFallbackMessage)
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
