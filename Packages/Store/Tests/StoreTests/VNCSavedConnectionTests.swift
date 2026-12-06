import XCTest
@testable import Store

final class VNCSavedConnectionTests: XCTestCase {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "termapp.tests.vncsaved.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    func testDisplayTitleAndEndpointSummary() {
        let labeled = VNCSavedConnection(
            label: "  Mac Mini Desktop  ",
            hostname: "192.168.1.50",
            port: 5900
        )
        XCTAssertEqual(labeled.displayTitle, "Mac Mini Desktop")
        XCTAssertEqual(labeled.endpointSummary, "192.168.1.50:5900")

        let unlabeled = VNCSavedConnection(
            label: "   ",
            hostname: "mac-mini.ts.net",
            port: 5901
        )
        XCTAssertEqual(unlabeled.displayTitle, "mac-mini.ts.net")
        XCTAssertEqual(unlabeled.endpointSummary, "mac-mini.ts.net:5901")

        let empty = VNCSavedConnection(label: "", hostname: "", port: 5900)
        XCTAssertEqual(empty.displayTitle, "VNC Desktop")
        XCTAssertEqual(empty.endpointSummary, ":5900")
    }

    func testUpsertSortOrderUpdateAndDelete() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        XCTAssertEqual(VNCSavedConnectionStore.storageKey, "termapp.vncSavedConnections.v1")
        XCTAssertEqual(VNCSavedConnectionStore.loadAll(defaults: defaults), [])

        let tunnelHostID = UUID()
        let zulu = VNCSavedConnection(
            label: "Zulu Workstation",
            hostname: "10.0.0.10",
            port: 5900,
            sshTunnelHostID: nil,
            viewOnly: false
        )
        let alpha = VNCSavedConnection(
            label: "alpha-box",
            hostname: "127.0.0.1",
            port: 5901,
            sshTunnelHostID: tunnelHostID,
            viewOnly: true
        )
        let beta = VNCSavedConnection(
            label: "",
            hostname: "beta.ts.net",
            port: 5902
        )

        VNCSavedConnectionStore.upsert(zulu, defaults: defaults)
        VNCSavedConnectionStore.upsert(alpha, defaults: defaults)
        VNCSavedConnectionStore.upsert(beta, defaults: defaults)

        let loaded = VNCSavedConnectionStore.loadAll(defaults: defaults)
        XCTAssertEqual(loaded.map(\.id), [alpha.id, beta.id, zulu.id])
        XCTAssertEqual(loaded[0].sshTunnelHostID, tunnelHostID)
        XCTAssertTrue(loaded[0].viewOnly)
        XCTAssertNil(loaded[2].sshTunnelHostID)

        // Update existing entry in place without creating duplicates.
        var updatedZulu = zulu
        updatedZulu.label = "AAA First Desktop"
        updatedZulu.port = 5910
        updatedZulu.viewOnly = true
        VNCSavedConnectionStore.upsert(updatedZulu, defaults: defaults)

        let afterUpdate = VNCSavedConnectionStore.loadAll(defaults: defaults)
        XCTAssertEqual(afterUpdate.count, 3)
        XCTAssertEqual(afterUpdate.map(\.id), [zulu.id, alpha.id, beta.id])
        XCTAssertEqual(afterUpdate[0].port, 5910)
        XCTAssertTrue(afterUpdate[0].viewOnly)

        // Deleting an unknown ID is a safe no-op.
        VNCSavedConnectionStore.delete(id: UUID(), defaults: defaults)
        XCTAssertEqual(VNCSavedConnectionStore.loadAll(defaults: defaults).count, 3)

        // Delete one by one and verify cleanup when empty.
        VNCSavedConnectionStore.delete(id: alpha.id, defaults: defaults)
        XCTAssertEqual(VNCSavedConnectionStore.loadAll(defaults: defaults).map(\.id), [zulu.id, beta.id])

        VNCSavedConnectionStore.delete(id: zulu.id, defaults: defaults)
        VNCSavedConnectionStore.delete(id: beta.id, defaults: defaults)
        XCTAssertEqual(VNCSavedConnectionStore.loadAll(defaults: defaults), [])
        XCTAssertNil(defaults.data(forKey: VNCSavedConnectionStore.storageKey))
    }

    func testCorruptJSONFallback() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        defaults.set(Data("not-valid-json{".utf8), forKey: VNCSavedConnectionStore.storageKey)
        XCTAssertEqual(VNCSavedConnectionStore.loadAll(defaults: defaults), [])

        defaults.set(Data("{\"wrong\":\"shape\"}".utf8), forKey: VNCSavedConnectionStore.storageKey)
        XCTAssertEqual(VNCSavedConnectionStore.loadAll(defaults: defaults), [])

        // Upserting after corrupt data overwrites cleanly.
        let valid = VNCSavedConnection(label: "Studio", hostname: "192.168.1.9", port: 5900, username: "keith")
        VNCSavedConnectionStore.upsert(valid, defaults: defaults)
        XCTAssertEqual(VNCSavedConnectionStore.loadAll(defaults: defaults), [valid])
        XCTAssertEqual(VNCSavedConnectionStore.loadAll(defaults: defaults).first?.username, "keith")
    }

    func testLegacyJSONWithoutUsernameDecodesCleanly() throws {
        let legacyJSON = #"{"label":"Mac Mini","hostname":"192.168.1.50","port":5900,"viewOnly":false}"#
        let decoded = try JSONDecoder().decode(VNCSavedConnection.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.label, "Mac Mini")
        XCTAssertEqual(decoded.hostname, "192.168.1.50")
        XCTAssertEqual(decoded.port, 5900)
        XCTAssertEqual(decoded.username, "")
    }
}
