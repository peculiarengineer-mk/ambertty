import Foundation

/// A TCP port currently listening on a remote host.
public struct ListeningPort: Identifiable, Sendable, Equatable, Hashable {
    public var id: UInt16 { port }
    public let port: UInt16
    public let address: String
    public let processName: String?
    public let isLikelyDevServer: Bool

    public init(
        port: UInt16,
        address: String,
        processName: String? = nil,
        isLikelyDevServer: Bool? = nil
    ) {
        self.port = port
        self.address = address
        self.processName = processName
        self.isLikelyDevServer = isLikelyDevServer
            ?? ListeningPortsHelper.isLikelyDevServer(port: port, processName: processName)
    }
}

/// Portable command builder and multi-tool output parser (`ss`, `lsof`, `netstat`) for listening TCP ports.
public enum ListeningPortsHelper {
    /// IANA dynamic/ephemeral TCP port boundary (`49152...65535`); ephemeral sockets are never treated as web dev servers.
    public static let ephemeralPortStart: UInt16 = 49_152

    /// Well-known local/remote development server ports prioritized in port-forwarding suggestions.
    public static let commonDevPorts: Set<UInt16> = [
        3000, 3001, 3002,
        4000, 4200, 4321,
        5000, 5173, 5174, 5175,
        8000, 8080, 8081, 8443, 8888,
        9000, 1313,
    ]

    /// Additional standard web preview ports (e.g. Vite preview `:4173`) accepted for Electron/IDE helper listeners.
    private static let extraStandardWebDevPorts: Set<UInt16> = [4173]

    private static let exactDevProcessTokens: Set<String> = [
        "bun", "deno", "go", "cargo", "hugo", "rails", "vite", "next", "nextjs",
    ]

    private static let prefixDevProcessTokens: [String] = [
        "node", "python", "uvicorn", "gunicorn", "ruby", "php", "webpack",
    ]

    /// Non-HTTP system, macOS Continuity/AirPlay, desktop utility, VPN, and database daemons
    /// that must never be surfaced as web dev servers (even when bound to `:5000` or `:7000`).
    private static let deniedExactProcessTokens: Set<String> = [
        "controlcenter", "controlce",
        "rapportd", "sharingd",
        "airplayxpchelper", "airplayxp", "airplayd",
        "mdnsresponder", "mdnsrespo",
        "steelseries", "steelseri", "gg", "sonar",
        "raycast", "figma", "spotify", "dropbox", "syncthing",
        "postgres", "postgresd", "postmaster",
        "mysqld", "mysql", "mariadbd", "mariadb",
        "redis", "memcached", "mongod", "mongos",
        "sshd", "cupsd", "tailscaled", "tailscale", "ipnextension",
        "ollama",
        "bluetoothd", "bluetooth",
        "wifiagent",
        "launchd", "systemd", "avahi",
        "agy",
    ]

    private static let deniedPrefixProcessTokens: [String] = [
        "controlce",
        "steelseri",
        "airplay",
        "mdnsrespo",
        "raycast",
        "figma",
        "spotify",
        "dropbox",
        "syncthing",
        "postgres",
        "mysql",
        "mariadb",
        "redis",
        "mongo",
        "tailscale",
        "bluetooth",
        "wifiagent",
    ]

    /// Formats a TCP port number as plain ASCII digits without locale thousands grouping (never `5,000` or `49,174`).
    public static func formatPort(_ port: UInt16) -> String {
        String(port)
    }

    /// Formats a `:port` badge string without locale thousands grouping (never `:5,000` or `:49,174`).
    public static func formatPortBadge(_ port: UInt16) -> String {
        ":\(String(port))"
    }

    /// Builds a portable Linux + macOS POSIX command that lists listening TCP sockets.
    /// Uses `lsof +c 0` first on macOS so process names aren't truncated to 9 characters (`ControlCe`, `SteelSeri`).
    public static func listListeningPortsCommand() -> String {
        "PATH=\"$PATH:/usr/sbin:/sbin\"; if command -v ss >/dev/null 2>&1; then ss -tlnp 2>/dev/null || ss -tln 2>/dev/null; elif command -v lsof >/dev/null 2>&1; then lsof +c 0 -nP -iTCP -sTCP:LISTEN 2>/dev/null || lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null; elif command -v netstat >/dev/null 2>&1; then netstat -tln 2>/dev/null; fi || true"
    }

    /// Parses listening TCP ports from `ss`, `lsof`, or `netstat` output, deduplicating by port and sorting dev servers first.
    public static func parseListeningPorts(from output: String, includeSSH: Bool = false) -> [ListeningPort] {
        var byPort: [UInt16: ListeningPort] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            guard let parsed = parseLine(line) else { continue }
            if parsed.port == 22 && !includeSSH {
                continue
            }

            if let existing = byPort[parsed.port] {
                if shouldReplace(existing: existing, with: parsed) {
                    byPort[parsed.port] = parsed
                }
            } else {
                byPort[parsed.port] = parsed
            }
        }

        return byPort.values.sorted { lhs, rhs in
            if lhs.isLikelyDevServer != rhs.isLikelyDevServer {
                return lhs.isLikelyDevServer && !rhs.isLikelyDevServer
            }
            return lhs.port < rhs.port
        }
    }

    /// Returns `true` when `processName` matches a known non-HTTP system, desktop, or database daemon.
    public static func isDeniedDaemonProcess(_ processName: String?) -> Bool {
        guard let basename = normalizedProcessBasename(processName) else { return false }
        if deniedExactProcessTokens.contains(basename) {
            return true
        }
        if deniedPrefixProcessTokens.contains(where: { basename.hasPrefix($0) }) {
            return true
        }
        let tokens = basename.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        for token in tokens {
            if deniedExactProcessTokens.contains(token) {
                return true
            }
            if deniedPrefixProcessTokens.contains(where: { token.hasPrefix($0) }) {
                return true
            }
        }
        return false
    }

    /// Returns `true` when `processName` is an Electron or desktop IDE helper binary (`stable`, `Code Helper`, `Cursor Helper`),
    /// which should only be treated as a dev server when bound to a standard web development port.
    public static func isElectronOrIDEHelperProcess(_ processName: String?) -> Bool {
        guard let basename = normalizedProcessBasename(processName) else { return false }
        if basename == "stable"
            || basename == "electron"
            || basename == "code"
            || basename == "cursor"
            || basename.hasPrefix("code helper")
            || basename.hasPrefix("cursor helper")
            || basename.hasPrefix("windsurf helper")
            || basename.hasPrefix("electron helper")
        {
            return true
        }
        return false
    }

    /// Returns `true` if `port` is a non-ephemeral known dev-server port or `processName` matches a common dev runtime/framework,
    /// excluding known system/desktop/DB daemons before checking `commonDevPorts`.
    public static func isLikelyDevServer(port: UInt16, processName: String?) -> Bool {
        guard port < ephemeralPortStart else {
            return false
        }
        if isDeniedDaemonProcess(processName) {
            return false
        }
        if isElectronOrIDEHelperProcess(processName) {
            return commonDevPorts.contains(port) || extraStandardWebDevPorts.contains(port)
        }
        if commonDevPorts.contains(port) {
            return true
        }
        guard let basename = normalizedProcessBasename(processName) else { return false }
        let tokens = basename.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)

        for token in tokens {
            if exactDevProcessTokens.contains(token) {
                return true
            }
            if prefixDevProcessTokens.contains(where: { token.hasPrefix($0) }) {
                return true
            }
        }
        return false
    }

    private static func normalizedProcessBasename(_ processName: String?) -> String? {
        guard let processName else { return nil }
        let normalized = processName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        return normalized.split(separator: "/").last.map(String.init) ?? normalized
    }

    // MARK: - Private Line Parsers

    private static func parseLine(_ line: String) -> ListeningPort? {
        if line.contains("(LISTEN)") {
            return parseLsofLine(line)
        }

        let columns = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !columns.isEmpty else { return nil }

        let firstLower = columns[0].lowercased()
        if firstLower == "listen" || (columns.count >= 5 && columns[1].lowercased() == "listen") {
            return parseSSLine(line, columns: columns)
        }

        if firstLower.hasPrefix("tcp"), columns.last?.lowercased() == "listen" {
            return parseNetstatLine(columns: columns)
        }

        return nil
    }

    private static func parseSSLine(_ line: String, columns: [String]) -> ListeningPort? {
        let localIndex = columns[0].lowercased() == "listen" ? 3 : 4
        guard columns.count > localIndex else { return nil }
        guard let (address, port) = parseEndpoint(columns[localIndex], allowDotSeparator: false) else {
            return nil
        }
        let processName = extractSSProcessName(from: line)
        return ListeningPort(port: port, address: address, processName: processName)
    }

    private static func parseLsofLine(_ line: String) -> ListeningPort? {
        let columns = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard columns.count >= 4, let listenIdx = columns.lastIndex(of: "(LISTEN)"), listenIdx >= 1 else {
            return nil
        }

        let endpointToken = columns[listenIdx - 1]
        guard let (address, port) = parseEndpoint(endpointToken, allowDotSeparator: false) else {
            return nil
        }

        let pidSearchEnd = min(listenIdx, 6)
        let pidIdx = (1..<pidSearchEnd).first(where: { Int(columns[$0]) != nil }) ?? 1
        let joinedCommand = columns[0..<pidIdx].joined(separator: " ")
        let rawCommand = unescapeLsofCommand(joinedCommand)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let processName = rawCommand.isEmpty ? nil : rawCommand

        return ListeningPort(port: port, address: address, processName: processName)
    }

    private static func unescapeLsofCommand(_ raw: String) -> String {
        guard raw.contains("\\x") else { return raw }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(raw.utf8.count)
        var index = raw.startIndex
        while index < raw.endIndex {
            if raw[index] == "\\",
               let xIdx = raw.index(index, offsetBy: 1, limitedBy: raw.endIndex),
               xIdx < raw.endIndex,
               raw[xIdx] == "x",
               let h1Idx = raw.index(index, offsetBy: 2, limitedBy: raw.endIndex),
               let h2Idx = raw.index(index, offsetBy: 3, limitedBy: raw.endIndex),
               h2Idx < raw.endIndex,
               let byte = UInt8(String(raw[h1Idx...h2Idx]), radix: 16)
            {
                bytes.append(byte)
                index = raw.index(after: h2Idx)
            } else {
                for b in String(raw[index]).utf8 {
                    bytes.append(b)
                }
                index = raw.index(after: index)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func parseNetstatLine(columns: [String]) -> ListeningPort? {
        guard columns.count >= 5 else { return nil }
        guard let (address, port) = parseEndpoint(columns[3], allowDotSeparator: true) else {
            return nil
        }
        return ListeningPort(port: port, address: address, processName: nil)
    }

    private static func extractSSProcessName(from line: String) -> String? {
        guard let usersRange = line.range(of: "users:((\"") else { return nil }
        let remainder = line[usersRange.upperBound...]
        guard let closingQuote = remainder.firstIndex(of: "\"") else { return nil }
        let name = String(remainder[..<closingQuote]).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private static func parseEndpoint(_ raw: String, allowDotSeparator: Bool) -> (address: String, port: UInt16)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Bracketed IPv6: [::1]:5173 or [::ffff:127.0.0.1]:8000
        if trimmed.hasPrefix("["), let closeBracket = trimmed.range(of: "]:") {
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket.lowerBound])
            let portString = String(trimmed[closeBracket.upperBound...])
            guard let port = UInt16(portString), port > 0 else { return nil }
            return (host, port)
        }

        let colonIdx = trimmed.lastIndex(of: ":")
        let dotIdx = allowDotSeparator ? trimmed.lastIndex(of: ".") : nil

        let separatorIdx: String.Index?
        if let dotIdx, colonIdx == nil || dotIdx > colonIdx! {
            separatorIdx = dotIdx
        } else {
            separatorIdx = colonIdx
        }

        guard let splitIdx = separatorIdx else { return nil }
        let host = String(trimmed[..<splitIdx])
        let portString = String(trimmed[trimmed.index(after: splitIdx)...])
        guard !host.isEmpty, let port = UInt16(portString), port > 0 else { return nil }
        return (host, port)
    }

    private static func shouldReplace(existing: ListeningPort, with candidate: ListeningPort) -> Bool {
        let existingHasName = !(existing.processName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let candidateHasName = !(candidate.processName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if existingHasName != candidateHasName {
            return candidateHasName
        }

        // Prefer loopback addresses over wildcard binds when process metadata is equal.
        let isLoopback: (String) -> Bool = { addr in
            addr == "127.0.0.1" || addr == "::1" || addr == "localhost"
        }
        return !isLoopback(existing.address) && isLoopback(candidate.address)
    }
}
