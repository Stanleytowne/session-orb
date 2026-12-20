import AppKit
import Combine

@main
final class SessionOrbAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var store: SessionStore!
    private var windowManager: FloatingWindowManager!
    private var setup: SetupWindowController!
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
        setup = SetupWindowController(store: store)
        windowManager = FloatingWindowManager(
            store: store,
            jumpService: .shared,
            onSetup: { [weak self] in self?.showSetup() },
            onQuit: { NSApp.terminate(nil) }
        )

        setupStatusBarItem()
        store.start()
        windowManager.showOrb()
        if store.shouldShowSetupOnLaunch { showSetup() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        setup?.show()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        store?.refreshAccessibilityPermission()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.stop()
    }

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let symbol = NSImage(systemSymbolName: "circle.circle.fill", accessibilityDescription: "SessionOrb")
        symbol?.isTemplate = true
        statusItem.button?.image = symbol
        statusObservation = store.$sessions
            .combineLatest(store.$language, store.$hasLoaded)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.statusItem.button?.toolTip = "SessionOrb  " + self.store.activeSummaryText
            }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let language = store.language
        func add(_ name: String, _ action: Selector, key: String = "") {
            let item = NSMenuItem(title: name, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        add(language[windowManager.isOrbVisible ? .hideOrb : .showOrb], #selector(toggleOrb))
        add(language[.resetPosition], #selector(resetPosition))
        add(language[.refresh], #selector(refreshSessions), key: "r")
        if store.unreadCount > 0 { add(language[.markAllRead(store.unreadCount)], #selector(markRead)) }
        menu.addItem(.separator())
        let languages = NSMenuItem(title: language[.language], action: nil, keyEquivalent: "")
        let choices = NSMenu()
        for choice in LanguageChoice.allCases {
            let item = NSMenuItem(title: choice.name(in: language), action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.rawValue
            item.state = choice == store.languageChoice ? .on : .off
            choices.addItem(item)
        }
        languages.submenu = choices
        menu.addItem(languages)
        add(language[.preview], #selector(togglePreview))
        menu.items.last?.state = store.showActivityOnHover ? .on : .off
        add(language[.accessibility], #selector(toggleAccessibility))
        menu.items.last?.state = store.useAccessibility ? .on : .off
        add(language[.accessibilitySetup], #selector(showSetup))
        menu.addItem(.separator())
        add(language[.quit], #selector(quitApp), key: "q")
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let choice = LanguageChoice(rawValue: id) else { return }
        store.languageChoice = choice
    }

    @objc private func markRead() {
        store.markAllAsRead()
    }

    @objc private func togglePreview() {
        store.showActivityOnHover.toggle()
    }

    @objc private func toggleAccessibility() {
        store.setAccessibilityEnabled(!store.useAccessibility)
        if store.useAccessibility && !store.accessibilityTrusted { showSetup() }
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

    @objc private func showSetup() { setup.show() }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
