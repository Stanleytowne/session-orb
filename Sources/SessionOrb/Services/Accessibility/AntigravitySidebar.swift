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

    mutating func update(
        _ scan: Scan, excluding local: [AgentSession], preserving savedIDs: Set<String> = [], now: Date = Date()
    ) {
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
        var hosts = [String: Set<String>]()
        for row in rows where row.isVerifiedConversationRow {
            if let connection = row.connection, let host = row.remoteHostLabel {
                hosts[connection, default: []].insert(host)
            }
        }
        var assignedIDs = Set<String>()
        for row in rows where row.isVerifiedConversationRow {
            // Missing from a limited SQLite query is not evidence of a remote session.
            guard row.remoteID != nil || row.isRemoteHint || row.remoteHostLabel != nil else { continue }
            guard !local.contains(where: {
                guard $0.source == .antigravity else { return false }
                if let id = row.remoteID { return $0.rawId == id }
                return AXSidebarNavigator.matchesTitle(candidate: row.title, target: $0.title)
            }) else { continue }
            let titleKey = AXSidebarNavigator.normalize(row.title)
            let labels = row.connection.flatMap { hosts[$0] }
            let known = row.remoteID.flatMap { id in sessions.first { $0.rawId == id } }
            let hostLabel = row.remoteHostLabel ?? (labels?.count == 1 ? labels?.first : nil)
                ?? (labels == nil ? known?.remoteHostLabel : nil)
            let host = hostLabel.map(AXSidebarNavigator.normalize) ?? ""
            let legacy = "remote:" + (host.isEmpty ? "" : "\(host):") + titleKey
            let rawID = row.remoteID ?? legacy
            guard !titleKey.isEmpty, seen.insert(rawID).inserted else { continue }
            let status = row.statusHint ?? .idle
            let age = row.relativeTimeText.flatMap(AXSidebarNavigator.parseRelativeAge)
            let previous = known ?? sessions.first { $0.rawId == rawID }
            // Old builds keyed hidden rows and read receipts by host/title.
            // Reuse an existing preference key without rewriting the settings.
            let oldID = SessionSource.antigravity.sessionID(legacy)
            let stableID = SessionSource.antigravity.sessionID(rawID)
            let preferredID = previous?.id ?? (savedIDs.contains(oldID) ? oldID : stableID)
            let id = assignedIDs.contains(preferredID) ? stableID : preferredID
            guard assignedIDs.insert(id).inserted else { continue }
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
                id: id, rawId: rawID, source: .antigravity,
                title: row.title, status: status, isRemote: true, remoteHostLabel: hostLabel,
                updatedAt: timestamp,
                jumpTarget: .antigravityConversation(id: rawID, title: row.title, workspacePath: nil)
            )
            var recent = previous?.recentActivity ?? []
            if status.isActive && previous?.status.isActive == false { recent = [] }
            if status != previous?.status, status != .idle {
                recent.append(.status(status, at: now))
            }
            session.recentActivity = Array(recent.suffix(SessionActivity.limit))
            if let side = row.visibleSide {
                let prior = previous?.sideChats.first { $0.rawId == side.id }
                // A previously idle open tab is not proof of a new completion.
                if side.status.isActive || prior != nil {
                    let sideStatus: SessionStatus = side.status.isActive ? .running : .done
                    let changedAt = prior?.status == sideStatus ? prior?.updatedAt ?? now : now
                    if session.updatedAt == .distantPast { session.updatedAt = changedAt }
                    session.sideChats = [AgentSession(
                        id: "antigravity:side:\(side.id)", rawId: side.id, source: .antigravity,
                        title: AgentSession.cleanTitle(side.title, fallback: ""), status: sideStatus,
                        isRemote: true, remoteHostLabel: hostLabel, updatedAt: changedAt,
                        jumpTarget: .antigravitySideChat(parentId: rawID, parentTitle: row.title,
                                                        sideId: side.id, sideTitle: side.title, workspacePath: nil),
                        parentSessionId: id
                    )]
                }
            }
            result.append(session)
        }
        // SessionStore applies the visible limit after prioritizing live
        // sessions. Truncating here would let pinned history hide a project.
        sessions = result
    }
}
