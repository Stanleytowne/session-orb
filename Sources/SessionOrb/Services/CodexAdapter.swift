import Foundation

public final class CodexAdapter: SessionAdapter {
    public let source: SessionSource = .codex
    private let codexRoot: String

    public init(codexRoot: String = NSHomeDirectory() + "/.codex") {
        self.codexRoot = codexRoot
    }

    public func fetchSessions(limit: Int = 20) -> [AgentSession] {
        var sessionsById: [String: AgentSession] = [:]

        // 1. Local sessions from state_5.sqlite
        for session in fetchLocalSessions(limit: limit) {
            sessionsById[session.rawId] = session
        }

        // 2. Remote SSH / managed sessions from .codex-global-state.sqlite
        for session in fetchRemoteSessions(limit: limit) {
            if let existing = sessionsById[session.rawId] {
                // Keep richer title if local DB had one, but preserve remote host metadata and newer timestamp
                var merged = existing
                if session.updatedAt > merged.updatedAt {
                    merged.updatedAt = session.updatedAt
                    if session.status.isActive {
                        merged.status = session.status
                    }
                }
                if session.isRemote {
                    merged.isRemote = true
                    merged.remoteHostLabel = session.remoteHostLabel
                    merged.jumpTarget = session.jumpTarget
                }
                sessionsById[session.rawId] = merged
            } else {
                sessionsById[session.rawId] = session
            }
        }

        return Array(sessionsById.values)
            .sorted(by: AgentSession.sortOrder)
            .prefix(limit)
            .map { $0 }
    }

    private func fetchLocalSessions(limit: Int) -> [AgentSession] {
        let dbPath = codexRoot + "/state_5.sqlite"
        guard let reader = SQLiteReader(path: dbPath) else { return [] }

        // Fetch recent top-level threads AND recent attached side chats in one query
        // so active side chats are never cut off by top-level thread volume.
        let sql = """
        SELECT t.id, t.name, t.title, t.preview, t.cwd, t.rollout_path, t.updated_at, t.updated_at_ms,
               t.attached_thread_parent_id, p.name, p.title
        FROM (
            SELECT * FROM (
                SELECT * FROM threads
                WHERE archived = 0 AND attached_thread_parent_id IS NULL
                ORDER BY COALESCE(updated_at_ms, updated_at * 1000) DESC
                LIMIT \(limit)
            )
            UNION ALL
            SELECT * FROM (
                SELECT * FROM threads
                WHERE archived = 0 AND attached_thread_parent_id IS NOT NULL
                ORDER BY COALESCE(updated_at_ms, updated_at * 1000) DESC
                LIMIT 12
            )
        ) t
        LEFT JOIN threads p ON p.id = t.attached_thread_parent_id
        ORDER BY COALESCE(t.updated_at_ms, t.updated_at * 1000) DESC;
        """

        var topLevelById: [String: AgentSession] = [:]
        var sideChatsByParentId: [String: (parentTitle: String, parentCwd: String, items: [AgentSession])] = [:]
        let now = Date()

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
            let updatedAt = Date(timeIntervalSince1970: epochSeconds)

            let rawTitle = !name.isEmpty ? name : (!title.isEmpty ? title : preview)
            let workspaceName = URL(fileURLWithPath: cwd).lastPathComponent
            let cleanTitle = AgentSession.cleanTitle(
                rawTitle,
                fallback: workspaceName.isEmpty ? "Codex 会话" : workspaceName
            )

            let (status, detail) = inferLocalStatus(
                rolloutPath: rolloutPath,
                updatedAt: updatedAt,
                now: now
            )

            if let parentId = attachedParentId, !parentId.isEmpty {
                let pRaw = !parentName.isEmpty ? parentName : parentTitle
                let pClean = AgentSession.cleanTitle(pRaw, fallback: workspaceName.isEmpty ? "Codex 会话" : workspaceName)
                let child = AgentSession(
                    id: "codex:\(id)",
                    rawId: id,
                    source: .codex,
                    title: cleanTitle,
                    subtitle: nil,
                    workspace: cwd.isEmpty ? nil : cwd,
                    status: status,
                    detail: status == .running ? "Side 运行中" : detail,
                    isRemote: false,
                    remoteHostLabel: nil,
                    updatedAt: updatedAt,
                    jumpTarget: .codexThread(id: id, hostId: nil),
                    parentSessionId: "codex:\(parentId)"
                )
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
            }
        }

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

    private func inferLocalStatus(
        rolloutPath: String,
        updatedAt: Date,
        now: Date
    ) -> (SessionStatus, String?) {
        let age = now.timeIntervalSince(updatedAt)

        // Check tail of uncompressed .jsonl rollout if recently touched
        if age < 1800, !rolloutPath.isEmpty, rolloutPath.hasSuffix(".jsonl"),
           let tailInfo = inspectRolloutTail(path: rolloutPath, now: now) {
            return tailInfo
        }

        if age < 7200 {
            return (.done, nil)
        }
        return (.idle, nil)
    }

    private func inspectRolloutTail(path: String, now: Date) -> (SessionStatus, String?)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let mtime = attrs[.modificationDate] as? Date else {
            return nil
        }

        let fileAge = now.timeIntervalSince(mtime)
        guard fileAge < 1800 else { return nil }

        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }

        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let readBytes: UInt64 = min(fileSize, 16384)
        if fileSize > readBytes {
            try? handle.seek(toOffset: fileSize - readBytes)
        }
        guard let data = try? handle.readToEnd(),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }

        let lines = text.split(separator: "\n").suffix(20).reversed()
        for line in lines {
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                continue
            }
            let typeStr = (obj["type"] as? String ?? "").lowercased()
            let payload = obj["payload"] as? [String: Any]
            let payloadType = (payload?["type"] as? String ?? "").lowercased()

            if payloadType.contains("approval") || payloadType.contains("request_user_input") || payloadType.contains("elicitation") {
                return (.waitingApproval, "等待你的确认")
            }
            if payloadType == "task_complete" || payloadType == "turn_complete" || payloadType == "turn_aborted" {
                return (fileAge < 7200 ? .done : .idle, nil)
            }
            if payloadType == "agent_message" && fileAge > 8 {
                return (.done, nil)
            }
            if payloadType == "user_message" || payloadType == "task_started" || payloadType == "turn_started"
                || typeStr == "response_item" || payloadType == "agent_reasoning"
                || payloadType == "function_call" || payloadType == "exec_command_begin" {
                if fileAge < 120 {
                    if payloadType == "function_call" || payloadType == "exec_command_begin" {
                        return (.running, "正在执行工具")
                    }
                    return (.running, "思考中")
                }
            }
        }

        return nil
    }

    private func fetchRemoteSessions(limit: Int) -> [AgentSession] {
        let globalDbPath = codexRoot + "/.codex-global-state.sqlite"
        guard let reader = SQLiteReader(path: globalDbPath) else { return [] }

        var rawSettings: [String: String] = [:]
        let keys = [
            "codex-managed-remote-connections",
            "remote-projects",
            "thread-project-assignments",
            "thread-user-activity-times-v1",
            "prompt-history"
        ]
        let inClause = keys.map { "'\($0)'" }.joined(separator: ", ")
        reader.query("SELECT key, value FROM settings WHERE key IN (\(inClause));") { stmt in
            if let k = SQLiteReader.string(stmt, 0), let v = SQLiteReader.string(stmt, 1) {
                rawSettings[k] = v
            }
        }

        // Parse host display names
        var hostDisplayNames: [String: String] = [:]
        if let str = rawSettings["codex-managed-remote-connections"],
           let data = str.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in arr {
                if let hostId = item["hostId"] as? String {
                    let name = (item["displayName"] as? String) ?? (item["alias"] as? String) ?? hostId
                    hostDisplayNames[hostId] = name
                }
            }
        }

        // Parse remote project labels & paths
        var remoteProjects: [String: (label: String, path: String, hostId: String)] = [:]
        if let str = rawSettings["remote-projects"],
           let data = str.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for item in arr {
                if let pid = item["id"] as? String {
                    let label = (item["label"] as? String) ?? ""
                    let path = (item["remotePath"] as? String) ?? ""
                    let hostId = (item["hostId"] as? String) ?? ""
                    remoteProjects[pid] = (label, path, hostId)
                }
            }
        }

        // Also read pending-side-chat-title:["hostId","threadId"] entries for cached side-chat titles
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

        // Parse prompt-history for best-effort fallback titles
        var promptTitles: [String: String] = [:]
        if let str = rawSettings["prompt-history"],
           let data = str.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]] {
            for (tid, entries) in dict {
                if let last = entries.last, let md = last["markdown"] as? String, !md.isEmpty {
                    promptTitles[tid] = md
                }
            }
        }
        for (tid, title) in pendingSideChatTitles where promptTitles[tid] == nil {
            promptTitles[tid] = title
        }

        // Parse recent remote user activity times: key format '["hostId","threadId"]' -> ms
        var remoteActivityMs: [String: (hostId: String, ms: Double)] = [:]
        if let str = rawSettings["thread-user-activity-times-v1"],
           let data = str.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Double] {
            for (compositeKey, ms) in dict {
                if let keyData = compositeKey.data(using: .utf8),
                   let pair = try? JSONSerialization.jsonObject(with: keyData) as? [String],
                   pair.count == 2, pair[0] != "local" {
                    remoteActivityMs[pair[1]] = (pair[0], ms)
                }
            }
        }

        // Parse thread-project-assignments for remote threads
        var assignments: [String: (projectId: String?, hostId: String)] = [:]
        if let str = rawSettings["thread-project-assignments"],
           let data = str.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
            for (tid, info) in dict {
                if let hostId = info["hostId"] as? String, hostId != "local" {
                    assignments[tid] = (info["projectId"] as? String, hostId)
                }
            }
        }

        // Collect all known remote thread IDs
        let allRemoteIds = Set(remoteActivityMs.keys).union(assignments.keys)
        let now = Date()
        var sessions: [AgentSession] = []

        for tid in allRemoteIds {
            let activity = remoteActivityMs[tid]
            let assignment = assignments[tid]
            guard let hostId = activity?.hostId ?? assignment?.hostId else { continue }

            let updatedAt: Date
            if let ms = activity?.ms {
                updatedAt = Date(timeIntervalSince1970: ms / 1000.0)
            } else if let uuidDate = Self.decodeUUIDv7Timestamp(tid) {
                updatedAt = uuidDate
            } else {
                continue
            }

            let projectInfo = assignment?.projectId.flatMap { remoteProjects[$0] }
            let hostLabel = hostDisplayNames[hostId] ?? hostId.replacingOccurrences(of: "remote-ssh-discovered:", with: "")

            let fallbackTitle: String
            if let projLabel = projectInfo?.label, !projLabel.isEmpty {
                fallbackTitle = projLabel
            } else {
                fallbackTitle = "远程会话 (\(hostLabel))"
            }

            let title: String
            if let prompt = promptTitles[tid] {
                title = AgentSession.cleanTitle(prompt, fallback: fallbackTitle)
            } else {
                title = fallbackTitle
            }

            let age = now.timeIntervalSince(updatedAt)
            let status: SessionStatus
            let detail: String?
            if activity != nil && age < 45 {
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
