import SwiftUI

public struct SessionPopoverView: View {
    @ObservedObject var store: SessionStore
    @Binding var isPinned: Bool
    let panelHeight: CGFloat
    let onSelectSession: (AgentSession) -> Void
    let onResetPosition: () -> Void
    let onQuit: () -> Void

    public init(
        store: SessionStore,
        isPinned: Binding<Bool>,
        panelHeight: CGFloat,
        onSelectSession: @escaping (AgentSession) -> Void,
        onResetPosition: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.store = store
        self._isPinned = isPinned
        self.panelHeight = panelHeight
        self.onSelectSession = onSelectSession
        self.onResetPosition = onResetPosition
        self.onQuit = onQuit
    }

    public var body: some View {
        ZStack {
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow, cornerRadius: 16)

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(white: 0.08, opacity: 0.62))

            VStack(spacing: 0) {
                headerBar
                filterStrip
                Divider()
                    .background(Color.white.opacity(0.08))
                if store.selectedFilter == .antigravity && !AXSidebarNavigator.hasAccessibilityPermission() {
                    accessibilityHintBanner
                }
                sessionList
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.22),
                            Color.white.opacity(0.06)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
        }
        .frame(width: 356, height: panelHeight)
    }

    private var headerBar: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(store.aggregateStatus.color)
                .frame(width: 7, height: 7)
                .shadow(color: store.aggregateStatus.color.opacity(0.75), radius: 3)

            Text("近期工作")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.95))

            Text(store.activeSummaryText)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.55))
                .lineLimit(1)

            Spacer()

            Button(action: { store.refreshNow() }) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.68))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.07))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("刷新")

            Button(action: { isPinned.toggle() }) {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(isPinned ? Color(red: 1.0, green: 0.72, blue: 0.24) : .white.opacity(0.68))
                    .frame(width: 22, height: 22)
                    .background(isPinned ? Color(red: 1.0, green: 0.72, blue: 0.24).opacity(0.18) : Color.white.opacity(0.07))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help(isPinned ? "取消固定" : "固定展开")

            Menu {
                Button("刷新会话") { store.refreshNow() }
                if store.unreadCount > 0 {
                    Button("全部标为已读 (\(store.unreadCount))") {
                        store.markAllAsRead()
                    }
                }
                Button("重置悬浮球位置") { onResetPosition() }
                Divider()
                if !store.hiddenSessionIds.isEmpty {
                    Button(store.showHiddenSessions ? "收起已隐藏的对话" : "显示已隐藏的对话 (\(store.hiddenSessionIds.count))") {
                        store.showHiddenSessions.toggle()
                    }
                    Button("恢复全部已隐藏 (\(store.hiddenSessionIds.count))") {
                        store.unhideAllSessions()
                    }
                    Divider()
                }
                if AXSidebarNavigator.hasAccessibilityPermission() {
                    Button("精确对话跳转权限：已开启 ✓") {}
                        .disabled(true)
                } else {
                    Button("开启精确对话跳转权限（辅助功能）…") {
                        AXSidebarNavigator.requestAccessibilityPermission()
                    }
                }
                Divider()
                Button("退出 Session Orb") { onQuit() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.68))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.07))
                    .clipShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 22, height: 22)
        }
        .padding(.horizontal, 13)
        .padding(.top, 11)
        .padding(.bottom, 7)
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(SessionFilter.allCases) { filter in
                    let isSelected = store.selectedFilter == filter
                    Button(action: { store.selectedFilter = filter }) {
                        HStack(spacing: 4) {
                            if let src = filter.source {
                                SourceLogoView(source: src, size: 13)
                            }
                            Text(filterLabel(filter))
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(isSelected ? .white : .white.opacity(0.60))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.white.opacity(0.16) : Color.white.opacity(0.045))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isSelected ? Color.white.opacity(0.22) : Color.clear,
                                    lineWidth: 0.8
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 13)
            .padding(.bottom, 9)
        }
    }

    private func filterLabel(_ filter: SessionFilter) -> String {
        switch filter {
        case .active:
            let count = store.waitingCount + store.runningCount
            return count > 0 ? "进行中 \(count)" : "进行中"
        default:
            return filter.rawValue
        }
    }

    private var accessibilityHintBanner: some View {
        Button(action: { AXSidebarNavigator.requestAccessibilityPermission() }) {
            HStack(spacing: 6) {
                Image(systemName: "lock.open.display")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(red: 1.0, green: 0.72, blue: 0.24))
                Text("开启辅助功能以识别远程会话并精准跳转")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.78))
                    .lineLimit(1)
                Spacer()
                Text("去开启")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color(red: 1.0, green: 0.72, blue: 0.24))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color(red: 1.0, green: 0.72, blue: 0.24).opacity(0.11))
        }
        .buttonStyle(.plain)
    }

    private var sessionList: some View {
        let items = store.filteredSessions
        return Group {
            if items.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text(store.selectedFilter == .active ? "暂无正在进行或待确认的任务" : "最近 24 小时没有活跃会话")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.48))
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: items.count > 6) {
                    LazyVStack(spacing: 5) {
                        ForEach(items) { session in
                            let hidden = store.isHidden(session)
                            VStack(spacing: 3) {
                                SessionRowView(
                                    session: session,
                                    isHidden: hidden,
                                    onTap: { onSelectSession(session) },
                                    onMarkAsRead: { store.markAsRead(session) },
                                    onToggleHide: {
                                        withAnimation(.easeOut(duration: 0.15)) {
                                            if hidden {
                                                store.unhideSession(id: session.id)
                                            } else {
                                                store.hideSession(id: session.id)
                                            }
                                        }
                                    }
                                )

                                if !session.sideChats.isEmpty {
                                    VStack(spacing: 3) {
                                        ForEach(session.sideChats) { side in
                                            let sideHidden = store.isHidden(side)
                                            SideChatSubRowView(
                                                session: side,
                                                isHidden: sideHidden,
                                                onTap: { onSelectSession(side) },
                                                onMarkAsRead: { store.markAsRead(side) },
                                                onToggleHide: {
                                                    withAnimation(.easeOut(duration: 0.15)) {
                                                        if sideHidden {
                                                            store.unhideSession(id: side.id)
                                                        } else {
                                                            store.hideSession(id: side.id)
                                                        }
                                                    }
                                                }
                                            )
                                        }
                                    }
                                    .padding(.leading, 18)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
                }
            }
        }
    }
}
