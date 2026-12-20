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
    private let projects = LocalFileCache<(String, String)>()
    private let annotations = LocalFileCache<Annotation>()
    private let sideTranscripts = LocalFileCache<SideTranscript>()

    private struct Annotation {
        let archived: Bool
        let lastView: Date?
        let sides: [AntigravitySideQuestion]
    }

    public init(
        baseDir: String = NSHomeDirectory() + "/.gemini/antigravity",
        configDir: String = NSHomeDirectory() + "/.gemini/config"
    ) {
        self.baseDir = baseDir
        self.configDir = configDir
    }

    /// This adapter is deliberately file-only. The optional remote sidebar has
    /// its own queue and cadence, so a slow or unavailable UI cannot block it.
    public func fetchSessions(limit: Int = 15) -> [AgentSession] {
        guard limit > 0 else { return [] }
        let projectNames = loadProjectNames()
        var removed = Set<String>()
        let local = fetchLocalSessions(limit: limit, projectNames: projectNames, removed: &removed)
        let rows = attachSideChats(to: local, removed: removed).sorted(by: AgentSession.sortOrder)
        func withTranscript(_ session: AgentSession) -> AgentSession {
            var item = session
            let id = session.rawId
            if !id.contains("/"), !id.isEmpty, id != ".", id != ".." {
                let path = transcriptPathForSession(id)
                item.activitySource = .antigravity(URL(fileURLWithPath: path))
            }
            item.sideChats = session.sideChats.map(withTranscript)
            return item
        }
        let count = max(limit, rows.filter { $0.effectiveStatus.needsAttention }.count)
        return rows.enumerated().compactMap { index, row in
            index < count || !row.sideChats.isEmpty ? withTranscript(row) : nil
        }
    }

    private func fetchLocalSessions(limit: Int, projectNames: [String: String], removed: inout Set<String>) -> [AgentSession] {
        let dbPath = baseDir + "/conversation_summaries.db"
        guard let reader = SQLiteReader(path: dbPath) else { return [] }
        reader.query("SELECT conversation_id FROM conversation_summaries WHERE killed != 0") { stmt in
            if let id = SQLiteReader.string(stmt, 0) { removed.insert(id) }
        }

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

            guard let updatedAt = Self.parseTimestamp(modifiedStr) else { return }
            let workspacePath = Self.extractPrimaryWorkspacePath(from: workspaceUris)
            let projectName = projectNames[projectId]
            let workspaceName = projectName ?? workspacePath.map { URL(fileURLWithPath: $0).lastPathComponent }

            let titleSource = !rawTitle.isEmpty ? rawTitle : preview
            let title = AgentSession.cleanTitle(
                titleSource,
                fallback: workspaceName ?? ""
            )

            var status = Self.mapStatus(
                rawStatus: rawStatus,
                notFullyIdle: notFullyIdle,
                updatedAt: updatedAt,
                now: now
            )
            var detail: OrbText? = status == .running ? .running : nil

            if let childStatus = activeChildStatusByParent[id], childStatus < status {
                status = childStatus
                detail = childStatus == .waitingApproval ? .childWaiting : .childRunning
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
                jumpTarget: .antigravityConversation(
                    id: id, title: rawTitle.isEmpty ? title : rawTitle, workspacePath: workspacePath
                )
            ))
        }

        return sessions
    }

    /// Discovers Antigravity side chats ("by the way" / `side_question_cascade_ids`) from annotations/*.pbtxt,
    /// inspects their live transcript.jsonl + conversation WAL, and nests them underneath their parent session.
    private func attachSideChats(to parentSessions: [AgentSession], removed: Set<String>) -> [AgentSession] {
        let annotationsDir = baseDir + "/annotations"
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: annotationsDir),
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return parentSessions
        }

        var transcriptPaths = Set<String>()
        var parentsById = Dictionary(uniqueKeysWithValues: parentSessions.map { ($0.rawId, $0) })
        let now = Date()

        // Check metadata for all annotations so a side chat can revive an older parent.
        // Unchanged files reuse just their parsed fields, never the entire transcript.
        for url in urls where url.pathExtension == "pbtxt" {
            let parentId = url.deletingPathExtension().lastPathComponent
            guard !removed.contains(parentId) else { continue }
            guard let stamp = FileStamp(url.path),
                  let annotation = annotations.value(at: url.path, stamp: stamp, read: {
                      guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                      let archived = content.range(of: #"(?:^|\s)archived:\s*true\b"#, options: .regularExpression) != nil
                      let lastView = Self.firstRegexMatch(in: content, pattern: #"last_user_view_time:\s*\{\s*seconds:\s*(\d+)"#)
                          .flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
                      let sides = content.contains("side_question_cascade_ids")
                          ? Self.parseSideQuestions(fromPbtxt: content, parentId: parentId) : []
                      return Annotation(archived: archived, lastView: lastView, sides: sides)
                  }) else { continue }
            if annotation.archived {
                parentsById[parentId] = nil
                continue
            }
            if let lastView = annotation.lastView, let parent = parentsById[parentId],
               lastView >= parent.updatedAt {
                parentsById[parentId]?.canInferUnread = false
            }
            let mtime = stamp.modified
            let parsedSideChats = annotation.sides.filter { !removed.contains($0.id) }
            guard !parsedSideChats.isEmpty else { continue }
            let titles = Dictionary(grouping: parsedSideChats) { AXSidebarNavigator.normalize($0.title) }
            // A closed Side Question still belongs to its parent. The recent
            // filter, not the adapter, decides whether to hide an old idle row.
            var sideChats: [AgentSession] = []
            let existingParent = parentsById[parentId]
            let resolvedParentTitle: String
            if case let .antigravityConversation(_, title, _) = existingParent?.jumpTarget, !title.isEmpty {
                resolvedParentTitle = title
            } else {
                resolvedParentTitle = parsedSideChats.first?.parentTitle ?? ""
            }

            for side in parsedSideChats {
                let path = transcriptPathForSession(side.id)
                transcriptPaths.insert(path)
                let (status, detail, updatedAt) = inspectSideChatLiveState(
                    sideId: side.id, transcriptPath: path, fallbackDate: mtime, now: now
                )
                let sideTitle = AgentSession.cleanTitle(side.title, fallback: "")
                // With duplicate titles even a single open tab could be the
                // wrong chat. Only an exposed ID may address it automatically.
                let uniqueTitle = titles[AXSidebarNavigator.normalize(side.title)]?.count == 1

                sideChats.append(AgentSession(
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
                        sideTitle: uniqueTitle ? side.title : "",
                        workspacePath: existingParent?.workspace
                    ),
                    parentSessionId: "antigravity:\(parentId)"
                ))
            }

            guard !sideChats.isEmpty else { continue }
            sideChats.sort(by: AgentSession.sortOrder)

            if var parent = parentsById[parentId] {
                parent.sideChats = sideChats
                parentsById[parentId] = parent
            } else if let firstSide = parsedSideChats.first {
                // Preserve the parent of a saved side chat beyond the recent SQLite query.
                let parentTitle = AgentSession.cleanTitle(firstSide.parentTitle, fallback: "")
                let newestSideDate = sideChats.map(\.updatedAt).max() ?? mtime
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
                    jumpTarget: .antigravityConversation(id: parentId, title: firstSide.parentTitle, workspacePath: nil),
                    sideChats: sideChats
                )
            }
        }

        annotations.retain(paths: Set(urls.map(\.path)))
        sideTranscripts.retain(paths: transcriptPaths)
        // Some versions also index a side question as an independent top-level row.
        let nested = Set(parentsById.values.flatMap { $0.sideChats.map(\.rawId) })
        return parentsById.values.filter { !nested.contains($0.rawId) }
    }

    private func transcriptPathForSession(_ id: String) -> String {
        baseDir + "/brain/\(id)/.system_generated/logs/transcript.jsonl"
    }

    private func inspectSideChatLiveState(
        sideId: String,
        transcriptPath: String,
        fallbackDate: Date,
        now: Date
    ) -> (SessionStatus, OrbText?, Date) {
        let walPath = baseDir + "/conversations/\(sideId).db-wal"

        let transcript = FileStamp(transcriptPath)
        let transcriptMtime = transcript?.modified
        let walMtime = FileStamp(walPath)?.modified

        // Never trust conversations/<id>.db mtime — Antigravity periodically checkpoints/vacuums
        // old SQLite files, which would falsely stamp weeks-old side chats as "just now".
        // Always prefer the real `created_at` timestamp from the last JSONL step in transcript.jsonl.
        let information = transcript.flatMap { stamp in
            sideTranscripts.value(at: transcriptPath, stamp: stamp) {
                stamp.tail(of: transcriptPath).map(SideTranscript.init)
            }
        }
        let realUpdatedAt = information?.date ?? transcriptMtime ?? fallbackDate
        let inferredFromTranscript = information?.status(age: now.timeIntervalSince(realUpdatedAt))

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
                return (.running, inferredFromTranscript?.1 ?? .sideRunning, max(realUpdatedAt, walMtime))
            }
        }

        if let (status, detail) = inferredFromTranscript {
            return (status, detail, realUpdatedAt)
        }

        let age = now.timeIntervalSince(realUpdatedAt)
        return (age < 7200 ? .done : .idle, nil, realUpdatedAt)
    }

    /// Store only a timestamp and a signal. Unchanged history files are
    /// not reopened on each refresh, but running / waiting states still age.
    private struct SideTranscript {
        enum Signal { case approval, question, running, failed, input, tool, response, output }
        var date: Date?
        var signal: Signal?

        init(_ tail: String) {
            for line in tail.split(separator: "\n").suffix(12).reversed() {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                    continue
                }
                if signal == nil { signal = Self.classify(obj) }
                if let timestamp = obj["created_at"] as? String, let parsed = AntigravityAdapter.parseTimestamp(timestamp) {
                    date = parsed
                    break
                }
            }
        }

        private static func classify(_ step: [String: Any]) -> Signal {
            let status = (step["status"] as? String ?? "").uppercased()
            let source = (step["source"] as? String ?? "").uppercased()
            let type = (step["type"] as? String ?? "").uppercased()
            let tools = step["tool_calls"] as? [[String: Any]] ?? []
            if status.contains("WAITING") || status.contains("APPROVAL") || status.contains("PENDING_USER") {
                return .approval
            }
            if tools.contains(where: { ($0["name"] as? String)?.lowercased() == "ask_question" }) { return .question }
            if status.contains("RUNNING") || status.contains("IN_PROGRESS") || status.contains("GENERATING") { return .running }
            if status.contains("ERROR") || status.contains("FAILED") { return .failed }
            if source.contains("USER") || type == "USER_INPUT" { return .input }
            if type == "PLANNER_RESPONSE" { return tools.isEmpty ? .response : .tool }
            return .output
        }

        func status(age: TimeInterval) -> (SessionStatus, OrbText?)? {
            guard let signal else { return nil }
            switch signal {
            case .approval: return age < 7200 ? (.waitingApproval, .waitApproval) : (.idle, nil)
            case .question where age < 1800: return (.waitingApproval, .waitAnswer)
            case .running: return age < 600 ? (.running, .sideRunning) : (.idle, nil)
            case .failed: return (.error, .failed)
            case .input where age < 180: return (.running, .sideThinking)
            case .tool where age < 180: return (.running, .sideUsingTool)
            case .output where age < 90: return (.running, .sideThinking)
            default: return (age < 7200 ? .done : .idle, nil)
            }
        }
    }

    public static func extractLastTranscriptTimestamp(tailText: String) -> Date? {
        SideTranscript(tailText).date
    }

    public static func parseSideQuestions(fromPbtxt content: String, parentId: String) -> [AntigravitySideQuestion] {
        // Extract parent title
        var parentTitle = ""
        if let match = firstRegexMatch(in: content, pattern: #"(?:^|\s)title:\s*"((?:\\.|[^"\\])*)""#) {
            parentTitle = unescapePbtxtString(match)
        }

        // Extract all side_question_cascade_ids
        let ids = allRegexMatches(in: content, pattern: #"side_question_cascade_ids:\s*"([^"]+)""#)
        guard !ids.isEmpty else { return [] }

        // Extract side_question_titles:{key:"..." value:"..."}
        var titlesById: [String: String] = [:]
        let titlePattern = #"side_question_titles\s*:?\s*\{\s*key:\s*"([^"]+)"\s+value:\s*"((?:\\.|[^"\\])*)"\s*\}"#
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
        for id in ids {
            guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id != parentId,
                  !id.contains("/"), id != "..", id != ".", seen.insert(id).inserted else { continue }
            items.append(AntigravitySideQuestion(
                id: id,
                title: titlesById[id] ?? "",
                parentId: parentId,
                parentTitle: parentTitle
            ))
        }
        return items
    }

    public static func inferTranscriptStatus(tailText: String, fileAge: TimeInterval) -> (SessionStatus, OrbText?)? {
        SideTranscript(tailText).status(age: fileAge)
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
            guard let stamp = FileStamp(file.path),
                  let (id, name) = projects.value(at: file.path, stamp: stamp, read: {
                      guard let data = try? Data(contentsOf: file),
                            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                            let id = obj["id"] as? String, let name = obj["name"] as? String else { return nil }
                      return (id, name)
                  }), !name.isEmpty, !name.hasPrefix("swarm/") else { continue }
            map[id] = name
        }
        projects.retain(paths: Set(files.map(\.path)))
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

        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: normalized.contains("."))
        return try? format.parse(normalized)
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
