import AppKit
import SwiftUI

/// Cancellation is checked both before opening any file and after a background
/// read. Moving directly from one row to another cannot publish a stale result.
final class ActivityHover {
    private(set) var id: String?
    private var task: Task<Void, Never>?
    private let delay: UInt64
    private let refreshInterval: UInt64

    init(delay: UInt64 = 360_000_000, refreshInterval: UInt64 = 2_500_000_000) {
        self.delay = delay
        self.refreshInterval = refreshInterval
    }

    func start(
        id: String,
        session: @escaping () -> AgentSession?,
        render: @escaping (AgentSession, SessionActivity) -> Void,
        onEnd: @escaping () -> Void
    ) {
        stop()
        self.id = id
        let delay = delay
        let refreshInterval = refreshInterval
        task = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: delay)
                let reader = ActivityReader()
                var previous: SessionActivity?
                var status: SessionStatus?
                var title: String?
                while !Task.isCancelled, let item = session(), item.id == id {
                    let activity = await Task.detached(priority: .userInitiated) { reader.read(item) }.value
                    try Task.checkCancellation()
                    guard let current = session(), current.id == id else { break }
                    guard item.activitySource == current.activitySource else { continue }
                    if previous != activity || status != current.status || title != current.title {
                        render(current, activity)
                        previous = activity
                        status = current.status
                        title = current.title
                    }
                    try await Task.sleep(nanoseconds: refreshInterval)
                }
                if !Task.isCancelled { onEnd() }
            } catch { /* a different row took focus, or the list closed */ }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        id = nil
    }

    deinit { task?.cancel() }
}

final class ActivityPreviewController {
    private let hover = ActivityHover()
    private var panel: NSPanel?

    func update(_ item: AgentSession, inside: Bool, store: SessionStore, parent: NSPanel, orb: CGRect) {
        guard inside else {
            if hover.id == item.id { dismiss() }
            return
        }
        guard store.showActivityOnHover, parent.isVisible, hover.id != item.id else { return }
        dismiss()
        let id = item.id
        let anchorY = NSEvent.mouseLocation.y
        hover.start(id: id, session: { [weak store, weak parent] in
            guard let store, store.showActivityOnHover, let parent, parent.isVisible,
                  parent.frame.contains(NSEvent.mouseLocation) else { return nil }
            for row in store.filteredSessions {
                if row.id == id { return row }
                if let side = row.sideChats.first(where: { $0.id == id }) { return side }
            }
            return nil
        }, render: { [weak self, weak parent, weak store] session, activity in
            guard let self, let parent, let store, let screen = parent.screen else { return }
            self.present(session, activity: activity, language: store.language, anchor: anchorY, parent: parent.frame,
                         orb: orb, screen: screen.visibleFrame)
        }, onEnd: { [weak self] in self?.dismiss() })
    }

    func dismiss() {
        hover.stop()
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    // Reuse the empty window between rows. AppKit may retain newly created
    // panels well past orderOut, especially if their fade-in was interrupted.
    private func previewPanel(frame: NSRect) -> NSPanel {
        if let panel { return panel }
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel = window
        return window
    }

    @discardableResult
    func present(_ item: AgentSession, activity: SessionActivity, language: AppLanguage, anchor: CGFloat,
                 parent: CGRect, orb: CGRect, screen: CGRect) -> NSPanel {
        let layout = Self.placement(parent: parent, orb: orb, screen: screen)
        let content = ActivityPreviewView(session: item, activity: activity, width: layout.width, language: language)
        let hosting = NSHostingView(rootView: content)
        let size = NSSize(width: layout.width, height: ceil(hosting.fittingSize.height))
        let y = min(max(anchor - size.height / 2, screen.minY + 8), screen.maxY - size.height - 8)
        let frame = NSRect(origin: NSPoint(x: round(layout.x), y: round(y)), size: size)
        let window = previewPanel(frame: frame)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.wantsLayer = true
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.cornerRadius = 18
        hosting.layer?.masksToBounds = true
        window.contentView = hosting
        window.setFrame(frame, display: true)
        if !window.isVisible {
            window.alphaValue = 0
            window.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.10
                window.animator().alphaValue = 1
            }
        }
        return window
    }

    static func placement(parent: CGRect, orb: CGRect, screen: CGRect) -> (x: CGFloat, width: CGFloat) {
        let group = parent.union(orb)
        let left = group.minX - screen.minX - 18
        let right = screen.maxX - group.maxX - 18
        let preferLeft = parent.midX < orb.midX
        let openLeft = preferLeft ? (left >= 320 || left >= right) : (right < 320 && left > right)
        let width = max(164, min(344, floor(openLeft ? left : right)))
        let target = openLeft ? group.minX - width - 10 : group.maxX + 10
        return (min(max(screen.minX + 8, target), screen.maxX - width - 8), width)
    }
}
