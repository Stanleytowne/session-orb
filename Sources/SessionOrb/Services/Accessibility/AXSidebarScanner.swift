import AppKit
import ApplicationServices
import Foundation

public struct SidebarConversationItem: Equatable {
    public let title: String
    public let statusHint: SessionStatus?
    public let isRemoteHint: Bool
    public let remoteHostLabel: String?
    public let relativeTimeText: String?
    public let isPinned: Bool
    public let isVerifiedConversationRow: Bool
    public let yPosition: CGFloat

    public init(
        title: String,
        statusHint: SessionStatus?,
        isRemoteHint: Bool,
        remoteHostLabel: String? = nil,
        relativeTimeText: String? = nil,
        isPinned: Bool = false,
        isVerifiedConversationRow: Bool = false,
        yPosition: CGFloat
    ) {
        self.title = title
        self.statusHint = statusHint
        self.isRemoteHint = isRemoteHint
        self.remoteHostLabel = remoteHostLabel
        self.relativeTimeText = relativeTimeText
        self.isPinned = isPinned
        self.isVerifiedConversationRow = isVerifiedConversationRow
        self.yPosition = yPosition
    }
}

/// Scans Electron/Chromium AI desktop sidebars via Accessibility to discover live remote conversations,
/// their relative timestamps, host labels, and active running state.
enum AXSidebarScanner {
    static let ignoredChromeLabels: Set<String> = [
        "new", "new chat", "new conversation", "inbox", "settings", "search",
        "pinned", "recents", "recent", "projects", "skills", "plugins",
        "automations", "conversations", "workspaces", "workspace", "remote",
        "local", "show more", "show less", "see all", "archived", "all",
        "home", "playground", "browser", "swarm", "agents", "agent",
        "history", "library", "extensions", "marketplace", "mcp", "help",
        "feedback", "upgrade", "account", "profile", "sign out", "close",
        "collapse", "expand", "filter", "sort", "menu", "more", "edit",
        "delete", "rename", "pin", "unpin", "archive", "star", "threads",
        "outside of project", "no project", "default", "other"
    ]

    static func readSidebarConversations(
        pid: pid_t,
        excludedLabels: Set<String> = [],
        sidebarMaxWidth: CGFloat = 380,
        limit: Int = 20
    ) -> [SidebarConversationItem] {
        guard AXIsProcessTrusted() else { return [] }

        let appElement = AXUIElementCreateApplication(pid)
        _ = AXElementHelpers.enableElectronAccessibility(for: appElement)

        let excludedNormalized = Set(excludedLabels.map { AXSidebarNavigator.normalize($0) })
        let windows = AXElementHelpers.orderedWindows(for: appElement).filter {
            guard let f = AXElementHelpers.frame(of: $0) else { return false }
            return f.width > 400 && f.height > 300
        }
        guard let window = windows.first,
              let winFrame = AXElementHelpers.frame(of: window) else {
            return []
        }

        let sidebarRightEdge = winFrame.minX + min(sidebarMaxWidth, winFrame.width * 0.42)
        let minY = winFrame.minY + 72
        let maxY = winFrame.maxY - 56

        var queue: [AXUIElement] = [window]
        var index = 0
        let maxNodes = 6000
        let deadline = Date().addingTimeInterval(0.30)

        var discovered: [SidebarConversationItem] = []
        var seenNormalizedTitles: Set<String> = []
        var pinnedSectionEndY: CGFloat?

        while index < queue.count && index < maxNodes && Date() < deadline && discovered.count < limit {
            let el = queue[index]
            index += 1

            let rect = AXElementHelpers.frame(of: el)
            if let rect, rect.width > 0, rect.minX > sidebarRightEdge {
                continue
            }

            // Dynamically locate where the Pinned section ends before Projects / Conversations
            if let rect, rect.midX <= sidebarRightEdge {
                let rawHeading = AXElementHelpers.candidateStrings(of: el).first.map { AXSidebarNavigator.normalize($0) } ?? ""
                if rawHeading == "projects" || rawHeading == "conversations" || rawHeading == "项目" || rawHeading == "对话" {
                    if pinnedSectionEndY == nil || rect.minY < pinnedSectionEndY! {
                        pinnedSectionEndY = rect.minY
                    }
                }
            }

            if let rect,
               rect.width >= 95, rect.width <= sidebarMaxWidth,
               rect.height >= 20, rect.height <= 68,
               rect.midX <= sidebarRightEdge,
               rect.midY >= minY, rect.midY <= maxY,
               isLikelyRowRole(el) {
                let texts = AXElementHelpers.collectSubtreeStrings(of: el, maxDepth: 3)
                if var extracted = extractConversationItem(
                    from: texts,
                    yPosition: rect.minY,
                    excludedNormalized: excludedNormalized
                ) {
                    extracted = enrichFromRowContainer(el, base: extracted)
                    if !extracted.isVerifiedConversationRow {
                        continue
                    }
                    let norm = AXSidebarNavigator.normalize(extracted.title)
                    if !seenNormalizedTitles.contains(norm) {
                        seenNormalizedTitles.insert(norm)
                        discovered.append(extracted)
                        continue
                    }
                }
            }

            if let kids = AXElementHelpers.children(of: el) {
                queue.append(contentsOf: kids)
            }
        }

        let sorted = discovered.sorted { $0.yPosition < $1.yPosition }
        guard let cutoffY = pinnedSectionEndY else { return sorted }
        return sorted.map { item in
            SidebarConversationItem(
                title: item.title,
                statusHint: item.statusHint,
                isRemoteHint: item.isRemoteHint,
                remoteHostLabel: item.remoteHostLabel,
                relativeTimeText: item.relativeTimeText,
                isPinned: item.yPosition < cutoffY,
                isVerifiedConversationRow: item.isVerifiedConversationRow,
                yPosition: item.yPosition
            )
        }
    }

    static func enrichFromRowContainer(_ el: AXUIElement, base: SidebarConversationItem) -> SidebarConversationItem {
        let container: AXUIElement
        if let kids = AXElementHelpers.children(of: el), !kids.isEmpty {
            container = el
        } else if let p = AXElementHelpers.parent(of: el) {
            container = p
        } else {
            return base
        }

        let containerStrings = AXElementHelpers.collectSubtreeStrings(of: container, maxDepth: 4).map { $0.lowercased() }
        let isProjectHeader = containerStrings.contains {
            $0.contains("project options") || $0.contains("new conversation in project")
        }
        if isProjectHeader {
            return base
        }

        let allStaticTexts = AXElementHelpers.collectStaticTexts(of: container, maxDepth: 7)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let allClasses = AXElementHelpers.collectDOMClasses(of: container, maxDepth: 7)
        let hasRowActions = allClasses.contains { $0.contains("agy-row-actions") }
        let relativeTime = allStaticTexts.first(where: { parseRelativeAge($0) != nil })

        var remoteHost = base.remoteHostLabel
        var isRemote = base.isRemoteHint
        let normTitle = AXSidebarNavigator.normalize(base.title)
        for txt in allStaticTexts {
            let norm = AXSidebarNavigator.normalize(txt)
            if norm == normTitle || parseRelativeAge(txt) != nil || ignoredChromeLabels.contains(norm) {
                continue
            }
            remoteHost = txt
            isRemote = true
            break
        }

        var statusHint = base.statusHint
        if hasRowActions && relativeTime == nil {
            // Active conversations replace the right-side relative timestamp text with an animated status icon
            statusHint = .running
        } else if let relativeTime, let age = parseRelativeAge(relativeTime) {
            statusHint = age < 7200 ? .done : .idle
        }

        return SidebarConversationItem(
            title: base.title,
            statusHint: statusHint,
            isRemoteHint: isRemote,
            remoteHostLabel: remoteHost,
            relativeTimeText: relativeTime,
            isPinned: base.isPinned,
            isVerifiedConversationRow: hasRowActions,
            yPosition: base.yPosition
        )
    }

    static func extractConversationItem(
        from rawStrings: [String],
        yPosition: CGFloat,
        excludedNormalized: Set<String>
    ) -> SidebarConversationItem? {
        guard !rawStrings.isEmpty else { return nil }

        let combinedLower = rawStrings.joined(separator: " ").lowercased()
        var statusHint: SessionStatus?
        if combinedLower.contains("waiting") || combinedLower.contains("approval")
            || combinedLower.contains("permission") || combinedLower.contains("needs your")
            || combinedLower.contains("等待允许") || combinedLower.contains("需要确认") {
            statusHint = .waitingApproval
        } else if combinedLower.contains("running") || combinedLower.contains("thinking")
            || combinedLower.contains("generating") || combinedLower.contains("in progress")
            || combinedLower.contains("运行中") {
            statusHint = .running
        }

        let isRemoteHint = combinedLower.contains("remote") || combinedLower.contains("ssh")
            || combinedLower.contains("cloud") || combinedLower.contains("远程")

        for raw in rawStrings {
            let trimmed = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if isLikelyConversationTitle(trimmed, excludedNormalized: excludedNormalized) {
                return SidebarConversationItem(
                    title: AgentSession.cleanTitle(trimmed, fallback: trimmed),
                    statusHint: statusHint,
                    isRemoteHint: isRemoteHint,
                    yPosition: yPosition
                )
            }
        }
        return nil
    }

    static func isLikelyConversationTitle(_ text: String, excludedNormalized: Set<String>) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 140 else { return false }

        let norm = AXSidebarNavigator.normalize(trimmed)
        if ignoredChromeLabels.contains(norm) || excludedNormalized.contains(norm) {
            return false
        }
        if isTimestampOrCounter(norm) {
            return false
        }
        if norm.hasPrefix("/") || norm.hasPrefix("http://") || norm.hasPrefix("https://") || norm.hasPrefix("file://") {
            return false
        }
        return true
    }

    static func parseRelativeAge(_ text: String) -> TimeInterval? {
        let norm = AXSidebarNavigator.normalize(text)
        if norm == "now" || norm == "just now" || norm == "刚刚" {
            return 15
        }
        let pattern = #"^(\d+)\s*(s|m|h|d|w|mo|y)$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: norm, range: NSRange(location: 0, length: (norm as NSString).length)),
           match.numberOfRanges >= 3 {
            let ns = norm as NSString
            guard let num = Double(ns.substring(with: match.range(at: 1))) else { return nil }
            switch ns.substring(with: match.range(at: 2)) {
            case "s": return num
            case "m": return num * 60
            case "h": return num * 3600
            case "d": return num * 86400
            case "w": return num * 7 * 86400
            case "mo": return num * 30 * 86400
            case "y": return num * 365 * 86400
            default: return nil
            }
        }
        return nil
    }

    static func debugDumpSidebar(pid: pid_t) -> [String] {
        guard AXIsProcessTrusted() else { return ["not_trusted"] }
        let appElement = AXUIElementCreateApplication(pid)
        _ = AXElementHelpers.enableElectronAccessibility(for: appElement)

        let windows = AXElementHelpers.orderedWindows(for: appElement)
        var out: [String] = ["windows=\(windows.count)"]
        guard let window = windows.first(where: { (AXElementHelpers.frame(of: $0)?.width ?? 0) > 300 }),
              let winFrame = AXElementHelpers.frame(of: window) else {
            return out
        }
        out.append("mainWin=\(Int(winFrame.minX)),\(Int(winFrame.minY)) \(Int(winFrame.width))x\(Int(winFrame.height))")
        let sidebarRightEdge = winFrame.minX + min(420, winFrame.width * 0.45)

        var queue: [AXUIElement] = [window]
        var index = 0
        let deadline = Date().addingTimeInterval(0.35)
        var textSamples: [String] = []

        while index < queue.count && index < 5000 && Date() < deadline && textSamples.count < 40 {
            let el = queue[index]
            index += 1

            let rect = AXElementHelpers.frame(of: el)
            if let rect, rect.width > 0, rect.minX > sidebarRightEdge {
                continue
            }

            let texts = AXElementHelpers.candidateStrings(of: el)
            if !texts.isEmpty, let rect, rect.width > 0, rect.midX <= sidebarRightEdge {
                let role = AXElementHelpers.role(of: el) ?? "?"
                textSamples.append("[\(role) x=\(Int(rect.minX)) y=\(Int(rect.minY)) w=\(Int(rect.width)) h=\(Int(rect.height))] \(texts.joined(separator: " | ").prefix(80))")
            }

            if let kids = AXElementHelpers.children(of: el) {
                queue.append(contentsOf: kids)
            }
        }
        out.append("visited=\(index)")
        out.append(contentsOf: textSamples)
        return out
    }

    private static func isTimestampOrCounter(_ norm: String) -> Bool {
        let pattern = #"^(\d+[smhdwy]?|\d{1,2}:\d{2}|\d{1,2}/\d{1,2}|just now|now|today|yesterday|刚刚|\d+\s*(秒|分钟|小时|天)前)$"#
        return norm.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isLikelyRowRole(_ el: AXUIElement) -> Bool {
        let role = AXElementHelpers.role(of: el) ?? ""
        if role == (kAXButtonRole as String) || role == "AXLink" || role == (kAXRowRole as String) || role == (kAXCellRole as String) {
            return true
        }
        return role == (kAXGroupRole as String) && AXElementHelpers.supportsAction(el, action: kAXPressAction as String)
    }
}
