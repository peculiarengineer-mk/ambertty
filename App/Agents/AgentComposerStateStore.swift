import Foundation
import Observation

/// Session-keyed persistence store for unsent composer drafts, uploaded remote attachment paths/chips,
/// and queued `"Sends when Ready"` follow-up prompts across compact push navigation and split-view agent switches.
@MainActor
@Observable
final class AgentComposerStateStore {
    struct SessionComposerSnapshot: Codable, Equatable, Sendable {
        var draftPrompt: String
        var attachmentPaths: [String]
        var queuedPrompts: [QueuedAgentPrompt]

        init(
            draftPrompt: String = "",
            attachmentPaths: [String] = [],
            queuedPrompts: [QueuedAgentPrompt] = []
        ) {
            self.draftPrompt = draftPrompt
            self.attachmentPaths = attachmentPaths
            self.queuedPrompts = queuedPrompts
        }

        var isEmpty: Bool {
            draftPrompt.isEmpty && attachmentPaths.isEmpty && queuedPrompts.isEmpty
        }
    }

    static let defaultStorageKey = "agents.composer.state.v1"
    static let shared = AgentComposerStateStore()

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let storageKey: String
    /// Draft strings are `@ObservationIgnored` so typing in `AgentChatComposerSection` never invalidates parent views.
    @ObservationIgnored private var draftsByItemID: [String: String] = [:]
    private var attachmentsByItemID: [String: [String]] = [:]
    private var queuesByItemID: [String: [QueuedAgentPrompt]] = [:]

    init(
        defaults: UserDefaults? = .standard,
        storageKey: String = AgentComposerStateStore.defaultStorageKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        loadFromDefaults()
    }

    /// Canonical key matching `AgentInboxItem.id` (`"\(hostID.uuidString)::\(sessionName)"`).
    static func sessionKey(hostID: UUID, sessionName: String) -> String {
        AgentInboxReducer.deduplicationKey(hostID: hostID, sessionName: sessionName)
    }

    /// Formats a concise chip filename for a remote `/tmp/ambertty-attach-...` path.
    static func displayAttachmentName(for remotePath: String) -> String {
        let trimmed = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "attachment" }
        if let slash = trimmed.lastIndex(of: "/") {
            let base = String(trimmed[trimmed.index(after: slash)...])
            if !base.isEmpty {
                return base
            }
        }
        return trimmed
    }

    /// Combines uploaded remote attachment paths and draft text into the outgoing prompt payload without duplicating paths.
    static func composeOutgoingPrompt(
        draftPrompt: String,
        attachmentPaths: [String]
    ) -> String {
        let trimmedDraft = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let uniquePaths: [String] = attachmentPaths.reduce(into: []) { acc, raw in
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty,
                  !acc.contains(cleaned),
                  !trimmedDraft.contains(cleaned)
            else { return }
            acc.append(cleaned)
        }

        if uniquePaths.isEmpty {
            return trimmedDraft
        }
        let prefix = uniquePaths.joined(separator: " ")
        if trimmedDraft.isEmpty {
            return prefix
        }
        return "\(prefix) \(trimmedDraft)"
    }

    func snapshot(for itemID: String) -> SessionComposerSnapshot {
        SessionComposerSnapshot(
            draftPrompt: draftsByItemID[itemID] ?? "",
            attachmentPaths: attachmentsByItemID[itemID] ?? [],
            queuedPrompts: queuesByItemID[itemID] ?? []
        )
    }

    // MARK: - Draft Prompt

    func draftPrompt(for itemID: String) -> String {
        draftsByItemID[itemID] ?? ""
    }

    func setDraftPrompt(_ draft: String, for itemID: String) {
        guard !itemID.isEmpty else { return }
        if draft.isEmpty {
            guard draftsByItemID.removeValue(forKey: itemID) != nil else { return }
        } else {
            guard draftsByItemID[itemID] != draft else { return }
            draftsByItemID[itemID] = draft
        }
        persistToDefaults()
    }

    /// Restores a failed message back into the session's composer draft without clobbering new text typed since sending.
    @discardableResult
    func restoreFailedPromptToComposer(_ failedText: String, for itemID: String) -> String {
        let trimmedFailed = failedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = draftPrompt(for: itemID)
        guard !trimmedFailed.isEmpty else { return existing }

        let merged: String
        let trimmedExisting = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedExisting.isEmpty {
            merged = trimmedFailed
        } else if trimmedExisting.contains(trimmedFailed) {
            merged = existing
        } else {
            merged = "\(trimmedFailed)\n\(existing)"
        }
        setDraftPrompt(merged, for: itemID)
        return merged
    }

    // MARK: - Attachment Chips

    func attachmentPaths(for itemID: String) -> [String] {
        attachmentsByItemID[itemID] ?? []
    }

    func addAttachmentPath(_ remotePath: String, for itemID: String) {
        let cleaned = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !itemID.isEmpty, !cleaned.isEmpty else { return }
        var current = attachmentsByItemID[itemID] ?? []
        guard !current.contains(cleaned) else { return }
        current.append(cleaned)
        attachmentsByItemID[itemID] = current
        persistToDefaults()
    }

    func removeAttachmentPath(_ remotePath: String, for itemID: String) {
        let cleaned = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var current = attachmentsByItemID[itemID] else { return }
        let before = current.count
        current.removeAll { $0 == cleaned }
        guard current.count != before else { return }
        if current.isEmpty {
            attachmentsByItemID.removeValue(forKey: itemID)
        } else {
            attachmentsByItemID[itemID] = current
        }
        persistToDefaults()
    }

    func clearAttachments(for itemID: String) {
        guard attachmentsByItemID.removeValue(forKey: itemID) != nil else { return }
        persistToDefaults()
    }

    /// Atomically builds the outgoing prompt from `draftPrompt` + `attachmentPaths` and clears both.
    func consumeDraftAndAttachments(for itemID: String) -> String {
        let outgoing = Self.composeOutgoingPrompt(
            draftPrompt: draftsByItemID[itemID] ?? "",
            attachmentPaths: attachmentsByItemID[itemID] ?? []
        )
        let hadDraft = draftsByItemID.removeValue(forKey: itemID) != nil
        let hadAttachments = attachmentsByItemID.removeValue(forKey: itemID) != nil
        if hadDraft || hadAttachments {
            persistToDefaults()
        }
        return outgoing
    }

    // MARK: - Queued Follow-Up Prompts

    func queuedPrompts(for itemID: String) -> [QueuedAgentPrompt] {
        queuesByItemID[itemID] ?? []
    }

    func setQueuedPrompts(_ prompts: [QueuedAgentPrompt], for itemID: String) {
        guard !itemID.isEmpty else { return }
        if prompts.isEmpty {
            guard queuesByItemID.removeValue(forKey: itemID) != nil else { return }
        } else {
            guard queuesByItemID[itemID] != prompts else { return }
            queuesByItemID[itemID] = prompts
        }
        persistToDefaults()
    }

    func enqueuePrompt(_ prompt: QueuedAgentPrompt, for itemID: String) {
        let trimmed = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !itemID.isEmpty, !trimmed.isEmpty else { return }
        var current = queuesByItemID[itemID] ?? []
        current.append(QueuedAgentPrompt(id: prompt.id, text: trimmed, queuedAt: prompt.queuedAt))
        queuesByItemID[itemID] = current
        persistToDefaults()
    }

    func dequeueNextPrompt(for itemID: String) -> QueuedAgentPrompt? {
        guard var current = queuesByItemID[itemID], !current.isEmpty else {
            return nil
        }
        let next = current.removeFirst()
        if current.isEmpty {
            queuesByItemID.removeValue(forKey: itemID)
        } else {
            queuesByItemID[itemID] = current
        }
        persistToDefaults()
        return next
    }

    func reinsertPromptAtFront(_ prompt: QueuedAgentPrompt, for itemID: String) {
        guard !itemID.isEmpty else { return }
        var current = queuesByItemID[itemID] ?? []
        AgentQueuePolicy.reinsertFailedPrompt(prompt, into: &current)
        queuesByItemID[itemID] = current
        persistToDefaults()
    }

    func removeQueuedPrompt(id: UUID, for itemID: String) {
        guard var current = queuesByItemID[itemID] else { return }
        let before = current.count
        current.removeAll { $0.id == id }
        guard current.count != before else { return }
        if current.isEmpty {
            queuesByItemID.removeValue(forKey: itemID)
        } else {
            queuesByItemID[itemID] = current
        }
        persistToDefaults()
    }

    func clearSession(_ itemID: String) {
        let d = draftsByItemID.removeValue(forKey: itemID) != nil
        let a = attachmentsByItemID.removeValue(forKey: itemID) != nil
        let q = queuesByItemID.removeValue(forKey: itemID) != nil
        if d || a || q {
            persistToDefaults()
        }
    }

    // MARK: - Persistence

    private func loadFromDefaults() {
        guard let defaults,
              let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: SessionComposerSnapshot].self, from: data)
        else {
            return
        }

        for (key, snapshot) in decoded where !key.isEmpty && !snapshot.isEmpty {
            if !snapshot.draftPrompt.isEmpty {
                draftsByItemID[key] = snapshot.draftPrompt
            }
            if !snapshot.attachmentPaths.isEmpty {
                attachmentsByItemID[key] = snapshot.attachmentPaths
            }
            if !snapshot.queuedPrompts.isEmpty {
                queuesByItemID[key] = snapshot.queuedPrompts
            }
        }
    }

    private func persistToDefaults() {
        guard let defaults else { return }
        var allKeys = Set(draftsByItemID.keys)
        allKeys.formUnion(attachmentsByItemID.keys)
        allKeys.formUnion(queuesByItemID.keys)

        var payload: [String: SessionComposerSnapshot] = [:]
        for key in allKeys {
            let snap = snapshot(for: key)
            if !snap.isEmpty {
                payload[key] = snap
            }
        }

        if payload.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else if let encoded = try? JSONEncoder().encode(payload) {
            defaults.set(encoded, forKey: storageKey)
        }
    }
}
