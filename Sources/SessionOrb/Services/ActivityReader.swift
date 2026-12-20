import Foundation

/// Constructed for one hover. Called serially off the UI thread. The cache and
/// excerpts are discarded on exit, and no transcript is written to disk.
final class ActivityReader {
    private static let tailLimit = 512 * 1024
    private let zstd: URL?
    private var cached: (URL, FileStamp, SessionActivity)?

    init(zstd: URL? = ActivityReader.installedZstd) {
        self.zstd = zstd
    }

    static var installedZstd: URL? {
        ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    func read(_ session: AgentSession) -> SessionActivity {
        let events = Array(session.recentActivity.suffix(SessionActivity.limit))
        guard let activity = localActivity(session) else { return SessionActivity(origin: .status, steps: events) }
        guard let last = activity.steps.last, let time = last.time else { return activity }

        // A desktop notification or hook can precede the next transcript flush.
        // Reconcile it on every read, even when the same file stamp is cached.
        let newer = events.filter { ($0.time ?? .distantPast).timeIntervalSince(time) > 1 }
        guard let latest = newer.last else { return activity }
        if let start = newer.lastIndex(where: { $0.kind == .start }) {
            return SessionActivity(origin: .status, steps: Array(newer[start...]))
        }
        if session.status.isActive, [.done, .reply, .stopped].contains(last.kind),
           newer.contains(where: { $0.kind == .progress }) {
            return SessionActivity(origin: .status, steps: newer)
        }
        if latest.kind != last.kind,
           (latest.kind == .question && session.status == .waitingApproval) ||
           (latest.kind == .error && session.status == .error) ||
           (latest.kind == .stopped && !session.status.isActive) {
            return SessionActivity(origin: activity.origin, steps: Array((activity.steps + [latest]).suffix(SessionActivity.limit)))
        }
        return activity
    }

    private func localActivity(_ session: AgentSession) -> SessionActivity? {
        guard let source = session.activitySource else { return nil }
        switch source {
        case .codex(let url), .antigravity(let url):
            return load(url, source: session.source)
        case .deepSeek(let projection, let sessions):
            if zstd != nil, let file = sessionFile(projection: projection, root: sessions),
               let activity = load(file, source: .deepseekHarness) { return activity }
            return load(projection, source: .deepseekHarness, summary: true)
        }
    }

    private func load(_ url: URL, source: SessionSource, summary: Bool = false) -> SessionActivity? {
        guard let stamp = FileStamp(url.path), stamp.size > 0 else { return nil }
        if let cached, cached.0 == url && cached.1 == stamp { return cached.2 }
        let steps: [ActivityStep]
        if summary {
            guard stamp.size <= 2 * 1024 * 1024, let data = try? Data(contentsOf: url) else { return nil }
            steps = ActivityParser.projection(data)
        } else if source == .deepseekHarness {
            guard let data = decompressTail(url, stamp: stamp) else { return nil }
            steps = ActivityParser.parse(data, source: source)
        } else {
            guard let data = stamp.tailData(of: url.path, maxBytes: UInt64(Self.tailLimit)) else { return nil }
            steps = ActivityParser.parse(data, source: source)
        }
        guard !steps.isEmpty else { return nil }
        let result = SessionActivity(origin: summary ? .summary : .transcript, steps: steps)
        cached = (url, stamp, result)
        return result
    }

    private func sessionFile(projection: URL, root: URL) -> URL? {
        let id = projection.deletingPathExtension().lastPathComponent
        guard !id.isEmpty, id != ".", id != "..",
              let groups = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
              ) else { return nil }
        let directory = root.resolvingSymlinksInPath().path + "/"
        for group in groups {
            let file = group.appendingPathComponent(id).appendingPathComponent("session.v4.jsonl.zstd")
            if FileManager.default.fileExists(atPath: file.path),
               file.resolvingSymlinksInPath().path.hasPrefix(directory) { return file }
        }
        return nil
    }

    /// DSH's detailed v4 log is a stream of Zstandard frames. Use an existing
    /// decoder when available, otherwise the native JSON projection still works.
    private func decompressTail(_ url: URL, stamp: FileStamp) -> Data? {
        guard let zstd, stamp.size <= 8 * 1024 * 1024,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = zstd
        process.arguments = ["-q", "-d", "-c", "-M32MB"]
        process.standardInput = file
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.environment = [:]
        do {
            try process.run()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) { [weak process] in
                if let process, process.isRunning { process.terminate() }
            }
            defer {
                try? pipe.fileHandleForReading.close()
                if process.isRunning {
                    process.terminate()
                    process.waitUntilExit()
                }
            }
            var tail = Data()
            var total = 0
            while let chunk = try pipe.fileHandleForReading.read(upToCount: 65_536), !chunk.isEmpty {
                total += chunk.count
                guard total <= 32 * 1024 * 1024 else { return nil }
                tail.append(chunk)
                if tail.count > Self.tailLimit { tail.removeFirst(tail.count - Self.tailLimit) }
            }
            process.waitUntilExit()
            return process.terminationStatus == 0 ? tail : nil
        } catch {
            return nil
        }
    }
}
