import SwiftUI

struct SessionRowView: View {
    let session: AgentSession
    let isHidden: Bool
    let onTap: () -> Void
    let onMarkAsRead: () -> Void
    let onToggleHide: () -> Void

    @State private var isHovered = false
    @State private var isHideButtonHovered = false

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onTap) {
                HStack(alignment: .center, spacing: 10) {
                    // Native company/app logo + optional remote globe badge
                    ZStack(alignment: .bottomTrailing) {
                        SourceLogoView(source: session.source, size: 28)
                            .shadow(color: Color.black.opacity(0.28), radius: 2, x: 0, y: 1)

                        if session.isRemote {
                            Image(systemName: "globe")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(Color(red: 0.36, green: 0.76, blue: 1.0))
                                .padding(2)
                                .background(Color(white: 0.08, opacity: 0.95))
                                .clipShape(Circle())
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                                )
                                .offset(x: 3, y: 3)
                        }
                    }
                    .frame(width: 30, height: 30)

                    // Title & subtitle
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(session.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white.opacity(isHidden ? 0.55 : 0.94))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        HStack(spacing: 4) {
                            Text(metaLine)
                                .font(.system(size: 10.5))
                                .foregroundColor(.white.opacity(0.50))
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Text("·")
                                .font(.system(size: 10.5))
                                .foregroundColor(.white.opacity(0.28))

                            Text(session.relativeTimeText)
                                .font(.system(size: 10.5))
                                .foregroundColor(.white.opacity(0.44))
                                .fixedSize()
                        }
                    }

                    Spacer(minLength: 4)

                    statusPill
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Hover-only hide / restore action button (separate sibling button so it never triggers jump)
            if isHovered || isHidden {
                Button(action: onToggleHide) {
                    Image(systemName: isHidden ? "eye" : "eye.slash")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(
                            isHideButtonHovered
                                ? (isHidden ? Color(red: 0.28, green: 0.82, blue: 0.54) : .white)
                                : .white.opacity(0.52)
                        )
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(isHideButtonHovered ? Color.white.opacity(0.16) : Color.white.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help(isHidden ? "恢复显示此对话" : "隐去此对话")
                .onHover { hovering in
                    isHideButtonHovered = hovering
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(rowBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(rowBorder, lineWidth: 0.8)
        )
        .opacity(isHidden ? 0.62 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) {
                isHovered = hovering
            }
        }
        .contextMenu {
            Button("跳转到此对话") { onTap() }
            if session.status == .unread {
                Button("标为已读") { onMarkAsRead() }
            }
            Button(isHidden ? "恢复显示此对话" : "隐去此对话") { onToggleHide() }
        }
    }

    private var metaLine: String {
        var parts: [String] = []
        if session.isRemote, let host = session.remoteHostLabel, !host.isEmpty {
            parts.append("远程 \(host)")
        }
        if let sub = session.subtitle, !sub.isEmpty, sub != session.title {
            parts.append(sub)
        }
        if let detail = session.detail, !detail.isEmpty {
            parts.append(detail)
        }
        if parts.isEmpty {
            parts.append(session.source.displayName)
        }
        return parts.joined(separator: " · ")
    }

    private var rowBackground: Color {
        if session.status == .waitingApproval {
            return isHovered ? session.status.color.opacity(0.22) : session.status.color.opacity(0.12)
        }
        if session.status == .unread {
            return isHovered ? session.status.color.opacity(0.19) : session.status.color.opacity(0.10)
        }
        return isHovered ? Color.white.opacity(0.11) : Color.white.opacity(0.035)
    }

    private var rowBorder: Color {
        if session.status == .waitingApproval {
            return session.status.color.opacity(0.45)
        }
        if session.status == .unread {
            return session.status.color.opacity(0.38)
        }
        return isHovered ? Color.white.opacity(0.16) : Color.white.opacity(0.05)
    }

    private var statusPill: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(session.status.color)
                .frame(width: 5.5, height: 5.5)
                .shadow(color: session.status == .unread ? session.status.color.opacity(0.75) : .clear, radius: 2.5)
            Text(session.status.label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(session.status == .idle ? .white.opacity(0.50) : session.status.color)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(
            Capsule()
                .fill(session.status.color.opacity(session.status == .idle ? 0.08 : (session.status == .unread ? 0.18 : 0.15)))
        )
        .fixedSize()
    }
}

struct SideChatSubRowView: View {
    let session: AgentSession
    let isHidden: Bool
    let onTap: () -> Void
    let onMarkAsRead: () -> Void
    let onToggleHide: () -> Void

    @State private var isHovered = false
    @State private var isHideHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(.white.opacity(0.32))
                .frame(width: 12)

            Button(action: onTap) {
                HStack(spacing: 6) {
                    Text(session.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(isHidden ? 0.50 : 0.86))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(session.relativeTimeText)
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.40))
                        .fixedSize()

                    Spacer(minLength: 4)

                    HStack(spacing: 3.5) {
                        Circle()
                            .fill(session.status.color)
                            .frame(width: 5, height: 5)
                        Text(session.status.label)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(session.status == .idle ? .white.opacity(0.46) : session.status.color)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(session.status.color.opacity(session.status == .idle ? 0.07 : 0.14))
                    )
                    .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isHovered || isHidden {
                Button(action: onToggleHide) {
                    Image(systemName: isHidden ? "eye" : "eye.slash")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(
                            isHideHovered
                                ? (isHidden ? Color(red: 0.28, green: 0.82, blue: 0.54) : .white)
                                : .white.opacity(0.48)
                        )
                        .frame(width: 20, height: 20)
                        .background(
                            Circle()
                                .fill(isHideHovered ? Color.white.opacity(0.16) : Color.white.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help(isHidden ? "恢复显示此 Side Chat" : "隐去此 Side Chat")
                .onHover { hovering in
                    isHideHovered = hovering
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    session.status == .unread
                        ? session.status.color.opacity(isHovered ? 0.16 : 0.09)
                        : (isHovered ? Color.white.opacity(0.09) : Color.white.opacity(0.025))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    session.status == .waitingApproval
                        ? session.status.color.opacity(0.42)
                        : (session.status == .unread
                            ? session.status.color.opacity(0.35)
                            : (isHovered ? Color.white.opacity(0.14) : Color.white.opacity(0.04))),
                    lineWidth: 0.7
                )
        )
        .opacity(isHidden ? 0.60 : 1.0)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) {
                isHovered = hovering
            }
        }
        .contextMenu {
            Button("跳转到此 Side Chat") { onTap() }
            if session.status == .unread {
                Button("标为已读") { onMarkAsRead() }
            }
            Button(isHidden ? "恢复显示此 Side Chat" : "隐去此 Side Chat") { onToggleHide() }
        }
    }
}
