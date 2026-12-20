import Foundation
import SQLite3

/// Lightweight read-only SQLite3 wrapper that safely handles live WAL-mode databases
/// (like Antigravity's conversation_summaries.db and Codex's state_5.sqlite).
///
/// Strategy:
/// 1. Try opening directly in read-only URI mode (`mode=ro`) and probe with a lightweight query.
/// 2. If a WAL database is closed and has no sidecars, read the main file for this poll.
/// 3. Otherwise recover committed WAL frames in a private copy, never in the source database.
public final class SQLiteReader {
    private var db: OpaquePointer?
    private var tempDir: URL?

    public init?(path: String, immutable: Bool = false) {
        guard FileManager.default.fileExists(atPath: path) else { return nil }

        if immutable {
            guard let handle = Self.openURI(path: path, immutable: true) else { return nil }
            guard Self.probe(handle) else { sqlite3_close(handle); return nil }
            self.db = handle
            return
        }

        // 1. Fast path: direct read-only open + verify a query actually succeeds
        if let handle = Self.openURI(path: path, immutable: false) {
            if Self.probe(handle) {
                self.db = handle
                return
            }
            sqlite3_close(handle)
        }

        // A closed WAL database often refuses mode=ro when the shared-memory file
        // has been removed. Avoid copying the entire database on every refresh.
        if !FileManager.default.fileExists(atPath: path + "-wal"),
           !FileManager.default.fileExists(atPath: path + "-journal"),
           let handle = Self.openURI(path: path, immutable: true) {
            if Self.probe(handle) {
                self.db = handle
                return
            }
            sqlite3_close(handle)
        }

        if let (snapshotDir, handle) = Self.openViaSnapshotCopy(path: path) {
            if Self.probe(handle) {
                self.tempDir = snapshotDir
                self.db = handle
                return
            }
            sqlite3_close(handle)
            try? FileManager.default.removeItem(at: snapshotDir)
        }

        return nil
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    public func query(_ sql: String, rowHandler: (OpaquePointer) -> Void) {
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            rowHandler(stmt)
        }
    }

    public static func string(_ stmt: OpaquePointer, _ col: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: cStr)
    }

    public static func int64(_ stmt: OpaquePointer, _ col: Int32) -> Int64 {
        sqlite3_column_int64(stmt, col)
    }

    public static func double(_ stmt: OpaquePointer, _ col: Int32) -> Double {
        sqlite3_column_double(stmt, col)
    }

    private static func openURI(path: String, immutable: Bool) -> OpaquePointer? {
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let uri = immutable
            ? "file:\(encodedPath)?mode=ro&immutable=1"
            : "file:\(encodedPath)?mode=ro"
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        var handle: OpaquePointer?
        guard sqlite3_open_v2(uri, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        sqlite3_busy_timeout(handle, 150)
        return handle
    }

    private static func openViaSnapshotCopy(path: String) -> (URL, OpaquePointer)? {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("sessionorb-sql-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let dstDB = tempDir.appendingPathComponent("snapshot.db")
            try fm.copyItem(atPath: path, toPath: dstDB.path)

            // SQLite rebuilds the transient shared-memory index from the WAL.
            for suffix in ["-wal", "-journal"] {
                let sidecar = path + suffix
                if fm.fileExists(atPath: sidecar) {
                    try fm.copyItem(atPath: sidecar, toPath: dstDB.path + suffix)
                }
            }

            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
            guard sqlite3_open_v2(dstDB.path, &handle, flags, nil) == SQLITE_OK, let handle else {
                if let handle { sqlite3_close(handle) }
                try? fm.removeItem(at: tempDir)
                return nil
            }
            sqlite3_busy_timeout(handle, 150)
            return (tempDir, handle)
        } catch {
            try? fm.removeItem(at: tempDir)
            return nil
        }
    }

    private static func probe(_ db: OpaquePointer) -> Bool {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master LIMIT 1;", -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        let stepRC = sqlite3_step(stmt)
        return stepRC == SQLITE_ROW || stepRC == SQLITE_DONE
    }
}
