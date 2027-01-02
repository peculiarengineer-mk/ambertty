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
    let liveSession: LiveSession?

    init(
        connection: SSHConnection,
        hostID: UUID,
        hostTitle: String,
        liveSession: LiveSession? = nil
    ) {
        self.connection = connection
        self.hostID = hostID
        self.hostTitle = hostTitle
        self.savedConnection = nil
        self.liveSession = liveSession
    }

    init(
        savedConnection: VNCSavedConnection,
        tunnelSSHConnection: SSHConnection? = nil,
        liveSession: LiveSession? = nil
    ) {
        self.connection = tunnelSSHConnection
        self.hostID = savedConnection.id
        self.hostTitle = savedConnection.displayTitle
        self.savedConnection = savedConnection
        self.liveSession = liveSession
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.displayScale) private var displayScale
    @Environment(AppLockManager.self) private var appLock: AppLockManager?
    @Query private var hosts: [Host]
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    /// Hides the `1920×1080` top-bar resolution capsule below `375pt` container width (e.g. `320pt` Slide Over)
    /// so `hostTitle` is never crushed to 2 characters.
    nonisolated static func shouldShowTopBarResolutionPill(
        containerWidth: CGFloat,
        resolutionText: String?
    ) -> Bool {
        guard let resolutionText, !resolutionText.isEmpty else { return false }
        return containerWidth >= 375
    }

    /// Returns `true` when the horizontal `bottomToolbar` has more scrollable items off its trailing edge.
    nonisolated static func shouldShowBottomToolbarTrailingFade(
        contentWidth: CGFloat,
        viewportWidth: CGFloat,
        contentOffsetX: CGFloat = 0
    ) -> Bool {
        guard viewportWidth > 0, contentWidth > viewportWidth + 2 else { return false }
        let remainingRight = contentWidth - (contentOffsetX + viewportWidth)
        return remainingRight > 4
    }

    static var defaultInteractionMode: VNCInteractionMode {
        #if targetEnvironment(macCatalyst)
        return .directTouch
        #else
        return .trackpad
        #endif
    }

    static var localClipboardPlatformName: String {
        #if targetEnvironment(macCatalyst)
        return "Mac"
        #else
        return "iOS"
        #endif
    }

    @State private var session = VNCTunnelSession()
    @State private var remoteHostInput: String = "127.0.0.1"
    @State private var remotePortInput: String = "5900"
    @State private var viewOnlyToggle: Bool = false
    @State private var detectedPorts: [UInt16] = []
    @State private var isDetectingPorts: Bool = false
    @State private var fitToScreenTrigger: Int = 0
    @State private var interactionMode: VNCInteractionMode = VNCViewerView.defaultInteractionMode
    @State private var displayScaleMode: VNCDisplayScaleMode = .fit
    @State private var isImmersiveFullscreen: Bool = false
    @State private var showingGesturesGuide: Bool = false
    @State private var canvasViewportSize: CGSize = .zero
    @State private var isKeyboardActive: Bool = false
    @State private var showingSettingsPopover: Bool = false
    @State private var pendingConnectAfterPopoverDismiss: Bool = false
    @State private var usernameInput: String = ""
    @State private var passwordInput: String = ""
    @State private var savePasswordToKeychain: Bool = true
    @State private var toastMessage: String?
    @State private var containerWidth: CGFloat = 390
    @State private var hasInitiatedConnection: Bool = false
    @State private var toolbarContentWidth: CGFloat = 0
    @State private var toolbarViewportWidth: CGFloat = 0
    @State private var toolbarScrollOffsetX: CGFloat = 0

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }
    private var p3: P3PhosphorPalette { P3PhosphorPalette(isDark: palette.isDark) }
    private var activeConnection: SSHConnection? {
        (liveSession?.session as? SSHConnection) ?? connection
    }
    private var bridgeIdentity: ObjectIdentifier? {
        liveSession.map { ObjectIdentifier($0.bridge) }
    }
    private var isDirectMode: Bool { activeConnection == nil }

    private var dockBorderColor: Color {
        palette.isDark
            ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
            : palette.hairline
    }

    private var dockPillFill: Color {
        palette.isDark
            ? Color.white.opacity(0.06)
            : Color.black.opacity(0.05)
    }

    private var transportIndicatorColor: Color {
        if !isDirectMode && session.isPostQuantumTunnel {
            return palette.healthy
        }
        return palette.proBrandAmber
    }

    private var transportAccessibilityLabel: String {
        if isDirectMode {
            return "Direct VNC Connection"
        }
        return session.isPostQuantumTunnel ? "Post-Quantum SSH Tunnel" : "Encrypted SSH Tunnel"
    }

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
                if !(isConnected && isImmersiveFullscreen) {
                    topBar
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                ZStack {
                    if isConnected {
                        GeometryReader { proxy in
                            VNCCanvasView(
                                image: session.currentImage,
                                viewOnly: session.viewOnly,
                                interactionMode: interactionMode,
                                displayScaleMode: displayScaleMode,
                                fitToScreenTrigger: fitToScreenTrigger,
                                onPointer: { x, y, mask in
                                    session.sendPointer(x: x, y: y, buttonMask: mask)
                                },
                                onGestureAction: { action in
                                    handleGestureAction(action)
                                }
                            )
                            .onAppear {
                                canvasViewportSize = proxy.size
                            }
                            .onChange(of: proxy.size) { _, newSize in
                                canvasViewportSize = newSize
                            }
                        }
                        .ignoresSafeArea(
                            .container,
                            edges: isImmersiveFullscreen ? .all : [.leading, .trailing]
                        )
                    } else {
                        preConnectView
                    }

                    // Subtle floating pill to exit immersive fullscreen.
                    if isConnected && isImmersiveFullscreen {
                        VStack {
                            HStack {
                                Spacer()
                                Button {
                                    AppHaptics.impact(.light)
                                    withAnimation(.easeInOut(duration: 0.22)) {
                                        isImmersiveFullscreen = false
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                                            .font(.caption.weight(.semibold))
                                        Text("Exit Fullscreen")
                                            .font(.caption2.weight(.semibold))
                                    }
                                    .foregroundStyle(theme.foregroundColor)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 1))
                                }
                                .accessibilityLabel("Exit Immersive Fullscreen")
                                .padding(.top, 10)
                                .padding(.trailing, 12)
                            }
                            Spacer()
                        }
                        .transition(.opacity)
                    }

                    // Hidden UIKeyInput proxy for software & hardware keyboard forwarding.
                    if isConnected && !session.viewOnly && appLock?.isLocked != true {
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

                if isConnected && !session.viewOnly && !isImmersiveFullscreen {
                    bottomToolbar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .statusBarHidden(isConnected && isImmersiveFullscreen)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth > 0 {
                containerWidth = newWidth
            }
        }
        .onChange(of: appLock?.isLocked) { _, isLocked in
            if isLocked == true {
                isKeyboardActive = false
            }
        }
        .onChange(of: bridgeIdentity) { oldBridge, newBridge in
            guard oldBridge != nil, newBridge != nil, oldBridge != newBridge else { return }
            if hasInitiatedConnection {
                startConnection()
            } else {
                Task { await detectPorts() }
            }
        }
        .sheet(isPresented: $showingGesturesGuide) {
            fingerGesturesGuideSheet
                .presentationDetents([.medium, .large])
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
        .onChange(of: showingSettingsPopover) { wasPresented, isPresented in
            if wasPresented && !isPresented && pendingConnectAfterPopoverDismiss {
                pendingConnectAfterPopoverDismiss = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    startConnection()
                }
            }
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: isConnected) { _, connected in
            if connected && !session.viewOnly && appLock?.isLocked != true {
                isKeyboardActive = true
            }
        }
        .onChange(of: session.viewOnly) { _, viewOnly in
            if isConnected && !viewOnly && appLock?.isLocked != true {
                isKeyboardActive = true
            }
        }
        #endif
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
        HStack(spacing: 8) {
            Button {
                AppHaptics.impact(.light)
                isKeyboardActive = false
                let activeSession = session
                dismiss()
                Task.detached(priority: .utility) {
                    await activeSession.disconnect()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.foregroundColor)
                    .minTapTarget()
            }
            .accessibilityLabel("Disconnect and Close VNC")

            HStack(spacing: 7) {
                Circle()
                    .fill(transportIndicatorColor)
                    .frame(width: 7, height: 7)
                    .accessibilityLabel(transportAccessibilityLabel)

                Text(hostTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.foregroundColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                if let resolution = connectedResolutionText,
                   Self.shouldShowTopBarResolutionPill(
                       containerWidth: containerWidth,
                       resolutionText: resolution
                   ) {
                    Text(resolution)
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(theme.secondaryForegroundColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(p3.machinedGraphite, in: Capsule())
                        .overlay(Capsule().strokeBorder(dockBorderColor, lineWidth: 0.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 2) {
                if isConnected {
                    Menu {
                        Section(
                            connectedResolutionText.map { "Display Scaling (\($0))" } ?? "Display Scaling"
                        ) {
                            ForEach(VNCDisplayScaleMode.allCases, id: \.self) { mode in
                                Button {
                                    AppHaptics.impact(.light)
                                    displayScaleMode = mode
                                    showToast("Display: \(displayScaleMenuTitle(for: mode))")
                                } label: {
                                    if displayScaleMode == mode {
                                        Label(displayScaleMenuTitle(for: mode), systemImage: "checkmark")
                                    } else {
                                        Label(displayScaleMenuTitle(for: mode), systemImage: mode.symbolName)
                                    }
                                }
                            }
                        }

                        Section {
                            Button {
                                AppHaptics.impact(.light)
                                fitToScreenTrigger += 1
                            } label: {
                                Label("Reset Zoom / Fit", systemImage: "viewfinder")
                            }

                            Button {
                                AppHaptics.impact(.light)
                                requestMatchWindowSize()
                            } label: {
                                Label(
                                    session.supportsRemoteResize
                                        ? "Match Window Size"
                                        : "Match Window Size (Fixed Remote)",
                                    systemImage: "macwindow.on.rectangle"
                                )
                            }
                        }
                    } label: {
                        topBarActionIcon(displayScaleMode.symbolName, foreground: theme.foregroundColor)
                    }
                    .accessibilityLabel("Display Mode and Scaling")

                    Button {
                        AppHaptics.impact(.light)
                        if !isImmersiveFullscreen {
                            showingSettingsPopover = false
                        }
                        withAnimation(.easeInOut(duration: 0.22)) {
                            isImmersiveFullscreen.toggle()
                        }
                    } label: {
                        topBarActionIcon(
                            isImmersiveFullscreen
                                ? "arrow.down.right.and.arrow.up.left"
                                : "arrow.up.left.and.arrow.down.right",
                            foreground: isImmersiveFullscreen ? palette.proBrandAmber : theme.foregroundColor
                        )
                    }
                    .accessibilityLabel(isImmersiveFullscreen ? "Exit Immersive Fullscreen" : "Immersive Fullscreen")

                    Menu {
                        Button {
                            AppHaptics.impact(.light)
                            session.requestFullRefresh()
                            showToast("Refreshed framebuffer")
                        } label: {
                            Label("Refresh Framebuffer", systemImage: "arrow.clockwise")
                        }

                        Toggle(isOn: Binding(
                            get: { session.viewOnly },
                            set: { newValue in
                                AppHaptics.impact(.light)
                                session.viewOnly = newValue
                                viewOnlyToggle = newValue
                                if newValue {
                                    isKeyboardActive = false
                                }
                                persistCurrentPreferences()
                                showToast(newValue ? "View-Only enabled" : "Interactive mode")
                            }
                        )) {
                            Label("View-Only Mode", systemImage: session.viewOnly ? "eye.fill" : "eye")
                        }

                        Button {
                            AppHaptics.impact(.light)
                            showingGesturesGuide = true
                        } label: {
                            Label("Finger Gestures Guide", systemImage: "hand.draw")
                        }

                        Divider()

                        Button {
                            AppHaptics.impact(.light)
                            showingSettingsPopover = true
                        } label: {
                            Label("Connection Settings", systemImage: "slider.horizontal.3")
                        }
                    } label: {
                        topBarActionIcon(
                            "ellipsis.circle",
                            foreground: session.viewOnly ? palette.proBrandAmber : theme.foregroundColor
                        )
                    }
                    .accessibilityLabel("More VNC Options")
                } else {
                    Button {
                        AppHaptics.impact(.light)
                        showingSettingsPopover = true
                    } label: {
                        topBarActionIcon("slider.horizontal.3", foreground: theme.foregroundColor)
                    }
                    .accessibilityLabel("VNC Connection Settings")
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .popover(isPresented: $showingSettingsPopover) {
                settingsPopoverContent
                    .presentationCompactAdaptation(.popover)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(p3.smokedCarbon)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(dockBorderColor)
                .frame(height: 0.5)
        }
    }

    private func displayScaleMenuTitle(for mode: VNCDisplayScaleMode) -> String {
        switch mode {
        case .fit: return "Match Machine (Fit)"
        case .fill: return "Fill Screen"
        case .native: return "1:1 Native"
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
        let isCompactLandscape = verticalSizeClass == .compact
        return ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: isCompactLandscape ? 12 : 18) {
                VStack(spacing: isCompactLandscape ? 6 : 10) {
                    ProSquircleIcon(
                        symbolName: "display",
                        tint: palette.proBrandAmber,
                        size: isCompactLandscape ? .row : .hero,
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
            .padding(.vertical, isCompactLandscape ? 12 : 28)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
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

    // MARK: - Floating Smoked-Graphite Bottom Pill Dock

    private var bottomToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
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
                        .frame(minWidth: 38, minHeight: 36)
                        .background(
                            interactionMode == .trackpad ? palette.proBrandAmber : dockPillFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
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
                        .frame(minWidth: 38, minHeight: 36)
                        .background(
                            isKeyboardActive ? palette.proBrandAmber : dockPillFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                }
                .accessibilityLabel(isKeyboardActive ? "Hide Keyboard" : "Show Keyboard")

                Rectangle()
                    .fill(dockBorderColor)
                    .frame(width: 1, height: 22)
                    .padding(.horizontal, 2)

                modifierPill("Ctrl", isActive: $session.ctrlLatched)
                modifierPill("Alt", isActive: $session.altLatched)
                modifierPill("Cmd", isActive: $session.cmdLatched)

                Menu {
                    Button("Send \(Self.localClipboardPlatformName) Clipboard to Remote", systemImage: "arrow.up.doc") {
                        if let text = UIPasteboard.general.string, !text.isEmpty {
                            session.sendClipboard(text)
                            showToast("Sent clipboard to remote")
                        } else {
                            showToast("\(Self.localClipboardPlatformName) clipboard is empty")
                        }
                    }

                    Button("Copy Remote Clipboard to \(Self.localClipboardPlatformName)", systemImage: "arrow.down.doc") {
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
                        .frame(minWidth: 38, minHeight: 36)
                        .background(
                            dockPillFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                }
                .accessibilityLabel("Clipboard Sync")

                Menu {
                    Section("Special Keys") {
                        Button {
                            AppHaptics.impact(.light)
                            session.sendSpecialKey(.escape)
                        } label: {
                            Label("Esc", systemImage: "escape")
                        }

                        Button {
                            AppHaptics.impact(.light)
                            session.sendSpecialKey(.tab)
                        } label: {
                            Label("Tab", systemImage: "arrow.right.to.line")
                        }

                        Button {
                            AppHaptics.impact(.light)
                            session.sendCtrlAltDel()
                            showToast("Sent Ctrl+Alt+Del")
                        } label: {
                            Label("Ctrl+Alt+Del", systemImage: "command.square")
                        }
                    }

                    Section("Spaces & Desktop") {
                        Button {
                            AppHaptics.impact(.light)
                            handleGestureAction(.missionControl)
                        } label: {
                            Label("Mission Control (Ctrl+↑)", systemImage: "rectangle.3.group")
                        }

                        Button {
                            AppHaptics.impact(.light)
                            handleGestureAction(.switchSpaceLeft)
                        } label: {
                            Label("Previous Space (Ctrl+←)", systemImage: "rectangle.lefthalf.inset.filled.arrow.left")
                        }

                        Button {
                            AppHaptics.impact(.light)
                            handleGestureAction(.switchSpaceRight)
                        } label: {
                            Label("Next Space (Ctrl+→)", systemImage: "rectangle.righthalf.inset.filled.arrow.right")
                        }
                    }

                    Section {
                        Button {
                            AppHaptics.impact(.light)
                            showingGesturesGuide = true
                        } label: {
                            Label("Finger Gestures Guide", systemImage: "hand.draw")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.foregroundColor)
                        .frame(minWidth: 38, minHeight: 36)
                        .background(
                            dockPillFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                }
                .accessibilityLabel("Special Keys and Gestures")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .onScrollGeometryChange(for: [CGFloat].self) { geo in
            [geo.contentSize.width, geo.containerSize.width, geo.contentOffset.x]
        } action: { _, metrics in
            guard metrics.count == 3 else { return }
            toolbarContentWidth = metrics[0]
            toolbarViewportWidth = metrics[1]
            toolbarScrollOffsetX = metrics[2]
        }
        .overlay(alignment: .trailing) {
            if Self.shouldShowBottomToolbarTrailingFade(
                contentWidth: toolbarContentWidth,
                viewportWidth: toolbarViewportWidth,
                contentOffsetX: toolbarScrollOffsetX
            ) {
                LinearGradient(
                    colors: [p3.machinedGraphite.opacity(0), p3.machinedGraphite.opacity(0.95)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 26)
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 16,
                        topTrailingRadius: 16,
                        style: .continuous
                    )
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .background(
            p3.machinedGraphite,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(dockBorderColor, lineWidth: 1)
        )
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 8)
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
                .padding(.horizontal, 10)
                .frame(minWidth: 38, minHeight: 36)
                .background(
                    isActive.wrappedValue ? palette.proBrandAmber : dockPillFill,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        }
    }

    // MARK: - Password Prompt Sheet

    private var passwordPromptSheet: some View {
        NavigationStack {
            ScrollView {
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

                Spacer(minLength: 0)
                }
                .padding(20)
            }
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

            if isConnected {
                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Display Scaling")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.secondaryForegroundColor)

                    Picker("Display Scaling", selection: $displayScaleMode) {
                        ForEach(VNCDisplayScaleMode.allCases, id: \.self) { mode in
                            Text(mode.shortTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(displayScaleMode.subtitle)
                        .font(.caption2)
                        .foregroundStyle(theme.secondaryForegroundColor)

                    Button {
                        showingSettingsPopover = false
                        requestMatchWindowSize()
                    } label: {
                        Label("Match Window Size", systemImage: "macwindow.on.rectangle")
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!session.supportsRemoteResize)

                    if !session.supportsRemoteResize {
                        Text("Remote server uses a fixed resolution (e.g. macOS Screen Sharing).")
                            .font(.caption2)
                            .foregroundStyle(theme.secondaryForegroundColor)
                    }

                    Toggle("Immersive Fullscreen", isOn: Binding(
                        get: { isImmersiveFullscreen },
                        set: { newValue in
                            if newValue {
                                showingSettingsPopover = false
                            }
                            withAnimation(.easeInOut(duration: 0.22)) {
                                isImmersiveFullscreen = newValue
                            }
                        }
                    ))
                    .font(.subheadline)
                }
            }

            Button {
                pendingConnectAfterPopoverDismiss = true
                showingSettingsPopover = false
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
        .frame(width: 296)
    }

    // MARK: - Finger Gestures Guide Sheet

    private var fingerGesturesGuideSheet: some View {
        NavigationStack {
            List {
                Section("1-Finger Gestures") {
                    gestureGuideRow(
                        symbol: "hand.tap",
                        title: "Tap",
                        detail: "Left click at cursor or touch point"
                    )
                    gestureGuideRow(
                        symbol: "hand.tap.fill",
                        title: "Double-Tap",
                        detail: "Double click"
                    )
                    gestureGuideRow(
                        symbol: "cursorarrow.motionlines",
                        title: "Drag",
                        detail: "Move cursor smoothly (Trackpad) or pan zoomed view (Touch)"
                    )
                    gestureGuideRow(
                        symbol: "hand.point.up.left.fill",
                        title: "Long-Press & Drag",
                        detail: "Click-and-drag selection or window movement"
                    )
                }

                Section("2-Finger Gestures") {
                    gestureGuideRow(
                        symbol: "hand.point.up.braille",
                        title: "2-Finger Tap",
                        detail: "Right click (context menu)"
                    )
                    gestureGuideRow(
                        symbol: "viewfinder",
                        title: "2-Finger Double-Tap",
                        detail: "Reset zoom and fit remote display"
                    )
                    gestureGuideRow(
                        symbol: "arrow.up.and.down.and.arrow.left.and.right",
                        title: "2-Finger Pan",
                        detail: "Scroll vertically and horizontally on remote machine"
                    )
                    gestureGuideRow(
                        symbol: "arrow.up.left.and.arrow.down.right",
                        title: "2-Finger Pinch",
                        detail: "Smoothly zoom in past 1:1 Retina pixels or zoom out"
                    )
                }

                Section("3-Finger Gestures") {
                    gestureGuideRow(
                        symbol: "keyboard",
                        title: "3-Finger Tap",
                        detail: "Show or hide the remote keyboard"
                    )
                    gestureGuideRow(
                        symbol: "rectangle.lefthalf.inset.filled.arrow.left",
                        title: "3-Finger Swipe Left / Right",
                        detail: "Switch remote Spaces / Desktops (Ctrl+Left / Ctrl+Right)"
                    )
                    gestureGuideRow(
                        symbol: "rectangle.3.group",
                        title: "3-Finger Swipe Up",
                        detail: "Open Mission Control / Overview (Ctrl+Up)"
                    )
                    gestureGuideRow(
                        symbol: "arrow.up.left.and.arrow.down.right.circle",
                        title: "3-Finger Swipe Down",
                        detail: "Toggle Immersive Fullscreen"
                    )
                }
            }
            .navigationTitle("Finger Gestures")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        showingGesturesGuide = false
                    }
                }
            }
        }
        .tint(palette.proBrandAmber)
    }

    private func gestureGuideRow(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(palette.proBrandAmber)
                .frame(width: 28, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.foregroundColor)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(theme.secondaryForegroundColor)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Gesture & Display Helpers

    private func handleGestureAction(_ action: VNCGestureAction) {
        switch action {
        case .toggleKeyboard:
            guard !session.viewOnly else { return }
            isKeyboardActive.toggle()
            showToast(isKeyboardActive ? "Keyboard shown" : "Keyboard hidden")

        case .toggleFullscreen:
            if !isImmersiveFullscreen {
                showingSettingsPopover = false
            }
            withAnimation(.easeInOut(duration: 0.22)) {
                isImmersiveFullscreen = !isImmersiveFullscreen
            }
            showToast(isImmersiveFullscreen ? "Immersive Fullscreen" : "Exited Fullscreen")

        case .switchSpaceLeft:
            guard !session.viewOnly else { return }
            session.sendModifiedSpecialKey(.left, modifiers: [.controlLeft])
            showToast("Switch Space Left")

        case .switchSpaceRight:
            guard !session.viewOnly else { return }
            session.sendModifiedSpecialKey(.right, modifiers: [.controlLeft])
            showToast("Switch Space Right")

        case .missionControl:
            guard !session.viewOnly else { return }
            session.sendModifiedSpecialKey(.up, modifiers: [.controlLeft])
            showToast("Mission Control")

        case .fitDisplay:
            showToast("Display fitted")
        }
    }

    private func requestMatchWindowSize() {
        guard session.supportsRemoteResize else {
            showToast("Remote server uses fixed resolution")
            return
        }
        let scale = displayScale > 0 ? displayScale : 2.0
        let width = Int((canvasViewportSize.width * scale).rounded())
        let height = Int((canvasViewportSize.height * scale).rounded())
        guard width >= 320, height >= 320 else {
            showToast("Window size unavailable")
            return
        }
        let clampedW = min(max(width, 320), 7680) & ~1
        let clampedH = min(max(height, 320), 7680) & ~1
        session.requestDesktopSize(width: clampedW, height: clampedH)
        showToast("Requested \(clampedW)×\(clampedH)")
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
        guard let conn = activeConnection else { return }
        isDetectingPorts = true
        let ports = await VNCPortDetector.detectListeningVNCPorts(on: conn)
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

        hasInitiatedConnection = true
        let initialUsername = resolvedInitialUsername()
        if usernameInput.isEmpty && !initialUsername.isEmpty {
            usernameInput = initialUsername
        }

        if let conn = activeConnection {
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
                connection: conn,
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
