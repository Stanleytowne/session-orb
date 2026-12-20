import SwiftUI

extension SessionStatus {
    var symbol: String {
        switch self {
        case .waitingApproval: return "exclamationmark.bubble.fill"
        case .running: return "waveform"
        case .unread: return "envelope.fill"
        case .error: return "exclamationmark.triangle.fill"
        case .done: return "checkmark"
        case .idle: return "moon"
        }
    }

    func ink(_ mode: ColorScheme) -> Color {
        let dark = mode == .dark
        switch self {
        case .waitingApproval: return Color(orbRGB: dark ? 0xFFC16A : 0xA45202)
        case .running: return Color(orbRGB: dark ? 0x7CBCFF : 0x1263C4)
        case .unread: return Color(orbRGB: dark ? 0x58DDB5 : 0x007653)
        case .error: return Color(orbRGB: dark ? 0xFF8887 : 0xC0323D)
        case .done, .idle: return PanelStyle.secondary(mode)
        }
    }
}

struct SessionRowView: View {
    let session: AgentSession
    let language: AppLanguage
    let nested: Bool
    let isHidden: Bool
    let now: Date
    let canJump: Bool
    let previewEnabled: Bool
    let onActivityHover: (Bool) -> Void
    let onTap: () -> Void
    let onMarkAsRead: () -> Void
    let onToggleHide: () -> Void

    @Environment(\.colorScheme) private var mode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var status: SessionStatus { session.status }
    private var muted: Color { PanelStyle.secondary(mode) }
    private var showActions: Bool { hovered || isHidden }
    private var visibleDetail: OrbText? {
        // Codex can attach reasoning summary fragments to progress notifications.
        if session.source == .codex && status == .running { return nil }
        return session.detail
    }
    private var metadata: String {
        var parts: [String] = []
        if session.isRemote { parts.append(session.remoteHostLabel ?? language[.remote]) }
        if let project = session.displaySubtitle(in: language), !project.isEmpty, project != session.title, project != parts.first {
            parts.append(project)
        }
        if parts.isEmpty { parts.append(session.source.displayName) }
        if status.isActive, let detail = visibleDetail,
           ![.running, .remoteRunning, .waitApproval, .thinking].contains(detail) {
            parts.append(language[detail])
        }
        return parts.joined(separator: "  ·  ")
    }

    private var helpText: String {
        let action = language[canJump ? .openSession : .openAppHint(session.source.displayName)]
        return [action, session.displayTitle(in: language), visibleDetail.map { language[$0] }].compactMap { $0 }.joined(separator: "\n")
    }

    private var spokenLabel: String {
        let fields = [nested ? language[.sideChat] : nil, session.source.displayName, session.displayTitle(in: language),
                      language[status.label], session.relativeTime(at: now, in: language)]
        return fields.compactMap { $0 }.joined(separator: language.separator)
    }

    private var statusWidth: CGFloat { language == .english ? 68 : 60 }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                if nested {
                    branch
                } else {
                    SourceLogoView(source: session.source, size: 32)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(session.displayTitle(in: language))
                        .font(.system(size: nested ? 12.5 : 13.5, weight: status == .unread ? .semibold : .medium))
                        .foregroundStyle(nested ? PanelStyle.text(mode).opacity(0.90) : PanelStyle.text(mode))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !nested {
                        HStack(spacing: 4) {
                            if session.isRemote {
                                Image(systemName: "network").font(.system(size: 10, weight: .medium))
                            }
                            Text(metadata).lineLimit(1).truncationMode(.middle)
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if nested {
                    timeLabel.opacity(showActions ? 0 : 1)
                    statusLabel
                } else {
                    VStack(alignment: .trailing, spacing: 2) {
                        statusLabel
                        timeLabel.frame(height: 16).opacity(showActions ? 0 : 1)
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: nested ? PanelStyle.sideHeight : PanelStyle.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isHidden ? 0.55 : 1)
        .accessibilityLabel(spokenLabel)
        .help(previewEnabled ? "" : helpText)
        .overlay(alignment: nested ? .trailing : .bottomTrailing) {
            if showActions {
                quickActions
                    .padding(.trailing, nested ? statusWidth + 18 : 6)
                    .padding(.bottom, nested ? 0 : 3)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(hovered ? SessionStatus.running.ink(mode).opacity(mode == .dark ? 0.11 : 0.075) : Color.clear)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            hovered = inside
            if previewEnabled { onActivityHover(inside) }
        }
        .onDisappear { if hovered { onActivityHover(false) } }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: hovered)
        .contextMenu {
            Button(canJump ? language[.openSession] : language[.openApp], action: onTap)
            if status == .unread { Button(language[.markRead], action: onMarkAsRead) }
            Button(isHidden ? language[.restore] : language[.hide], action: onToggleHide)
        }
    }

    private var statusLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: status.symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .frame(width: 13)
            Text(language[status.label])
                .font(.system(size: 11.5, weight: status.needsAttention ? .semibold : .regular))
        }
        .foregroundStyle(status.ink(mode))
        .lineLimit(1)
        .fixedSize()
        .frame(width: statusWidth, alignment: .trailing)
    }

    private var timeLabel: some View {
        Text(session.relativeTime(at: now, in: language))
            .font(.system(size: 10.5))
            .foregroundStyle(muted)
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: nested ? 46 : 54, alignment: .trailing)
    }

    private var quickActions: some View {
        HStack(spacing: 2) {
            if session.status == .unread {
                PanelButton(symbol: "checkmark.circle", label: language[.markRead], size: 21, action: onMarkAsRead)
            }
            PanelButton(symbol: isHidden ? "eye" : "eye.slash",
                        label: isHidden ? language[.restore] : language[.hide], size: 21, action: onToggleHide)
        }
    }

    private var branch: some View {
        Path { path in
            path.move(to: CGPoint(x: 16, y: -3))
            path.addLine(to: CGPoint(x: 16, y: 7))
            path.addQuadCurve(to: CGPoint(x: 25, y: 16), control: CGPoint(x: 16, y: 16))
            path.addLine(to: CGPoint(x: 32, y: 16))
        }
        .stroke(muted.opacity(0.44), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        .frame(width: 32, height: PanelStyle.sideHeight)
        .accessibilityHidden(true)
    }
}
