import AppKit
import Foundation

public struct CodexLogEvent: Equatable {
    public enum Kind: Equatable {
        case turnStarted
        case reasoningProgress(detail: String?)
        case waitingForUser(detail: String)
        case turnCompleted
        case turnInterrupted
    }

    public let timestamp: Date
    public let threadId: String
    public let kind: Kind

    public init(timestamp: Date, threadId: String, kind: Kind) {
        self.timestamp = timestamp
        self.threadId = threadId
        self.kind = kind
    }
}

public struct CodexLiveThreadState: Equatable {
    public let status: SessionStatus
    public let detail: String?
    public let lastEventAt: Date

    public init(status: SessionStatus, detail: String?, lastEventAt: Date) {
        self.status = status
        self.detail = detail
        self.lastEventAt = lastEventAt
    }
}

/// Reads Codex Desktop's local daily log files (`~/Library/Logs/com.openai.codex/YYYY/MM/DD/codex-desktop-*-t0-*.log`)
/// to track real-time turn lifecycle transitions (running, reasoning step summaries, waiting for question/approval,
/// turn complete, user interrupt) for BOTH local and remote SSH threads — purely from local files with zero Accessibility.
public final class CodexDesktopLogReader {
    private static let maxTailBytes: UInt64 = 1_500_000
    private static let runningSilenceTimeout: TimeInterval = 600   // 10 min tolerance for long tool/subagent steps
    private static let waitingSilenceTimeout: TimeInterval = 7200  // 2 h for unanswered user questions

    private struct CachedFileEvents {
        let size: UInt64
        let mtime: Date
        let events: [CodexLogEvent]
    }

    private let logsRoot: String
    private let isAppRunningProvider: () -> Bool
    private let cacheLock = NSLock()
    private var fileCache: [String: CachedFileEvents] = [:]

    public init(
        logsRoot: String = NSHomeDirectory() + "/Library/Logs/com.openai.codex",
        isAppRunningProvider: @escaping () -> Bool = {
            !NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").isEmpty
        }
    ) {
        self.logsRoot = logsRoot
        self.isAppRunningProvider = isAppRunningProvider
    }

    public func readLiveStates(now: Date = Date()) -> [String: CodexLiveThreadState] {
        let logFiles = discoverLatestSessionLogFiles(now: now)
        guard !logFiles.isEmpty else { return [:] }

        var allEvents: [CodexLogEvent] = []
        for path in logFiles {
            allEvents.append(contentsOf: readEvents(fromFile: path))
        }
        guard !allEvents.isEmpty else { return [:] }

        return Self.reduceStates(
            events: allEvents,
            now: now,
            isAppRunning: isAppRunningProvider()
        )
    }

    /// Discovers non-empty `codex-desktop-*-t0-*.log` files belonging to the most recent Codex Desktop session
    /// across today's and yesterday's log directories (checking both UTC and local calendar dates).
    private func discoverLatestSessionLogFiles(now: Date) -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: logsRoot) else { return [] }

        var candidateDirs: Set<String> = []
        for tz in [TimeZone(secondsFromGMT: 0)!, TimeZone.current] {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            for dayOffset in [0, -1] {
                if let date = cal.date(byAdding: .day, value: dayOffset, to: now) {
                    let comps = cal.dateComponents([.year, .month, .day], from: date)
                    if let y = comps.year, let m = comps.month, let d = comps.day {
                        let dir = String(format: "%@/%04d/%02d/%02d", logsRoot, y, m, d)
                        if fm.fileExists(atPath: dir) {
                            candidateDirs.insert(dir)
                        }
                    }
                }
            }
        }

        var filesWithMeta: [(path: String, name: String, mtime: Date, size: UInt64)] = []
        for dir in candidateDirs {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names {
                guard name.hasPrefix("codex-desktop-"),
                      name.contains("-t0-"),
                      name.hasSuffix(".log") else {
                    continue
                }
                let path = dir + "/" + name
                guard let attrs = try? fm.attributesOfItem(atPath: path),
                      let size = (attrs[.size] as? NSNumber)?.uint64Value, size > 0,
                      let mtime = attrs[.modificationDate] as? Date else {
                    continue
                }
                // Only inspect logs touched in the last 24h
                if now.timeIntervalSince(mtime) <= 86400 {
                    filesWithMeta.append((path, name, mtime, size))
                }
            }
        }

        guard !filesWithMeta.isEmpty else { return [] }
        filesWithMeta.sort { $0.mtime > $1.mtime }

        // Group by the newest session UUID so stale logs from prior app launches never cause ghost running states
        if let latestUUID = Self.extractSessionUUID(fromFileName: filesWithMeta[0].name) {
            let matching = filesWithMeta.filter { Self.extractSessionUUID(fromFileName: $0.name) == latestUUID }
            if !matching.isEmpty {
                return matching.map(\.path)
            }
        }

        return Array(filesWithMeta.prefix(6).map(\.path))
    }

    private func readEvents(fromFile path: String) -> [CodexLogEvent] {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value,
              let mtime = attrs[.modificationDate] as? Date else {
            return []
        }

        cacheLock.lock()
        if let cached = fileCache[path], cached.size == size, cached.mtime == mtime {
            cacheLock.unlock()
            return cached.events
        }
        cacheLock.unlock()

        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }

        let readBytes = min(size, Self.maxTailBytes)
        if size > readBytes {
            try? handle.seek(toOffset: size - readBytes)
        }
        guard let data = try? handle.readToEnd(),
              let text = String(data: data, encoding: .utf8) else {
            return []
        }

        let parsed = Self.parseLogEvents(from: text)

        cacheLock.lock()
        fileCache[path] = CachedFileEvents(size: size, mtime: mtime, events: parsed)
        if fileCache.count > 24 {
            fileCache.removeAll()
        }
        cacheLock.unlock()

        return parsed
    }

    /// Extracts all lifecycle events from a Codex Desktop log text chunk.
    public static func parseLogEvents(from text: String) -> [CodexLogEvent] {
        var events: [CodexLogEvent] = []
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallbackFormatter = ISO8601DateFormatter()
        fallbackFormatter.formatOptions = [.withInternetDateTime]

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            // Fast pre-filter before any timestamp or regex work
            let isHostManager = rawLine.contains("[host-app-server-manager]")
            let isNotification = rawLine.contains("[desktop-notifications]")
            guard isHostManager || isNotification else { continue }

            let line = String(rawLine)
            guard let spaceIdx = line.firstIndex(of: " ") else { continue }
            let tsStr = String(line[..<spaceIdx])
            guard let ts = formatter.date(from: tsStr) ?? fallbackFormatter.date(from: tsStr) else {
                continue
            }

            if isHostManager {
                if line.contains("Reasoning summary turn-start config resolved") {
                    if let tid = extractUUID(after: "conversationId=", in: line) {
                        events.append(CodexLogEvent(timestamp: ts, threadId: tid, kind: .turnStarted))
                    }
                } else if line.contains("Reasoning summary item completed") {
                    if let tid = extractUUID(after: "threadId=", in: line) {
                        let detail = extractReasoningSummary(from: line)
                        events.append(CodexLogEvent(timestamp: ts, threadId: tid, kind: .reasoningProgress(detail: detail)))
                    }
                } else if line.contains("Reasoning summary part added") {
                    if let tid = extractUUID(after: "\"threadId\":\"", in: line) {
                        events.append(CodexLogEvent(timestamp: ts, threadId: tid, kind: .reasoningProgress(detail: nil)))
                    }
                } else if line.contains("Sending turn interrupt") {
                    if let tid = extractUUID(after: "threadId=", in: line) {
                        events.append(CodexLogEvent(timestamp: ts, threadId: tid, kind: .turnInterrupted))
                    }
                }
            } else if isNotification {
                if line.contains("received turn-complete") || line.contains("kind=turn-complete") {
                    if let tid = extractUUID(after: "conversationId=", in: line) {
                        events.append(CodexLogEvent(timestamp: ts, threadId: tid, kind: .turnCompleted))
                    }
                } else if line.contains("kind=question") {
                    if let tid = extractUUID(after: "conversationId=", in: line) {
                        events.append(CodexLogEvent(timestamp: ts, threadId: tid, kind: .waitingForUser(detail: "等待你的回答")))
                    }
                } else if line.contains("kind=approval") || line.contains("kind=permission") {
                    if let tid = extractUUID(after: "conversationId=", in: line) {
                        events.append(CodexLogEvent(timestamp: ts, threadId: tid, kind: .waitingForUser(detail: "等待你的确认")))
                    }
                }
            }
        }

        return events
    }

    /// Chronologically reduces parsed log events into current per-thread states with staleness protection.
    public static func reduceStates(
        events: [CodexLogEvent],
        now: Date = Date(),
        isAppRunning: Bool = true
    ) -> [String: CodexLiveThreadState] {
        let sorted = events.sorted { $0.timestamp < $1.timestamp }
        var stateByThread: [String: CodexLiveThreadState] = [:]

        for event in sorted {
            let prev = stateByThread[event.threadId]
            switch event.kind {
            case .turnStarted:
                stateByThread[event.threadId] = CodexLiveThreadState(
                    status: .running,
                    detail: "思考中",
                    lastEventAt: event.timestamp
                )
            case .reasoningProgress(let detail):
                let resolvedDetail: String?
                if let detail, !detail.isEmpty {
                    resolvedDetail = detail
                } else if prev?.status == .running, let prevDetail = prev?.detail {
                    resolvedDetail = prevDetail
                } else {
                    resolvedDetail = "思考中"
                }
                stateByThread[event.threadId] = CodexLiveThreadState(
                    status: .running,
                    detail: resolvedDetail,
                    lastEventAt: event.timestamp
                )
            case .waitingForUser(let detail):
                stateByThread[event.threadId] = CodexLiveThreadState(
                    status: .waitingApproval,
                    detail: detail,
                    lastEventAt: event.timestamp
                )
            case .turnCompleted:
                stateByThread[event.threadId] = CodexLiveThreadState(
                    status: .done,
                    detail: nil,
                    lastEventAt: event.timestamp
                )
            case .turnInterrupted:
                stateByThread[event.threadId] = CodexLiveThreadState(
                    status: .done,
                    detail: "已中止",
                    lastEventAt: event.timestamp
                )
            }
        }

        // Apply staleness & app-liveness safety guards so nothing gets stuck as a ghost running item
        var finalized: [String: CodexLiveThreadState] = [:]
        for (tid, st) in stateByThread {
            let age = now.timeIntervalSince(st.lastEventAt)
            switch st.status {
            case .running:
                if !isAppRunning || age > runningSilenceTimeout {
                    finalized[tid] = CodexLiveThreadState(
                        status: age < 7200 ? .done : .idle,
                        detail: nil,
                        lastEventAt: st.lastEventAt
                    )
                } else {
                    finalized[tid] = st
                }
            case .waitingApproval:
                if !isAppRunning || age > waitingSilenceTimeout {
                    finalized[tid] = CodexLiveThreadState(
                        status: age < 7200 ? .done : .idle,
                        detail: nil,
                        lastEventAt: st.lastEventAt
                    )
                } else {
                    finalized[tid] = st
                }
            default:
                finalized[tid] = st
            }
        }
        return finalized
    }

    private static func extractSessionUUID(fromFileName name: String) -> String? {
        guard name.hasPrefix("codex-desktop-") else { return nil }
        let rest = name.dropFirst("codex-desktop-".count)
        guard rest.count >= 36 else { return nil }
        let candidate = String(rest.prefix(36))
        return UUID(uuidString: candidate) != nil ? candidate : nil
    }

    private static func extractUUID(after marker: String, in line: String) -> String? {
        guard let range = line.range(of: marker) else { return nil }
        let rest = line[range.upperBound...]
        guard rest.count >= 36 else { return nil }
        let candidate = String(rest.prefix(36))
        return UUID(uuidString: candidate) != nil ? candidate : nil
    }

    private static func extractReasoningSummary(from line: String) -> String? {
        guard let startRange = line.range(of: "summary=["),
              let endRange = line.range(of: "] summaryPartCount=", range: startRange.lowerBound..<line.endIndex) else {
            return nil
        }
        let arrayStr = String(line[startRange.lowerBound..<endRange.lowerBound].dropFirst("summary=".count)) + "]"
        guard let data = arrayStr.data(using: .utf8),
              let parts = try? JSONDecoder().decode([String].self, from: data),
              let last = parts.last else {
            return nil
        }
        let cleaned = last
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return cleaned.count > 36 ? String(cleaned.prefix(35)) + "…" : cleaned
    }
}
