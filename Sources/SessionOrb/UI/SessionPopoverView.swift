import SwiftUI

public struct SessionPopoverView: View {
    @ObservedObject var store: SessionStore
    @Binding var isPinned: Bool
    let panelHeight: CGFloat
    let onSelectSession: (AgentSession) -> Void
    let onResetPosition: () -> Void
    let onQuit: () -> Void
    let onActivityHover: (AgentSession, Bool) -> Void

    @Environment(\.colorScheme) private var mode
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hoveredFilter: SessionFilter?
    @State private var menuHovered = false

    private var ink: Color { PanelStyle.text(mode) }
    private var muted: Color { PanelStyle.secondary(mode) }
    private var accent: Color { SessionStatus.running.ink(mode) }

    public init(
        store: SessionStore,
        isPinned: Binding<Bool>,
        panelHeight: CGFloat,
        onSelectSession: @escaping (AgentSession) -> Void,
        onResetPosition: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        onActivityHover: @escaping (AgentSession, Bool) -> Void = { _, _ in }
    ) {
        self.store = store
        self._isPinned = isPinned
        self.panelHeight = panelHeight
        self.onSelectSession = onSelectSession
        self.onResetPosition = onResetPosition
        self.onQuit = onQuit
        self.onActivityHover = onActivityHover
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelStyle.corner, style: .continuous)
        VStack(spacing: 0) {
            header
            filters
            if store.showPermissionHint { permissionHint }
            list
        }
        .frame(width: PanelStyle.width, height: panelHeight, alignment: .top)
        .background {
            ZStack {
                if !reduceTransparency { VisualEffectView() }
                PanelStyle.surface(mode).opacity(reduceTransparency ? 1 : 0.92)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(ink.opacity(mode == .dark ? 0.16 : 0.11), lineWidth: 0.8).allowsHitTesting(false))
    }

    private var header: some View {
        HStack(spacing: 3) {
            Text("会话")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ink)
                .fixedSize()
            Text(store.notice ?? store.activeSummaryText)
                .font(.system(size: 11.5))
                .foregroundStyle(muted)
                .lineLimit(1)
                .padding(.leading, 6)
                .minimumScaleFactor(0.90)
            Spacer(minLength: 0)
            PanelButton(symbol: "arrow.clockwise", label: "刷新会话", action: store.refreshNow)
            PanelButton(symbol: isPinned ? "pin.fill" : "pin", label: isPinned ? "取消固定" : "固定展开",
                        selected: isPinned) { isPinned.toggle() }
            menu
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.top, 6)
        .frame(height: PanelStyle.headerHeight)
    }

    private var menu: some View {
        Menu {
            if store.unreadCount > 0 {
                Button("全部标为已读（\(store.unreadCount)）") { store.markAllAsRead() }
            }
            if !store.hiddenSessionIds.isEmpty {
                Button(store.showHiddenSessions ? "收起已隐藏会话" : "显示已隐藏会话（\(store.hiddenSessionIds.count)）") {
                    store.showHiddenSessions.toggle()
                }
                Button("恢复全部已隐藏会话") { store.unhideAllSessions() }
                Divider()
            }
            Toggle("悬停预览最近活动", isOn: $store.showActivityOnHover)
            Toggle("使用辅助功能", isOn: Binding(get: { store.useAccessibility }, set: store.setAccessibilityEnabled))
            if store.useAccessibility && !store.accessibilityTrusted {
                Button("授权辅助功能…") { AXSidebarNavigator.requestAccessibilityPermission() }
            }
            Button("重置悬浮球位置", action: onResetPosition)
            Divider()
            Button("退出 SessionOrb", action: onQuit)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(menuHovered ? ink : muted)
                .frame(width: 26, height: 26)
                .background(Circle().fill(menuHovered ? PanelStyle.hover(mode) : .clear))
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 26, height: 26)
        .help("更多操作")
        .accessibilityLabel("更多操作")
        .onHover { menuHovered = $0 }
    }

    private var filters: some View {
        HStack(spacing: 0) {
            ForEach(SessionFilter.allCases) { filter in
                let active = store.selectedFilter == filter
                if filter != .all { Spacer(minLength: 2) }
                Button {
                    store.selectedFilter = filter
                } label: {
                    Text(filter.rawValue)
                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? accent : (hoveredFilter == filter ? ink : muted))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 4)
                        .frame(height: PanelStyle.tabsHeight)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if active { Capsule().fill(accent).frame(height: 2) }
                        }
                }
                .buttonStyle(.plain)
                .onHover { over in
                    if over { hoveredFilter = filter }
                    else if hoveredFilter == filter { hoveredFilter = nil }
                }
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, 15)
        .frame(height: PanelStyle.tabsHeight)
        .background(alignment: .bottom) { ink.opacity(0.12).frame(height: 0.5) }
    }

    private var permissionHint: some View {
        Button {
            AXSidebarNavigator.requestAccessibilityPermission()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "accessibility")
                Text(store.selectedFilter == .antigravity ? "授权后可识别远程会话并精确跳转" : "授权后可在 DSH 中定位到指定会话")
                Spacer()
                Text("去授权").fontWeight(.medium)
                Image(systemName: "chevron.right").font(.system(size: 9))
            }
            .font(.system(size: 11.5))
            .foregroundStyle(accent)
            .padding(.horizontal, 18)
            .frame(height: PanelStyle.bannerHeight)
            .background(accent.opacity(0.06))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var list: some View {
        let items = store.filteredSessions
        if items.isEmpty {
            VStack(spacing: 7) {
                Image(systemName: !store.hasLoaded ? "ellipsis" : store.selectedFilter == .active ? "checkmark.circle" : "tray")
                    .font(.system(size: 21, weight: .light))
                Text(emptyText).font(.system(size: 12.5))
            }
            .foregroundStyle(muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            VStack(spacing: 0) {
                                row(item, nested: false, now: context.date)
                                ForEach(item.sideChats) { child in row(child, nested: true, now: context.date) }
                            }
                            .overlay(alignment: .bottom) {
                                if item.id != items.last?.id {
                                    ink.opacity(0.095).frame(height: 0.5).padding(.leading, 52).padding(.trailing, 10)
                                        .allowsHitTesting(false)
                                }
                            }
                        }
                    }
                    .padding(PanelStyle.inset)
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(store.selectedFilter)
            }
        }
    }

    private var emptyText: String {
        if !store.hasLoaded { return "正在读取本地会话…" }
        if store.selectedFilter == .active { return "暂无进行中的会话" }
        if let source = store.selectedFilter.source { return "最近没有 \(source.displayName) 会话" }
        return "暂无近期会话"
    }

    private func row(_ session: AgentSession, nested: Bool, now: Date) -> some View {
        let hidden = store.isHidden(session)
        return SessionRowView(
            session: session, nested: nested, isHidden: hidden, now: now,
            canJump: session.source == .codex || store.canUseAccessibility,
            previewEnabled: store.showActivityOnHover,
            onActivityHover: { onActivityHover(session, $0) },
            onTap: { onSelectSession(session) },
            onMarkAsRead: { store.markAsRead(session) },
            onToggleHide: {
                if hidden { store.unhideSession(id: session.id) }
                else { store.hideSession(id: session.id) }
            }
        )
    }
}
