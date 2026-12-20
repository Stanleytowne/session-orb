import AppKit
import Combine
import SwiftUI

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onDismiss: (() -> Void)?

    override func cancelOperation(_ sender: Any?) { onDismiss?() }
}

private final class OrbInteractiveHostingView<Content: View>: NSHostingView<Content> {
    var onHoverChanged: ((Bool) -> Void)?
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?
    var onClick: (() -> Void)?

    private var trackingArea: NSTrackingArea?
    private var mouseDownScreenPoint: NSPoint?
    private var lastDragScreenPoint: NSPoint?
    private var didDrag = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        // Track tightly around the visible 36pt orb rather than the transparent shadow margin
        let hitInset = max(0, (bounds.width - (OrbView.orbDiameter + 4)) / 2)
        let hitRect = bounds.insetBy(dx: hitInset, dy: hitInset)
        let area = NSTrackingArea(
            rect: hitRect,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(false)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return hypot(local.x - bounds.midX, local.y - bounds.midY) <= OrbView.orbDiameter / 2 + 2 ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        let screenPt = NSEvent.mouseLocation
        mouseDownScreenPoint = screenPt
        lastDragScreenPoint = screenPt
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        let screenPt = NSEvent.mouseLocation
        if let start = mouseDownScreenPoint {
            let dist = hypot(screenPt.x - start.x, screenPt.y - start.y)
            if dist > 4 {
                didDrag = true
            }
        }
        if didDrag, let last = lastDragScreenPoint {
            onDragDelta?(screenPt.x - last.x, screenPt.y - last.y)
            lastDragScreenPoint = screenPt
        }
    }

    override func mouseUp(with event: NSEvent) {
        if didDrag {
            onDragEnded?()
        } else {
            onClick?()
        }
        mouseDownScreenPoint = nil
        lastDragScreenPoint = nil
        didDrag = false
    }
}

private final class PopoverTrackingHostingView<Content: View>: NSHostingView<Content> {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(false)
    }
}

public final class FloatingWindowManager: ObservableObject {
    private let store: SessionStore
    private let jumpService: SessionJumpService
    private let activityPreview = ActivityPreviewController()
    private let onSetup: () -> Void
    private let onQuit: () -> Void

    private var orbPanel: FloatingPanel!
    private var popoverPanel: FloatingPanel!
    private var orbHostingView: OrbInteractiveHostingView<OrbView>!
    private var popoverHostingView: PopoverTrackingHostingView<SessionPopoverView>!

    private let orbSize = NSSize(width: OrbView.canvasSize, height: OrbView.canvasSize)
    private let orbVisualDiameter: CGFloat = OrbView.orbDiameter
    private let popoverWidth = PanelStyle.width
    private var currentPopoverHeight: CGFloat = 260

    private var isOrbHovered = false
    private var isPopoverVisible = false
    @Published public private(set) var isPinned = false {
        didSet {
            guard oldValue != isPinned else { return }
            popoverHostingView?.rootView = makePopoverView(height: currentPopoverHeight)
            updateOrbAppearance()
            if isPinned { cancelScheduledClose() } else { scheduleClosePopover() }
        }
    }
    @Published public var isOrbVisible = true

    private var closeWorkItem: DispatchWorkItem?
    private var menuTrackingDepth = 0
    private var cancellables: Set<AnyCancellable> = []

    private let posXKey = "SessionOrb.orbOriginX"
    private let posYKey = "SessionOrb.orbOriginY"

    public init(
        store: SessionStore,
        jumpService: SessionJumpService = .shared,
        onSetup: @escaping () -> Void = AXSidebarNavigator.requestAccessibilityPermission,
        onQuit: @escaping () -> Void
    ) {
        self.store = store
        self.jumpService = jumpService
        self.onSetup = onSetup
        self.onQuit = onQuit
        setupOrbPanel()
        clampOrbToScreen()
        observeStoreChanges()
    }

    public func showOrb() {
        isOrbVisible = true
        orbPanel.orderFrontRegardless()
    }

    public func toggleOrbVisibility() {
        if isOrbVisible {
            isPinned = false
            hidePopover(immediate: true)
            orbPanel.orderOut(nil)
            isOrbVisible = false
        } else {
            showOrb()
        }
    }

    public func resetOrbPosition() {
        let origin = defaultOrbOrigin()
        orbPanel.setFrameOrigin(origin)
        saveOrbPosition(origin)
        if isPopoverVisible {
            repositionPopover()
        }
    }

    private func observeStoreChanges() {
        let notifications = NotificationCenter.default
        notifications.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.clampOrbToScreen() }
            .store(in: &cancellables)
        notifications.publisher(for: NSMenu.didBeginTrackingNotification)
            .sink { [weak self] _ in
                self?.activityPreview.dismiss()
                self?.menuTrackingDepth += 1
                self?.cancelScheduledClose()
            }
            .store(in: &cancellables)
        notifications.publisher(for: NSMenu.didEndTrackingNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.menuTrackingDepth = max(0, self.menuTrackingDepth - 1)
                self.scheduleClosePopover()
            }
            .store(in: &cancellables)
        store.$language.dropFirst()
            .sink { [weak self] _ in self?.activityPreview.dismiss() }
            .store(in: &cancellables)
        store.$selectedFilter.dropFirst()
            .sink { [weak self] _ in self?.activityPreview.dismiss() }
            .store(in: &cancellables)
        store.$showActivityOnHover.dropFirst().filter { !$0 }
            .sink { [weak self] _ in self?.activityPreview.dismiss() }
            .store(in: &cancellables)
        store.$useAccessibility.dropFirst().filter { !$0 }
            .sink { [weak self] _ in self?.jumpService.cancelPendingJump() }
            .store(in: &cancellables)
        store.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard self?.isPopoverVisible == true else { return }
                self?.updatePopoverHeightIfNeeded()
            }
            .store(in: &cancellables)
    }

    private func computePopoverHeight() -> CGFloat {
        PanelStyle.height(items: store.filteredSessions, showBanner: store.showPermissionHint)
    }

    private func updatePopoverHeightIfNeeded() {
        let desired = computePopoverHeight()
        guard abs(desired - currentPopoverHeight) > 1 else { return }

        // Keep the top edge (maxY) anchored when resizing while visible so the header
        // and filter tabs NEVER jump away from under the user's cursor.
        let oldFrame = popoverPanel.frame
        currentPopoverHeight = desired
        popoverHostingView.rootView = makePopoverView(height: desired)
        popoverHostingView.frame = NSRect(x: 0, y: 0, width: popoverWidth, height: desired)

        if isPopoverVisible {
            let frame = FloatingGeometry.popoverFrame(near: visibleOrbFrame(), height: desired,
                                                      in: visibleFrame, anchorTop: oldFrame.maxY)
            popoverPanel.setFrame(frame, display: true)
            scheduleClosePopover()
        } else {
            popoverPanel.setContentSize(NSSize(width: popoverWidth, height: desired))
        }
    }

    private func setupOrbPanel() {
        let origin = loadOrbPosition() ?? defaultOrbOrigin()
        let frame = NSRect(origin: origin, size: orbSize)

        let panel = FloatingPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false

        panel.onDismiss = { [weak self] in self?.dismiss() }
        let hosting = OrbInteractiveHostingView(rootView: makeOrbView())
        hosting.frame = NSRect(origin: .zero, size: orbSize)

        hosting.onHoverChanged = { [weak self] hovered in
            self?.handleOrbHover(hovered)
        }
        hosting.onDragDelta = { [weak self] dx, dy in
            self?.moveOrb(dx: dx, dy: dy)
        }
        hosting.onDragEnded = { [weak self] in
            guard let self else { return }
            self.clampOrbToScreen()
            self.saveOrbPosition(self.orbPanel.frame.origin)
        }
        hosting.onClick = { [weak self] in
            self?.handleOrbClick()
        }

        panel.contentView = hosting
        self.orbPanel = panel
        self.orbHostingView = hosting
    }

    private func makePopoverView(height: CGFloat) -> SessionPopoverView {
        let pinnedBinding = Binding<Bool>(
            get: { [weak self] in self?.isPinned ?? false },
            set: { [weak self] newValue in
                guard let self else { return }
                self.isPinned = newValue
            }
        )

        return SessionPopoverView(
            store: store,
            isPinned: pinnedBinding,
            panelHeight: height,
            onSelectSession: { [weak self] session in
                guard let self else { return }
                self.activityPreview.dismiss()
                self.jumpService.jump(to: session, useAccessibility: self.store.canUseAccessibility) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .openedTarget:
                        self.store.markAsRead(session)
                    case .activatedApp:
                        self.store.showNotice(.activated)
                    case .sideNotFound:
                        self.store.showNotice(.sideNotFound)
                        return
                    case .notFound:
                        self.store.showNotice(.notFound)
                        return
                    case .unavailable:
                        self.store.showNotice(.unavailable)
                        return
                    }
                    if !self.isPinned { self.hidePopover(immediate: true) }
                }
            },
            onResetPosition: { [weak self] in
                self?.resetOrbPosition()
            },
            onSetup: onSetup,
            onQuit: onQuit,
            onActivityHover: { [weak self] session, inside in
                guard let self, self.isPopoverVisible else { return }
                self.activityPreview.update(session, inside: inside, store: self.store,
                                            parent: self.popoverPanel, orb: self.visibleOrbFrame())
            }
        )
    }

    private func setupPopoverPanel() {
        currentPopoverHeight = computePopoverHeight()
        let frame = NSRect(x: 0, y: 0, width: popoverWidth, height: currentPopoverHeight)
        let panel = FloatingPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0

        panel.onDismiss = { [weak self] in self?.dismiss() }
        let hosting = PopoverTrackingHostingView(rootView: makePopoverView(height: currentPopoverHeight))
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = PanelStyle.corner
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        hosting.onHoverChanged = { [weak self] hovered in
            self?.handlePopoverHover(hovered)
        }

        panel.contentView = hosting
        self.popoverPanel = panel
        self.popoverHostingView = hosting
    }

    private func handleOrbHover(_ hovered: Bool) {
        isOrbHovered = hovered
        updateOrbAppearance()
        if hovered {
            cancelScheduledClose()
            showPopover()
        } else {
            scheduleClosePopover()
        }
    }

    private func handlePopoverHover(_ hovered: Bool) {
        if !hovered { activityPreview.dismiss() }
        if hovered {
            cancelScheduledClose()
        } else {
            scheduleClosePopover()
        }
    }

    private func handleOrbClick() {
        if isPopoverVisible && isPinned {
            dismiss()
        } else {
            isPinned = true
            showPopover()
            // Explicitly pinning should expose the rows to keyboard and
            // VoiceOver users. Hover alone must leave keyboard focus alone.
            popoverPanel?.makeKeyAndOrderFront(nil)
        }
    }

    private func dismiss() {
        isPinned = false
        hidePopover(immediate: false)
    }

    private func makeOrbView() -> OrbView {
        OrbView(
            store: store,
            isHoveredOrPinned: isOrbHovered || isPinned || isPopoverVisible,
            onToggle: { [weak self] in self?.handleOrbClick() }
        )
    }

    private func updateOrbAppearance() {
        orbHostingView.rootView = makeOrbView()
    }

    private func moveOrb(dx: CGFloat, dy: CGFloat) {
        var origin = orbPanel.frame.origin
        origin.x += dx
        origin.y += dy
        orbPanel.setFrameOrigin(origin)
        if isPopoverVisible {
            repositionPopover()
        }
    }

    private func clampOrbToScreen() {
        guard let screen = currentScreen() else { return }
        let origin = FloatingGeometry.orbOrigin(for: orbPanel.frame, in: screen.visibleFrame)
        orbPanel.setFrameOrigin(origin)
        if isPopoverVisible {
            repositionPopover()
        }
    }

    private func showPopover() {
        cancelScheduledClose()
        guard isOrbVisible, !isPopoverVisible else { return }
        // Keep only the orb alive until the first interaction. The list, icons
        // and scroll view don't need to subscribe to live updates at launch.
        if popoverPanel == nil { setupPopoverPanel() }
        store.refreshNow()
        updatePopoverHeightIfNeeded()
        repositionPopover()
        isPopoverVisible = true
        popoverPanel.alphaValue = 0
        popoverPanel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            popoverPanel.animator().alphaValue = 1
        }
        updateOrbAppearance()
    }

    // Rely on tracking areas. Only recheck while the pointer is crossing the small
    // gap between windows, instead of running a 20 Hz timer while the panel is open.
    private func scheduleClosePopover() {
        guard isPopoverVisible, !isPinned, menuTrackingDepth == 0 else { return }
        cancelScheduledClose()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.closeWorkItem = nil
            guard self.isPopoverVisible, !self.isPinned, self.menuTrackingDepth == 0 else { return }
            let point = NSEvent.mouseLocation
            let orb = self.visibleOrbFrame()
            let panel = self.popoverPanel.frame
            if panel.contains(point) || orb.insetBy(dx: -2, dy: -2).contains(point) { return }
            if FloatingGeometry.contains(point, orb: orb, popover: panel) {
                self.scheduleClosePopover()
            } else {
                self.hidePopover(immediate: false)
            }
        }
        closeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11, execute: work)
    }

    private func cancelScheduledClose() {
        closeWorkItem?.cancel()
        closeWorkItem = nil
    }

    private func hidePopover(immediate: Bool) {
        activityPreview.dismiss()
        cancelScheduledClose()
        guard isPopoverVisible else { return }
        isPopoverVisible = false
        isOrbHovered = false
        updateOrbAppearance()

        if immediate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            popoverPanel.alphaValue = 0
            popoverPanel.orderOut(nil)
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.085
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                popoverPanel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                if self?.isPopoverVisible == false {
                    self?.popoverPanel.orderOut(nil)
                }
            })
        }
    }

    private func visibleOrbFrame() -> NSRect {
        let f = orbPanel.frame
        let inset = (orbSize.width - orbVisualDiameter) / 2
        return f.insetBy(dx: inset, dy: inset)
    }

    private var visibleFrame: NSRect {
        (currentScreen() ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func repositionPopover() {
        activityPreview.dismiss()
        let frame = FloatingGeometry.popoverFrame(near: visibleOrbFrame(), height: currentPopoverHeight, in: visibleFrame)
        popoverPanel.setFrame(frame, display: true)
    }

    private func currentScreen() -> NSScreen? {
        let center = NSPoint(x: orbPanel.frame.midX, y: orbPanel.frame.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main
    }

    private func defaultOrbOrigin() -> NSPoint {
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(
            x: vf.maxX - orbSize.width - 18,
            y: vf.midY + 60
        )
    }

    private func loadOrbPosition() -> NSPoint? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: posXKey) != nil,
              defaults.object(forKey: posYKey) != nil else {
            return nil
        }
        let pt = NSPoint(x: defaults.double(forKey: posXKey), y: defaults.double(forKey: posYKey))
        let onAnyScreen = NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: -20, dy: -20).contains(pt) }
        return onAnyScreen ? pt : nil
    }

    private func saveOrbPosition(_ origin: NSPoint) {
        let defaults = UserDefaults.standard
        defaults.set(origin.x, forKey: posXKey)
        defaults.set(origin.y, forKey: posYKey)
    }
}
