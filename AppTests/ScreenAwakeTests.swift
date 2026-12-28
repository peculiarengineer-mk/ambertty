import Foundation
import UIKit
import XCTest
@testable import TermApp

@MainActor
final class ScreenAwakeTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "ScreenAwakeTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        UIApplication.shared.isIdleTimerDisabled = false
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    // MARK: - Policy

    func testPolicyEnabledActiveUnlockedReturnsTrue() {
        XCTAssertTrue(
            ScreenAwakePolicy.shouldKeepAwake(
                isEnabled: true,
                isSceneActive: true,
                isAppLocked: false
            )
        )
    }

    func testPolicyDisabledReturnsFalse() {
        XCTAssertFalse(
            ScreenAwakePolicy.shouldKeepAwake(
                isEnabled: false,
                isSceneActive: true,
                isAppLocked: false
            )
        )
        XCTAssertFalse(
            ScreenAwakePolicy.shouldKeepAwake(
                isEnabled: false,
                isSceneActive: false,
                isAppLocked: false
            )
        )
        XCTAssertFalse(
            ScreenAwakePolicy.shouldKeepAwake(
                isEnabled: false,
                isSceneActive: true,
                isAppLocked: true
            )
        )
        XCTAssertFalse(
            ScreenAwakePolicy.shouldKeepAwake(
                isEnabled: false,
                isSceneActive: false,
                isAppLocked: true
            )
        )
    }

    func testPolicyInactiveOrBackgroundReturnsFalse() {
        XCTAssertFalse(
            ScreenAwakePolicy.shouldKeepAwake(
                isEnabled: true,
                isSceneActive: false,
                isAppLocked: false
            )
        )
        XCTAssertFalse(
            ScreenAwakePolicy.shouldKeepAwake(
                isEnabled: true,
                isSceneActive: false,
                isAppLocked: true
            )
        )
    }

    func testPolicyLockedReturnsFalse() {
        XCTAssertFalse(
            ScreenAwakePolicy.shouldKeepAwake(
                isEnabled: true,
                isSceneActive: true,
                isAppLocked: true
            )
        )
    }

    // MARK: - Settings Defaults

    func testDefaultKeepScreenAwakeIsTrue() {
        XCTAssertEqual(AppearanceSettings.keepScreenAwakeKey, "appearance.keepScreenAwake")
        XCTAssertTrue(AppearanceSettings.defaultKeepScreenAwake)
        XCTAssertTrue(AppearanceSettings.keepScreenAwake(defaults: defaults))

        defaults.set(false, forKey: AppearanceSettings.keepScreenAwakeKey)
        XCTAssertFalse(AppearanceSettings.keepScreenAwake(defaults: defaults))

        defaults.set(true, forKey: AppearanceSettings.keepScreenAwakeKey)
        XCTAssertTrue(AppearanceSettings.keepScreenAwake(defaults: defaults))
    }

    // MARK: - Controller State

    func testControllerUpdatesIdleTimerAndDisablesCleanly() {
        let controller = ScreenAwakeController()
        XCTAssertFalse(controller.isAwakeActive)

        controller.update(isEnabled: true, isSceneActive: true, isAppLocked: false)
        XCTAssertTrue(controller.isAwakeActive)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)

        controller.update(isEnabled: true, isSceneActive: true, isAppLocked: true)
        XCTAssertFalse(controller.isAwakeActive)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)

        controller.update(isEnabled: true, isSceneActive: true, isAppLocked: false)
        XCTAssertTrue(controller.isAwakeActive)

        controller.disable()
        XCTAssertFalse(controller.isAwakeActive)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
    }
}
