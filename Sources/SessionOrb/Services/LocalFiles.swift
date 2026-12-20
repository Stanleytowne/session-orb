import Foundation

/// Detect atomic replacements as well as writes to an existing file.
struct FileStamp: Equatable {
    let modified: Date
    let size: UInt64
    let inode: UInt64

    init?(_ path: String) {
        guard let info = try? FileManager.default.attributesOfItem(atPath: path),
              info[.type] as? FileAttributeType == .typeRegular,
              let modified = info[.modificationDate] as? Date,
              let size = info[.size] as? NSNumber else { return nil }
        self.modified = modified
        self.size = size.uint64Value
        self.inode = (info[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }

    /// A byte limit may land inside a multibyte character. Keep complete records after it.
    func tail(of path: String, maxBytes: UInt64 = 16_384) -> String? {
        tailData(of: path, maxBytes: maxBytes).map { String(decoding: $0, as: UTF8.self) }
    }

    func tailData(of path: String, maxBytes: UInt64) -> Data? {
        guard size > 0, let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let length = min(size, maxBytes)
        do {
            try handle.seek(toOffset: size - length)
            return try handle.read(upToCount: Int(length))
        } catch {
            return nil
        }
    }
}

/// Store only the parsed metadata. Failed reads are retried on the next poll.
final class LocalFileCache<Value> {
    private var entries: [String: (FileStamp, Value)] = [:]
    private let lock = NSLock()

    func value(at path: String, stamp: FileStamp, read: () -> Value?) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = entries[path], cached.0 == stamp { return cached.1 }
        guard let value = read() else {
            entries[path] = nil
            return nil
        }
        entries[path] = (stamp, value)
        return value
    }

    func retain(paths: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { paths.contains($0.key) }
    }
}
