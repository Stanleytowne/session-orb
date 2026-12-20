import AppKit
import ApplicationServices
import Foundation

/// High-level facade for navigating Electron/macOS AI desktop apps via Accessibility (`AXUIElement`).
public final class AXSidebarNavigator {
    public static let shared = AXSidebarNavigator()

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
        allowSearchFallback: Bool = true,
        remoteID: String? = nil,
        within window: AXUIElement? = nil,
        stillCurrent: () -> Bool = { true }
    ) -> Bool {
        var trace: [String] = ["pid=\(pid)", "trusted=\(AXIsProcessTrusted())"]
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

        let windows = window.map { [$0] } ?? AXElementHelpers.orderedWindows(for: appElement)
        trace.append("windows=\(windows.count)")

        let scoped = window != nil
        for (wIdx, window) in windows.enumerated() {
            guard let winFrame = AXElementHelpers.frame(of: window), winFrame.width > 100 else { continue }
            let sidebarRightEdge = winFrame.minX + min(sidebarMaxWidth, winFrame.width * 0.45)
            trace.append("win[\(wIdx)]=\(Int(winFrame.origin.x)),\(Int(winFrame.origin.y)) \(Int(winFrame.width))x\(Int(winFrame.height))")

            let (matched, visited) = Self.findSidebarMatch(
                in: window,
                normalizedTarget: normalizedTarget,
                sidebarRightEdge: sidebarRightEdge,
                requireLink: scoped, remoteID: remoteID, checkCurrentPage: wIdx == 0
            )
            trace.append("win[\(wIdx)] visited=\(visited) matched=\(matched != nil)")
            if let matched {
                guard stillCurrent() else { return false }
                if let remoteID, AXElementHelpers.role(of: matched) == "AXWebArea" {
                    return AntigravityWindow.location(of: matched)?.parent == remoteID
                }
                let ok = AXElementHelpers.activateElement(matched)
                trace.append("activate=\(ok)")
                if ok { return true }
            }
        }

        // A title-only search could open a local namesake or another host.
        if allowSearchFallback, remoteID == nil,
           let firstWindow = windows.first(where: { (AXElementHelpers.frame(of: $0)?.width ?? 0) > 300 }) {
            let searchOK = Self.openViaSearchButton(in: firstWindow, query: title, trace: &trace, stillCurrent: stillCurrent)
            trace.append("searchFallback=\(searchOK)")
            return searchOK
        }

        return false
    }

    /// The parent may already be active with its sidebar collapsed. Confirm
    /// its breadcrumb before touching any side tabs, even after a sidebar press.
    func selectSideChat(pid: pid_t, target: AntigravitySideQuestion, current: () -> Bool) -> Bool {
        guard current(), AXIsProcessTrusted(), !Self.normalize(target.parentTitle).isEmpty,
              !target.id.isEmpty, let reader = AXSideChatReader(pid: pid) else { return false }
        var trace = ["sideChat"]
        defer { recordTrace(trace) }

        var sample = reader.read(target)
        if !sample.panel.parentMatches {
            guard current(), reader.isCurrent else { return false }
            let selected = selectConversation(pid: pid, title: target.parentTitle,
                                              remoteID: AXSidebarScanner.validatedRemoteID(target.parentId), within: reader.window,
                                              stillCurrent: { current() && reader.isCurrent })
            trace.append("selectParent=\(selected)")
            guard current(), reader.isCurrent else { return false }
            if selected { Thread.sleep(forTimeInterval: 0.18) }
            sample = reader.read(target)
            if !selected && !sample.panel.parentMatches { return false }
        }
        var navigation = SideChatNavigation()
        let start = ProcessInfo.processInfo.systemUptime
        while current(), reader.isCurrent {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            if elapsed >= 3.2 { break }
            let panel = sample.panel
            switch navigation.next(panel, elapsed: elapsed) {
            case .opened:
                trace.append("header=verified")
                return true
            case .press(let control, let index):
                guard current(), reader.isCurrent else { return false }
                if sample.press(index) {
                    trace.append("press=\(control.rawValue)")
                } else {
                    trace.append("pressFailed=\(control.rawValue)")
                    // Stale tabs can disappear between the read and AXPress.
                    // The saved row is still available through New Tab.
                    if control != .tab { return false }
                }
            case .stop:
                trace.append("ambiguousOrChanged")
                return false
            case .wait:
                break
            }
            Thread.sleep(forTimeInterval: 0.09)
            guard current(), reader.isCurrent else { return false }
            sample = reader.read(target)
        }
        trace.append("parent=\(sample.panel.parentMatches) picker=\(sample.panel.pickerOpen)")
        return false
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
        let candidateClipped = c.hasSuffix("…") || c.hasSuffix("...")
        let targetClipped = t.hasSuffix("…") || t.hasSuffix("...")
        return (candidateClipped && strippedT.hasPrefix(strippedC))
            || (targetClipped && strippedC.hasPrefix(strippedT))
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
        sidebarRightEdge: CGFloat,
        requireLink: Bool,
        remoteID: String?,
        checkCurrentPage: Bool = false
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

            if let remoteID {
                let role = AXElementHelpers.role(of: el)
                if checkCurrentPage, role == "AXWebArea", AntigravityWindow.location(of: el)?.parent == remoteID {
                    return (el, index)
                }
                if role == "AXLink",
                   let rect = AXElementHelpers.frame(of: el),
                   rect.width > 0, rect.height >= 18, rect.midX <= sidebarRightEdge,
                   AXElementHelpers.remoteID(of: el) == remoteID {
                    return (el, index)
                }
                if let kids = AXElementHelpers.children(of: el) { queue.append(contentsOf: kids) }
                continue
            }

            for txt in AXElementHelpers.candidateStrings(of: el) {
                if matchesTitle(candidate: txt, target: normalizedTarget),
                   let rect = AXElementHelpers.frame(of: el),
                   rect.width > 0, rect.height >= 18, rect.midX <= sidebarRightEdge {
                    let role = AXElementHelpers.role(of: el) ?? ""
                    if role == "AXHeading" { continue }
                    if requireLink {
                        // Antigravity exposes each parent as a link with one
                        // text label and a separate group of row actions.
                        guard normalize(txt) == normalizedTarget else { continue }
                        if role == "AXLink" { return (el, index) }
                        if role == "AXStaticText", let link = AXElementHelpers.parent(of: el),
                           AXElementHelpers.role(of: link) == "AXLink" { return (link, index) }
                        continue
                    }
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

    private static func openViaSearchButton(
        in window: AXUIElement, query: String, trace: inout [String], stillCurrent: () -> Bool
    ) -> Bool {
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
            if AXElementHelpers.role(of: el) == "AXButton",
               AXElementHelpers.candidateStrings(of: el).contains(where: {
                   ["search conversations", "搜索对话", "搜索会话"].contains(normalize($0))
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
        guard stillCurrent(), AXElementHelpers.activateElement(searchButton) else {
            trace.append("searchBtn=press_failed")
            return false
        }

        let inputDeadline = Date().addingTimeInterval(0.5)
        var field: SearchField?
        while field == nil && Date() < inputDeadline {
            field = findSearchTextField(in: window)
            if field == nil { Thread.sleep(forTimeInterval: 0.05) }
        }
        // Recheck emptiness just before writing. No global keys or pasteboard.
        guard let field, stillCurrent(), AXElementHelpers.belongsToActiveApp(field.input),
              AXElementHelpers.string(kAXValueAttribute, of: field.input) == "",
              AXUIElementSetAttributeValue(field.input, kAXValueAttribute as CFString, query as CFString) == .success else {
            trace.append("searchField=unavailable")
            return false
        }
        let normalizedQuery = normalize(query)
        let deadlineForResults = Date().addingTimeInterval(1.1)
        while Date() < deadlineForResults && stillCurrent() && AXElementHelpers.belongsToActiveApp(window) {
            Thread.sleep(forTimeInterval: 0.07)
            guard AXElementHelpers.string(kAXValueAttribute, of: field.input) == query else { break }
            if let result = findSearchResultMatch(in: window, list: field.list, normalizedTarget: normalizedQuery),
               stillCurrent(), AXElementHelpers.activateElement(result) {
                trace.append("searchResult=matched")
                return true
            }
        }
        trace.append("searchResult=not_found")
        return false
    }

    private struct SearchField {
        let input: AXUIElement
        let list: AXUIElement?
    }

    /// Antigravity 2.42 puts AX focus on the selected result. The text input
    /// is a combo box beside a dedicated conversation filter and result list.
    private static func conversationResults(near field: AXUIElement) -> AXUIElement? {
        var parent = AXElementHelpers.parent(of: field)
        for _ in 0..<3 {
            guard let group = parent, let items = AXElementHelpers.children(of: group), items.count <= 12 else { break }
            if items.contains(where: {
                AXElementHelpers.role(of: $0) == "AXPopUpButton" &&
                AXElementHelpers.candidateStrings(of: $0).map(normalize).contains(where: {
                    ["sort and filter conversations", "对话排序和筛选", "排序和筛选对话"].contains($0)
                })
            }) {
                return items.first { ["AXList", "AXListBox"].contains(AXElementHelpers.role(of: $0) ?? "") }
            }
            parent = AXElementHelpers.parent(of: group)
        }
        return nil
    }

    private static func findSearchTextField(in window: AXUIElement) -> SearchField? {
        var queue: [AXUIElement] = [window]
        var index = 0
        let deadline = Date().addingTimeInterval(0.10)
        while index < queue.count && index < 1500 && Date() < deadline {
            let el = queue[index]
            index += 1
            let role = AXElementHelpers.role(of: el) ?? ""
            if role == (kAXTextFieldRole as String) || role == "AXSearchField" || role == (kAXComboBoxRole as String) {
                func text(_ key: String) -> String? { AXElementHelpers.string(key, of: el) }
                let labels = [kAXDescriptionAttribute, kAXTitleAttribute, kAXPlaceholderValueAttribute].compactMap(text)
                var focusedRef: CFTypeRef?
                AXUIElementCopyAttributeValue(el, kAXFocusedAttribute as CFString, &focusedRef)
                let list = role == "AXComboBox" ? conversationResults(near: el) : nil
                if canFillSearchField(role: role, subrole: text(kAXSubroleAttribute), labels: labels,
                                      value: text(kAXValueAttribute), focused: focusedRef as? Bool == true,
                                      conversationList: list != nil) {
                    return SearchField(input: el, list: list)
                }
            }
            if let kids = AXElementHelpers.children(of: el) {
                queue.append(contentsOf: kids)
            }
        }
        return nil
    }

    /// Activation of the search button may be delayed. A focused text field alone could
    /// still be the prompt composer, or a search the user was already editing.
    static func canFillSearchField(
        role: String, subrole: String?, labels: [String], value: String?,
        focused: Bool = true, conversationList: Bool = false
    ) -> Bool {
        guard value?.isEmpty == true else { return false }
        let names = labels.map(normalize)
        guard AntigravitySidePanel.pickerLabels.isDisjoint(with: names) else { return false }
        if !focused {
            return role == "AXComboBox" && conversationList && names.contains { name in
                let prompt = name.trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
                return ["search for conversations", "search conversations", "搜索对话", "搜索会话"].contains(prompt)
            }
        }
        if role == "AXSearchField" || subrole == "AXSearchField" { return true }
        return names.contains { $0.hasPrefix("search") || $0.hasPrefix("搜索") || $0.hasPrefix("查找对话") }
    }

    private static func findSearchResultMatch(
        in window: AXUIElement, list: AXUIElement?, normalizedTarget: String
    ) -> AXUIElement? {
        guard let winFrame = AXElementHelpers.frame(of: window) else { return nil }
        var queue: [AXUIElement] = [list ?? window]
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
                   rect.width > (list == nil ? 40 : 0), rect.height >= 12, rect.height <= 90,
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
