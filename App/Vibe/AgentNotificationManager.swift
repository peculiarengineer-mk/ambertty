import Foundation
import os
import SwiftUI
import UIKit
import UserNotifications
import Store

extension Notification.Name {
    static let termFocusAgentSession = Notification.Name("TermAppFocusAgentSession")
    static let termAgentNotificationAction = Notification.Name("TermAppAgentNotificationAction")
}

/// Interactive action triggered directly from an iOS/macOS local notification banner.
struct AgentNotificationAction: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case approve
        case reply(String)
    }

    nonisolated static let unresolvedHostID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    let hostID: UUID
    let sessionName: String
    let sessionID: UUID?
    let kind: Kind

    nonisolated init(
        hostID: UUID = Self.unresolvedHostID,
        sessionName: String = "",
        sessionID: UUID? = nil,
        kind: Kind
    ) {
        self.hostID = hostID
        self.sessionName = sessionName
        self.sessionID = sessionID
        self.kind = kind
    }

    nonisolated var hasHostSessionTarget: Bool {
        hostID != Self.unresolvedHostID && !sessionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Dedicated non-isolated delegate proxy so UserNotifications callbacks on background queues
/// never hit Swift 6 `@MainActor` / `async` ObjC bridging thunk executor checks.
private final class NotificationCenterDelegateProxy: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.identifier.hasPrefix(AgentNotificationManager.requestIdentifierPrefix) {
            completionHandler([.banner, .sound])
        } else {
            completionHandler([])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let userText = (response as? UNTextInputNotificationResponse)?.userText
        if let action = AgentNotificationManager.parseAction(
            actionIdentifier: response.actionIdentifier,
            userInfo: userInfo,
            userText: userText
        ) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AgentNotificationManager.shared.handleNotificationAction(action)
                }
            }
            completionHandler()
            return
        }

        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let tapTarget = AgentNotificationManager.parseDefaultTap(userInfo: userInfo) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AgentNotificationManager.shared.applyDefaultNotificationTap(tapTarget)
                }
            }
        }
        completionHandler()
    }
}

/// Manages local notifications and haptics when AI coding agents wait for approval or finish responding.
@MainActor
final class AgentNotificationManager {
    struct DispatchedNotification: Equatable, Sendable {
        let sessionTitle: String
        let agentName: String
        let state: AgentActivityState
        let title: String
        let subtitle: String?
        let body: String
        let isActiveVisibleTab: Bool
        let sessionID: UUID?
        let hostID: UUID?
        let sessionName: String?
        let categoryIdentifier: String?
    }

    static let shared = AgentNotificationManager()
    static let notificationsEnabledKey = "agents.notificationsEnabled"
    nonisolated static let requestIdentifierPrefix = "termapp.agent."
    nonisolated static let sessionIDKey = "sessionID"
    nonisolated static let hostIDKey = "hostID"
    nonisolated static let sessionNameKey = "sessionName"
    nonisolated static let agentSlugKey = "agentSlug"
    nonisolated static let actionPayloadKey = "agentNotificationAction"
    nonisolated static let needsInputCategoryIdentifier = "AGENT_NEEDS_INPUT"
    nonisolated static let approveActionIdentifier = "AGENT_APPROVE_ACTION"
    nonisolated static let quickReplyActionIdentifier = "AGENT_QUICK_REPLY_ACTION"
    private static let logger = Logger(subsystem: "com.peculiarengineer.termapp", category: "notifications")

    private let delegateProxy = NotificationCenterDelegateProxy()
    private let notificationCenter: NotificationCenter
    private let defaults: UserDefaults
    private let deliveryHandler: (@MainActor (DispatchedNotification) -> Void)?
    private var isDelegateConfigured = false
    private var isRequestingAuthorization = false
    private(set) var pendingFocusSessionID: UUID?
    private(set) var pendingNotificationActions: [AgentNotificationAction] = []
    /// Optional provider queried to hold banner actions while App Lock is active until unlock completes.
    var isAppLockedProvider: (@MainActor () -> Bool)?

    private var isCurrentlyLocked: Bool {
        isAppLockedProvider?() ?? false
    }

    var isEnabled: Bool {
        defaults.object(forKey: Self.notificationsEnabledKey) as? Bool ?? true
    }

    init(
        notificationCenter: NotificationCenter = .default,
        defaults: UserDefaults = .standard,
        deliveryHandler: (@MainActor (DispatchedNotification) -> Void)? = nil
    ) {
        self.notificationCenter = notificationCenter
        self.defaults = defaults
        self.deliveryHandler = deliveryHandler
    }

    nonisolated static func makeNeedsInputCategory() -> UNNotificationCategory {
        let approveAction = UNNotificationAction(
            identifier: approveActionIdentifier,
            title: "Approve",
            options: [.authenticationRequired]
        )
        let quickReplyAction = UNTextInputNotificationAction(
            identifier: quickReplyActionIdentifier,
            title: "Reply",
            options: [.authenticationRequired],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Message agent…"
        )
        return UNNotificationCategory(
            identifier: needsInputCategoryIdentifier,
            actions: [approveAction, quickReplyAction],
            intentIdentifiers: [],
            options: []
        )
    }

    nonisolated static func parseAction(
        actionIdentifier: String,
        userInfo: [AnyHashable: Any],
        userText: String? = nil
    ) -> AgentNotificationAction? {
        let resolvedHostID: UUID? = {
            if let uuid = userInfo[hostIDKey] as? UUID, uuid != AgentNotificationAction.unresolvedHostID {
                return uuid
            }
            if let raw = userInfo[hostIDKey] as? String,
               let uuid = UUID(uuidString: raw),
               uuid != AgentNotificationAction.unresolvedHostID {
                return uuid
            }
            return nil
        }()

        let resolvedSessionName: String? = {
            guard let raw = userInfo[sessionNameKey] as? String else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }()

        let resolvedSessionID: UUID? = {
            if let uuid = userInfo[sessionIDKey] as? UUID {
                return uuid
            }
            if let raw = userInfo[sessionIDKey] as? String {
                return UUID(uuidString: raw)
            }
            return nil
        }()

        let hasHostTarget = resolvedHostID != nil && resolvedSessionName != nil
        let hasSessionTarget = resolvedSessionID != nil
        guard hasHostTarget || hasSessionTarget else {
            return nil
        }

        let targetHostID = hasHostTarget ? (resolvedHostID ?? AgentNotificationAction.unresolvedHostID) : AgentNotificationAction.unresolvedHostID
        let targetSessionName = hasHostTarget ? (resolvedSessionName ?? "") : ""

        switch actionIdentifier {
        case approveActionIdentifier:
            return AgentNotificationAction(
                hostID: targetHostID,
                sessionName: targetSessionName,
                sessionID: resolvedSessionID,
                kind: .approve
            )
        case quickReplyActionIdentifier:
            let trimmedReply = (userText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedReply.isEmpty else { return nil }
            return AgentNotificationAction(
                hostID: targetHostID,
                sessionName: targetSessionName,
                sessionID: resolvedSessionID,
                kind: .reply(trimmedReply)
            )
        default:
            return nil
        }
    }

    func configureDelegate() {
        guard !isDelegateConfigured else { return }
        isDelegateConfigured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = delegateProxy
        center.setNotificationCategories([Self.makeNeedsInputCategory()])
    }

    /// Requests local notification authorization once if `notificationsEnabled` is on and permission is undetermined.
    func requestAuthorizationIfNeeded() {
        guard isEnabled, !isRequestingAuthorization, deliveryHandler == nil else { return }
        configureDelegate()
        isRequestingAuthorization = true

        Task { @MainActor [weak self] in
            defer { self?.isRequestingAuthorization = false }
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard let self, self.isEnabled, settings.authorizationStatus == .notDetermined else { return }
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            } catch {
                Self.logger.error("Notification authorization request failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Fires haptics when active/visible and schedules a local notification when backgrounded or on another tab.
    func notifyIfNeeded(
        sessionTitle: String,
        agentName: String,
        state: AgentActivityState,
        isActiveVisibleTab: Bool,
        sessionID: UUID? = nil,
        hostID: UUID? = nil,
        sessionName: String? = nil,
        agentSlug: String? = nil
    ) {
        guard isEnabled else { return }

        let resolvedAgent = agentName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "AI Agent" : agentName
        let payload: (title: String, subtitle: String?, body: String, haptic: UINotificationFeedbackGenerator.FeedbackType, suffix: String, categoryIdentifier: String?)?

        switch state {
        case .waitingForApproval(let prompt):
            let cleanPrompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let body = cleanPrompt.isEmpty ? "Waiting for your approval to continue." : cleanPrompt
            payload = (
                title: "\(resolvedAgent) Needs Approval",
                subtitle: sessionTitle == resolvedAgent ? nil : sessionTitle,
                body: body,
                haptic: .warning,
                suffix: "waiting",
                categoryIdentifier: Self.needsInputCategoryIdentifier
            )
        case .completed:
            payload = (
                title: "\(resolvedAgent) Finished",
                subtitle: sessionTitle == resolvedAgent ? nil : sessionTitle,
                body: "Ready for your next prompt.",
                haptic: .success,
                suffix: "completed",
                categoryIdentifier: nil
            )
        case .idle, .running:
            payload = nil
        }

        guard let payload else { return }

        if let deliveryHandler {
            deliveryHandler(
                DispatchedNotification(
                    sessionTitle: sessionTitle,
                    agentName: resolvedAgent,
                    state: state,
                    title: payload.title,
                    subtitle: payload.subtitle,
                    body: payload.body,
                    isActiveVisibleTab: isActiveVisibleTab,
                    sessionID: sessionID,
                    hostID: hostID,
                    sessionName: sessionName,
                    categoryIdentifier: payload.categoryIdentifier
                )
            )
            return
        }

        let isAppActive = UIApplication.shared.applicationState == .active
        if isAppActive {
            AppHaptics.notify(payload.haptic)
        }
        if isAppActive && isActiveVisibleTab {
            return
        }

        configureDelegate()
        let idToken = sessionID?.uuidString ?? sessionName ?? UUID().uuidString
        let requestID = "\(Self.requestIdentifierPrefix)\(idToken).\(payload.suffix)"
        let sessionIDString = sessionID?.uuidString
        let hostIDString = hostID?.uuidString
        let resolvedSessionName = sessionName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAgentSlug = agentSlug?.trimmingCharacters(in: .whitespacesAndNewlines)

        Task { @MainActor [weak self] in
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard let self,
                  self.isEnabled,
                  settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional
                    || settings.authorizationStatus == .ephemeral else {
                return
            }

            let content = UNMutableNotificationContent()
            content.title = payload.title
            if let subtitle = payload.subtitle {
                content.subtitle = subtitle
            }
            content.body = payload.body
            content.sound = .default
            if let categoryIdentifier = payload.categoryIdentifier {
                content.categoryIdentifier = categoryIdentifier
            }
            var userInfo: [String: Any] = [:]
            if let sessionIDString {
                userInfo[Self.sessionIDKey] = sessionIDString
                content.threadIdentifier = sessionIDString
            }
            if let hostIDString {
                userInfo[Self.hostIDKey] = hostIDString
            }
            if let resolvedSessionName, !resolvedSessionName.isEmpty {
                userInfo[Self.sessionNameKey] = resolvedSessionName
                if content.threadIdentifier.isEmpty {
                    content.threadIdentifier = "\(hostIDString ?? "host")::\(resolvedSessionName)"
                }
            }
            if let resolvedAgentSlug, !resolvedAgentSlug.isEmpty {
                userInfo[Self.agentSlugKey] = resolvedAgentSlug
            }
            if !userInfo.isEmpty {
                content.userInfo = userInfo
            }

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.2, repeats: false)
            let request = UNNotificationRequest(identifier: requestID, content: content, trigger: trigger)
            do {
                try await center.add(request)
            } catch {
                Self.logger.error("Failed to schedule agent notification \(requestID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Fires a local notification/haptic for an actionable inbox transition detected during background polling.
    func notifyInboxTransition(_ transition: AgentInboxTransition) {
        let item = transition.item
        let state: AgentActivityState
        switch transition.kind {
        case .becameBlocked:
            state = .waitingForApproval(prompt: item.blockedPrompt ?? item.effectivePreviewLines.last)
        case .becameDone:
            state = .completed
        }
        notifyIfNeeded(
            sessionTitle: item.displayTitle,
            agentName: item.agentName,
            state: state,
            isActiveVisibleTab: false,
            sessionID: item.liveSessionID,
            hostID: item.hostID,
            sessionName: item.sessionName,
            agentSlug: item.agentSlug
        )
    }

    /// Records and broadcasts an interactive notification action (Approve / Quick-Reply) from a banner.
    /// When App Lock is currently engaged (`isAppLockedProvider?() == true`), holds the action in
    /// `pendingNotificationActions` without broadcasting until the user unlocks the app.
    func handleNotificationAction(_ action: AgentNotificationAction) {
        pendingNotificationActions.append(action)
        guard !isCurrentlyLocked else { return }
        notificationCenter.post(
            name: .termAgentNotificationAction,
            object: nil,
            userInfo: [Self.actionPayloadKey: action]
        )
    }

    /// Atomically pops and returns all queued notification actions when unlocked, ensuring each action
    /// executes at most once across `RootView` and `AgentsDashboardView`.
    func drainPendingActions() -> [AgentNotificationAction] {
        guard !isCurrentlyLocked else { return [] }
        defer { pendingNotificationActions.removeAll() }
        return pendingNotificationActions
    }

    /// Returns and clears queued host+session notification actions when unlocked (preserving any
    /// `sessionID`-only actions for `RootView.drainPendingActions()`).
    func consumePendingNotificationActions() -> [AgentNotificationAction] {
        guard !isCurrentlyLocked else { return [] }
        let matching = pendingNotificationActions.filter(\.hasHostSessionTarget)
        pendingNotificationActions.removeAll(where: \.hasHostSessionTarget)
        return matching
    }

    enum DefaultTapTarget: Equatable, Sendable {
        case launchAgent(hostID: UUID, agentSlug: String?, sessionName: String)
        case focusSession(sessionID: UUID)
    }

    nonisolated static func parseDefaultTap(userInfo: [AnyHashable: Any]) -> DefaultTapTarget? {
        let resolvedHostID: UUID? = {
            if let uuid = userInfo[hostIDKey] as? UUID, uuid != AgentNotificationAction.unresolvedHostID {
                return uuid
            }
            if let raw = userInfo[hostIDKey] as? String,
               let uuid = UUID(uuidString: raw),
               uuid != AgentNotificationAction.unresolvedHostID {
                return uuid
            }
            return nil
        }()

        let resolvedSessionName: String? = {
            guard let raw = userInfo[sessionNameKey] as? String else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }()

        let resolvedAgentSlug: String? = {
            guard let raw = userInfo[agentSlugKey] as? String else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }()

        if let hostID = resolvedHostID, let sessionName = resolvedSessionName {
            return .launchAgent(
                hostID: hostID,
                agentSlug: resolvedAgentSlug,
                sessionName: sessionName
            )
        }

        let resolvedSessionID: UUID? = {
            if let uuid = userInfo[sessionIDKey] as? UUID {
                return uuid
            }
            if let raw = userInfo[sessionIDKey] as? String {
                return UUID(uuidString: raw)
            }
            return nil
        }()

        if let sessionID = resolvedSessionID {
            return .focusSession(sessionID: sessionID)
        }
        return nil
    }

    /// Routes a default notification body tap (`UNNotificationDefaultActionIdentifier`) either to
    /// `DeepLinkRouter` when `(hostID, sessionName)` metadata is present (detached / inbox agents)
    /// or to `handleNotificationTap(sessionID:)` for live-session-only notifications.
    func handleDefaultNotificationTap(
        userInfo: [AnyHashable: Any],
        router: DeepLinkRouter = .shared
    ) {
        guard let target = Self.parseDefaultTap(userInfo: userInfo) else { return }
        applyDefaultNotificationTap(target, router: router)
    }

    func applyDefaultNotificationTap(
        _ target: DefaultTapTarget,
        router: DeepLinkRouter = .shared
    ) {
        switch target {
        case .launchAgent(let hostID, let agentSlug, let sessionName):
            router.enqueue(
                .launchAgent(
                    hostID: hostID,
                    agentSlug: agentSlug,
                    sessionName: sessionName
                )
            )
        case .focusSession(let sessionID):
            handleNotificationTap(sessionID: sessionID)
        }
    }

    /// Records a tapped notification's session ID for deferred focus (e.g. while locked or launching)
    /// and notifies any mounted `SessionTabsView`.
    func handleNotificationTap(sessionID: UUID) {
        pendingFocusSessionID = sessionID
        notificationCenter.post(
            name: .termFocusAgentSession,
            object: nil,
            userInfo: [Self.sessionIDKey: sessionID]
        )
    }

    /// Returns and clears any pending session focus request from a notification tap.
    func consumePendingFocusSessionID() -> UUID? {
        defer { pendingFocusSessionID = nil }
        return pendingFocusSessionID
    }
}

/// Compact live AI agent state indicator rendered on tab chips, session rows, and the ActiveSessionPill.
struct AgentActivityBadge: View {
    let state: AgentActivityState
    var showLabel: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    private static let runningCyan = Color(red: 0x64 / 255.0, green: 0xD2 / 255.0, blue: 0xFF / 255.0)

    var body: some View {
        switch state {
        case .idle:
            EmptyView()

        case .running:
            HStack(spacing: 4) {
                Circle()
                    .fill(Self.runningCyan)
                    .frame(width: 7, height: 7)
                    .scaleEffect(isPulsing ? 1.25 : 0.9)
                    .opacity(isPulsing ? 0.55 : 1.0)
                    .shadow(color: Self.runningCyan.opacity(0.65), radius: 3)

                if showLabel {
                    Text("Running")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Self.runningCyan)
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
            .onDisappear {
                isPulsing = false
            }
            .accessibilityLabel("Agent running")

        case .waitingForApproval:
            HStack(spacing: 3) {
                Image(systemName: "bell.fill")
                    .font(.system(size: showLabel ? 10 : 11, weight: .bold))
                if showLabel {
                    Text("Approval")
                        .font(.caption2.weight(.semibold))
                }
            }
            .foregroundStyle(AgentVisuals.appleProAmber)
            .padding(.horizontal, showLabel ? 6 : 0)
            .padding(.vertical, showLabel ? 2 : 0)
            .background(
                showLabel ? AgentVisuals.appleProAmber.opacity(0.16) : Color.clear,
                in: Capsule()
            )
            .accessibilityLabel("Agent waiting for approval")

        case .completed:
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: showLabel ? 10 : 11, weight: .bold))
                if showLabel {
                    Text("Done")
                        .font(.caption2.weight(.semibold))
                }
            }
            .foregroundStyle(AgentVisuals.activeGreen)
            .padding(.horizontal, showLabel ? 6 : 0)
            .padding(.vertical, showLabel ? 2 : 0)
            .background(
                showLabel ? AgentVisuals.activeGreen.opacity(0.16) : Color.clear,
                in: Capsule()
            )
            .accessibilityLabel("Agent finished")
        }
    }
}
