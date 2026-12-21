import Foundation

extension WebhookEventPayload {
    var sessionSource: SessionSource {
        switch source.lowercased() {
        case "codex": return .codex
        case "antigravity", "agy": return .antigravity
        case "dsh", "deepseek", "deepseek-harness", "deepseek_harness", "deepseekharness": return .deepseekHarness
        default: return .custom
        }
    }

    /// Custom webhook text stays literal, even if it looks like one of our labels.
    var displayDetail: OrbText? {
        if let value = ActivityParser.excerpt(detail) { return OrbText(verbatim: value) }
        guard sessionSource == .antigravity else { return nil }
        switch hookEvent {
        case "SessionStart": return .sessionStart
        case "PreInvocation": return .thinking
        case "PreToolUse":
            if toolName == "ask_question" { return .waitAnswer }
            if let tool = ActivityParser.excerpt(toolName) { return .runTool(tool) }
            return .usingTool
        case "PostToolUse": return .processing
        case "Stop": return status.lowercased() == "error" ? .failed : .done
        default: return nil
        }
    }

    var isValid: Bool {
        !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && sessionId.utf8.count <= 512
            && SessionStatus(rawValue: status.lowercased()) != nil
            && (timestamp?.isFinite ?? true)
    }
}

/// Merges a short-lived hook event into the matching row, including nested side chats.
struct SessionEvents {
    private struct Event {
        let payload: WebhookEventPayload
        let status: SessionStatus
        let detail: OrbText?
        let date: Date
        let steps: [ActivityStep]
    }

    private var events: [String: Event] = [:]
    private static let lifetime: TimeInterval = 900

    @discardableResult
    mutating func receive(_ payload: WebhookEventPayload, now: Date = Date()) -> Bool {
        guard payload.isValid, let status = SessionStatus(rawValue: payload.status.lowercased()) else { return false }
        let key = payload.sessionSource.sessionID(payload.sessionId)
        let date = payload.timestamp.map { Date(timeIntervalSince1970: $0) } ?? now
        guard now.timeIntervalSince(date) < Self.lifetime, date.timeIntervalSince(now) <= 60,
              date >= (events[key]?.date ?? .distantPast) else { return false }
        let previous = events[key]
        var steps = previous?.steps ?? []
        if previous?.status.isActive == false && status.isActive { steps.removeAll() }
        let detail = payload.displayDetail
        let step = ActivityStep.status(status, at: date, detail: detail)
        if steps.last?.text != step.text { steps.append(step) }
        events[key] = Event(payload: payload, status: status, detail: detail, date: date,
                            steps: Array(steps.suffix(SessionActivity.limit)))
        return true
    }

    mutating func merge(_ input: [AgentSession], now: Date = Date()) -> [AgentSession] {
        events = events.filter { now.timeIntervalSince($0.value.date) < Self.lifetime }
        guard !events.isEmpty else { return input }
        var unmatched = events

        func apply(_ row: AgentSession) -> AgentSession {
            var updated = row
            updated.sideChats = row.sideChats.map(apply)
            let key = row.source.sessionID(row.rawId)
            guard let event = unmatched.removeValue(forKey: key),
                  event.date >= row.updatedAt.addingTimeInterval(-1) else { return updated }
            updated.status = event.status
            updated.updatedAt = max(row.updatedAt, event.date)
            updated.detail = event.detail
            updated.recentActivity = event.steps
            if let title = event.payload.title, row.title.isEmpty {
                updated.title = AgentSession.cleanTitle(title, fallback: row.title)
            }
            return updated
        }

        var rows = input.map(apply)
        for (key, event) in unmatched {
            let payload = event.payload
            let source = payload.sessionSource
            let workspace = payload.workspace.map { URL(fileURLWithPath: $0).lastPathComponent }
            let title = AgentSession.cleanTitle(payload.title ?? "", fallback: workspace ?? "")
            let remote = payload.hostId.map { !$0.isEmpty && $0 != "local" } ?? false
            let target: JumpTarget
            switch source {
            case .codex:
                target = .codexThread(id: payload.sessionId, hostId: payload.hostId)
            case .antigravity:
                target = .antigravityConversation(id: payload.sessionId, title: title, workspacePath: payload.workspace)
            case .deepseekHarness:
                target = .deepseekHarnessSession(id: payload.sessionId, title: title, workspacePath: payload.workspace)
            case .custom:
                if payload.source.lowercased() == "claude" {
                    let prefix = "claude-"
                    let raw = payload.sessionId
                    let id = raw.hasPrefix(prefix) ? UUID(uuidString: String(raw.dropFirst(prefix.count))) : nil
                    target = .claudeSession(remote ? nil : id)
                } else {
                    target = .bundleIdentifier("com.apple.Terminal", windowHint: workspace)
                }
            }
            var session = AgentSession(
                id: key, rawId: payload.sessionId, source: source, title: title,
                subtitle: workspace, workspace: payload.workspace, status: event.status,
                detail: event.detail,
                isRemote: remote || payload.sessionId.hasPrefix("rc~"),
                remoteHostLabel: remote ? payload.hostId : nil, updatedAt: event.date, jumpTarget: target
            )
            session.recentActivity = event.steps
            rows.append(session)
        }
        return rows
    }
}
