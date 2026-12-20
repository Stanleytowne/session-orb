import Foundation
import SQLite3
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

    func testLiveAntigravityAdapterReadsLocalDBIfPresent() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SESSION_ORB_LIVE_TESTS"] == "1")
        let dbPath = NSHomeDirectory() + "/.gemini/antigravity/conversation_summaries.db"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: dbPath))
        let sessions = AntigravityAdapter().fetchSessions(limit: 5)
        XCTAssertFalse(sessions.isEmpty, "AntigravityAdapter should read sessions even when DB is in active WAL mode")
    }

    func testLiveCodexAdapterReadsLocalDBIfPresent() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SESSION_ORB_LIVE_TESTS"] == "1")
        let dbPath = NSHomeDirectory() + "/.codex/state_5.sqlite"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: dbPath))
        let sessions = CodexAdapter().fetchSessions(limit: 12)
        XCTAssertFalse(sessions.isEmpty, "CodexAdapter should query top-level and side-chat threads cleanly")
    }

    func testLiveDeepSeekProjectionAndActivityIfPresent() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SESSION_ORB_LIVE_TESTS"] == "1")
        let path = NSHomeDirectory() + "/.dsh/storages/session_projcache/sessions"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path))
        let sessions = DeepSeekHarnessAdapter().fetchSessions(limit: 5)
        try XCTSkipUnless(!sessions.isEmpty, "No unarchived DSH sessions")
        XCTAssertTrue(sessions.allSatisfy { $0.activitySource != nil && $0.source == .deepseekHarness })
        XCTAssertEqual(Set(sessions.map(\.id)).count, sessions.count)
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
            from: ["Remote Training Cluster Debug", "SSH", "running", "2m"],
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

    func testCodexDesktopLogReaderLifecycleStateMachine() {
        let tidRunning = "11111111-2222-7333-8444-555555555551"
        let tidWaiting = "11111111-2222-7333-8444-555555555552"
        let tidDone = "11111111-2222-7333-8444-555555555553"
        let tidStopped = "11111111-2222-7333-8444-555555555554"

        let sampleLog = """
        2026-12-20T10:00:00.000Z info [host-app-server-manager] Reasoning summary turn-start config resolved conversationId=\(tidRunning)
        2026-12-20T10:01:00.000Z info [host-app-server-manager] Reasoning summary item completed itemId=rs_1 summary=["**Refining layout CSS**"] summaryPartCount=1 threadId=\(tidRunning) turnId=t1
        2026-12-20T10:02:00.000Z info [host-app-server-manager] Reasoning summary item completed itemId=rs_2 summary=[] summaryPartCount=0 threadId=\(tidRunning) turnId=t1
        2026-12-20T10:00:30.000Z info [electron-message-handler] [desktop-notifications] show notification conversationId=\(tidWaiting) kind=question rendererWindowFocused=false
        2026-12-20T10:00:10.000Z info [host-app-server-manager] Reasoning summary turn-start config resolved conversationId=\(tidDone)
        2026-12-20T10:01:40.000Z info [electron-message-handler] [desktop-notifications] received turn-complete conversationId=\(tidDone) rendererWindowFocused=true
        2026-12-20T10:00:15.000Z info [host-app-server-manager] Reasoning summary turn-start config resolved conversationId=\(tidStopped)
        2026-12-20T10:00:50.000Z info [host-app-server-manager] Sending turn interrupt hostId=remote-ssh-discovered:devbox reason=user-stop threadId=\(tidStopped) turnId=t2
        """

        let events = CodexDesktopLogReader.parseLogEvents(from: sampleLog)
        XCTAssertEqual(events.count, 8)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let now = formatter.date(from: "2026-12-20T10:03:00.000Z")!

        let states = CodexDesktopLogReader.reduceStates(events: events, now: now, isAppRunning: true)
        XCTAssertEqual(states[tidRunning]?.status, .running)
        // Empty reasoning summary preserves the previous meaningful step label
        XCTAssertEqual(states[tidRunning]?.detail?.chinese, "Refining layout CSS")
        XCTAssertEqual(states[tidWaiting]?.status, .waitingApproval)
        XCTAssertEqual(states[tidDone]?.status, .done)
        XCTAssertEqual(states[tidStopped]?.status, .done)
        XCTAssertEqual(states[tidStopped]?.detail?.chinese, "已中止")

        // If Codex Desktop is closed, running threads must decay rather than stick as ghosts
        let closedStates = CodexDesktopLogReader.reduceStates(events: events, now: now, isAppRunning: false)
        XCTAssertEqual(closedStates[tidRunning]?.status, .done)
        XCTAssertEqual(closedStates[tidWaiting]?.status, .done)
    }

    func testCodexAdapterReadsCatalogDBAndLiveLogsForRemoteThreads() throws {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("codex-adapter-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        let sqliteDir = tmpRoot.appendingPathComponent("sqlite", isDirectory: true)
        try fm.createDirectory(at: sqliteDir, withIntermediateDirectories: true)
        let dbPath = sqliteDir.appendingPathComponent("codex.db").path

        let now = Date()
        let tid = "aaaaaaaa-bbbb-7ccc-8ddd-eeeeeeeeeeee"

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        let schemaSQL = """
        CREATE TABLE local_thread_catalog_hosts (host_id TEXT PRIMARY KEY, host_kind TEXT NOT NULL);
        CREATE TABLE local_thread_catalog (
            host_id TEXT NOT NULL,
            thread_id TEXT NOT NULL,
            display_title TEXT NOT NULL,
            source_created_at REAL NOT NULL,
            source_updated_at REAL NOT NULL,
            cwd TEXT,
            source_kind TEXT NOT NULL,
            missing_candidate INTEGER NOT NULL DEFAULT 0,
            source_recency_at REAL NOT NULL DEFAULT 0,
            project_id TEXT,
            PRIMARY KEY (host_id, thread_id)
        );
        INSERT INTO local_thread_catalog_hosts VALUES ('remote-ssh-discovered:devbox', 'ssh');
        INSERT INTO local_thread_catalog VALUES (
            'remote-ssh-discovered:devbox',
            '\(tid)',
            'Optimize WebGL shaders',
            \(now.timeIntervalSince1970 - 600),
            \(now.timeIntervalSince1970 - 120),
            '/home/dev/projects/graphics-engine',
            'vscode',
            0,
            \(now.timeIntervalSince1970 - 600),
            NULL
        );
        """
        XCTAssertEqual(sqlite3_exec(db, schemaSQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        // Write a matching Codex Desktop daily log showing the remote thread is actively running right now
        let logsRoot = tmpRoot.appendingPathComponent("logs", isDirectory: true)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let dayDir = logsRoot.appendingPathComponent(String(format: "%04d/%02d/%02d", comps.year!, comps.month!, comps.day!), isDirectory: true)
        try fm.createDirectory(at: dayDir, withIntermediateDirectories: true)

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let tsStr = iso.string(from: now.addingTimeInterval(-10))
        let logContent = "\(tsStr) info [host-app-server-manager] Reasoning summary item completed itemId=rs_1 summary=[\"**Benchmarking frame times**\"] summaryPartCount=1 threadId=\(tid) turnId=turn1\n"
        let logFile = dayDir.appendingPathComponent("codex-desktop-99999999-8888-7777-6666-555555555555-1234-t0-i1-000001-0.log")
        try logContent.write(to: logFile, atomically: true, encoding: .utf8)

        let reader = CodexDesktopLogReader(logsRoot: logsRoot.path, isAppRunningProvider: { true })
        let adapter = CodexAdapter(codexRoot: tmpRoot.path, logReader: reader)
        let sessions = adapter.fetchSessions(limit: 10)

        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.title, "Optimize WebGL shaders")
        XCTAssertEqual(session.subtitle, "graphics-engine")
        XCTAssertTrue(session.isRemote)
        XCTAssertEqual(session.remoteHostLabel, "devbox")
        XCTAssertEqual(session.status, .running)
        XCTAssertEqual(session.detail?.chinese, "Benchmarking frame times")
        XCTAssertEqual(session.jumpTarget, .codexThread(id: tid, hostId: "remote-ssh-discovered:devbox"))
    }

    func testUnreadCompletionTransitionAndMarkAsRead() {
        let suiteName = "SessionOrbTests.unread.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SessionStore(userDefaults: defaults)
        let t0 = Date()
        let running = AgentSession(
            id: "antigravity:demo-1",
            rawId: "demo-1",
            source: .antigravity,
            title: "Build release pipeline",
            status: .running,
            updatedAt: t0,
            jumpTarget: .url("antigravity://open")
        )

        // Poll 1: observed running
        let first = store.applyUnreadTracking(to: [running], now: t0)
        XCTAssertEqual(first.first?.status, .running)

        // Poll 2: transitions running -> done => automatically promoted to .unread
        var completed = running
        completed.status = .done
        completed.updatedAt = t0.addingTimeInterval(30)
        let second = store.applyUnreadTracking(to: [completed], now: t0.addingTimeInterval(32))
        XCTAssertEqual(second.first?.status, .unread)

        // User clicks/reads it -> immediately becomes .done and suppresses native .unread flicker
        store.markAsRead(second[0], now: t0.addingTimeInterval(40))
        var nativeUnreadStillCached = completed
        nativeUnreadStillCached.status = .unread
        let third = store.applyUnreadTracking(to: [nativeUnreadStillCached], now: t0.addingTimeInterval(42))
        XCTAssertEqual(third.first?.status, .done)

        // Sorting places unread above already-read done sessions
        let readDone = AgentSession(
            id: "codex:done-1", rawId: "done-1", source: .codex, title: "Already Read",
            status: .done, updatedAt: t0.addingTimeInterval(100), jumpTarget: .url("codex://threads/done-1")
        )
        let freshUnread = AgentSession(
            id: "codex:unread-1", rawId: "unread-1", source: .codex, title: "Just Finished",
            status: .unread, updatedAt: t0.addingTimeInterval(50), jumpTarget: .url("codex://threads/unread-1")
        )
        XCTAssertEqual([readDone, freshUnread].sorted(by: AgentSession.sortOrder).first?.id, "codex:unread-1")
    }
}
