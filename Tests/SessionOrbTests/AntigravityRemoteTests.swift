import Foundation
import XCTest
@testable import SessionOrb

final class AntigravityRemoteTests: XCTestCase {
    private let box = "11111111-1111-4111-8111-111111111111"
    private let other = "22222222-2222-4222-8222-222222222222"

    private func remoteID(_ n: Int = 1, on host: String? = nil) -> String {
        "rc~\(host ?? box)-v2~aaaaaaaa-aaaa-4aaa-8aaa-" + String(format: "%012d", n)
    }

    private func row(_ n: Int, name: String = "Build docs", host: String? = nil, age: String? = nil,
                     server: String? = nil) throws -> SidebarConversationItem {
        let text = [name, host, age].compactMap { $0 }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:4321/c/\(remoteID(n, on: server))"))
        let attributes = AXElementHelpers.RowAttributes(
            labels: [name, "Archive conversation", "More options"], staticText: text, hasRowActions: true,
            remoteID: AXSidebarScanner.remoteConversationID(url), linkTitle: name, linkCount: 1
        )
        return try XCTUnwrap(AXSidebarScanner.verifiedRow(attributes, yPosition: CGFloat(n * 35), excluded: []))
    }

    private func store() throws -> SessionStore {
        let name = "SessionOrbTests.sidebar.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return SessionStore(userDefaults: defaults)
    }

    func testLoopbackLinksKeepOnlyTheRemoteID() {
        let id = remoteID()
        let encoded = id.replacingOccurrences(of: "~", with: "%7E")
        XCTAssertEqual(AXSidebarScanner.remoteConversationID("http://127.0.0.1:2030/c/\(id)?project=unused"), id)
        XCTAssertEqual(AXSidebarScanner.remoteConversationID("https://localhost/c/\(encoded)#ignored"), id)
        for address in [
            "https://example.org/c/\(id)", "http://localhost.example.org/c/\(id)",
            "http://example.org@localhost/c/\(id)", "file://localhost/c/\(id)",
            "http://localhost/c/\(other)?project=\(id)", "http://localhost/?project=\(id)",
            "http://localhost/c/rc~devbox~\(box)", "http://localhost/c/rc~\(box)-v2~x",
            "http://localhost/c/rc~\(box)-v-1~\(other)", "http://localhost/c/\(id)/extra"
        ] {
            XCTAssertNil(AXSidebarScanner.remoteConversationID(address), address)
        }
    }

    func testProjectRowWithoutHostLabelAppearsInActiveAndBadge() throws {
        let item = try row(1)
        XCTAssertTrue(item.isRemoteHint)
        XCTAssertNil(item.remoteHostLabel)
        XCTAssertEqual(item.statusHint, .running)
        let store = try store()
        store.receiveSidebar(.rows([item]))
        XCTAssertEqual(store.runningCount, 1)
        XCTAssertEqual(store.sessions.first?.rawId, remoteID())
        XCTAssertEqual(store.sessions.first?.isRemote, true)
        store.selectedFilter = .active
        XCTAssertEqual(store.filteredSessions.map(\.title), ["Build docs"])
        store.receiveSidebar(.rows([try row(1, age: "now")]))
        XCTAssertEqual(store.runningCount, 0)
        XCTAssertTrue(store.filteredSessions.isEmpty)
        store.receiveSidebar(.unavailable)
        XCTAssertTrue(store.allSessions.isEmpty)
    }

    func testVerifiedShortTitlesAreNotMisreadAsActionsOrStatus() throws {
        let item = try row(1, name: "构建")
        XCTAssertEqual(item.title, "构建")
        XCTAssertNil(item.remoteHostLabel)
        XCTAssertEqual(item.statusHint, .running)
        XCTAssertEqual(try row(2, name: "2m").statusHint, .running)
        XCTAssertEqual(try row(3, name: "Waiting for approval", age: "3h").statusHint, .idle)
    }

    func testRevokingAccessRemovesOnlyTheRemoteSignals() throws {
        let store = try store()
        store.refreshAccessibilityPermission { true }
        store.receiveLocalSessions([
            AgentSession(id: "codex:test", rawId: "test", source: .codex, title: "Local",
                         status: .running, updatedAt: Date(), jumpTarget: .codexThread(id: "test", hostId: nil))
        ])
        store.receiveSidebar(.rows([try row(1)]))
        XCTAssertEqual(store.runningCount, 2)
        store.refreshAccessibilityPermission { false }
        XCTAssertEqual(store.sessions.map(\.id), ["codex:test"])
        XCTAssertEqual(store.runningCount, 1)
    }

    func testRemoteLinkAloneCannotPromoteAProjectHeadingOrPartialRow() {
        var attributes = AXElementHelpers.RowAttributes(
            labels: ["Project options"], staticText: ["Demo"], hasRowActions: true, remoteID: remoteID(), linkCount: 1
        )
        func read() -> SidebarConversationItem? {
            AXSidebarScanner.verifiedRow(attributes, yPosition: 4, excluded: [])
        }
        XCTAssertNil(read())
        attributes.labels = []
        attributes.linkCount = 2
        XCTAssertNil(read())
        attributes.linkCount = 1
        attributes.complete = false
        XCTAssertNil(read())
        attributes.complete = true
        attributes.hasRowActions = false
        XCTAssertNil(read())
    }

    func testLiveRowsSurvivePinnedHistoryAndScanLimits() throws {
        let old = try (1...30).map { try row($0, name: "Pinned \($0)", age: "8h") }
        let live = try (31...39).map { try row($0, name: "Active \($0)") }
        let items = AXSidebarScanner.selectedRows(old + live, limit: 24)
        XCTAssertEqual(items.count, 24)
        XCTAssertEqual(AXSidebarScanner.selectedRows(old + live, limit: 5), live)
        let store = try store()
        store.receiveSidebar(.rows(items))
        XCTAssertEqual(store.runningCount, 9)
        XCTAssertEqual(Set(store.sessions.map(\.rawId)), Set(live.compactMap(\.remoteID)))
    }

    func testRemoteAndLocalTwinsAreDistinctAndRepeatedLinksAreDeduplicated() throws {
        let local = AgentSession(id: "antigravity:\(box)", rawId: box, source: .antigravity,
                                 title: "Build docs", status: .done, updatedAt: Date(),
                                 jumpTarget: .antigravityConversation(id: box, title: "Build docs", workspacePath: nil))
        let first = try row(1), second = try row(1, server: other)
        let store = try store()
        store.receiveLocalSessions([local])
        store.receiveSidebar(.rows(AXSidebarScanner.selectedRows([first, second, first], limit: 24)))
        XCTAssertEqual(store.allSessions.count, 3)
        XCTAssertEqual(store.runningCount, 2)
        XCTAssertEqual(Set(store.allSessions.map(\.id)).count, 3)
        store.handleWebhook(WebhookEventPayload(source: "agy", sessionId: remoteID(), title: "New title",
                                                workspace: nil, status: "running", detail: nil, hostId: nil, timestamp: nil))
        XCTAssertEqual(store.allSessions.count, 3)
        XCTAssertEqual(store.runningCount, 2)
    }

    func testProjectHostIsSharedOnlyOnTheSameUnambiguousConnection() throws {
        var sidebar = AntigravitySidebar()
        let pinned = try row(1, name: "Pinned docs", host: "lab", age: "1h")
        let child = try row(2), different = try row(3, server: other)
        sidebar.update(.rows([child, pinned, different]), excluding: [])
        func host(_ number: Int) -> String? {
            sidebar.sessions.first(where: { $0.rawId == remoteID(number) })?.remoteHostLabel
        }
        XCTAssertEqual(host(2), "lab")
        XCTAssertNil(sidebar.sessions.first(where: { $0.rawId == different.remoteID })?.remoteHostLabel)
        let conflict = try row(4, name: "Other task", host: "other-lab", age: "4m")
        sidebar.update(.rows([pinned, child, conflict]), excluding: [])
        XCTAssertNil(host(2))
    }

    func testOldHiddenKeyStillHidesPinnedTaskAndCanBeUndone() throws {
        let store = try store()
        let previous = "antigravity:remote:lab:build docs"
        store.hideSession(id: previous)
        let item = try row(1, host: "lab")
        store.receiveSidebar(.rows([item]))
        XCTAssertTrue(store.sessions.isEmpty)
        let existing = try XCTUnwrap(store.allSessions.first)
        XCTAssertTrue(store.isHidden(existing))
        store.unhideSession(id: existing.id)
        XCTAssertEqual(store.runningCount, 1)
        store.receiveSidebar(.rows([try row(1, name: "Renamed docs")]))
        XCTAssertEqual(store.sessions.first?.id, existing.id)
    }
}
