import Foundation

/// Canonical sRGB color components `(red, green, blue)` in `[0.0, 1.0]` for dark and light instrument palettes.
public struct HostIconRGB: Equatable, Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Rich pro developer host icon categories shared across the main app, `⌘K` Quick Switcher, and WidgetKit extensions.
public enum HostIconKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case server
    case mac
    case linux
    case container
    case database
    case bastion
    case homelab
    case cloud

    public var id: String { rawValue }

    /// SF Symbol name representing this host category.
    public var symbolName: String {
        switch self {
        case .server: "server.rack"
        case .mac: "desktopcomputer"
        case .linux: "terminal.fill"
        case .container: "shippingbox.fill"
        case .database: "cylinder.split.1x2.fill"
        case .bastion: "shield.lefthalf.filled"
        case .homelab: "cpu"
        case .cloud: "cloud.fill"
        }
    }

    /// Full human-readable category display title.
    public var displayName: String {
        switch self {
        case .server: "Server"
        case .mac: "Mac"
        case .linux: "Linux"
        case .container: "Docker / K8s"
        case .database: "Database"
        case .bastion: "Bastion / Jump"
        case .homelab: "Homelab / Pi"
        case .cloud: "Cloud"
        }
    }

    /// Compact single-word chip caption for horizontal icon pickers.
    public var shortLabel: String {
        switch self {
        case .server: "Server"
        case .mac: "Mac"
        case .linux: "Linux"
        case .container: "Docker"
        case .database: "Database"
        case .bastion: "Bastion"
        case .homelab: "Homelab"
        case .cloud: "Cloud"
        }
    }

    /// Calm, WCAG-harmonious semantic tint components (never alarm red, reserving red strictly for errors/disconnects).
    public func rgbComponents(isDark: Bool) -> HostIconRGB {
        switch self {
        case .server:
            return isDark
                ? HostIconRGB(red: 0xFF / 255.0, green: 0x9F / 255.0, blue: 0x0A / 255.0)
                : HostIconRGB(red: 0xA8 / 255.0, green: 0x4B / 255.0, blue: 0x00 / 255.0)
        case .bastion:
            return isDark
                ? HostIconRGB(red: 0.96, green: 0.72, blue: 0.19)
                : HostIconRGB(red: 0x9A / 255.0, green: 0x5B / 255.0, blue: 0x00 / 255.0)
        case .mac:
            return isDark
                ? HostIconRGB(red: 0x64 / 255.0, green: 0xD2 / 255.0, blue: 0xFF / 255.0)
                : HostIconRGB(red: 0x00 / 255.0, green: 0x71 / 255.0, blue: 0xA4 / 255.0)
        case .linux:
            return isDark
                ? HostIconRGB(red: 0.35, green: 0.65, blue: 1.0)
                : HostIconRGB(red: 0x1D / 255.0, green: 0x4E / 255.0, blue: 0xD8 / 255.0)
        case .container:
            return isDark
                ? HostIconRGB(red: 0.20, green: 0.83, blue: 0.60)
                : HostIconRGB(red: 0x04 / 255.0, green: 0x78 / 255.0, blue: 0x57 / 255.0)
        case .database:
            return isDark
                ? HostIconRGB(red: 0.54, green: 0.52, blue: 0.97)
                : HostIconRGB(red: 0x43 / 255.0, green: 0x38 / 255.0, blue: 0xCA / 255.0)
        case .homelab:
            return isDark
                ? HostIconRGB(red: 0x30 / 255.0, green: 0xD1 / 255.0, blue: 0x58 / 255.0)
                : HostIconRGB(red: 0x1E / 255.0, green: 0x8E / 255.0, blue: 0x3E / 255.0)
        case .cloud:
            return isDark
                ? HostIconRGB(red: 0.58, green: 0.66, blue: 0.78)
                : HostIconRGB(red: 0x47 / 255.0, green: 0x55 / 255.0, blue: 0x69 / 255.0)
        }
    }
}

/// Deterministic auto-classifier inferring `HostIconKind` from a host's tags, label, and hostname.
public enum HostIconClassifier {
    public static let bastionTokens: Set<String> = [
        "bastion", "jump", "gateway",
    ]

    public static let databaseTokens: Set<String> = [
        "db", "sql", "postgres", "postgresql", "mysql", "mariadb", "redis", "mongo", "mongodb",
    ]

    public static let containerTokens: Set<String> = [
        "docker", "k8s", "kube", "kubernetes", "container", "podman",
    ]

    public static let macTokens: Set<String> = [
        "mac", "macos", "studio", "macbook", "imac", "mini",
    ]

    public static let homelabTokens: Set<String> = [
        "pi", "raspberry", "raspberrypi", "nas", "synology", "homelab", "home", "lan",
    ]

    public static let linuxTokens: Set<String> = [
        "linux", "ubuntu", "debian", "fedora", "arch", "nixos", "centos", "rocky", "alma", "bare", "ovh", "hetzner",
    ]

    public static let cloudTokens: Set<String> = [
        "aws", "ec2", "gcp", "azure", "do", "digitalocean", "cloudflare", "linode", "vultr", "cloud",
    ]

    /// Infers a `HostIconKind` from `(tags, label, hostname)`.
    public static func classify(tags: [String], label: String, hostname: String) -> HostIconKind {
        var normalizedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while normalizedHost.hasSuffix(".") {
            normalizedHost.removeLast()
        }
        let isLocalSuffix = normalizedHost.hasSuffix(".local") || normalizedHost.hasSuffix(".ts.net")

        var tokens = Set<String>()
        for tag in tags {
            extractTokens(from: tag, isHostnameField: false, into: &tokens)
        }
        extractTokens(from: label, isHostnameField: false, into: &tokens)
        extractTokens(from: hostname, isHostnameField: true, into: &tokens)

        if !tokens.isDisjoint(with: bastionTokens) {
            return .bastion
        }
        if !tokens.isDisjoint(with: databaseTokens) {
            return .database
        }
        if !tokens.isDisjoint(with: containerTokens) {
            return .container
        }
        if !tokens.isDisjoint(with: macTokens) {
            return .mac
        }
        if !tokens.isDisjoint(with: homelabTokens) || isLocalSuffix {
            return .homelab
        }
        if !tokens.isDisjoint(with: linuxTokens) {
            return .linux
        }
        if !tokens.isDisjoint(with: cloudTokens) {
            return .cloud
        }
        return .server
    }

    public static func classify(host: Host) -> HostIconKind {
        classify(tags: host.tags, label: host.label, hostname: host.hostname)
    }

    public static func classify(snapshot: WidgetHostSnapshot) -> HostIconKind {
        classify(tags: snapshot.tags, label: snapshot.label, hostname: snapshot.hostname)
    }

    /// Resolves any user-selected override in `HostIconOverrideStore`, falling back to `classify(tags:label:hostname:)`.
    public static func resolve(
        hostID: UUID,
        tags: [String],
        label: String,
        hostname: String,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = HostIconOverrideStore.sharedAppGroupDefaults()
    ) -> HostIconKind {
        HostIconOverrideStore.override(
            for: hostID,
            primaryDefaults: primaryDefaults,
            sharedDefaults: sharedDefaults
        ) ?? classify(tags: tags, label: label, hostname: hostname)
    }

    public static func resolve(
        snapshot: WidgetHostSnapshot,
        overrides: [UUID: HostIconKind]? = nil,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = HostIconOverrideStore.sharedAppGroupDefaults()
    ) -> HostIconKind {
        if let overrides {
            return overrides[snapshot.id] ?? classify(snapshot: snapshot)
        }
        return resolve(
            hostID: snapshot.id,
            tags: snapshot.tags,
            label: snapshot.label,
            hostname: snapshot.hostname,
            primaryDefaults: primaryDefaults,
            sharedDefaults: sharedDefaults
        )
    }

    private static func extractTokens(
        from text: String,
        isHostnameField: Bool,
        into result: inout Set<String>
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Skip raw IPv6 literals (e.g. `2001:db8::1` or `[2001:db8::1]`) so hex groups like `db8` never match `db`.
        if isHostnameField && trimmed.filter({ $0 == ":" }).count >= 2 {
            return
        }

        for piece in trimmed.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let word = String(piece)
            result.insert(word)

            let alphaPrefix = word.prefix(while: \.isLetter)
            let trailing = word.dropFirst(alphaPrefix.count)
            if alphaPrefix.count >= 2 && !trailing.isEmpty && trailing.allSatisfy(\.isNumber) {
                result.insert(String(alphaPrefix))
            }
        }
    }
}

/// Persists optional `[UUID: HostIconKind]` user overrides across both `UserDefaults.standard` and the shared
/// App Group `UserDefaults(suiteName: "group.com.peculiarengineer.termapp")` without requiring a SwiftData/CloudKit schema migration.
public enum HostIconOverrideStore {
    public static let appGroupID = "group.com.peculiarengineer.termapp"
    public static let userDefaultsKey = "hosts.iconOverrides.v1"
    public static let didChangeNotification = Notification.Name("termapp.hostIconOverridesDidChange")

    /// Returns the shared App Group `UserDefaults` suite when available.
    public static func sharedAppGroupDefaults() -> UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    // MARK: - Single-Suite Overloads (Isolated Unit Testing)

    public static func loadOverrides(defaults: UserDefaults) -> [UUID: HostIconKind] {
        decodeOverrides(from: defaults) ?? [:]
    }

    public static func saveOverrides(_ overrides: [UUID: HostIconKind], defaults: UserDefaults) {
        writeEncoded(overrides, to: defaults)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    public static func override(for hostID: UUID, defaults: UserDefaults) -> HostIconKind? {
        loadOverrides(defaults: defaults)[hostID]
    }

    @discardableResult
    public static func setOverride(
        _ kind: HostIconKind?,
        for hostID: UUID,
        defaults: UserDefaults
    ) -> [UUID: HostIconKind] {
        var map = loadOverrides(defaults: defaults)
        if let kind {
            map[hostID] = kind
        } else {
            map.removeValue(forKey: hostID)
        }
        saveOverrides(map, defaults: defaults)
        return map
    }

    @discardableResult
    public static func removeOverride(
        for hostID: UUID,
        defaults: UserDefaults
    ) -> [UUID: HostIconKind] {
        setOverride(nil, for: hostID, defaults: defaults)
    }

    // MARK: - Dual-Suite Persistence (Main App `.standard` + App Group `UserDefaults`)

    /// Loads overrides, preferring the shared App Group suite when populated so Home Screen Widgets and the main app
    /// read identical state, and falling back to `primaryDefaults` when App Group storage has not been written yet.
    public static func loadOverrides(
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = sharedAppGroupDefaults()
    ) -> [UUID: HostIconKind] {
        if let sharedDefaults, let sharedMap = decodeOverrides(from: sharedDefaults) {
            if let primaryMap = decodeOverrides(from: primaryDefaults), primaryMap != sharedMap {
                // Mirror into primaryDefaults if out of sync (e.g. first launch after migration).
                var merged = sharedMap
                for (id, kind) in primaryMap where merged[id] == nil {
                    merged[id] = kind
                }
                return merged
            }
            return sharedMap
        }
        return decodeOverrides(from: primaryDefaults) ?? [:]
    }

    /// Writes `overrides` synchronously to both `primaryDefaults` (`UserDefaults.standard`) and `sharedDefaults` (App Group).
    public static func saveOverrides(
        _ overrides: [UUID: HostIconKind],
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = sharedAppGroupDefaults()
    ) {
        let data = encodeOverrides(overrides)
        primaryDefaults.set(data, forKey: userDefaultsKey)
        if let sharedDefaults, sharedDefaults !== primaryDefaults {
            sharedDefaults.set(data, forKey: userDefaultsKey)
        }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// Returns the persisted `HostIconKind` override for `hostID`, or `nil` if the host uses `[Auto]` classification.
    public static func override(
        for hostID: UUID,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = sharedAppGroupDefaults()
    ) -> HostIconKind? {
        if let sharedDefaults, let sharedMap = decodeOverrides(from: sharedDefaults) {
            if let found = sharedMap[hostID] {
                return found
            }
            // If `sharedDefaults` was explicitly written (even empty `{}`), only fall back to `primaryDefaults`
            // when `primaryDefaults` holds an entry and `sharedDefaults` had not mirrored it yet.
            if primaryDefaults === sharedDefaults {
                return nil
            }
            if sharedDefaults.object(forKey: userDefaultsKey) != nil,
               primaryDefaults.object(forKey: userDefaultsKey) != nil {
                return decodeOverrides(from: primaryDefaults)?[hostID]
            }
            return nil
        }
        return decodeOverrides(from: primaryDefaults)?[hostID]
    }

    /// Sets or clears (`nil` = Auto) the `HostIconKind` override for `hostID` in both `primaryDefaults` and `sharedDefaults`.
    @discardableResult
    public static func setOverride(
        _ kind: HostIconKind?,
        for hostID: UUID,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = sharedAppGroupDefaults()
    ) -> [UUID: HostIconKind] {
        var map = loadOverrides(primaryDefaults: primaryDefaults, sharedDefaults: sharedDefaults)
        if let kind {
            map[hostID] = kind
        } else {
            map.removeValue(forKey: hostID)
        }
        saveOverrides(map, primaryDefaults: primaryDefaults, sharedDefaults: sharedDefaults)
        return map
    }

    /// Removes any persisted icon override for `hostID` across both `primaryDefaults` and `sharedDefaults`.
    @discardableResult
    public static func removeOverride(
        for hostID: UUID,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = sharedAppGroupDefaults()
    ) -> [UUID: HostIconKind] {
        setOverride(nil, for: hostID, primaryDefaults: primaryDefaults, sharedDefaults: sharedDefaults)
    }

    // MARK: - Private Encoding Helpers

    private static func encodeOverrides(_ overrides: [UUID: HostIconKind]) -> Data {
        let rawMap = Dictionary(
            uniqueKeysWithValues: overrides.map { ($0.key.uuidString, $0.value.rawValue) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(rawMap)) ?? Data("{}".utf8)
    }

    private static func writeEncoded(_ overrides: [UUID: HostIconKind], to defaults: UserDefaults) {
        defaults.set(encodeOverrides(overrides), forKey: userDefaultsKey)
    }

    private static func decodeOverrides(from defaults: UserDefaults) -> [UUID: HostIconKind]? {
        if let data = defaults.data(forKey: userDefaultsKey),
           let rawMap = try? JSONDecoder().decode([String: String].self, from: data) {
            return parseRawMap(rawMap)
        }
        if let rawDict = defaults.dictionary(forKey: userDefaultsKey) as? [String: String] {
            return parseRawMap(rawDict)
        }
        return nil
    }

    private static func parseRawMap(_ rawMap: [String: String]) -> [UUID: HostIconKind] {
        var resolved: [UUID: HostIconKind] = [:]
        resolved.reserveCapacity(rawMap.count)
        for (rawID, rawKind) in rawMap {
            if let uuid = UUID(uuidString: rawID),
               let kind = HostIconKind(rawValue: rawKind) {
                resolved[uuid] = kind
            }
        }
        return resolved
    }
}
