import Foundation
import XCTest
@testable import SessionOrb

final class SideChatHistoryTests: XCTestCase {
    func testDuplicateNamesNeedIDsAndALaterRenameRestoresTitleMatching() throws {
        let files = TestFiles()
        func writeAnnotation(_ name: String) throws {
            try files.write("""
                title:"Parent"
                side_question_cascade_ids:"a" side_question_titles:{key:"a" value:"Build notes"}
                side_question_cascade_ids:"b" side_question_titles:{key:"b" value:"\(name)"}
                """, to: "annotations/p.pbtxt")
        }
        try writeAnnotation("build    NOTES")
        let adapter = AntigravityAdapter(baseDir: files.root.path, configDir: files.root.path)
        let row = try XCTUnwrap(adapter.fetchSessions().first?.sideChats.first { $0.rawId == "a" })
        XCTAssertEqual(row.title, "Build notes")
        XCTAssertEqual(row.jumpTarget, .antigravitySideChat(
            parentId: "p", parentTitle: "Parent", sideId: "a", sideTitle: "", workspacePath: nil
        ))
        try writeAnnotation("Roadmap")
        let updated = try XCTUnwrap(adapter.fetchSessions().first?.sideChats.first { $0.rawId == "a" })
        XCTAssertEqual(updated.jumpTarget, .antigravitySideChat(
            parentId: "p", parentTitle: "Parent", sideId: "a", sideTitle: "Build notes", workspacePath: nil
        ))
    }

    func testCachedStepsInvalidateOnWriteAndTimeOutWithoutNewData() throws {
        let files = TestFiles()
        let adapter = AntigravityAdapter(baseDir: files.root.path, configDir: files.root.path)
        try files.write(#"title:"Parent" side_question_cascade_ids:"a" side_question_titles:{key:"a" value:"Build"}"#,
                        to: "annotations/p.pbtxt")
        let path = "brain/a/.system_generated/logs/transcript.jsonl"
        let stamp = ISO8601DateFormatter().string(from: Date())
        let running = #"{"created_at":"\#(stamp)","status":"RUNNING"}"#
        try files.write(running, to: path)
        XCTAssertEqual(adapter.fetchSessions().first?.sideChats.first?.status, .running)
        XCTAssertEqual(adapter.fetchSessions().first?.sideChats.first?.status, .running)
        XCTAssertEqual(AntigravityAdapter.inferTranscriptStatus(tailText: running, fileAge: 600)?.0, .idle)
        let finished = #"{"created_at":"\#(stamp)","type":"PLANNER_RESPONSE","status":"DONE"}"#
        try files.write(running + "\n" + finished, to: path)
        XCTAssertEqual(adapter.fetchSessions().first?.sideChats.first?.status, .done)
        try files.write(#"{"status":"PENDING_USER"}"#, to: path)
        XCTAssertEqual(adapter.fetchSessions().first?.sideChats.first?.status, .waitingApproval)
    }

    func testOldSideChatsStayUnderAntigravityWithoutCrowdingRecent() throws {
        let files = TestFiles()
        let old = Date().addingTimeInterval(-12 * 86400)
        let now = ISO8601DateFormatter().string(from: Date())
        let date = ISO8601DateFormatter().string(from: old)
        let parent = String(repeating: "Demo ", count: 16) + "launch"
        let child = String(repeating: "Demo ", count: 16) + "colors"
        try files.database("conversation_summaries.db", sql: """
            CREATE TABLE conversation_summaries(conversation_id TEXT,title TEXT,preview TEXT,status TEXT,
                not_fully_idle INTEGER,last_modified_time TEXT,workspace_uris TEXT,project_id TEXT,
                parent_conversation_id TEXT,killed INTEGER);
            INSERT INTO conversation_summaries VALUES
                ('p','\(parent)','','IDLE',0,'\(now)','["file:///tmp/test"]','','',0),
                ('q','Older parent','','IDLE',0,'\(date)','[]','','',0),
                ('removed','Removed','','IDLE',0,'\(date)','[]','','',1),
                ('deadSide','Removed child','','IDLE',0,'\(date)','[]','','p',1);
            """)
        try files.write("""
            title: "Stale title"
            side_question_cascade_ids: "c"
            side_question_cascade_ids: "deadSide"
            side_question_titles: {
              key: "c"
              value: "\(child)"
            }
            """, to: "annotations/p.pbtxt")
        for id in ["q", "removed", "archived"] {
            try files.write("""
                title: "Older parent" archived: \(id == "archived")
                side_question_cascade_ids: "\(id)child"
                side_question_titles {key: "\(id)child" value: "Design notes"}
                """, to: "annotations/\(id).pbtxt")
        }
        for id in ["c", "qchild", "removedchild", "archivedchild"] {
            try files.write("""
                {"created_at":"\(date)","type":"PLANNER_RESPONSE","status":"DONE"}
                """, to: "brain/\(id)/.system_generated/logs/transcript.jsonl")
        }
        let adapter = AntigravityAdapter(baseDir: files.root.path, configDir: files.root.path)
        let rows = adapter.fetchSessions(limit: 1)
        XCTAssertEqual(rows.map(\.rawId), ["p", "q"])
        XCTAssertEqual(rows[0].sideChats.map(\.rawId), ["c"])
        XCTAssertEqual(rows[0].sideChats[0].title.count, 64)
        XCTAssertEqual(rows[0].sideChats[0].jumpTarget, .antigravitySideChat(
            parentId: "p", parentTitle: parent, sideId: "c", sideTitle: child, workspacePath: "/tmp/test"
        ))
        let name = "SessionOrbHistory.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SessionStore(userDefaults: defaults)
        store.receiveLocalSessions(rows)
        XCTAssertEqual(store.filteredSessions.map(\.rawId), ["p"])
        XCTAssertTrue(store.filteredSessions[0].sideChats.isEmpty)
        store.selectedFilter = .antigravity
        XCTAssertEqual(store.filteredSessions.flatMap(\.sideChats).map(\.rawId), ["c", "qchild"])
        store.hideSession(id: "antigravity:side:qchild")
        XCTAssertEqual(store.filteredSessions.map(\.rawId), ["p"])
        try files.write("title: \"Older parent\"", to: "annotations/q.pbtxt")
        XCTAssertEqual(adapter.fetchSessions(limit: 1).map(\.rawId), ["p"])
    }

    func testOnlyExplicitSideIDsCanCreateDestinations() {
        let rows = AntigravityAdapter.parseSideQuestions(fromPbtxt: #"""
            side_question_cascade_ids: "p"
            side_question_cascade_ids: "../path"
            side_question_cascade_ids: "a"
            side_question_cascade_ids: "a"
            side_question_titles: { key: "a" value: "A \"quoted\" title" }
            side_question_titles: { key: "removed" value: "Stale entry" }
            """#, parentId: "p")
        XCTAssertEqual(rows.map(\.id), ["a"])
        XCTAssertEqual(rows.first?.parentTitle, "")
        XCTAssertEqual(rows.first?.title, "A \"quoted\" title")
    }
}
