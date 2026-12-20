import AppKit
import SwiftUI

@main
final class SessionOrbAppDelegate: NSObject, NSApplicationDelegate {
    private var store: SessionStore!
    private var windowManager: FloatingWindowManager!
    private var statusItem: NSStatusItem!

    static func main() {
        let app = NSApplication.shared
        let delegate = SessionOrbAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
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
        store.stop()
    }

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let img = NSImage(systemSymbolName: "circle.circle.fill", accessibilityDescription: "Session Orb")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "Session Orb - AI 会话悬浮管理"
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "显示 / 隐藏悬浮球", action: #selector(toggleOrb), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "重置悬浮球位置", action: #selector(resetPosition), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "立即刷新会话", action: #selector(refreshSessions), keyEquivalent: "r"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "开启精确对话跳转权限（辅助功能）…", action: #selector(requestAccessibility), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 Session Orb", action: #selector(quitApp), keyEquivalent: "q"))

        for item in menu.items {
            item.target = self
        }
        statusItem.menu = menu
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
