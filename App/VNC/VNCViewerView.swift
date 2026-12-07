import SSHKit
import Store
import SwiftData
import SwiftUI
import TermUI
import UIKit
import VNCKit

/// Full-screen VNC remote desktop viewer supporting both SSH `-L` tunneled and direct VNC connections.
struct VNCViewerView: View {
    let connection: SSHConnection?
    let hostID: UUID
    let hostTitle: String
    let savedConnection: VNCSavedConnection?

    init(connection: SSHConnection, hostID: UUID, hostTitle: String) {
        self.connection = connection
        self.hostID = hostID
        self.hostTitle = hostTitle
        self.savedConnection = nil
    }

    init(savedConnection: VNCSavedConnection, tunnelSSHConnection: SSHConnection? = nil) {
        self.connection = tunnelSSHConnection
        self.hostID = savedConnection.id
        self.hostTitle = savedConnection.displayTitle
        self.savedConnection = savedConnection
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Query private var hosts: [Host]
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    @State private var session = VNCTunnelSession()
    @State private var remoteHostInput: String = "127.0.0.1"
    @State private var remotePortInput: String = "5900"
    @State private var viewOnlyToggle: Bool = false
    @State private var detectedPorts: [UInt16] = []
    @State private var isDetectingPorts: Bool = false
    @State private var fitToScreenTrigger: Int = 0
    @State private var interactionMode: VNCInteractionMode = .trackpad
    @State private var isKeyboardActive: Bool = false
    @State private var showingSettingsPopover: Bool = false
    @State private var usernameInput: String = ""
    @State private var passwordInput: String = ""
    @State private var savePasswordToKeychain: Bool = true
    @State private var toastMessage: String?

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var isDirectMode: Bool { connection == nil }

    private var isConnected: Bool {
        if case .connected = session.state { return true }
        return false
    }

    private var connectedResolutionText: String? {
        if case .connected(_, let width, let height) = session.state, width > 0, height > 0 {
            return "\(width)×\(height)"
        }
        return nil
    }

    private var optionalDesktopName: String? {
        if case .connected(let desktopName, _, _) = session.state {
            let trimmed = desktopName.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedHost = hostTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed.caseInsensitiveCompare(trimmedHost) != .orderedSame {
                return trimmed
            }
            return nil
        }
        return "\(session.remoteHost):\(session.remotePort)"
    }

    private var isCompactWidth: Bool {
        horizontalSizeClass == .compact
    }

    private var parsedPort: UInt16? {
        guard let raw = Int(remotePortInput.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return VNCHostConfig.validPort(raw)
    }

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                ZStack {
                    if isConnected {
                        VNCCanvasView(
                            image: session.currentImage,
                            viewOnly: session.viewOnly,
                            interactionMode: interactionMode,
                            fitToScreenTrigger: fitToScreenTrigger,
                            onPointer: { x, y, mask in
                                session.sendPointer(x: x, y: y, buttonMask: mask)
                            }
                        )
                        .ignoresSafeArea(.container, edges: [.leading, .trailing])
                    } else {
                        preConnectView
                    }

                    // Hidden UIKeyInput proxy for software & hardware keyboard forwarding.
                    if isConnected && !session.viewOnly {
                        VNCKeyboardProxyView(
                            isActive: $isKeyboardActive,
                            onText: { text in
                                session.sendText(text)
                            },
                            onSpecialKey: { special in
                                session.sendSpecialKey(special)
                            },
                            onKeyEvent: { keysym, down in
                                session.sendKey(keysym: keysym, down: down)
                            }
                        )
                        .frame(width: 1, height: 1)
                        .opacity(0.001)
                        .allowsHitTesting(false)
                    }

                    if let toastMessage {
                        VStack {
                            Spacer()
                            Text(toastMessage)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.foregroundColor)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
                                .padding(.bottom, 16)
                        }
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isConnected && !session.viewOnly {
                    bottomToolbar
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { session.state == .awaitingPassword },
            set: { presented in
                if !presented && session.state == .awaitingPassword {
                    session.cancelPasswordPrompt()
                }
            }
        )) {
            passwordPromptSheet
                .presentationDetents([.medium])
                .interactiveDismissDisabled()
        }
        .task {
            if let savedConnection {
                remoteHostInput = savedConnection.hostname
                remotePortInput = String(savedConnection.port)
                viewOnlyToggle = savedConnection.viewOnly
                session.viewOnly = savedConnection.viewOnly
                startConnection()
            } else {
                loadSavedPreferences()
                await detectPorts()
            }
        }
        .onDisappear {
            isKeyboardActive = false
            let activeSession = session
            Task {
                await activeSession.disconnect()
            }
        }
        .preferredColorScheme(AppearanceSettings.preferredColorScheme(for: theme))
        .tint(palette.proBrandAmber)
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 6) {
            Button {
                AppHaptics.impact(.light)
                isKeyboardActive = false
                Task {
                    await session.disconnect()
                    dismiss()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.foregroundColor)
                    .minTapTarget()
            }
            .accessibilityLabel("Disconnect and Close VNC")

            VStack(alignment: .leading, spacing: 3) {
                Text(hostTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.foregroundColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 6) {
                    transportBadge

                    if let resolution = connectedResolutionText {
                        Text(resolution)
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(theme.secondaryForegroundColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.cardFill, in: Capsule())
                    }

                    if let subtitle = optionalDesktopName {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(theme.secondaryForegroundColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(-1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 2) {
                if isConnected {
                    Button {
                        AppHaptics.impact(.light)
                        fitToScreenTrigger += 1
                    } label: {
                        topBarActionIcon("viewfinder", foreground: theme.foregroundColor)
                    }
                    .accessibilityLabel("Fit to Screen")

                    Button {
                        AppHaptics.impact(.light)
                        session.requestFullRefresh()
                        showToast("Refreshed framebuffer")
                    } label: {
                        topBarActionIcon("arrow.clockwise", foreground: theme.foregroundColor)
                    }
                    .accessibilityLabel("Refresh Framebuffer")

                    if !isCompactWidth {
                        Button {
                            AppHaptics.impact(.light)
                            session.viewOnly.toggle()
                            viewOnlyToggle = session.viewOnly
                            if session.viewOnly {
                                isKeyboardActive = false
                            }
                            persistCurrentPreferences()
                            showToast(session.viewOnly ? "View-Only enabled" : "Interactive mode")
                        } label: {
                            topBarActionIcon(
                                session.viewOnly ? "eye.fill" : "hand.tap.fill",
                                foreground: session.viewOnly ? palette.proBrandAmber : theme.foregroundColor
                            )
                        }
                        .accessibilityLabel(session.viewOnly ? "Disable View-Only Mode" : "Enable View-Only Mode")
                    }
                }

                Button {
                    AppHaptics.impact(.light)
                    showingSettingsPopover = true
                } label: {
                    topBarActionIcon(
                        "slider.horizontal.3",
                        foreground: (isCompactWidth && session.viewOnly) ? palette.proBrandAmber : theme.foregroundColor
                    )
                }
                .accessibilityLabel("VNC Connection Settings")
                .popover(isPresented: $showingSettingsPopover) {
                    settingsPopoverContent
                        .presentationCompactAdaptation(.popover)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.backgroundColor)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
        }
    }

    @ViewBuilder
    private var transportBadge: some View {
        if isDirectMode {
            HStack(spacing: 3) {
                Image(systemName: "network")
                Text("Direct")
            }
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(palette.proBrandAmber)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.pillFill(for: palette.proBrandAmber), in: Capsule())
            .accessibilityLabel("Direct VNC Connection")
        } else if session.isPostQuantumTunnel {
            HStack(spacing: 3) {
                Image(systemName: "lock.shield.fill")
                Text("PQ SSH")
            }
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(palette.healthy)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.pillFill(for: palette.healthy), in: Capsule())
            .accessibilityLabel("Post-Quantum SSH Tunnel")
        } else {
            HStack(spacing: 3) {
                Image(systemName: "lock.fill")
                Text("SSH")
            }
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(palette.proBrandAmber)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.pillFill(for: palette.proBrandAmber), in: Capsule())
            .accessibilityLabel("Encrypted SSH Tunnel")
        }
    }

    private func topBarActionIcon(_ systemName: String, foreground: Color) -> some View {
        Image(systemName: systemName)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(foreground)
            .frame(
                minWidth: isCompactWidth ? 36 : ProDesign.Layout.minTapTarget,
                minHeight: ProDesign.Layout.minTapTarget
            )
            .contentShape(Rectangle())
    }

    // MARK: - Pre-Connect / Status View

    private var preConnectView: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    ProSquircleIcon(
                        symbolName: "display",
                        tint: palette.proBrandAmber,
                        size: .hero,
                        emphasis: .hero,
                        theme: theme
                    )

                    Text(isDirectMode ? "Direct VNC" : "VNC over SSH")
                        .font(.title3.bold())
                        .foregroundStyle(theme.foregroundColor)

                    Text(
                        isDirectMode
                            ? "Connects directly to your VNC desktop over LAN or Tailscale."
                            : "Encrypted through your active SSH session via local port forwarding (`-L`)."
                    )
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryForegroundColor)
                        .multilineTextAlignment(.center)
                }

                statusBanner

                VStack(alignment: .leading, spacing: 14) {
                    if isDetectingPorts {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Scanning remote VNC ports (5900–5910)…")
                                .font(.caption)
                                .foregroundStyle(theme.secondaryForegroundColor)
                        }
                    } else if !detectedPorts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Detected VNC Ports")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.secondaryForegroundColor)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(detectedPorts, id: \.self) { port in
                                        let isSelected = parsedPort == port
                                        Button {
                                            AppHaptics.impact(.light)
                                            remotePortInput = String(port)
                                        } label: {
                                            Text(":\(port)")
                                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                                .foregroundStyle(
                                                    isSelected ? palette.proBrandAmberButtonInk : palette.proBrandAmber
                                                )
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 8)
                                                .background(
                                                    isSelected
                                                        ? palette.proBrandAmber
                                                        : palette.pillFill(for: palette.proBrandAmber),
                                                    in: Capsule()
                                                )
                                        }
                                        .frame(minHeight: ProDesign.Layout.minTapTarget)
                                    }
                                }
                            }
                        }
                    }

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Remote Host")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.secondaryForegroundColor)
                            TextField("127.0.0.1", text: $remoteHostInput)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.body.monospaced())
                                .padding(10)
                                .background(
                                    palette.inputFill,
                                    in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                )
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Port")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.secondaryForegroundColor)
                            TextField("5900", text: $remotePortInput)
                                .keyboardType(.numberPad)
                                .font(.body.monospacedDigit())
                                .padding(10)
                                .background(
                                    palette.inputFill,
                                    in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                                )
                        }
                        .frame(width: 108)
                    }

                    Toggle("View-Only Mode", isOn: $viewOnlyToggle)
                        .font(.subheadline)
                        .foregroundStyle(theme.foregroundColor)
                }
                .padding(16)
                .proSurfaceCard(theme: theme)

                Button {
                    AppHaptics.impact(.medium)
                    startConnection()
                } label: {
                    HStack(spacing: 8) {
                        if session.state == .tunneling || session.state == .connecting {
                            ProgressView()
                                .tint(palette.proBrandAmberButtonInk)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(connectButtonTitle)
                            .fontWeight(.semibold)
                    }
                    .foregroundStyle(palette.proBrandAmberButtonInk)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: ProDesign.Layout.minTapTarget)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(palette.proBrandAmber)
                .disabled(
                    parsedPort == nil
                        || remoteHostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || session.state == .tunneling
                        || session.state == .connecting
                )
            }
            .frame(maxWidth: ProDesign.Layout.readableHeroWidth)
            .padding(.horizontal, 20)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        switch session.state {
        case .tunneling:
            statusPill(icon: "arrow.left.arrow.right", tint: palette.running, text: "Opening SSH -L tunnel…")
        case .connecting:
            statusPill(icon: "display", tint: palette.proBrandAmber, text: "Connecting to VNC server…")
        case .failed(let message):
            statusPill(icon: "exclamationmark.triangle.fill", tint: palette.critical, text: message)
        default:
            EmptyView()
        }
    }

    private func statusPill(icon: String, tint: Color, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(theme.foregroundColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(palette.badgeFill(for: tint), in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                .strokeBorder(tint.opacity(0.45), lineWidth: 1)
        )
    }

    private var connectButtonTitle: String {
        switch session.state {
        case .tunneling: return "Opening Tunnel…"
        case .connecting: return "Connecting…"
        case .failed: return "Retry Connection"
        default: return "Connect to Screen"
        }
    }

    // MARK: - Bottom Docked Toolbar

    private var bottomToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    AppHaptics.impact(.light)
                    interactionMode = interactionMode == .trackpad ? .directTouch : .trackpad
                    showToast(interactionMode == .trackpad ? "Trackpad mode" : "Touch mode")
                } label: {
                    Image(systemName: interactionMode == .trackpad ? "cursorarrow.motionlines" : "hand.tap")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(
                            interactionMode == .trackpad ? palette.proBrandAmberButtonInk : theme.foregroundColor
                        )
                        .frame(minWidth: ProDesign.Layout.minTapTarget, minHeight: ProDesign.Layout.minTapTarget)
                        .background(
                            interactionMode == .trackpad ? palette.proBrandAmber : palette.cardFill,
                            in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                        )
                }
                .accessibilityLabel(interactionMode == .trackpad ? "Trackpad Mode" : "Touch Mode")

                Button {
                    AppHaptics.impact(.light)
                    isKeyboardActive.toggle()
                } label: {
                    Image(systemName: isKeyboardActive ? "keyboard.chevron.compact.down" : "keyboard")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isKeyboardActive ? palette.proBrandAmberButtonInk : theme.foregroundColor)
                        .frame(minWidth: ProDesign.Layout.minTapTarget, minHeight: ProDesign.Layout.minTapTarget)
                        .background(
                            isKeyboardActive ? palette.proBrandAmber : palette.cardFill,
                            in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                        )
                }
                .accessibilityLabel(isKeyboardActive ? "Hide Keyboard" : "Show Keyboard")

                modifierPill("Ctrl", isActive: $session.ctrlLatched)
                modifierPill("Alt", isActive: $session.altLatched)
                modifierPill("Cmd", isActive: $session.cmdLatched)

                quickKeyButton("Esc") {
                    session.sendSpecialKey(.escape)
                }

                quickKeyButton("Tab") {
                    session.sendSpecialKey(.tab)
                }

                quickKeyButton("Ctrl+Alt+Del") {
                    session.sendCtrlAltDel()
                    showToast("Sent Ctrl+Alt+Del")
                }

                Menu {
                    Button("Send iOS Clipboard to Remote", systemImage: "arrow.up.doc") {
                        if let text = UIPasteboard.general.string, !text.isEmpty {
                            session.sendClipboard(text)
                            showToast("Sent clipboard to remote")
                        } else {
                            showToast("iOS clipboard is empty")
                        }
                    }

                    Button("Copy Remote Clipboard to iOS", systemImage: "arrow.down.doc") {
                        if let remote = session.lastClipboardText, !remote.isEmpty {
                            UIPasteboard.general.string = remote
                            showToast("Copied remote clipboard")
                        }
                    }
                    .disabled((session.lastClipboardText ?? "").isEmpty)
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.foregroundColor)
                        .frame(minWidth: ProDesign.Layout.minTapTarget, minHeight: ProDesign.Layout.minTapTarget)
                        .background(
                            palette.cardFill,
                            in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                        )
                }
                .accessibilityLabel("Clipboard Sync")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(theme.backgroundColor)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
        }
    }

    private func modifierPill(_ title: String, isActive: Binding<Bool>) -> some View {
        Button {
            AppHaptics.impact(.light)
            isActive.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(isActive.wrappedValue ? palette.proBrandAmberButtonInk : theme.foregroundColor)
                .padding(.horizontal, 12)
                .frame(minWidth: ProDesign.Layout.minTapTarget, minHeight: ProDesign.Layout.minTapTarget)
                .background(
                    isActive.wrappedValue ? palette.proBrandAmber : palette.cardFill,
                    in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                )
        }
    }

    private func quickKeyButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            AppHaptics.impact(.light)
            action()
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(theme.foregroundColor)
                .padding(.horizontal, 12)
                .frame(minWidth: ProDesign.Layout.minTapTarget, minHeight: ProDesign.Layout.minTapTarget)
                .background(
                    palette.cardFill,
                    in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                )
        }
    }

    // MARK: - Password Prompt Sheet

    private var passwordPromptSheet: some View {
        NavigationStack {
            VStack(spacing: 18) {
                VStack(spacing: 8) {
                    ProSquircleIcon(
                        symbolName: "key.fill",
                        tint: palette.proBrandAmber,
                        size: .hero,
                        emphasis: .hero,
                        theme: theme
                    )

                    Text(session.authRequiresUsername ? "macOS Screen Sharing" : "VNC Authentication")
                        .font(.title3.bold())
                        .foregroundStyle(theme.foregroundColor)

                    Text(
                        session.authRequiresUsername
                            ? "Enter your macOS username and password for Screen Sharing."
                            : "Enter the VNC password for \(hostTitle) (\(session.remoteHost):\(session.remotePort))."
                    )
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryForegroundColor)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 12) {
                    if session.authRequiresUsername {
                        TextField("macOS / VNC Username", text: $usernameInput)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .padding(12)
                            .background(
                                palette.inputFill,
                                in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                            )
                    }

                    SecureField(
                        session.authRequiresUsername ? "Password" : "VNC Password",
                        text: $passwordInput
                    )
                        .textContentType(.password)
                        .submitLabel(.go)
                        .onSubmit {
                            submitEnteredPassword()
                        }
                        .padding(12)
                        .background(
                            palette.inputFill,
                            in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                        )

                    Toggle(
                        session.authRequiresUsername ? "Save credentials" : "Save password in Keychain",
                        isOn: $savePasswordToKeychain
                    )
                        .font(.subheadline)
                        .foregroundStyle(theme.foregroundColor)
                }
                .padding(16)
                .proSurfaceCard(theme: theme)

                Button {
                    submitEnteredPassword()
                } label: {
                    Text("Authenticate")
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.proBrandAmberButtonInk)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: ProDesign.Layout.minTapTarget)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(palette.proBrandAmber)
                .disabled(
                    passwordInput.isEmpty
                        || (session.authRequiresUsername && usernameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                )

                Spacer()
            }
            .padding(20)
            .background(theme.backgroundColor.ignoresSafeArea())
            .navigationTitle(session.authRequiresUsername ? "Sign In" : "VNC Password")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if usernameInput.isEmpty && !session.username.isEmpty {
                    usernameInput = session.username
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        passwordInput = ""
                        session.cancelPasswordPrompt()
                    }
                }
            }
        }
        .tint(palette.proBrandAmber)
    }

    // MARK: - Settings Popover

    private var settingsPopoverContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("VNC Settings")
                .font(.headline)
                .foregroundStyle(theme.foregroundColor)

            HStack(spacing: 10) {
                TextField("127.0.0.1", text: $remoteHostInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote.monospaced())
                    .padding(8)
                    .background(palette.inputFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                TextField("5900", text: $remotePortInput)
                    .keyboardType(.numberPad)
                    .font(.footnote.monospacedDigit())
                    .padding(8)
                    .frame(width: 84)
                    .background(palette.inputFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Toggle("View-Only", isOn: $viewOnlyToggle)
                .font(.subheadline)
                .onChange(of: viewOnlyToggle) { _, newValue in
                    session.viewOnly = newValue
                    if newValue { isKeyboardActive = false }
                    persistCurrentPreferences()
                }

            Button {
                showingSettingsPopover = false
                startConnection()
            } label: {
                Text(isConnected ? "Reconnect" : "Connect")
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.proBrandAmberButtonInk)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.proBrandAmber)
            .disabled(parsedPort == nil)

            Button(role: .destructive) {
                try? KeychainStore().deleteVNCPassword(for: hostID)
                showingSettingsPopover = false
                showToast("Cleared saved VNC password")
            } label: {
                Label("Forget Saved Password", systemImage: "trash")
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(16)
        .frame(width: 280)
    }

    // MARK: - Helpers

    private func loadSavedPreferences() {
        let saved = VNCPreferencesStore.load(for: hostID)
        remoteHostInput = saved.remoteHost
        remotePortInput = String(saved.remotePort)
        viewOnlyToggle = saved.viewOnly
        session.viewOnly = saved.viewOnly
    }

    private func persistCurrentPreferences() {
        guard savedConnection == nil, let port = parsedPort else { return }
        let host = remoteHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        let existing = VNCPreferencesStore.load(for: hostID)
        let config = VNCHostConfig(
            remoteHost: host,
            remotePort: port,
            username: existing.username,
            viewOnly: viewOnlyToggle,
            scalingMode: existing.scalingMode
        )
        VNCPreferencesStore.save(config, for: hostID)
    }

    private func detectPorts() async {
        guard let connection else { return }
        isDetectingPorts = true
        let ports = await VNCPortDetector.detectListeningVNCPorts(on: connection)
        detectedPorts = ports
        isDetectingPorts = false

        // If user hasn't saved custom preferences yet and a port was detected, pre-select the first detected port.
        let saved = VNCPreferencesStore.load(for: hostID)
        if saved == .defaultConfig, let first = ports.first {
            remotePortInput = String(first)
        }
    }

    private func resolvedInitialUsername() -> String {
        if let savedConnection {
            let savedUser = savedConnection.username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !savedUser.isEmpty {
                return savedUser
            }
            if let tunnelID = savedConnection.sshTunnelHostID,
               let tunnelHost = hosts.first(where: { $0.id == tunnelID }) {
                return tunnelHost.username.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return ""
        }

        let prefsUser = VNCPreferencesStore.load(for: hostID).username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prefsUser.isEmpty {
            return prefsUser
        }
        if let sshHost = hosts.first(where: { $0.id == hostID }) {
            return sshHost.username.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private func startConnection() {
        guard let port = parsedPort else { return }
        let host = remoteHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }

        let initialUsername = resolvedInitialUsername()
        if usernameInput.isEmpty && !initialUsername.isEmpty {
            usernameInput = initialUsername
        }

        if let connection {
            let existing = VNCPreferencesStore.load(for: hostID)
            let config = VNCHostConfig(
                remoteHost: host,
                remotePort: port,
                username: savedConnection == nil ? existing.username : (savedConnection?.username ?? ""),
                viewOnly: viewOnlyToggle,
                scalingMode: existing.scalingMode
            )
            if savedConnection == nil {
                VNCPreferencesStore.save(config, for: hostID)
            }
            session.connect(
                connection: connection,
                hostID: hostID,
                hostLabel: hostTitle,
                config: config,
                savedConnection: savedConnection,
                defaultUsername: initialUsername
            )
        } else {
            session.connectDirect(
                hostID: hostID,
                hostLabel: hostTitle,
                hostname: host,
                port: port,
                username: initialUsername,
                viewOnly: viewOnlyToggle,
                savedConnection: savedConnection
            )
        }
    }

    private func submitEnteredPassword() {
        let entered = passwordInput
        let enteredUsername = usernameInput
        passwordInput = ""
        session.submitCredentials(
            username: enteredUsername,
            password: entered,
            saveCredentials: savePasswordToKeychain
        )
    }

    private func showToast(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = message
        }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(.easeInOut(duration: 0.2)) {
                if toastMessage == message {
                    toastMessage = nil
                }
            }
        }
    }
}
