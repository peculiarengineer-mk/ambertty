import Foundation
import XCTest
@testable import TermApp

@MainActor
final class AppReviewPrompterTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "AppReviewPrompterTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    // MARK: - Pure Eligibility Predicate

    func testShouldRequestReviewThreshold() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        XCTAssertFalse(
            AppReviewPrompter.shouldRequestReview(
                completedCount: 0,
                currentVersion: "1.0.0",
                lastPromptedVersion: nil,
                lastPromptedAt: nil,
                now: now
            )
        )
        XCTAssertFalse(
            AppReviewPrompter.shouldRequestReview(
                completedCount: 1,
                currentVersion: "1.0.0",
                lastPromptedVersion: nil,
                lastPromptedAt: nil,
                now: now
            )
        )
        XCTAssertFalse(
            AppReviewPrompter.shouldRequestReview(
                completedCount: 2,
                currentVersion: "1.0.0",
                lastPromptedVersion: nil,
                lastPromptedAt: nil,
                now: now
            )
        )
        XCTAssertTrue(
            AppReviewPrompter.shouldRequestReview(
                completedCount: 3,
                currentVersion: "1.0.0",
                lastPromptedVersion: nil,
                lastPromptedAt: nil,
                now: now
            )
        )
        XCTAssertTrue(
            AppReviewPrompter.shouldRequestReview(
                completedCount: 10,
                currentVersion: "1.0.0",
                lastPromptedVersion: nil,
                lastPromptedAt: nil,
                now: now
            )
        )
    }

    func testShouldRequestReviewSuppressesSameVersionEvenAfterCooldown() {
        let firstPrompt = Date(timeIntervalSince1970: 1_750_000_000)
        let after120Days = firstPrompt.addingTimeInterval(120 * 24 * 60 * 60)

        XCTAssertFalse(
            AppReviewPrompter.shouldRequestReview(
                completedCount: 15,
                currentVersion: "1.2.0",
                lastPromptedVersion: "1.2.0",
                lastPromptedAt: firstPrompt,
                now: after120Days
            )
        )
    }

    func testShouldRequestReviewEnforces90DayCooldown() {
        let firstPrompt = Date(timeIntervalSince1970: 1_750_000_000)
        let ninetyDays: TimeInterval = 90 * 24 * 60 * 60

        // 0 days, 30 days, and 1 second before 90 days must all be suppressed even on a new version.
        for elapsed: TimeInterval in [0, 30 * 24 * 60 * 60, ninetyDays - 1] {
            XCTAssertFalse(
                AppReviewPrompter.shouldRequestReview(
                    completedCount: 5,
                    currentVersion: "1.3.0",
                    lastPromptedVersion: "1.2.0",
                    lastPromptedAt: firstPrompt,
                    now: firstPrompt.addingTimeInterval(elapsed)
                ),
                "Expected suppression at elapsed=\(elapsed)s"
            )
        }

        // At exactly 90 days and beyond on a new version, re-eligibility is granted.
        XCTAssertTrue(
            AppReviewPrompter.shouldRequestReview(
                completedCount: 5,
                currentVersion: "1.3.0",
                lastPromptedVersion: "1.2.0",
                lastPromptedAt: firstPrompt,
                now: firstPrompt.addingTimeInterval(ninetyDays)
            )
        )
        XCTAssertTrue(
            AppReviewPrompter.shouldRequestReview(
                completedCount: 5,
                currentVersion: "1.3.0",
                lastPromptedVersion: "1.2.0",
                lastPromptedAt: firstPrompt,
                now: firstPrompt.addingTimeInterval(ninetyDays + 86_400)
            )
        )
    }

    // MARK: - Stateful Recording & UserDefaults Persistence

    func testRecordSuccessfulSessionEndToEndLifecycle() {
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)
        var promptCount = 0
        let requestReview = { promptCount += 1 }

        // Sessions 1 and 2: below threshold.
        AppReviewPrompter.recordSuccessfulSession(
            defaults: defaults,
            currentVersion: "1.0.0",
            now: t0,
            requestReview: requestReview
        )
        XCTAssertEqual(defaults.integer(forKey: AppReviewPrompter.completedSessionCountKey), 1)
        XCTAssertEqual(promptCount, 0)

        AppReviewPrompter.recordSuccessfulSession(
            defaults: defaults,
            currentVersion: "1.0.0",
            now: t0.addingTimeInterval(60),
            requestReview: requestReview
        )
        XCTAssertEqual(defaults.integer(forKey: AppReviewPrompter.completedSessionCountKey), 2)
        XCTAssertEqual(promptCount, 0)
        XCTAssertNil(defaults.string(forKey: AppReviewPrompter.lastPromptedVersionKey))

        // Session 3: crosses threshold -> prompts and records version + timestamp.
        let tPrompt1 = t0.addingTimeInterval(120)
        AppReviewPrompter.recordSuccessfulSession(
            defaults: defaults,
            currentVersion: "1.0.0",
            now: tPrompt1,
            requestReview: requestReview
        )
        XCTAssertEqual(defaults.integer(forKey: AppReviewPrompter.completedSessionCountKey), 3)
        XCTAssertEqual(promptCount, 1)
        XCTAssertEqual(defaults.string(forKey: AppReviewPrompter.lastPromptedVersionKey), "1.0.0")
        XCTAssertEqual(defaults.object(forKey: AppReviewPrompter.lastPromptedAtKey) as? Date, tPrompt1)

        // Session 4 on same version after 100 days: suppressed by same-version guard.
        let tAfter100Days = tPrompt1.addingTimeInterval(100 * 24 * 60 * 60)
        AppReviewPrompter.recordSuccessfulSession(
            defaults: defaults,
            currentVersion: "1.0.0",
            now: tAfter100Days,
            requestReview: requestReview
        )
        XCTAssertEqual(defaults.integer(forKey: AppReviewPrompter.completedSessionCountKey), 4)
        XCTAssertEqual(promptCount, 1)

        // Session 5 on next version BEFORE 90 days: suppressed by cooldown.
        let tAfter45Days = tPrompt1.addingTimeInterval(45 * 24 * 60 * 60)
        AppReviewPrompter.recordSuccessfulSession(
            defaults: defaults,
            currentVersion: "1.1.0",
            now: tAfter45Days,
            requestReview: requestReview
        )
        XCTAssertEqual(defaults.integer(forKey: AppReviewPrompter.completedSessionCountKey), 5)
        XCTAssertEqual(promptCount, 1)
        XCTAssertEqual(defaults.string(forKey: AppReviewPrompter.lastPromptedVersionKey), "1.0.0")

        // Session 6 on next version AT 90 days: re-eligible -> prompts again and updates metadata.
        let tAfter90Days = tPrompt1.addingTimeInterval(90 * 24 * 60 * 60)
        AppReviewPrompter.recordSuccessfulSession(
            defaults: defaults,
            currentVersion: "1.1.0",
            now: tAfter90Days,
            requestReview: requestReview
        )
        XCTAssertEqual(defaults.integer(forKey: AppReviewPrompter.completedSessionCountKey), 6)
        XCTAssertEqual(promptCount, 2)
        XCTAssertEqual(defaults.string(forKey: AppReviewPrompter.lastPromptedVersionKey), "1.1.0")
        XCTAssertEqual(defaults.object(forKey: AppReviewPrompter.lastPromptedAtKey) as? Date, tAfter90Days)
    }
}
