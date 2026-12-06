import Foundation

/// Viewport scaling mode for a VNC remote desktop session.
public enum VNCScalingMode: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case fit
    case actualSize
}

/// Per-host VNC connection and display preferences.
public struct VNCHostConfig: Codable, Equatable, Hashable, Sendable {
    public var remoteHost: String
    public var remotePort: UInt16
    public var username: String
    public var viewOnly: Bool
    public var scalingMode: VNCScalingMode

    public static let defaultConfig = VNCHostConfig()

    public init(
        remoteHost: String = "127.0.0.1",
        remotePort: UInt16 = 5900,
        username: String = "",
        viewOnly: Bool = false,
        scalingMode: VNCScalingMode = .fit
    ) {
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.username = username
        self.viewOnly = viewOnly
        self.scalingMode = scalingMode
    }

    private enum CodingKeys: String, CodingKey {
        case remoteHost
        case remotePort
        case username
        case viewOnly
        case scalingMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        remoteHost = try container.decodeIfPresent(String.self, forKey: .remoteHost) ?? "127.0.0.1"
        remotePort = try container.decodeIfPresent(UInt16.self, forKey: .remotePort) ?? 5900
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        viewOnly = try container.decodeIfPresent(Bool.self, forKey: .viewOnly) ?? false
        scalingMode = try container.decodeIfPresent(VNCScalingMode.self, forKey: .scalingMode) ?? .fit
    }

    /// Validates a TCP port number in the range `1...65535`.
    public static func validPort(_ raw: Int) -> UInt16? {
        guard (1...Int(UInt16.max)).contains(raw) else { return nil }
        return UInt16(raw)
    }
}

/// `UserDefaults`-backed persistence for per-host VNC preferences.
public enum VNCPreferencesStore {
    public static let storageKey = "termapp.vncPreferences.v1"

    /// Loads saved VNC preferences for `hostID`, or returns `VNCHostConfig.defaultConfig` if none exist.
    public static func load(for hostID: UUID, defaults: UserDefaults = .standard) -> VNCHostConfig {
        loadAll(defaults: defaults)[hostID.uuidString] ?? .defaultConfig
    }

    /// Persists VNC preferences for `hostID`.
    public static func save(_ config: VNCHostConfig, for hostID: UUID, defaults: UserDefaults = .standard) {
        var all = loadAll(defaults: defaults)
        all[hostID.uuidString] = config
        saveAll(all, defaults: defaults)
    }

    /// Removes saved VNC preferences for `hostID`, if present.
    public static func remove(for hostID: UUID, defaults: UserDefaults = .standard) {
        var all = loadAll(defaults: defaults)
        guard all.removeValue(forKey: hostID.uuidString) != nil else { return }
        if all.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            saveAll(all, defaults: defaults)
        }
    }

    // MARK: - Helpers

    private static func loadAll(defaults: UserDefaults) -> [String: VNCHostConfig] {
        guard let data = defaults.data(forKey: storageKey) else {
            return [:]
        }
        return (try? JSONDecoder().decode([String: VNCHostConfig].self, from: data)) ?? [:]
    }

    private static func saveAll(_ configs: [String: VNCHostConfig], defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(configs) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
