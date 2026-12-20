import Foundation
import XCTest
@testable import SessionOrb

final class ClientAdapterTests: XCTestCase {
    func testLocalAntigravityArchivesReceiptsAndSideChat() throws {
        let files = TestFiles()
        let stamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-120))
        try files.database("conversation_summaries.db", sql: """
            CREATE TABLE conversation_summaries(conversation_id TEXT,title TEXT,preview TEXT,status TEXT,
                not_fully_idle INTEGER,last_modified_time TEXT,workspace_uris TEXT,project_id TEXT,
                parent_conversation_id TEXT,killed INTEGER);
            INSERT INTO conversation_summaries VALUES
                ('p','Parent','','CASCADE_RUN_STATUS_IDLE',0,'\(stamp)','["file:///tmp/mock"]','proj','',0),
                ('h','Archived','','CASCADE_RUN_STATUS_IDLE',0,'\(stamp)','[]','','',0),
                ('sub','Child','','WAITING_FOR_USER',0,'\(stamp)','[]','','p',0);
            """)
        try files.write(#"{"id":"proj","name":"Studio"}"#, to: "projects/demo.json")
        try files.write("archived:true", to: "annotations/h.pbtxt")
        let viewed = Int(Date().timeIntervalSince1970)
        try files.write("""
            title:"Parent" last_user_view_time:{seconds:\(viewed)} side_question_cascade_ids:"side"
            side_question_titles:{key:"side" value:"Nested"}
            """, to: "annotations/p.pbtxt")
        try files.write("""
            {"created_at":"\(stamp)","type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"ask_question"}]}
            """, to: "brain/side/.system_generated/logs/transcript.jsonl")
        let adapter = AntigravityAdapter(baseDir: files.root.path, configDir: files.root.path)
        let first = adapter.fetchSessions()
        XCTAssertEqual(first.count, 1)
        let parent = try XCTUnwrap(first.first)
        XCTAssertEqual(parent.subtitle, "Studio")
        XCTAssertEqual(parent.status, .waitingApproval)
        XCTAssertFalse(parent.canInferUnread)
        XCTAssertEqual(parent.sideChats.first?.title, "Nested")
        XCTAssertEqual(parent.sideChats.first?.status, .waitingApproval)
        try files.write(#"{"id":"proj","name":"Renamed"}"#, to: "projects/demo.json")
        try files.write("archived:false", to: "annotations/h.pbtxt")
        let second = adapter.fetchSessions()
        XCTAssertEqual(second.count, 2)
        XCTAssertEqual(second.first { $0.rawId == "p" }?.subtitle, "Renamed")
        XCTAssertEqual(AntigravityAdapter.inferTranscriptStatus(tailText: #"{"status":"RUNNING"}"#, fileAge: 800)?.0, .idle)
    }

    func testDSHInvalidationArchiveAndBlankSessions() throws {
        let files = TestFiles()
        let path = "storages/session_projcache/sessions"
        try files.write(#"{"record":{"rows":{"sessionListMetadata":{"val":{"blank":true}}}}}"#, to: "\(path)/empty.json")
        try files.write(#"{"record":{"rows":{"title":{"val":"Example"},"approvalState":{"val":{"turnOpen":true}}}}}"#,
                        to: "\(path)/s.json")
        let adapter = DeepSeekHarnessAdapter(dshRoot: files.root.path)
        XCTAssertEqual(adapter.fetchSessions().map(\.status), [.running])
        try files.write(#"{"record":{"rows":{"title":{"val":"Example"},"approvalState":{"val":{"pending":{"a":true}}}}}}"#,
                        to: "\(path)/s.json")
        XCTAssertEqual(adapter.fetchSessions().map(\.status), [.waitingApproval])
        try files.write(#"{"global":{"archivedSessionIds":["s"]}}"#, to: "storages/workspace.json")
        XCTAssertTrue(adapter.fetchSessions().isEmpty)
        try files.write(#"{"global":{"archivedSessionIds":[]}}"#, to: "storages/workspace.json")
        XCTAssertEqual(adapter.fetchSessions().map(\.id), ["dsh:s"])
    }

    func testSidebarRemoteEvidenceAndCacheExpiry() throws {
        let local = SidebarConversationItem(title: "Not in recent query", statusHint: .running,
                                            isRemoteHint: false, isVerifiedConversationRow: true, yPosition: 10)
        let unverified = SidebarConversationItem(title: "Unverified", statusHint: .done, isRemoteHint: true, yPosition: 9)
        let attributes = AXElementHelpers.RowAttributes(
            labels: ["Waiting for approval"], staticText: ["Review layout", "devbox", "3 分钟前"], hasRowActions: true
        )
        let remote = try XCTUnwrap(AXSidebarScanner.verifiedRow(attributes, yPosition: 12, excluded: []))
        XCTAssertEqual(remote.statusHint, .waitingApproval)
        XCTAssertEqual(remote.remoteHostLabel, "devbox")
        XCTAssertEqual(AXSidebarNavigator.parseRelativeAge("3 分钟前"), 180)
        XCTAssertEqual(AXSidebarNavigator.parseRelativeAge("2小时前"), 7200)
        let now = Date()
        var sidebar = AntigravitySidebar()
        sidebar.update(.rows([local, remote, remote, unverified]), excluding: [], now: now)
        XCTAssertEqual(sidebar.sessions.count, 1)
        sidebar.update(.rows([]), excluding: [], now: now.addingTimeInterval(10))
        XCTAssertEqual(sidebar.sessions.first?.title, "Review layout")
        sidebar.update(.rows([]), excluding: [], now: now.addingTimeInterval(91))
        XCTAssertTrue(sidebar.sessions.isEmpty)
        sidebar.update(.rows([remote]), excluding: [], now: now)
        sidebar.update(.unavailable, excluding: [], now: now)
        XCTAssertTrue(sidebar.sessions.isEmpty)
    }

    func testOrdinaryTitlesAndPartialSidebarReadsAreNotRemoteSignals() throws {
        var attributes = AXElementHelpers.RowAttributes(
            labels: [], staticText: ["Remote Desktop running on SSH", "3m"], hasRowActions: true
        )
        let row = try XCTUnwrap(AXSidebarScanner.verifiedRow(attributes, yPosition: 20, excluded: []))
        XCTAssertFalse(row.isRemoteHint)
        XCTAssertEqual(row.statusHint, .done)
        attributes.complete = false
        XCTAssertNil(AXSidebarScanner.verifiedRow(attributes, yPosition: 20, excluded: []))
    }

    func testSearchFallbackNeverReplacesAnotherTextFieldOrExistingQuery() {
        func accepts(_ label: String, query: String? = "", role: String = "AXTextField") -> Bool {
            AXSidebarNavigator.canFillSearchField(role: role, subrole: nil, labels: [label], value: query)
        }
        XCTAssertTrue(accepts("Search conversations"))
        XCTAssertTrue(accepts("搜索对话"))
        XCTAssertTrue(accepts("", role: "AXSearchField"))
        XCTAssertFalse(accepts("Ask anything"))
        XCTAssertFalse(accepts("Search", query: nil))
        XCTAssertFalse(accepts("Search", query: "my existing search"))
    }

    func testRouterWithAndWithoutAccessibility() throws {
        let codex = JumpTarget.codexThread(id: "id", hostId: "host & space")
        let url = try XCTUnwrap(SessionJumpService.codexDeepLink(threadId: "id", hostId: "host & space"))
        for granted in [false, true] {
            XCTAssertEqual(SessionJumpService.route(for: codex, useAccessibility: granted), .link(url))
        }
        let dsh = JumpTarget.deepseekHarnessSession(id: "dsh", title: "Mock", workspacePath: nil)
        XCTAssertEqual(SessionJumpService.route(for: dsh, useAccessibility: false), .activate("com.deepseek.dsh"))
        XCTAssertEqual(SessionJumpService.route(for: dsh, useAccessibility: true),
                       .sidebar(bundle: "com.deepseek.dsh", title: "Mock", side: nil, workspace: nil))
        let side = JumpTarget.antigravitySideChat(parentId: "p", parentTitle: "Parent", sideId: "s",
                                                   sideTitle: "Child", workspacePath: "/tmp/mock")
        XCTAssertEqual(SessionJumpService.route(for: side, useAccessibility: false), .activate("com.google.antigravity"))
        XCTAssertEqual(SessionJumpService.route(for: side, useAccessibility: true),
                       .sidebar(bundle: "com.google.antigravity", title: "Parent",
                                side: AntigravitySideQuestion(id: "s", title: "Child", parentId: "p", parentTitle: "Parent"),
                                workspace: "/tmp/mock"))
        XCTAssertFalse(AXSidebarNavigator.matchesTitle(candidate: "Release 12", target: "Release 123"))
        XCTAssertNil(SessionJumpService.codexDeepLink(threadId: "../other", hostId: nil))
    }
}
