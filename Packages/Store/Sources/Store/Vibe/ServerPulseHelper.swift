import Foundation

/// Persists pinned `Host` UUIDs in `UserDefaults` (`hosts.pinnedIDs`) and partitions host lists into calm sections.
public enum PinnedHostsStore {
    public static let userDefaultsKey = "hosts.pinnedIDs"

    /// Loads the set of pinned host UUIDs from `defaults`.
    public static func loadPinnedIDs(defaults: UserDefaults = .standard) -> Set<UUID> {
        if let strings = defaults.stringArray(forKey: userDefaultsKey) {
            return Set(strings.compactMap(UUID.init(uuidString:)))
        }
        if let data = defaults.data(forKey: userDefaultsKey),
           let strings = try? JSONDecoder().decode([String].self, from: data) {
            return Set(strings.compactMap(UUID.init(uuidString:)))
        }
        return []
    }

    /// Saves the set of pinned host UUIDs to `defaults` in deterministic sorted order.
    public static func savePinnedIDs(_ ids: Set<UUID>, defaults: UserDefaults = .standard) {
        let sorted = ids.map(\.uuidString).sorted()
        defaults.set(sorted, forKey: userDefaultsKey)
    }

    /// Toggles the pinned state of `hostID`, persists to `defaults`, and returns the updated set.
    @discardableResult
    public static func togglePin(for hostID: UUID, defaults: UserDefaults = .standard) -> Set<UUID> {
        var ids = loadPinnedIDs(defaults: defaults)
        if ids.contains(hostID) {
            ids.remove(hostID)
        } else {
            ids.insert(hostID)
        }
        savePinnedIDs(ids, defaults: defaults)
        return ids
    }

    /// Explicitly pins or unpins `hostID`, persists to `defaults`, and returns the updated set.
    @discardableResult
    public static func setPinned(_ isPinned: Bool, for hostID: UUID, defaults: UserDefaults = .standard) -> Set<UUID> {
        var ids = loadPinnedIDs(defaults: defaults)
        if isPinned {
            ids.insert(hostID)
        } else {
            ids.remove(hostID)
        }
        savePinnedIDs(ids, defaults: defaults)
        return ids
    }

    /// Removes `hostID` from pinned hosts (e.g. upon host deletion) and returns the updated set.
    @discardableResult
    public static func remove(hostID: UUID, defaults: UserDefaults = .standard) -> Set<UUID> {
        setPinned(false, for: hostID, defaults: defaults)
    }

    /// Partitions hosts into mutually exclusive `pinned`, `connected`, and `sshHosts` groups while preserving input order.
    public static func partition<Item>(
        _ items: [Item],
        id: (Item) -> UUID,
        pinnedIDs: Set<UUID>,
        connectedIDs: Set<UUID>
    ) -> (pinned: [Item], connected: [Item], sshHosts: [Item]) {
        var pinned: [Item] = []
        var connected: [Item] = []
        var sshHosts: [Item] = []

        for item in items {
            let itemID = id(item)
            if pinnedIDs.contains(itemID) {
                pinned.append(item)
            } else if connectedIDs.contains(itemID) {
                connected.append(item)
            } else {
                sshHosts.append(item)
            }
        }

        return (pinned, connected, sshHosts)
    }
}

/// Utilization threshold tier used to tint memory and disk progress bars (`> 85%` warning, `>= 95%` critical).
public enum ServerMetricSeverity: String, Sendable, Equatable, Hashable {
    case healthy
    case warning
    case critical

    public static func classify(usedFraction: Double) -> ServerMetricSeverity {
        if usedFraction >= 0.95 {
            return .critical
        }
        if usedFraction > 0.85 {
            return .warning
        }
        return .healthy
    }
}

/// 1-minute, 5-minute, and 15-minute system load averages.
public struct ServerLoadAverage: Sendable, Equatable, Hashable {
    public let one: Double
    public let five: Double
    public let fifteen: Double

    public init(one: Double, five: Double, fifteen: Double) {
        self.one = one
        self.five = five
        self.fifteen = fifteen
    }

    public var formatted: String {
        String(
            format: "%.2f · %.2f · %.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            one,
            five,
            fifteen
        )
    }
}

/// Snapshot of physical RAM (and optional swap) utilization on a remote host.
public struct ServerMemoryMetrics: Sendable, Equatable, Hashable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let availableBytes: UInt64
    public let swapTotalBytes: UInt64
    public let swapUsedBytes: UInt64

    public init(
        totalBytes: UInt64,
        usedBytes: UInt64,
        availableBytes: UInt64,
        swapTotalBytes: UInt64 = 0,
        swapUsedBytes: UInt64 = 0
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
        self.swapTotalBytes = swapTotalBytes
        self.swapUsedBytes = swapUsedBytes
    }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    public var usedPercent: Double {
        usedFraction * 100.0
    }

    public var severity: ServerMetricSeverity {
        ServerMetricSeverity.classify(usedFraction: usedFraction)
    }
}

/// Snapshot of root filesystem (`df -Pk /`) capacity and free space on a remote host.
public struct ServerDiskMetrics: Sendable, Equatable, Hashable {
    public let filesystem: String
    public let mountPoint: String
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let availableBytes: UInt64

    public init(
        filesystem: String,
        mountPoint: String,
        totalBytes: UInt64,
        usedBytes: UInt64,
        availableBytes: UInt64
    ) {
        self.filesystem = filesystem
        self.mountPoint = mountPoint
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
    }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    public var usedPercent: Double {
        usedFraction * 100.0
    }

    public var severity: ServerMetricSeverity {
        ServerMetricSeverity.classify(usedFraction: usedFraction)
    }
}

/// Single Docker container reported by `docker ps -a`.
public struct ServerDockerContainer: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let image: String
    public let state: String
    public let status: String

    public init(
        id: String,
        name: String,
        image: String,
        state: String,
        status: String
    ) {
        self.id = id
        self.name = name
        self.image = image
        self.state = state
        self.status = status
    }

    public var normalizedState: String {
        state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var isRunning: Bool {
        normalizedState == "running"
    }

    public var isTransitioning: Bool {
        normalizedState == "restarting"
    }

    public var isUnhealthy: Bool {
        status.localizedCaseInsensitiveContains("(unhealthy)") || normalizedState == "dead"
    }
}

/// Lifecycle action supported on a remote Docker container over SSH `exec`.
public enum DockerContainerAction: String, Sendable, CaseIterable, Equatable {
    case start
    case stop
    case restart

    public var displayTitle: String {
        switch self {
        case .start: "Start"
        case .stop: "Stop"
        case .restart: "Restart"
        }
    }
}

/// Complete zero-install health, disk/memory, port, and Docker snapshot parsed from a single SSH `exec` round-trip.
public struct ServerPulseSnapshot: Sendable, Equatable {
    public let hostname: String
    public let osName: String
    public let kernel: String
    public let architecture: String
    public let uptimeSeconds: TimeInterval?
    public let uptimeText: String
    public let loadAverage: ServerLoadAverage?
    public let cpuCores: Int?
    public let cpuUsagePercent: Double?
    public let memory: ServerMemoryMetrics?
    public let disk: ServerDiskMetrics?
    public let listeningPorts: [ListeningPort]
    public let isDockerPresent: Bool
    public let isDockerAccessible: Bool
    public let dockerContainers: [ServerDockerContainer]

    public init(
        hostname: String = "",
        osName: String = "",
        kernel: String = "",
        architecture: String = "",
        uptimeSeconds: TimeInterval? = nil,
        uptimeText: String = "",
        loadAverage: ServerLoadAverage? = nil,
        cpuCores: Int? = nil,
        cpuUsagePercent: Double? = nil,
        memory: ServerMemoryMetrics? = nil,
        disk: ServerDiskMetrics? = nil,
        listeningPorts: [ListeningPort] = [],
        isDockerPresent: Bool = false,
        isDockerAccessible: Bool = false,
        dockerContainers: [ServerDockerContainer] = []
    ) {
        self.hostname = hostname
        self.osName = osName
        self.kernel = kernel
        self.architecture = architecture
        self.uptimeSeconds = uptimeSeconds
        self.uptimeText = uptimeText
        self.loadAverage = loadAverage
        self.cpuCores = cpuCores
        self.cpuUsagePercent = cpuUsagePercent
        self.memory = memory
        self.disk = disk
        self.listeningPorts = listeningPorts
        self.isDockerPresent = isDockerPresent
        self.isDockerAccessible = isDockerAccessible
        self.dockerContainers = dockerContainers
    }
}

/// Pure, portable POSIX/Linux + macOS command builder and parser for zero-install Server Pulse & Docker inspection.
public enum ServerPulseHelper {
    public static let unameBeginMarker = "TERMAPP_PULSE_UNAME_BEGIN"
    public static let unameEndMarker = "TERMAPP_PULSE_UNAME_END"
    public static let uptimeBeginMarker = "TERMAPP_PULSE_UPTIME_BEGIN"
    public static let uptimeEndMarker = "TERMAPP_PULSE_UPTIME_END"
    public static let cpuBeginMarker = "TERMAPP_PULSE_CPU_BEGIN"
    public static let cpuEndMarker = "TERMAPP_PULSE_CPU_END"
    public static let memBeginMarker = "TERMAPP_PULSE_MEM_BEGIN"
    public static let memEndMarker = "TERMAPP_PULSE_MEM_END"
    public static let diskBeginMarker = "TERMAPP_PULSE_DISK_BEGIN"
    public static let diskEndMarker = "TERMAPP_PULSE_DISK_END"
    public static let portsBeginMarker = "TERMAPP_PULSE_PORTS_BEGIN"
    public static let portsEndMarker = "TERMAPP_PULSE_PORTS_END"
    public static let dockerBeginMarker = "TERMAPP_PULSE_DOCKER_BEGIN"
    public static let dockerEndMarker = "TERMAPP_PULSE_DOCKER_END"

    private static let remoteToolPath = "$PATH:/usr/local/bin:/opt/homebrew/bin:/usr/sbin:/sbin"

    // MARK: - Command Builders

    /// Builds a single-line POSIX command gathering system info, uptime/load, CPU/RAM, `df -Pk /`, listening ports, and optional Docker containers.
    public static func snapshotCommand() -> String {
        let portsCmd = ListeningPortsHelper.listListeningPortsCommand()
        let parts: [String] = [
            "LC_ALL=C; PATH=\"\(remoteToolPath)\"; export LC_ALL PATH",
            "printf '\(unameBeginMarker)\\n'",
            "uname -s -r -m 2>/dev/null || uname -a 2>/dev/null || true",
            "printf 'HOSTNAME=%s\\n' \"$(hostname 2>/dev/null || uname -n 2>/dev/null || true)\"",
            "if [ -r /etc/os-release ]; then (_pretty=$(. /etc/os-release 2>/dev/null && printf '%s' \"${PRETTY_NAME:-$NAME}\"); [ -n \"$_pretty\" ] && printf 'OS_PRETTY=%s\\n' \"$_pretty\"); elif command -v sw_vers >/dev/null 2>&1; then printf 'OS_PRETTY=%s %s\\n' \"$(sw_vers -productName 2>/dev/null)\" \"$(sw_vers -productVersion 2>/dev/null)\"; fi",
            "printf '\(unameEndMarker)\\n'",
            "printf '\(uptimeBeginMarker)\\n'",
            "if [ -r /proc/uptime ]; then printf 'PROC_UPTIME='; cat /proc/uptime 2>/dev/null; fi",
            "if [ -r /proc/loadavg ]; then printf 'PROC_LOADAVG='; cat /proc/loadavg 2>/dev/null; fi",
            "if [ \"$(uname -s 2>/dev/null)\" = \"Darwin\" ] && command -v sysctl >/dev/null 2>&1; then _bt=$(sysctl -n kern.boottime 2>/dev/null || true); [ -n \"$_bt\" ] && printf 'DARWIN_BOOT=%s NOW=%s\\n' \"$_bt\" \"$(date +%s 2>/dev/null)\"; _la=$(sysctl -n vm.loadavg 2>/dev/null || true); [ -n \"$_la\" ] && printf 'DARWIN_LOADAVG=%s\\n' \"$_la\"; fi",
            "uptime 2>/dev/null || true",
            "printf '\(uptimeEndMarker)\\n'",
            "printf '\(cpuBeginMarker)\\n'",
            "_cores=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || true); [ -n \"$_cores\" ] && printf 'CPU_CORES=%s\\n' \"$_cores\"",
            "if [ -r /proc/stat ]; then printf 'PROC_STAT_1='; head -n 1 /proc/stat 2>/dev/null; sleep 0.15 2>/dev/null || sleep 1 2>/dev/null || true; printf 'PROC_STAT_2='; head -n 1 /proc/stat 2>/dev/null; elif [ \"$(uname -s 2>/dev/null)\" = \"Darwin\" ] && command -v top >/dev/null 2>&1; then top -l 1 -n 0 2>/dev/null | grep -i 'CPU usage' || true; fi",
            "printf '\(cpuEndMarker)\\n'",
            "printf '\(memBeginMarker)\\n'",
            "if [ -r /proc/meminfo ]; then grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SReclaimable|Shmem|SwapTotal|SwapFree):' /proc/meminfo 2>/dev/null || true; elif [ \"$(uname -s 2>/dev/null)\" = \"Darwin\" ]; then printf 'DARWIN_MEMSIZE=%s\\n' \"$(sysctl -n hw.memsize 2>/dev/null || true)\"; vm_stat 2>/dev/null || true; elif command -v free >/dev/null 2>&1; then free -k 2>/dev/null || true; fi",
            "printf '\(memEndMarker)\\n'",
            "printf '\(diskBeginMarker)\\n'",
            "if [ \"$(uname -s 2>/dev/null)\" = \"Darwin\" ] && [ -d /System/Volumes/Data ]; then df -Pk /System/Volumes/Data 2>/dev/null || df -Pk / 2>/dev/null || true; else df -Pk / 2>/dev/null || true; fi",
            "printf '\(diskEndMarker)\\n'",
            "printf '\(portsBeginMarker)\\n'",
            portsCmd,
            "printf '\(portsEndMarker)\\n'",
            "printf '\(dockerBeginMarker)\\n'",
            "if command -v docker >/dev/null 2>&1; then printf 'DOCKER_PRESENT=1\\n'; if _dout=$(docker ps -a --format '{{.ID}}\\t{{.Names}}\\t{{.Image}}\\t{{.State}}\\t{{.Status}}' 2>/dev/null); then printf 'DOCKER_OK=1\\n%s\\n' \"$_dout\"; else printf 'DOCKER_OK=0\\n'; fi; else printf 'DOCKER_PRESENT=0\\n'; fi",
            "printf '\(dockerEndMarker)\\n'",
        ]
        return parts.joined(separator: "; ")
    }

    /// Validates that a Docker container ID or name contains only safe Docker identifier characters and does not start with `-`.
    public static func isValidContainerIdentifier(_ identifier: String) -> Bool {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return false }
        guard let first = trimmed.unicodeScalars.first,
              Self.isASCIIAlphaNumeric(first) else {
            return false
        }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            Self.isASCIIAlphaNumeric(scalar)
                || scalar == "_"
                || scalar == "."
                || scalar == "-"
        }
    }

    /// Builds a shell-safe Docker lifecycle command (`start`, `stop`, `restart`), returning `nil` if `containerID` is invalid.
    public static func dockerActionCommand(
        action: DockerContainerAction,
        containerID: String
    ) -> String? {
        let trimmed = containerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidContainerIdentifier(trimmed) else { return nil }
        return "PATH=\"\(remoteToolPath)\" docker \(action.rawValue) -- \(shellQuote(trimmed))"
    }

    /// Builds a shell-safe `docker logs --tail N` command merging stdout and stderr, returning `nil` if `containerID` is invalid.
    public static func dockerLogsCommand(
        containerID: String,
        tailLines: Int = 200
    ) -> String? {
        let trimmed = containerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidContainerIdentifier(trimmed) else { return nil }
        let clampedTail = min(max(tailLines, 1), 2000)
        return "PATH=\"\(remoteToolPath)\" docker logs --tail \(clampedTail) -- \(shellQuote(trimmed)) 2>&1"
    }

    // MARK: - Snapshot Parser

    /// Parses raw stdout from `snapshotCommand()` into a structured `ServerPulseSnapshot`.
    public static func parseSnapshot(from output: String) -> ServerPulseSnapshot {
        let normalized = output.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let allLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        let unameLines = extractSection(from: allLines, begin: unameBeginMarker, end: unameEndMarker)
        let uptimeLines = extractSection(from: allLines, begin: uptimeBeginMarker, end: uptimeEndMarker)
        let cpuLines = extractSection(from: allLines, begin: cpuBeginMarker, end: cpuEndMarker)
        let memLines = extractSection(from: allLines, begin: memBeginMarker, end: memEndMarker)
        let diskLines = extractSection(from: allLines, begin: diskBeginMarker, end: diskEndMarker)
        let portsLines = extractSection(from: allLines, begin: portsBeginMarker, end: portsEndMarker)
        let dockerLines = extractSection(from: allLines, begin: dockerBeginMarker, end: dockerEndMarker)

        let unameInfo = parseUnameSection(unameLines)
        let uptimeInfo = parseUptimeSection(uptimeLines)
        let cpuInfo = parseCPUSection(cpuLines)
        let memory = parseMemorySection(memLines)
        let disk = parseDiskSection(diskLines)
        let listeningPorts = ListeningPortsHelper.parseListeningPorts(
            from: portsLines.joined(separator: "\n"),
            includeSSH: false
        )
        let dockerInfo = parseDockerSection(dockerLines)

        return ServerPulseSnapshot(
            hostname: unameInfo.hostname,
            osName: unameInfo.osName,
            kernel: unameInfo.kernel,
            architecture: unameInfo.architecture,
            uptimeSeconds: uptimeInfo.seconds,
            uptimeText: uptimeInfo.text,
            loadAverage: uptimeInfo.loadAverage,
            cpuCores: cpuInfo.cores,
            cpuUsagePercent: cpuInfo.usagePercent,
            memory: memory,
            disk: disk,
            listeningPorts: listeningPorts,
            isDockerPresent: dockerInfo.isPresent,
            isDockerAccessible: dockerInfo.isAccessible,
            dockerContainers: dockerInfo.containers
        )
    }

    // MARK: - Formatting Helpers

    /// Formats an uptime duration in seconds into a compact human-readable label (e.g. `14d 6h 22m`, `3h 45m`, `12m`).
    public static func formatUptime(seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds))
        if clamped < 60 {
            return "< 1m"
        }
        let totalMinutes = clamped / 60
        let minutes = totalMinutes % 60
        let totalHours = totalMinutes / 60
        let hours = totalHours % 24
        let days = totalHours / 24

        if days > 0 {
            return "\(days)d \(hours)h \(minutes)m"
        }
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m"
    }

    /// Formats byte counts deterministically using binary (1024-base) units (`MB`, `GB`, `TB`).
    public static func formatBytes(_ bytes: UInt64) -> String {
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        let tb = gb * 1024.0
        let value = Double(bytes)
        let posix = Locale(identifier: "en_US_POSIX")

        if value >= tb {
            return String(format: "%.1f TB", locale: posix, value / tb)
        }
        if value >= gb {
            return String(format: "%.1f GB", locale: posix, value / gb)
        }
        if value >= mb {
            return String(format: "%.0f MB", locale: posix, value / mb)
        }
        if value >= kb {
            return String(format: "%.0f KB", locale: posix, value / kb)
        }
        return "\(bytes) B"
    }

    // MARK: - Private Section Parsers

    private static func extractSection(from lines: [String], begin: String, end: String) -> [String] {
        guard let startIdx = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == begin }) else {
            return []
        }
        let afterStart = lines.index(after: startIdx)
        guard afterStart < lines.endIndex else { return [] }
        if let endIdx = lines[afterStart...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == end }) {
            return Array(lines[afterStart..<endIdx])
        }
        return Array(lines[afterStart...])
    }

    private static func parseUnameSection(_ lines: [String]) -> (
        hostname: String,
        osName: String,
        kernel: String,
        architecture: String
    ) {
        var hostname = ""
        var osPretty = ""
        var unameLine = ""

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let value = stripPrefix("HOSTNAME=", from: trimmed) {
                hostname = value.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let value = stripPrefix("OS_PRETTY=", from: trimmed) {
                osPretty = unquote(value)
            } else if unameLine.isEmpty {
                unameLine = trimmed
            } else if hostname.isEmpty {
                hostname = trimmed
            }
        }

        var sysname = ""
        var kernel = ""
        var architecture = ""

        let tokens = unameLine.split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.count >= 3 {
            sysname = tokens[0]
            if tokens.count == 3 {
                kernel = "\(tokens[0]) \(tokens[1])"
                architecture = tokens[2]
            } else {
                kernel = "\(tokens[0]) \(tokens[2])"
                architecture = tokens.last ?? ""
            }
        } else if tokens.count == 2 {
            sysname = tokens[0]
            kernel = "\(tokens[0]) \(tokens[1])"
        } else if tokens.count == 1 {
            sysname = tokens[0]
            kernel = tokens[0]
        }

        let resolvedOS: String
        if !osPretty.isEmpty {
            resolvedOS = osPretty
        } else if sysname == "Darwin" {
            resolvedOS = "macOS"
        } else {
            resolvedOS = sysname
        }

        return (hostname, resolvedOS, kernel, architecture)
    }

    private static func parseUptimeSection(_ lines: [String]) -> (
        seconds: TimeInterval?,
        text: String,
        loadAverage: ServerLoadAverage?
    ) {
        var uptimeSeconds: TimeInterval?
        var loadAverage: ServerLoadAverage?
        var fallbackUptimeLine = ""

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let procUptime = stripPrefix("PROC_UPTIME=", from: trimmed) {
                let firstToken = procUptime.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                if let secs = parseDouble(firstToken), secs >= 0 {
                    uptimeSeconds = secs
                }
            } else if let procLoad = stripPrefix("PROC_LOADAVG=", from: trimmed) {
                let parts = procLoad.split(whereSeparator: \.isWhitespace).map(String.init)
                if parts.count >= 3,
                   let one = parseDouble(parts[0]),
                   let five = parseDouble(parts[1]),
                   let fifteen = parseDouble(parts[2]) {
                    loadAverage = ServerLoadAverage(one: one, five: five, fifteen: fifteen)
                }
            } else if let darwinBoot = stripPrefix("DARWIN_BOOT=", from: trimmed) {
                if uptimeSeconds == nil, let secs = parseDarwinBootUptime(darwinBoot) {
                    uptimeSeconds = secs
                }
            } else if let darwinLoad = stripPrefix("DARWIN_LOADAVG=", from: trimmed) {
                if loadAverage == nil, let parsed = parseDarwinLoadAverage(darwinLoad) {
                    loadAverage = parsed
                }
            } else if fallbackUptimeLine.isEmpty {
                fallbackUptimeLine = trimmed
            }
        }

        if loadAverage == nil, !fallbackUptimeLine.isEmpty {
            loadAverage = parseUptimeCommandLoadAverage(fallbackUptimeLine)
        }

        let uptimeText: String
        if let uptimeSeconds {
            uptimeText = formatUptime(seconds: uptimeSeconds)
        } else if !fallbackUptimeLine.isEmpty {
            uptimeText = parseUptimeCommandDurationText(fallbackUptimeLine)
        } else {
            uptimeText = ""
        }

        return (uptimeSeconds, uptimeText, loadAverage)
    }

    private static func parseDarwinBootUptime(_ line: String) -> TimeInterval? {
        guard let secRange = line.range(of: "sec = ") else { return nil }
        let afterSec = line[secRange.upperBound...]
        let bootToken = afterSec.prefix(while: \.isNumber)
        guard let bootSec = Int64(bootToken), bootSec > 0 else { return nil }

        guard let nowRange = line.range(of: "NOW=") else { return nil }
        let afterNow = line[nowRange.upperBound...]
        let nowToken = afterNow.prefix(while: \.isNumber)
        guard let nowSec = Int64(nowToken), nowSec >= bootSec else { return nil }

        return TimeInterval(nowSec - bootSec)
    }

    private static func parseDarwinLoadAverage(_ raw: String) -> ServerLoadAverage? {
        let cleaned = raw
            .replacingOccurrences(of: "{", with: " ")
            .replacingOccurrences(of: "}", with: " ")
        let parts = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count >= 3,
              let one = parseDouble(parts[0]),
              let five = parseDouble(parts[1]),
              let fifteen = parseDouble(parts[2]) else {
            return nil
        }
        return ServerLoadAverage(one: one, five: five, fifteen: fifteen)
    }

    private static func parseUptimeCommandLoadAverage(_ line: String) -> ServerLoadAverage? {
        let lower = line.lowercased()
        let markerRange = lower.range(of: "load averages:") ?? lower.range(of: "load average:")
        guard let markerRange else { return nil }
        let tail = String(line[markerRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        let tokens: [String]
        if tail.contains(",") && tail.contains(".") {
            tokens = tail
                .split(whereSeparator: { $0 == "," || $0.isWhitespace })
                .map(String.init)
        } else if tail.filter({ $0 == "," }).count == 2 && !tail.contains(" ") {
            tokens = tail.split(separator: ",").map(String.init)
        } else {
            let spaceSplit = tail.split(whereSeparator: \.isWhitespace).map(String.init)
            if spaceSplit.count >= 3 && spaceSplit.allSatisfy({ $0.hasSuffix(",") || !$0.contains(",") || parseDouble($0.trimmingCharacters(in: CharacterSet(charactersIn: ","))) != nil }) {
                tokens = spaceSplit.map { token in
                    token.hasSuffix(",") ? String(token.dropLast()) : token
                }
            } else {
                tokens = spaceSplit
            }
        }
        guard tokens.count >= 3,
              let one = parseDouble(tokens[0]),
              let five = parseDouble(tokens[1]),
              let fifteen = parseDouble(tokens[2]) else {
            return nil
        }
        return ServerLoadAverage(one: one, five: five, fifteen: fifteen)
    }

    private static func parseUptimeCommandDurationText(_ line: String) -> String {
        guard let upRange = line.range(of: " up ") else {
            return line
        }
        var rest = String(line[upRange.upperBound...])
        if let loadIdx = rest.lowercased().range(of: "load average") {
            rest = String(rest[..<loadIdx.lowerBound])
        }
        var parts = rest
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.lowercased().contains("user") }
        if parts.count > 2 {
            parts = Array(parts.prefix(2))
        }
        return parts.joined(separator: ", ")
    }

    private static func parseCPUSection(_ lines: [String]) -> (cores: Int?, usagePercent: Double?) {
        var cores: Int?
        var stat1: [UInt64]?
        var stat2: [UInt64]?
        var darwinUsage: Double?

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let value = stripPrefix("CPU_CORES=", from: trimmed) {
                if let parsed = Int(value.trimmingCharacters(in: .whitespaces)), parsed > 0 {
                    cores = parsed
                }
            } else if let s1 = stripPrefix("PROC_STAT_1=", from: trimmed) {
                stat1 = parseProcStatLine(s1)
            } else if let s2 = stripPrefix("PROC_STAT_2=", from: trimmed) {
                stat2 = parseProcStatLine(s2)
            } else if trimmed.lowercased().contains("cpu usage:") {
                darwinUsage = parseDarwinTopCPUUsage(trimmed)
            }
        }

        var usagePercent: Double?
        if let stat1, let stat2 {
            usagePercent = computeProcStatCPUUsage(sample1: stat1, sample2: stat2)
        }
        if usagePercent == nil {
            usagePercent = darwinUsage
        }

        return (cores, usagePercent)
    }

    private static func parseProcStatLine(_ raw: String) -> [UInt64]? {
        let tokens = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count >= 5, tokens[0].lowercased() == "cpu" else { return nil }
        // First 8 fields after "cpu": user, nice, system, idle, iowait, irq, softirq, steal.
        // Guest fields (9 & 10) are already included in user/nice by Linux.
        let values = tokens.dropFirst().prefix(8).compactMap(UInt64.init)
        guard values.count >= 4 else { return nil }
        return values
    }

    private static func computeProcStatCPUUsage(sample1: [UInt64], sample2: [UInt64]) -> Double? {
        let count = min(sample1.count, sample2.count)
        guard count >= 4 else { return nil }

        let total1 = sample1.prefix(count).reduce(0, +)
        let total2 = sample2.prefix(count).reduce(0, +)
        guard total2 > total1 else { return nil }

        let idle1 = sample1[3] + (count > 4 ? sample1[4] : 0)
        let idle2 = sample2[3] + (count > 4 ? sample2[4] : 0)

        let totalDelta = total2 - total1
        let idleDelta = idle2 >= idle1 ? (idle2 - idle1) : 0
        let busyDelta = totalDelta >= idleDelta ? (totalDelta - idleDelta) : 0

        return min(100.0, max(0.0, (Double(busyDelta) / Double(totalDelta)) * 100.0))
    }

    private static func parseDarwinTopCPUUsage(_ line: String) -> Double? {
        // Format: "CPU usage: 12.50% user, 6.25% sys, 81.25% idle"
        let segments = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        for segment in segments where segment.lowercased().hasSuffix("idle") {
            let numberToken = segment
                .split(whereSeparator: { $0 == "%" || $0.isWhitespace })
                .first
                .map(String.init) ?? ""
            if let idle = parseDouble(numberToken) {
                return min(100.0, max(0.0, 100.0 - idle))
            }
        }
        return nil
    }

    private static func parseMemorySection(_ lines: [String]) -> ServerMemoryMetrics? {
        var procMemKB: [String: UInt64] = [:]
        var darwinTotalBytes: UInt64?
        var vmPageSize: UInt64 = 4096
        var vmPages: [String: UInt64] = [:]
        var freeCommandLine: [String]?

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let value = stripPrefix("DARWIN_MEMSIZE=", from: trimmed) {
                darwinTotalBytes = UInt64(value.trimmingCharacters(in: .whitespaces))
                continue
            }

            if trimmed.lowercased().contains("page size of"),
               let range = trimmed.lowercased().range(of: "page size of ") {
                let rest = trimmed[range.upperBound...]
                let digits = rest.prefix(while: \.isNumber)
                if let parsed = UInt64(digits), parsed > 0 {
                    vmPageSize = parsed
                }
                continue
            }

            if trimmed.hasPrefix("Mem:") {
                let cols = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
                if cols.count >= 4 {
                    freeCommandLine = cols
                }
                continue
            }

            if let colonIdx = trimmed.firstIndex(of: ":") {
                let key = String(trimmed[..<colonIdx]).trimmingCharacters(in: .whitespaces)
                let valPart = String(trimmed[trimmed.index(after: colonIdx)...])
                    .trimmingCharacters(in: .whitespaces)

                if key.hasPrefix("Mem") || key.hasPrefix("Swap") || key == "Buffers" || key == "Cached" || key == "SReclaimable" || key == "Shmem" {
                    let firstToken = valPart.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                    if let kb = UInt64(firstToken) {
                        procMemKB[key] = kb
                    }
                } else if key.hasPrefix("Pages ") {
                    let cleanedDigits = valPart.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                    if let pages = UInt64(cleanedDigits) {
                        vmPages[key] = pages
                    }
                }
            }
        }

        if let totalKB = procMemKB["MemTotal"], totalKB > 0 {
            let totalBytes = totalKB * 1024
            let availableKB: UInt64
            if let memAvail = procMemKB["MemAvailable"] {
                availableKB = min(totalKB, memAvail)
            } else {
                let freeKB = procMemKB["MemFree"] ?? 0
                let reclaimableRaw = (procMemKB["Buffers"] ?? 0)
                    + (procMemKB["Cached"] ?? 0)
                    + (procMemKB["SReclaimable"] ?? 0)
                let shmem = procMemKB["Shmem"] ?? 0
                let reclaimable = reclaimableRaw > shmem ? (reclaimableRaw - shmem) : 0
                availableKB = min(totalKB, freeKB + reclaimable)
            }
            let availableBytes = availableKB * 1024
            let usedBytes = totalBytes >= availableBytes ? (totalBytes - availableBytes) : 0
            let swapTotalBytes = (procMemKB["SwapTotal"] ?? 0) * 1024
            let swapFreeBytes = (procMemKB["SwapFree"] ?? 0) * 1024
            let swapUsedBytes = swapTotalBytes >= swapFreeBytes ? (swapTotalBytes - swapFreeBytes) : 0

            return ServerMemoryMetrics(
                totalBytes: totalBytes,
                usedBytes: usedBytes,
                availableBytes: availableBytes,
                swapTotalBytes: swapTotalBytes,
                swapUsedBytes: swapUsedBytes
            )
        }

        if let totalBytes = darwinTotalBytes, totalBytes > 0, !vmPages.isEmpty {
            let active = vmPages["Pages active"] ?? 0
            let wired = vmPages["Pages wired down"] ?? 0
            let compressed = vmPages["Pages occupied by compressor"] ?? 0
            let purgeable = vmPages["Pages purgeable"] ?? 0
            let rawUsedPages = active + wired + compressed
            let effectiveUsedPages = rawUsedPages > purgeable ? (rawUsedPages - purgeable) : rawUsedPages
            let usedBytes = min(totalBytes, effectiveUsedPages.multipliedReportingOverflow(by: vmPageSize).overflow ? totalBytes : effectiveUsedPages * vmPageSize)
            let availableBytes = totalBytes - usedBytes

            return ServerMemoryMetrics(
                totalBytes: totalBytes,
                usedBytes: usedBytes,
                availableBytes: availableBytes
            )
        }

        if let cols = freeCommandLine,
           let totalKB = UInt64(cols[1]),
           totalKB > 0 {
            let totalBytes = totalKB * 1024
            if cols.count >= 7, let availKB = UInt64(cols[6]) {
                let availBytes = min(totalBytes, availKB * 1024)
                return ServerMemoryMetrics(
                    totalBytes: totalBytes,
                    usedBytes: totalBytes - availBytes,
                    availableBytes: availBytes
                )
            } else if let usedKB = UInt64(cols[2]) {
                let usedBytes = min(totalBytes, usedKB * 1024)
                return ServerMemoryMetrics(
                    totalBytes: totalBytes,
                    usedBytes: usedBytes,
                    availableBytes: totalBytes - usedBytes
                )
            }
        }

        return nil
    }

    private static func parseDiskSection(_ lines: [String]) -> ServerDiskMetrics? {
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.lowercased().hasPrefix("filesystem") { continue }

            let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 6 else { continue }

            // Locate `<1024-blocks> <Used> <Available> <Capacity%> <Mounted on>`
            for idx in 1...(tokens.count - 5) {
                guard let blocksKB = UInt64(tokens[idx]),
                      blocksKB > 0,
                      let usedKB = UInt64(tokens[idx + 1]),
                      let availKB = UInt64(tokens[idx + 2]),
                      tokens[idx + 3].hasSuffix("%") else {
                    continue
                }
                let filesystem = tokens[0..<idx].joined(separator: " ")
                let rawMount = tokens[(idx + 4)...].joined(separator: " ")
                let mountPoint = rawMount == "/System/Volumes/Data" ? "/" : rawMount
                return ServerDiskMetrics(
                    filesystem: filesystem,
                    mountPoint: mountPoint,
                    totalBytes: blocksKB * 1024,
                    usedBytes: usedKB * 1024,
                    availableBytes: availKB * 1024
                )
            }
        }
        return nil
    }

    private static func parseDockerSection(_ lines: [String]) -> (
        isPresent: Bool,
        isAccessible: Bool,
        containers: [ServerDockerContainer]
    ) {
        var sawPresentMarker = false
        var isPresent = false
        var isAccessible = false
        var containers: [ServerDockerContainer] = []

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let val = stripPrefix("DOCKER_PRESENT=", from: trimmed) {
                sawPresentMarker = true
                isPresent = (val == "1")
                continue
            }
            if let val = stripPrefix("DOCKER_OK=", from: trimmed) {
                isAccessible = (val == "1")
                continue
            }

            let columns = raw.split(separator: "\t", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard columns.count >= 5, !columns[0].isEmpty, !columns[1].isEmpty else { continue }

            containers.append(
                ServerDockerContainer(
                    id: columns[0],
                    name: columns[1],
                    image: columns[2],
                    state: columns[3],
                    status: columns[4...].joined(separator: " ")
                )
            )
        }

        if !sawPresentMarker && !containers.isEmpty {
            isPresent = true
            isAccessible = true
        }

        let sorted = containers.sorted { lhs, rhs in
            let lhsActive = lhs.isRunning || lhs.isTransitioning
            let rhsActive = rhs.isRunning || rhs.isTransitioning
            if lhsActive != rhsActive {
                return lhsActive && !rhsActive
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        return (isPresent, isAccessible, sorted)
    }

    // MARK: - Low-Level String Utilities

    private static func stripPrefix(_ prefix: String, from line: String) -> String? {
        guard line.hasPrefix(prefix) else { return nil }
        return String(line.dropFirst(prefix.count))
    }

    private static func unquote(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count >= 2, (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s.removeFirst()
            s.removeLast()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseDouble(_ raw: String) -> Double? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        return Double(normalized)
    }

    private static func isASCIIAlphaNumeric(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 48 && scalar.value <= 57)
            || (scalar.value >= 65 && scalar.value <= 90)
            || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
