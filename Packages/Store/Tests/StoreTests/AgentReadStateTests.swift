import Foundation
import Store
import XCTest

final class AgentReadStateTests: XCTestCase {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "com.peculiarengineer.termapp.tests.readstate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    // MARK: - Backwards-Compatible Codable Persistence

    func testCachedAISessionDecodesLegacyPayloadWithoutReadStateFields() throws {
        let hostID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

        // Legacy JSON missing `acknowledgedAt` and `lastPreviewHash`
        let encoder = JSONEncoder()
        let dateData = try encoder.encode(timestamp)
        let dateJSON = String(decoding: dateData, as: UTF8.self)
        let legacyJSON = """
        {
          "hostID": "\(hostID.uuidString)",
          "hostLabel": "mac-mini",
          "sessionName": "termapp-ai-claude-ambertty",
          "agentSlug": "claude",
          "projectSlug": "ambertty",
          "currentPath": "/Users/dev/ambertty",
          "isTermAppManaged": true,
          "detectedCommand": "claude",
          "lastSeenAt": \(dateJSON),
          "wasOpenInApp": true,
          "lastInboxStatus": "done",
          "previewSnippet": "All tests passed."
        }
        """

        let decoded = try JSONDecoder().decode(CachedAISession.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.hostID, hostID)
        XCTAssertEqual(decoded.sessionName, "termapp-ai-claude-ambertty")
        XCTAssertEqual(decoded.lastInboxStatus, .done)
        XCTAssertEqual(decoded.previewSnippet, "All tests passed.")
        XCTAssertNil(decoded.acknowledgedAt)
        XCTAssertNil(decoded.lastPreviewHash)
    }

    func testCachedAISessionRoundTripsReadStateFields() throws {
        let hostID = UUID()
        let ackDate = Date(timeIntervalSince1970: 1_700_001_234)
        let hash = AISessionCacheStore.previewHash(for: "Finished refactoring.")
        XCTAssertNotNil(hash)

        let original = CachedAISession(
            hostID: hostID,
            hostLabel: "devbox",
            sessionName: "termapp-ai-codex-api",
            agentSlug: "codex",
            projectSlug: "api",
            lastSeenAt: Date(timeIntervalSince1970: 1_700_001_000),
            lastInboxStatus: .done,
            previewSnippet: "Finished refactoring.",
            acknowledgedAt: ackDate,
            lastPreviewHash: hash
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(CachedAISession.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.acknowledgedAt, ackDate)
        XCTAssertEqual(decoded.lastPreviewHash, hash)
    }

    // MARK: - Deterministic Preview Hashing

    func testPreviewHashIsDeterministicSHA256AndNormalizesWhitespace() {
        // Known SHA-256 of "hello"
        let expectedHello = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        XCTAssertEqual(AISessionCacheStore.previewHash(for: "hello"), expectedHello)
        XCTAssertEqual(AISessionCacheStore.previewHash(for: "  hello \n\t "), expectedHello)

        // CRLF and LF produce identical hashes
        let lfHash = AISessionCacheStore.previewHash(for: "line 1\nline 2")
        let crlfHash = AISessionCacheStore.previewHash(for: "  line 1\r\nline 2\r\n")
        XCTAssertNotNil(lfHash)
        XCTAssertEqual(lfHash, crlfHash)
        XCTAssertEqual(lfHash?.count, 64)

        // Distinct snippets produce distinct hashes
        XCTAssertNotEqual(
            AISessionCacheStore.previewHash(for: "line 1\nline 2"),
            AISessionCacheStore.previewHash(for: "line 1\nline 3")
        )

        // Nil and whitespace-only snippets return nil
        XCTAssertNil(AISessionCacheStore.previewHash(for: nil))
        XCTAssertNil(AISessionCacheStore.previewHash(for: ""))
        XCTAssertNil(AISessionCacheStore.previewHash(for: "   \n\t\r\n  "))
    }

    // MARK: - markAcknowledged & replaceRemoteSessions Preservation

    func testMarkAcknowledgedPersistsHashAndTimestampForMatchingSessionOnly() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostA = UUID()
        let hostB = UUID()
        let ackDate = Date(timeIntervalSince1970: 1_700_005_000)

        let sessionA = CachedAISession(
            hostID: hostA,
            hostLabel: "Host A",
            sessionName: "termapp-ai-claude-repo",
            agentSlug: "claude",
            projectSlug: "repo",
            lastInboxStatus: .done,
            previewSnippet: "Build succeeded"
        )
        let sessionB = CachedAISession(
            hostID: hostB,
            hostLabel: "Host B",
            sessionName: "termapp-ai-claude-repo",
            agentSlug: "claude",
            projectSlug: "repo",
            lastInboxStatus: .done,
            previewSnippet: "Build succeeded"
        )

        AISessionCacheStore.upsert(sessionA, defaults: defaults)
        AISessionCacheStore.upsert(sessionB, defaults: defaults)

        AISessionCacheStore.markAcknowledged(
            hostID: hostA,
            sessionName: "termapp-ai-claude-repo",
            previewSnippet: "Build succeeded",
            at: ackDate,
            defaults: defaults
        )

        let reloaded = AISessionCacheStore.load(defaults: defaults)
        let loadedA = reloaded.first { $0.hostID == hostA }
        let loadedB = reloaded.first { $0.hostID == hostB }

        XCTAssertEqual(loadedA?.acknowledgedAt, ackDate)
        XCTAssertEqual(loadedA?.lastPreviewHash, AISessionCacheStore.previewHash(for: "Build succeeded"))
        XCTAssertNil(loadedB?.acknowledgedAt)
        XCTAssertNil(loadedB?.lastPreviewHash)

        // Calling markAcknowledged for a non-existent session is a safe no-op
        AISessionCacheStore.markAcknowledged(
            hostID: hostA,
            sessionName: "missing-session",
            previewSnippet: "noop",
            at: ackDate,
            defaults: defaults
        )
        XCTAssertEqual(AISessionCacheStore.load(defaults: defaults).count, 2)
    }

    func testReplaceRemoteSessionsPreservesReadStateForSurvivingSessions() {
        let (defaults, cleanup) = makeIsolatedDefaults()
        defer { cleanup() }

        let hostID = UUID()
        let ackDate = Date(timeIntervalSince1970: 1_700_010_000)
        let expectedHash = AISessionCacheStore.previewHash(for: "Ready for review")

        let initial = CachedAISession(
            hostID: hostID,
            hostLabel: "devbox",
            sessionName: "termapp-ai-claude-app",
            agentSlug: "claude",
            projectSlug: "app",
            lastInboxStatus: .done,
            previewSnippet: "Ready for review"
        )
        AISessionCacheStore.upsert(initial, defaults: defaults)
        AISessionCacheStore.markAcknowledged(
            hostID: hostID,
            sessionName: "termapp-ai-claude-app",
            previewSnippet: "Ready for review",
            at: ackDate,
            defaults: defaults
        )

        // Next remote scan constructs fresh CachedAISession without read-state fields
        let rescanned = CachedAISession(
            hostID: hostID,
            hostLabel: "devbox",
            sessionName: "termapp-ai-claude-app",
            agentSlug: "claude",
            projectSlug: "app",
            lastSeenAt: Date(timeIntervalSince1970: 1_700_010_060),
            lastInboxStatus: .done,
            previewSnippet: "Ready for review"
        )
        AISessionCacheStore.replaceRemoteSessions(for: hostID, with: [rescanned], defaults: defaults)

        let loaded = AISessionCacheStore.load(defaults: defaults)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].acknowledgedAt, ackDate)
        XCTAssertEqual(loaded[0].lastPreviewHash, expectedHash)
    }
}
