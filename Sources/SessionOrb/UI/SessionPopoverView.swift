import SwiftUI

public struct SessionPopoverView: View {
    @ObservedObject var store: SessionStore
    @Binding var isPinned: Bool
    let panelHeight: CGFloat
    let onSelectSession: (AgentSession) -> Void
    let onResetPosition: () -> Void
    let onSetup: () -> Void
    let onQuit: () -> Void
    let onActivityHover: (AgentSession, Bool) -> Void

    @Environment(\.colorScheme) private var mode
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hoveredFilter: SessionFilter?
    @State private var menuHovered = false

    private var language: AppLanguage { store.language }
    private var ink: Color { PanelStyle.text(mode) }
    private var muted: Color { PanelStyle.secondary(mode) }
    private var accent: Color { SessionStatus.running.ink(mode) }

    public init(
        store: SessionStore,
        isPinned: Binding<Bool>,
        panelHeight: CGFloat,
        onSelectSession: @escaping (AgentSession) -> Void,
        onResetPosition: @escaping () -> Void,
        onSetup: @escaping () -> Void = AXSidebarNavigator.requestAccessibilityPermission,
        onQuit: @escaping () -> Void,
        onActivityHover: @escaping (AgentSession, Bool) -> Void = { _, _ in }
    ) {
        self.store = store
        self._isPinned = isPinned
        self.panelHeight = panelHeight
        self.onSelectSession = onSelectSession
        self.onResetPosition = onResetPosition
        self.onSetup = onSetup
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
            Text(language[.sessions])
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ink)
                .fixedSize()
            Text(store.notice.map { language[$0] } ?? store.activeSummaryText)
                .font(.system(size: 11.5))
                .foregroundStyle(muted)
                .lineLimit(1)
                .padding(.leading, 6)
                .minimumScaleFactor(0.90)
            Spacer(minLength: 0)
            PanelButton(symbol: "arrow.clockwise", label: language[.refresh], action: store.refreshNow)
            PanelButton(symbol: isPinned ? "pin.fill" : "pin", label: isPinned ? language[.unpin] : language[.pin],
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
                Button(language[.markAllRead(store.unreadCount)]) { store.markAllAsRead() }
            }
            if !store.hiddenSessionIds.isEmpty {
                Toggle(language[.showHidden(store.hiddenSessionIds.count)], isOn: $store.showHiddenSessions)
                Button(language[.restoreAll]) { store.unhideAllSessions() }
                Divider()
            }
            Menu(language[.language]) {
                Picker(language[.language], selection: $store.languageChoice) {
                    ForEach(LanguageChoice.allCases, id: \.self) { choice in
                        Text(choice.name(in: language)).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.inline)
            }
            Toggle(language[.preview], isOn: $store.showActivityOnHover)
            Toggle(language[.accessibility], isOn: Binding(get: { store.useAccessibility }, set: { enabled in
                store.setAccessibilityEnabled(enabled)
                if enabled && !store.accessibilityTrusted { onSetup() }
            }))
            Button(language[.accessibilitySetup], action: onSetup)
            Button(language[.resetPosition], action: onResetPosition)
            Divider()
            Button(language[.quit], action: onQuit)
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
        .help(language[.more])
        .accessibilityLabel(language[.more])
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
                    Text(filter.title(in: language))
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
        Button(action: onSetup) {
            HStack(spacing: 5) {
                Image(systemName: "accessibility")
                Text(store.selectedFilter == .antigravity ? language[.seeRemote] : language[.locateDSH])
                Spacer()
                Text(language[.grant]).fontWeight(.medium)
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
        if !store.hasLoaded { return language[.loading] }
        if store.selectedFilter == .active { return language[.noActive] }
        if let source = store.selectedFilter.source { return language[.noSessions(source.displayName)] }
        return language[.noRecent]
    }

    private func row(_ session: AgentSession, nested: Bool, now: Date) -> some View {
        let hidden = store.isHidden(session)
        return SessionRowView(
            session: session, language: language, nested: nested, isHidden: hidden, now: now,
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
