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

    let hostID: UUID
    let sessionName: String
    let kind: Kind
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

        let rawID = userInfo[AgentNotificationManager.sessionIDKey] as? String
        if let rawID, let sessionID = UUID(uuidString: rawID) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AgentNotificationManager.shared.handleNotificationTap(sessionID: sessionID)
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
            options: []
        )
        let quickReplyAction = UNTextInputNotificationAction(
            identifier: quickReplyActionIdentifier,
            title: "Reply",
            options: [],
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
            if let uuid = userInfo[hostIDKey] as? UUID {
                return uuid
            }
            if let raw = userInfo[hostIDKey] as? String {
                return UUID(uuidString: raw)
            }
            return nil
        }()

        guard let hostID = resolvedHostID,
              let rawSessionName = userInfo[sessionNameKey] as? String else {
            return nil
        }

        let sessionName = rawSessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionName.isEmpty else { return nil }

        switch actionIdentifier {
        case approveActionIdentifier:
            return AgentNotificationAction(hostID: hostID, sessionName: sessionName, kind: .approve)
        case quickReplyActionIdentifier:
            let trimmedReply = (userText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedReply.isEmpty else { return nil }
            return AgentNotificationAction(hostID: hostID, sessionName: sessionName, kind: .reply(trimmedReply))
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
        sessionName: String? = nil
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
            sessionName: item.sessionName
        )
    }

    /// Records and broadcasts an interactive notification action (Approve / Quick-Reply) from a banner.
    func handleNotificationAction(_ action: AgentNotificationAction) {
        pendingNotificationActions.append(action)
        notificationCenter.post(
            name: .termAgentNotificationAction,
            object: nil,
            userInfo: [Self.actionPayloadKey: action]
        )
    }

    /// Returns and clears any queued notification actions not yet processed by `AgentsDashboardView`.
    func consumePendingNotificationActions() -> [AgentNotificationAction] {
        defer { pendingNotificationActions.removeAll() }
        return pendingNotificationActions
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
