import SwiftUI
import SSHKit
import TermUI

/// Trust-on-first-use prompt for a host key not seen before.
struct HostKeyPromptView: View {
    let hostname: String
    let port: Int
    let key: HostKey
    let onTrust: () -> Void
    let onCancel: () -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    nonisolated static func authenticityMessage(hostname: String, port: Int) -> String {
        "The authenticity of \(hostname):\(String(port)) can't be established. Check this fingerprint against your server before trusting it."
    }

    nonisolated static func shouldPinBottomDock(verticalSizeClass: UserInterfaceSizeClass?) -> Bool {
        verticalSizeClass != .compact
    }

    var body: some View {
        let pinBottomDock = Self.shouldPinBottomDock(verticalSizeClass: verticalSizeClass)

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "key.viewfinder")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(palette.proBrandAmber)
                        .accessibilityHidden(true)

                    Text("New host")
                        .font(.title2.bold())

                    Text(verbatim: Self.authenticityMessage(hostname: hostname, port: port))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                FingerprintCard(
                    title: "Host Key",
                    keyType: key.type.rawValue,
                    fingerprint: key.fingerprint
                )

                if !pinBottomDock {
                    actionButtons
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: 480, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pinBottomDock {
                VStack(spacing: 0) {
                    Divider()
                    actionButtons
                        .frame(maxWidth: 480)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 16)
                        .frame(maxWidth: .infinity)
                }
                .background(.bar)
            }
        }
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            Button {
                AppHaptics.impact(.medium)
                onTrust()
            } label: {
                Text("Trust")
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.proBrandAmberButtonInk)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.proBrandAmber)
            .controlSize(.large)

            Button(role: .cancel) {
                AppHaptics.impact(.light)
                onCancel()
            } label: {
                Text("Cancel")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }
}
