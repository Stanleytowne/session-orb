import Foundation
import XCTest
@testable import SessionOrb

final class SessionEventsTests: XCTestCase {
    let now = Date()
    private func row(_ id: String, source: SessionSource = .antigravity, status: SessionStatus = .done) -> AgentSession {
        AgentSession(id: source.sessionID(id), rawId: id, source: source, title: "Example \(id)", status: status,
                     updatedAt: now, jumpTarget: .url("test://\(id)"))
    }

    private func event(source: String, id: String, status: String, delta: Double = 0) -> WebhookEventPayload {
        WebhookEventPayload(source: source, sessionId: id, title: nil, workspace: nil,
                            status: status, detail: nil, hostId: nil, timestamp: now.timeIntervalSince1970 + delta)
    }

    func testAliasesNestedEventsOutOfOrderAndExpiry() {
        var events = SessionEvents()
        let dsh = row("a", source: .deepseekHarness)
        var parent = row("p")
        let child = AgentSession(id: "antigravity:side:s", rawId: "s", source: .antigravity,
                             title: "Sample", status: .done, updatedAt: now, jumpTarget: .url("test://s"))
        parent.sideChats = [child]
        XCTAssertTrue(events.receive(event(source: "deepseek_harness", id: "a", status: "running"), now: now))
        XCTAssertTrue(events.receive(event(source: "agy", id: "s", status: "waiting_approval"), now: now))
        XCTAssertFalse(events.receive(event(source: "dsh", id: "a", status: "done", delta: -2), now: now))
        XCTAssertFalse(events.receive(event(source: "codex", id: "a", status: "unknown"), now: now))
        XCTAssertFalse(events.receive(event(source: "codex", id: "a", status: "idle", delta: 2000), now: now))
        let rows = events.merge([parent,dsh], now: now)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].sideChats[0].status, .waitingApproval)
        XCTAssertEqual(rows[1].status, .running)
        XCTAssertEqual(events.merge([parent,dsh], now: now.addingTimeInterval(901)), [parent,dsh])
    }

    func testVisibilityAndReadReceiptsWithNewTurns() {
        let suite = "SessionOrbTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(userDefaults: defaults)
        store.setAccessibilityEnabled(false)
        XCTAssertFalse(SessionStore(userDefaults: defaults).useAccessibility)
        var parent = row("p")
        var side = row("s", status: .running)
        parent.sideChats = [side]
        store.receiveLocalSessions([parent])
        XCTAssertEqual(store.runningCount, 1)
        store.hideSession(id: side.id)
        store.showHiddenSessions = true
        XCTAssertEqual(store.runningCount, 0)
        XCTAssertEqual(store.filteredSessions.first?.sideChats.count, 1)
        side.status = .done
        parent.sideChats = [side]
        store.receiveLocalSessions([parent])
        store.markAllAsRead()
        store.unhideSession(id: side.id)
        XCTAssertEqual(store.unreadCount, 1)
        store.markAllAsRead()
        XCTAssertEqual(store.unreadCount, 0)
        store.receiveLocalSessions([parent])
        XCTAssertEqual(store.unreadCount, 0)
        store.selectedFilter = .active
        XCTAssertTrue(store.filteredSessions.isEmpty)

        let running = row("other", status: .running)
        var done = row("other")
        done.canInferUnread = false
        store.receiveLocalSessions([running])
        store.receiveLocalSessions([done])
        XCTAssertEqual(store.unreadCount, 0)
        store.receiveLocalSessions([running])
        store.receiveLocalSessions([row("other", status: .idle)])
        XCTAssertEqual(store.unreadCount, 0, "An expired signal is not proof of completion")
    }

    func testTitleAndElapsedTime() {
        XCTAssertEqual(AgentSession.cleanTitle("## C# issue #24", fallback: ""), "C# issue #24")
        XCTAssertEqual(row("test").relativeTime(at: now.addingTimeInterval(59), in: .chinese), "刚刚")
        XCTAssertEqual(row("test").relativeTime(at: now.addingTimeInterval(60), in: .chinese), "1分钟前")
    }

    func testReturningToAnOlderDoneRowDoesNotCreateABadgeAfterHookExpiry() {
        let suite = "SessionOrbTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(userDefaults: defaults)
        var cached = row("one")
        cached.updatedAt = now.addingTimeInterval(-30)
        store.receiveLocalSessions([row("one", status: .running)])
        store.receiveLocalSessions([cached])
        XCTAssertEqual(store.unreadCount, 0)
        XCTAssertEqual(store.sessions.first?.status, .done)
    }
}
