import Foundation

public final class CodexAdapter: SessionAdapter {
    public let source: SessionSource = .codex
    private let codexRoot: String
    private let logReader: CodexDesktopLogReader
    private let rolloutCache = LocalFileCache<CodexLiveThreadState>()

    public init(
        codexRoot: String = NSHomeDirectory() + "/.codex",
        logReader: CodexDesktopLogReader = CodexDesktopLogReader()
    ) {
        self.codexRoot = codexRoot
        self.logReader = logReader
    }

    public func fetchSessions(limit: Int = 20) -> [AgentSession] {
        guard limit > 0 else { return [] }
        let now = Date()
        let catalog = SQLiteReader(path: codexRoot + "/sqlite/codex.db")
        let globalMeta = loadGlobalStateMetadata(includeLegacyTitles: catalog == nil)
        let logs = logReader.readSnapshot(now: now)
        let local = SQLiteReader(path: codexRoot + "/state_5.sqlite")
        let active = activeTurns(in: catalog, logs: logs, now: now)
        let receipts = readReceipts(in: local)
        let unread = globalMeta.unreadThreadIds.subtracting(receipts.read).union(receipts.unread)
        var sessionsById: [String: AgentSession] = [:]

        // A thread can be mirrored by SSH and remote control. SQL returns the newest
        // observation first, with a deterministic preference on timestamp ties.
        let catalogRows = fetchCatalogSessions(reader: catalog, limit: max(limit, 30), meta: globalMeta, now: now)
        for row in catalogRows where sessionsById[row.rawId] == nil {
            sessionsById[row.rawId] = row
        }

        var nestedIDs = Set<String>()
        var localEvents: [String: Date] = [:]
        for var row in fetchLocalSessions(reader: local, limit: limit, now: now, events: &localEvents) {
            nestedIDs.formUnion(row.sideChats.map(\.rawId))
            if let known = sessionsById[row.rawId] {
                if !known.title.isEmpty && known.title != known.subtitle { row.title = known.title }
                row.updatedAt = max(row.updatedAt, known.updatedAt)
            }
            sessionsById[row.rawId] = row
        }

        for row in buildGlobalStateRemoteSessions(meta: globalMeta, limit: limit, now: now) {
            if var known = sessionsById[row.rawId] {
                // Old assignments must never change the destination of a catalog entry.
                if known.isRemote, row.updatedAt > known.updatedAt {
                    known.updatedAt = row.updatedAt
                    known.status = row.status
                    known.detail = row.detail
                    sessionsById[row.rawId] = known
                }
            } else {
                sessionsById[row.rawId] = row
            }
        }
        for id in nestedIDs { sessionsById[id] = nil }

        func resolve(_ item: AgentSession) -> AgentSession {
            var row = item
            let id = item.rawId
            row.recentActivity = logs.activity[id] ?? []
            // A delayed Desktop notification can describe the previous turn. Compare
            // actual event times, not database maintenance or title-edit timestamps.
            let localTime = localEvents[id] ?? .distantPast
            let live = logs.states[id]
            if let live, live.lastEventAt > localTime {
                row = applyLiveLogState(live, to: row, userActivityDate: globalMeta.userActivityDates[id], now: now)
            }
            // A current-launch turn can remain active throughout a long silent tool call.
            // Keep explicit questions, interrupts and completions newer than the start.
            let desktopTime = live.flatMap { $0.expired ? nil : $0.lastEventAt } ?? .distantPast
            if let start = active[id], start > max(localTime, desktopTime) {
                row.status = .running
                row.updatedAt = max(row.updatedAt, start)
                row.detail = row.isRemote ? "远程运行中" : "运行中"
                row.canInferUnread = true
                row.recentActivity = [.status(.running, at: start)]
            }
            if row.detail == "已中止" {
                row.canInferUnread = false
                return row
            }
            if receipts.read.contains(id) { row.canInferUnread = false }
            return applyNativeUnreadIfEligible(row, unreadIds: unread, now: now)
        }

        let rows = sessionsById.values.map { item in
            var row = resolve(item)
            row.sideChats = item.sideChats.map(resolve).sorted(by: AgentSession.sortOrder)
            return row
        }.sorted(by: AgentSession.sortOrder)
        return Array(rows.prefix(max(limit, rows.filter { $0.effectiveStatus.needsAttention }.count)))
    }

    private func activeTurns(
        in reader: SQLiteReader?, logs: CodexDesktopLogReader.Snapshot, now: Date
    ) -> [String: Date] {
        guard logs.isRunning else { return [:] }
        var active: [String: Date] = [:]
        reader?.query("SELECT thread_id, launch_id, observed_at_ms FROM active_chat_turns;") { stmt in
            guard let id = SQLiteReader.string(stmt, 0), let launch = SQLiteReader.string(stmt, 1) else { return }
            let date = Date(timeIntervalSince1970: SQLiteReader.double(stmt, 2) / 1000)
            let age = now.timeIntervalSince(date)
            guard age >= -60, age <= 86400 else { return }
            if let launchId = logs.launchId {
                guard launchId == launch else { return }
            } else if age > 600 { return }
            active[id] = max(active[id] ?? .distantPast, date)
        }
        return active
    }

    private func applyLiveLogState(
        _ live: CodexLiveThreadState,
        to session: AgentSession,
        userActivityDate: Date?,
        now: Date
    ) -> AgentSession {
        var updated = session
        if live.expired, session.status.isActive { return updated }
        if live.lastEventAt > updated.updatedAt {
            updated.updatedAt = live.lastEventAt
        }

        switch live.status {
        case .running:
            updated.status = .running
            updated.detail = live.detail ?? (updated.isRemote ? "远程运行中" : "思考中")
        case .waitingApproval:
            // If user already submitted a reply after the question notification, transition back to running
            if let userActivityDate, userActivityDate > live.lastEventAt.addingTimeInterval(2),
               now.timeIntervalSince(userActivityDate) < 300 {
                updated.status = .running
                updated.detail = updated.isRemote ? "远程运行中" : "思考中"
            } else {
                updated.status = .waitingApproval
                updated.detail = live.detail ?? "等待你的回答"
            }
        case .done:
            // Turn-complete / interrupt is authoritative over heuristic recency timers
            if updated.isRemote || live.lastEventAt >= updated.updatedAt.addingTimeInterval(-10) {
                let age = now.timeIntervalSince(updated.updatedAt)
                updated.status = age < 7200 ? .done : .idle
                updated.detail = live.detail
                updated.canInferUnread = !live.expired
            }
        case .idle, .error, .unread:
            if updated.isRemote {
                updated.status = live.status
                updated.detail = live.detail
                updated.canInferUnread = !live.expired
            }
        }
        return updated
    }

    private func applyNativeUnreadIfEligible(
        _ session: AgentSession,
        unreadIds: Set<String>,
        now: Date
    ) -> AgentSession {
        guard !session.status.isActive,
              session.status != .error,
              unreadIds.contains(session.rawId),
              now.timeIntervalSince(session.updatedAt) <= 86400 else {
            return session
        }
        var copy = session
        copy.status = .unread
        return copy
    }

    private func readReceipts(in reader: SQLiteReader?) -> (read: Set<String>, unread: Set<String>) {
        var read = Set<String>()
        var unread = Set<String>()
        reader?.query("SELECT thread_id, first_unread_turn FROM thread_read_receipts;") { stmt in
            guard let id = SQLiteReader.string(stmt, 0) else { return }
            if let turn = SQLiteReader.string(stmt, 1), !turn.isEmpty {
                unread.insert(id)
            } else {
                read.insert(id)
            }
        }
        return (read, unread)
    }

    // MARK: - Source 1: ~/.codex/sqlite/codex.db (local_thread_catalog)

    private func fetchCatalogSessions(
        reader: SQLiteReader?,
        limit: Int,
        meta: GlobalStateMetadata,
        now: Date
    ) -> [AgentSession] {
        guard let reader else { return [] }

        let sql = """
        SELECT c.host_id, c.thread_id, c.display_title, c.source_updated_at, c.source_recency_at,
               c.cwd, c.project_id
        FROM local_thread_catalog c
        LEFT JOIN local_thread_catalog_hosts h ON h.host_id = c.host_id
        WHERE c.missing_candidate = 0
          AND COALESCE(h.host_kind, CASE WHEN c.host_id LIKE 'chatgpt:%' THEN 'chatgpt' ELSE 'local' END) != 'chatgpt'
          AND COALESCE(c.source_kind, '') != 'chatgpt'
        ORDER BY MAX(c.source_updated_at, c.source_recency_at) DESC,
                 (c.host_id = 'local') DESC, (h.host_kind = 'ssh') DESC, c.host_id, c.thread_id
        LIMIT \(limit);
        """

        var sessions: [AgentSession] = []
        reader.query(sql) { stmt in
            guard let hostId = SQLiteReader.string(stmt, 0), !hostId.isEmpty,
                  let threadId = SQLiteReader.string(stmt, 1), !threadId.isEmpty else {
                return
            }
            let displayTitle = SQLiteReader.string(stmt, 2) ?? ""
            let rawUpdated = SQLiteReader.double(stmt, 3)
            let rawRecency = SQLiteReader.double(stmt, 4)
            let cwd = SQLiteReader.string(stmt, 5) ?? ""
            let projectId = SQLiteReader.string(stmt, 6)

            let updatedSec = Self.normalizeEpochSeconds(max(rawUpdated, rawRecency))
            let updatedAt: Date
            if updatedSec > 1_700_000_000 {
                updatedAt = Date(timeIntervalSince1970: updatedSec)
            } else if let uuidDate = Self.decodeUUIDv7Timestamp(threadId) {
                updatedAt = uuidDate
            } else {
                return
            }

            let isRemote = hostId != "local"
            let hostLabel = isRemote ? meta.displayName(forHostId: hostId) : nil
            let projectLabel = projectId.flatMap { meta.remoteProjects[$0]?.label }
            let cwdName = cwd.isEmpty ? nil : URL(fileURLWithPath: cwd).lastPathComponent
            let subtitle: String?
            if let projectLabel, !projectLabel.isEmpty {
                subtitle = projectLabel
            } else if let cwdName, !cwdName.isEmpty {
                subtitle = cwdName
            } else {
                subtitle = hostLabel
            }

            let fallbackTitle = subtitle ?? (isRemote ? "远程会话" : "Codex 会话")
            let title = AgentSession.cleanTitle(displayTitle, fallback: fallbackTitle)

            let age = now.timeIntervalSince(updatedAt)
            let status: SessionStatus = age < 7200 ? .done : .idle

            sessions.append(AgentSession(
                id: "codex:\(threadId)",
                rawId: threadId,
                source: .codex,
                title: title,
                subtitle: subtitle,
                workspace: cwd.isEmpty ? nil : cwd,
                status: status,
                detail: nil,
                isRemote: isRemote,
                remoteHostLabel: hostLabel,
                updatedAt: updatedAt,
                jumpTarget: .codexThread(id: threadId, hostId: isRemote ? hostId : nil)
            ))
        }

        return sessions
    }

    // MARK: - Source 2: ~/.codex/state_5.sqlite (Local Threads & Side Chats)

    private func fetchLocalSessions(
        reader: SQLiteReader?, limit: Int, now: Date, events: inout [String: Date]
    ) -> [AgentSession] {
        guard let reader else { return [] }
        var columns = Set<String>()
        reader.query("PRAGMA table_info(threads);") { stmt in
            if let name = SQLiteReader.string(stmt, 1) { columns.insert(name) }
        }
        // Background subagents and non-interactive CLI executions are not sidebar threads.
        let interactive = columns.contains("source")
            ? #"AND source != 'exec' AND source NOT LIKE '{"subagent":%'"# : ""

        // Fetch recent top-level threads AND recent attached side chats in one query
        // so active side chats are never cut off by top-level thread volume.
        let sql = """
        SELECT t.id, t.name, t.title, t.preview, t.cwd, t.rollout_path, t.updated_at, t.updated_at_ms,
               t.attached_thread_parent_id, p.name, p.title
        FROM (
            SELECT * FROM (
                SELECT * FROM threads
                WHERE archived = 0 AND attached_thread_parent_id IS NULL \(interactive)
                ORDER BY COALESCE(updated_at_ms, updated_at * 1000) DESC
                LIMIT \(limit)
            )
            UNION ALL
            SELECT * FROM (
                SELECT * FROM threads
                WHERE archived = 0 AND attached_thread_parent_id IS NOT NULL \(interactive)
                ORDER BY COALESCE(updated_at_ms, updated_at * 1000) DESC
                LIMIT 12
            )
        ) t
        LEFT JOIN threads p ON p.id = t.attached_thread_parent_id
        ORDER BY COALESCE(t.updated_at_ms, t.updated_at * 1000) DESC;
        """

        var retainedPaths = Set<String>()
        var topLevelById: [String: AgentSession] = [:]
        var sideChatsByParentId: [String: (parentTitle: String, parentCwd: String, items: [AgentSession])] = [:]

        reader.query(sql) { stmt in
            guard let id = SQLiteReader.string(stmt, 0), !id.isEmpty else { return }
            let name = SQLiteReader.string(stmt, 1) ?? ""
            let title = SQLiteReader.string(stmt, 2) ?? ""
            let preview = SQLiteReader.string(stmt, 3) ?? ""
            let cwd = SQLiteReader.string(stmt, 4) ?? ""
            let rolloutPath = SQLiteReader.string(stmt, 5) ?? ""
            let updatedAtSec = SQLiteReader.int64(stmt, 6)
            let updatedAtMs = SQLiteReader.int64(stmt, 7)
            let attachedParentId = SQLiteReader.string(stmt, 8)
            let parentName = SQLiteReader.string(stmt, 9) ?? ""
            let parentTitle = SQLiteReader.string(stmt, 10) ?? ""

            let epochSeconds: TimeInterval = updatedAtMs > 0
                ? Double(updatedAtMs) / 1000.0
                : Double(updatedAtSec)
            var updatedAt = Date(timeIntervalSince1970: epochSeconds)

            let rawTitle = !name.isEmpty ? name : (!title.isEmpty ? title : preview)
            let workspaceName = cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent
            let cleanTitle = AgentSession.cleanTitle(
                rawTitle,
                fallback: workspaceName.isEmpty ? "Codex 会话" : workspaceName
            )

            let signal = inspectRolloutTail(path: rolloutPath, now: now)
            if let signal {
                retainedPaths.insert(rolloutPath)
                events[id] = signal.lastEventAt
                updatedAt = max(updatedAt, signal.lastEventAt)
            }
            let status = signal?.status ?? (now.timeIntervalSince(updatedAt) < 7200 ? .done : .idle)
            let detail = signal?.detail

            if let parentId = attachedParentId, !parentId.isEmpty, parentId != id {
                let pRaw = !parentName.isEmpty ? parentName : parentTitle
                let pClean = AgentSession.cleanTitle(pRaw, fallback: workspaceName.isEmpty ? "Codex 会话" : workspaceName)
                var child = AgentSession(
                    id: "codex:\(id)",
                    rawId: id,
                    source: .codex,
                    title: cleanTitle,
                    subtitle: nil,
                    workspace: cwd.isEmpty ? nil : cwd,
                    status: status,
                    detail: detail,
                    isRemote: false,
                    remoteHostLabel: nil,
                    updatedAt: updatedAt,
                    jumpTarget: .codexThread(id: id, hostId: nil),
                    parentSessionId: "codex:\(parentId)"
                )
                if rolloutPath.hasSuffix(".jsonl") { child.activitySource = .codex(URL(fileURLWithPath: rolloutPath)) }
                var bucket = sideChatsByParentId[parentId] ?? (pClean, cwd, [])
                bucket.items.append(child)
                sideChatsByParentId[parentId] = bucket
            } else {
                topLevelById[id] = AgentSession(
                    id: "codex:\(id)",
                    rawId: id,
                    source: .codex,
                    title: cleanTitle,
                    subtitle: workspaceName.isEmpty ? nil : workspaceName,
                    workspace: cwd.isEmpty ? nil : cwd,
                    status: status,
                    detail: detail,
                    isRemote: false,
                    remoteHostLabel: nil,
                    updatedAt: updatedAt,
                    jumpTarget: .codexThread(id: id, hostId: nil)
                )
                if rolloutPath.hasSuffix(".jsonl") {
                    topLevelById[id]?.activitySource = .codex(URL(fileURLWithPath: rolloutPath))
                }
            }
        }

        rolloutCache.retain(paths: retainedPaths)
        // Attach side chats under their parent sessions
        for (parentId, bucket) in sideChatsByParentId {
            let sortedChildren = bucket.items.sorted(by: AgentSession.sortOrder)
            if var parent = topLevelById[parentId] {
                parent.sideChats = sortedChildren
                topLevelById[parentId] = parent
            } else {
                let workspaceName = URL(fileURLWithPath: bucket.parentCwd).lastPathComponent
                let newestDate = sortedChildren.map(\.updatedAt).max() ?? now
                topLevelById[parentId] = AgentSession(
                    id: "codex:\(parentId)",
                    rawId: parentId,
                    source: .codex,
                    title: bucket.parentTitle,
                    subtitle: workspaceName.isEmpty ? nil : workspaceName,
                    workspace: bucket.parentCwd.isEmpty ? nil : bucket.parentCwd,
                    status: .idle,
                    detail: nil,
                    isRemote: false,
                    remoteHostLabel: nil,
                    updatedAt: newestDate,
                    jumpTarget: .codexThread(id: parentId, hostId: nil),
                    sideChats: sortedChildren
                )
            }
        }

        return Array(topLevelById.values)
    }

    // Only cache the last typed status, never a prompt, a command or the JSONL text.
    private func inspectRolloutTail(path: String, now: Date) -> CodexLiveThreadState? {
        guard path.hasSuffix(".jsonl"), let stamp = FileStamp(path),
              now.timeIntervalSince(stamp.modified) < 7200 else { return nil }
        let event = rolloutCache.value(at: path, stamp: stamp) {
            guard let data = stamp.tailData(of: path, maxBytes: 32_768) else { return nil }
            for line in data.split(separator: 10).suffix(24).reversed() {
                guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let payload = obj["payload"] as? [String: Any],
                      let kind = payload["type"] as? String else { continue }
                let at = (obj["timestamp"] as? String).flatMap(AntigravityAdapter.parseTimestamp) ?? stamp.modified
                let name = payload["name"] as? String
                let item = payload["item"] as? [String: Any]
                let itemKind = item?["type"] as? String
                let phase = (item?["phase"] ?? payload["phase"]) as? String
                func signal(_ status: SessionStatus, _ detail: String? = nil) -> CodexLiveThreadState {
                    CodexLiveThreadState(status: status, detail: detail, lastEventAt: at)
                }
                if kind == "request_user_input" || (kind == "function_call" && name == "request_user_input") {
                    return signal(.waitingApproval, "等待你的回答")
                }
                if kind.hasSuffix("approval_request") || kind == "elicitation_request" {
                    return signal(.waitingApproval, "等待你的确认")
                }
                switch kind {
                case "task_complete", "turn_complete": return signal(.done)
                case "turn_aborted", "task_aborted": return signal(.done, "已中止")
                case "user_message", "task_started", "turn_started", "agent_reasoning", "reasoning":
                    return signal(.running, "运行中")
                case "function_call", "custom_tool_call", "exec_command_begin", "function_call_output", "custom_tool_call_output":
                    return signal(.running, "正在执行工具")
                case "item_completed" where itemKind != "AgentMessage":
                    if ["CommandExecution", "McpToolCall", "UserMessage", "FileChange", "Reasoning"].contains(itemKind) {
                        return signal(.running, "运行中")
                    }
                case "agent_message", "item_completed", "message":
                    if kind == "message", payload["role"] as? String != "assistant" { continue }
                    if phase == "final_answer" || phase == "final" { return signal(.done) }
                    if phase == "commentary" { return signal(.running, "运行中") }
                default: break
                }
            }
            return nil
        }
        guard let event else { return nil }
        let age = now.timeIntervalSince(event.lastEventAt)
        guard age >= -60, age < (event.status == .running ? 120 : 7200) else { return nil }
        return event
    }

    // MARK: - Source 3: ~/.codex/.codex-global-state.sqlite (Host Names & Fallback)

    private struct GlobalStateMetadata {
        var hostDisplayNames: [String: String] = [:]
        var remoteProjects: [String: (label: String, path: String, hostId: String)] = [:]
        var promptTitles: [String: String] = [:]
        var remoteActivityMs: [String: (hostId: String, ms: Double)] = [:]
        var userActivityDates: [String: Date] = [:]
        var assignments: [String: (projectId: String?, hostId: String)] = [:]
        var unreadThreadIds: Set<String> = []

        func displayName(forHostId hostId: String) -> String {
            if let known = hostDisplayNames[hostId], !known.isEmpty {
                return known
            }
            return hostId
                .replacingOccurrences(of: "remote-ssh-discovered:", with: "")
                .replacingOccurrences(of: "remote-control:", with: "")
        }
    }

    private func loadGlobalStateMetadata(includeLegacyTitles: Bool) -> GlobalStateMetadata {
        var meta = GlobalStateMetadata()
        let globalDbPath = codexRoot + "/.codex-global-state.sqlite"
        guard let reader = SQLiteReader(path: globalDbPath) else { return meta }

        var rawSettings: [String: String] = [:]
        var keys = [
            "codex-managed-remote-connections",
            "remote-projects",
            "thread-project-assignments",
            "thread-user-activity-times-v1",
            "electron-thread-read-state-v1"
        ]
        if includeLegacyTitles { keys.append("prompt-history") }
        let inClause = keys.map { "'\($0)'" }.joined(separator: ", ")
        reader.query("SELECT key, value FROM settings WHERE key IN (\(inClause));") { stmt in
            if let k = SQLiteReader.string(stmt, 0), let v = SQLiteReader.string(stmt, 1) {
                rawSettings[k] = v
            }
        }

        if let str = rawSettings["codex-managed-remote-connections"],
           let data = str.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in arr {
                if let hostId = item["hostId"] as? String {
                    let name = (item["displayName"] as? String) ?? (item["alias"] as? String) ?? hostId
                    meta.hostDisplayNames[hostId] = name
                }
            }
        }

        if let str = rawSettings["remote-projects"],
           let data = str.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in arr {
                if let pid = item["id"] as? String {
                    let label = (item["label"] as? String) ?? ""
                    let path = (item["remotePath"] as? String) ?? ""
                    let hostId = (item["hostId"] as? String) ?? ""
                    meta.remoteProjects[pid] = (label, path, hostId)
                }
            }
        }

        // Modern clients already provide clean display titles. Only older clients
        // without the catalog need to read prompt history for a title fallback.
        if includeLegacyTitles {
            var pendingSideChatTitles: [String: String] = [:]
            reader.query("SELECT key, value FROM settings WHERE key LIKE 'pending-side-chat-title:%';") { stmt in
                guard let k = SQLiteReader.string(stmt, 0),
                      let v = SQLiteReader.string(stmt, 1) else { return }
                let suffix = k.replacingOccurrences(of: "pending-side-chat-title:", with: "")
                guard let keyData = suffix.data(using: .utf8),
                      let pair = try? JSONSerialization.jsonObject(with: keyData) as? [String],
                      pair.count == 2 else { return }
                let threadId = pair[1]
                if let valData = v.data(using: .utf8),
                   let decoded = try? JSONDecoder().decode(String.self, from: valData),
                   !decoded.isEmpty {
                    pendingSideChatTitles[threadId] = decoded
                }
            }

            if let str = rawSettings["prompt-history"],
               let data = str.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]] {
                for (tid, entries) in dict {
                    if let last = entries.last, let md = last["markdown"] as? String, !md.isEmpty {
                        meta.promptTitles[tid] = md
                    }
                }
            }
            for (tid, title) in pendingSideChatTitles where meta.promptTitles[tid] == nil {
                meta.promptTitles[tid] = title
            }
        }

        if let str = rawSettings["thread-user-activity-times-v1"],
           let data = str.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Double] {
            for (compositeKey, ms) in dict {
                if let keyData = compositeKey.data(using: .utf8),
                   let pair = try? JSONSerialization.jsonObject(with: keyData) as? [String],
                   pair.count == 2 {
                    let tid = pair[1]
                    let date = Date(timeIntervalSince1970: ms / 1000.0)
                    guard date > (meta.userActivityDates[tid] ?? .distantPast) else { continue }
                    meta.userActivityDates[tid] = date
                    if pair[0] != "local" {
                        meta.remoteActivityMs[tid] = (pair[0], ms)
                    }
                }
            }
        }

        if let str = rawSettings["thread-project-assignments"],
           let data = str.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
            for (tid, info) in dict {
                if let hostId = info["hostId"] as? String, hostId != "local" {
                    meta.assignments[tid] = (info["projectId"] as? String, hostId)
                }
            }
        }

        if let str = rawSettings["electron-thread-read-state-v1"],
           let data = str.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let unreadByIdentity = root["unreadByIdentity"] as? [String: [String: [String]]] {
            for (_, hostMap) in unreadByIdentity {
                for (_, tids) in hostMap {
                    meta.unreadThreadIds.formUnion(tids)
                }
            }
        }

        return meta
    }

    private func buildGlobalStateRemoteSessions(
        meta: GlobalStateMetadata,
        limit: Int,
        now: Date
    ) -> [AgentSession] {
        let allRemoteIds = Set(meta.remoteActivityMs.keys).union(meta.assignments.keys)
        var sessions: [AgentSession] = []

        for tid in allRemoteIds {
            let activity = meta.remoteActivityMs[tid]
            let assignment = meta.assignments[tid]
            guard let hostId = activity?.hostId ?? assignment?.hostId else { continue }

            let updatedAt: Date
            if let ms = activity?.ms {
                updatedAt = Date(timeIntervalSince1970: ms / 1000.0)
            } else if let uuidDate = Self.decodeUUIDv7Timestamp(tid) {
                updatedAt = uuidDate
            } else {
                continue
            }

            let projectInfo = assignment?.projectId.flatMap { meta.remoteProjects[$0] }
            let hostLabel = meta.displayName(forHostId: hostId)

            let fallbackTitle: String
            if let projLabel = projectInfo?.label, !projLabel.isEmpty {
                fallbackTitle = projLabel
            } else {
                fallbackTitle = "远程会话 (\(hostLabel))"
            }

            let title: String
            if let prompt = meta.promptTitles[tid] {
                title = AgentSession.cleanTitle(prompt, fallback: fallbackTitle)
            } else {
                title = fallbackTitle
            }

            let age = now.timeIntervalSince(updatedAt)
            let status: SessionStatus
            let detail: String?
            if activity != nil && age < 30 {
                status = .running
                detail = "远程活跃中"
            } else if age < 7200 {
                status = .done
                detail = nil
            } else {
                status = .idle
                detail = nil
            }

            sessions.append(AgentSession(
                id: "codex:\(tid)",
                rawId: tid,
                source: .codex,
                title: title,
                subtitle: projectInfo?.label.isEmpty == false ? projectInfo?.label : hostLabel,
                workspace: projectInfo?.path,
                status: status,
                detail: detail,
                isRemote: true,
                remoteHostLabel: hostLabel,
                updatedAt: updatedAt,
                jumpTarget: .codexThread(id: tid, hostId: hostId)
            ))
        }

        return sessions
            .sorted(by: AgentSession.sortOrder)
            .prefix(limit)
            .map { $0 }
    }

    private static func normalizeEpochSeconds(_ value: Double) -> TimeInterval {
        value > 1_000_000_000_000 ? value / 1000.0 : value
    }

    /// Decodes the 48-bit millisecond Unix timestamp embedded in UUIDv7 strings.
    public static func decodeUUIDv7Timestamp(_ uuid: String) -> Date? {
        let hex = uuid.replacingOccurrences(of: "-", with: "")
        guard hex.count >= 12 else { return nil }
        let prefix12 = String(hex.prefix(12))
        guard let ms = UInt64(prefix12, radix: 16) else { return nil }
        let seconds = Double(ms) / 1000.0
        // Sanity check: between 2024 and 2035
        guard seconds > 1_700_000_000 && seconds < 2_050_000_000 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
