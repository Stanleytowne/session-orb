import AppKit
import Foundation

public struct AntigravitySideQuestion: Equatable {
    public let id: String
    public let title: String
    public let parentId: String
    public let parentTitle: String
}

public final class AntigravityAdapter: SessionAdapter {
    public let source: SessionSource = .antigravity
    private let baseDir: String
    private let configDir: String
    private let sidebarNavigator: AXSidebarNavigator
    private let cacheLock = NSLock()
    private var cachedRemoteSessions: [AgentSession] = []

    public init(
        baseDir: String = NSHomeDirectory() + "/.gemini/antigravity",
        configDir: String = NSHomeDirectory() + "/.gemini/config",
        sidebarNavigator: AXSidebarNavigator = .shared
    ) {
        self.baseDir = baseDir
        self.configDir = configDir
        self.sidebarNavigator = sidebarNavigator
    }

    public func fetchSessions(limit: Int = 15) -> [AgentSession] {
        let projectNames = loadProjectNames()
        let localSessions = fetchLocalSessions(limit: limit, projectNames: projectNames)
        let nestedLocalSessions = attachSideChats(to: localSessions)

        // Discover remote Antigravity sessions (`rc~...`) directly from Antigravity's live sidebar
        // when Accessibility permission is granted, since remote sessions are streamed in-memory
        // and not stored in local conversation_summaries.db.
        let excludedForRemote = nestedLocalSessions + nestedLocalSessions.flatMap(\.sideChats)
        let remoteSessions = fetchLiveRemoteSidebarSessions(
            excludingLocal: excludedForRemote,
            projectNames: Set(projectNames.values),
            limit: 8
        )

        return (nestedLocalSessions + remoteSessions)
            .sorted(by: AgentSession.sortOrder)
            .prefix(max(limit, 24))
            .map { $0 }
    }

    private func fetchLocalSessions(limit: Int, projectNames: [String: String]) -> [AgentSession] {
        let dbPath = baseDir + "/conversation_summaries.db"
        guard let reader = SQLiteReader(path: dbPath) else { return [] }

        // Check active child conversations so a parent with a running subagent isn't falsely marked idle
        var activeChildStatusByParent: [String: SessionStatus] = [:]
        let childSQL = """
        SELECT parent_conversation_id, status, not_fully_idle
        FROM conversation_summaries
        WHERE parent_conversation_id != '' AND killed = 0
          AND (status != 'CASCADE_RUN_STATUS_IDLE' OR not_fully_idle != 0);
        """
        let now = Date()
        reader.query(childSQL) { stmt in
            guard let parentId = SQLiteReader.string(stmt, 0), !parentId.isEmpty else { return }
            let rawStatus = SQLiteReader.string(stmt, 1) ?? ""
            let notFullyIdle = SQLiteReader.int64(stmt, 2) != 0
            let childStatus = Self.mapStatus(rawStatus: rawStatus, notFullyIdle: notFullyIdle, updatedAt: now, now: now)
            if childStatus.isActive {
                if let existing = activeChildStatusByParent[parentId] {
                    if childStatus < existing { activeChildStatusByParent[parentId] = childStatus }
                } else {
                    activeChildStatusByParent[parentId] = childStatus
                }
            }
        }

        let sql = """
        SELECT conversation_id, title, preview, status, not_fully_idle, last_modified_time, workspace_uris, project_id
        FROM conversation_summaries
        WHERE parent_conversation_id = '' AND killed = 0
        ORDER BY last_modified_time DESC
        LIMIT \(limit);
        """

        var sessions: [AgentSession] = []

        reader.query(sql) { stmt in
            guard let id = SQLiteReader.string(stmt, 0), !id.isEmpty else { return }
            let rawTitle = SQLiteReader.string(stmt, 1) ?? ""
            let preview = SQLiteReader.string(stmt, 2) ?? ""
            let rawStatus = SQLiteReader.string(stmt, 3) ?? ""
            let notFullyIdle = SQLiteReader.int64(stmt, 4) != 0
            let modifiedStr = SQLiteReader.string(stmt, 5) ?? ""
            let workspaceUris = SQLiteReader.string(stmt, 6) ?? ""
            let projectId = SQLiteReader.string(stmt, 7) ?? ""

            let updatedAt = Self.parseTimestamp(modifiedStr) ?? now
            let workspacePath = Self.extractPrimaryWorkspacePath(from: workspaceUris)
            let projectName = projectNames[projectId]
            let workspaceName = projectName ?? workspacePath.map { URL(fileURLWithPath: $0).lastPathComponent }

            let titleSource = !rawTitle.isEmpty ? rawTitle : preview
            let title = AgentSession.cleanTitle(
                titleSource,
                fallback: workspaceName?.isEmpty == false ? workspaceName! : "Antigravity 会话"
            )

            var status = Self.mapStatus(
                rawStatus: rawStatus,
                notFullyIdle: notFullyIdle,
                updatedAt: updatedAt,
                now: now
            )
            var detail: String? = status == .running ? "执行中" : nil

            if !status.isActive, let childStatus = activeChildStatusByParent[id] {
                status = childStatus
                detail = childStatus == .waitingApproval ? "子任务等待确认" : "子任务运行中"
            }

            sessions.append(AgentSession(
                id: "antigravity:\(id)",
                rawId: id,
                source: .antigravity,
                title: title,
                subtitle: workspaceName,
                workspace: workspacePath,
                status: status,
                detail: detail,
                isRemote: false,
                remoteHostLabel: nil,
                updatedAt: updatedAt,
                jumpTarget: .antigravityConversation(id: id, title: title, workspacePath: workspacePath)
            ))
        }

        return sessions
    }

    /// Discovers Antigravity side chats ("by the way" / `side_question_cascade_ids`) from annotations/*.pbtxt,
    /// inspects their live transcript.jsonl + conversation WAL, and nests them underneath their parent session.
    private func attachSideChats(to parentSessions: [AgentSession]) -> [AgentSession] {
        let annotationsDir = baseDir + "/annotations"
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: annotationsDir),
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return parentSessions
        }

        var parentsById = Dictionary(uniqueKeysWithValues: parentSessions.map { ($0.rawId, $0) })
        let now = Date()

        // Scan all lightweight annotation .pbtxt files so even pre-existing side chats
        // attached to older parent conversations are immediately detected when resumed.
        for url in urls where url.pathExtension == "pbtxt" {
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let parentId = url.deletingPathExtension().lastPathComponent

            guard let content = try? String(contentsOf: url, encoding: .utf8),
                  content.contains("side_question_cascade_ids") else {
                continue
            }

            let parsedSideChats = Self.parseSideQuestions(fromPbtxt: content, parentId: parentId)
            var activeOrRecentSideChats: [AgentSession] = []

            for side in parsedSideChats {
                let (status, detail, updatedAt) = inspectSideChatLiveState(sideId: side.id, fallbackDate: mtime, now: now)
                // Only surface side chats that are active or recently touched (within 72h)
                if !status.isActive && now.timeIntervalSince(updatedAt) > 72 * 3600 {
                    continue
                }

                let existingParent = parentsById[parentId]
                let resolvedParentTitle = existingParent?.title ?? side.parentTitle
                let sideTitle = AgentSession.cleanTitle(side.title, fallback: "Side Chat")

                activeOrRecentSideChats.append(AgentSession(
                    id: "antigravity:side:\(side.id)",
                    rawId: side.id,
                    source: .antigravity,
                    title: sideTitle,
                    subtitle: nil,
                    workspace: existingParent?.workspace,
                    status: status,
                    detail: detail,
                    isRemote: false,
                    remoteHostLabel: nil,
                    updatedAt: updatedAt,
                    jumpTarget: .antigravitySideChat(
                        parentId: parentId,
                        parentTitle: resolvedParentTitle,
                        sideId: side.id,
                        sideTitle: sideTitle,
                        workspacePath: existingParent?.workspace
                    ),
                    parentSessionId: "antigravity:\(parentId)"
                ))
            }

            guard !activeOrRecentSideChats.isEmpty else { continue }
            activeOrRecentSideChats.sort(by: AgentSession.sortOrder)

            if var parent = parentsById[parentId] {
                parent.sideChats = activeOrRecentSideChats
                parentsById[parentId] = parent
            } else if let firstSide = parsedSideChats.first {
                // Parent was older than the local query limit, but has a recently active side chat:
                // create a lightweight parent entry so the side chat nests cleanly underneath it.
                let parentTitle = AgentSession.cleanTitle(firstSide.parentTitle, fallback: "Antigravity 会话")
                let newestSideDate = activeOrRecentSideChats.map(\.updatedAt).max() ?? mtime
                parentsById[parentId] = AgentSession(
                    id: "antigravity:\(parentId)",
                    rawId: parentId,
                    source: .antigravity,
                    title: parentTitle,
                    subtitle: nil,
                    workspace: nil,
                    status: .idle,
                    detail: nil,
                    isRemote: false,
                    remoteHostLabel: nil,
                    updatedAt: newestSideDate,
                    jumpTarget: .antigravityConversation(id: parentId, title: parentTitle, workspacePath: nil),
                    sideChats: activeOrRecentSideChats
                )
            }
        }

        return Array(parentsById.values)
    }

    private func inspectSideChatLiveState(
        sideId: String,
        fallbackDate: Date,
        now: Date
    ) -> (SessionStatus, String?, Date) {
        let fm = FileManager.default
        let transcriptPath = baseDir + "/brain/\(sideId)/.system_generated/logs/transcript.jsonl"
        let walPath = baseDir + "/conversations/\(sideId).db-wal"

        let transcriptMtime = (try? fm.attributesOfItem(atPath: transcriptPath))?[.modificationDate] as? Date
        let walMtime = (try? fm.attributesOfItem(atPath: walPath))?[.modificationDate] as? Date

        // Never trust conversations/<id>.db mtime — Antigravity periodically checkpoints/vacuums
        // old SQLite files, which would falsely stamp weeks-old side chats as "just now".
        // Always prefer the real `created_at` timestamp from the last JSONL step in transcript.jsonl.
        var lastStepDate: Date? = nil
        var inferredFromTranscript: (SessionStatus, String?)? = nil
        if let tailText = Self.readFileTail(path: transcriptPath, maxBytes: 16384) {
            lastStepDate = Self.extractLastTranscriptTimestamp(tailText: tailText)
            let effectiveDate = lastStepDate ?? transcriptMtime ?? .distantPast
            inferredFromTranscript = Self.inferTranscriptStatus(
                tailText: tailText,
                fileAge: now.timeIntervalSince(effectiveDate)
            )
        }

        let realUpdatedAt = lastStepDate ?? transcriptMtime ?? fallbackDate

        // Only treat a recent WAL write (< 12s) as live execution if the transcript itself was
        // also active recently (< 5 min), ignoring background DB maintenance on ancient chats.
        if let walMtime,
           now.timeIntervalSince(walMtime) < 12,
           now.timeIntervalSince(realUpdatedAt) < 300 {
            let walNewerThanTranscript = walMtime.timeIntervalSince(realUpdatedAt) > 1.0
            if inferredFromTranscript?.0 == .waitingApproval {
                return (.waitingApproval, inferredFromTranscript?.1, max(realUpdatedAt, walMtime))
            }
            if inferredFromTranscript?.0 == .running || walNewerThanTranscript {
                return (.running, inferredFromTranscript?.1 ?? "Side 运行中", max(realUpdatedAt, walMtime))
            }
        }

        if let (status, detail) = inferredFromTranscript {
            return (status, detail, realUpdatedAt)
        }

        let age = now.timeIntervalSince(realUpdatedAt)
        return (age < 7200 ? .done : .idle, nil, realUpdatedAt)
    }

    public static func extractLastTranscriptTimestamp(tailText: String) -> Date? {
        let lines = tailText.split(separator: "\n").suffix(12).reversed()
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let createdAt = obj["created_at"] as? String,
                  let parsed = parseTimestamp(createdAt) else {
                continue
            }
            return parsed
        }
        return nil
    }

    public static func parseSideQuestions(fromPbtxt content: String, parentId: String) -> [AntigravitySideQuestion] {
        // Extract parent title
        var parentTitle = "Antigravity"
        if let match = firstRegexMatch(in: content, pattern: #"(?:^|\s)title:"((?:\\.|[^"\\])*)""#) {
            parentTitle = unescapePbtxtString(match)
        }

        // Extract all side_question_cascade_ids
        let ids = allRegexMatches(in: content, pattern: #"side_question_cascade_ids:"([^"]+)""#)
        guard !ids.isEmpty else { return [] }

        // Extract side_question_titles:{key:"..." value:"..."}
        var titlesById: [String: String] = [:]
        let titlePattern = #"side_question_titles:\{\s*key:"([^"]+)"\s+value:"((?:\\.|[^"\\])*)"\s*\}"#
        if let regex = try? NSRegularExpression(pattern: titlePattern) {
            let ns = content as NSString
            let matches = regex.matches(in: content, range: NSRange(location: 0, length: ns.length))
            for m in matches where m.numberOfRanges >= 3 {
                let k = ns.substring(with: m.range(at: 1))
                let v = unescapePbtxtString(ns.substring(with: m.range(at: 2)))
                titlesById[k] = v
            }
        }

        var seen: Set<String> = []
        var items: [AntigravitySideQuestion] = []
        for id in ids where !seen.contains(id) {
            seen.insert(id)
            items.append(AntigravitySideQuestion(
                id: id,
                title: titlesById[id] ?? "Side Chat",
                parentId: parentId,
                parentTitle: parentTitle
            ))
        }
        return items
    }

    public static func inferTranscriptStatus(tailText: String, fileAge: TimeInterval) -> (SessionStatus, String?)? {
        let lines = tailText.split(separator: "\n").suffix(12).reversed()
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let statusStr = (obj["status"] as? String ?? "").uppercased()
            let sourceStr = (obj["source"] as? String ?? "").uppercased()
            let typeStr = (obj["type"] as? String ?? "").uppercased()
            let toolCalls = obj["tool_calls"] as? [[String: Any]] ?? []
            let toolNames = toolCalls.compactMap { ($0["name"] as? String)?.lowercased() }

            if statusStr.contains("WAITING") || statusStr.contains("APPROVAL") || statusStr.contains("PENDING_USER") {
                return (.waitingApproval, "等待允许")
            }
            if toolNames.contains("ask_question") && fileAge < 1800 {
                return (.waitingApproval, "等待回答")
            }
            if statusStr.contains("RUNNING") || statusStr.contains("IN_PROGRESS") || statusStr.contains("GENERATING") {
                return (.running, "Side 运行中")
            }
            if statusStr.contains("ERROR") || statusStr.contains("FAILED") {
                return (.error, "执行出错")
            }

            // Last recorded step is DONE: determine whether the turn actually finished or is mid-loop
            if (sourceStr.contains("USER") || typeStr == "USER_INPUT") && fileAge < 180 {
                return (.running, "Side 思考中")
            }
            if typeStr == "PLANNER_RESPONSE" {
                if !toolCalls.isEmpty && fileAge < 180 {
                    return (.running, "Side 执行工具中")
                }
                // Text-only final model response with status DONE -> turn finished
                return (fileAge < 7200 ? .done : .idle, nil)
            }
            // Tool output step completed; model is likely generating next step if very recent
            if fileAge < 90 {
                return (.running, "Side 思考中")
            }
            return (fileAge < 7200 ? .done : .idle, nil)
        }
        return nil
    }

    private static func readFileTail(path: String, maxBytes: UInt64) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let handle = FileHandle(forReadingAtPath: path) else {
            return nil
        }
        defer { try? handle.close() }
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let toRead = min(fileSize, maxBytes)
        if fileSize > toRead {
            try? handle.seek(toOffset: fileSize - toRead)
        }
        guard let data = try? handle.readToEnd() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func firstRegexMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    private static func allRegexMatches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .compactMap { $0.numberOfRanges >= 2 ? ns.substring(with: $0.range(at: 1)) : nil }
    }

    private static func unescapePbtxtString(_ raw: String) -> String {
        // Decode JSON/pbtxt escaped UTF-8/quotes if present
        if let data = "\"\(raw)\"".data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            return decoded
        }
        return raw.replacingOccurrences(of: "\\\"", with: "\"")
    }

    private func fetchLiveRemoteSidebarSessions(
        excludingLocal localSessions: [AgentSession],
        projectNames: Set<String>,
        limit: Int
    ) -> [AgentSession] {
        guard AXSidebarNavigator.hasAccessibilityPermission() else { return [] }
        guard let agyApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity").first else {
            cacheLock.lock()
            cachedRemoteSessions = []
            cacheLock.unlock()
            return []
        }

        let sidebarItems = sidebarNavigator.readSidebarConversations(
            pid: agyApp.processIdentifier,
            excludedLabels: projectNames,
            limit: 24
        )

        // When Antigravity is on another Space or temporarily hidden, AX returns 0 windows.
        // Keep the last discovered remote sessions so they never flicker or disappear.
        if sidebarItems.isEmpty {
            cacheLock.lock()
            let cached = cachedRemoteSessions
            cacheLock.unlock()
            return cached
        }

        let now = Date()
        var remoteSessions: [AgentSession] = []

        for (idx, item) in sidebarItems.enumerated() {
            if remoteSessions.count >= limit { break }

            let matchesLocal = localSessions.contains { local in
                AXSidebarNavigator.matchesTitle(candidate: item.title, target: local.title)
            }
            if matchesLocal { continue }

            // Use real live status and real relative timestamp parsed from the sidebar row.
            let status = item.statusHint ?? .done
            let resolvedDate: Date
            if status.isActive {
                resolvedDate = now.addingTimeInterval(Double(-idx))
            } else if let rel = item.relativeTimeText, let age = AXSidebarNavigator.parseRelativeAge(rel) {
                resolvedDate = now.addingTimeInterval(-age)
            } else if item.isPinned {
                resolvedDate = now.addingTimeInterval(Double(-3600 - idx * 300))
            } else {
                resolvedDate = now.addingTimeInterval(Double(-10800 - idx * 600))
            }
            let slug = AXSidebarNavigator.normalize(item.title)

            remoteSessions.append(AgentSession(
                id: "antigravity:remote:\(slug)",
                rawId: "remote:\(slug)",
                source: .antigravity,
                title: item.title,
                subtitle: nil,
                workspace: nil,
                status: status,
                detail: status == .running ? "远程运行中" : nil,
                isRemote: true,
                remoteHostLabel: item.remoteHostLabel ?? "Remote",
                updatedAt: resolvedDate,
                jumpTarget: .antigravityConversation(id: "remote:\(slug)", title: item.title, workspacePath: nil)
            ))
        }

        if !remoteSessions.isEmpty {
            cacheLock.lock()
            cachedRemoteSessions = remoteSessions
            cacheLock.unlock()
        }

        return remoteSessions
    }

    private func loadProjectNames() -> [String: String] {
        let projectsDir = configDir + "/projects"
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: projectsDir),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }

        var map: [String: String] = [:]
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = obj["id"] as? String,
                  let name = obj["name"] as? String,
                  !name.isEmpty,
                  !name.hasPrefix("swarm/") else {
                continue
            }
            map[id] = name
        }
        return map
    }

    public static func mapStatus(
        rawStatus: String,
        notFullyIdle: Bool,
        updatedAt: Date,
        now: Date
    ) -> SessionStatus {
        let upper = rawStatus.uppercased()
        if upper.contains("WAITING") || upper.contains("APPROVAL") || upper.contains("PERMISSION") || upper.contains("USER_INPUT") {
            return .waitingApproval
        }
        if upper.contains("ERROR") || upper.contains("FAILED") {
            return .error
        }
        if upper.contains("RUNNING") || notFullyIdle {
            return .running
        }
        if now.timeIntervalSince(updatedAt) < 7200 {
            return .done
        }
        return .idle
    }

    public static func parseTimestamp(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        let normalized = text.replacingOccurrences(of: " ", with: "T")

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: normalized) { return d }

        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]
        if let d = isoPlain.date(from: normalized) { return d }

        let fallback = DateFormatter()
        fallback.locale = Locale(identifier: "en_US_POSIX")
        fallback.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXXXX"
        if let d = fallback.date(from: normalized) { return d }

        fallback.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        return fallback.date(from: normalized)
    }

    private static func extractPrimaryWorkspacePath(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "[]" else { return nil }

        if let data = trimmed.data(using: .utf8),
           let uris = try? JSONSerialization.jsonObject(with: data) as? [String],
           let first = uris.first, !first.isEmpty {
            return stripFileScheme(first)
        }
        if trimmed.contains("file://") {
            let first = trimmed.components(separatedBy: ",").first ?? trimmed
            return stripFileScheme(first.trimmingCharacters(in: CharacterSet(charactersIn: " []\"")))
        }
        return nil
    }

    private static func stripFileScheme(_ uri: String) -> String {
        if let url = URL(string: uri), url.isFileURL {
            return url.path
        }
        return uri.replacingOccurrences(of: "file://", with: "")
    }
}
