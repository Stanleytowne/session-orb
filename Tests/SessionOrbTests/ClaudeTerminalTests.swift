import Foundation
import XCTest
@testable import SessionOrb

final class ClaudeTerminalTests: XCTestCase {
    func testClaudeNeverActivatesAnUnrelatedTerminal() throws {
        let id = UUID()
        func route(_ source: String, _ raw: String, host: String? = nil) throws -> SessionJumpService.Route {
            var events = SessionEvents()
            let event = WebhookEventPayload(source: source, sessionId: raw, title: "Same title", workspace: nil,
                                            status: "running", detail: nil, hostId: host, timestamp: nil)
            XCTAssertTrue(events.receive(event))
            let row = try XCTUnwrap(events.merge([]).first)
            return SessionJumpService.route(for: row.jumpTarget, useAccessibility: false)
        }
        XCTAssertEqual(try route("claude", "claude-\(id)"), .claudeSession(id))
        XCTAssertEqual(try route("claude", "bad-id"), .unavailable)
        XCTAssertEqual(try route("claude", "claude-\(id)", host: "remote"), .unavailable)
        XCTAssertEqual(try route("custom", "other"), .activate("com.apple.Terminal"))
    }

    func testRegistryRequiresOneLiveProcessWithMatchingUUIDAndPID() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        func write(_ filename: String, _ pid: Int, _ session: UUID) throws {
            let row: [String: Any] = ["pid": pid, "sessionId": session.uuidString, "procStart": "start"]
            try JSONSerialization.data(withJSONObject: row).write(to: root.appendingPathComponent(filename))
        }
        func resolve() -> String? {
            ClaudeTerminal.terminal(for: id, directory: root) { pid, start in
                guard start == "start", pid != 12 else { return nil }
                return "/dev/ttys\(pid)"
            }
        }
        try write("10.json", 11, id)
        try write("11.json", 11, UUID())
        try write("12.json", 12, id)
        XCTAssertNil(resolve())
        try write("13.json", 13, id)
        XCTAssertEqual(resolve(), "/dev/ttys13")
        try write("14.json", 14, id)
        XCTAssertNil(resolve())
    }

    func testPaneMustBeUniqueLocalAndOnTheRightTTY() throws {
        let id = UUID().uuidString
        let pane: [String: Any] = ["id": id, "tty": "/dev/ttys010", "is_tmux": false]
        func resolve(_ panes: [[String: Any]]) throws -> String? {
            ClaudeTerminal.pane(for: "/dev/ttys010", in: try JSONSerialization.data(withJSONObject: panes))
        }
        var other = pane
        other["tty"] = "/dev/ttys020"
        other["id"] = UUID().uuidString
        XCTAssertNil(try resolve([other]))
        XCTAssertEqual(try resolve([other, pane]), id)
        XCTAssertNil(try resolve([pane, pane]))
        other = pane
        other["is_tmux"] = true
        XCTAssertNil(try resolve([other]))
        other = pane
        other["id"] = "--help"
        XCTAssertNil(try resolve([other]))
    }
}
