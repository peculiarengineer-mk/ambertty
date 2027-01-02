import Foundation
import Store
import SwiftUI
import TermUI
import UIKit
import XCTest
@testable import TermApp

@MainActor
final class QAIconBundle3HostAndSymbolTests: XCTestCase {
    private func makeIsolatedDefaults(prefix: String) -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "com.peculiarengineer.termapp.tests.iconbundle3.\(prefix).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    // MARK: - 1. HostIconKind Metadata & Codable Round-Trip

    func testHostIconKindCatalogSymbolsAndLabels() throws {
        let allCases = HostIconKind.allCases
        XCTAssertEqual(
            allCases,
            [.server, .mac, .linux, .container, .database, .bastion, .homelab, .cloud]
        )

        XCTAssertEqual(HostIconKind.server.symbolName, "server.rack")
        XCTAssertEqual(HostIconKind.server.displayName, "Server")
        XCTAssertEqual(HostIconKind.server.shortLabel, "Server")

        XCTAssertEqual(HostIconKind.mac.symbolName, "desktopcomputer")
        XCTAssertEqual(HostIconKind.mac.displayName, "Mac")
        XCTAssertEqual(HostIconKind.mac.shortLabel, "Mac")

        XCTAssertEqual(HostIconKind.linux.symbolName, "terminal.fill")
        XCTAssertEqual(HostIconKind.linux.displayName, "Linux")
        XCTAssertEqual(HostIconKind.linux.shortLabel, "Linux")

        XCTAssertEqual(HostIconKind.container.symbolName, "shippingbox.fill")
        XCTAssertEqual(HostIconKind.container.displayName, "Docker / K8s")
        XCTAssertEqual(HostIconKind.container.shortLabel, "Docker")

        XCTAssertEqual(HostIconKind.database.symbolName, "cylinder.split.1x2.fill")
        XCTAssertEqual(HostIconKind.database.displayName, "Database")
        XCTAssertEqual(HostIconKind.database.shortLabel, "Database")

        XCTAssertEqual(HostIconKind.bastion.symbolName, "shield.lefthalf.filled")
        XCTAssertEqual(HostIconKind.bastion.displayName, "Bastion / Jump")
        XCTAssertEqual(HostIconKind.bastion.shortLabel, "Bastion")

        XCTAssertEqual(HostIconKind.homelab.symbolName, "cpu")
        XCTAssertEqual(HostIconKind.homelab.displayName, "Homelab / Pi")
        XCTAssertEqual(HostIconKind.homelab.shortLabel, "Homelab")

        XCTAssertEqual(HostIconKind.cloud.symbolName, "cloud.fill")
        XCTAssertEqual(HostIconKind.cloud.displayName, "Cloud")
        XCTAssertEqual(HostIconKind.cloud.shortLabel, "Cloud")

        let encoded = try JSONEncoder().encode(allCases)
        let decoded = try JSONDecoder().decode([HostIconKind].self, from: encoded)
        XCTAssertEqual(decoded, allCases)
    }

    // MARK: - 2. HostIconClassifier Smart Auto-Classification & Staging Bug Fix

    func testStagingAndStageHostsDoNotClassifyAsDatabase() {
        XCTAssertFalse(HostIconClassifier.databaseTokens.contains("staging"))
        XCTAssertFalse(HostIconClassifier.databaseTokens.contains("stage"))

        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["staging"], label: "staging-web", hostname: "staging-web.internal"),
            .server
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["stage"], label: "Stage API", hostname: "stage-api-01.example.com"),
            .server
        )

        // Explicit database tokens alongside staging still classify as `.database`.
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["staging"], label: "Staging Postgres", hostname: "staging-db.internal"),
            .database
        )
    }

    func testHostIconClassifierCoversAllEightDeveloperCategories() {
        // Bastion / Jump (takes priority even when tagged `prod`)
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["prod"], label: "Prod Bastion", hostname: "bastion.prod.internal"),
            .bastion
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: [], label: "SSH Jump", hostname: "jump01.aws.internal"),
            .bastion
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["gateway"], label: "Edge", hostname: "10.0.0.1"),
            .bastion
        )

        // Database (including numeric suffixes like db01, postgres16, redis2, mariadb)
        XCTAssertEqual(
            HostIconClassifier.classify(tags: [], label: "Primary", hostname: "db01.prod.internal"),
            .database
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["mariadb"], label: "Analytics", hostname: "10.0.4.12"),
            .database
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: [], label: "Cache", hostname: "redis2.cache.internal"),
            .database
        )

        // Container / Kubernetes
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["k8s"], label: "Worker Node", hostname: "node1.internal"),
            .container
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: [], label: "Docker Host", hostname: "podman-runner.example.com"),
            .container
        )

        // Mac (wins over `.local` / `homelab` for `studio.local`, `macbook.local`, `mini.ts.net`)
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["homelab"], label: "Mac Studio", hostname: "studio.local"),
            .mac
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: [], label: "Build Mini", hostname: "mini2.tailnet.ts.net."),
            .mac
        )

        // Homelab / Pi / NAS / mDNS `.local` / Tailscale `.ts.net`
        XCTAssertEqual(
            HostIconClassifier.classify(tags: [], label: "Pi Cluster", hostname: "pi5.local."),
            .homelab
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["synology"], label: "Storage", hostname: "192.168.1.20"),
            .homelab
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: [], label: "Home Box", hostname: "workstation.tail123.ts.net"),
            .homelab
        )

        // Linux / Bare Metal
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["hetzner"], label: "Ubuntu Runner", hostname: "142.132.10.5"),
            .linux
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["nixos"], label: "Core", hostname: "198.51.100.8"),
            .linux
        )

        // Cloud
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["digitalocean"], label: "Droplet", hostname: "167.99.10.20"),
            .cloud
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: [], label: "Worker", hostname: "ec2-54-12-34-56.compute-1.amazonaws.com"),
            .cloud
        )

        // Default / Prod / Web / API / Plain IPv4 & IPv6
        XCTAssertEqual(
            HostIconClassifier.classify(tags: ["prod"], label: "Prod API", hostname: "api.example.com"),
            .server
        )
        XCTAssertEqual(
            HostIconClassifier.classify(tags: [], label: "", hostname: "203.0.113.42"),
            .server
        )
        // IPv6 hex segment `db8` must never falsely trigger `.database`.
        XCTAssertEqual(
            HostIconClassifier.classify(tags: [], label: "IPv6 Host", hostname: "2001:db8::1"),
            .server
        )
    }

    // MARK: - 3. HostIconOverrideStore Dual-Suite Persistence & Deletion Cleanup

    func testHostIconOverrideStoreDualSuiteMirroringWidgetReadAndDeletion() {
        XCTAssertEqual(HostIconOverrideStore.appGroupID, "group.com.peculiarengineer.termapp")
        XCTAssertEqual(HostIconOverrideStore.appGroupID, WidgetSnapshotStore.appGroupID)

        let (appStandard, cleanupAppStandard) = makeIsolatedDefaults(prefix: "appStandard")
        let (appGroup, cleanupAppGroup) = makeIsolatedDefaults(prefix: "appGroup")
        let (widgetStandard, cleanupWidgetStandard) = makeIsolatedDefaults(prefix: "widgetStandard")
        defer {
            cleanupAppStandard()
            cleanupAppGroup()
            cleanupWidgetStandard()
        }

        let hostA = UUID()
        let hostB = UUID()

        var changeNotifications = 0
        let token = NotificationCenter.default.addObserver(
            forName: HostIconOverrideStore.didChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            changeNotifications += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        XCTAssertNil(
            HostIconOverrideStore.override(
                for: hostA,
                primaryDefaults: appStandard,
                sharedDefaults: appGroup
            )
        )

        // Persist overrides from the main app; both standard and App Group defaults must stay mirrored.
        HostIconOverrideStore.setOverride(
            .container,
            for: hostA,
            primaryDefaults: appStandard,
            sharedDefaults: appGroup
        )
        HostIconOverrideStore.setOverride(
            .bastion,
            for: hostB,
            primaryDefaults: appStandard,
            sharedDefaults: appGroup
        )
        XCTAssertGreaterThanOrEqual(changeNotifications, 2)

        XCTAssertEqual(HostIconOverrideStore.override(for: hostA, defaults: appStandard), .container)
        XCTAssertEqual(HostIconOverrideStore.override(for: hostA, defaults: appGroup), .container)
        XCTAssertEqual(HostIconOverrideStore.override(for: hostB, defaults: appStandard), .bastion)
        XCTAssertEqual(HostIconOverrideStore.override(for: hostB, defaults: appGroup), .bastion)

        // Home Screen Widget process has an empty `.standard` suite and reads from the shared App Group suite.
        XCTAssertEqual(
            HostIconOverrideStore.override(
                for: hostA,
                primaryDefaults: widgetStandard,
                sharedDefaults: appGroup
            ),
            .container
        )
        XCTAssertEqual(
            HostIconOverrideStore.loadOverrides(
                primaryDefaults: widgetStandard,
                sharedDefaults: appGroup
            ),
            [hostA: .container, hostB: .bastion]
        )

        // Deleting hostA removes its override from both suites while preserving hostB.
        HostIconOverrideStore.removeOverride(
            for: hostA,
            primaryDefaults: appStandard,
            sharedDefaults: appGroup
        )
        XCTAssertNil(HostIconOverrideStore.override(for: hostA, defaults: appStandard))
        XCTAssertNil(HostIconOverrideStore.override(for: hostA, defaults: appGroup))
        XCTAssertNil(
            HostIconOverrideStore.override(
                for: hostA,
                primaryDefaults: widgetStandard,
                sharedDefaults: appGroup
            )
        )
        XCTAssertEqual(
            HostIconOverrideStore.override(
                for: hostB,
                primaryDefaults: widgetStandard,
                sharedDefaults: appGroup
            ),
            .bastion
        )
    }

    // MARK: - 4. Smoked-Glass Semantic Tints, WCAG Contrast & 1:1 Cross-Surface Parity

    func testSmokedGlassSemanticTintsAvoidAlarmRedAndMeetWCAGContrast() throws {
        let darkCard = TerminalTheme.RGB(0x13, 0x16, 0x1B)
        let lightSurface = TerminalTheme.RGB(0xFF, 0xFF, 0xFF)
        let darkPalette = ProDesign.Palette(theme: .appleProDark)
        let lightPalette = ProDesign.Palette(theme: .light)

        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .server, theme: .appleProDark)), "#FF9F0A")
        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .server, theme: .light), style: .light), "#A84B00")
        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .mac, theme: .appleProDark)), "#64D2FF")
        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .mac, theme: .light), style: .light), "#0071A4")
        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .homelab, theme: .appleProDark)), "#30D158")
        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .homelab, theme: .light), style: .light), "#1E8E3E")
        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .bastion, theme: .light), style: .light), "#9A5B00")
        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .linux, theme: .light), style: .light), "#1D4ED8")
        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .container, theme: .light), style: .light), "#047857")
        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .database, theme: .light), style: .light), "#4338CA")
        XCTAssertEqual(try hexRGB(of: HostIconStyle.tint(for: .cloud, theme: .light), style: .light), "#475569")

        let darkCriticalHex = try hexRGB(of: darkPalette.critical)
        let lightCriticalHex = try hexRGB(of: lightPalette.critical, style: .light)

        for kind in HostIconKind.allCases {
            let darkTint = HostIconStyle.tint(for: kind, theme: .appleProDark)
            let lightTint = HostIconStyle.tint(for: kind, theme: .light)

            let darkHex = try hexRGB(of: darkTint, style: .dark)
            let lightHex = try hexRGB(of: lightTint, style: .light)

            // Never use alarm red (`#FF5B4D` or `palette.critical`) on host icons.
            XCTAssertNotEqual(darkHex, "#FF5B4D", "Kind \(kind) must not use legacy candy alarm red")
            XCTAssertNotEqual(darkHex, darkCriticalHex, "Kind \(kind) must reserve critical red for errors")
            XCTAssertNotEqual(lightHex, lightCriticalHex, "Kind \(kind) must reserve critical red for errors")

            let darkRGB = try themeRGB(of: darkTint, style: .dark)
            let lightRGB = try themeRGB(of: lightTint, style: .light)
            XCTAssertGreaterThanOrEqual(
                darkRGB.contrastRatio(with: darkCard),
                4.5,
                "Dark tint for \(kind.rawValue) (\(darkHex)) should maintain crisp contrast on Smoked Carbon #13161B"
            )
            XCTAssertGreaterThanOrEqual(
                lightRGB.contrastRatio(with: lightSurface),
                4.0,
                "Light tint for \(kind.rawValue) (\(lightHex)) must exceed WCAG 1.4.11 3:1 icon contrast on light cards"
            )
        }
    }

    func testOneToOneIconParityAcrossHostQuickSwitcherAndWidgetSnapshot() throws {
        let (appStandard, cleanupStandard) = makeIsolatedDefaults(prefix: "parityStd")
        let (appGroup, cleanupGroup) = makeIsolatedDefaults(prefix: "parityGroup")
        defer {
            cleanupStandard()
            cleanupGroup()
        }

        let hostID = UUID()
        let host = Host(
            id: hostID,
            label: "staging-web",
            hostname: "staging-web.example.com",
            port: 22,
            username: "deploy",
            tags: ["staging", "prod"]
        )
        let switcherEntry = GlobalQuickSwitcherHostEntry(
            id: hostID,
            label: host.label,
            hostname: host.hostname,
            port: host.port,
            username: host.username,
            tags: host.tags,
            openSessionID: UUID(),
            connectionStatus: .connected
        )
        let widgetSnapshot = WidgetHostSnapshot(
            id: hostID,
            label: host.label,
            hostname: host.hostname,
            username: host.username,
            tags: host.tags
        )

        // Auto-classified state: all 3 surfaces resolve `.server` (`server.rack`, `#FF9F0A`), even when open in ⌘K!
        let autoHost = HostIconStyle.appearance(
            for: host,
            theme: .appleProDark,
            primaryDefaults: appStandard,
            sharedDefaults: appGroup
        )
        let autoSwitcher = GlobalQuickSwitcherView.hostAppearance(
            for: switcherEntry,
            theme: .appleProDark,
            primaryDefaults: appStandard,
            sharedDefaults: appGroup
        )
        let autoWidgetKind = HostIconClassifier.resolve(
            snapshot: widgetSnapshot,
            primaryDefaults: appStandard,
            sharedDefaults: appGroup
        )

        XCTAssertEqual(autoHost.kind, .server)
        XCTAssertEqual(autoSwitcher.kind, .server)
        XCTAssertEqual(autoWidgetKind, .server)
        XCTAssertEqual(autoHost.symbolName, autoSwitcher.symbol)
        XCTAssertEqual(autoHost.symbolName, autoWidgetKind.symbolName)
        XCTAssertEqual(try hexRGB(of: autoHost.tint), try hexRGB(of: autoSwitcher.tint))

        // User overrides `staging-web` to `.container` in HostEditorView: all 3 surfaces immediately match `.container`!
        XCTAssertTrue(
            HostEditorView.persistIconOverride(
                .container,
                for: hostID,
                primaryDefaults: appStandard,
                sharedDefaults: appGroup
            )
        )
        // Repeating the same override reports no redundant change.
        XCTAssertFalse(
            HostEditorView.persistIconOverride(
                .container,
                for: hostID,
                primaryDefaults: appStandard,
                sharedDefaults: appGroup
            )
        )

        let overriddenHost = HostIconStyle.appearance(
            for: host,
            theme: .appleProDark,
            primaryDefaults: appStandard,
            sharedDefaults: appGroup
        )
        let overriddenSwitcher = GlobalQuickSwitcherView.hostAppearance(
            for: switcherEntry,
            theme: .appleProDark,
            primaryDefaults: appStandard,
            sharedDefaults: appGroup
        )
        let overriddenWidgetKind = HostIconClassifier.resolve(
            snapshot: widgetSnapshot,
            primaryDefaults: appStandard,
            sharedDefaults: appGroup
        )
        let widgetRGB = overriddenWidgetKind.rgbComponents(isDark: true)
        let widgetColor = Color(red: widgetRGB.red, green: widgetRGB.green, blue: widgetRGB.blue)

        XCTAssertEqual(overriddenHost.kind, .container)
        XCTAssertEqual(overriddenSwitcher.kind, .container)
        XCTAssertEqual(overriddenWidgetKind, .container)
        XCTAssertEqual(overriddenHost.symbolName, "shippingbox.fill")
        XCTAssertEqual(overriddenSwitcher.symbol, "shippingbox.fill")
        XCTAssertEqual(overriddenWidgetKind.symbolName, "shippingbox.fill")
        XCTAssertEqual(try hexRGB(of: overriddenHost.tint), try hexRGB(of: overriddenSwitcher.tint))
        XCTAssertEqual(try hexRGB(of: overriddenHost.tint), try hexRGB(of: widgetColor))

        // Switching back to `[Auto]` (`nil`) restores automatic classification across all 3 surfaces.
        XCTAssertTrue(
            HostEditorView.persistIconOverride(
                nil,
                for: hostID,
                primaryDefaults: appStandard,
                sharedDefaults: appGroup
            )
        )
        XCTAssertEqual(
            HostEditorView.inferredIconKind(label: "K8s Control Plane", hostname: "10.0.0.10", tags: ["k8s"]),
            .container
        )
        XCTAssertEqual(
            HostIconStyle.resolvedKind(for: host, primaryDefaults: appStandard, sharedDefaults: appGroup),
            .server
        )
    }

    // MARK: - 5. De-Collide `sparkles` Across AmberTTY Pro & AI Agents

    func testAmberTTYProDeCollidesSparklesWithCrownAndCheckmarkSeal() {
        XCTAssertEqual(SettingsView.proBadgeSymbolName(isProUnlocked: false), "crown.fill")
        XCTAssertEqual(SettingsView.proBadgeSymbolName(isProUnlocked: true), "checkmark.seal.fill")

        XCTAssertEqual(ProPaywallView.heroBadgeSymbolName(isUnlocked: false), "crown.fill")
        XCTAssertEqual(ProPaywallView.heroBadgeSymbolName(isUnlocked: true), "checkmark.seal.fill")

        XCTAssertEqual(ProFeatureGateView.unlockCTASymbolName, "crown.fill")

        // Within `ProPaywallView.featureDescriptors`, `"sparkles"` is strictly reserved for AI Agents.
        let sparklesFeatures = ProPaywallView.featureDescriptors.filter { $0.icon == "sparkles" }
        XCTAssertEqual(sparklesFeatures.map(\.id), ["parallel-agents"])
        XCTAssertEqual(GlobalQuickSwitcherSection.agents.symbolName, "sparkles")
    }

    // MARK: - 6. Unified Top-Level Smoked-Glass Pill Toolbar Chrome

    func testUnifiedTopLevelToolbarChromeTokensAndQuickSwitcherNotification() throws {
        let darkChrome = ProToolbarChrome(theme: .appleProDark)
        XCTAssertTrue(darkChrome.isDark)
        XCTAssertEqual(ProToolbarChrome.commandSymbolName, "command")
        XCTAssertEqual(ProToolbarChrome.addSymbolName, "plus")
        XCTAssertEqual(try hexRGB(of: darkChrome.fillColor), "#13161B")
        XCTAssertEqual(try hexRGB(of: darkChrome.borderColor), "#242933")
        XCTAssertEqual(try hexRGB(of: darkChrome.commandIconColor), "#F1F5F9")
        XCTAssertEqual(try hexRGB(of: darkChrome.addIconColor), "#FF9F0A")

        let lightChrome = ProToolbarChrome(theme: .light)
        XCTAssertFalse(lightChrome.isDark)
        XCTAssertEqual(try hexRGB(of: lightChrome.addIconColor, style: .light), "#A84B00")

        let isolatedCenter = NotificationCenter()
        var receivedCount = 0
        let observer = isolatedCenter.addObserver(
            forName: .termOpenQuickSwitcher,
            object: nil,
            queue: nil
        ) { _ in
            receivedCount += 1
        }
        defer { isolatedCenter.removeObserver(observer) }

        ProToolbarChrome.triggerQuickSwitcher(notificationCenter: isolatedCenter)
        XCTAssertEqual(receivedCount, 1)
    }

    // MARK: - Helpers

    private func hexRGB(
        of color: SwiftUI.Color,
        style: UIUserInterfaceStyle = .dark
    ) throws -> String {
        let rgb = try themeRGB(of: color, style: style)
        return String(format: "#%02X%02X%02X", rgb.r, rgb.g, rgb.b)
    }

    private func themeRGB(
        of color: SwiftUI.Color,
        style: UIUserInterfaceStyle = .dark
    ) throws -> TerminalTheme.RGB {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        let traits = UITraitCollection(userInterfaceStyle: style)
        let resolved = UIColor(color).resolvedColor(with: traits)
        XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
        return TerminalTheme.RGB(
            UInt8((r * 255).rounded()),
            UInt8((g * 255).rounded()),
            UInt8((b * 255).rounded())
        )
    }
}
