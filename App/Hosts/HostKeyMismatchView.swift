import SwiftUI
import SSHKit
import TermUI

/// Full-screen block shown when a server's key differs from the stored one. Nothing is sent to the server.
struct HostKeyMismatchView: View {
    let hostname: String
    let port: Int
    let stored: String
    let presented: HostKey
    let onReplace: () -> Void
    let onClose: () -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @State private var confirming = false

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    nonisolated static func hostDisplay(hostname: String, port: Int) -> String {
        port == 22 ? hostname : "\(hostname):\(String(port))"
    }

    nonisolated static func warningMessage(hostname: String, port: Int) -> String {
        "The key for \(hostname):\(String(port)) does not match the one you trusted. The connection was blocked. This can mean the server was rebuilt, or that someone is intercepting your connection."
    }

    nonisolated static func shouldPinBottomDock(verticalSizeClass: UserInterfaceSizeClass?) -> Bool {
        verticalSizeClass != .compact
    }

    private var hostDisplay: String {
        Self.hostDisplay(hostname: hostname, port: port)
    }

    var body: some View {
        let pinBottomDock = Self.shouldPinBottomDock(verticalSizeClass: verticalSizeClass)

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)

                    Text("Host key changed")
                        .font(.title2.bold())
                        .foregroundStyle(.red)

                    Text(verbatim: Self.warningMessage(hostname: hostname, port: port))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                FingerprintCard(title: "Stored", fingerprint: stored)

                FingerprintCard(
                    title: "Presented",
                    keyType: presented.type.rawValue,
                    fingerprint: presented.fingerprint,
                    accent: .red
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
        .alert("Replace the stored key for \(hostDisplay)?", isPresented: $confirming) {
            Button("Replace stored key", role: .destructive, action: onReplace)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only do this if you know the server's key changed.")
        }
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            Button {
                AppHaptics.impact(.light)
                onClose()
            } label: {
                Text("Close")
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.proBrandAmberButtonInk)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.proBrandAmber)
            .controlSize(.large)

            Button(role: .destructive) {
                AppHaptics.impact(.medium)
                confirming = true
            } label: {
                Text("Replace stored key")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }
}
