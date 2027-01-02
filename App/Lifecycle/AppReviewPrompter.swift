import Foundation
import StoreKit
import UIKit

/// Respectfully schedules App Store review prompts after completed sessions without interrupting active work.
@MainActor
enum AppReviewPrompter {
    static let completedSessionCountKey = "AppReviewPrompter.completedSessionCount"
    static let lastPromptedVersionKey = "AppReviewPrompter.lastPromptedVersion"
    static let lastPromptedAtKey = "AppReviewPrompter.lastPromptedAt"

    static let minimumCompletedSessions = 3
    static let cooldownInterval: TimeInterval = 90 * 24 * 60 * 60

    /// Returns the app's marketing version (`CFBundleShortVersionString`).
    nonisolated static func currentAppVersion(bundle: Bundle = .main) -> String {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Evaluates whether an App Store review prompt is eligible right now.
    ///
    /// Eligible only when:
    /// - At least 3 sessions have completed (`completedCount >= 3`)
    /// - The user has not already been prompted on `currentVersion`
    /// - Either they have never been prompted or at least 90 days have elapsed since `lastPromptedAt`
    static func shouldRequestReview(
        completedCount: Int,
        currentVersion: String,
        lastPromptedVersion: String?,
        lastPromptedAt: Date?,
        now: Date = Date()
    ) -> Bool {
        guard completedCount >= minimumCompletedSessions else {
            return false
        }
        guard lastPromptedVersion != currentVersion else {
            return false
        }
        if let lastPromptedAt, now.timeIntervalSince(lastPromptedAt) < cooldownInterval {
            return false
        }
        return true
    }

    /// Records a completed session and requests an App Store review if all eligibility gates pass.
    static func recordSuccessfulSession(
        defaults: UserDefaults = .standard,
        currentVersion: String = currentAppVersion(),
        now: Date = Date(),
        requestReview: (() -> Void)? = nil
    ) {
        let updatedCount = defaults.integer(forKey: completedSessionCountKey) + 1
        defaults.set(updatedCount, forKey: completedSessionCountKey)

        let lastVersion = defaults.string(forKey: lastPromptedVersionKey)
        let lastPromptedAt = defaults.object(forKey: lastPromptedAtKey) as? Date

        guard shouldRequestReview(
            completedCount: updatedCount,
            currentVersion: currentVersion,
            lastPromptedVersion: lastVersion,
            lastPromptedAt: lastPromptedAt,
            now: now
        ) else {
            return
        }

        defaults.set(currentVersion, forKey: lastPromptedVersionKey)
        defaults.set(now, forKey: lastPromptedAtKey)

        if let requestReview {
            requestReview()
        } else {
            requestSystemReview()
        }
    }

    private static func requestSystemReview() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
        else {
            return
        }
        AppStore.requestReview(in: scene)
    }
}
