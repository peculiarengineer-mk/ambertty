import SwiftUI
import UIKit
import SSHKit
import Store
import TermUI

@MainActor
enum AppHaptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let notification = UINotificationFeedbackGenerator()

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard AppearanceSettings.hapticsEnabled() else { return }
        switch style {
        case .light: light.impactOccurred()
        case .medium: medium.impactOccurred()
        case .heavy: heavy.impactOccurred()
        case .soft: soft.impactOccurred()
        case .rigid: rigid.impactOccurred()
        @unknown default:
            UIImpactFeedbackGenerator(style: style).impactOccurred()
        }
    }

    static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard AppearanceSettings.hapticsEnabled() else { return }
        notification.notificationOccurred(type)
    }
}

/// Theme-aware translucent backdrop for reconnect and host-gone overlays.
struct ThemedOverlayBackground: View {
    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            theme.backgroundColor.opacity(0.88)
        }
        .ignoresSafeArea()
    }
}

/// Crisp monospaced fingerprint card with optional key-type badge and explicit Copy feedback.
struct FingerprintCard: View {
    let title: String?
    let keyType: String?
    let fingerprint: String
    var accent: Color? = nil

    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }

    private var cardBackground: Color {
        if let accent {
            return accent.opacity(theme.isDark ? 0.14 : 0.08)
        }
        return theme.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.04)
    }

    private var borderColor: Color {
        if let accent {
            return accent.opacity(0.55)
        }
        return theme.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
    }

    init(title: String? = nil, keyType: String? = nil, fingerprint: String, accent: Color? = nil) {
        self.title = title
        self.keyType = keyType
        self.fingerprint = fingerprint
        self.accent = accent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let title {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent ?? .secondary)
                }
                if let keyType, !keyType.isEmpty {
                    Text(keyType)
                        .font(.caption2.monospaced().weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .foregroundStyle(.secondary)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 8)
                Button {
                    copyFingerprint()
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(copied ? Color.green : theme.accentColor)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(copied ? "Copied fingerprint" : "Copy fingerprint")
            }

            Text(fingerprint)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(borderColor, lineWidth: accent == nil ? 1 : 1.5)
        )
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }
    }

    private func copyFingerprint() {
        UIPasteboard.general.string = fingerprint
        AppHaptics.notify(.success)
        copied = true
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

/// Unified authentication prompt used by both inline/modal host connections and reconnect overlays.
struct AuthPromptView: View {
    private enum FocusedTarget: Hashable {
        case username
        case item(Int)
    }

    let request: HostConnectionModel.InputRequest
    var subtitle: String? = nil
    var authErrorMessage: String? = nil
    var initialUsername: String? = nil
    var onUsernameChanged: ((String) -> Void)? = nil
    var availableKeys: [StoredKey] = []
    var onSelectKey: ((StoredKey) -> Void)? = nil
    let onSubmit: ([String], Bool) -> Void
    let onCancel: () -> Void

    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @State private var answers: [String]
    @State private var editableUsername: String
    @State private var savePassphrase = false
    @State private var savePassword = false
    @FocusState private var focusedTarget: FocusedTarget?

    private var theme: TerminalTheme { TerminalTheme.preset(named: themeName) }
    private var palette: ProDesign.Palette { ProDesign.Palette(theme: theme) }

    private var showsUsernameField: Bool {
        onUsernameChanged != nil && request.purpose == .password
    }

    private var trimmedUsername: String {
        editableUsername.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var effectiveErrorMessage: String? {
        let candidate = (authErrorMessage ?? request.errorMessage)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let candidate, !candidate.isEmpty else { return nil }
        return candidate
    }

    private var shouldSaveSecret: Bool {
        switch request.purpose {
        case .password: savePassword
        case .passphrase: savePassphrase
        case .keyboardInteractive: false
        }
    }

    private var canSubmit: Bool {
        if showsUsernameField && trimmedUsername.isEmpty {
            return false
        }
        return request.purpose == .keyboardInteractive || !(answers.first ?? "").isEmpty
    }

    private var iconName: String {
        switch request.purpose {
        case .password: "lock.fill"
        case .passphrase: "key.fill"
        case .keyboardInteractive: "person.badge.key.fill"
        }
    }

    init(
        request: HostConnectionModel.InputRequest,
        subtitle: String? = nil,
        authErrorMessage: String? = nil,
        initialUsername: String? = nil,
        onUsernameChanged: ((String) -> Void)? = nil,
        availableKeys: [StoredKey] = [],
        onSelectKey: ((StoredKey) -> Void)? = nil,
        onSubmit: @escaping ([String], Bool) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.request = request
        self.subtitle = subtitle
        self.authErrorMessage = authErrorMessage
        self.initialUsername = initialUsername
        self.onUsernameChanged = onUsernameChanged
        self.availableKeys = availableKeys
        self.onSelectKey = onSelectKey
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        let paddingCount = max(0, request.items.count - request.prefill.count)
        let paddedAnswers = Array(request.prefill.prefix(request.items.count))
            + Array(repeating: "", count: paddingCount)
        _answers = State(initialValue: paddedAnswers)
        _editableUsername = State(initialValue: initialUsername ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                headerSection
                if let effectiveErrorMessage {
                    errorBanner(message: effectiveErrorMessage)
                }
                fieldsSection
                actionsSection
            }
            .frame(maxWidth: 420)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if !request.items.isEmpty {
                focusedTarget = .item(0)
            } else if showsUsernameField {
                focusedTarget = .username
            }
        }
    }

    private var headerSection: some View {
        VStack(spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(palette.proBrandAmber)
                .padding(.bottom, 2)
                .accessibilityHidden(true)

            Text(request.title)
                .font(.title3.bold())
                .multilineTextAlignment(.center)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            if !request.instruction.isEmpty {
                Text(request.instruction)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func errorBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.critical)
                .padding(.top, 1)
                .accessibilityHidden(true)

            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(palette.critical)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            palette.badgeFill(for: palette.critical),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.critical.opacity(0.45), lineWidth: 1)
        )
    }

    private var fieldsSection: some View {
        VStack(spacing: 12) {
            if showsUsernameField {
                usernameRow
            }

            ForEach(request.items.indices, id: \.self) { index in
                fieldRow(at: index)
            }

            if request.purpose == .passphrase {
                Toggle("Save passphrase", isOn: $savePassphrase)
                    .padding(.top, 2)
            } else if request.purpose == .password {
                Toggle("Save password", isOn: $savePassword)
                    .padding(.top, 2)
            }
        }
    }

    private var usernameRow: some View {
        let isFocused = focusedTarget == .username
        let fieldFill = theme.isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.05)
        let unfocusedBorder = theme.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
        let borderColor = isFocused ? palette.proBrandAmber.opacity(0.75) : unfocusedBorder

        return HStack(spacing: 8) {
            Text("User")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("Username", text: $editableUsername)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
                .focused($focusedTarget, equals: .username)
                .submitLabel(request.items.isEmpty ? .continue : .next)
                .onSubmit {
                    if !request.items.isEmpty {
                        focusedTarget = .item(0)
                    } else if canSubmit {
                        submitForm()
                    }
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(fieldFill, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }

    private func fieldRow(at index: Int) -> some View {
        let item = request.items[index]
        let isFocused = focusedTarget == .item(index)
        let isLast = index == request.items.count - 1
        let fieldFill = theme.isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.05)
        let unfocusedBorder = theme.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
        let borderColor = isFocused ? palette.proBrandAmber.opacity(0.75) : unfocusedBorder
        let binding = Binding<String>(
            get: { index < answers.count ? answers[index] : "" },
            set: { newValue in
                if index < answers.count {
                    answers[index] = newValue
                }
            }
        )

        return Group {
            if item.echo {
                TextField(item.text, text: binding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } else {
                SecureField(item.text, text: binding)
            }
        }
        .focused($focusedTarget, equals: .item(index))
        .submitLabel(isLast ? .continue : .next)
        .onSubmit {
            if index + 1 < request.items.count {
                focusedTarget = .item(index + 1)
            } else if canSubmit {
                submitForm()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(fieldFill, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }

    private var actionsSection: some View {
        VStack(spacing: 10) {
            Button {
                AppHaptics.impact(.light)
                submitForm()
            } label: {
                Text("Continue")
                    .fontWeight(.semibold)
                    .foregroundStyle(canSubmit ? palette.proBrandAmberButtonInk : .secondary)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.proBrandAmber)
            .controlSize(.large)
            .disabled(!canSubmit)

            if request.purpose == .password, !availableKeys.isEmpty, let onSelectKey {
                if availableKeys.count == 1, let onlyKey = availableKeys.first {
                    Button {
                        AppHaptics.impact(.light)
                        if showsUsernameField && !trimmedUsername.isEmpty {
                            onUsernameChanged?(trimmedUsername)
                        }
                        onSelectKey(onlyKey)
                    } label: {
                        Label("Use SSH Key \"\(onlyKey.name)\"", systemImage: "key.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                } else {
                    Menu {
                        ForEach(availableKeys) { key in
                            Button {
                                AppHaptics.impact(.light)
                                if showsUsernameField && !trimmedUsername.isEmpty {
                                    onUsernameChanged?(trimmedUsername)
                                }
                                onSelectKey(key)
                            } label: {
                                Label("Use \"\(key.name)\"", systemImage: "key.fill")
                            }
                        }
                    } label: {
                        Label("Use SSH Key…", systemImage: "key.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }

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

    private func submitForm() {
        if showsUsernameField && !trimmedUsername.isEmpty {
            onUsernameChanged?(trimmedUsername)
        }
        onSubmit(answers, shouldSaveSecret)
    }
}

/// Wrapping flow layout shared by host badge rows and host tag editors.
struct FlowLayout: Layout {
    let spacing: CGFloat

    init(spacing: CGFloat = 6) {
        self.spacing = spacing
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: proposal.width ?? usedWidth, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

extension LiveSession.ConnectionStatus {
    var accessibilityLabel: String {
        switch self {
        case .connected: "Connected"
        case .reconnecting: "Reconnecting"
        case .disconnected: "Disconnected"
        }
    }
}

/// Shared semantic tint and icon-kind resolver unifying `HostEnvironmentIcon`, `HostEditorView`, and `GlobalQuickSwitcherView`.
enum HostIconStyle {
    static func resolvedKind(
        hostID: UUID,
        tags: [String],
        label: String,
        hostname: String,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = HostIconOverrideStore.sharedAppGroupDefaults()
    ) -> HostIconKind {
        HostIconClassifier.resolve(
            hostID: hostID,
            tags: tags,
            label: label,
            hostname: hostname,
            primaryDefaults: primaryDefaults,
            sharedDefaults: sharedDefaults
        )
    }

    static func resolvedKind(
        for host: Host,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = HostIconOverrideStore.sharedAppGroupDefaults()
    ) -> HostIconKind {
        resolvedKind(
            hostID: host.id,
            tags: host.tags,
            label: host.label,
            hostname: host.hostname,
            primaryDefaults: primaryDefaults,
            sharedDefaults: sharedDefaults
        )
    }

    static func tint(for kind: HostIconKind, theme: TerminalTheme) -> Color {
        let rgb = kind.rgbComponents(isDark: theme.isDark)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    static func appearance(
        hostID: UUID,
        tags: [String],
        label: String,
        hostname: String,
        theme: TerminalTheme,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = HostIconOverrideStore.sharedAppGroupDefaults()
    ) -> (kind: HostIconKind, symbolName: String, tint: Color) {
        let kind = resolvedKind(
            hostID: hostID,
            tags: tags,
            label: label,
            hostname: hostname,
            primaryDefaults: primaryDefaults,
            sharedDefaults: sharedDefaults
        )
        return (kind, kind.symbolName, tint(for: kind, theme: theme))
    }

    static func appearance(
        for host: Host,
        theme: TerminalTheme,
        primaryDefaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = HostIconOverrideStore.sharedAppGroupDefaults()
    ) -> (kind: HostIconKind, symbolName: String, tint: Color) {
        appearance(
            hostID: host.id,
            tags: host.tags,
            label: host.label,
            hostname: host.hostname,
            theme: theme,
            primaryDefaults: primaryDefaults,
            sharedDefaults: sharedDefaults
        )
    }
}

/// Crisp 36×36 pt continuous-corner squircle icon with a subtle specular rim.
struct SquircleIcon: View {
    private let backgroundStyle: AnyShapeStyle
    private let symbolName: String
    private let symbolColor: Color
    private let rimColors: [Color]
    private let size: CGFloat

    init(
        symbolName: String,
        gradientColors: [Color],
        symbolColor: Color = .white,
        rimColors: [Color] = [Color.white.opacity(0.22), Color.white.opacity(0.04)],
        size: CGFloat = 36
    ) {
        self.symbolName = symbolName
        self.backgroundStyle = AnyShapeStyle(
            LinearGradient(colors: gradientColors, startPoint: .top, endPoint: .bottom)
        )
        self.symbolColor = symbolColor
        self.rimColors = rimColors
        self.size = size
    }

    init(
        symbolName: String,
        tint: Color,
        fillOpacity: Double,
        rimOpacity: Double,
        size: CGFloat = 36
    ) {
        self.symbolName = symbolName
        self.backgroundStyle = AnyShapeStyle(tint.opacity(fillOpacity))
        self.symbolColor = tint
        self.rimColors = [tint.opacity(rimOpacity), tint.opacity(rimOpacity * 0.45)]
        self.size = size
    }

    var body: some View {
        let cornerRadius = size * (10.0 / 36.0)
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(backgroundStyle)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: rimColors, startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.5
                )
            Image(systemName: symbolName)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(symbolColor)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Smoked-Glass 36×36 pt `ProSquircleIcon` badge rendered on host launchpad rows, `ServerPulseSheet`, and `LaunchAIAgentSheet`.
struct HostEnvironmentIcon: View {
    let host: Host
    var size: ProSquircleIcon.Size = .row
    var emphasis: ProSquircleIcon.Emphasis = .standard

    @AppStorage(AppearanceSettings.themeKey) private var themeName = AppearanceSettings.defaultThemeName
    @AppStorage(HostIconOverrideStore.userDefaultsKey) private var iconOverridesData = Data()

    private var currentTheme: TerminalTheme {
        TerminalTheme.preset(named: themeName)
    }

    var body: some View {
        let _ = iconOverridesData
        let appearance = HostIconStyle.appearance(for: host, theme: currentTheme)
        ProSquircleIcon(
            symbolName: appearance.symbolName,
            tint: appearance.tint,
            size: size,
            emphasis: emphasis,
            theme: currentTheme
        )
    }
}

/// Reads security-scoped `.fileImporter` URLs off `@MainActor` with a strict size limit.
enum SecurityScopedFileReader {
    enum ReadError: LocalizedError {
        case tooLarge(maxBytes: Int)
        case invalidUTF8

        var errorDescription: String? {
            switch self {
            case .tooLarge(let maxBytes):
                let formattedLimit = ByteCountFormatter.string(fromByteCount: Int64(maxBytes), countStyle: .binary)
                return "Selected file exceeds the \(formattedLimit) limit."
            case .invalidUTF8:
                return "The selected file is not valid UTF-8 text."
            }
        }
    }

    static func readData(from url: URL, maxBytes: Int) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            if let fileSize = values.fileSize, fileSize > maxBytes {
                throw ReadError.tooLarge(maxBytes: maxBytes)
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var data = Data()
            let chunkSize = 64 * 1024
            while data.count <= maxBytes {
                let remaining = (maxBytes + 1) - data.count
                guard let chunk = try handle.read(upToCount: min(chunkSize, remaining)), !chunk.isEmpty else {
                    break
                }
                data.append(chunk)
            }
            if data.count > maxBytes {
                throw ReadError.tooLarge(maxBytes: maxBytes)
            }
            return data
        }.value
    }

    static func readText(from url: URL, maxBytes: Int, allowASCIIFallback: Bool = false) async throws -> String {
        let data = try await readData(from: url, maxBytes: maxBytes)
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        if allowASCIIFallback, let ascii = String(data: data, encoding: .ascii) {
            return ascii
        }
        throw ReadError.invalidUTF8
    }
}
