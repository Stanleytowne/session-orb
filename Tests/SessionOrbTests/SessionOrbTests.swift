import Foundation
import XCTest
@testable import SessionOrb

final class SessionOrbTests: XCTestCase {
    func testSortOrderPrioritizesWaitingThenRunningThenRecency() {
        let now = Date()
        let idleNew = AgentSession(
            id: "1", rawId: "1", source: .codex, title: "Idle New",
            status: .done, updatedAt: now, jumpTarget: .url("codex://threads/1")
        )
        let runningOld = AgentSession(
            id: "2", rawId: "2", source: .antigravity, title: "Running Old",
            status: .running, updatedAt: now.addingTimeInterval(-300), jumpTarget: .url("antigravity://open")
        )
        let waitingOldest = AgentSession(
            id: "3", rawId: "3", source: .deepseekHarness, title: "Waiting",
            status: .waitingApproval, updatedAt: now.addingTimeInterval(-600), jumpTarget: .url("dsh://session/3")
        )

        let sorted = [idleNew, runningOld, waitingOldest].sorted(by: AgentSession.sortOrder)
        XCTAssertEqual(sorted.map(\.id), ["3", "2", "1"])
    }

    func testSelectRelevantSessionsFiltersStaleChatsAndCapsList() {
        let now = Date()
        var all: [AgentSession] = [
            AgentSession(
                id: "active-old", rawId: "a1", source: .codex, title: "Active",
                status: .running, updatedAt: now.addingTimeInterval(-3600 * 30), jumpTarget: .url("codex://threads/a1")
            ),
            AgentSession(
                id: "stale-week", rawId: "s1", source: .codex, title: "Old Chat",
                status: .idle, updatedAt: now.addingTimeInterval(-3600 * 24 * 7), jumpTarget: .url("codex://threads/s1")
            )
        ]
        for i in 0..<12 {
            all.append(AgentSession(
                id: "recent-\(i)", rawId: "r\(i)", source: .antigravity, title: "Recent \(i)",
                status: .done, updatedAt: now.addingTimeInterval(Double(-i * 600)), jumpTarget: .url("antigravity://open")
            ))
        }

        let selected = SessionStore.selectRelevantSessions(all, now: now, maxCount: 8)
        XCTAssertEqual(selected.count, 8)
        XCTAssertEqual(selected.first?.id, "active-old")
        XCTAssertFalse(selected.contains(where: { $0.id == "stale-week" }))
    }

    func testCodexDeepLinkGeneration() {
        let localURL = SessionJumpService.codexDeepLink(threadId: "abc-123", hostId: nil)
        XCTAssertEqual(localURL?.absoluteString, "codex://threads/abc-123")

        let remoteURL = SessionJumpService.codexDeepLink(threadId: "abc-123", hostId: "remote-ssh-discovered:devbox")
        XCTAssertEqual(remoteURL?.scheme, "codex")
        XCTAssertEqual(remoteURL?.host, "threads")
        XCTAssertEqual(remoteURL?.path, "/abc-123")
        XCTAssertTrue(remoteURL?.query?.contains("hostId=remote-ssh-discovered") == true)
    }

    func testUUIDv7TimestampDecoding() {
        // Synthetic UUIDv7 timestamp (0x019500000000 ms -> ~2025)
        let date = CodexAdapter.decodeUUIDv7Timestamp("01950000-0000-7000-8000-000000000001")
        XCTAssertNotNil(date)
        XCTAssertGreaterThan(date!.timeIntervalSince1970, 1_700_000_000)
    }

    func testAntigravityStatusAndTimestampParsing() {
        let now = Date()
        XCTAssertEqual(
            AntigravityAdapter.mapStatus(rawStatus: "CASCADE_RUN_STATUS_RUNNING", notFullyIdle: false, updatedAt: now, now: now),
            .running
        )
        XCTAssertEqual(
            AntigravityAdapter.mapStatus(rawStatus: "CASCADE_RUN_STATUS_WAITING_FOR_USER", notFullyIdle: false, updatedAt: now, now: now),
            .waitingApproval
        )
        XCTAssertEqual(
            AntigravityAdapter.mapStatus(rawStatus: "CASCADE_RUN_STATUS_IDLE", notFullyIdle: false, updatedAt: now.addingTimeInterval(-60), now: now),
            .done
        )

        let parsed = AntigravityAdapter.parseTimestamp("2026-12-19 11:06:47.954462+00:00")
        XCTAssertNotNil(parsed)
    }

    func testDeepSeekHarnessStatusInference() {
        let now = Date()

        let waitingRows: [String: Any] = [
            "userQuestions": ["val": ["questions": ["active": [["id": "q1"]]]]]
        ]
        XCTAssertEqual(DeepSeekHarnessAdapter.inferStatus(rows: waitingRows, updatedAt: now, now: now).0, .waitingApproval)

        let runningRows: [String: Any] = [
            "turnBoundary": ["val": ["openTurnStartSeq": 42]]
        ]
        XCTAssertEqual(DeepSeekHarnessAdapter.inferStatus(rows: runningRows, updatedAt: now, now: now).0, .running)

        let doneRows: [String: Any] = [
            "turnBoundary": ["val": ["openTurnStartSeq": NSNull()]],
            "approvalState": ["val": ["turnOpen": false]]
        ]
        XCTAssertEqual(DeepSeekHarnessAdapter.inferStatus(rows: doneRows, updatedAt: now.addingTimeInterval(-120), now: now).0, .done)
    }

    func testCleanTitleSanitization() {
        let dirty = "# Files mentioned\nSecond line details"
        XCTAssertEqual(AgentSession.cleanTitle(dirty, fallback: "Fallback"), "Files mentioned")
        XCTAssertEqual(AgentSession.cleanTitle("   \n ", fallback: "Fallback"), "Fallback")
    }

    func testLiveAntigravityAdapterReadsLocalDBIfPresent() {
        let dbPath = NSHomeDirectory() + "/.gemini/antigravity/conversation_summaries.db"
        guard FileManager.default.fileExists(atPath: dbPath) else { return }
        let sessions = AntigravityAdapter().fetchSessions(limit: 5)
        XCTAssertFalse(sessions.isEmpty, "AntigravityAdapter should read sessions even when DB is in active WAL mode")
    }

    func testLiveCodexAdapterReadsLocalDBIfPresent() {
        let dbPath = NSHomeDirectory() + "/.codex/state_5.sqlite"
        guard FileManager.default.fileExists(atPath: dbPath) else { return }
        let sessions = CodexAdapter().fetchSessions(limit: 12)
        XCTAssertFalse(sessions.isEmpty, "CodexAdapter should query top-level and side-chat threads cleanly")
    }

    func testSidebarTitleMatchingHandlesExactAndTruncatedTitles() {
        XCTAssertTrue(AXSidebarNavigator.matchesTitle(
            candidate: "API Gateway Refactor",
            target: "API Gateway Refactor"
        ))
        XCTAssertTrue(AXSidebarNavigator.matchesTitle(
            candidate: "API Gateway Refac…",
            target: "API Gateway Refactor"
        ))
        XCTAssertFalse(AXSidebarNavigator.matchesTitle(
            candidate: "Other Chat",
            target: "API Gateway Refactor"
        ))
    }

    func testSidebarConversationExtractionFiltersChromeAndDetectsStatus() {
        let excluded: Set<String> = ["coding", "my-project"]
        XCTAssertNil(AXSidebarNavigator.extractConversationItem(
            from: ["New Conversation", "2m"],
            yPosition: 100,
            excludedNormalized: excluded
        ))
        XCTAssertNil(AXSidebarNavigator.extractConversationItem(
            from: ["my-project"],
            yPosition: 100,
            excludedNormalized: excluded
        ))

        let extracted = AXSidebarNavigator.extractConversationItem(
            from: ["Remote Training Cluster Debug", "running", "2m"],
            yPosition: 140,
            excludedNormalized: excluded
        )
        XCTAssertEqual(extracted?.title, "Remote Training Cluster Debug")
        XCTAssertEqual(extracted?.statusHint, .running)
        XCTAssertEqual(extracted?.isRemoteHint, true)
    }

    func testHideAndUnhideSessionsPersistsInUserDefaults() {
        let suiteName = "SessionOrbTests.hide.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SessionStore(userDefaults: defaults)
        store.hideSession(id: "codex:demo-1")
        XCTAssertTrue(store.hiddenSessionIds.contains("codex:demo-1"))

        let reloaded = SessionStore(userDefaults: defaults)
        XCTAssertTrue(reloaded.hiddenSessionIds.contains("codex:demo-1"))

        reloaded.unhideSession(id: "codex:demo-1")
        XCTAssertFalse(reloaded.hiddenSessionIds.contains("codex:demo-1"))

        reloaded.hideSession(id: "dsh:demo-2")
        reloaded.hideSession(id: "antigravity:demo-3")
        reloaded.unhideAllSessions()
        XCTAssertTrue(reloaded.hiddenSessionIds.isEmpty)
    }

    func testAntigravitySideQuestionParsingAndTranscriptStatus() {
        let pbtxt = """
        title:"API Gateway Refactor" last_user_view_time:{seconds:1797680339 nanos:507000000} side_question_cascade_ids:"11111111-2222-3333-4444-555555555555" side_question_titles:{key:"11111111-2222-3333-4444-555555555555" value:"Check Rate Limits"}
        """
        let parsed = AntigravityAdapter.parseSideQuestions(fromPbtxt: pbtxt, parentId: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].id, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(parsed[0].title, "Check Rate Limits")
        XCTAssertEqual(parsed[0].parentTitle, "API Gateway Refactor")

        let userExplicitTail = #"{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"hello"}"#
        XCTAssertEqual(AntigravityAdapter.inferTranscriptStatus(tailText: userExplicitTail, fileAge: 5)?.0, .running)

        let runningToolTail = #"{"step_index":5,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command"}]}"#
        XCTAssertEqual(AntigravityAdapter.inferTranscriptStatus(tailText: runningToolTail, fileAge: 10)?.0, .running)

        let waitingAskTail = #"{"step_index":6,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"ask_question"}]}"#
        XCTAssertEqual(AntigravityAdapter.inferTranscriptStatus(tailText: waitingAskTail, fileAge: 15)?.0, .waitingApproval)

        let doneTail = #"{"step_index":7,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-19T12:45:08Z","content":"All finished"}"#
        XCTAssertEqual(AntigravityAdapter.inferTranscriptStatus(tailText: doneTail, fileAge: 30)?.0, .done)
        XCTAssertNotNil(AntigravityAdapter.extractLastTranscriptTimestamp(tailText: doneTail))
    }

    func testNestedSideChatElevatesParentSortPriority() {
        let now = Date()
        let runningSide = AgentSession(
            id: "antigravity:side:s1", rawId: "s1", source: .antigravity, title: "Side Task",
            status: .running, updatedAt: now, jumpTarget: .url("antigravity://open"), parentSessionId: "antigravity:p1"
        )
        let idleParentWithActiveSide = AgentSession(
            id: "antigravity:p1", rawId: "p1", source: .antigravity, title: "Old Parent",
            status: .idle, updatedAt: now.addingTimeInterval(-3600 * 5), jumpTarget: .url("antigravity://open"),
            sideChats: [runningSide]
        )
        let recentDone = AgentSession(
            id: "codex:c1", rawId: "c1", source: .codex, title: "Recent Done",
            status: .done, updatedAt: now.addingTimeInterval(-30), jumpTarget: .url("codex://threads/c1")
        )

        let sorted = [recentDone, idleParentWithActiveSide].sorted(by: AgentSession.sortOrder)
        XCTAssertEqual(sorted.first?.id, "antigravity:p1")
        XCTAssertEqual(idleParentWithActiveSide.effectiveStatus, .running)
    }

    func testSidebarRelativeAgeParsing() {
        XCTAssertEqual(AXSidebarNavigator.parseRelativeAge("now"), 15)
        XCTAssertEqual(AXSidebarNavigator.parseRelativeAge("7m"), 420)
        XCTAssertEqual(AXSidebarNavigator.parseRelativeAge("23h"), 23 * 3600)
        XCTAssertEqual(AXSidebarNavigator.parseRelativeAge("5d"), 5 * 86400)
        XCTAssertNil(AXSidebarNavigator.parseRelativeAge("demo"))
    }
}
