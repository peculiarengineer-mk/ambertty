import Foundation

/// A saved standalone VNC desktop entry (either direct LAN/Tailscale or tunneled via a saved SSH host).
public struct VNCSavedConnection: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var label: String
    public var hostname: String
    public var port: UInt16
    public var username: String
    /// `nil` means Direct VNC; non-nil tunnels over `-L` through the referenced saved SSH `Host`.
    public var sshTunnelHostID: UUID?
    public var viewOnly: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        label: String = "",
        hostname: String = "",
        port: UInt16 = 5900,
        username: String = "",
        sshTunnelHostID: UUID? = nil,
        viewOnly: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.label = label
        self.hostname = hostname
        self.port = port
        self.username = username
        self.sshTunnelHostID = sshTunnelHostID
        self.viewOnly = viewOnly
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var displayTitle: String {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLabel.isEmpty {
            return trimmedLabel
        }
        let trimmedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedHost.isEmpty ? "VNC Desktop" : trimmedHost
    }

    public var endpointSummary: String {
        let trimmedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(trimmedHost):\(port)"
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case label
        case hostname
        case port
        case username
        case sshTunnelHostID
        case viewOnly
        case createdAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        hostname = try container.decodeIfPresent(String.self, forKey: .hostname) ?? ""
        port = try container.decodeIfPresent(UInt16.self, forKey: .port) ?? 5900
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        sshTunnelHostID = try container.decodeIfPresent(UUID.self, forKey: .sshTunnelHostID)
        viewOnly = try container.decodeIfPresent(Bool.self, forKey: .viewOnly) ?? false
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
}

/// `UserDefaults`-backed persistence for standalone saved VNC desktop connections.
public enum VNCSavedConnectionStore {
    public static let storageKey = "termapp.vncSavedConnections.v1"

    /// Loads all saved VNC connections sorted alphabetically by `displayTitle` (case-insensitive).
    public static func loadAll(defaults: UserDefaults = .standard) -> [VNCSavedConnection] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([VNCSavedConnection].self, from: data) else {
            return []
        }
        return decoded.sorted { lhs, rhs in
            let cmp = lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Inserts a new saved VNC connection or updates an existing entry with the same `id`.
    public static func upsert(_ connection: VNCSavedConnection, defaults: UserDefaults = .standard) {
        var all = loadAll(defaults: defaults)
        if let index = all.firstIndex(where: { $0.id == connection.id }) {
            all[index] = connection
        } else {
            all.append(connection)
        }
        saveAll(all, defaults: defaults)
    }

    /// Deletes the saved VNC connection with the given `id`, if present.
    public static func delete(id: UUID, defaults: UserDefaults = .standard) {
        var all = loadAll(defaults: defaults)
        let originalCount = all.count
        all.removeAll { $0.id == id }
        guard all.count != originalCount else { return }
        if all.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            saveAll(all, defaults: defaults)
        }
    }

    private static func saveAll(_ connections: [VNCSavedConnection], defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(connections) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
