import AppKit
import ApplicationServices
import Foundation

public final class SessionJumpService {
    public static let shared = SessionJumpService()

    private let sidebarNavigator: AXSidebarNavigator

    public init(sidebarNavigator: AXSidebarNavigator = .shared) {
        self.sidebarNavigator = sidebarNavigator
    }

    public func jump(to session: AgentSession) {
        jump(to: session.jumpTarget)
    }

    public func jump(to target: JumpTarget) {
        switch target {
        case let .codexThread(id, hostId):
            jumpToCodex(threadId: id, hostId: hostId)

        case let .antigravityConversation(_, title, workspacePath):
            let hint = workspacePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? title
            let pid = activateApp(bundleId: "com.google.antigravity", fallbackAppName: "Antigravity", windowHint: hint)
            scheduleSidebarSelect(pid: pid, bundleId: "com.google.antigravity", title: title, sideTitle: nil, promptIfMissingPermission: true)

        case let .antigravitySideChat(_, parentTitle, _, sideTitle, workspacePath):
            let hint = workspacePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? parentTitle
            let pid = activateApp(bundleId: "com.google.antigravity", fallbackAppName: "Antigravity", windowHint: hint)
            scheduleSidebarSelect(pid: pid, bundleId: "com.google.antigravity", title: parentTitle, sideTitle: sideTitle, promptIfMissingPermission: true)

        case let .deepseekHarnessSession(id, title, workspacePath):
            let hint = workspacePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? title
            let pid = activateApp(bundleId: "com.deepseek.dsh", fallbackAppName: "DeepSeek Harness", windowHint: hint)
            if let url = Self.deepseekHarnessURL(sessionId: id) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    NSWorkspace.shared.open(url)
                }
            }
            scheduleSidebarSelect(pid: pid, bundleId: "com.deepseek.dsh", title: title, sideTitle: nil, promptIfMissingPermission: false)

        case let .url(urlString):
            if let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }

        case let .bundleIdentifier(bundleId, windowHint):
            _ = activateApp(bundleId: bundleId, fallbackAppName: nil, windowHint: windowHint)
        }
    }

    public static func codexDeepLink(threadId: String, hostId: String?) -> URL? {
        var components = URLComponents()
        components.scheme = "codex"
        components.host = "threads"
        components.path = "/\(threadId)"
        if let hostId, !hostId.isEmpty, hostId != "local" {
            components.queryItems = [URLQueryItem(name: "hostId", value: hostId)]
        }
        return components.url
    }

    public static func deepseekHarnessURL(sessionId: String) -> URL? {
        var components = URLComponents()
        components.scheme = "dsh"
        components.host = "session"
        components.path = "/\(sessionId)"
        return components.url
    }

    private func jumpToCodex(threadId: String, hostId: String?) {
        let pid = activateApp(bundleId: "com.openai.chat", fallbackAppName: "ChatGPT", windowHint: nil)
        guard let url = Self.codexDeepLink(threadId: threadId, hostId: hostId) else { return }

        // If Codex Desktop is on another Space, wait briefly for Space transition before firing deep link
        if let pid, AXSidebarNavigator.hasAccessibilityPermission() {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                _ = self?.sidebarNavigator.waitForVisibleWindow(pid: pid, timeout: 0.85)
                DispatchQueue.main.async {
                    NSWorkspace.shared.open(url)
                }
            }
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private func scheduleSidebarSelect(
        pid: pid_t?,
        bundleId: String,
        title: String,
        sideTitle: String?,
        promptIfMissingPermission: Bool
    ) {
        if !AXSidebarNavigator.hasAccessibilityPermission() {
            if promptIfMissingPermission {
                sidebarNavigator.ensurePermissionPromptedOnce()
            }
            return
        }

        let allowSearchFallback = (bundleId == "com.google.antigravity")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            // Wait dynamically for the target app to finish launching / switching Spaces
            var resolvedPid = pid
            let resolveDeadline = Date().addingTimeInterval(1.2)
            while resolvedPid == nil && Date() < resolveDeadline {
                Thread.sleep(forTimeInterval: 0.05)
                resolvedPid = DispatchQueue.main.sync {
                    NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first?.processIdentifier
                }
            }
            guard let targetPid = resolvedPid else { return }

            _ = self.sidebarNavigator.waitForVisibleWindow(pid: targetPid, timeout: 1.4)

            // Fast path: click directly in visible left sidebar
            var switched = self.sidebarNavigator.selectConversation(
                pid: targetPid,
                title: title,
                allowSearchFallback: false
            )
            // Retry once after AX hydration, then use Search Conversations fallback if scrolled off-screen
            if !switched {
                Thread.sleep(forTimeInterval: 0.14)
                switched = self.sidebarNavigator.selectConversation(
                    pid: targetPid,
                    title: title,
                    allowSearchFallback: allowSearchFallback
                )
            }

            // Stage 2: poll for side-chat tab/pill after parent view finishes rendering
            if switched, let sideTitle, !sideTitle.isEmpty {
                let sideDeadline = Date().addingTimeInterval(1.2)
                Thread.sleep(forTimeInterval: 0.18)
                while Date() < sideDeadline {
                    if self.sidebarNavigator.selectSideChatInWindow(pid: targetPid, sideTitle: sideTitle) {
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.11)
                }
            }
        }
    }

    @discardableResult
    private func activateApp(bundleId: String, fallbackAppName: String?, windowHint: String?) -> pid_t? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first
        if let app = running {
            app.unhide()
            app.activate(options: [.activateAllWindows])
            if let windowHint, !windowHint.isEmpty {
                raiseMatchingWindow(pid: app.processIdentifier, hint: windowHint)
            }
            return app.processIdentifier
        }

        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            return nil
        }

        if let fallbackAppName {
            let path = "/Applications/\(fallbackAppName).app"
            if FileManager.default.fileExists(atPath: path) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config)
            }
        }
        return nil
    }

    private func raiseMatchingWindow(pid: pid_t, hint: String) {
        guard AXIsProcessTrusted() else { return }
        let appElement = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else {
            return
        }

        let needle = hint.lowercased()
        for window in windows {
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
               let title = titleRef as? String,
               title.lowercased().contains(needle) {
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                return
            }
        }
    }
}
