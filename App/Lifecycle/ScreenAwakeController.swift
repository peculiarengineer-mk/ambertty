import Foundation
import UIKit

/// Pure decision policy for whether AmberTTY should prevent the display from sleeping.
enum ScreenAwakePolicy: Sendable {
    static func shouldKeepAwake(
        isEnabled: Bool,
        isSceneActive: Bool,
        isAppLocked: Bool,
        hasActiveWork: Bool = true
    ) -> Bool {
        isEnabled && isSceneActive && !isAppLocked && hasActiveWork
    }
}

/// Manages the idle timer (iOS / iPadOS) and display/system sleep assertion (Mac Catalyst)
/// so the screen stays awake while AmberTTY is actively in use.
@MainActor
final class ScreenAwakeController {
    private(set) var isAwakeActive = false
    private nonisolated(unsafe) var isAwakeActiveForDeinit = false
    #if targetEnvironment(macCatalyst)
    private nonisolated(unsafe) var sleepAssertion: NSObjectProtocol?
    #endif

    deinit {
        #if targetEnvironment(macCatalyst)
        if let token = sleepAssertion {
            ProcessInfo.processInfo.endActivity(token)
        }
        #endif
        if isAwakeActiveForDeinit {
            Task { @MainActor in
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    func update(
        isEnabled: Bool,
        isSceneActive: Bool,
        isAppLocked: Bool,
        hasActiveWork: Bool = true
    ) {
        let active = ScreenAwakePolicy.shouldKeepAwake(
            isEnabled: isEnabled,
            isSceneActive: isSceneActive,
            isAppLocked: isAppLocked,
            hasActiveWork: hasActiveWork
        )
        UIApplication.shared.isIdleTimerDisabled = active

        #if targetEnvironment(macCatalyst)
        if active, sleepAssertion == nil {
            sleepAssertion = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
                reason: "AmberTTY active session"
            )
        } else if !active, let token = sleepAssertion {
            ProcessInfo.processInfo.endActivity(token)
            sleepAssertion = nil
        }
        #endif

        isAwakeActive = active
        isAwakeActiveForDeinit = active
    }

    func disable() {
        update(isEnabled: false, isSceneActive: false, isAppLocked: false, hasActiveWork: false)
    }
}
