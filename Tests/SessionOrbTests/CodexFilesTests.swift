import Foundation
import SQLite3
import XCTest
@testable import SessionOrb

final class CodexFilesTests: XCTestCase {
    func testNewestRolloutSignalTakesPriorityOverStaleDesktopState() throws {
        let files = TestFiles()
        let now = Date()
        let timestamp = Int(now.timeIntervalSince1970)
        let format = ISO8601DateFormatter()
        let old = format.string(from: now.addingTimeInterval(-70))
        let recent = format.string(from: now.addingTimeInterval(-12))
        let latest = format.string(from: now.addingTimeInterval(-1))
        let path = try files.url("session.jsonl").path
        try files.database("state_5.sqlite", sql: """
            CREATE TABLE threads(id TEXT, name TEXT, title TEXT, preview TEXT, cwd TEXT, rollout_path TEXT, updated_at INTEGER,
                updated_at_ms INTEGER, attached_thread_parent_id TEXT, archived INTEGER, source TEXT);
            INSERT INTO threads VALUES ('\(files.thread)','Demo','','','/mock','\(path)',\(timestamp-70),NULL,NULL,0,'vscode');
            """)
        try files.database("sqlite/codex.db", sql: """
            CREATE TABLE active_chat_turns(thread_id TEXT, launch_id TEXT, observed_at_ms INTEGER);
            INSERT INTO active_chat_turns VALUES ('\(files.thread)','\(files.launch)',\(timestamp-70)*1000);
            """)
        let log = files.logPath(now: now)
        try files.write("\(old) info [host-app-server-manager] Reasoning summary turn-start config resolved conversationId=\(files.thread)\n", to: log)
        let adapter = files.codex
        func row(_ payload: String) throws -> AgentSession {
            try files.write(#"{"timestamp":"\#(recent)","type":"event_msg","payload":\#(payload)}"#, to: "session.jsonl")
            return try XCTUnwrap(adapter.fetchSessions().first)
        }
        XCTAssertEqual(try row(#"{"type":"task_complete"}"#).status, .done)
        XCTAssertEqual(try row(#"{"type":"request_user_input"}"#).status, .waitingApproval)
        XCTAssertEqual(try row(#"{"type":"item_completed","item":{"type":"AgentMessage","phase":"final_answer"}}"#).status, .done)
        let aborted = try row(#"{"type":"turn_aborted"}"#)
        XCTAssertEqual(aborted.status,.done)
        XCTAssertFalse(aborted.canInferUnread)
        try files.write("\(latest) info [desktop-notifications] received turn-complete conversationId=\(files.thread)\n", to: log)
        XCTAssertEqual(try row(#"{"type":"request_user_input"}"#).status, .done)
        try files.write("\(old) info [desktop-notifications] received turn-complete conversationId=\(files.thread)\n", to: log)
        XCTAssertEqual(try row(#"{"type":"task_started"}"#).status, .running)
        XCTAssertEqual(try row(#"{"type":"agent_message","phase":"commentary"}"#).status, .running)
    }

    func testLogAppendSplitUnicodeTruncateAndRotate() throws {
        let files = TestFiles()
        let reader = files.logs
        let now = Date()
        let date = ISO8601DateFormatter().string(from: now)
        let start = "\(date) info [host-app-server-manager] Reasoning summary turn-start config resolved conversationId=\(files.thread)\n"
        let wait = "\(date) info [desktop-notifications] show notification conversationId=\(files.thread) kind=question\n"
        let complete = "\(date) info [desktop-notifications] received turn-complete conversationId=\(files.thread)\n"
        let line = "\(date) info [host-app-server-manager] Reasoning summary item completed summary=[\"检查排版\"] summaryPartCount=1 threadId=\(files.thread)\n"
        let file = try files.write(start, to: files.logPath(now: now))
        func state() -> CodexLiveThreadState? { reader.readLiveStates(now: now)[files.thread] }
        XCTAssertEqual(state()?.status, .running)
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.seekToEnd()
        let split = try XCTUnwrap(line.range(of: "检查")).lowerBound
        let i = line[..<split].utf8.count + 1
        try writer.write(contentsOf: Data(line.utf8.prefix(i)))
        XCTAssertEqual(state()?.detail?.chinese, "思考中")
        try writer.write(contentsOf: Data(line.utf8.dropFirst(i)))
        XCTAssertEqual(state()?.detail?.chinese, "检查排版")
        try writer.write(contentsOf: Data(wait.utf8))
        XCTAssertEqual(state()?.status, .waitingApproval)
        try writer.write(contentsOf: Data(complete.utf8))
        XCTAssertEqual(state()?.status, .done)
        try writer.truncate(atOffset: 0)
        try writer.seek(toOffset: 0)
        try writer.write(contentsOf: Data(start.utf8))
        XCTAssertEqual(state()?.status, .running)
        try ("new file\n" + String(repeating: "x", count: 512)).write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(state())
    }

    func testFileTailKeepsValidRecordsAfterPartialUnicode() throws {
        let files = TestFiles()
        let record = "\n{\"created_at\":\"2026-01-02T03:04:05Z\",\"status\":\"DONE\"}\n"
        let file = try files.write("中" + record, to: "test.jsonl")
        let stamp = try XCTUnwrap(FileStamp(file.path))
        let tail = try XCTUnwrap(stamp.tail(of: file.path, maxBytes: UInt64(record.utf8.count + 2)))
        XCTAssertNotNil(AntigravityAdapter.extractLastTranscriptTimestamp(tailText: tail))
    }

    func testCatalogMirrorsActiveLaunchAndNestedDeduplication() throws {
        let files = TestFiles()
        let now = Date()
        let ts = Int(now.timeIntervalSince1970)
        try files.database("sqlite/codex.db", sql: """
            CREATE TABLE local_thread_catalog_hosts(host_id TEXT,host_kind TEXT);
            CREATE TABLE local_thread_catalog(host_id TEXT,thread_id TEXT,display_title TEXT,source_updated_at REAL,
                source_recency_at REAL,cwd TEXT,project_id TEXT,source_kind TEXT,missing_candidate INTEGER);
            CREATE TABLE active_chat_turns(thread_id TEXT, launch_id TEXT, observed_at_ms INTEGER);
            INSERT INTO local_thread_catalog_hosts VALUES ('ssh:dev','ssh'),('rc:dev','remote-control'),('local','local');
            INSERT INTO local_thread_catalog VALUES
                ('ssh:dev','\(files.thread)','Latest',\(ts-900),0,'/mock',NULL,'cli',0),
                ('rc:dev','\(files.thread)','Older',\(ts-1200),0,'/mock',NULL,'cli',0),
                ('local','child','Side',\(ts),0,'/mock',NULL,'cli',0);
            INSERT INTO active_chat_turns VALUES
                ('\(files.thread)','\(files.launch)',\(ts-900)*1000),
                ('child','old-launch',\(ts)*1000);
            """)
        try files.database("state_5.sqlite", sql: """
            CREATE TABLE threads(id TEXT, name TEXT, title TEXT, preview TEXT, cwd TEXT, rollout_path TEXT, updated_at INTEGER,
                updated_at_ms INTEGER, attached_thread_parent_id TEXT, archived INTEGER, source TEXT);
            INSERT INTO threads VALUES
                ('parent','Parent','','','/mock','',\(ts),NULL,NULL,0,'vscode'),
                ('child','Side','','','/mock','',\(ts),NULL,'parent',0,'vscode'),
                ('worker','Worker','','','/mock','',\(ts),NULL,NULL,0,'{"subagent":{}}');
            CREATE TABLE thread_read_receipts(thread_id TEXT, first_unread_turn TEXT);
            INSERT INTO thread_read_receipts VALUES ('parent',NULL),('child','turn-1');
            """)
        let log = try files.write("hello\n", to: files.logPath(now: now))
        let adapter = files.codex
        let rows = adapter.fetchSessions(limit: 12)
        XCTAssertEqual(rows.count, 2)
        let mirror = try XCTUnwrap(rows.first { $0.rawId == files.thread })
        XCTAssertEqual(mirror.status, .running)
        XCTAssertEqual(mirror.title, "Latest")
        XCTAssertEqual(mirror.jumpTarget, .codexThread(id: files.thread, hostId: "ssh:dev"))
        let parent = try XCTUnwrap(rows.first { $0.rawId == "parent" })
        XCTAssertEqual(parent.sideChats.map(\.rawId), ["child"])
        XCTAssertEqual(parent.sideChats.first?.status, .unread)
        XCTAssertFalse(parent.canInferUnread)
        let date = ISO8601DateFormatter().string(from: now)
        let complete = "\(date) info [desktop-notifications] received turn-complete conversationId=\(files.thread)\n"
        try complete.write(to: log, atomically: true, encoding: .utf8)
        XCTAssertEqual(adapter.fetchSessions().first { $0.rawId == files.thread }?.status, .done)
    }

    func testReadsCommittedWALWithoutMutatingSource() throws {
        let files = TestFiles()
        let path = try files.url("sample #1.db").path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE sample(id INTEGER);
            INSERT INTO sample VALUES(42);
            BEGIN IMMEDIATE;
            INSERT INTO sample VALUES(43);
            """, nil, nil, nil), SQLITE_OK)
        let reader = try XCTUnwrap(SQLiteReader(path: path))
        var values = [Int64]()
        reader.query("SELECT id FROM sample;") { values.append(SQLiteReader.int64($0, 0)) }
        XCTAssertEqual(values, [42])
        XCTAssertEqual(sqlite3_exec(db, "ROLLBACK;", nil, nil, nil), SQLITE_OK)
    }
}
