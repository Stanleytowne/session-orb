import AppKit
import Combine
import Foundation

public enum SessionFilter: String, CaseIterable, Identifiable {
    case all = "近期"
    case active = "进行中"
    case codex = "Codex"
    case antigravity = "Antigravity"
    case dsh = "DSH"

    public var id: String { rawValue }

    public var source: SessionSource? {
        switch self {
        case .codex: return .codex
        case .antigravity: return .antigravity
        case .dsh: return .deepseekHarness
        case .all, .active: return nil
        }
    }
}

private struct WebhookOverride {
    let source: SessionSource
    let rawId: String
    var title: String?
    var workspace: String?
    var status: SessionStatus
    var detail: String?
    var hostId: String?
    var updatedAt: Date
}

public final class SessionStore: ObservableObject {
    public static let defaultMaxSessions = 8
    public static let defaultRecentWindow: TimeInterval = 24 * 3600
    public static let fallbackRecentWindow: TimeInterval = 72 * 3600
    private static let hiddenIdsStorageKey = "SessionOrb.hiddenSessionIds"
    private static let unreadStorageKey = "SessionOrb.unreadSessionTimestamps"
    private static let readStorageKey = "SessionOrb.manuallyReadTimestamps"

    @Published public private(set) var allSessions: [AgentSession] = []
    @Published public private(set) var sessions: [AgentSession] = []
    @Published public var selectedFilter: SessionFilter = .all
    @Published public private(set) var lastRefreshedAt: Date = Date()
    @Published public private(set) var hiddenSessionIds: Set<String> = []
    @Published public var showHiddenSessions: Bool = false

    private let adapters: [(adapter: any SessionAdapter, limit: Int)]
    private let userDefaults: UserDefaults
    private let pollQueue = DispatchQueue(label: "com.sessionorb.poll", qos: .utility)
    private let overrideLock = NSLock()
    private let readStateLock = NSLock()
    private var webhookOverrides: [String: WebhookOverride] = [:]
    private var previousStatuses: [String: SessionStatus] = [:]
    private var trackedUnreadTimestamps: [String: TimeInterval] = [:]
    private var manuallyReadTimestamps: [String: TimeInterval] = [:]
    private var timer: Timer?
    private var eventServer: LocalEventServer?

    public init(
        codexAdapter: CodexAdapter = CodexAdapter(),
        antigravityAdapter: AntigravityAdapter = AntigravityAdapter(),
        dshAdapter: DeepSeekHarnessAdapter = DeepSeekHarnessAdapter(),
        userDefaults: UserDefaults = .standard
    ) {
        self.adapters = [
            (codexAdapter, 12),
            (antigravityAdapter, 20),
            (dshAdapter, 10)
        ]
        self.userDefaults = userDefaults
        let saved = userDefaults.stringArray(forKey: Self.hiddenIdsStorageKey) ?? []
        self.hiddenSessionIds = Set(saved)
        self.trackedUnreadTimestamps = userDefaults.dictionary(forKey: Self.unreadStorageKey) as? [String: TimeInterval] ?? [:]
        self.manuallyReadTimestamps = userDefaults.dictionary(forKey: Self.readStorageKey) as? [String: TimeInterval] ?? [:]
    }

    public func hideSession(id: String) {
        hiddenSessionIds.insert(id)
        persistHiddenIds()
        recomputeVisibleSessions()
    }

    public func unhideSession(id: String) {
        hiddenSessionIds.remove(id)
        persistHiddenIds()
        if hiddenSessionIds.isEmpty {
            showHiddenSessions = false
        }
        recomputeVisibleSessions()
    }

    public func unhideAllSessions() {
        hiddenSessionIds.removeAll()
        showHiddenSessions = false
        persistHiddenIds()
        recomputeVisibleSessions()
    }

    public func isHidden(_ session: AgentSession) -> Bool {
        hiddenSessionIds.contains(session.id)
    }

    public func markAsRead(_ session: AgentSession, now: Date = Date()) {
        let readEpoch = max(now.timeIntervalSince1970, session.updatedAt.timeIntervalSince1970)
        readStateLock.lock()
        trackedUnreadTimestamps.removeValue(forKey: session.id)
        manuallyReadTimestamps[session.id] = readEpoch
        previousStatuses[session.id] = .done
        persistReadStateLocked(now: now)
        readStateLock.unlock()

        allSessions = allSessions.map { item in
            var copy = item
            if copy.id == session.id && copy.status == .unread {
                copy.status = now.timeIntervalSince(copy.updatedAt) < 7200 ? .done : .idle
            }
            if !copy.sideChats.isEmpty {
                copy.sideChats = copy.sideChats.map { child in
                    guard child.id == session.id && child.status == .unread else { return child }
                    var c = child
                    c.status = now.timeIntervalSince(c.updatedAt) < 7200 ? .done : .idle
                    return c
                }
            }
            return copy
        }.sorted(by: AgentSession.sortOrder)
        recomputeVisibleSessions()
    }

    public func markAllAsRead(now: Date = Date()) {
        let unreadItems = (allSessions + allSessions.flatMap(\.sideChats)).filter { $0.status == .unread }
        guard !unreadItems.isEmpty else { return }

        readStateLock.lock()
        for item in unreadItems {
            let readEpoch = max(now.timeIntervalSince1970, item.updatedAt.timeIntervalSince1970)
            trackedUnreadTimestamps.removeValue(forKey: item.id)
            manuallyReadTimestamps[item.id] = readEpoch
            previousStatuses[item.id] = .done
        }
        persistReadStateLocked(now: now)
        readStateLock.unlock()

        allSessions = allSessions.map { item in
            var copy = item
            if copy.status == .unread {
                copy.status = now.timeIntervalSince(copy.updatedAt) < 7200 ? .done : .idle
            }
            if !copy.sideChats.isEmpty {
                copy.sideChats = copy.sideChats.map { child in
                    guard child.status == .unread else { return child }
                    var c = child
                    c.status = now.timeIntervalSince(c.updatedAt) < 7200 ? .done : .idle
                    return c
                }
            }
            return copy
        }.sorted(by: AgentSession.sortOrder)
        recomputeVisibleSessions()
    }

    private func persistReadStateLocked(now: Date) {
        let cutoff = now.timeIntervalSince1970 - 48 * 3600
        trackedUnreadTimestamps = trackedUnreadTimestamps.filter { $0.value >= cutoff }
        manuallyReadTimestamps = manuallyReadTimestamps.filter { $0.value >= cutoff }
        userDefaults.set(trackedUnreadTimestamps, forKey: Self.unreadStorageKey)
        userDefaults.set(manuallyReadTimestamps, forKey: Self.readStorageKey)
    }

    /// Applies cross-client "completed & unread" tracking (running/waiting -> done) and
    /// reconciles with native unread flags (e.g. Codex) and user read actions.
    public func applyUnreadTracking(to items: [AgentSession], now: Date = Date()) -> [AgentSession] {
        readStateLock.lock()
        var dirty = false
        let updated = items.map { item -> AgentSession in
            var parent = resolveUnreadState(for: item, now: now, dirty: &dirty)
            if !parent.sideChats.isEmpty {
                parent.sideChats = parent.sideChats.map { child in
                    resolveUnreadState(for: child, now: now, dirty: &dirty)
                }.sorted(by: AgentSession.sortOrder)
            }
            return parent
        }
        if dirty {
            persistReadStateLocked(now: now)
        }
        readStateLock.unlock()
        return updated
    }

    private func resolveUnreadState(
        for session: AgentSession,
        now: Date,
        dirty: inout Bool
    ) -> AgentSession {
        var copy = session
        let id = copy.id
        let prev = previousStatuses[id]
        let updatedEpoch = copy.updatedAt.timeIntervalSince1970
        let readEpoch = manuallyReadTimestamps[id] ?? 0

        if copy.status.isActive {
            if trackedUnreadTimestamps.removeValue(forKey: id) != nil {
                dirty = true
            }
        } else if copy.status == .unread {
            if readEpoch >= updatedEpoch - 2 {
                // User already clicked/marked this completion as read in SessionOrb
                copy.status = now.timeIntervalSince(copy.updatedAt) < 7200 ? .done : .idle
            }
        } else if copy.status == .done || copy.status == .idle {
            if prev?.isActive == true {
                // Just transitioned from running/waiting to done -> mark unread!
                let completionEpoch = max(now.timeIntervalSince1970, updatedEpoch)
                if readEpoch < completionEpoch - 2 {
                    trackedUnreadTimestamps[id] = completionEpoch
                    copy.status = .unread
                    dirty = true
                }
            } else if prev == .unread && copy.source == .codex && trackedUnreadTimestamps[id] == nil {
                // Native Codex unread was cleared inside Codex Desktop -> stay done
            } else if let trackedTs = trackedUnreadTimestamps[id] {
                let isExpired = now.timeIntervalSince1970 - trackedTs > Self.defaultRecentWindow
                let isRead = readEpoch >= trackedTs - 2
                if isExpired || isRead {
                    trackedUnreadTimestamps.removeValue(forKey: id)
                    dirty = true
                } else {
                    copy.status = .unread
                }
            }
        }

        previousStatuses[id] = copy.status
        return copy
    }

    private func persistHiddenIds() {
        userDefaults.set(Array(hiddenSessionIds).sorted(), forKey: Self.hiddenIdsStorageKey)
    }

    private func applyHiddenFilter(to list: [AgentSession]) -> [AgentSession] {
        if showHiddenSessions {
            return list
        }
        return list.compactMap { session in
            guard !hiddenSessionIds.contains(session.id) else { return nil }
            var copy = session
            copy.sideChats = session.sideChats.filter { !hiddenSessionIds.contains($0.id) }
            return copy
        }
    }

    private func recomputeVisibleSessions() {
        let pool = applyHiddenFilter(to: allSessions)
        sessions = Self.selectRelevantSessions(pool)
    }

    public func start() {
        let debugEnabled = ProcessInfo.processInfo.environment["SESSION_ORB_DEBUG"] == "1"
        let server = LocalEventServer(
            onEvent: { [weak self] payload in
                self?.handleWebhook(payload)
            },
            onDebug: debugEnabled ? { [weak self] in
                self?.buildDebugJSON() ?? "{}"
            } : nil
        )
        server.start()
        self.eventServer = server

        refreshNow()

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            self?.refreshNow()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        eventServer?.stop()
        eventServer = nil
    }

    public func refreshNow() {
        pollQueue.async { [weak self] in
            guard let self else { return }
            let fetched = self.adapters.flatMap { entry in
                entry.adapter.fetchSessions(limit: entry.limit)
            }

            let merged = self.mergeWithWebhooks(fetched)
            let tracked = self.applyUnreadTracking(to: merged)
            let sortedAll = tracked.sorted(by: AgentSession.sortOrder)

            DispatchQueue.main.async {
                self.allSessions = sortedAll
                self.recomputeVisibleSessions()
                self.lastRefreshedAt = Date()
            }
        }
    }

    /// Keeps only active sessions (waiting/running/error) plus recently used sessions
    /// within the last 24h (falling back to up to 4 within 72h if very quiet), capped cleanly.
    public static func selectRelevantSessions(
        _ all: [AgentSession],
        now: Date = Date(),
        maxCount: Int = SessionStore.defaultMaxSessions,
        recentWindow: TimeInterval = SessionStore.defaultRecentWindow
    ) -> [AgentSession] {
        let sorted = all.sorted(by: AgentSession.sortOrder)
        let priority = sorted.filter { $0.effectiveStatus.needsAttention }
        let rest = sorted.filter { !$0.effectiveStatus.needsAttention }

        let recent24h = rest.filter { now.timeIntervalSince($0.effectiveUpdatedAt) <= recentWindow }
        var combined = priority + recent24h

        if combined.count < 3 {
            let fallback = rest.filter {
                let age = now.timeIntervalSince($0.effectiveUpdatedAt)
                return age > recentWindow && age <= fallbackRecentWindow
            }
            let needed = max(0, 4 - combined.count)
            combined.append(contentsOf: fallback.prefix(needed))
        }

        // Never drop active or unread sessions even if there are more than maxCount
        let limit = max(maxCount, priority.count)
        return Array(combined.prefix(limit))
    }

    public func handleWebhook(_ payload: WebhookEventPayload) {
        let source: SessionSource
        switch payload.source.lowercased() {
        case "codex": source = .codex
        case "antigravity", "agy": source = .antigravity
        case "dsh", "deepseek", "deepseek-harness", "deepseekharness": source = .deepseekHarness
        default: source = .custom
        }

        let status = SessionStatus(rawValue: payload.status.lowercased()) ?? .running
        let key = "\(source.rawValue):\(payload.sessionId)"
        let timestamp = payload.timestamp.map { Date(timeIntervalSince1970: $0) } ?? Date()

        overrideLock.lock()
        webhookOverrides[key] = WebhookOverride(
            source: source,
            rawId: payload.sessionId,
            title: payload.title,
            workspace: payload.workspace,
            status: status,
            detail: payload.detail,
            hostId: payload.hostId,
            updatedAt: timestamp
        )
        overrideLock.unlock()

        refreshNow()
    }

    private func mergeWithWebhooks(_ polled: [AgentSession]) -> [AgentSession] {
        let now = Date()
        overrideLock.lock()
        webhookOverrides = webhookOverrides.filter { _, ov in
            now.timeIntervalSince(ov.updatedAt) < 900
        }
        let snapshot = webhookOverrides
        overrideLock.unlock()

        var byId: [String: AgentSession] = [:]
        for item in polled {
            byId[item.id] = item
        }

        for (key, ov) in snapshot {
            if var existing = byId[key] {
                if ov.updatedAt >= existing.updatedAt.addingTimeInterval(-5) {
                    existing.status = ov.status
                    if let detail = ov.detail, !detail.isEmpty {
                        existing.detail = detail
                    }
                    if let title = ov.title, !title.isEmpty, existing.title.hasPrefix("Antigravity") || existing.title.hasPrefix("Codex") {
                        existing.title = AgentSession.cleanTitle(title, fallback: existing.title)
                    }
                    existing.updatedAt = max(existing.updatedAt, ov.updatedAt)
                    byId[key] = existing
                }
            } else {
                let workspaceName = ov.workspace.map { URL(fileURLWithPath: $0).lastPathComponent }
                let title = AgentSession.cleanTitle(
                    ov.title ?? "",
                    fallback: workspaceName ?? "\(ov.source.displayName) 会话"
                )
                let target: JumpTarget
                switch ov.source {
                case .codex:
                    target = .codexThread(id: ov.rawId, hostId: ov.hostId)
                case .antigravity:
                    target = .antigravityConversation(id: ov.rawId, title: title, workspacePath: ov.workspace)
                case .deepseekHarness:
                    target = .deepseekHarnessSession(id: ov.rawId, title: title, workspacePath: ov.workspace)
                case .custom:
                    target = .bundleIdentifier("com.apple.Terminal", windowHint: workspaceName)
                }
                byId[key] = AgentSession(
                    id: key,
                    rawId: ov.rawId,
                    source: ov.source,
                    title: title,
                    subtitle: workspaceName,
                    workspace: ov.workspace,
                    status: ov.status,
                    detail: ov.detail,
                    isRemote: ov.hostId != nil && ov.hostId != "local",
                    remoteHostLabel: ov.hostId,
                    updatedAt: ov.updatedAt,
                    jumpTarget: target
                )
            }
        }

        return Array(byId.values)
    }

    public var filteredSessions: [AgentSession] {
        let visiblePool = applyHiddenFilter(to: allSessions)

        switch selectedFilter {
        case .all:
            return Self.selectRelevantSessions(visiblePool)
        case .active:
            return visiblePool.filter { $0.effectiveStatus.isActive || $0.effectiveStatus == .error }
        case .codex:
            return Self.selectRelevantSessions(visiblePool.filter { $0.source == .codex })
        case .antigravity:
            return Self.selectRelevantSessions(visiblePool.filter { $0.source == .antigravity })
        case .dsh:
            return Self.selectRelevantSessions(visiblePool.filter { $0.source == .deepseekHarness })
        }
    }

    private var flattenedVisibleSessions: [AgentSession] {
        sessions + sessions.flatMap(\.sideChats)
    }

    private func buildDebugJSON() -> String {
        let trusted = AXSidebarNavigator.hasAccessibilityPermission()
        var agyDump: [String] = []
        var agyParsed: [[String: Any]] = []
        if let agy = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity").first {
            agyDump = AXSidebarNavigator.shared.debugDumpSidebar(pid: agy.processIdentifier)
            agyParsed = AXSidebarNavigator.shared.readSidebarConversations(pid: agy.processIdentifier, limit: 15).map { item in
                [
                    "title": item.title,
                    "statusHint": item.statusHint?.rawValue ?? "nil",
                    "remoteHost": item.remoteHostLabel ?? "",
                    "relTime": item.relativeTimeText ?? "",
                    "isPinned": item.isPinned
                ]
            }
        }
        let visibleSummary: [[String: Any]] = sessions.map { s in
            [
                "id": s.id,
                "source": s.source.rawValue,
                "title": s.title,
                "subtitle": s.subtitle ?? "",
                "status": s.status.rawValue,
                "isRemote": s.isRemote,
                "relativeTime": s.relativeTimeText,
                "sideChats": s.sideChats.map { c in
                    ["id": c.id, "title": c.title, "status": c.status.rawValue, "relativeTime": c.relativeTimeText]
                }
            ]
        }
        let payload: [String: Any] = [
            "accessibilityTrusted": trusted,
            "visibleSessions": visibleSummary,
            "sidebarParsed": agyParsed,
            "lastJumpTrace": AXSidebarNavigator.shared.lastTrace,
            "antigravitySidebar": agyDump
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    public var visibleHiddenCount: Int {
        let allIds = allSessions.map(\.id) + allSessions.flatMap { $0.sideChats.map(\.id) }
        return allIds.filter { hiddenSessionIds.contains($0) }.count
    }

    public var waitingCount: Int {
        flattenedVisibleSessions.filter { $0.status == .waitingApproval }.count
    }

    public var runningCount: Int {
        flattenedVisibleSessions.filter { $0.status == .running }.count
    }

    public var unreadCount: Int {
        flattenedVisibleSessions.filter { $0.status == .unread }.count
    }

    public var aggregateStatus: SessionStatus {
        if waitingCount > 0 { return .waitingApproval }
        if runningCount > 0 { return .running }
        if unreadCount > 0 { return .unread }
        if flattenedVisibleSessions.contains(where: { $0.status == .error }) { return .error }
        if flattenedVisibleSessions.contains(where: { $0.status == .done }) { return .done }
        return .idle
    }

    public var activeSummaryText: String {
        var parts: [String] = []
        if waitingCount > 0 { parts.append("\(waitingCount) 等确认") }
        if runningCount > 0 { parts.append("\(runningCount) 运行中") }
        if unreadCount > 0 { parts.append("\(unreadCount) 待查收") }
        if parts.isEmpty {
            return "近 24 小时 · \(sessions.count) 项"
        }
        return parts.joined(separator: " · ")
    }
}
