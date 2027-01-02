import SwiftUI
import SwiftData
import os
import SSHKit
import Store
import TermUI

/// Coalesces bursts of terminal output chunks off `@MainActor` before running activity heuristics.
private final class OutputChunkCoalescer: Sendable {
    private struct State: Sendable {
        var pending = Data()
        var flushTask: Task<Void, Never>?
        var flushScheduled = false
        var stopped = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let interval: Duration
    private let maxBufferedBytes: Int
    private let onFlush: @Sendable (Data) -> Void

    init(
        interval: Duration = .milliseconds(150),
        maxBufferedBytes: Int = 64 * 1024,
        onFlush: @escaping @Sendable (Data) -> Void
    ) {
        self.interval = interval
        self.maxBufferedBytes = maxBufferedBytes
        self.onFlush = onFlush
    }

    func enqueue(_ chunk: [UInt8]) {
        guard !chunk.isEmpty else { return }
        let shouldSpawn = state.withLock { s -> Bool in
            guard !s.stopped else { return false }
            s.pending.append(contentsOf: chunk)
            if s.pending.count > maxBufferedBytes {
                var trimmed = s.pending.suffix(maxBufferedBytes)
                while let first = trimmed.first, (first & 0xC0) == 0x80 {
                    trimmed = trimmed.dropFirst()
                }
                s.pending = Data(trimmed)
            }
            guard !s.flushScheduled else { return false }
            s.flushScheduled = true
            return true
        }
        guard shouldSpawn else { return }
        let task = Task.detached(priority: .utility) { [weak self, interval] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let self else { return }
            self.flush()
        }
        let cancelNewTask = state.withLock { s -> Bool in
            if s.stopped { return true }
            s.flushTask = task
            return false
        }
        if cancelNewTask { task.cancel() }
    }

    func discardPending() {
        let task = state.withLock { s -> Task<Void, Never>? in
            s.pending.removeAll(keepingCapacity: true)
            s.flushScheduled = false
            let t = s.flushTask
            s.flushTask = nil
            return t
        }
        task?.cancel()
    }

    func stop() {
        let task = state.withLock { s -> Task<Void, Never>? in
            s.stopped = true
            s.flushScheduled = false
            s.pending.removeAll(keepingCapacity: false)
            let t = s.flushTask
            s.flushTask = nil
            return t
        }
        task?.cancel()
    }

    private func flush() {
        let data = state.withLock { s -> Data? in
            s.flushTask = nil
            s.flushScheduled = false
            guard !s.stopped, !s.pending.isEmpty else { return nil }
            let out = s.pending
            s.pending = Data()
            return out
        }
        if let data {
            onFlush(data)
        }
    }
}

/// Capability seam for sessions that manage local SSH `-L` port forwards (implemented by `SSHConnection` and unit-test doubles).
protocol PortForwardCapableSession: Session {
    func startLocalForward(_ rule: PortForwardRule) async throws -> ActivePortForward
    func stopLocalForward(id: UUID) async
    func activePortForwards() async -> [ActivePortForward]
    func activeOrSnapshottedPortForwardRules() async -> [PortForwardRule]
}

extension SSHConnection: PortForwardCapableSession {}

/// One live SSH session: the connection, its terminal bridge and the host it belongs to.
@MainActor @Observable
final class LiveSession: Identifiable {
    enum ConnectionStatus: Equatable, Sendable {
        case connected, reconnecting, disconnected
    }

    let id: UUID
    let hostID: UUID
    private(set) var title: String
    private(set) var session: any Session
    private(set) var bridge: SessionBridge
    /// The window currently showing this session (nil while it is being moved). Exactly one at a time.
    fileprivate(set) var windowID: UUID?
    /// One controller and extra-keys bar per session, so font size etc. survive tab switches.
    /// (The bar holds its controller weakly; this object keeps both alive.)
    let controller: TerminalController
    let bar: ExtraKeysBar
    /// True once this session has reached `.connected` at least once.
    private(set) var wasEverConnected: Bool
    /// True when the most recent disconnect/reconnect attempt ended in an error failure card.
    var lastDisconnectWasError: Bool = false
    /// Remembered non-AI `tmux` attach command (e.g. from `"OTHER TMUX SESSIONS"`) so reconnects reattach cleanly.
    var attachedTmuxCommand: String?
    /// Snapshot of active `PortForwardRule`s on this session so manual tunnels are restored on reconnect.
    var snapshottedPortForwards: [PortForwardRule] = []
    /// Most recent port-forward restoration error (e.g. `EADDRINUSE`), or `nil` when all forwards restored cleanly.
    var portForwardRestoreError: String?
    /// Live connection status driven by `ReconnectCoordinator` (single consumer of `session.state`).
    var connectionStatus: ConnectionStatus = .connected {
        didSet {
            if connectionStatus == .connected {
                wasEverConnected = true
                lastDisconnectWasError = false
            } else {
                completionDebounceTask?.cancel()
                completionDebounceTask = nil
                if case .running = agentActivityState {
                    agentActivityState = .idle
                }
            }
            if oldValue != connectionStatus, aiAgentContext != nil {
                onAgentActivityStateChanged?()
            }
        }
    }
    /// Drawn over the terminal by whichever tab shows this session (T9 uses it for the Reconnect prompt).
    var overlay: AnyView?
    /// What the last handshake negotiated; nil when unknown.
    var algorithms: NegotiatedAlgorithms?
    /// The user dismissed the quantum-safety banner for this session.
    var quantumNoticeDismissed = false
    /// Preserves whether the terminal should auto-focus on tab switch (cleared when user dismisses keyboard).
    var shouldAutoFocus = true
    /// Unsaved SwiftData `Host` when launched via Quick Connect; cleared once saved.
    var ephemeralHost: Host?
    /// Optional AI agent launch/attach metadata when this session runs a managed AI coding agent.
    var aiAgentContext: AIAgentLaunchContext?
    /// Whether this AI agent session runs inside `tmux` (`false` when launched while `tmux` is missing).
    var isTmuxBacked: Bool
    /// The user dismissed the missing-`tmux` persistence notice for this session.
    var tmuxNoticeDismissed = false
    /// One-shot launch/attach command sent once the session is connected, then cleared.
    var pendingLaunchCommand: String?
    /// Controls visibility of the docked mobile AI Quick-Action Bar & Prompt Composer.
    var showAIAgentControls: Bool {
        didSet {
            guard showAIAgentControls != oldValue else { return }
            if showAIAgentControls {
                notificationManager.requestAuthorizationIfNeeded()
                syncOutputTracking()
            } else if !isAgentActivityTracked {
                syncOutputTracking()
                outputTailData.removeAll(keepingCapacity: false)
                resetTurnState()
                agentActivityState = .idle
            }
        }
    }
    /// Preserves in-progress multi-line prompt text across tab switches.
    var aiPromptDraft: String = ""
    /// Live AI agent execution state inferred from terminal output and user input.
    var agentActivityState: AgentActivityState = .idle {
        didSet {
            if case .running = agentActivityState {
                if oldValue != agentActivityState {
                    onAgentActivityStateChanged?()
                }
                return
            }
            completionDebounceTask?.cancel()
            completionDebounceTask = nil
            if oldValue != agentActivityState {
                onAgentActivityStateChanged?()
            }
        }
    }

    @ObservationIgnored var onAgentActivityStateChanged: (() -> Void)?

    @ObservationIgnored private var outputTailData = Data()
    @ObservationIgnored nonisolated(unsafe) private var completionDebounceTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) fileprivate var autoPortForwardsTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var launchCommandTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var outputCoalescer: OutputChunkCoalescer?
    @ObservationIgnored private var visibleTerminalCount = 0
    @ObservationIgnored private var suppressedDirectInputCount = 0
    @ObservationIgnored private var suppressedTurnArmCount = 0
    @ObservationIgnored private var hasSubmittedUserTurn = false
    @ObservationIgnored private var turnMeaningfulChars = 0
    @ObservationIgnored private var hasNotifiedCompletionForTurn = false
    @ObservationIgnored private var lastNotifiedApprovalPrompt: String?
    @ObservationIgnored private var lastApprovalNotificationAt: Date?

    @ObservationIgnored private let completionDebounceDuration: Duration
    @ObservationIgnored private let outputCoalesceInterval: Duration
    @ObservationIgnored private let approvalCooldownInterval: TimeInterval
    @ObservationIgnored private let nowProvider: @Sendable () -> Date
    @ObservationIgnored private let notificationManager: AgentNotificationManager

    /// True while a modal tool sheet, switcher, or security sheet covers this session's terminal.
    var hasModalSheetPresented = false
    /// True while an inline popover/fallback sheet inside `TerminalPane` or `AITerminalControlsOverlay` is presented.
    var hasInlineModalPresented = false
    /// Incremented whenever direct keyboard/bar input (not quick actions) is sent on `bridge`.
    private(set) var directInputSequence: UInt64 = 0
    /// Incremented when the user taps or refocuses the terminal viewport.
    private(set) var terminalFocusSequence: UInt64 = 0

    private static let maxOutputTailBytes = 2048
    static let completionDebounceDuration: Duration = .seconds(12)
    private static let minTurnMeaningfulCharsForCompletion = 24
    private static let bracketedPasteStart: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E]
    private static let bracketedPasteEnd: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]

    var isAgentActivityTracked: Bool {
        aiAgentContext != nil || showAIAgentControls
    }

    var isTerminalVisible: Bool {
        visibleTerminalCount > 0 && !hasModalSheetPresented && !hasInlineModalPresented
    }

    private var activityAgentName: String {
        aiAgentContext?.agent.name ?? title
    }

    init(
        id: UUID = UUID(),
        hostID: UUID,
        title: String,
        session: any Session,
        bridge: SessionBridge,
        algorithms: NegotiatedAlgorithms? = nil,
        ephemeralHost: Host? = nil,
        aiAgentContext: AIAgentLaunchContext? = nil,
        pendingLaunchCommand: String? = nil,
        isTmuxBacked: Bool? = nil,
        initialConnectionStatus: ConnectionStatus = .connected,
        completionDebounceDuration: Duration = LiveSession.completionDebounceDuration,
        outputCoalesceInterval: Duration = .milliseconds(150),
        approvalCooldownDuration: Duration = .seconds(15),
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        notificationManager: AgentNotificationManager = .shared
    ) {
        self.algorithms = algorithms
        self.ephemeralHost = ephemeralHost
        self.aiAgentContext = aiAgentContext
        self.isTmuxBacked = isTmuxBacked ?? aiAgentContext?.isTmuxBacked ?? true
        self.pendingLaunchCommand = pendingLaunchCommand
        self.attachedTmuxCommand = Self.reattachableTmuxCommand(
            from: pendingLaunchCommand,
            aiAgentContext: aiAgentContext
        )
        self.wasEverConnected = (initialConnectionStatus == .connected)
        self.connectionStatus = initialConnectionStatus
        self.showAIAgentControls = aiAgentContext != nil
        self.completionDebounceDuration = completionDebounceDuration
        self.outputCoalesceInterval = outputCoalesceInterval
        self.approvalCooldownInterval = Self.timeInterval(for: approvalCooldownDuration)
        self.nowProvider = nowProvider
        self.notificationManager = notificationManager
        self.id = id; self.hostID = hostID; self.title = title
        self.session = session; self.bridge = bridge
        let c = TerminalController(
            fontSize: AppearanceSettings.currentFontSize(),
            fontFamily: AppearanceSettings.currentFontFamily()
        )
        controller = c
        let bar = ExtraKeysBar(controller: c, theme: AppearanceSettings.currentTheme())
        bar.hapticsEnabled = AppearanceSettings.hapticsEnabled()
        bar.onDismissKeyboard = { [weak c] in c?.dismissKeyboard() }
        self.bar = bar
        attachActivityObservers(to: bridge)
    }

    deinit {
        completionDebounceTask?.cancel()
        autoPortForwardsTask?.cancel()
        launchCommandTask?.cancel()
        outputCoalescer?.stop()
    }

    func terminalAppeared() {
        visibleTerminalCount += 1
    }

    func terminalDisappeared() {
        visibleTerminalCount = max(0, visibleTerminalCount - 1)
    }

    /// Signals that the user interacted with or refocused the terminal viewport.
    func recordTerminalFocusInteraction() {
        terminalFocusSequence &+= 1
    }

    /// Sends quick-action deck bytes without treating them as direct terminal keyboard typing.
    func sendQuickAction(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        if bridge.onUserInput != nil {
            suppressedDirectInputCount += 1
        }
        bridge.send(bytes)
    }

    func cleanupActivityTracking() {
        completionDebounceTask?.cancel()
        completionDebounceTask = nil
        launchCommandTask?.cancel()
        launchCommandTask = nil
        outputCoalescer?.stop()
        outputCoalescer = nil
        suppressedDirectInputCount = 0
        suppressedTurnArmCount = 0
        outputTailData.removeAll(keepingCapacity: false)
        resetTurnState()
        bridge.onOutputChunk = nil
        bridge.onUserInput = nil
    }

    /// Sends a programmatic `tmux` attach command without arming a user-turn completion notification.
    func sendProgrammaticTmuxAttach(_ command: String?) {
        guard let line = TmuxAttach.line(for: command) else { return }
        if line.utf8.count <= 128 {
            if bridge.onUserInput != nil {
                suppressedDirectInputCount += 1
                suppressedTurnArmCount += 1
            }
            TmuxAttach.send(line, via: bridge)
        } else {
            let chunks = Self.chunkedLaunchPayloads(for: line)
            for chunk in chunks {
                if bridge.onUserInput != nil {
                    suppressedDirectInputCount += 1
                    suppressedTurnArmCount += 1
                }
                bridge.send(chunk)
            }
        }
    }

    /// Extracts a general non-AI `tmux` attach command (such as from `"OTHER TMUX SESSIONS"`) so reconnects
    /// reattach to the same `tmux` session without re-running non-tmux one-shot commands (like package installs).
    nonisolated static func reattachableTmuxCommand(
        from pendingLaunchCommand: String?,
        aiAgentContext: AIAgentLaunchContext?
    ) -> String? {
        guard aiAgentContext == nil, let raw = pendingLaunchCommand else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isTmuxAttach = trimmed.contains("tmux attach")
            || trimmed.contains("tmux new")
            || trimmed.contains("tmux -S")
        let isPackageInstall = trimmed.contains("apt-get ")
            || trimmed.contains("apt ")
            || trimmed.contains("brew install")
            || trimmed.contains("dnf install")
            || trimmed.contains("yum install")
            || trimmed.contains("pacman ")
            || trimmed.contains("apk add")
        guard isTmuxAttach, !isPackageInstall else { return nil }
        return trimmed
    }

    /// Records the currently active `PortForwardRule`s on this session for reconnect tunnel restoration.
    func updateSnapshottedPortForwards(_ rules: [PortForwardRule]) {
        snapshottedPortForwards = rules
    }

    fileprivate func updateSavedTitle(_ newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, aiAgentContext == nil else { return }
        title = trimmed
    }

    /// Splits `command + "\r"` into UTF-8 byte chunks of at most `chunkSize` bytes without splitting
    /// multi-byte Unicode scalars across chunk boundaries.
    nonisolated static func chunkedLaunchPayloads(for command: String, chunkSize: Int = 128) -> [[UInt8]] {
        let maxBytes = max(1, chunkSize)
        let payload = command + "\r"
        var chunks: [[UInt8]] = []
        var current: [UInt8] = []
        current.reserveCapacity(min(maxBytes, payload.utf8.count))

        for scalar in payload.unicodeScalars {
            let scalarBytes = Array(scalar.utf8)
            if !current.isEmpty && current.count + scalarBytes.count > maxBytes {
                chunks.append(current)
                current = []
                current.reserveCapacity(maxBytes)
            }
            current.append(contentsOf: scalarBytes)
            if current.count >= maxBytes {
                chunks.append(current)
                current = []
                current.reserveCapacity(maxBytes)
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    /// Dispatches `pendingLaunchCommand` once after the shell connects and clears it so reconnects never re-send.
    func dispatchPendingLaunchCommandIfReady() {
        guard connectionStatus == .connected,
              let rawCommand = pendingLaunchCommand else {
            return
        }
        let command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingLaunchCommand = nil
        guard !command.isEmpty else { return }

        let targetBridge = bridge
        let chunks = Self.chunkedLaunchPayloads(for: command)
        launchCommandTask?.cancel()
        launchCommandTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            for (index, chunk) in chunks.enumerated() {
                guard !Task.isCancelled,
                      let self,
                      self.connectionStatus == .connected,
                      self.bridge === targetBridge else {
                    return
                }
                if targetBridge.onUserInput != nil {
                    self.suppressedDirectInputCount += 1
                    self.suppressedTurnArmCount += 1
                }
                targetBridge.send(chunk)
                if index + 1 < chunks.count {
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }
    }

    fileprivate func replace(session: any Session, bridge: SessionBridge, algorithms: NegotiatedAlgorithms?) {
        autoPortForwardsTask?.cancel()
        autoPortForwardsTask = nil
        cleanupActivityTracking()
        self.session = session; self.bridge = bridge
        self.algorithms = algorithms
        connectionStatus = .connected
        quantumNoticeDismissed = false
        hasModalSheetPresented = false
        hasInlineModalPresented = false
        resetTurnState()
        agentActivityState = .idle
        attachActivityObservers(to: bridge)
    }

    private func resetTurnState() {
        hasSubmittedUserTurn = false
        turnMeaningfulChars = 0
        hasNotifiedCompletionForTurn = false
        lastNotifiedApprovalPrompt = nil
    }

    private func attachActivityObservers(to targetBridge: SessionBridge) {
        syncOutputTracking(on: targetBridge)
        targetBridge.onUserInput = { [weak self, weak targetBridge] bytes in
            Task { @MainActor [weak self] in
                guard let self, let targetBridge, self.bridge === targetBridge else { return }
                self.handleUserInput(bytes)
            }
        }
    }

    private func syncOutputTracking(on targetBridge: SessionBridge? = nil) {
        let activeBridge = targetBridge ?? bridge
        guard isAgentActivityTracked else {
            outputCoalescer?.stop()
            outputCoalescer = nil
            activeBridge.onOutputChunk = nil
            return
        }
        if targetBridge == nil, outputCoalescer != nil {
            return
        }
        let coalescer = OutputChunkCoalescer(interval: outputCoalesceInterval) { [weak self, weak activeBridge] data in
            Task { @MainActor [weak self] in
                guard let self, let activeBridge, self.bridge === activeBridge else { return }
                self.handleOutputChunk(data)
            }
        }
        outputCoalescer?.stop()
        outputCoalescer = coalescer
        activeBridge.onOutputChunk = { [weak coalescer] chunk in
            coalescer?.enqueue(chunk)
        }
    }

    private func handleOutputChunk(_ chunk: Data) {
        guard isAgentActivityTracked, !chunk.isEmpty else { return }

        outputTailData.append(chunk)
        if outputTailData.count > Self.maxOutputTailBytes {
            var trimmed = outputTailData.suffix(Self.maxOutputTailBytes)
            while let first = trimmed.first, (first & 0xC0) == 0x80 {
                trimmed = trimmed.dropFirst()
            }
            outputTailData = Data(trimmed)
        }

        let tailText = String(decoding: outputTailData, as: UTF8.self)
        if let approvalPrompt = AgentActivityDetector.detectApprovalPrompt(in: tailText) {
            completionDebounceTask?.cancel()
            completionDebounceTask = nil
            let nextState = AgentActivityState.waitingForApproval(prompt: approvalPrompt)
            if agentActivityState != nextState {
                agentActivityState = nextState
            }
            let now = nowProvider()
            let isNewPrompt = approvalPrompt != lastNotifiedApprovalPrompt
            let isPastCooldown = lastApprovalNotificationAt.map {
                now.timeIntervalSince($0) >= approvalCooldownInterval
            } ?? true
            if isNewPrompt && isPastCooldown {
                lastNotifiedApprovalPrompt = approvalPrompt
                lastApprovalNotificationAt = now
                notificationManager.notifyIfNeeded(
                    sessionTitle: title,
                    agentName: activityAgentName,
                    state: nextState,
                    isActiveVisibleTab: isTerminalVisible,
                    sessionID: id,
                    hostID: hostID,
                    sessionName: aiAgentContext?.sessionName
                )
            }
            return
        }

        let chunkText = String(decoding: chunk, as: UTF8.self)
        let count = AgentActivityDetector.meaningfulCharacterCount(chunkText)
        guard count >= 2 else { return }

        guard hasSubmittedUserTurn, !hasNotifiedCompletionForTurn else { return }

        turnMeaningfulChars += count
        if agentActivityState != .running {
            agentActivityState = .running
        }
        if turnMeaningfulChars >= Self.minTurnMeaningfulCharsForCompletion {
            scheduleCompletionDebounce()
        }
    }

    private func handleUserInput(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, !Self.isTerminalQueryResponse(bytes) else { return }

        if suppressedDirectInputCount > 0 {
            suppressedDirectInputCount -= 1
        } else {
            directInputSequence &+= 1
        }

        outputCoalescer?.discardPending()
        outputTailData.removeAll(keepingCapacity: true)
        completionDebounceTask?.cancel()
        completionDebounceTask = nil

        if suppressedTurnArmCount > 0 {
            suppressedTurnArmCount -= 1
            return
        }

        guard isAgentActivityTracked, Self.containsSubmissionNewline(bytes) else { return }

        hasSubmittedUserTurn = true
        turnMeaningfulChars = 0
        hasNotifiedCompletionForTurn = false
        lastNotifiedApprovalPrompt = nil
        if agentActivityState != .idle {
            agentActivityState = .idle
        }
    }

    private func scheduleCompletionDebounce() {
        completionDebounceTask?.cancel()
        let debounceDuration = completionDebounceDuration
        completionDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: debounceDuration)
            guard !Task.isCancelled,
                  let self,
                  self.isAgentActivityTracked,
                  self.connectionStatus == .connected,
                  case .running = self.agentActivityState,
                  self.hasSubmittedUserTurn,
                  !self.hasNotifiedCompletionForTurn,
                  self.turnMeaningfulChars >= Self.minTurnMeaningfulCharsForCompletion else {
                return
            }
            self.hasNotifiedCompletionForTurn = true
            self.agentActivityState = .completed
            self.notificationManager.notifyIfNeeded(
                sessionTitle: self.title,
                agentName: self.activityAgentName,
                state: .completed,
                isActiveVisibleTab: self.isTerminalVisible,
                sessionID: self.id,
                hostID: self.hostID,
                sessionName: self.aiAgentContext?.sessionName
            )
        }
    }

    private static func containsSubmissionNewline(_ bytes: [UInt8]) -> Bool {
        var inBracketedPaste = false
        var index = 0
        while index < bytes.count {
            if !inBracketedPaste {
                if bytes[index...].starts(with: bracketedPasteStart) {
                    inBracketedPaste = true
                    index += bracketedPasteStart.count
                    continue
                }
                if bytes[index] == 0x0D || bytes[index] == 0x0A {
                    return true
                }
                index += 1
            } else {
                if bytes[index...].starts(with: bracketedPasteEnd) {
                    inBracketedPaste = false
                    index += bracketedPasteEnd.count
                    continue
                }
                index += 1
            }
        }
        return false
    }

    private static func timeInterval(for duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) + (TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000)
    }

    private static func isTerminalQueryResponse(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 4, bytes[0] == 0x1B else { return false }
        if bytes[1] == 0x5D {
            // OSC responses (e.g. color queries ESC ] 10 ; rgb:...)
            return true
        }
        guard bytes[1] == 0x5B, let last = bytes.last else { return false }
        if last == 0x52 { // DSR cursor report: ESC [ <digits/;> R
            return bytes.dropFirst(2).dropLast().allSatisfy {
                ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x3B || $0 == 0x3F
            }
        }
        if last == 0x63 { // DA response: ESC [ ? <digits/;> c
            return bytes.dropFirst(2).dropLast().allSatisfy {
                ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x3B || $0 == 0x3F || $0 == 0x3E
            }
        }
        return false
    }
}

/// Owns every live session across all windows, so one object can drive reconnects everywhere.
@MainActor @Observable
final class SessionManager {
    private(set) var sessions: [LiveSession] = []
    private(set) var pendingMergeBackSessionID: UUID?
    private(set) var pendingNewTabRequestID: UUID?
    private(set) var cacheRevision: Int = 0
    private(set) var agentControlPresentationCount: Int = 0
    private(set) var pendingConnectionCount: Int = 0
    let cacheDefaults: UserDefaults
    let widgetDefaults: UserDefaults?
    var onSessionsChanged: (() -> Void)?

    var isPresentingAgentControl: Bool {
        agentControlPresentationCount > 0
    }

    func beginAgentControlPresentation() {
        agentControlPresentationCount += 1
    }

    func endAgentControlPresentation() {
        agentControlPresentationCount = max(0, agentControlPresentationCount - 1)
    }

    func beginPendingConnection() {
        pendingConnectionCount += 1
    }

    func endPendingConnection() {
        pendingConnectionCount = max(0, pendingConnectionCount - 1)
    }

    init(cacheDefaults: UserDefaults = .standard, widgetDefaults: UserDefaults? = nil) {
        self.cacheDefaults = cacheDefaults
        self.widgetDefaults = widgetDefaults ?? (cacheDefaults === UserDefaults.standard ? WidgetSnapshotStore.sharedDefaults() : nil)
    }

    /// Most recently seen cached AI `tmux` session that was still open when the app last ran.
    var resumableAISession: CachedAISession? {
        _ = cacheRevision
        return AISessionCacheStore.lastOpenSession(defaults: cacheDefaults)
    }

    func noteCacheChanged() {
        cacheRevision &+= 1
        syncAgentWidgets()
    }

    func session(id: UUID) -> LiveSession? { sessions.first { $0.id == id } }

    func connectedSession(for hostID: UUID) -> LiveSession? {
        sessions.first { $0.hostID == hostID && $0.connectionStatus == .connected }
    }

    @discardableResult
    func open(
        hostID: UUID,
        title: String,
        session: any Session,
        bridge: SessionBridge,
        algorithms: NegotiatedAlgorithms? = nil,
        ephemeralHost: Host? = nil,
        aiAgentContext: AIAgentLaunchContext? = nil,
        pendingLaunchCommand: String? = nil,
        isTmuxBacked: Bool? = nil
    ) -> LiveSession {
        let live = LiveSession(
            hostID: hostID,
            title: title,
            session: session,
            bridge: bridge,
            algorithms: algorithms,
            ephemeralHost: ephemeralHost,
            aiAgentContext: aiAgentContext,
            pendingLaunchCommand: pendingLaunchCommand,
            isTmuxBacked: isTmuxBacked
        )
        sessions.append(live)
        live.onAgentActivityStateChanged = { [weak self, weak live] in
            guard let self, let live else { return }
            self.handleAgentActivityStateChanged(for: live)
        }
        if ephemeralHost == nil, let widgetDefaults {
            WidgetSyncCoordinator.recordHostConnected(hostID: hostID, defaults: widgetDefaults)
        }
        if let ctx = live.aiAgentContext {
            AgentNotificationManager.shared.requestAuthorizationIfNeeded()
            if live.isTmuxBacked {
                let cached = Self.makeCachedAISession(from: ctx, hostID: hostID, title: title)
                AISessionCacheStore.upsert(cached, defaults: cacheDefaults)
                cacheRevision &+= 1
            }
            if widgetDefaults != nil {
                AgentLiveActivityManager.shared.startOrUpdate(for: live)
            }
            syncAgentWidgets()
        }
        if algorithms == nil { loadAlgorithms(for: live, from: session) }
        startPortForwards(
            for: live,
            on: session,
            previouslyActive: [],
            closingOldSessionFirst: nil
        )
        onSessionsChanged?()
        return live
    }

    /// Merges saved `autoStart` rules with previously active manual/ad-hoc rules on reconnect,
    /// deduplicating by ID and skipping internal ephemeral VNC forwards managed by `VNCTunnelSession`.
    nonisolated static func mergePortForwardRulesToRestore(
        savedRules: [SavedPortForward],
        previouslyActive: [PortForwardRule]
    ) -> [PortForwardRule] {
        let savedByID = Dictionary(savedRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var merged: [PortForwardRule] = []
        var seen = Set<UUID>()

        for rule in savedRules where rule.autoStart {
            guard seen.insert(rule.id).inserted else { continue }
            merged.append(
                PortForwardRule(
                    id: rule.id,
                    name: rule.name,
                    localPort: rule.localPort,
                    remoteHost: rule.remoteHost,
                    remotePort: rule.remotePort
                )
            )
        }

        for active in previouslyActive {
            guard !seen.contains(active.id) else { continue }
            if let saved = savedByID[active.id] {
                seen.insert(saved.id)
                merged.append(
                    PortForwardRule(
                        id: saved.id,
                        name: saved.name,
                        localPort: saved.localPort,
                        remoteHost: saved.remoteHost,
                        remotePort: saved.remotePort
                    )
                )
            } else {
                // Skip internal VNC viewer ephemeral tunnels (`VNC (...)` on auto port 0) managed by VNCTunnelSession.
                if active.localPort == 0 && active.name.hasPrefix("VNC (") {
                    continue
                }
                seen.insert(active.id)
                merged.append(active)
            }
        }

        return merged
    }

    /// Formats a human-readable port-forward start/restore failure message (highlighting `EADDRINUSE` conflicts).
    nonisolated static func formatPortForwardRestoreFailure(
        rule: PortForwardRule,
        error: any Error
    ) -> String {
        let trimmedName = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedName.isEmpty ? "\(rule.remoteHost):\(rule.remotePort)" : trimmedName
        let rawMessage = error.localizedDescription
        let nsError = error as NSError
        let isAddrInUse = rawMessage.localizedCaseInsensitiveContains("address already in use")
            || rawMessage.localizedCaseInsensitiveContains("EADDRINUSE")
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EADDRINUSE))
        if isAddrInUse {
            return "Could not restore tunnel \"\(title)\" on 127.0.0.1:\(rule.localPort) — local port \(rule.localPort) is already in use (EADDRINUSE)."
        }
        return "Could not restore tunnel \"\(title)\": \(rawMessage)"
    }

    private func startPortForwards(
        for live: LiveSession,
        on session: any Session,
        previouslyActive: [PortForwardRule],
        closingOldSessionFirst oldSession: (any Session)?
    ) {
        live.autoPortForwardsTask?.cancel()
        live.autoPortForwardsTask = nil
        let hostID = live.hostID
        let targetSession = session
        let forwardSession = session as? any PortForwardCapableSession

        live.autoPortForwardsTask = Task { @MainActor [weak live] in
            var activeFromOld: [PortForwardRule] = []
            if let oldForwardSession = oldSession as? any PortForwardCapableSession {
                activeFromOld = await oldForwardSession.activeOrSnapshottedPortForwardRules()
            }
            if let oldSession {
                await oldSession.close()
            }
            guard !Task.isCancelled,
                  let live,
                  (live.session as AnyObject) === (targetSession as AnyObject),
                  let forwardSession else {
                return
            }

            let savedRules = PortForwardStore.list(for: hostID)
            let snapshotToRestore = !activeFromOld.isEmpty ? activeFromOld : previouslyActive
            let rulesToStart = Self.mergePortForwardRulesToRestore(
                savedRules: savedRules,
                previouslyActive: snapshotToRestore
            )
            guard !rulesToStart.isEmpty else {
                live.portForwardRestoreError = nil
                live.snapshottedPortForwards = []
                return
            }

            var startedRules: [PortForwardRule] = []
            var failures: [String] = []

            for rule in rulesToStart {
                guard !Task.isCancelled else { return }
                do {
                    let active = try await forwardSession.startLocalForward(rule)
                    startedRules.append(active.rule)
                } catch is CancellationError {
                    return
                } catch {
                    failures.append(Self.formatPortForwardRestoreFailure(rule: rule, error: error))
                }
            }

            guard !Task.isCancelled,
                  (live.session as AnyObject) === (targetSession as AnyObject) else {
                return
            }
            live.snapshottedPortForwards = startedRules
            live.portForwardRestoreError = failures.isEmpty ? nil : failures.joined(separator: "\n")
        }
    }

    /// Inserts an ephemeral Quick-Connect host into SwiftData and marks the session saved.
    @discardableResult
    func saveEphemeralHost(
        for liveID: UUID,
        customLabel: String? = nil,
        in modelContext: ModelContext
    ) -> Bool {
        guard let live = session(id: liveID), let host = live.ephemeralHost else { return false }
        if let trimmedLabel = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedLabel.isEmpty {
            host.label = trimmedLabel
            host.touch()
        }
        if host.modelContext == nil {
            modelContext.insert(host)
        }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            return false
        }
        live.updateSavedTitle(host.label.isEmpty ? host.hostname : host.label)
        live.ephemeralHost = nil
        if let widgetDefaults {
            WidgetSyncCoordinator.recordHostConnected(hostID: host.id, defaults: widgetDefaults)
        }
        AppHaptics.notify(.success)
        return true
    }

    /// Callers that do not pass the algorithms (host connect, reconnect) get them read from the connection.
    private func loadAlgorithms(for live: LiveSession, from session: any Session) {
        guard let conn = session as? SSHConnection else { return }
        Task { @MainActor [weak live] in
            let a = await conn.negotiatedAlgorithms()
            guard let live, live.session as AnyObject === conn else { return }
            live.algorithms = a
        }
    }

    /// Shows the session in `window`, taking it away from any other window.
    func show(_ id: UUID, in window: UUID) { session(id: id)?.windowID = window }

    /// Detaches the session from its window (it is about to be shown elsewhere).
    func detach(_ id: UUID) { session(id: id)?.windowID = nil }

    /// Detaches `id` from a secondary window and queues it to reopen in the main window's tab bar.
    func requestMergeBack(_ id: UUID) {
        guard session(id: id) != nil else { return }
        detach(id)
        pendingMergeBackSessionID = id
    }

    /// Returns and clears any pending merge-back session ID for the main window.
    func consumePendingMergeBackSessionID() -> UUID? {
        defer { pendingMergeBackSessionID = nil }
        return pendingMergeBackSessionID
    }

    /// Requests that the main window switch to the Hosts tab for a new connection (e.g. Cmd+T from a secondary window).
    func requestNewTabInMainWindow() {
        pendingNewTabRequestID = UUID()
    }

    /// Returns and clears any pending new-tab navigation request for the main window.
    func consumePendingNewTabRequestID() -> UUID? {
        defer { pendingNewTabRequestID = nil }
        return pendingNewTabRequestID
    }

    /// Swaps the connection and bridge in place (same id); views keyed by the bridge follow.
    /// Active port forwards on the previous connection are snapshotted, the old connection is closed
    /// to release its local sockets, and both `autoStart` and previously active forwards are restored.
    func replace(_ id: UUID, session: any Session, bridge: SessionBridge,
                 algorithms: NegotiatedAlgorithms? = nil) {
        guard let live = self.session(id: id) else { return }
        let old = live.session
        let priorSnapshot = live.snapshottedPortForwards
        live.replace(session: session, bridge: bridge, algorithms: algorithms)
        if algorithms == nil { loadAlgorithms(for: live, from: session) }
        startPortForwards(
            for: live,
            on: session,
            previouslyActive: priorSnapshot,
            closingOldSessionFirst: old
        )
        onSessionsChanged?()
    }

    func close(_ id: UUID) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        let live = sessions.remove(at: i)
        live.onAgentActivityStateChanged = nil
        let hadAIContext = live.aiAgentContext != nil
        if let ctx = live.aiAgentContext {
            AISessionCacheStore.markOpenInApp(
                false,
                hostID: live.hostID,
                sessionName: ctx.sessionName,
                defaults: cacheDefaults
            )
            cacheRevision &+= 1
        }
        if hadAIContext {
            if widgetDefaults != nil {
                AgentLiveActivityManager.shared.end(sessionID: live.id)
            }
            syncAgentWidgets()
        }
        live.autoPortForwardsTask?.cancel()
        live.autoPortForwardsTask = nil
        live.cleanupActivityTracking()
        onSessionsChanged?()
        let session = live.session
        Task { await session.close() }
    }

    private func handleAgentActivityStateChanged(for live: LiveSession) {
        guard live.aiAgentContext != nil else { return }
        if widgetDefaults != nil {
            AgentLiveActivityManager.shared.startOrUpdate(for: live)
        }
        syncAgentWidgets()
    }

    private func syncAgentWidgets() {
        guard let widgetDefaults else { return }
        WidgetSyncCoordinator.syncAgents(
            liveSessions: sessions,
            cacheDefaults: cacheDefaults,
            widgetDefaults: widgetDefaults
        )
    }

    private static func makeCachedAISession(
        from context: AIAgentLaunchContext,
        hostID: UUID,
        title: String
    ) -> CachedAISession {
        let agentPrefix = "\(context.agent.name) · "
        let resolvedHostLabel: String
        if title.hasPrefix(agentPrefix) {
            let stripped = String(title.dropFirst(agentPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            resolvedHostLabel = stripped.isEmpty ? title : stripped
        } else {
            resolvedHostLabel = title
        }

        let isManaged = context.sessionName.hasPrefix(TMuxSessionHelper.sessionPrefix)
        let trimmedDir = context.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let derivedProjectSlug: String
        if !isManaged && (trimmedDir.isEmpty || trimmedDir == "~" || trimmedDir == "~/") {
            derivedProjectSlug = context.sessionName
        } else {
            derivedProjectSlug = TMuxSessionHelper.projectSlug(from: context.workingDirectory)
        }

        return CachedAISession(
            hostID: hostID,
            hostLabel: resolvedHostLabel,
            sessionName: context.sessionName,
            agentSlug: context.agent.slug,
            projectSlug: derivedProjectSlug,
            currentPath: trimmedDir.isEmpty ? nil : trimmedDir,
            isTermAppManaged: isManaged,
            detectedCommand: context.agent.command.isEmpty ? nil : context.agent.command,
            lastSeenAt: Date(),
            wasOpenInApp: true
        )
    }
}

private struct OpenTabKey: EnvironmentKey {
    static let defaultValue: @MainActor (UUID) -> Void = { _ in }
}

private struct ConnectHostKey: EnvironmentKey {
    static let defaultValue: (@MainActor (Host) -> Void)? = nil
}

private struct LaunchAIAgentKey: EnvironmentKey {
    static let defaultValue: (@MainActor (Host, AIAgentLaunchContext, String) -> Void)? = nil
}

private struct RunTerminalCommandKey: EnvironmentKey {
    static let defaultValue: (@MainActor (Host, String) -> Void)? = nil
}

extension EnvironmentValues {
    /// Set by `SessionTabsView`: shows a just-opened session as a tab in this window.
    var openSessionTab: @MainActor (UUID) -> Void {
        get { self[OpenTabKey.self] }
        set { self[OpenTabKey.self] = newValue }
    }

    /// Set by `SessionTabsView`: starts an inline connecting tab for `Host` in this window.
    var connectHost: (@MainActor (Host) -> Void)? {
        get { self[ConnectHostKey.self] }
        set { self[ConnectHostKey.self] = newValue }
    }

    /// Set by `SessionTabsView`: opens a terminal tab and executes an AI agent `tmux` launch/attach command.
    var launchAIAgent: (@MainActor (Host, AIAgentLaunchContext, String) -> Void)? {
        get { self[LaunchAIAgentKey.self] }
        set { self[LaunchAIAgentKey.self] = newValue }
    }

    /// Set by `SessionTabsView`: opens an interactive terminal tab for `Host` and executes a one-shot shell command.
    var runTerminalCommand: (@MainActor (Host, String) -> Void)? {
        get { self[RunTerminalCommandKey.self] }
        set { self[RunTerminalCommandKey.self] = newValue }
    }
}
