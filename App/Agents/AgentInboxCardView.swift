import Store
import SwiftUI
import TermUI

/// Position of a row within a grouped status or workspace section container.
enum AgentInboxRowPosition: Sendable, Equatable {
    case single
    case first
    case middle
    case last

    static func forIndex(_ index: Int, count: Int) -> AgentInboxRowPosition {
        if count <= 1 { return .single }
        if index == 0 { return .first }
        if index == count - 1 { return .last }
        return .middle
    }
}

/// Draws only the exterior edges of a grouped 16pt-radius section container per row so
/// adjacent rows share a single unbroken 1px border without doubled horizontal seams.
struct AgentInboxGroupedBorderShape: Shape {
    let position: AgentInboxRowPosition
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let inset: CGFloat = 0.5
        let r = max(0, cornerRadius - inset)
        let minX = rect.minX + inset
        let maxX = rect.maxX - inset
        let minY = rect.minY + inset
        let maxY = rect.maxY - inset

        var path = Path()
        switch position {
        case .single:
            path.addRoundedRect(
                in: CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY)),
                cornerSize: CGSize(width: r, height: r),
                style: .continuous
            )

        case .first:
            path.move(to: CGPoint(x: minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: minX, y: minY + r))
            path.addArc(
                center: CGPoint(x: minX + r, y: minY + r),
                radius: r,
                startAngle: .degrees(180),
                endAngle: .degrees(270),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: maxX - r, y: minY))
            path.addArc(
                center: CGPoint(x: maxX - r, y: minY + r),
                radius: r,
                startAngle: .degrees(270),
                endAngle: .degrees(0),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: maxX, y: rect.maxY))

        case .middle:
            path.move(to: CGPoint(x: minX, y: rect.minY))
            path.addLine(to: CGPoint(x: minX, y: rect.maxY))
            path.move(to: CGPoint(x: maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: maxX, y: rect.maxY))

        case .last:
            path.move(to: CGPoint(x: minX, y: rect.minY))
            path.addLine(to: CGPoint(x: minX, y: maxY - r))
            path.addArc(
                center: CGPoint(x: minX + r, y: maxY - r),
                radius: r,
                startAngle: .degrees(180),
                endAngle: .degrees(90),
                clockwise: true
            )
            path.addLine(to: CGPoint(x: maxX - r, y: maxY))
            path.addArc(
                center: CGPoint(x: maxX - r, y: maxY - r),
                radius: r,
                startAngle: .degrees(90),
                endAngle: .degrees(0),
                clockwise: true
            )
            path.addLine(to: CGPoint(x: maxX, y: rect.minY))
        }
        return path
    }
}

/// Shared grouped-container background for rows inside a calm section card (`#13161B`, 16pt radius, 1px `#242933` border).
struct AgentInboxGroupedRowBackground: View {
    let position: AgentInboxRowPosition
    let theme: TerminalTheme
    var isSelected: Bool = false
    var dividerLeadingInset: CGFloat = 60

    private let cornerRadius: CGFloat = 16

    private var palette: ProDesign.Palette {
        ProDesign.Palette(theme: theme)
    }

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var fillColor: Color {
        if isSelected {
            return palette.isDark
                ? p3.smokedAmber
                : palette.proBrandAmber.opacity(0.10)
        }
        return p3.machinedGraphite
    }

    private var borderColor: Color {
        palette.isDark
            ? Color(red: 0x24 / 255.0, green: 0x29 / 255.0, blue: 0x33 / 255.0)
            : palette.borderSubtle
    }

    private var dividerColor: Color {
        palette.isDark
            ? Color(red: 0x1F / 255.0, green: 0x24 / 255.0, blue: 0x2D / 255.0)
            : palette.hairline
    }

    private var rowClipShape: UnevenRoundedRectangle {
        let top: CGFloat = (position == .single || position == .first) ? cornerRadius : 0
        let bottom: CGFloat = (position == .single || position == .last) ? cornerRadius : 0
        return UnevenRoundedRectangle(
            topLeadingRadius: top,
            bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom,
            topTrailingRadius: top,
            style: .continuous
        )
    }

    var body: some View {
        ZStack(alignment: .leading) {
            rowClipShape
                .fill(fillColor)

            if isSelected {
                Rectangle()
                    .fill(palette.proBrandAmber)
                    .frame(width: 3)
                    .clipShape(rowClipShape)
            }

            AgentInboxGroupedBorderShape(position: position, cornerRadius: cornerRadius)
                .stroke(borderColor, lineWidth: 1)
        }
        .overlay(alignment: .bottom) {
            if position == .first || position == .middle {
                Rectangle()
                    .fill(dividerColor)
                    .frame(height: 1)
                    .padding(.leading, dividerLeadingInset)
                    .padding(.trailing, 1)
            }
        }
    }
}

/// Compact grouped-list row displaying a single agent session in the Calm Agents Inbox.
struct AgentInboxCardView: View {
    let item: AgentInboxItem
    let theme: TerminalTheme
    let activeAction: AgentInboxQuickAction?
    var position: AgentInboxRowPosition = .single
    let onOpen: () -> Void
    var isSelected: Bool = false
    var isPinned: Bool = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var palette: ProDesign.Palette {
        ProDesign.Palette(theme: theme)
    }

    private var p3: P3PhosphorPalette {
        P3PhosphorPalette(isDark: palette.isDark)
    }

    private var agentTint: Color {
        AgentVisuals.agentTint(forSlug: item.agentSlug)
    }

    private var isDispatching: Bool {
        activeAction != nil
    }

    private var statusDotColor: Color? {
        switch item.status {
        case .blocked: p3.p3Phosphor
        case .working: p3.p31Mint
        case .done: p3.schematicBlue
        case .idle: nil
        }
    }

    private var titleColor: Color {
        palette.isDark
            ? Color(red: 0xF1 / 255.0, green: 0xF5 / 255.0, blue: 0xF9 / 255.0)
            : .primary
    }

    private var summaryColor: Color {
        palette.isDark
            ? Color(red: 0x94 / 255.0, green: 0xA3 / 255.0, blue: 0xB8 / 255.0)
            : .secondary
    }

    private var timestampColor: Color {
        palette.isDark
            ? Color(red: 0x94 / 255.0, green: 0xA3 / 255.0, blue: 0xB8 / 255.0).opacity(0.85)
            : .secondary
    }

    private var chevronColor: Color {
        palette.isDark
            ? Color(red: 0x64 / 255.0, green: 0x74 / 255.0, blue: 0x8B / 255.0).opacity(0.75)
            : Color(uiColor: .tertiaryLabel)
    }

    private var rowTitle: String {
        if let override = item.workspaceNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        let slug = item.projectSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        if !slug.isEmpty {
            return slug
        }
        let session = item.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !session.isEmpty {
            return session
        }
        return item.agentName
    }

    private var rowSummary: String {
        if item.status == .blocked,
           let raw = item.blockedPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return Self.singleLineSummary(raw)
        }

        let lines = item.effectivePreviewLines
        if !lines.isEmpty {
            return Self.singleLineSummary(lines.joined(separator: " "))
        }

        if item.isCached {
            return "Last known · \(item.hostLabel)"
        }

        if let path = item.currentPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            return "\(item.hostLabel) · \(path)"
        }

        return item.hostLabel.isEmpty ? item.agentName : item.hostLabel
    }

    private var compactTimeText: String? {
        Self.compactRelativeTime(from: item.lastActivityAt)
    }

    private var statusAccessibilityText: String {
        switch item.status {
        case .blocked: "Waiting"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            agentIcon

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(rowTitle)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(titleColor)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.tail)

                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(p3.p3Phosphor.opacity(0.88))
                            .rotationEffect(.degrees(45))
                            .accessibilityHidden(true)
                    }
                }

                Text(rowSummary)
                    .font(.footnote)
                    .foregroundStyle(summaryColor)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 7) {
                if isDispatching {
                    ProgressView()
                        .controlSize(.mini)
                } else if let dotColor = statusDotColor {
                    ProStatusLED(
                        color: dotColor,
                        size: 7,
                        glow: true,
                        pulse: false
                    )
                }

                if let compactTimeText {
                    Text(compactTimeText)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(timestampColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(chevronColor)
                    .accessibilityHidden(true)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 58)
        .background(
            AgentInboxGroupedRowBackground(
                position: position,
                theme: theme,
                isSelected: isSelected,
                dividerLeadingInset: 60
            )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isDispatching else { return }
            AppHaptics.impact(.light)
            onOpen()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var agentIcon: some View {
        let iconSize: CGFloat = 34
        let cornerRadius: CGFloat = iconSize * (10.0 / 36.0)

        if let customAsset = AgentCustomIcons.assetName(
            forSlug: item.agentSlug,
            fallbackName: item.agentName,
            sessionName: item.sessionName
        ) {
            AgentBadgeImageView(
                assetName: customAsset,
                fallbackSymbol: item.agentSymbol,
                tint: agentTint,
                size: iconSize,
                isDark: palette.isDark
            )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(agentTint.opacity(palette.isDark ? 0.20 : 0.14))
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(agentTint.opacity(palette.isDark ? 0.38 : 0.30), lineWidth: 0.6)
                Image(systemName: item.agentSymbol)
                    .font(.system(size: iconSize * 0.44, weight: .semibold))
                    .foregroundStyle(agentTint)
            }
            .frame(width: iconSize, height: iconSize)
            .accessibilityHidden(true)
        }
    }

    private var accessibilityDescription: String {
        var parts = [rowTitle]
        if isPinned {
            parts.append("Pinned")
        }
        parts.append(contentsOf: [statusAccessibilityText, rowSummary])
        if let compactTimeText {
            parts.append(compactTimeText)
        }
        return parts.joined(separator: ", ")
    }

    static func singleLineSummary(_ raw: String) -> String {
        raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func compactRelativeTime(from date: Date?, now: Date = .now) -> String? {
        guard let date else { return nil }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 {
            return "now"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        if hours < 24 {
            return "\(hours)h"
        }
        let days = hours / 24
        if days < 7 {
            return "\(days)d"
        }
        return "\(days / 7)w"
    }
}

/// Compact inline Quick Reply sheet with native iOS keyboard dictation support.
struct AgentQuickReplySheet: View {
    let item: AgentInboxItem
    let theme: TerminalTheme
    let onSend: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var replyText = ""
    @FocusState private var isFocused: Bool

    private var palette: ProDesign.Palette {
        ProDesign.Palette(theme: theme)
    }

    private var canSend: Bool {
        !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if let prompt = item.blockedPrompt ?? item.effectivePreviewLines.last, !prompt.isEmpty {
                    Text(prompt)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            palette.inputFill,
                            in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                        )
                }

                TextField("Type or dictate a reply…", text: $replyText, axis: .vertical)
                    .lineLimit(2...5)
                    .textInputAutocapitalization(.sentences)
                    .focused($isFocused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        palette.inputFill,
                        in: RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ProDesign.Radius.innerCard, style: .continuous)
                            .strokeBorder(
                                isFocused ? palette.proBrandAmber.opacity(0.75) : palette.borderSubtle,
                                lineWidth: isFocused ? 1.5 : 1
                            )
                    )

                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("Reply · \(item.displayTitle)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let text = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return }
                        AppHaptics.impact(.medium)
                        onSend(text)
                        dismiss()
                    } label: {
                        Label("Send", systemImage: "paperplane.fill")
                            .fontWeight(.semibold)
                    }
                    .tint(palette.proBrandAmber)
                    .disabled(!canSend)
                }
            }
        }
        .presentationDetents([.height(250), .medium])
        .presentationDragIndicator(.visible)
        .onAppear {
            DispatchQueue.main.async {
                isFocused = true
            }
        }
    }
}
