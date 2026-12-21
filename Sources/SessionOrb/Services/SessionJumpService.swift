import AppKit
import ApplicationServices

public final class SessionJumpService {
    public static let shared = SessionJumpService()
    private let sidebarNavigator: AXSidebarNavigator
    private var requestID = UUID()

    enum Route: Equatable {
        case claudeSession(UUID)
        case link(URL)
        case activate(String)
        case sidebar(bundle: String, title: String, side: AntigravitySideQuestion?, workspace: String?)
        case unavailable
    }

    enum Outcome {
        case openedTarget
        case activatedApp
        case notFound
        case sideNotFound
        case unavailable
    }

    public init(sidebarNavigator: AXSidebarNavigator = .shared) {
        self.sidebarNavigator = sidebarNavigator
    }

    func cancelPendingJump() {
        requestID = UUID()
    }

    /// Opening a URL only proves Launch Services accepted it. Never issue an
    /// additional sidebar click for Codex. DSH 0.3.0-rc.4 only handles dsh://open.
    static func route(for target: JumpTarget, useAccessibility: Bool) -> Route {
        switch target {
        case let .codexThread(id, hostId):
            return codexDeepLink(threadId: id, hostId: hostId).map(Route.link) ?? .unavailable
        case let .antigravityConversation(_, title, workspace):
            return useAccessibility
                ? .sidebar(bundle: "com.google.antigravity", title: title, side: nil, workspace: workspace)
                : .activate("com.google.antigravity")
        case let .antigravitySideChat(parentID, title, id, name, workspace):
            let side = AntigravitySideQuestion(id: id, title: name, parentId: parentID, parentTitle: title)
            return useAccessibility
                ? .sidebar(bundle: "com.google.antigravity", title: title, side: side, workspace: workspace)
                : .activate("com.google.antigravity")
        case let .deepseekHarnessSession(_, title, workspace):
            return useAccessibility
                ? .sidebar(bundle: "com.deepseek.dsh", title: title, side: nil, workspace: workspace)
                : .activate("com.deepseek.dsh")
        case let .claudeSession(id):
            return id.map(Route.claudeSession) ?? .unavailable
        case let .url(raw):
            return URL(string: raw).map(Route.link) ?? .unavailable
        case let .bundleIdentifier(bundle, _):
            return .activate(bundle)
        }
    }

    public static func codexDeepLink(threadId: String, hostId: String?) -> URL? {
        guard !threadId.isEmpty, !threadId.contains("/"), threadId != ".", threadId != ".." else { return nil }
        var components = URLComponents()
        components.scheme = "codex"
        components.host = "threads"
        components.path = "/\(threadId)"
        if let hostId, !hostId.isEmpty, hostId != "local" {
            components.queryItems = [URLQueryItem(name: "hostId", value: hostId)]
        }
        return components.url
    }

    func jump(to session: AgentSession, useAccessibility: Bool, completion: @escaping (Outcome) -> Void) {
        let id = UUID()
        requestID = id
        let finish: (Outcome) -> Void = { [weak self] result in
            guard self?.requestID == id else { return }
            completion(result)
        }
        switch Self.route(for: session.jumpTarget, useAccessibility: useAccessibility) {
        case .unavailable:
            finish(.unavailable)
        case let .link(url):
            let workspace = NSWorkspace.shared
            let opened = workspace.urlForApplication(toOpen: url) != nil && workspace.open(url)
            finish(opened ? .openedTarget : .unavailable)
        case let .claudeSession(sessionID):
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.googlecode.iterm2").isEmpty else {
                finish(.unavailable)
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let found = ClaudeTerminal.focus(sessionID) {
                    DispatchQueue.main.sync { self.requestID == id }
                }
                DispatchQueue.main.async {
                    guard self.requestID == id else { return }
                    guard found else { finish(.notFound); return }
                    finish(.openedTarget)
                }
            }
        case let .activate(bundle):
            activateApp(bundle) { finish($0 == nil ? .unavailable : .activatedApp) }
        case let .sidebar(bundle, title, side, workspace):
            activateApp(bundle) { [weak self] app in
                guard let self, self.requestID == id else { return }
                guard let app else { finish(.unavailable); return }
                // A translated fallback title is never an addressable sidebar item.
                guard !title.isEmpty else { finish(.notFound); return }
                let pid = app.processIdentifier
                DispatchQueue.global(qos: .userInitiated).async {
                    let navigator = self.sidebarNavigator
                    func current() -> Bool {
                        DispatchQueue.main.sync { self.requestID == id && app.isActive }
                    }
                    guard navigator.waitForVisibleWindow(pid: pid, timeout: 2), current() else {
                        DispatchQueue.main.async { finish(.notFound) }
                        return
                    }
                    if let workspace, !workspace.isEmpty {
                        self.raiseMatchingWindow(pid: pid, hint: URL(fileURLWithPath: workspace).lastPathComponent)
                    }
                    guard current() else { return }
                    if let side {
                        let opened = navigator.selectSideChat(pid: pid, target: side, current: current)
                        DispatchQueue.main.async { finish(opened ? .openedTarget : .sideNotFound) }
                        return
                    }
                    let remoteID = session.source == .antigravity
                        ? AXSidebarScanner.validatedRemoteID(session.rawId) : nil
                    var found = navigator.selectConversation(
                        pid: pid, title: title, allowSearchFallback: false, remoteID: remoteID, stillCurrent: current
                    )
                    if !found && current() {
                        Thread.sleep(forTimeInterval: 0.14)
                        if current() {
                            found = navigator.selectConversation(
                                pid: pid, title: title, allowSearchFallback: bundle == "com.google.antigravity",
                                remoteID: remoteID, stillCurrent: current
                            )
                        }
                    }
                    let result: Outcome = found ? .openedTarget : .notFound
                    DispatchQueue.main.async { finish(result) }
                }
            }
        }
    }

    private func activateApp(_ bundle: String, completion: @escaping (NSRunningApplication?) -> Void) {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first {
            app.unhide()
            app.activate(options: [.activateAllWindows])
            completion(app)
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            completion(nil)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, _ in
            DispatchQueue.main.async { completion(app) }
        }
    }

    private func raiseMatchingWindow(pid: pid_t, hint: String) {
        guard !hint.isEmpty else { return }
        let app = AXUIElementCreateApplication(pid)
        let windows = AXElementHelpers.orderedWindows(for: app)
        guard windows.count > 1 else { return }
        for window in windows {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success,
               let title = value as? String, title.localizedCaseInsensitiveContains(hint) {
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                return
            }
        }
    }
}
