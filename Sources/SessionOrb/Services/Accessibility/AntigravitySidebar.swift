import AppKit

/// The only background UI reader. File-based sessions are published independently.
struct AntigravitySidebar {
    enum Scan {
        case unavailable
        case rows([SidebarConversationItem])
    }

    static let interval: TimeInterval = 10
    static let gracePeriod: TimeInterval = 90
    private var observedAt = Date.distantPast
    private(set) var sessions: [AgentSession] = []

    static func scan() -> Scan {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity").first,
              AXSidebarNavigator.hasAccessibilityPermission() else { return .unavailable }
        let items = AXSidebarNavigator.shared.readSidebarConversations(pid: app.processIdentifier, limit: 24)
        return .rows(items)
    }

    mutating func update(_ scan: Scan, excluding local: [AgentSession], now: Date = Date()) {
        guard case .rows(let rows) = scan else {
            sessions.removeAll()
            observedAt = .distantPast
            return
        }
        // Across Spaces the entire window can temporarily disappear from the AX tree.
        guard !rows.isEmpty else {
            if now.timeIntervalSince(observedAt) >= Self.gracePeriod { sessions.removeAll() }
            return
        }

        observedAt = now
        var result: [AgentSession] = []
        var seen = Set<String>()
        for row in rows where row.isVerifiedConversationRow {
            // Missing from a limited SQLite query is not evidence of a remote session.
            guard row.isRemoteHint || row.remoteHostLabel != nil else { continue }
            guard !local.contains(where: {
                $0.source == .antigravity && AXSidebarNavigator.matchesTitle(candidate: row.title, target: $0.title)
            }) else { continue }
            let titleKey = AXSidebarNavigator.normalize(row.title)
            let host = row.remoteHostLabel.map(AXSidebarNavigator.normalize) ?? ""
            let rawID = "remote:" + (host.isEmpty ? "" : "\(host):") + titleKey
            guard !titleKey.isEmpty, seen.insert(rawID).inserted else { continue }
            let status = row.statusHint ?? .idle
            let age = row.relativeTimeText.flatMap(AXSidebarNavigator.parseRelativeAge)
            let previous = sessions.first { $0.rawId == rawID }
            let timestamp: Date
            if status.isActive {
                timestamp = previous?.status == status ? previous?.updatedAt ?? now : now
            } else if let age {
                let estimated = now.addingTimeInterval(-age)
                // Relative timestamps have coarse precision. Don't move rows at each poll.
                if let previous, previous.status == status, abs(estimated.timeIntervalSince(previous.updatedAt)) < 60 {
                    timestamp = previous.updatedAt
                } else {
                    timestamp = estimated
                }
            } else {
                // A pinned row without a time must not look freshly completed.
                timestamp = previous?.updatedAt ?? .distantPast
            }
            var session = AgentSession(
                id: SessionSource.antigravity.sessionID(rawID), rawId: rawID, source: .antigravity,
                title: row.title, status: status, isRemote: true, remoteHostLabel: row.remoteHostLabel,
                updatedAt: timestamp,
                jumpTarget: .antigravityConversation(id: rawID, title: row.title, workspacePath: nil)
            )
            var recent = previous?.recentActivity ?? []
            if status.isActive && previous?.status.isActive == false { recent = [] }
            if status != previous?.status, status != .idle {
                recent.append(.status(status, at: now))
            }
            session.recentActivity = Array(recent.suffix(SessionActivity.limit))
            result.append(session)
            if result.count == 8 { break }
        }
        sessions = result
    }
}
