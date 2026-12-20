import Foundation
import XCTest
@testable import SessionOrb

final class ActivityTests: XCTestCase {
    private func item(_ id: String = "s") -> AgentSession {
        AgentSession(id: id, rawId: id, source: .codex, title: "Preview \(id)", status: .running,
                     updatedAt: Date(), jumpTarget: .codexThread(id: id, hostId: nil))
    }

    func testCodexCurrentTurnNewestStepsNoPrivateFields() {
        let lines = """
            {"payload":{"type":"agent_message","message":"previous turn"}}
            {"timestamp":"2026-12-20T03:10:00Z","payload":{"type":"task_started"}}
            {"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"private prompt"}]}}
            {"payload":{"type":"message","role":"assistant","phase":"analysis","content":[{"type":"output_text","text":"private deliberation"}]}}
            {"payload":{"type":"reasoning","summary_text":"private notes"}}
            {"payload":{"type":"item_completed","item":{"type":"Reasoning","raw_content":"private thinking"}}}
            {"payload":{"type":"item_completed","item":{"type":"AgentMessage","phase":"commentary","content":[{"type":"Text","text":"正在检查搜索界面"}]}}}
            {"payload":{"type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"正在检查搜索界面"}]}}
            {"payload":{"type":"item_completed","item":{"type":"CommandExecution","command":["zsh","-c","swift test --password=private"],"aggregated_output":"private output","status":"completed","exit_code":0},"completed_at_ms":1797736301000}}
            {"payload":{"type":"task_complete","last_agent_message":"测试通过。"}}
            {"partial":
            """
        let steps = ActivityParser.parse(Data(lines.utf8), source: .codex)
        XCTAssertEqual(steps.map(\.kind), [.start,.progress,.test,.reply])
        XCTAssertEqual(steps.map(\.text.chinese), ["开始处理本轮任务","正在检查搜索界面","运行测试","测试通过。"])
        XCTAssertNotNil(steps.first?.time)
        XCTAssertEqual(steps[2].time?.timeIntervalSince1970, 1797736301)
    }

    func testAntigravityOnlyActionsNeverThoughtsOrToolOutput() {
        let lines = """
            {"type":"USER_INPUT","source":"USER_EXPLICIT","content":"secret input"}
            {"type":"PLANNER_RESPONSE","source":"MODEL","thinking":"secret analysis","tool_calls":[{"name":"read_file","args":{"Path":"/tmp/secret/Panel.swift"}},{"name":"edit_file","args":{"Path":"/tmp/secret/UI.swift","Replacement":"secret replacement"}}]}
            {"type":"GENERIC","source":"MODEL","exit_code":0,"content":"secret output"}
            {"type":"PLANNER_RESPONSE","source":"MODEL","tool_calls":[{"name":"ask_question","args":{"question":"secret question"}}]}
            {"type":"SYSTEM_MESSAGE","source":"SYSTEM","content":"secret system"}
            """
        let steps = ActivityParser.parse(Data(lines.utf8), source: .antigravity)
        XCTAssertEqual(steps.map(\.kind), [.start,.read,.edit,.question])
        XCTAssertEqual(steps[1].text.chinese, "读取 Panel.swift")
        XCTAssertFalse(steps.contains { $0.text.chinese.contains("secret") || $0.text.english.contains("secret") })
    }

    func testCodexCoalescesToolLifecycleAndRecognizesDesktopActions() {
        let lines = """
            {"payload":{"type":"function_call","call_id":"cmd1","name":"exec_command","arguments":{"cmd":"swift test"}}}
            {"payload":{"type":"exec_command_begin","call_id":"cmd1","command":["swift test"]}}
            {"payload":{"type":"exec_command_end","call_id":"cmd1","command":["swift test"],"exit_code":1}}
            {"payload":{"type":"item_completed","item":{"type":"Extension","kind":"web.search","action":{"type":"search","query":"private query"}}}}
            {"payload":{"type":"function_call","call_id":"js1","name":"js","arguments":{"code":"private input"}}}
            {"payload":{"type":"item_completed","item":{"id":"js1","type":"McpToolCall","server":"cua_repl","tool":"js","arguments":{"title":"检查深色主题","code":"private code"},"result":"private result"}}}
            {"payload":{"type":"item_completed","item":{"id":"js2","type":"McpToolCall","server":"other","tool":"read_thread","arguments":{"title":"private data"}}}}
            """
        let steps = ActivityParser.parse(Data(lines.utf8), source: .codex)
        XCTAssertEqual(steps.map(\.text.chinese), ["命令未成功执行", "搜索网页", "检查深色主题", "查看会话记录"])
    }

    func testOpenDeepSeekTurnDoesNotReplayPreviousOutput() {
        let json = """
            {"record":{"rows":{"approvalState":{"val":{"turnOpen":true}},"turnOutline":{"val":{"turns":[{"response":"old answer"}]}},"todos":{"val":[{"content":"检查投影","status":"in_progress"}]}}}}
            """
        XCTAssertEqual(ActivityParser.projection(Data(json.utf8)).map(\.text.chinese), ["检查投影"])
    }

    func testDeepSeekZstdAndFallback() throws {
        let files = TestFiles()
        let projection = try files.write("""
            {"record":{"rows":{"title":{"val":"Test"},"turnOutline":{"val":{"turns":[{"prompt":"private","response":"已更新索引"}]}}}}}
            """, to: "storages/session_projcache/sessions/d1.json")
        let adapter = DeepSeekHarnessAdapter(dshRoot: files.root.path)
        let session = try XCTUnwrap(adapter.fetchSessions().first)
        let fallback = ActivityReader(zstd: nil).read(session)
        XCTAssertEqual(fallback.origin, .summary)
        XCTAssertEqual(fallback.steps.map(\.text.chinese), ["已更新索引"])
        XCTAssertEqual(projection.lastPathComponent, "d1.json")
        let log = """
            {"type":"turn/start","time":1797736301000,"data":{"turn":1}}
            {"type":"tool/call","time":1797736302000,"data":{"name":"read","arguments":{"file_path":"/tmp/Index.swift"}}}
            {"type":"assistant/message","time":1797736303000,"data":{"message":{"role":"assistant","content":[{"type":"reasoning","text":"private"},{"type":"text","text":"已验证索引。"}]}}}
            """
        let expected = ActivityParser.parse(Data(log.utf8), source: .deepseekHarness)
        XCTAssertEqual(expected.map(\.text.chinese), ["开始处理本轮任务","读取 Index.swift","已验证索引。"])
        guard let zstd = ActivityReader.installedZstd else { return }
        let plain = try files.write(log, to: "stream.jsonl")
        let compressed = try files.url("sessions/test/d1/session.v4.jsonl.zstd")
        let process = Process()
        process.executableURL = zstd
        process.arguments = ["-q", plain.path, "-o", compressed.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(ActivityReader().read(session), .init(origin: .transcript, steps: expected))
        try Data([0,1,2]).write(to: compressed)
        XCTAssertEqual(ActivityReader().read(session), fallback)
    }

    func testTailLimitCacheRefreshAndRemoteStatusOnly() throws {
        let files = TestFiles()
        var session = item()
        let reader = ActivityReader()
        let entries = (0...8).map { #"{"payload":{"type":"agent_message","message":"step \#($0)"}}"# }
        let text = String(repeating: "中", count: 200_000) + "\n" + entries.joined(separator: "\n")
        let file = try files.write(text, to: "log.jsonl")
        session.activitySource = .codex(file)
        let initial = reader.read(session)
        XCTAssertEqual(initial.steps.map(\.text.chinese), (4...8).map { "step \($0)" })
        XCTAssertEqual(reader.read(session), initial)
        try #"{"payload":{"type":"turn_aborted"}}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(reader.read(session).steps.map(\.kind), [.stopped])
        session.activitySource = nil
        session.isRemote = true
        XCTAssertEqual(reader.read(session), .init(origin: .status, steps: []))
    }

    func testNewTurnTakesOverUntilTheTranscriptCatchesUp() throws {
        let files = TestFiles()
        var row = item()
        let reader = ActivityReader()
        let log = try files.write("""
            {"timestamp":"2026-12-20T01:00:00Z","payload":{"type":"task_complete","last_agent_message":"Previous result"}}
            """, to: "rollout.jsonl")
        let at = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T01:05:00Z"))
        row.activitySource = .codex(log)
        row.status = .done
        XCTAssertEqual(reader.read(row).steps.last?.text.chinese, "Previous result")
        row.status = .running
        row.recentActivity = [ActivityStep(.start, "开始处理本轮任务", at)]
        XCTAssertEqual(reader.read(row), SessionActivity(origin: .status, steps: row.recentActivity))
        row.recentActivity = [.status(.running, at: at)]
        XCTAssertEqual(reader.read(row).steps.map(\.kind), [.progress])
        try files.write("""
            {"timestamp":"2026-12-20T01:05:01Z","payload":{"type":"task_started"}}
            {"timestamp":"2026-12-20T01:05:02Z","payload":{"type":"agent_message","phase":"commentary","message":"Checking layout"}}
            """, to: "rollout.jsonl")
        let current = reader.read(row)
        XCTAssertEqual(current.origin, .transcript)
        XCTAssertEqual(current.steps.last?.text.chinese, "Checking layout")
        row.status = .waitingApproval
        row.recentActivity.append(.status(.waitingApproval, at: at.addingTimeInterval(5)))
        XCTAssertEqual(reader.read(row).steps.map(\.kind), [.start, .progress, .question])
    }

    func testExcerptsRedactSensitivePatternsAndDiscardCodeBlocks() throws {
        let result = try XCTUnwrap(ActivityParser.excerpt("""
            **已处理** [说明](https://site.example/?key=test) token=secret1 password=secret2 /Users/private/Notes.md
            \u{60}\u{60}\u{60}swift
            secret3
            \u{60}\u{60}\u{60}
            """))
        XCTAssertTrue(result.contains("已处理 说明"))
        for word in ["secret", "private", "https:", "token=", "**"] { XCTAssertFalse(result.contains(word)) }
    }

    func testQuickHoverCancellationOnlyRendersLatestRow() {
        let hover = ActivityHover(delay: 30_000_000)
        let rendered = expectation(description: "second row displayed")
        let first = item("first")
        let second = item("second")
        hover.start(id: first.id, session: { XCTFail("scanned while pointer passed over"); return first },
                    render: { _, _ in XCTFail("stale preview") }, onEnd: {})
        hover.start(id: second.id, session: { second }, render: { shown, _ in
            XCTAssertEqual(shown.id, second.id)
            rendered.fulfill()
        }, onEnd: {})
        wait(for: [rendered], timeout: 2)
        hover.stop()
        XCTAssertNil(hover.id)
    }

    func testHoverRefreshesWhileStationaryThenClosesWhenRowDisappears() throws {
        let files = TestFiles()
        let log = try files.write(#"{"payload":{"type":"task_started"}}"#, to: "log.jsonl")
        var current: AgentSession? = item()
        current?.activitySource = .codex(log)
        let hover = ActivityHover(delay: 1_000_000, refreshInterval: 15_000_000)
        let closed = expectation(description: "disappearing session closes the panel")
        var received = [ActivityStep.Kind]()
        hover.start(id: "s", session: { current }, render: { session, activity in
            guard let kind = activity.steps.last?.kind else { return XCTFail("no step") }
            received.append(kind)
            switch received.count {
            case 1:
                do {
                    try #"{"payload":{"type":"task_complete"}}"#.write(to: log, atomically: true, encoding: .utf8)
                    current?.status = .done
                } catch { XCTFail(error.localizedDescription) }
            case 2:
                XCTAssertEqual(session.status, .done)
                current = nil
            default: XCTFail("stale view")
            }
        }, onEnd: { closed.fulfill() })
        wait(for: [closed], timeout: 2)
        hover.stop()
        XCTAssertEqual(received, [.start, .done])
    }

    func testCanDisablePreviewPersistentlyWithoutAffectingOtherPreferences() {
        let key = "SessionOrb.ActivityTests.\(UUID())"
        let defaults = UserDefaults(suiteName: key)!
        defer { defaults.removePersistentDomain(forName: key) }
        let first = SessionStore(userDefaults: defaults)
        XCTAssertTrue(first.showActivityOnHover)
        first.setAccessibilityEnabled(false)
        first.showActivityOnHover = false
        let restored = SessionStore(userDefaults: defaults)
        XCTAssertFalse(restored.showActivityOnHover)
        XCTAssertFalse(restored.useAccessibility)
        restored.showActivityOnHover = true
        XCTAssertFalse(restored.useAccessibility)
    }
}
