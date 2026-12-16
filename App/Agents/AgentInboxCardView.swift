import Store
import SwiftUI
import TermUI

/// Apple Pro Dark card displaying a single agent session in the priority-sorted Agent Inbox.
struct AgentInboxCardView: View {
    let item: AgentInboxItem
    let theme: TerminalTheme
    let activeAction: AgentInboxQuickAction?
    let onApprove: () -> Void
    let onDeny: () -> Void
    let onReply: () -> Void
    let onOpen: () -> Void
    var onMarkRead: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var palette: ProDesign.Palette {
        ProDesign.Palette(theme: theme)
    }

    private var agentTint: Color {
        AgentVisuals.agentTint(forSlug: item.agentSlug)
    }

    private var isBlocked: Bool {
        item.status == .blocked
    }

    private var isDispatching: Bool {
        activeAction != nil
    }

    private var doneBlue: Color {
        palette.isDark
            ? Color(red: 0x0A / 255.0, green: 0x84 / 255.0, blue: 0xFF / 255.0)
            : Color(red: 0x00 / 255.0, green: 0x66 / 255.0, blue: 0xCC / 255.0)
    }

    private var statusColor: Color {
        switch item.status {
        case .blocked: palette.proBrandAmber
        case .working: palette.healthy
        case .done: palette.isDark
            ? Color(red: 0x32 / 255.0, green: 0xAD / 255.0, blue: 0x9E / 255.0)
            : Color(red: 0x1B / 255.0, green: 0x7F / 255.0, blue: 0x73 / 255.0)
        case .idle: palette.neutral
        }
    }

    private var peekBackground: Color {
        palette.isDark
            ? Color(red: 0x0C / 255.0, green: 0x0D / 255.0, blue: 0x12 / 255.0)
            : palette.inputFill
    }

    private var cardBorderColor: Color {
        isBlocked ? palette.proBrandAmber.opacity(palette.isDark ? 0.68 : 0.55) : palette.borderSubtle
    }

    private var cardBorderWidth: CGFloat {
        isBlocked ? 1.25 : 1
    }

    private var cardFill: Color {
        if isBlocked {
            return palette.isDark
                ? Color(red: 0x1A / 255.0, green: 0x18 / 255.0, blue: 0x15 / 255.0)
                : palette.cardFill
        }
        return palette.cardFill
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            peekBox
            actionRow
        }
        .padding(14)
        .background(
            cardFill,
            in: RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: cardBorderWidth)
        )
        .shadow(
            color: isBlocked ? palette.proBrandAmber.opacity(palette.isDark ? 0.18 : 0.10) : .clear,
            radius: isBlocked ? 10 : 0,
            y: isBlocked ? 3 : 0
        )
        .contentShape(RoundedRectangle(cornerRadius: ProDesign.Radius.card, style: .continuous))
        .onTapGesture {
            guard !isDispatching else { return }
            AppHaptics.impact(.light)
            onOpen()
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 10) {
            ProSquircleIcon(
                symbolName: item.agentSymbol,
                tint: agentTint,
                size: .row,
                emphasis: isBlocked ? .selected : .standard,
                theme: theme,
                statusLED: item.isCached ? palette.neutral : statusColor,
                statusGlow: !item.isCached && (isBlocked || item.status == .working)
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayTitle)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .truncationMode(.tail)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        hostBadgePill

                        if item.isLive {
                            liveBadgePill
                        } else if item.isCached {
                            cachedBadgePill
                        }

                        if item.paneCount > 1 {
                            paneCountBadgePill
                        }

                        if let date = item.lastActivityAt {
                            Text(AgentVisuals.relativeActivityString(from: date))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }

            Spacer(minLength: 6)

            statusPill
        }
    }

    private var hostBadgePill: some View {
        HStack(spacing: 4) {
            Image(systemName: "server.rack")
                .font(.caption2)
                .accessibilityHidden(true)
            Text(item.hostLabel)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(palette.inputFill, in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }

    private var liveBadgePill: some View {
        Text("Live")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(palette.running)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.pillFill(for: palette.running), in: Capsule())
    }

    private var cachedBadgePill: some View {
        Text("Cached")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(palette.neutral)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.pillFill(for: palette.neutral), in: Capsule())
    }

    private var paneCountBadgePill: some View {
        HStack(spacing: 3) {
            Image(systemName: "rectangle.split.2x1")
                .font(.caption2)
                .accessibilityHidden(true)
            Text("\(item.paneCount) panes")
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(palette.inputFill, in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }

    private var statusPill: some View {
        HStack(spacing: 5) {
            ProStatusLED(
                color: statusColor,
                size: 6,
                glow: isBlocked || item.status == .working,
                pulse: isBlocked
            )
            Text(item.status.displayTitle)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(statusColor)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(palette.pillFill(for: statusColor), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(statusColor.opacity(isBlocked ? 0.55 : 0.30), lineWidth: 0.75)
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - 2-Line Live Monospace Peek

    @ViewBuilder
    private var peekBox: some View {
        let lines = item.effectivePreviewLines
        let displayText: String = {
            if !lines.isEmpty {
                return lines.joined(separator: "\n")
            }
            if let path = item.currentPath, !path.isEmpty {
                return path
            }
            return item.isCached ? "Last known session · pull to refresh" : item.sessionName
        }()

        HStack(alignment: .top, spacing: 8) {
            Text(displayText)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(lines.isEmpty ? .secondary : .primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            peekBackground,
            in: RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ProDesign.Radius.input, style: .continuous)
                .strokeBorder(
                    isBlocked ? palette.proBrandAmber.opacity(0.24) : palette.borderSubtle.opacity(0.65),
                    lineWidth: 0.75
                )
        )
        .accessibilityLabel("Terminal preview: \(displayText)")
    }

    // MARK: - Inline Quick Actions

    private var actionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if isBlocked {
                    approveButton
                    denyButton
                    replyButton
                }
                if item.status == .done, onMarkRead != nil {
                    markReadButton
                }
                openButton
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private var approveButton: some View {
        Button {
            AppHaptics.impact(.medium)
            onApprove()
        } label: {
            HStack(spacing: 5) {
                if activeAction == .approve {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(palette.proBrandAmberButtonInk)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                Text("Approve")
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(palette.proBrandAmberButtonInk)
            .padding(.horizontal, 13)
            .frame(minHeight: ProDesign.Layout.minTapTarget)
            .background(palette.proBrandAmber, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDispatching)
        .opacity(isDispatching && activeAction != .approve ? 0.45 : 1)
        .accessibilityLabel("Approve \(item.displayTitle)")
    }

    private var denyButton: some View {
        Button {
            AppHaptics.impact(.light)
            onDeny()
        } label: {
            HStack(spacing: 5) {
                if activeAction == .deny {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(palette.critical)
                } else {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                Text("Deny")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(palette.critical)
            .padding(.horizontal, 12)
            .frame(minHeight: ProDesign.Layout.minTapTarget)
            .background(palette.pillFill(for: palette.critical), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(palette.critical.opacity(0.38), lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDispatching)
        .opacity(isDispatching && activeAction != .deny ? 0.45 : 1)
        .accessibilityLabel("Deny \(item.displayTitle)")
    }

    private var replyButton: some View {
        Button {
            AppHaptics.impact(.light)
            onReply()
        } label: {
            HStack(spacing: 5) {
                if activeAction == .reply {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "text.bubble")
                        .font(.caption.weight(.semibold))
                }
                Text("Reply…")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(minHeight: ProDesign.Layout.minTapTarget)
            .background(palette.inputFill, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDispatching)
        .opacity(isDispatching && activeAction != .reply ? 0.45 : 1)
        .accessibilityLabel("Reply to \(item.displayTitle)")
    }

    private var markReadButton: some View {
        Button {
            AppHaptics.impact(.light)
            onMarkRead?()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle")
                    .font(.caption.weight(.semibold))
                Text("Mark Read")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(doneBlue)
            .padding(.horizontal, 12)
            .frame(minHeight: ProDesign.Layout.minTapTarget)
            .background(palette.pillFill(for: doneBlue), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(doneBlue.opacity(0.36), lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDispatching)
        .opacity(isDispatching ? 0.45 : 1)
        .accessibilityLabel("Mark \(item.displayTitle) as read")
    }

    private var openButton: some View {
        Button {
            AppHaptics.impact(.light)
            onOpen()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "terminal")
                    .font(.caption.weight(.semibold))
                Text(item.isLive ? "Open" : (item.isCached ? "Reattach" : "Open"))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(isBlocked ? .secondary : agentTint)
            .padding(.horizontal, 12)
            .frame(minHeight: ProDesign.Layout.minTapTarget)
            .background(
                isBlocked ? palette.inputFill : palette.pillFill(for: agentTint),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isBlocked ? palette.borderSubtle : agentTint.opacity(0.36),
                        lineWidth: 0.75
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDispatching)
        .opacity(isDispatching ? 0.45 : 1)
        .accessibilityLabel("Open \(item.displayTitle) terminal")
    }
}

/// Sleek horizontal filter chip bar pinned at the top of the Agent Inbox.
struct AgentInboxFilterBar: View {
    @Binding var selectedFilter: AgentInboxFilter
    let totalCount: Int
    let blockedCount: Int
    let workingCount: Int
    let doneCount: Int
    let idleCount: Int
    let theme: TerminalTheme

    private var palette: ProDesign.Palette {
        ProDesign.Palette(theme: theme)
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AgentInboxFilter.allCases) { filter in
                    chip(for: filter)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.bar)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
        }
    }

    private func count(for filter: AgentInboxFilter) -> Int {
        switch filter {
        case .all: totalCount
        case .blocked: blockedCount
        case .working: workingCount
        case .done: doneCount
        case .idle: idleCount
        }
    }

    private func tint(for filter: AgentInboxFilter) -> Color {
        switch filter {
        case .all: palette.accent
        case .blocked: blockedCount > 0 ? palette.proBrandAmber : palette.neutral
        case .working: workingCount > 0 ? palette.healthy : palette.neutral
        case .done: palette.isDark
            ? Color(red: 0x32 / 255.0, green: 0xAD / 255.0, blue: 0x9E / 255.0)
            : Color(red: 0x1B / 255.0, green: 0x7F / 255.0, blue: 0x73 / 255.0)
        case .idle: palette.neutral
        }
    }

    private func chip(for filter: AgentInboxFilter) -> some View {
        let isSelected = selectedFilter == filter
        let chipCount = count(for: filter)
        let chipTint = tint(for: filter)
        let label = filter == .all ? filter.title : "\(filter.title) (\(chipCount))"
        let selectedForeground: Color = (filter == .blocked && blockedCount > 0)
            ? palette.proBrandAmberButtonInk
            : (palette.isDark ? Color(red: 0x12 / 255.0, green: 0x13 / 255.0, blue: 0x18 / 255.0) : .white)

        return Button {
            AppHaptics.impact(.light)
            withAnimation(.easeInOut(duration: 0.16)) {
                selectedFilter = filter
            }
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(isSelected ? selectedForeground : chipTint)
                .padding(.horizontal, 12)
                .frame(minHeight: ProDesign.Layout.minTapTarget - 8)
                .background(
                    isSelected ? chipTint : palette.pillFill(for: chipTint),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            chipTint.opacity(isSelected ? 0.9 : 0.35),
                            lineWidth: isSelected ? 1 : 0.75
                        )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(minHeight: ProDesign.Layout.minTapTarget)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
