import Foundation
import Observation
import Store

extension Notification.Name {
    static let termDismissModalsForDeepLink = Notification.Name("termapp.dismissModalsForDeepLink")
    static let termOpenAgentControl = Notification.Name("termapp.openAgentControl")
}

/// Coordinates `termapp://` and `ambertty://` deep links from Widgets, Dynamic Island Live Activities, Notifications, and App Intents.
@MainActor @Observable
final class DeepLinkRouter {
    static let shared = DeepLinkRouter()

    private(set) var pendingLink: TermAppDeepLink?
    /// Parallel pending slot consumed by `RootView` to dismiss modals and post agent-control routing
    /// notifications once unlocked, without racing `SessionTabsView.consumePendingLink()`.
    private(set) var pendingRootLink: TermAppDeepLink?
    private(set) var enqueueSequence: UInt64 = 0
    private var agentFallbacksBySessionID: [UUID: TermAppDeepLink] = [:]

    /// Optional lookup wired by `RootView` to check whether a Live Activity `sessionID` still exists in memory.
    @ObservationIgnored
    var liveSessionExists: ((UUID) -> Bool)?

    init() {}

    /// Queues a validated deep link to be executed once the main workspace is mounted and unlocked.
    func enqueue(_ link: TermAppDeepLink) {
        pendingLink = link
        pendingRootLink = link
        enqueueSequence &+= 1
    }

    /// Parses `url` as a `TermAppDeepLink` and enqueues it if valid, promoting `session/<id>?hostID=...`
    /// Live Activity URLs to `.launchAgent(...)` when `sessionID` was evicted on cold launch.
    @discardableResult
    func enqueue(url: URL, hasLiveSession: ((UUID) -> Bool)? = nil) -> Bool {
        guard let link = TermAppDeepLink.parse(url) else { return false }
        if case .focusSession(let sessionID) = link,
           let fallback = TermAppDeepLink.parseAgentFallback(from: url) {
            agentFallbacksBySessionID[sessionID] = fallback
            let checker = hasLiveSession ?? liveSessionExists
            if let checker, !checker(sessionID) {
                enqueue(fallback)
                return true
            }
        }
        enqueue(link)
        return true
    }

    /// Returns any stored `.launchAgent(...)` fallback associated with a Live Activity `sessionID`.
    func fallbackLink(for sessionID: UUID) -> TermAppDeepLink? {
        agentFallbacksBySessionID[sessionID]
    }

    /// Promotes a queued `.focusSession(sessionID)` deep link to its stored `.launchAgent(...)` fallback
    /// if `hasLiveSession(sessionID)` is `false` (e.g., cold-launch `onOpenURL` before `RootView.onAppear`).
    func promoteEvictedSessionFallbackIfNeeded(hasLiveSession: (UUID) -> Bool) {
        if case .focusSession(let sessionID) = pendingLink,
           !hasLiveSession(sessionID),
           let fallback = agentFallbacksBySessionID[sessionID] {
            pendingLink = fallback
        }
        if case .focusSession(let sessionID) = pendingRootLink,
           !hasLiveSession(sessionID),
           let fallback = agentFallbacksBySessionID[sessionID] {
            pendingRootLink = fallback
        }
    }

    /// Returns and clears the currently queued deep link, if any.
    func consumePendingLink() -> TermAppDeepLink? {
        defer { pendingLink = nil }
        return pendingLink
    }

    /// Returns and clears the currently queued deep link only when `!isAppLocked`; holds it intact while locked.
    func consumePendingLink(isAppLocked: Bool) -> TermAppDeepLink? {
        guard !isAppLocked else { return nil }
        return consumePendingLink()
    }

    /// Returns and clears the `RootView` reaction deep link only when `!isAppLocked`; holds it intact while locked.
    func consumePendingRootLink(isAppLocked: Bool = false) -> TermAppDeepLink? {
        guard !isAppLocked else { return nil }
        defer { pendingRootLink = nil }
        return pendingRootLink
    }

    /// Builds the `userInfo` dictionary for `Notification.Name("termapp.openAgentControl")` when `link`
    /// targets an AI agent session, or returns `nil` for non-agent deep links.
    func openAgentControlUserInfo(
        for link: TermAppDeepLink,
        resolveLiveAgent: ((UUID) -> (hostID: UUID, sessionName: String, agentSlug: String)?)? = nil,
        widgetAgents: [WidgetAgentSnapshot] = []
    ) -> [String: Any]? {
        switch link {
        case .launchAgent(let hostID, let agentSlug, let sessionName):
            guard hostID != TermAppDeepLink.openHostsTabSentinelID else { return nil }
            let cleanSession = sessionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let cleanSlug = agentSlug?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return [
                "hostID": hostID,
                "sessionName": cleanSession,
                "agentSlug": cleanSlug,
            ]

        case .focusSession(let sessionID):
            if let liveAgent = resolveLiveAgent?(sessionID) {
                return [
                    "hostID": liveAgent.hostID,
                    "sessionName": liveAgent.sessionName,
                    "agentSlug": liveAgent.agentSlug,
                ]
            }
            if let fallback = agentFallbacksBySessionID[sessionID] {
                return openAgentControlUserInfo(
                    for: fallback,
                    resolveLiveAgent: resolveLiveAgent,
                    widgetAgents: widgetAgents
                )
            }
            if let snapshot = widgetAgents.first(where: { $0.sessionID == sessionID }) {
                return [
                    "hostID": snapshot.hostID,
                    "sessionName": snapshot.sessionName,
                    "agentSlug": snapshot.agentSlug,
                ]
            }
            return nil

        case .connectHost, .openAgentsTab:
            return nil
        }
    }
}
