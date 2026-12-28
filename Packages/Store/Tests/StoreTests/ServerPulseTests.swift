import Foundation
import XCTest
@testable import Store

final class ServerPulseTests: XCTestCase {
    // MARK: - Snapshot Command Structure

    func testSnapshotCommandIsSingleLineAndIncludesPortableProbes() {
        let cmd = ServerPulseHelper.snapshotCommand()
        XCTAssertFalse(cmd.contains("\n"))
        XCTAssertFalse(cmd.contains("\r"))
        XCTAssertTrue(cmd.contains("uname -s -r -m"))
        XCTAssertTrue(cmd.contains("/proc/uptime"))
        XCTAssertTrue(cmd.contains("/proc/loadavg"))
        XCTAssertTrue(cmd.contains("/proc/stat"))
        XCTAssertTrue(cmd.contains("/proc/meminfo"))
        XCTAssertTrue(cmd.contains("vm_stat"))
        XCTAssertTrue(cmd.contains("df -Pk /"))
        XCTAssertTrue(cmd.contains("docker ps -a --format '{{.ID}}\\t{{.Names}}\\t{{.Image}}\\t{{.State}}\\t{{.Status}}'"))
        XCTAssertTrue(cmd.contains(ServerPulseHelper.unameBeginMarker))
        XCTAssertTrue(cmd.contains(ServerPulseHelper.dockerEndMarker))
    }

    // MARK: - Linux Snapshot Parsing

    func testParseLinuxSnapshotWithDockerAndHighUtilization() throws {
        let raw = """
        Welcome to Ubuntu 24.04.1 LTS (MOTD noise before markers)
        \(ServerPulseHelper.unameBeginMarker)
        Linux 6.8.0-45-generic x86_64
        HOSTNAME=prod-api-01
        OS_PRETTY="Ubuntu 24.04.1 LTS"
        \(ServerPulseHelper.unameEndMarker)
        \(ServerPulseHelper.uptimeBeginMarker)
        PROC_UPTIME=1232540.42 4829102.11
        PROC_LOADAVG=1.42 0.98 0.75 2/418 29182
         14:22:01 up 14 days,  6:22,  1 user,  load average: 1.42, 0.98, 0.75
        \(ServerPulseHelper.uptimeEndMarker)
        \(ServerPulseHelper.cpuBeginMarker)
        CPU_CORES=8
        PROC_STAT_1=cpu  10000 100 3000 86800 100 0 0 0 0 0
        PROC_STAT_2=cpu  10150 100 3050 87580 120 0 0 0 0 0
        \(ServerPulseHelper.cpuEndMarker)
        \(ServerPulseHelper.memBeginMarker)
        MemTotal:       32883712 kB
        MemFree:         1024000 kB
        MemAvailable:    4274880 kB
        Buffers:          512000 kB
        Cached:          2800000 kB
        SwapTotal:       4194304 kB
        SwapFree:        3145728 kB
        \(ServerPulseHelper.memEndMarker)
        \(ServerPulseHelper.diskBeginMarker)
        Filesystem     1024-blocks      Used Available Capacity Mounted on
        /dev/nvme0n1p1   209715200 199229440  10485760      95% /
        \(ServerPulseHelper.diskEndMarker)
        \(ServerPulseHelper.portsBeginMarker)
        State  Recv-Q Send-Q Local Address:Port Peer Address:Port Process
        LISTEN 0      128          0.0.0.0:22        0.0.0.0:*     users:(("sshd",pid=812,fd=3))
        LISTEN 0      511        127.0.0.1:3000      0.0.0.0:*     users:(("node",pid=4120,fd=21))
        LISTEN 0      128        127.0.0.1:5432      0.0.0.0:*     users:(("postgres",pid=1104,fd=6))
        \(ServerPulseHelper.portsEndMarker)
        \(ServerPulseHelper.dockerBeginMarker)
        DOCKER_PRESENT=1
        DOCKER_OK=1
        c9012f3a11bb\tworker-queue\tghcr.io/acme/worker:1.4\texited\tExited (0) 2 hours ago
        a1b2c3d4e5f6\tapi-gateway\tnginx:1.27-alpine\trunning\tUp 14 days (healthy)
        f7e6d5c4b3a2\tredis-cache\tredis:7-alpine\trunning\tUp 3 hours (unhealthy)
        \(ServerPulseHelper.dockerEndMarker)
        """

        let snapshot = ServerPulseHelper.parseSnapshot(from: raw)
        XCTAssertEqual(snapshot.hostname, "prod-api-01")
        XCTAssertEqual(snapshot.osName, "Ubuntu 24.04.1 LTS")
        XCTAssertEqual(snapshot.kernel, "Linux 6.8.0-45-generic")
        XCTAssertEqual(snapshot.architecture, "x86_64")
        XCTAssertEqual(snapshot.uptimeText, "14d 6h 22m")
        XCTAssertEqual(snapshot.loadAverage, ServerLoadAverage(one: 1.42, five: 0.98, fifteen: 0.75))
        XCTAssertEqual(snapshot.loadAverage?.formatted, "1.42 · 0.98 · 0.75")
        XCTAssertEqual(snapshot.cpuCores, 8)
        // Total delta = 1000, idle+iowait delta = (87580+120) - (86800+100) = 800 -> busy = 200 -> 20.0%
        XCTAssertEqual(try XCTUnwrap(snapshot.cpuUsagePercent), 20.0, accuracy: 0.01)

        let memory = try XCTUnwrap(snapshot.memory)
        XCTAssertEqual(memory.totalBytes, 32_883_712 * 1024)
        XCTAssertEqual(memory.availableBytes, 4_274_880 * 1024)
        XCTAssertEqual(memory.usedBytes, (32_883_712 - 4_274_880) * 1024)
        XCTAssertEqual(memory.swapTotalBytes, 4_194_304 * 1024)
        XCTAssertEqual(memory.swapUsedBytes, 1_048_576 * 1024)
        // ~87% RAM used -> warning (>85%, <95%)
        XCTAssertEqual(memory.severity, .warning)

        let disk = try XCTUnwrap(snapshot.disk)
        XCTAssertEqual(disk.filesystem, "/dev/nvme0n1p1")
        XCTAssertEqual(disk.mountPoint, "/")
        XCTAssertEqual(disk.totalBytes, 209_715_200 * 1024)
        XCTAssertEqual(disk.usedBytes, 199_229_440 * 1024)
        XCTAssertEqual(disk.availableBytes, 10_485_760 * 1024)
        // 95% disk used -> critical (>=95%)
        XCTAssertEqual(disk.severity, .critical)

        // SSH port 22 excluded, dev port 3000 sorted ahead of 5432
        XCTAssertEqual(snapshot.listeningPorts.map(\.port), [3000, 5432])
        XCTAssertEqual(snapshot.listeningPorts.first?.processName, "node")

        XCTAssertTrue(snapshot.isDockerPresent)
        XCTAssertTrue(snapshot.isDockerAccessible)
        XCTAssertEqual(snapshot.dockerContainers.count, 3)
        // Running containers sorted first alphabetically, exited last
        XCTAssertEqual(snapshot.dockerContainers.map(\.name), ["api-gateway", "redis-cache", "worker-queue"])
        XCTAssertTrue(snapshot.dockerContainers[0].isRunning)
        XCTAssertFalse(snapshot.dockerContainers[0].isUnhealthy)
        XCTAssertTrue(snapshot.dockerContainers[1].isRunning)
        XCTAssertTrue(snapshot.dockerContainers[1].isUnhealthy)
        XCTAssertFalse(snapshot.dockerContainers[2].isRunning)
    }

    // MARK: - macOS (Darwin) Snapshot Parsing

    func testParseDarwinSnapshotWithoutDocker() throws {
        let raw = [
            ServerPulseHelper.unameBeginMarker,
            "Darwin 24.3.0 arm64",
            "HOSTNAME=mac-studio.local",
            "OS_PRETTY=macOS 15.3.1",
            ServerPulseHelper.unameEndMarker,
            ServerPulseHelper.uptimeBeginMarker,
            "DARWIN_BOOT={ sec = 1735000000, usec = 0 } Thu Dec 24 00:00:00 2026 NOW=1735013500",
            "DARWIN_LOADAVG={ 2.15 1.80 1.45 }",
            ServerPulseHelper.uptimeEndMarker,
            ServerPulseHelper.cpuBeginMarker,
            "CPU_CORES=12",
            "CPU usage: 10.25% user, 4.75% sys, 85.00% idle",
            ServerPulseHelper.cpuEndMarker,
            ServerPulseHelper.memBeginMarker,
            "DARWIN_MEMSIZE=34359738368",
            "Mach Virtual Memory Statistics: (page size of 16384 bytes)",
            "Pages free:                              820000.",
            "Pages active:                            600000.",
            "Pages inactive:                          500000.",
            "Pages speculative:                        20000.",
            "Pages throttled:                              0.",
            "Pages wired down:                        250000.",
            "Pages purgeable:                          50000.",
            "Pages occupied by compressor:            100000.",
            ServerPulseHelper.memEndMarker,
            ServerPulseHelper.diskBeginMarker,
            "Filesystem     1024-blocks      Used Available Capacity Mounted on",
            "/dev/disk3s5     971350180 410000000 561350180      43% /System/Volumes/Data",
            ServerPulseHelper.diskEndMarker,
            ServerPulseHelper.portsBeginMarker,
            "COMMAND   PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME",
            "bun     91820  dev   19u  IPv4 0x1234567890abcdef      0t0  TCP 127.0.0.1:5173 (LISTEN)",
            ServerPulseHelper.portsEndMarker,
            ServerPulseHelper.dockerBeginMarker,
            "DOCKER_PRESENT=0",
            ServerPulseHelper.dockerEndMarker,
        ].joined(separator: "\r\n")

        let snapshot = ServerPulseHelper.parseSnapshot(from: raw)
        XCTAssertEqual(snapshot.hostname, "mac-studio.local")
        XCTAssertEqual(snapshot.osName, "macOS 15.3.1")
        XCTAssertEqual(snapshot.kernel, "Darwin 24.3.0")
        XCTAssertEqual(snapshot.architecture, "arm64")
        // 13,500 seconds = 3h 45m
        XCTAssertEqual(snapshot.uptimeSeconds, 13_500)
        XCTAssertEqual(snapshot.uptimeText, "3h 45m")
        XCTAssertEqual(snapshot.loadAverage, ServerLoadAverage(one: 2.15, five: 1.80, fifteen: 1.45))
        XCTAssertEqual(snapshot.cpuCores, 12)
        XCTAssertEqual(try XCTUnwrap(snapshot.cpuUsagePercent), 15.0, accuracy: 0.01)

        // (600,000 + 250,000 + 100,000 - 50,000) * 16,384 = 900,000 * 16,384 = 14,745,600,000 bytes
        let memory = try XCTUnwrap(snapshot.memory)
        XCTAssertEqual(memory.totalBytes, 34_359_738_368)
        XCTAssertEqual(memory.usedBytes, 14_745_600_000)
        XCTAssertEqual(memory.availableBytes, 34_359_738_368 - 14_745_600_000)
        XCTAssertEqual(memory.severity, .healthy)

        let disk = try XCTUnwrap(snapshot.disk)
        XCTAssertEqual(disk.mountPoint, "/")
        XCTAssertEqual(disk.filesystem, "/dev/disk3s5")
        XCTAssertEqual(disk.severity, .healthy)

        XCTAssertEqual(snapshot.listeningPorts.map(\.port), [5173])
        XCTAssertFalse(snapshot.isDockerPresent)
        XCTAssertFalse(snapshot.isDockerAccessible)
        XCTAssertTrue(snapshot.dockerContainers.isEmpty)
    }

    // MARK: - Legacy / Fallback Parsers & Threshold Boundaries

    func testLegacyMeminfoFreeFallbackUptimeAndDockerPermissionDenied() throws {
        let raw = """
        \(ServerPulseHelper.unameBeginMarker)
        Linux 3.10.0-1160.el7.x86_64 x86_64
        legacy-box
        \(ServerPulseHelper.unameEndMarker)
        \(ServerPulseHelper.uptimeBeginMarker)
         09:15:42 up 5 days, 42 min,  2 users,  load average: 0,35, 0,20, 0,15
        \(ServerPulseHelper.uptimeEndMarker)
        \(ServerPulseHelper.memBeginMarker)
        MemTotal:        8000000 kB
        MemFree:          500000 kB
        Buffers:          200000 kB
        Cached:          1000000 kB
        SReclaimable:     100000 kB
        Shmem:            300000 kB
        \(ServerPulseHelper.memEndMarker)
        \(ServerPulseHelper.diskBeginMarker)
        Filesystem          1024-blocks    Used Available Capacity Mounted on
        overlay pool/root      50000000 42600000   7400000      86% /
        \(ServerPulseHelper.diskEndMarker)
        \(ServerPulseHelper.dockerBeginMarker)
        DOCKER_PRESENT=1
        DOCKER_OK=0
        \(ServerPulseHelper.dockerEndMarker)
        """

        let snapshot = ServerPulseHelper.parseSnapshot(from: raw)
        XCTAssertEqual(snapshot.hostname, "legacy-box")
        XCTAssertEqual(snapshot.osName, "Linux")
        XCTAssertEqual(snapshot.uptimeText, "5 days, 42 min")
        XCTAssertEqual(snapshot.loadAverage, ServerLoadAverage(one: 0.35, five: 0.20, fifteen: 0.15))

        // Available = 500k + (200k + 1000k + 100k - 300k) = 1,500,000 kB -> Used = 6,500,000 kB (81.25% -> healthy)
        let memory = try XCTUnwrap(snapshot.memory)
        XCTAssertEqual(memory.availableBytes, 1_500_000 * 1024)
        XCTAssertEqual(memory.usedBytes, 6_500_000 * 1024)
        XCTAssertEqual(memory.severity, .healthy)

        // Filesystem with space ("overlay pool/root"), 85.2% used -> warning (>85%)
        let disk = try XCTUnwrap(snapshot.disk)
        XCTAssertEqual(disk.filesystem, "overlay pool/root")
        XCTAssertEqual(disk.severity, .warning)

        XCTAssertTrue(snapshot.isDockerPresent)
        XCTAssertFalse(snapshot.isDockerAccessible)
        XCTAssertTrue(snapshot.dockerContainers.isEmpty)
    }

    func testMetricSeverityBoundariesAndFormatters() {
        XCTAssertEqual(ServerMetricSeverity.classify(usedFraction: 0.0), .healthy)
        XCTAssertEqual(ServerMetricSeverity.classify(usedFraction: 0.85), .healthy)
        XCTAssertEqual(ServerMetricSeverity.classify(usedFraction: 0.851), .warning)
        XCTAssertEqual(ServerMetricSeverity.classify(usedFraction: 0.949), .warning)
        XCTAssertEqual(ServerMetricSeverity.classify(usedFraction: 0.95), .critical)
        XCTAssertEqual(ServerMetricSeverity.classify(usedFraction: 1.0), .critical)

        XCTAssertEqual(ServerPulseHelper.formatUptime(seconds: 0), "< 1m")
        XCTAssertEqual(ServerPulseHelper.formatUptime(seconds: 59), "< 1m")
        XCTAssertEqual(ServerPulseHelper.formatUptime(seconds: 720), "12m")
        XCTAssertEqual(ServerPulseHelper.formatUptime(seconds: 13_500), "3h 45m")
        XCTAssertEqual(ServerPulseHelper.formatUptime(seconds: 90_060), "1d 1h 1m")

        XCTAssertEqual(ServerPulseHelper.formatBytes(512), "512 B")
        XCTAssertEqual(ServerPulseHelper.formatBytes(512 * 1024 * 1024), "512 MB")
        XCTAssertEqual(ServerPulseHelper.formatBytes(16 * 1024 * 1024 * 1024), "16.0 GB")
    }

    // MARK: - Docker Command Validation & Shell Injection Safety

    func testDockerCommandsValidateIdentifiersAndRejectInjection() {
        XCTAssertEqual(
            ServerPulseHelper.dockerActionCommand(action: .start, containerID: "a1b2c3d4e5f6"),
            "PATH=\"$PATH:/usr/local/bin:/opt/homebrew/bin:/usr/sbin:/sbin\" docker start -- 'a1b2c3d4e5f6'"
        )
        XCTAssertEqual(
            ServerPulseHelper.dockerActionCommand(action: .restart, containerID: "my_web-app.1"),
            "PATH=\"$PATH:/usr/local/bin:/opt/homebrew/bin:/usr/sbin:/sbin\" docker restart -- 'my_web-app.1'"
        )
        XCTAssertEqual(
            ServerPulseHelper.dockerLogsCommand(containerID: "postgres_16", tailLines: 99_999),
            "PATH=\"$PATH:/usr/local/bin:/opt/homebrew/bin:/usr/sbin:/sbin\" docker logs --tail 2000 -- 'postgres_16' 2>&1"
        )
        XCTAssertEqual(
            ServerPulseHelper.dockerLogsCommand(containerID: "postgres_16", tailLines: 0),
            "PATH=\"$PATH:/usr/local/bin:/opt/homebrew/bin:/usr/sbin:/sbin\" docker logs --tail 1 -- 'postgres_16' 2>&1"
        )

        let unsafeIDs = [
            "",
            "   ",
            "-f",
            "--privileged",
            ".leading-dot",
            "_leading-underscore",
            "bad; rm -rf /",
            "bad$(whoami)",
            "bad`id`",
            "bad/slash",
            "bad space",
            "bad\nnewline",
            String(repeating: "a", count: 129),
        ]
        for unsafe in unsafeIDs {
            XCTAssertFalse(
                ServerPulseHelper.isValidContainerIdentifier(unsafe),
                "Expected unsafe container ID to be rejected: \(unsafe.debugDescription)"
            )
            XCTAssertNil(ServerPulseHelper.dockerActionCommand(action: .stop, containerID: unsafe))
            XCTAssertNil(ServerPulseHelper.dockerLogsCommand(containerID: unsafe))
        }
    }

    // MARK: - PinnedHostsStore & Calm Host Section Partitioning

    func testPinnedHostsStorePersistenceAndSectionPartitioning() throws {
        let suiteName = "com.peculiarengineer.termapp.tests.pinned.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(PinnedHostsStore.userDefaultsKey, "hosts.pinnedIDs")
        XCTAssertTrue(PinnedHostsStore.loadPinnedIDs(defaults: defaults).isEmpty)

        let idA = UUID()
        let idB = UUID()
        let idC = UUID()
        let idD = UUID()

        let afterPinA = PinnedHostsStore.togglePin(for: idA, defaults: defaults)
        XCTAssertEqual(afterPinA, [idA])
        XCTAssertEqual(PinnedHostsStore.loadPinnedIDs(defaults: defaults), [idA])

        let afterPinB = PinnedHostsStore.setPinned(true, for: idB, defaults: defaults)
        XCTAssertEqual(afterPinB, [idA, idB])

        // Partitioning keeps a pinned+connected host exclusively in `pinned` (never duplicated in `connected`).
        let all = [idA, idB, idC, idD]
        let partitioned = PinnedHostsStore.partition(
            all,
            id: { $0 },
            pinnedIDs: afterPinB,
            connectedIDs: [idA, idC]
        )
        XCTAssertEqual(partitioned.pinned, [idA, idB])
        XCTAssertEqual(partitioned.connected, [idC])
        XCTAssertEqual(partitioned.sshHosts, [idD])

        // Unpinning & removal update UserDefaults cleanly.
        let afterUnpinA = PinnedHostsStore.togglePin(for: idA, defaults: defaults)
        XCTAssertEqual(afterUnpinA, [idB])
        let afterRemoveB = PinnedHostsStore.remove(hostID: idB, defaults: defaults)
        XCTAssertTrue(afterRemoveB.isEmpty)
        XCTAssertTrue(PinnedHostsStore.loadPinnedIDs(defaults: defaults).isEmpty)
    }
}
