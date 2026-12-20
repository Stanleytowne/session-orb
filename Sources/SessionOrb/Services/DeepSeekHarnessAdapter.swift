import Foundation

public final class DeepSeekHarnessAdapter: SessionAdapter {
    public let source: SessionSource = .deepseekHarness
    private let dshRoot: String
    private let sessionsCache = LocalFileCache<AgentSession>()
    private let archiveCache = LocalFileCache<Set<String>>()

    public init(dshRoot: String = NSHomeDirectory() + "/.dsh") {
        self.dshRoot = dshRoot
    }

    public func fetchSessions(limit: Int = 15) -> [AgentSession] {
        guard limit > 0 else { return [] }
        let cacheDir = dshRoot + "/storages/session_projcache/sessions"
        let fm = FileManager.default
        guard let fileURLs = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: cacheDir),
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let archivedIds = loadArchivedSessionIds()

        // Sort files by mtime descending and only parse the most recent candidates
        let sortedURLs = fileURLs
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> (URL, Date)? in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                let mtime = values?.contentModificationDate ?? .distantPast
                return (url, mtime)
            }
            .sorted { $0.1 > $1.1 }

        var sessions: [AgentSession] = []
        var retained = Set<String>()
        let now = Date()

        for (url, _) in sortedURLs {
            if sessions.count >= limit { break }
            let sessionId = url.deletingPathExtension().lastPathComponent
            if archivedIds.contains(sessionId) { continue }

            guard let stamp = FileStamp(url.path),
                  var session = sessionsCache.value(at: url.path, stamp: stamp, read: {
                      parseSessionFile(url: url, sessionId: sessionId, mtime: stamp.modified, now: now)
                  }) else { continue }
            retained.insert(url.path)
            // Recency keeps advancing even when a projection has not changed.
            if session.status == .done || session.status == .idle {
                session.status = now.timeIntervalSince(session.updatedAt) < 7200 ? .done : .idle
            }
            sessions.append(session)
        }
        sessionsCache.retain(paths: retained)
        return sessions
    }

    private func loadArchivedSessionIds() -> Set<String> {
        let workspacePath = dshRoot + "/storages/workspace.json"
        guard let stamp = FileStamp(workspacePath) else { return [] }
        return archiveCache.value(at: workspacePath, stamp: stamp) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: workspacePath)),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let global = root["global"] as? [String: Any] else { return nil }
            return Set(global["archivedSessionIds"] as? [String] ?? [])
        } ?? []
    }

    public func parseSessionFile(
        url: URL,
        sessionId: String,
        mtime: Date,
        now: Date
    ) -> AgentSession? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let record = json["record"] as? [String: Any],
              let rows = record["rows"] as? [String: Any] else {
            return nil
        }

        // Skip blank sessions
        if let metaRow = rows["sessionListMetadata"] as? [String: Any],
           let metaVal = metaRow["val"] as? [String: Any],
           let isBlank = metaVal["blank"] as? Bool, isBlank {
            return nil
        }

        let identity = record["identity"] as? [String: Any]
        let cwdFromRow = (rows["workingDirectory"] as? [String: Any])?["val"] as? String
        let cwd = cwdFromRow ?? (identity?["cwd"] as? String)
        let workspaceName = cwd.map { URL(fileURLWithPath: $0).lastPathComponent }

        // Title extraction
        let titleVal = (rows["title"] as? [String: Any])?["val"] as? String
        let snapshotTitle = ((rows["titleSnapshot"] as? [String: Any])?["val"] as? [String: Any])?["title"] as? String
        let title = AgentSession.cleanTitle(
            titleVal ?? snapshotTitle ?? "",
            fallback: workspaceName?.isEmpty == false ? workspaceName! : "DSH 会话"
        )

        // Timestamp extraction
        var updatedAt = mtime
        if let metaVal = (rows["sessionListMetadata"] as? [String: Any])?["val"] as? [String: Any],
           let lastPromptMs = metaVal["lastPromptAt"] as? Double {
            let promptDate = Date(timeIntervalSince1970: lastPromptMs / 1000.0)
            if promptDate > updatedAt { updatedAt = promptDate }
        }

        // Status detection from DSH native projection rows
        let (status, detail) = Self.inferStatus(rows: rows, updatedAt: updatedAt, now: now)

        // Remote host check
        let hostVal = (rows["workingDirectoryHost"] as? [String: Any])?["val"] as? [String: Any]
        let isRemote = (hostVal?["kind"] as? String).map { $0 != "local" } ?? false
        let remoteLabel = hostVal?["label"] as? String ?? hostVal?["host"] as? String

        var session = AgentSession(
            id: source.sessionID(sessionId),
            rawId: sessionId,
            source: .deepseekHarness,
            title: title,
            subtitle: workspaceName == "default-workspace" ? "默认工作区" : workspaceName,
            workspace: cwd,
            status: status,
            detail: detail,
            isRemote: isRemote,
            remoteHostLabel: remoteLabel,
            updatedAt: updatedAt,
            jumpTarget: .deepseekHarnessSession(id: sessionId, title: title, workspacePath: cwd)
        )
        session.activitySource = .deepSeek(projection: url, sessions: URL(fileURLWithPath: dshRoot + "/sessions"))
        return session
    }

    public static func inferStatus(
        rows: [String: Any],
        updatedAt: Date,
        now: Date
    ) -> (SessionStatus, String?) {
        // 1. Active user questions (highest priority)
        if let qRow = rows["userQuestions"] as? [String: Any],
           let qVal = qRow["val"] as? [String: Any],
           let questions = qVal["questions"] as? [String: Any],
           let active = questions["active"] as? [Any],
           !active.isEmpty {
            return (.waitingApproval, "等待你的回答")
        }

        // 2. Pending tool approval
        if let approvalRow = rows["approvalState"] as? [String: Any],
           let approvalVal = approvalRow["val"] as? [String: Any] {
            if let pending = approvalVal["pending"] as? [Any], !pending.isEmpty {
                return (.waitingApproval, "请求工具权限")
            }
            if let pendingDict = approvalVal["pending"] as? [String: Any], !pendingDict.isEmpty {
                return (.waitingApproval, "请求工具权限")
            }
            if let awaiting = approvalVal["awaitingApproval"] as? Bool, awaiting {
                return (.waitingApproval, "请求工具权限")
            }
            if let turnOpen = approvalVal["turnOpen"] as? Bool, turnOpen {
                return (.running, "运行中")
            }
        }

        // 3. Open turn boundary or pending claimed inbox turn
        if let tbRow = rows["turnBoundary"] as? [String: Any],
           let tbVal = tbRow["val"] as? [String: Any],
           let openSeq = tbVal["openTurnStartSeq"], !(openSeq is NSNull) {
            return (.running, "执行中")
        }

        if let inboxRow = rows["inbox"] as? [String: Any],
           let inboxVal = inboxRow["val"] as? [String: Any],
           let claim = inboxVal["claim"] as? [String: Any],
           let pending = claim["pending"] as? [Any], !pending.isEmpty {
            return (.running, "执行中")
        }

        if now.timeIntervalSince(updatedAt) < 7200 {
            return (.done, nil)
        }
        return (.idle, nil)
    }
}
