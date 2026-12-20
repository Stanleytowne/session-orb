import Foundation
import SQLite3
import XCTest
@testable import SessionOrb

/// All simulated clients live under a fresh directory. No access to the user's app data.
final class TestFiles {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("orb test \(UUID())", isDirectory: true)
    let launch = "11111111-0000-7000-8888-111111111111"
    let thread = "22222222-0000-7000-8888-222222222222"

    deinit { try? FileManager.default.removeItem(at: root) }

    func url(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func write(_ text: String, to path: String) throws -> URL {
        let file = try url(path)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    func database(_ path: String, sql: String) throws {
        var db: OpaquePointer?
        let file = try url(path)
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }

    func logPath(now: Date) -> String {
        let formatted = ISO8601DateFormatter.string(from: now, timeZone: TimeZone(secondsFromGMT: 0)!, formatOptions: [.withFullDate])
        return "logs/" + formatted.replacingOccurrences(of: "-", with: "/") + "/codex-desktop-\(launch)-t0-main.log"
    }

    var logs: CodexDesktopLogReader {
        CodexDesktopLogReader(logsRoot: root.appendingPathComponent("logs").path, isAppRunningProvider: { true })
    }

    var codex: CodexAdapter { CodexAdapter(codexRoot: root.path, logReader: logs) }
}
