import SwiftUI
import CoreText
import TermUI
import UIKit

struct SettingsView: View {
    @Environment(AppLockManager.self) private var appLock
    @Environment(ProStore.self) private var proStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("sync.enabled") private var syncEnabled = false
    @AppStorage("sync.lastFallbackMessage") private var syncFallbackMessage = ""
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @AppStorage(AppearanceSettings.fontSizeKey) private var fontSize = AppearanceSettings.defaultFontSize
    @AppStorage(AppearanceSettings.fontFamilyKey) private var fontFamilyRaw = AppearanceSettings.defaultFontFamilyRaw
    @AppStorage(AppearanceSettings.cursorStyleKey) private var cursorStyleRaw = AppearanceSettings.defaultCursorStyleRaw
    @AppStorage(AppearanceSettings.hapticsKey) private var hapticsEnabled = AppearanceSettings.defaultHapticsEnabled
    @AppStorage(AppearanceSettings.keepScreenAwakeKey) private var keepScreenAwake = AppearanceSettings.defaultKeepScreenAwake
    @AppStorage(AgentNotificationManager.notificationsEnabledKey) private var agentNotificationsEnabled = true
    @State private var securityError: String?
    @State private var showingPaywall = false

    private var authState: CloudAuthState { CloudAuthState.shared }
    private var currentTheme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: currentTheme) }
    private var listRowFill: Color {
        palette.isDark ? palette.cardFill : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var cloudTokensSummary: String {
        switch (authState.hasDigitalOceanToken, authState.hasCloudflareToken) {
        case (true, true): "DigitalOcean · Cloudflare"
        case (true, false): "DigitalOcean"
        case (false, true): "Cloudflare"
        case (false, false): "Not configured"
        }
    }
    private var fontFamily: TerminalFontFamily { TerminalFontFamily(rawValue: fontFamilyRaw) ?? .sfMono }
    private var cursorStyle: TerminalCursorStyle { TerminalCursorStyle(rawValue: cursorStyleRaw) ?? .block }

    private var previewFont: Font {
        Font(fontFamily.uiFont(ofSize: CGFloat(fontSize)) as CTFont)
    }

    private var proStatusTitle: String {
        Self.proStatusTitle(for: proStore.activePlan, isTestFlight: proStore.isTestFlight)
    }

    nonisolated static func proBadgeSymbolName(isProUnlocked: Bool) -> String {
        isProUnlocked ? "checkmark.seal.fill" : "crown.fill"
    }

    nonisolated static func proStatusTitle(
        for activePlan: ProStore.ActivePlan,
        isTestFlight: Bool,
        isDebugBuild: Bool = {
            #if DEBUG
            return true
            #else
            return false
            #endif
        }()
    ) -> String {
        switch activePlan {
        case .lifetime:
            return "Pro Unlocked (Lifetime)"
        case .annual:
            return "Pro Unlocked (Annual)"
        case .none:
            if isTestFlight {
                return "Pro Unlocked (TestFlight)"
            }
            if isDebugBuild {
                return "Pro Unlocked (Debug)"
            }
            return "Upgrade to Pro"
        }
    }

    nonisolated static func proTrailingPriceText(
        annualDisplayPrice: String?,
        lifetimeDisplayPrice: String?
    ) -> String {
        if let annualDisplayPrice {
            return "From \(annualDisplayPrice)/yr"
        }
        if let lifetimeDisplayPrice {
            return lifetimeDisplayPrice
        }
        return "From $9.99/yr"
    }

    nonisolated static func requiresRestartForSyncChange(
        syncEnabled: Bool,
        syncEnabledAtLaunch: Bool
    ) -> Bool {
        syncEnabled != syncEnabledAtLaunch
    }

    nonisolated static func shouldShowSyncFallbackNotice(_ message: String) -> Bool {
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static var appLockTitle: String {
        #if targetEnvironment(macCatalyst)
        return "Touch ID / Password Lock"
        #else
        return "Face ID / Passcode Lock"
        #endif
    }

    private static var modifierKeysInstruction: String {
        #if targetEnvironment(macCatalyst)
        return "To use Caps Lock as a modifier key, open System Settings › Keyboard › Keyboard Shortcuts › Modifier Keys."
        #else
        return "To use Caps Lock as a modifier key, open Settings › General › Keyboard › Hardware Keyboard › Modifier Keys."
        #endif
    }

    private static var agentAlertsFooter: String {
        #if targetEnvironment(macCatalyst)
        return "Sends local notifications when an AI agent waits for approval or finishes responding while you are away or on another tab."
        #else
        return "Fires haptics and local notifications when an AI agent waits for approval or finishes responding while you are away or on another tab."
        #endif
    }

    var body: some View {
        Form {
            proSection

            Section {
                NavigationLink {
                    ThemePickerView()
                } label: {
                    AdaptiveKeyValueRow {
                        Text("Theme")
                    } trailing: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(currentTheme.backgroundColor)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.75))
                                .frame(width: 14, height: 14)
                            Text(currentTheme.name)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Picker("Font", selection: $fontFamilyRaw) {
                    ForEach(TerminalFontFamily.allCases) { family in
                        Text(family.rawValue).tag(family.rawValue)
                    }
                }

                Picker("Cursor", selection: $cursorStyleRaw) {
                    ForEach(TerminalCursorStyle.allCases) { style in
                        Text(style.rawValue).tag(style.rawValue)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    AdaptiveKeyValueRow {
                        Text("Font Size")
                    } trailing: {
                        Text(AppearanceSettings.formattedFontSize(fontSize))
                            .font(.subheadline.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 12) {
                        Image(systemName: "textformat.size.smaller")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Slider(
                            value: $fontSize,
                            in: AppearanceSettings.minFontSize...AppearanceSettings.maxFontSize,
                            step: 0.5
                        ) {
                            Text("Font Size")
                        }
                        Image(systemName: "textformat.size.larger")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .bottom, spacing: 0) {
                            Text("dev@prod")
                                .foregroundStyle(currentTheme.ansi[2].color)
                            Text(":~/app$ ")
                                .foregroundStyle(currentTheme.ansi[4].color)
                            Text("ssh -V")
                                .foregroundStyle(currentTheme.foregroundColor)
                            previewCursor
                                .padding(.leading, 2)
                        }
                        Text("OpenSSH_9.9, libssh2 PQ")
                            .foregroundStyle(currentTheme.secondaryForegroundColor)
                    }
                    .font(previewFont)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(currentTheme.backgroundColor, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(
                                currentTheme.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.12),
                                lineWidth: 1
                            )
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Terminal preview: \(fontFamily.rawValue), \(AppearanceSettings.formattedFontSize(fontSize)), \(cursorStyle.rawValue.lowercased()) cursor")
                }
                .padding(.vertical, 4)

                #if !targetEnvironment(macCatalyst)
                Toggle("Haptic Feedback", isOn: $hapticsEnabled)
                    .onChange(of: hapticsEnabled) { _, on in
                        if on { AppHaptics.impact(.light) }
                    }
                #endif

                Toggle("Keep Screen Awake", isOn: $keepScreenAwake)
                    .onChange(of: keepScreenAwake) { _, on in
                        if on { AppHaptics.impact(.light) }
                    }
            } header: {
                Text("Appearance")
            } footer: {
                Text("Keep Screen Awake prevents the screen from dimming or locking while AmberTTY is active.")
            }
            .listRowBackground(listRowFill)

            Section {
                NavigationLink("Command Snippets", destination: SnippetDrawerView(onRun: nil))
            }
            .listRowBackground(listRowFill)

            Section {
                Toggle("Agent Alerts", isOn: $agentNotificationsEnabled)
                    .onChange(of: agentNotificationsEnabled) { _, on in
                        if on {
                            AppHaptics.impact(.light)
                            AgentNotificationManager.shared.requestAuthorizationIfNeeded()
                        }
                    }
            } header: {
                Text("AI Agents")
            } footer: {
                Text(Self.agentAlertsFooter)
            }
            .listRowBackground(listRowFill)

            Section("Cloud") {
                NavigationLink {
                    CloudTokensView(showsDoneButton: false)
                } label: {
                    AdaptiveKeyValueRow {
                        Text("Cloud Tokens")
                    } trailing: {
                        Text(cloudTokensSummary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listRowBackground(listRowFill)

            Section {
                Toggle(Self.appLockTitle, isOn: Binding(
                    get: { appLock.appLockEnabled },
                    set: { enabled in
                        if enabled {
                            Task {
                                if let error = await appLock.enableWithAuthentication() {
                                    securityError = error
                                }
                            }
                        } else {
                            Task {
                                if await appLock.disableWithAuthentication() {
                                    securityError = nil
                                }
                            }
                        }
                    }
                ))
                .disabled(appLock.isAuthenticating)
            } header: {
                Text("Security")
            } footer: {
                Text("Locks AmberTTY on launch and when returning from the background. Terminal screens are always blurred in the App Switcher.")
            }
            .listRowBackground(listRowFill)

            Section {
                Toggle(isOn: $syncEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("iCloud sync")
                        if Self.requiresRestartForSyncChange(
                            syncEnabled: syncEnabled,
                            syncEnabledAtLaunch: AppContainer.syncEnabledAtLaunch
                        ) {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.clockwise.circle.fill")
                                    .font(.caption2.weight(.semibold))
                                Text("Restart Required to Apply")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(palette.warning)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(palette.badgeFill(for: palette.warning), in: Capsule())
                        }
                    }
                }
                .onChange(of: syncEnabled) { _, on in
                    if on {
                        syncFallbackMessage = ""
                    } else {
                        SyncCoordinator.syncTurnedOff()
                    }
                }

                if Self.shouldShowSyncFallbackNotice(syncFallbackMessage) {
                    syncFallbackCallout
                }
            } footer: {
                Text("Syncs saved hosts, saved passwords and trusted host keys through iCloud. Takes effect the next time the app opens. Turning sync off keeps everything on this device and leaves what is already in iCloud in place.")
            }
            .listRowBackground(listRowFill)
            aboutLegalSection
            #if DEBUG
            Section("Debug") {
                NavigationLink("Sync tools", destination: DebugSyncTools())
            }
            .listRowBackground(listRowFill)
            #endif
            Section {
                Text(Self.modifierKeysInstruction)
                    .font(.footnote)
            }
            .listRowBackground(listRowFill)
        }
        .scrollContentBackground(.hidden)
        .background(palette.surfaceCanvas)
        .navigationTitle("Settings")
        .onAppear {
            authState.refresh()
        }
        .alert(
            "App Lock Unavailable",
            isPresented: Binding(get: { securityError != nil }, set: { if !$0 { securityError = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(securityError ?? "")
        }
        .sheet(isPresented: $showingPaywall) {
            ProPaywallView()
                .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: currentTheme))
                .tint(palette.proBrandAmber)
        }
    }

    private var appVersionSummary: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private var aboutLegalSection: some View {
        Section("About & Legal") {
            AdaptiveKeyValueRow {
                Text("Version")
            } trailing: {
                Text(appVersionSummary)
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.secondary)
            }

            externalLinkRow(
                title: "Privacy Policy",
                urlString: "https://github.com/peculiarengineer-mk/ambertty/blob/main/PRIVACY.md"
            )

            externalLinkRow(
                title: "Terms of Use",
                urlString: "https://github.com/peculiarengineer-mk/ambertty/blob/main/TERMS.md"
            )

            externalLinkRow(
                title: "Support & Feedback",
                urlString: "https://github.com/peculiarengineer-mk/ambertty/blob/main/SUPPORT.md"
            )

            externalLinkRow(
                title: "Report an Issue",
                urlString: "https://github.com/peculiarengineer-mk/ambertty/issues"
            )

            NavigationLink("Licences", destination: LicencesView())

            Button("Replay Welcome Guide") {
                AppHaptics.impact(.light)
                NotificationCenter.default.post(name: Notification.Name("TermAppReplayOnboarding"), object: nil)
            }
        }
        .listRowBackground(listRowFill)
    }

    @ViewBuilder
    private func externalLinkRow(title: String, urlString: String) -> some View {
        if let url = URL(string: urlString) {
            Link(destination: url) {
                HStack {
                    Text(title)
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private var proSection: some View {
        Section("AmberTTY Pro") {
            Button {
                AppHaptics.impact(.light)
                showingPaywall = true
            } label: {
                HStack(spacing: 12) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        ProSquircleIcon(
                            symbolName: Self.proBadgeSymbolName(isProUnlocked: proStore.isProUnlocked),
                            tint: proStore.isProUnlocked ? palette.healthy : palette.proBrandAmber,
                            size: .row,
                            theme: currentTheme
                        )
                    }

                    AdaptiveKeyValueRow(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            if dynamicTypeSize.isAccessibilitySize {
                                ProSquircleIcon(
                                    symbolName: Self.proBadgeSymbolName(isProUnlocked: proStore.isProUnlocked),
                                    tint: proStore.isProUnlocked ? palette.healthy : palette.proBrandAmber,
                                    size: .row,
                                    theme: currentTheme
                                )
                                .padding(.bottom, 2)
                            }

                            Text(proStatusTitle)
                                .font(.headline)
                                .foregroundStyle(.primary)

                            Text("AI Agents, VNC Desktop, SFTP, Port Forwarding, DigitalOcean & Cloudflare")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } trailing: {
                        if !proStore.isProUnlocked {
                            Text(
                                Self.proTrailingPriceText(
                                    annualDisplayPrice: proStore.annualProduct?.displayPrice,
                                    lifetimeDisplayPrice: proStore.lifetimeProduct?.displayPrice
                                )
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.proBrandAmber)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        }
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listRowBackground(listRowFill)
    }

    @ViewBuilder
    private var syncFallbackCallout: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.icloud.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.warning)
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("iCloud Sync Turned Off")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)

                    Text(syncFallbackMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)
            }

            HStack {
                Spacer()
                Button("Dismiss") {
                    AppHaptics.impact(.light)
                    syncFallbackMessage = ""
                }
                .buttonStyle(.borderless)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.warning)
                .accessibilityLabel("Dismiss iCloud sync notice")
            }
        }
        .padding(10)
        .background(
            palette.badgeFill(for: palette.warning),
            in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                .strokeBorder(palette.warning.opacity(palette.isDark ? 0.35 : 0.25), lineWidth: 1)
        )
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var previewCursor: some View {
        let cellHeight = max(10, CGFloat(fontSize) * 1.15)
        let cellWidth = max(6, CGFloat(fontSize) * 0.58)
        let stroke = max(2, CGFloat(fontSize) * 0.14)

        switch cursorStyle {
        case .block:
            Rectangle()
                .fill(currentTheme.cursor.color)
                .frame(width: cellWidth, height: cellHeight)
        case .bar:
            Rectangle()
                .fill(currentTheme.cursor.color)
                .frame(width: stroke, height: cellHeight)
        case .underline:
            ZStack(alignment: .bottom) {
                Color.clear
                    .frame(width: cellWidth, height: cellHeight)
                Rectangle()
                    .fill(currentTheme.cursor.color)
                    .frame(width: cellWidth, height: stroke)
            }
        }
    }
}
