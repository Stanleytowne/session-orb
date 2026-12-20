import AppKit
import Combine

@main
final class SessionOrbAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var store: SessionStore!
    private var windowManager: FloatingWindowManager!
    private var statusItem: NSStatusItem!
    private var statusObservation: AnyCancellable?

    static func main() {
        let app = NSApplication.shared
        let delegate = SessionOrbAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
               $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated
           }) {
            NSApp.terminate(nil)
            return
        }
        store = SessionStore()
        windowManager = FloatingWindowManager(
            store: store,
            jumpService: .shared,
            onQuit: { NSApp.terminate(nil) }
        )

        setupStatusBarItem()
        store.start()
        windowManager.showOrb()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.stop()
    }

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let symbol = NSImage(systemSymbolName: "circle.circle.fill", accessibilityDescription: "SessionOrb")
        symbol?.isTemplate = true
        statusItem.button?.image = symbol
        statusObservation = store.$sessions.receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            self.statusItem.button?.toolTip = "SessionOrb  " + self.store.activeSummaryText
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ name: String, _ action: Selector, key: String = "") {
            let item = NSMenuItem(title: name, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        add(windowManager.isOrbVisible ? "隐藏悬浮球" : "显示悬浮球", #selector(toggleOrb))
        add("重置悬浮球位置", #selector(resetPosition))
        add("刷新会话", #selector(refreshSessions), key: "r")
        if store.unreadCount > 0 { add("全部标为已读（\(store.unreadCount)）", #selector(markRead)) }
        menu.addItem(.separator())
        add("悬停预览最近活动", #selector(togglePreview))
        menu.items.last?.state = store.showActivityOnHover ? .on : .off
        add("使用辅助功能", #selector(toggleAccessibility))
        menu.items.last?.state = store.useAccessibility ? .on : .off
        if store.useAccessibility && !store.accessibilityTrusted {
            add("授权辅助功能…", #selector(requestAccessibility))
        }
        menu.addItem(.separator())
        add("退出 SessionOrb", #selector(quitApp), key: "q")
    }

    @objc private func markRead() {
        store.markAllAsRead()
    }

    @objc private func togglePreview() {
        store.showActivityOnHover.toggle()
    }

    @objc private func toggleAccessibility() {
        store.setAccessibilityEnabled(!store.useAccessibility)
    }

    @objc private func toggleOrb() {
        windowManager.toggleOrbVisibility()
    }

    @objc private func resetPosition() {
        windowManager.showOrb()
        windowManager.resetOrbPosition()
    }

    @objc private func refreshSessions() {
        store.refreshNow()
    }

    @objc private func requestAccessibility() {
        AXSidebarNavigator.requestAccessibilityPermission()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
