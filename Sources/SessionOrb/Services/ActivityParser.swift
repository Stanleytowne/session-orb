import Foundation

/// A small allowlist of user-visible events. No reasoning fields, prompts, raw
/// tool input, environment variables or terminal output are rendered.
enum ActivityParser {
    typealias Object = [String: Any]

    static func parse(_ data: Data, source: SessionSource) -> [ActivityStep] {
        var latest: [ActivityStep] = []
        var calls = Set<String>()
        // Most hovers only need the final few lines, even for very large transcripts.
        var remaining = data[...]
        while !remaining.isEmpty {
            let start = remaining.lastIndex(of: 10).map { $0 + 1 } ?? remaining.startIndex
            let line = remaining[start...]
            remaining = remaining[..<max(remaining.startIndex, start - 1)]
            guard !line.isEmpty else { continue }
            guard let event = try? JSONSerialization.jsonObject(with: line) as? Object else { continue }
            let entries: [ActivityStep]
            switch source {
            case .codex: entries = codex(event, calls: &calls)
            case .antigravity: entries = antigravity(event)
            case .deepseekHarness: entries = deepSeek(event)
            case .custom: return []
            }
            for entry in entries.reversed() where latest.last?.text != entry.text {
                latest.append(entry)
                if latest.count == SessionActivity.limit || entry.kind == .start { return latest.reversed() }
            }
        }
        return latest.reversed()
    }

    private static func codex(_ event: Object, calls: inout Set<String>) -> [ActivityStep] {
        guard let payload = event["payload"] as? Object else { return [] }
        let date = timestamp(event["timestamp"])
        let type = payload["type"] as? String
        switch type {
        case "turn_started", "task_started", "user_message":
            return [ActivityStep(.start, "开始处理本轮任务", date)]
        case "turn_aborted", "task_aborted":
            return [ActivityStep(.stopped, "已停止本轮任务", date)]
        case "task_complete", "turn_complete":
            if let text = excerpt(payload["last_agent_message"]) { return [ActivityStep(.reply, text, date)] }
            return [ActivityStep(.done, "本轮任务已完成", date)]
        case "agent_message":
            return message(payload, date: date)
        case "message" where payload["role"] as? String == "assistant":
            return message(payload, date: date)
        case "item_completed":
            guard let item = payload["item"] as? Object else { return [] }
            let at = timestamp(payload["completed_at_ms"]) ?? date
            switch item["type"] as? String {
            case "AgentMessage": return message(item, date: at)
            case "CommandExecution":
                if let id = item["id"] as? String { calls.insert(id) }
                let command = (item["command"] as? [String])?.last ?? item["command"] as? String ?? ""
                let failed = item["status"] as? String == "failed" || (item["exit_code"] as? Int ?? 0) != 0
                if failed { return [ActivityStep(.error, "命令未成功执行", at)] }
                if let parsed = (item["parsed_cmd"] as? [Object])?.first, parsed["type"] as? String == "read" {
                    return [file(.read, path: parsed["path"] ?? parsed["name"], at: at)]
                }
                return [shell(command, date: at)]
            case "FileChange": return [ActivityStep(.edit, "修改项目文件", at)]
            case "ImageView": return [ActivityStep(.read, "查看图片", at)]
            case "WebSearch": return [ActivityStep(.search, "搜索网页", at)]
            case "Extension" where item["kind"] as? String == "web.search":
                switch (item["action"] as? Object)?["type"] as? String {
                case "openPage": return [ActivityStep(.read, "查阅网页", at)]
                case "findInPage": return [ActivityStep(.search, "在网页中查找", at)]
                case "search": return [ActivityStep(.search, "搜索网页", at)]
                default: return []
                }
            case "McpToolCall":
                if let id = item["id"] as? String { calls.insert(id) }
                if item["status"] as? String == "failed" { return [ActivityStep(.error, "工具返回错误", at)] }
                if item["server"] as? String == "cua_repl" {
                    let title = excerpt(arguments(item["arguments"])["title"])
                    return [ActivityStep(.tool, title ?? "操作应用界面", at)]
                }
                return [tool(item["tool"] as? String ?? "", args: [:], date: at)]
            default: return []
            }
        case "function_call", "custom_tool_call":
            if let id = payload["call_id"] as? String, calls.contains(id) { return [] }
            let name = payload["name"] as? String ?? ""
            // The generic exec wrapper contains program text, not a displayable action.
            if name == "exec" { return [] }
            return [tool(name, args: arguments(payload["arguments"]), date: date)]
        case "exec_command_begin", "exec_command_end":
            if let id = payload["call_id"] as? String, !calls.insert(id).inserted { return [] }
            if let code = payload["exit_code"] as? Int, code != 0 {
                return [ActivityStep(.error, "命令未成功执行", date)]
            }
            let command = (payload["command"] as? [String])?.last ?? payload["command"] as? String ?? ""
            return [shell(command, date: date)]
        case "request_user_input", "elicitation_request", "exec_approval_request", "apply_patch_approval_request":
            return [ActivityStep(.question, "等待你的确认", date)]
        case "error":
            return [ActivityStep(.error, "执行出错", date)]
        default: return []
        }
    }

    private static func message(_ payload: Object, date: Date?) -> [ActivityStep] {
        let phase = payload["phase"] as? String
        if let phase, !["commentary", "final", "final_answer"].contains(phase) { return [] }
        let part = (payload["content"] as? [Object])?.first {
            ["text", "output_text"].contains(($0["type"] as? String ?? "").lowercased())
        }
        guard let text = excerpt(part?["text"] ?? payload["message"]) else { return [] }
        return [ActivityStep(phase == "commentary" ? .progress : .reply, text, date)]
    }

    private static func antigravity(_ event: Object) -> [ActivityStep] {
        let date = timestamp(event["created_at"])
        if event["type"] as? String == "USER_INPUT" {
            return [ActivityStep(.start, "开始处理本轮任务", date)]
        }
        if event["type"] as? String == "ERROR_MESSAGE" || event["status"] as? String == "FAILED" {
            return [ActivityStep(.error, "执行出错", date)]
        }
        guard event["source"] as? String == "MODEL" else { return [] }
        if (event["exit_code"] as? Int ?? 0) != 0 {
            return [ActivityStep(.error, "工具返回错误", date)]
        }
        guard event["type"] as? String == "PLANNER_RESPONSE" else { return [] }
        let calls = event["tool_calls"] as? [Object] ?? []
        if calls.isEmpty, let content = excerpt(event["content"]) {
            return [ActivityStep(.reply, content, date)]
        }
        return calls.suffix(SessionActivity.limit).map {
            tool($0["name"] as? String ?? "", args: arguments($0["args"]), date: date)
        }
    }

    private static func deepSeek(_ event: Object) -> [ActivityStep] {
        let date = timestamp(event["time"])
        guard let data = event["data"] as? Object else { return [] }
        switch event["type"] as? String {
        case "turn/start": return [ActivityStep(.start, "开始处理本轮任务", date)]
        case "tool/call":
            return [tool(data["name"] as? String ?? "", args: arguments(data["arguments"]), date: date)]
        case "tool/result":
            if let message = data["message"] as? Object, message["isError"] as? Bool == true {
                return [ActivityStep(.error, "工具返回错误", date)]
            }
        case "assistant/message":
            if let message = data["message"] as? Object, message["role"] as? String == "assistant",
               let parts = message["content"] as? [Object],
               let text = excerpt(parts.first { $0["type"] as? String == "text" }?["text"]) {
                return [ActivityStep(.reply, text, date)]
            }
        case "turn/end":
            let reason = (data["reason"] as? Object)?["kind"] as? String
            if reason == "aborted" { return [ActivityStep(.stopped, "已停止本轮任务", date)] }
            if reason == "error" { return [ActivityStep(.error, "执行出错", date)] }
        default: break
        }
        return []
    }

    static func projection(_ data: Data) -> [ActivityStep] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              let record = root["record"] as? Object, let rows = record["rows"] as? Object else { return [] }
        func value(_ key: String) -> Any? { (rows[key] as? Object)?["val"] }
        let outline = value("turnOutline") as? Object
        let last = (outline?["turns"] as? [Object])?.last
        let time = timestamp((value("timeContext") as? Object)?["lastMessageTime"])
        var result = [ActivityStep]()
        for todo in value("todos") as? [Object] ?? [] {
            guard let title = excerpt(todo["content"]) else { continue }
            switch todo["status"] as? String {
            case "completed": result.append(ActivityStep(.done, title))
            case "in_progress": result.append(ActivityStep(.progress, title))
            default: continue
            }
        }
        let active = DeepSeekHarnessAdapter.inferStatus(rows: rows, updatedAt: .distantPast, now: Date()).0
        if !active.isActive, let text = excerpt(last?["response"]) {
            result.append(ActivityStep(.reply, text, time))
        }
        return Array(result.suffix(SessionActivity.limit))
    }

    private static func timestamp(_ value: Any?) -> Date? {
        if let iso = value as? String { return AntigravityAdapter.parseTimestamp(iso) }
        guard let number = value as? Double, number > 0, number.isFinite else { return nil }
        return Date(timeIntervalSince1970: number > 1e12 ? number / 1000 : number)
    }

    private static func arguments(_ raw: Any?) -> Object {
        if let obj = raw as? Object { return obj }
        guard let text = raw as? String, text.utf8.count < 32_768 else { return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object) ?? [:]
    }

    private static func tool(_ name: String, args: Object, date: Date?) -> ActivityStep {
        switch name.lowercased() {
        case "run_command", "exec_command", "shell", "shell_command", "bash":
            let command = args["CommandLine"] ?? args["cmd"] ?? args["command"] ?? args["command_line"]
            return shell(command as? String ?? "", date: date)
        case "read_file", "read", "view_file":
            return file(.read, path: args["Path"] ?? args["file_path"] ?? args["path"], at: date)
        case "edit_file", "write_file", "apply_patch", "edit", "write", "replace_file_content":
            return file(.edit, path: args["Path"] ?? args["file_path"] ?? args["path"], at: date)
        case "search_web", "web_search", "advanced_search", "multi_search", "web.run":
            return ActivityStep(.search, "搜索网页", date)
        case "web_fetch", "open_url": return ActivityStep(.read, "查阅网页", date)
        case "search", "grep", "grep_search", "find_by_name": return ActivityStep(.search, "搜索项目文件", date)
        case "list_dir", "list_directory": return ActivityStep(.read, "查看目录", date)
        case "update_steps", "update_plan", "manage_task", "update_focus", "todowrite":
            return ActivityStep(.progress, "更新任务进度", date)
        case "invoke_subagent", "spawn_agent": return ActivityStep(.tool, "启动子任务", date)
        case "request_user_input", "request_user_input_async", "ask_question": return ActivityStep(.question, "等待你回答", date)
        case "view_image": return ActivityStep(.read, "查看图片", date)
        case "read_thread": return ActivityStep(.read, "查看会话记录", date)
        case "list_threads": return ActivityStep(.search, "查找相关会话", date)
        case "office_render": return ActivityStep(.tool, "渲染文档预览", date)
        case "webview_browser": return ActivityStep(.tool, "操作浏览器", date)
        default:
            if name.contains("browser") { return ActivityStep(.tool, "操作浏览器", date) }
            return ActivityStep(.tool, "调用工具", date)
        }
    }

    /// Classify the command without echoing shell input or arguments.
    private static func shell(_ command: String, date: Date?) -> ActivityStep {
        let command = String(command.prefix(2048)).lowercased()
        let categories: [(String, ActivityStep.Kind, String)] = [
            (#"\b(swift test|pytest|xcodebuild test|cargo test|go test|npm (run )?test|pnpm test|yarn test|vitest|jest)\b"#,
             .test, "运行测试"),
            (#"\b(swift build|xcodebuild|cargo build|go build|npm run build|pnpm build|make|build_app\.sh)\b"#, .tool, "构建项目"),
            (#"\bgit (status|diff|log|show)\b"#, .read, "检查 Git 变更"),
            (#"\bgit commit\b"#, .edit, "提交本地更改"),
            (#"\b(apply_patch|sed -i)\b"#, .edit, "修改项目文件"),
            (#"\b(rg|grep|find)\b"#, .search, "搜索项目文件"),
            (#"\b(ls|tree|pwd)\b"#, .read, "查看项目目录"),
            (#"\b(cat|head|tail|sed)\b"#, .read, "查看文件内容"),
            (#"\b(python3?|node|ruby|swift)\b"#, .tool, "运行脚本")
        ]
        for (pattern, kind, label) in categories where command.range(of: pattern, options: .regularExpression) != nil {
            return ActivityStep(kind, label, date)
        }
        return ActivityStep(.tool, "运行命令", date)
    }

    private static func file(_ kind: ActivityStep.Kind, path: Any?, at date: Date?) -> ActivityStep {
        let action = kind == .read ? "读取" : "修改"
        guard let path = path as? String, let basename = path.split(separator: "/").last,
              basename.count <= 64, !basename.hasPrefix("."),
              basename.range(of: #"^[\p{L}\p{N}_. -]+$"#, options: .regularExpression) != nil else {
            return ActivityStep(kind, action + "项目文件", date)
        }
        return ActivityStep(kind, action + " " + basename, date)
    }

    /// Only short visible prose, with common secrets, links and Markdown noise removed.
    static func excerpt(_ raw: Any?) -> String? {
        guard let raw = raw as? String else { return nil }
        let prefix = String(raw.prefix(1024)).components(separatedBy: "\u{60}\u{60}\u{60}")[0]
        var text = prefix.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        for pattern in [#"(?i)\b(?:api[_-]?key|access[_-]?token|token|password|secret|authorization)\s*[:=]\s*["']?(?:bearer\s+)?[^\s,，;；]+"#,
                        #"(?i)\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-)[a-z0-9_-]{6,}"#,
                        #"https?://\S+|/(?:Users|home|private|var|tmp)/\S+"#] {
            text = text.replacingOccurrences(of: pattern, with: "…", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "\u{60}", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "# •－"))
        guard !text.isEmpty else { return nil }
        return text.count > 82 ? String(text.prefix(81)) + "…" : text
    }
}
