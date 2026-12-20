import AppKit
import Combine
import SwiftUI

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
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
        }
        lastDragScreenPoint = screenPt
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
    private let onQuit: () -> Void

    private var orbPanel: FloatingPanel!
    private var popoverPanel: FloatingPanel!
    private var orbHostingView: OrbInteractiveHostingView<OrbView>!
    private var popoverHostingView: PopoverTrackingHostingView<SessionPopoverView>!

    private let orbSize = NSSize(width: OrbView.canvasSize, height: OrbView.canvasSize)
    private let orbVisualDiameter: CGFloat = OrbView.orbDiameter
    private let popoverWidth: CGFloat = 356
    private var currentPopoverHeight: CGFloat = 260

    private var isOrbHovered = false
    private var isPopoverHovered = false
    private var isPopoverVisible = false
    @Published public var isPinned = false
    @Published public var isOrbVisible = true

    private var closeWorkItem: DispatchWorkItem?
    private var hoverWatchTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []

    private let posXKey = "SessionOrb.orbOriginX"
    private let posYKey = "SessionOrb.orbOriginY"

    public init(
        store: SessionStore,
        jumpService: SessionJumpService = .shared,
        onQuit: @escaping () -> Void
    ) {
        self.store = store
        self.jumpService = jumpService
        self.onQuit = onQuit
        setupOrbPanel()
        setupPopoverPanel()
        observeStoreChanges()
    }

    public func showOrb() {
        isOrbVisible = true
        orbPanel.orderFrontRegardless()
    }

    public func toggleOrbVisibility() {
        if isOrbVisible {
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
        store.$allSessions
            .combineLatest(store.$selectedFilter, store.$hiddenSessionIds, store.$showHiddenSessions)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _, _ in
                self?.updatePopoverHeightIfNeeded()
            }
            .store(in: &cancellables)
    }

    private func computePopoverHeight() -> CGFloat {
        let items = store.filteredSessions
        let count = items.count
        let bannerExtra: CGFloat = (store.selectedFilter == .antigravity && !AXSidebarNavigator.hasAccessibilityPermission()) ? 28 : 0
        if count == 0 {
            return 146 + bannerExtra
        }
        let sideChatCount = items.reduce(0) { $0 + $1.sideChats.count }
        // Header + filter strip (~76pt) + optional banner + vertical padding (16pt) + parent rows (49pt) + nested side rows (34pt)
        let rowArea = CGFloat(count) * 49
            + CGFloat(max(0, count - 1)) * 5
            + CGFloat(sideChatCount) * 34
            + 16
        return min(max(76 + bannerExtra + rowArea, 146 + bannerExtra), 440)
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
            let vf = (currentScreen() ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var newY = oldFrame.maxY - desired
            if newY < vf.minY + 10 {
                newY = vf.minY + 10
            }
            if newY + desired > vf.maxY - 10 {
                newY = vf.maxY - desired - 10
            }
            let newFrame = NSRect(x: oldFrame.origin.x, y: round(newY), width: popoverWidth, height: desired)
            popoverPanel.setFrame(newFrame, display: true)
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

        let hosting = OrbInteractiveHostingView(rootView: OrbView(store: store, isHoveredOrPinned: false))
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
                self.updateOrbAppearance()
                if !newValue && !self.isMouseInsideHoverZone() {
                    self.scheduleClosePopover()
                }
            }
        )

        return SessionPopoverView(
            store: store,
            isPinned: pinnedBinding,
            panelHeight: height,
            onSelectSession: { [weak self] session in
                guard let self else { return }
                self.jumpService.jump(to: session, useAccessibility: self.store.canUseAccessibility) { [weak self] result in
                    guard let self else { return }
                    if result == .openedTarget { self.store.markAsRead(session) }
                    if !self.isPinned { self.hidePopover(immediate: true) }
                }
            },
            onResetPosition: { [weak self] in
                self?.resetOrbPosition()
            },
            onQuit: onQuit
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

        let hosting = PopoverTrackingHostingView(rootView: makePopoverView(height: currentPopoverHeight))
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 16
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
        isPopoverHovered = hovered
        if hovered {
            cancelScheduledClose()
        } else {
            scheduleClosePopover()
        }
    }

    private func handleOrbClick() {
        if isPopoverVisible && isPinned {
            isPinned = false
            hidePopover(immediate: false)
        } else {
            isPinned = true
            showPopover()
        }
        updateOrbAppearance()
    }

    private func updateOrbAppearance() {
        orbHostingView.rootView = OrbView(
            store: store,
            isHoveredOrPinned: isOrbHovered || isPinned || isPopoverVisible
        )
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
        let vf = screen.visibleFrame
        var origin = orbPanel.frame.origin
        origin.x = min(max(origin.x, vf.minX + 4), vf.maxX - orbSize.width - 4)
        origin.y = min(max(origin.y, vf.minY + 4), vf.maxY - orbSize.height - 4)
        orbPanel.setFrameOrigin(origin)
        if isPopoverVisible {
            repositionPopover()
        }
    }

    private func showPopover() {
        cancelScheduledClose()
        store.refreshNow()
        updatePopoverHeightIfNeeded()
        repositionPopover()

        if !isPopoverVisible {
            isPopoverVisible = true
            popoverPanel.alphaValue = 0
            popoverPanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                popoverPanel.animator().alphaValue = 1
            }
            startHoverWatchTimer()
            updateOrbAppearance()
        }
    }

    private func scheduleClosePopover() {
        guard !isPinned else { return }
        cancelScheduledClose()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if !self.isPinned && !self.isMouseInsideHoverZone() {
                self.hidePopover(immediate: false)
            }
        }
        closeWorkItem = work
        // Snappy 50ms grace period so cursor leaves -> box vanishes immediately
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func cancelScheduledClose() {
        closeWorkItem?.cancel()
        closeWorkItem = nil
    }

    private func hidePopover(immediate: Bool) {
        cancelScheduledClose()
        stopHoverWatchTimer()
        guard isPopoverVisible else { return }
        isPopoverVisible = false
        isPopoverHovered = false
        isOrbHovered = false
        updateOrbAppearance()

        if immediate {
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

    private func startHoverWatchTimer() {
        stopHoverWatchTimer()
        hoverWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, self.isPopoverVisible, !self.isPinned else { return }
            if !self.isMouseInsideHoverZone() && self.closeWorkItem == nil {
                self.scheduleClosePopover()
            }
        }
        RunLoop.main.add(hoverWatchTimer!, forMode: .common)
    }

    private func stopHoverWatchTimer() {
        hoverWatchTimer?.invalidate()
        hoverWatchTimer = nil
    }

    /// Exact hover zone: visible orb circle + popover frame + narrow bridge connecting them.
    /// No bloated outer padding so leaving the orb or card triggers instant collapse.
    private func isMouseInsideHoverZone() -> Bool {
        let pt = NSEvent.mouseLocation
        let orbVisualRect = visibleOrbFrame()
        let popRect = popoverPanel.frame

        if orbVisualRect.insetBy(dx: -3, dy: -3).contains(pt) || popRect.contains(pt) {
            return true
        }

        // Narrow bridge strictly in the gap between visible orb and popover
        let bridgeMinX = min(orbVisualRect.maxX, popRect.maxX) - 2
        let bridgeMaxX = max(orbVisualRect.minX, popRect.minX) + 2
        if bridgeMaxX > bridgeMinX {
            let bridgeRect = NSRect(
                x: bridgeMinX,
                y: orbVisualRect.minY - 6,
                width: bridgeMaxX - bridgeMinX,
                height: orbVisualRect.height + 12
            )
            if bridgeRect.contains(pt) {
                return true
            }
        }
        return false
    }

    private func visibleOrbFrame() -> NSRect {
        let f = orbPanel.frame
        let inset = (orbSize.width - orbVisualDiameter) / 2
        return f.insetBy(dx: inset, dy: inset)
    }

    private func repositionPopover() {
        let orbFrame = visibleOrbFrame()
        let screen = currentScreen() ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let gap: CGFloat = 8
        let openLeft = orbFrame.midX > vf.midX

        var x = openLeft
            ? orbFrame.minX - popoverWidth - gap
            : orbFrame.maxX + gap

        if x < vf.minX + 8 {
            x = orbFrame.maxX + gap
        }
        if x + popoverWidth > vf.maxX - 8 {
            x = vf.maxX - popoverWidth - 8
        }

        var y = orbFrame.midY - currentPopoverHeight / 2
        if y + currentPopoverHeight > vf.maxY - 10 {
            y = vf.maxY - currentPopoverHeight - 10
        }
        if y < vf.minY + 10 {
            y = vf.minY + 10
        }

        popoverPanel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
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
