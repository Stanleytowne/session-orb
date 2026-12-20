import Foundation
import XCTest
@testable import SessionOrb

final class LocalizationTests: XCTestCase {
    func testLanguageChoiceResolvesSystemPreferencesAndExplicitOverrides() {
        XCTAssertEqual(LanguageChoice.system.resolved(preferredLanguages: ["zh-Hans-CN", "en-US"]), .chinese)
        XCTAssertEqual(LanguageChoice.system.resolved(preferredLanguages: ["zh_Hant_TW"]), .chinese)
        XCTAssertEqual(LanguageChoice.system.resolved(preferredLanguages: ["de", "en-GB", "zh-Hans"]), .english)
        XCTAssertEqual(LanguageChoice.system.resolved(preferredLanguages: ["es"]), .english)
        XCTAssertEqual(LanguageChoice.system.resolved(preferredLanguages: []), .english)
        XCTAssertEqual(LanguageChoice.chinese.resolved(preferredLanguages: ["en"]), .chinese)
        XCTAssertEqual(LanguageChoice.english.resolved(preferredLanguages: ["zh"]), .english)
        XCTAssertEqual(LanguageChoice.allCases.map { $0.name(in: .english) }, ["System Default", "简体中文", "English"])
        XCTAssertEqual(LanguageChoice.allCases.map { $0.name(in: .chinese) }, ["跟随系统", "简体中文", "English"])
    }

    func testLanguageSwitchPersistsAndDoesNotChangeSessionState() {
        let key = "SessionOrbTests.\(UUID())"
        let preferences = UserDefaults(suiteName: key)!
        defer { preferences.removePersistentDomain(forName: key) }
        preferences.set("unsupported-id", forKey: "SessionOrb.language")
        let store = SessionStore(userDefaults: preferences)
        XCTAssertEqual(store.languageChoice, .system)
        store.selectedFilter = .codex
        store.showActivityOnHover = false
        store.setAccessibilityEnabled(false)
        let original = [row("a", .waitingApproval), row("b", .unread), row("c", .running)]
        store.receiveLocalSessions(original)
        let sessions = store.filteredSessions
        store.languageChoice = .english
        XCTAssertEqual(store.language, .english)
        XCTAssertEqual(store.activeSummaryText, "1 waiting · 1 running · 1 unread")
        XCTAssertEqual(store.filteredSessions, sessions)
        XCTAssertEqual(store.selectedFilter, .codex)
        XCTAssertFalse(store.showActivityOnHover)
        XCTAssertFalse(store.useAccessibility)
        let restored = SessionStore(userDefaults: preferences)
        XCTAssertEqual(restored.languageChoice, .english)
        XCTAssertEqual(restored.language, .english)
        store.languageChoice = .chinese
        XCTAssertEqual(store.activeSummaryText, "1 待确认 · 1 运行中 · 1 待查收")
        XCTAssertEqual(store.filteredSessions, sessions)
        XCTAssertEqual(SessionStore(userDefaults: preferences).language, .chinese)
        store.languageChoice = .system
        XCTAssertEqual(SessionStore(userDefaults: preferences).languageChoice, .system)
    }

    func testTranslatedLabelsAndTimestamps() {
        let session = row("demo", .running)
        let statuses: [SessionStatus] = [.waitingApproval, .running, .unread, .error, .done, .idle]
        XCTAssertEqual(statuses.map { $0.label.english }, ["Waiting", "Running", "Unread", "Error", "Done", "Idle"])
        XCTAssertEqual(statuses.map { $0.label.chinese }, ["待确认", "运行中", "待查收", "出错", "已完成", "空闲"])
        XCTAssertEqual(SessionFilter.allCases.map { $0.title(in: .english) }, ["Recent", "Active", "Codex", "Antigravity", "DSH"])
        for (seconds, en, zh) in [(0, "Just now", "刚刚"), (120, "2m ago", "2分钟前"),
                                  (3600, "1h ago", "1小时前"), (86400, "1d ago", "1天前")] {
            let now = session.updatedAt.addingTimeInterval(Double(seconds))
            XCTAssertEqual(session.relativeTime(at: now, in: .english), en)
            XCTAssertEqual(session.relativeTime(at: now, in: .chinese), zh)
        }
    }

    func testCachedActivityAndClientContentRemainSeparate() {
        let transcript = """
        {"payload":{"type":"turn_started"}}
        {"payload":{"type":"function_call","name":"read_file","arguments":{"path":"src/示例.swift"}}}
        {"payload":{"type":"function_call","name":"exec_command","arguments":{"cmd":"swift test"}}}
        {"payload":{"type":"agent_message","message":"运行测试"}}
        {"payload":{"type":"exec_approval_request"}}
        """
        let steps = ActivityParser.parse(Data(transcript.utf8), source: .codex)
        XCTAssertEqual(steps.map(\.text.english),
                       ["Started a new turn", "Read 示例.swift", "Run tests", "运行测试", "Waiting for your approval"])
        XCTAssertEqual(steps.map(\.text.chinese),
                       ["开始处理本轮任务", "读取 示例.swift", "运行测试", "运行测试", "等待你的确认"])
        var session = row("title", .waitingApproval)
        session.title = "Codex 会话"
        XCTAssertEqual(session.displayTitle(in: .english), "Codex 会话")
        session.title = ""
        XCTAssertEqual(session.displayTitle(in: .english), "Codex session")
        session.parentSessionId = "parent"
        XCTAssertEqual(session.displayTitle(in: .chinese), "子会话")
        XCTAssertEqual(session.displayTitle(in: .english), "Side chat")
    }

    func testHookLabelsSwitchLanguagesWithoutReplayingEvents() throws {
        var events = SessionEvents()
        let payload = """
        {"source":"antigravity","sessionId":"demo","status":"running","hookEvent":"PreToolUse","toolName":"read_file"}
        """
        let hook = try JSONDecoder().decode(WebhookEventPayload.self, from: Data(payload.utf8))
        XCTAssertTrue(events.receive(hook))
        let item = try XCTUnwrap(events.merge([]).first)
        XCTAssertEqual(item.detail?.english, "Run read_file")
        XCTAssertEqual(item.detail?.chinese, "执行 read_file")
        XCTAssertEqual(item.displayTitle(in: .english), "Antigravity session")
        XCTAssertEqual(item.recentActivity.last?.text, item.detail)
        let custom = """
        {"source":"custom","sessionId":"demo","status":"running","detail":"运行测试","hookEvent":"PreInvocation"}
        """
        let event = try JSONDecoder().decode(WebhookEventPayload.self, from: Data(custom.utf8))
        XCTAssertEqual(event.displayDetail?.english, "运行测试")
        XCTAssertEqual(ActivityStep.status(.done, at: Date()).text.english, "Done")
    }

    private func row(_ id: String, _ status: SessionStatus) -> AgentSession {
        AgentSession(id: id, rawId: id, source: .codex, title: id, status: status, updatedAt: Date(),
                     jumpTarget: .codexThread(id: id, hostId: nil))
    }
}
