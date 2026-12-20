import AppKit
import ApplicationServices
import Foundation

public struct SidebarConversationItem: Equatable {
    public let title: String
    public let statusHint: SessionStatus?
    public let isRemoteHint: Bool
    public let remoteHostLabel: String?
    public let remoteID: String?
    public let relativeTimeText: String?
    public let isVerifiedConversationRow: Bool
    public let yPosition: CGFloat
    var visibleSide: AntigravityWindow.Side?
    var isActive: Bool { statusHint?.isActive == true || visibleSide?.status.isActive == true }

    // One connection can have both pinned and project rows. Only pinned
    // labels normally include the host name.
    var connection: String? {
        guard let id = remoteID, let end = id.lastIndex(of: "~") else { return nil }
        return String(id[..<end])
    }

    public init(
        title: String,
        statusHint: SessionStatus?,
        isRemoteHint: Bool,
        remoteHostLabel: String? = nil,
        remoteID: String? = nil,
        relativeTimeText: String? = nil,
        isVerifiedConversationRow: Bool = false,
        yPosition: CGFloat
    ) {
        self.title = title
        self.statusHint = statusHint
        self.isRemoteHint = isRemoteHint
        self.remoteHostLabel = remoteHostLabel
        self.remoteID = remoteID
        self.relativeTimeText = relativeTimeText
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
        "outside of project", "no project", "default", "other",
        "新对话", "新建对话", "搜索对话", "项目", "对话", "最近", "置顶", "更多", "设置", "已归档",
        "running", "thinking", "waiting", "waiting for approval", "in progress",
        "运行中", "等待确认", "等待允许", "待确认", "思考中", "已完成", "远程"
    ]

    /// Project rows put the host in their section heading, not beside the
    /// title. A conversation link still carries the remote connection and ID.
    /// This is a local AX attribute. Never follow it or retain its query.
    static func remoteConversationID(_ value: Any) -> String? {
        let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
        guard let url, let location = AntigravitySidePanel.Location(url), location.isRemote else { return nil }
        return location.parent
    }

    static func validatedRemoteID(_ id: String) -> String? {
        let fields = id.split(separator: "~", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "rc",
              UUID(uuidString: String(fields[2])) != nil else { return nil }
        let server = fields[1].components(separatedBy: "-v")
        guard UUID(uuidString: server[0]) != nil else { return nil }
        if server.count > 1 {
            guard server.count == 2, server[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let version = UInt(server[1]), version > 0 else { return nil }
        }
        return id
    }

    static func readSidebarConversations(
        pid: pid_t,
        excludedLabels: Set<String> = [],
        sidebarMaxWidth: CGFloat = 380,
        limit: Int = 20
    ) -> [SidebarConversationItem] {
        guard limit > 0, AXIsProcessTrusted() else { return [] }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.12)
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
        var remotePage: AXUIElement?
        while index < queue.count && index < maxNodes && Date() < deadline {
            let el = queue[index]
            index += 1

            let rect = AXElementHelpers.frame(of: el)
            if let rect, rect.width > 0, rect.minX > sidebarRightEdge {
                continue
            }

            if remotePage == nil, index <= 80, AXElementHelpers.role(of: el) == "AXWebArea",
               AntigravityWindow.location(of: el) != nil {
                remotePage = el
            }

            if let rect,
               rect.width >= 95, rect.width <= sidebarMaxWidth,
               rect.height >= 20, rect.height <= 68,
               rect.midX <= sidebarRightEdge,
               rect.midY >= minY, rect.midY <= maxY,
               let role = AXElementHelpers.role(of: el), isLikelyRowRole(role, element: el) {
                // The AXLink and its row actions are siblings in project groups.
                let inspectParent = role == "AXLink"
                    || (AXElementHelpers.children(of: el)?.isEmpty ?? true)
                let container = inspectParent ? AXElementHelpers.parent(of: el) ?? el : el
                let attributes = AXElementHelpers.rowAttributes(container, deadline: deadline)
                if let item = verifiedRow(attributes, yPosition: rect.minY, excluded: excludedNormalized) {
                    discovered.append(item)
                    continue
                }
            }
            if let kids = AXElementHelpers.children(of: el) { queue.append(contentsOf: kids) }
        }
        // Only inspect the composer when the current row is absent or
        // a Side Question needs to be distinguished from its parent.
        if let page = remotePage, Date() < deadline, let location = AntigravityWindow.location(of: page) {
            let match = discovered.firstIndex { $0.remoteID == location.parent }
            if match == nil || location.side != nil,
               let row = AntigravityWindow.read(page, location: location, matching: match.map { discovered[$0] },
                                                deadline: deadline) {
                if let match { discovered[match] = row } else { discovered.append(row) }
            }
        }
        return selectedRows(discovered, limit: limit)
    }

    /// A project's live row can follow many pinned rows. Give active tasks
    /// first pick of the scan budget, then restore visual order.
    static func selectedRows(_ rows: [SidebarConversationItem], limit: Int) -> [SidebarConversationItem] {
        guard limit > 0 else { return [] }
        let ranked = rows.sorted { lhs, rhs in
            let left = lhs.isActive, right = rhs.isActive
            if left != right { return left }
            return lhs.yPosition < rhs.yPosition
        }
        var seen = Set<String>()
        var result = [SidebarConversationItem]()
        for row in ranked {
            guard result.count < limit || row.isActive else { break }
            let key = row.remoteID ?? (AXSidebarNavigator.normalize(row.title) + "|" + (row.remoteHostLabel ?? ""))
            if seen.insert(key).inserted { result.append(row) }
        }
        return result.sorted { $0.yPosition < $1.yPosition }
    }

    static func verifiedRow(
        _ attributes: AXElementHelpers.RowAttributes, yPosition: CGFloat, excluded: Set<String>
    ) -> SidebarConversationItem? {
        guard attributes.complete, attributes.linkCount <= 1, attributes.hasRowActions,
              !attributes.labels.contains(where: {
                  $0.localizedCaseInsensitiveContains("project options")
                      || $0.localizedCaseInsensitiveContains("new conversation in project")
              }) else { return nil }
        // Short project titles (e.g. two Chinese characters) are valid when
        // the row has a verified conversation address and a named link.
        let linkedTitle = attributes.linkTitle.flatMap { title in
            attributes.remoteID != nil && attributes.staticText.contains(title) ? title : nil
        }
        guard let base = extractConversationItem(
            from: attributes.staticText + attributes.labels, yPosition: yPosition, excludedNormalized: excluded,
            linkedTitle: linkedTitle
        ) else { return nil }
        let metadata = attributes.staticText.filter { $0 != linkedTitle }
        let time = metadata.first { parseRelativeAge($0) != nil }
        let host = metadata.first { text in
            let key = AXSidebarNavigator.normalize(text)
            return !AXSidebarNavigator.matchesTitle(candidate: text, target: base.title)
                && parseRelativeAge(text) == nil && !ignoredChromeLabels.contains(key)
                && !excluded.contains(key) && !isTimestampOrCounter(key)
        }
        // Only use the icon-without-time heuristic if the client gives no explicit status.
        let status = base.statusHint ?? time.flatMap(parseRelativeAge).map { $0 < 7200 ? .done : .idle } ?? .running
        return SidebarConversationItem(
            title: base.title, statusHint: status,
            isRemoteHint: attributes.remoteID != nil || host != nil || base.isRemoteHint,
            remoteHostLabel: host, remoteID: attributes.remoteID, relativeTimeText: time,
            isVerifiedConversationRow: true, yPosition: yPosition
        )
    }

    static func extractConversationItem(
        from rawStrings: [String],
        yPosition: CGFloat,
        excludedNormalized: Set<String>,
        linkedTitle: String? = nil
    ) -> SidebarConversationItem? {
        guard !rawStrings.isEmpty else { return nil }

        let candidates = linkedTitle.map { [$0] } ?? rawStrings
        for raw in candidates {
            let trimmed = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let verifiedTitle = linkedTitle != nil && !trimmed.isEmpty
                && !excludedNormalized.contains(AXSidebarNavigator.normalize(trimmed))
            if verifiedTitle || isLikelyConversationTitle(trimmed, excludedNormalized: excludedNormalized) {
                // Status words inside a conversation title are not status indicators.
                let hints = rawStrings.filter { $0 != raw }.map(AXSidebarNavigator.normalize)
                var statusHint: SessionStatus?
                if hints.contains(where: { hint in
                    ["waiting", "approval", "permission", "needs your", "等待允许", "等待确认", "需要确认", "待确认"]
                        .contains { hint.contains($0) }
                }) {
                    statusHint = .waitingApproval
                } else if hints.contains(where: { hint in
                    ["running", "thinking", "generating", "in progress", "运行中", "思考中"].contains { hint.contains($0) }
                }) {
                    statusHint = .running
                }
                let isRemoteHint = hints.contains { $0.contains("remote") || $0.contains("ssh") || $0.contains("远程") }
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
        if isTimestampOrCounter(norm) || parseRelativeAge(norm) != nil {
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
        let digits = norm.prefix { $0.isNumber }
        guard let count = Double(digits), count.isFinite, count >= 0, count <= 1_000_000 else { return nil }
        let unit = norm.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
        switch unit {
        case "s", "秒", "秒前": return count
        case "m", "分钟", "分钟前": return count * 60
        case "h", "小时", "小时前": return count * 3600
        case "d", "天", "天前": return count * 86400
        case "w", "周", "周前": return count * 7 * 86400
        case "mo", "个月", "个月前": return count * 30 * 86400
        case "y", "年", "年前": return count * 365 * 86400
        default: return nil
        }
    }

    private static func isTimestampOrCounter(_ norm: String) -> Bool {
        let pattern = #"^(\d+[smhdwy]?|\d{1,2}:\d{2}|\d{1,2}/\d{1,2}|just now|now|today|yesterday|刚刚|\d+\s*(秒|分钟|小时|天)前)$"#
        return norm.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isLikelyRowRole(_ role: String, element el: AXUIElement) -> Bool {
        if role == (kAXButtonRole as String) || role == "AXLink" || role == (kAXRowRole as String) || role == (kAXCellRole as String) {
            return true
        }
        return role == (kAXGroupRole as String) && AXElementHelpers.supportsAction(el, action: kAXPressAction as String)
    }
}
