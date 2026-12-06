import XCTest
@testable import Store

final class VNCPreferencesTests: XCTestCase {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "termapp.tests.vncprefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    // MARK: - Defaults & Constants

    func testDefaultConfigValuesAndStorageKey() {
        let config = VNCHostConfig.defaultConfig
        XCTAssertEqual(config.remoteHost, "127.0.0.1")
        XCTAssertEqual(config.remotePort, 5900)
        XCTAssertFalse(config.viewOnly)
        XCTAssertEqual(config.scalingMode, .fit)
        XCTAssertEqual(config, VNCHostConfig())
        XCTAssertEqual(VNCPreferencesStore.storageKey, "termapp.vncPreferences.v1")
    }

    func testKeychainServiceVNCPasswordConstant() {
        XCTAssertEqual(KeychainService.vncPassword, "com.peculiarengineer.termapp.vnc-password")
    }

    // MARK: - Port Validation

    func testValidPortValidation() {
        XCTAssertNil(VNCHostConfig.validPort(-1))
        XCTAssertNil(VNCHostConfig.validPort(0))
        XCTAssertEqual(VNCHostConfig.validPort(1), 1)
        XCTAssertEqual(VNCHostConfig.validPort(5900), 5900)
        XCTAssertEqual(VNCHostConfig.validPort(5901), 5901)
        XCTAssertEqual(VNCHostConfig.validPort(65535), 65535)
        XCTAssertNil(VNCHostConfig.validPort(65536))
        XCTAssertNil(VNCHostConfig.validPort(Int.max))
        XCTAssertNil(VNCHostConfig.validPort(Int.min))
    }

    // MARK: - Persistence Round-Trip

    func testLoadReturnsDefaultWhenUnset() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostID = UUID()
        XCTAssertEqual(VNCPreferencesStore.load(for: hostID, defaults: defaults), .defaultConfig)
    }

    func testSaveLoadRoundTripAcrossMultipleHosts() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostA = UUID()
        let hostB = UUID()
        let hostC = UUID()

        let configA = VNCHostConfig(
            remoteHost: "localhost",
            remotePort: 5901,
            viewOnly: true,
            scalingMode: .actualSize
        )
        let configB = VNCHostConfig(
            remoteHost: "10.0.0.42",
            remotePort: 5910,
            viewOnly: false,
            scalingMode: .fit
        )

        VNCPreferencesStore.save(configA, for: hostA, defaults: defaults)
        VNCPreferencesStore.save(configB, for: hostB, defaults: defaults)

        XCTAssertEqual(VNCPreferencesStore.load(for: hostA, defaults: defaults), configA)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostB, defaults: defaults), configB)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostC, defaults: defaults), .defaultConfig)

        // Updating hostA does not affect hostB.
        let updatedA = VNCHostConfig(
            remoteHost: "127.0.0.1",
            remotePort: 5902,
            viewOnly: false,
            scalingMode: .fit
        )
        VNCPreferencesStore.save(updatedA, for: hostA, defaults: defaults)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostA, defaults: defaults), updatedA)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostB, defaults: defaults), configB)
    }

    func testRemoveHostPreferences() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostA = UUID()
        let hostB = UUID()
        let configA = VNCHostConfig(remoteHost: "127.0.0.1", remotePort: 5905, viewOnly: true, scalingMode: .actualSize)
        let configB = VNCHostConfig(remoteHost: "192.168.1.5", remotePort: 5900, viewOnly: false, scalingMode: .fit)

        VNCPreferencesStore.save(configA, for: hostA, defaults: defaults)
        VNCPreferencesStore.save(configB, for: hostB, defaults: defaults)

        // Removing a non-existent host is a safe no-op.
        VNCPreferencesStore.remove(for: UUID(), defaults: defaults)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostA, defaults: defaults), configA)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostB, defaults: defaults), configB)

        // Removing hostA restores default for hostA while preserving hostB.
        VNCPreferencesStore.remove(for: hostA, defaults: defaults)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostA, defaults: defaults), .defaultConfig)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostB, defaults: defaults), configB)

        // Removing the last host cleans up storage cleanly.
        VNCPreferencesStore.remove(for: hostB, defaults: defaults)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostB, defaults: defaults), .defaultConfig)
        XCTAssertNil(defaults.data(forKey: VNCPreferencesStore.storageKey))
    }

    // MARK: - Corrupted JSON Fallback

    func testCorruptedJSONFallsBackToDefaultConfig() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostID = UUID()

        defaults.set(Data("not-valid-json{".utf8), forKey: VNCPreferencesStore.storageKey)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostID, defaults: defaults), .defaultConfig)

        defaults.set(Data("[1, 2, 3]".utf8), forKey: VNCPreferencesStore.storageKey)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostID, defaults: defaults), .defaultConfig)

        defaults.set(Data("{\"bad\":{\"remotePort\":\"not-a-port\"}}".utf8), forKey: VNCPreferencesStore.storageKey)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostID, defaults: defaults), .defaultConfig)

        // Saving after corruption overwrites with valid data.
        let validConfig = VNCHostConfig(remoteHost: "127.0.0.1", remotePort: 5903, viewOnly: true, scalingMode: .actualSize)
        VNCPreferencesStore.save(validConfig, for: hostID, defaults: defaults)
        XCTAssertEqual(VNCPreferencesStore.load(for: hostID, defaults: defaults), validConfig)
    }

    func testPartialJSONDecodesWithDefaults() throws {
        let decoded = try JSONDecoder().decode(VNCHostConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded, .defaultConfig)
        XCTAssertEqual(decoded.username, "")

        // Legacy JSON without `username` decodes cleanly with empty username.
        let legacyJSON = #"{"remoteHost":"10.0.0.5","remotePort":5901,"viewOnly":true,"scalingMode":"actualSize"}"#
        let legacy = try JSONDecoder().decode(VNCHostConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.remoteHost, "10.0.0.5")
        XCTAssertEqual(legacy.remotePort, 5901)
        XCTAssertEqual(legacy.username, "")
        XCTAssertTrue(legacy.viewOnly)
        XCTAssertEqual(legacy.scalingMode, .actualSize)

        // Round-trip with username preserved.
        let withUser = VNCHostConfig(remoteHost: "127.0.0.1", remotePort: 5900, username: "keith")
        let encoded = try JSONEncoder().encode(withUser)
        let roundTripped = try JSONDecoder().decode(VNCHostConfig.self, from: encoded)
        XCTAssertEqual(roundTripped.username, "keith")
    }

    // MARK: - Keychain VNC Password Helpers

    func testVNCPasswordKeychainRoundTrip() throws {
        try skippingMissingEntitlement {
            let store = KeychainStore()
            let hostID = UUID()
            defer { try? store.deleteVNCPassword(for: hostID) }

            let initial = try store.readVNCPassword(for: hostID) // probe: throws -34018 when unhosted
            XCTAssertNil(initial)
            try store.saveVNCPassword("s3cr3t-vnc!", for: hostID, synchronizable: false)
            let saved = try store.readVNCPassword(for: hostID)
            XCTAssertEqual(saved, "s3cr3t-vnc!")

            try store.saveVNCPassword("updated-pw", for: hostID, synchronizable: false)
            let updated = try store.readVNCPassword(for: hostID)
            XCTAssertEqual(updated, "updated-pw")

            try store.deleteVNCPassword(for: hostID)
            let afterDelete = try store.readVNCPassword(for: hostID)
            XCTAssertNil(afterDelete)
        }
    }
}
