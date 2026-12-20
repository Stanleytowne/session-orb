import AppKit
import ApplicationServices
import Foundation

/// High-level facade for navigating Electron/macOS AI desktop apps via Accessibility (`AXUIElement`).
public final class AXSidebarNavigator {
    public static let shared = AXSidebarNavigator()

    private var hasPromptedThisSession = false
    private let traceLock = NSLock()
    private var _lastTrace: [String] = []

    public init() {}

    public var lastTrace: [String] {
        traceLock.lock()
        defer { traceLock.unlock() }
        return _lastTrace
    }

    private func recordTrace(_ lines: [String]) {
        traceLock.lock()
        _lastTrace = lines
        traceLock.unlock()
    }

    // MARK: - Permissions

    public static func hasAccessibilityPermission() -> Bool {
        AXIsProcessTrusted()
    }

    public func ensurePermissionPromptedOnce() {
        guard !AXIsProcessTrusted(), !hasPromptedThisSession else { return }
        hasPromptedThisSession = true
        Self.requestAccessibilityPermission()
    }

    public static func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Sidebar Reading Facade

    public func readSidebarConversations(
        pid: pid_t,
        excludedLabels: Set<String> = [],
        sidebarMaxWidth: CGFloat = 380,
        limit: Int = 20
    ) -> [SidebarConversationItem] {
        AXSidebarScanner.readSidebarConversations(
            pid: pid,
            excludedLabels: excludedLabels,
            sidebarMaxWidth: sidebarMaxWidth,
            limit: limit
        )
    }

    public func debugDumpSidebar(pid: pid_t) -> [String] {
        AXSidebarScanner.debugDumpSidebar(pid: pid)
    }

    public static func extractConversationItem(
        from rawStrings: [String],
        yPosition: CGFloat,
        excludedNormalized: Set<String>
    ) -> SidebarConversationItem? {
        AXSidebarScanner.extractConversationItem(
            from: rawStrings,
            yPosition: yPosition,
            excludedNormalized: excludedNormalized
        )
    }

    public static func parseRelativeAge(_ text: String) -> TimeInterval? {
        AXSidebarScanner.parseRelativeAge(text)
    }

    // MARK: - Navigation

    /// Polls until the target app is frontmost and exposes a real visible window on the active Space.
    @discardableResult
    public func waitForVisibleWindow(pid: pid_t, timeout: TimeInterval = 1.4) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        _ = AXElementHelpers.enableElectronAccessibility(for: appElement)

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let isActive = NSRunningApplication(processIdentifier: pid)?.isActive ?? false
            let hasWindow = AXElementHelpers.orderedWindows(for: appElement).contains {
                guard let f = AXElementHelpers.frame(of: $0) else { return false }
                return f.width > 300 && f.height > 200
            }
            if isActive && hasWindow {
                return true
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        return false
    }

    /// Finds a conversation row matching `title` in the app's left sidebar and activates it.
    /// Falls back to "Search Conversations" when the target is scrolled off-screen.
    @discardableResult
    public func selectConversation(
        pid: pid_t,
        title: String,
        sidebarMaxWidth: CGFloat = 430,
        allowSearchFallback: Bool = true
    ) -> Bool {
        var trace: [String] = ["target=\(title)", "pid=\(pid)", "trusted=\(AXIsProcessTrusted())"]
        defer { recordTrace(trace) }

        guard AXIsProcessTrusted() else {
            trace.append("abort: not trusted")
            return false
        }
        let normalizedTarget = Self.normalize(title)
        guard !normalizedTarget.isEmpty else { return false }

        let appElement = AXUIElementCreateApplication(pid)
        let (manual, enhanced) = AXElementHelpers.enableElectronAccessibility(for: appElement)
        trace.append("enableAX: manual=\(manual.rawValue) enhanced=\(enhanced.rawValue)")

        let windows = AXElementHelpers.orderedWindows(for: appElement)
        trace.append("windows=\(windows.count)")

        for (wIdx, window) in windows.enumerated() {
            guard let winFrame = AXElementHelpers.frame(of: window), winFrame.width > 100 else { continue }
            let sidebarRightEdge = winFrame.minX + min(sidebarMaxWidth, winFrame.width * 0.45)
            trace.append("win[\(wIdx)]=\(Int(winFrame.origin.x)),\(Int(winFrame.origin.y)) \(Int(winFrame.width))x\(Int(winFrame.height))")

            let (matched, visited) = Self.findSidebarMatch(
                in: window,
                normalizedTarget: normalizedTarget,
                sidebarRightEdge: sidebarRightEdge
            )
            trace.append("win[\(wIdx)] visited=\(visited) matched=\(matched != nil)")
            if let matched {
                let ok = AXElementHelpers.activateElement(matched)
                trace.append("activate=\(ok)")
                if ok { return true }
            }
        }

        if allowSearchFallback,
           let firstWindow = windows.first(where: { (AXElementHelpers.frame(of: $0)?.width ?? 0) > 300 }) {
            let searchOK = Self.openViaSearchButton(in: firstWindow, query: title, trace: &trace)
            trace.append("searchFallback=\(searchOK)")
            return searchOK
        }

        return false
    }

    /// Searches the main/right canvas for a side-chat tab or pill matching `sideTitle` and activates it.
    @discardableResult
    public func selectSideChatInWindow(pid: pid_t, sideTitle: String) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let normalizedTarget = Self.normalize(sideTitle)
        guard !normalizedTarget.isEmpty else { return false }

        let appElement = AXUIElementCreateApplication(pid)
        _ = AXElementHelpers.enableElectronAccessibility(for: appElement)

        let windows = AXElementHelpers.orderedWindows(for: appElement)
        guard let window = windows.first(where: { (AXElementHelpers.frame(of: $0)?.width ?? 0) > 300 }),
              let winFrame = AXElementHelpers.frame(of: window) else {
            return false
        }

        let mainMinX = winFrame.minX + 240
        var queue: [AXUIElement] = [window]
        var index = 0
        let deadline = Date().addingTimeInterval(0.30)
        var bestMatch: AXUIElement?

        while index < queue.count && index < 5000 && Date() < deadline {
            let el = queue[index]
            index += 1

            for txt in AXElementHelpers.candidateStrings(of: el) {
                if Self.matchesTitle(candidate: txt, target: normalizedTarget),
                   let rect = AXElementHelpers.frame(of: el),
                   rect.width > 0, rect.height > 0, rect.height <= 80, rect.midX >= mainMinX {
                    if Self.normalize(txt) == normalizedTarget {
                        return AXElementHelpers.activateElement(el)
                    }
                    if bestMatch == nil { bestMatch = el }
                }
            }

            if let kids = AXElementHelpers.children(of: el) {
                queue.append(contentsOf: kids)
            }
        }

        return bestMatch.map { AXElementHelpers.activateElement($0) } ?? false
    }

    // MARK: - Title Matching

    public static func matchesTitle(candidate: String, target: String) -> Bool {
        let c = normalize(candidate)
        let t = normalize(target)
        guard !c.isEmpty, !t.isEmpty else { return false }
        if c == t { return true }

        // Handle UI truncation with ellipsis ("API Gateway Refac...")
        let strippedC = c.trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
        let strippedT = t.trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
        guard strippedC.count >= 6, strippedT.count >= 6 else { return false }
        return strippedT.hasPrefix(strippedC) || strippedC.hasPrefix(strippedT)
    }

    public static func normalize(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    // MARK: - Private Search & Match Helpers

    private static func findSidebarMatch(
        in root: AXUIElement,
        normalizedTarget: String,
        sidebarRightEdge: CGFloat
    ) -> (AXUIElement?, Int) {
        var queue: [AXUIElement] = [root]
        var index = 0
        let maxNodes = 6000
        let deadline = Date().addingTimeInterval(0.35)
        var fallbackMatch: AXUIElement?

        while index < queue.count && index < maxNodes && Date() < deadline {
            let el = queue[index]
            index += 1

            if let rect = AXElementHelpers.frame(of: el), rect.width > 0, rect.minX > sidebarRightEdge {
                continue
            }

            for txt in AXElementHelpers.candidateStrings(of: el) {
                if matchesTitle(candidate: txt, target: normalizedTarget),
                   let rect = AXElementHelpers.frame(of: el),
                   rect.width > 0, rect.height >= 18, rect.midX <= sidebarRightEdge {
                    let role = AXElementHelpers.role(of: el) ?? ""
                    if role == "AXHeading" { continue }
                    if normalize(txt) == normalizedTarget && (role == "AXLink" || role == (kAXButtonRole as String)) {
                        return (el, index)
                    }
                    if fallbackMatch == nil { fallbackMatch = el }
                }
            }

            if let kids = AXElementHelpers.children(of: el) {
                queue.append(contentsOf: kids)
            }
        }
        return (fallbackMatch, index)
    }

    private static func openViaSearchButton(in window: AXUIElement, query: String, trace: inout [String]) -> Bool {
        guard let winFrame = AXElementHelpers.frame(of: window) else { return false }
        let topLimitY = winFrame.minY + 120
        let leftLimitX = winFrame.minX + 420

        var queue: [AXUIElement] = [window]
        var index = 0
        var searchButton: AXUIElement?
        let deadline = Date().addingTimeInterval(0.25)

        while index < queue.count && index < 1500 && Date() < deadline {
            let el = queue[index]
            index += 1
            let texts = AXElementHelpers.candidateStrings(of: el)
            if texts.contains(where: {
                let lower = $0.lowercased()
                return lower.contains("search conversations") || lower.contains("搜索对话")
            }), let rect = AXElementHelpers.frame(of: el), rect.minY <= topLimitY, rect.minX <= leftLimitX {
                searchButton = el
                break
            }
            if let kids = AXElementHelpers.children(of: el) {
                queue.append(contentsOf: kids)
            }
        }

        guard let searchButton else {
            trace.append("searchBtn=not_found")
            return false
        }
        guard AXElementHelpers.activateElement(searchButton) else {
            trace.append("searchBtn=press_failed")
            return false
        }

        let inputDeadline = Date().addingTimeInterval(0.50)
        while Date() < inputDeadline {
            if findSearchTextField(in: window) != nil { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        Thread.sleep(forTimeInterval: 0.06)

        let pasteboard = NSPasteboard.general
        let savedString = pasteboard.string(forType: .string)
        DispatchQueue.main.sync {
            pasteboard.clearContents()
            pasteboard.setString(query, forType: .string)
        }

        AXElementHelpers.sendKeyCombo(keyCode: 9, flags: .maskCommand) // Cmd+V

        let normalizedQuery = normalize(query)
        let resultsDeadline = Date().addingTimeInterval(1.10)
        var clickedResult = false
        while Date() < resultsDeadline {
            Thread.sleep(forTimeInterval: 0.07)
            if let resultEl = findSearchResultMatch(in: window, normalizedTarget: normalizedQuery),
               AXElementHelpers.activateElement(resultEl) {
                clickedResult = true
                trace.append("searchResult=clicked_ax")
                break
            }
        }

        if !clickedResult {
            trace.append("searchResult=return_fallback")
            AXElementHelpers.sendKeyCombo(keyCode: 36, flags: []) // Return
        }

        if let savedString {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                pasteboard.clearContents()
                pasteboard.setString(savedString, forType: .string)
            }
        }
        return true
    }

    private static func findSearchTextField(in window: AXUIElement) -> AXUIElement? {
        var queue: [AXUIElement] = [window]
        var index = 0
        let deadline = Date().addingTimeInterval(0.10)
        while index < queue.count && index < 1500 && Date() < deadline {
            let el = queue[index]
            index += 1
            let role = AXElementHelpers.role(of: el) ?? ""
            if role == (kAXTextFieldRole as String) || role == "AXSearchField" || role == (kAXComboBoxRole as String) {
                var focusedRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXFocusedAttribute as CFString, &focusedRef) == .success,
                   let focused = focusedRef as? Bool, focused {
                    return el
                }
            }
            if let kids = AXElementHelpers.children(of: el) {
                queue.append(contentsOf: kids)
            }
        }
        return nil
    }

    private static func findSearchResultMatch(in window: AXUIElement, normalizedTarget: String) -> AXUIElement? {
        guard let winFrame = AXElementHelpers.frame(of: window) else { return nil }
        var queue: [AXUIElement] = [window]
        var index = 0
        let deadline = Date().addingTimeInterval(0.15)
        var fallback: AXUIElement?

        while index < queue.count && index < 3500 && Date() < deadline {
            let el = queue[index]
            index += 1

            let role = AXElementHelpers.role(of: el) ?? ""
            if role == (kAXTextFieldRole as String) || role == "AXSearchField" || role == (kAXTextAreaRole as String) {
                continue
            }

            for txt in AXElementHelpers.candidateStrings(of: el) {
                if matchesTitle(candidate: txt, target: normalizedTarget),
                   let rect = AXElementHelpers.frame(of: el),
                   rect.width > 40, rect.height >= 16, rect.height <= 90,
                   rect.minY > winFrame.minY + 60 {
                    if normalize(txt) == normalizedTarget { return el }
                    if fallback == nil { fallback = el }
                }
            }

            if let kids = AXElementHelpers.children(of: el) {
                queue.append(contentsOf: kids)
            }
        }
        return fallback
    }
}
