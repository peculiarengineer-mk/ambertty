import SwiftUI
import TermUI
import UIKit

/// Three-page Apple Pro Dark welcome tour shown on first launch and replayable from Settings.
struct WelcomeSheetView: View {
    enum HighlightTint: Sendable, Equatable {
        case amber
        case green
        case cyan
        case mint
        case purple
        case blue
    }

    struct WelcomeHighlight: Identifiable, Sendable, Equatable {
        let id: String
        let symbolName: String
        let tint: HighlightTint
        let title: String
        let detail: String
    }

    struct WelcomePage: Identifiable, Sendable, Equatable {
        let id: Int
        let eyebrow: String
        let heroSymbol: String
        let heroTint: HighlightTint
        let title: String
        let subtitle: String
        let highlights: [WelcomeHighlight]
    }

    nonisolated static let pages: [WelcomePage] = [
        WelcomePage(
            id: 0,
            eyebrow: "Security First",
            heroSymbol: "lock.shield.fill",
            heroTint: .green,
            title: "Post-Quantum SSH & Hardware Keys",
            subtitle: "Modern cryptography and hardware-backed identity across iPhone, iPad & Mac — with every credential kept under your control.",
            highlights: [
                WelcomeHighlight(
                    id: "pq-kex",
                    symbolName: "atom",
                    tint: .green,
                    title: "ML-KEM-768 Post-Quantum KEX",
                    detail: "Hybrid mlkem768x25519 key exchange protects sessions alongside modern AEAD ciphers."
                ),
                WelcomeHighlight(
                    id: "hardware-keys",
                    symbolName: "cpu",
                    tint: .amber,
                    title: "Secure Enclave P-256 & Ed25519",
                    detail: "Generate hardware-bound Secure Enclave keys or sync Ed25519 identities across iPhone, iPad & Mac via iCloud Keychain."
                ),
                WelcomeHighlight(
                    id: "faceid-lock",
                    symbolName: "faceid",
                    tint: .cyan,
                    title: "Face ID Lock & Privacy Veil",
                    detail: "Lock the app with Face ID, Touch ID, or passcode and blur active terminals in the App Switcher."
                ),
                WelcomeHighlight(
                    id: "zero-telemetry",
                    symbolName: "eye.slash.fill",
                    tint: .mint,
                    title: "Zero Telemetry",
                    detail: "No analytics SDKs, no tracking servers, and local Keychain secrets never leave your Apple devices."
                ),
            ]
        ),
        WelcomePage(
            id: 1,
            eyebrow: "AI Agent Cockpit",
            heroSymbol: "sparkles",
            heroTint: .amber,
            title: "Parallel AI Agent Cockpit",
            subtitle: "Spawn parallel coding agents in isolated Git worktrees, dictate prompts by voice, and ship GitHub PRs from anywhere.",
            highlights: [
                WelcomeHighlight(
                    id: "worktree-agents",
                    symbolName: "arrow.triangle.branch",
                    tint: .amber,
                    title: "Git Worktree Parallel Agents",
                    detail: "Run Claude Code, Antigravity (agy), and Codex in persistent tmux sessions and isolated Git worktrees."
                ),
                WelcomeHighlight(
                    id: "voice-questions",
                    symbolName: "waveform.and.mic",
                    tint: .purple,
                    title: "Voice Dictation & Interactive Questions",
                    detail: "Dictate prompts hands-free, attach screenshots, and answer multi-choice agent questions in one tap."
                ),
                WelcomeHighlight(
                    id: "github-pr-diffs",
                    symbolName: "arrow.triangle.pull",
                    tint: .blue,
                    title: "1-Tap GitHub PR Creation & Diffs",
                    detail: "Inspect unified Git diffs and workspace artifacts, commit changes, and open GitHub PRs with a single tap."
                ),
                WelcomeHighlight(
                    id: "dev-preview",
                    symbolName: "safari.fill",
                    tint: .green,
                    title: "1-Tap Dev Previews & Live Alerts",
                    detail: "Auto-tunnel listening ports over -L for live previews and get notified when an agent needs input."
                ),
            ]
        ),
        WelcomePage(
            id: 2,
            eyebrow: "Desktop & Cloud",
            heroSymbol: "display",
            heroTint: .cyan,
            title: "VNC Desktop, SFTP & Cloud",
            subtitle: "Control remote desktops, transfer files, forward ports, and manage cloud servers seamlessly across iPhone, iPad & Mac.",
            highlights: [
                WelcomeHighlight(
                    id: "vnc-desktop",
                    symbolName: "display",
                    tint: .amber,
                    title: "VNC Remote Desktop",
                    detail: "Connect directly or over SSH tunnels with automatic display matching and precision trackpad gestures."
                ),
                WelcomeHighlight(
                    id: "cloud-infra",
                    symbolName: "cloud.fill",
                    tint: .cyan,
                    title: "DigitalOcean & Cloudflare",
                    detail: "Provision Droplets, push SSH keys, edit Cloudflare DNS records, and inspect Zero Trust Tunnels."
                ),
                WelcomeHighlight(
                    id: "sftp-tunnels",
                    symbolName: "folder.fill",
                    tint: .blue,
                    title: "SFTP Streaming & Local -L Tunnels",
                    detail: "Stream large SFTP transfers, preview code and logs, and auto-start localhost port forwards."
                ),
                WelcomeHighlight(
                    id: "universal-apple",
                    symbolName: "laptopcomputer.and.iphone",
                    tint: .green,
                    title: "Universal on iPhone, iPad & Mac",
                    detail: "Adaptive multi-pane workspaces, hardware keyboard shortcuts, and iCloud sync across your Apple devices."
                ),
            ]
        ),
    ]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @State private var currentPage = 0
    @State private var pageViewportHeights: [Int: CGFloat] = [:]
    @State private var pageContentHeights: [Int: CGFloat] = [:]

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var isLastPage: Bool { currentPage >= Self.pages.count - 1 }
    private var isCompactHeight: Bool { verticalSizeClass == .compact }

    private func resolvedTint(_ rawTint: HighlightTint) -> Color {
        switch rawTint {
        case .amber: palette.proBrandAmber
        case .green: palette.healthy
        case .cyan: .cyan
        case .mint: .mint
        case .purple: .purple
        case .blue: .blue
        }
    }

    private var cardFill: Color {
        palette.isDark ? palette.cardFill : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var cardStroke: Color {
        palette.borderSubtle
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            TabView(selection: $currentPage) {
                ForEach(Self.pages) { page in
                    pageView(page)
                        .tag(page.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            bottomBar
        }
        .background(palette.surfaceCanvas.ignoresSafeArea())
        .onChange(of: currentPage) { _, _ in
            AppHaptics.impact(.light)
        }
    }

    private var topBar: some View {
        HStack {
            Text("\(currentPage + 1) of \(Self.pages.count)")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(theme.secondaryForegroundColor)
                .accessibilityLabel("Page \(currentPage + 1) of \(Self.pages.count)")

            Spacer()

            Button("Skip") {
                AppHaptics.impact(.light)
                dismiss()
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(theme.secondaryForegroundColor)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
            .opacity(isLastPage ? 0 : 1)
            .disabled(isLastPage)
            .accessibilityHidden(isLastPage)
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    private func pageView(_ page: WelcomePage) -> some View {
        let viewportHeight = pageViewportHeights[page.id] ?? 0
        let contentHeight = pageContentHeights[page.id] ?? 0
        let overflows = viewportHeight > 0 && contentHeight > viewportHeight + 2

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: isCompactHeight ? 10 : 14) {
                VStack(spacing: isCompactHeight ? 6 : 8) {
                    let heroTint = resolvedTint(page.heroTint)
                    SquircleIcon(
                        symbolName: page.heroSymbol,
                        tint: heroTint,
                        fillOpacity: theme.isDark ? 0.22 : 0.14,
                        rimOpacity: 0.45,
                        size: isCompactHeight ? 44 : 52
                    )

                    Text(page.eyebrow)
                        .font(.caption2.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(0.6)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .foregroundStyle(heroTint)
                        .background(heroTint.opacity(theme.isDark ? 0.18 : 0.12), in: Capsule())

                    Text(page.title)
                        .font(.title3.bold())
                        .foregroundStyle(theme.foregroundColor)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(page.subtitle)
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryForegroundColor)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(page.highlights.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider()
                        }
                        highlightRow(item)
                            .padding(.top, index == 0 ? 0 : 9)
                            .padding(.bottom, index == page.highlights.count - 1 ? 0 : 9)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(cardFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(cardStroke, lineWidth: 1)
                )
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 20)
            .padding(.top, 2)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                pageContentHeights[page.id] = newHeight
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            pageViewportHeights[page.id] = newHeight
        }
        .overlay(alignment: .bottom) {
            if overflows {
                LinearGradient(
                    colors: [palette.surfaceCanvas.opacity(0), palette.surfaceCanvas],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 24)
                .allowsHitTesting(false)
            }
        }
    }

    private func highlightRow(_ item: WelcomeHighlight) -> some View {
        HStack(alignment: .top, spacing: 11) {
            SquircleIcon(
                symbolName: item.symbolName,
                tint: resolvedTint(item.tint),
                fillOpacity: theme.isDark ? 0.20 : 0.14,
                rimOpacity: 0.36,
                size: 32
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.foregroundColor)
                    .fixedSize(horizontal: false, vertical: true)

                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(theme.secondaryForegroundColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var pageIndicator: some View {
        HStack(spacing: 8) {
            ForEach(Self.pages) { page in
                let isSelected = page.id == currentPage
                Capsule()
                    .fill(
                        isSelected
                            ? palette.proBrandAmber
                            : theme.secondaryForegroundColor.opacity(theme.isDark ? 0.35 : 0.28)
                    )
                    .frame(width: isSelected ? 20 : 8, height: 8)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: currentPage)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(currentPage + 1) of \(Self.pages.count)")
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            pageIndicator

            Button {
                if isLastPage {
                    AppHaptics.notify(.success)
                    dismiss()
                } else {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        currentPage = min(currentPage + 1, Self.pages.count - 1)
                    }
                }
            } label: {
                Text(isLastPage ? "Get Started" : "Continue")
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.proBrandAmberButtonInk)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(palette.proBrandAmber)
        }
        .frame(maxWidth: 480)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
    }
}
