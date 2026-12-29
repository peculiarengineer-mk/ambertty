import SwiftUI
import SwiftData
import TermUI
import UIKit

extension Notification.Name {
    static let termFindInScrollback = Notification.Name("termapp.findInScrollback")
    static let termClearTerminal = Notification.Name("termapp.clearTerminal")
}

@main
struct TermApp: App {
    private let container = AppContainer.make() // wiring: T3
    private let sync: SyncCoordinator // wiring: T10

    init() {
        AgentNotificationManager.shared.configureDelegate()
        AgentLiveActivityManager.shared.endStaleActivities(keeping: [])
        let coordinator = SyncCoordinator(modelContainer: container) // wiring: T10
        sync = coordinator // wiring: T10
        Task { await coordinator.start() } // wiring: T10
    }

    @State private var sessions = SessionManager() // wiring: T8
    @State private var appLock = AppLockManager()
    @State private var proStore = ProStore()

    private var activeWindowScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    private func postToActiveScene(_ name: Notification.Name) {
        guard !appLock.isLocked else { return }
        NotificationCenter.default.post(name: name, object: activeWindowScene)
    }

    private func openQuickSwitcher() {
        guard !appLock.isLocked else { return }
        NotificationCenter.default.post(name: .termOpenQuickSwitcher, object: nil)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .onAppear { ReconnectCoordinator.startShared(manager: sessions, container: container) } // wiring: T9
        }
        #if targetEnvironment(macCatalyst)
        .defaultSize(width: 1280, height: 840)
        #endif
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Tab") {
                    postToActiveScene(.termNewTab)
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("Quick Switcher") {
                    openQuickSwitcher()
                }
                .keyboardShortcut("k", modifiers: .command)
            }

            CommandGroup(replacing: .saveItem) {
                Button("Close Tab") {
                    postToActiveScene(.termCloseTab)
                }
                .keyboardShortcut("w", modifiers: .command)
            }

            CommandMenu("Terminal") {
                Button("Find in Scrollback") {
                    postToActiveScene(.termFindInScrollback)
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Clear Terminal") {
                    postToActiveScene(.termClearTerminal)
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            }
        }
        .modelContainer(container) // wiring: T3
        .environment(sessions) // wiring: T8
        .environment(appLock)
        .environment(proStore)

        WindowGroup(id: SessionSceneView.windowGroupID, for: UUID.self) { $id in // wiring: T8
            SessionSceneView(id: id) // wiring: T8
                .environment(sessions) // wiring: T8
                .environment(appLock)
                .environment(proStore)
        } // wiring: T8
        .modelContainer(container) // wiring: T8
    }
}
