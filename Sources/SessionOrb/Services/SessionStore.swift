import AppKit
import Combine
import Foundation

public enum SessionFilter: String, CaseIterable, Identifiable {
    case all
    case active
    case codex = "Codex"
    case antigravity = "Antigravity"
    case dsh = "DSH"

    public var id: String { rawValue }

    func title(in language: AppLanguage) -> String {
        switch self {
        case .all: return language[.recent]
        case .active: return language[.active]
        default: return rawValue
        }
    }

    public var source: SessionSource? {
        switch self {
        case .codex: return .codex
        case .antigravity: return .antigravity
        case .dsh: return .deepseekHarness
        case .all, .active: return nil
        }
    }
}

public final class SessionStore: ObservableObject {
    public static let defaultMaxSessions = 8
    public static let defaultRecentWindow: TimeInterval = 24 * 3600
    public static let fallbackRecentWindow: TimeInterval = 72 * 3600
    private static let languageKey = "SessionOrb.language"
    private static let hoverStorageKey = "SessionOrb.showActivityOnHover"
    private static let accessibilityStorageKey = "SessionOrb.useAccessibility"
    private static let setupDismissedKey = "SessionOrb.didDismissSetup"
    private static let hiddenIdsStorageKey = "SessionOrb.hiddenSessionIds"
    private static let unreadStorageKey = "SessionOrb.unreadSessionTimestamps"
    private static let readStorageKey = "SessionOrb.manuallyReadTimestamps"

    @Published public private(set) var allSessions: [AgentSession] = []
    @Published public private(set) var sessions: [AgentSession] = []
    @Published public var selectedFilter: SessionFilter = .all
    @Published private(set) var notice: OrbText?
    @Published var languageChoice: LanguageChoice {
        didSet {
            userDefaults.set(languageChoice.rawValue, forKey: Self.languageKey)
            language = languageChoice.resolved()
        }
    }
    @Published private(set) var language: AppLanguage
    private var localeObservation: AnyCancellable?
    @Published public private(set) var hasLoaded = false
    @Published public private(set) var accessibilityTrusted = false
    @Published public private(set) var useAccessibility: Bool
    @Published var showActivityOnHover: Bool {
        didSet { userDefaults.set(showActivityOnHover, forKey: Self.hoverStorageKey) }
    }
    var showPermissionHint: Bool {
        useAccessibility && !accessibilityTrusted && (selectedFilter == .antigravity || selectedFilter == .dsh)
    }
    public var canUseAccessibility: Bool { useAccessibility && accessibilityTrusted }
    var shouldShowSetupOnLaunch: Bool {
        useAccessibility && !accessibilityTrusted && !userDefaults.bool(forKey: Self.setupDismissedKey)
    }

    func dismissSetup() {
        userDefaults.set(true, forKey: Self.setupDismissedKey)
    }
    @Published public private(set) var hiddenSessionIds: Set<String> = []
    @Published public var showHiddenSessions: Bool = false

    private let adapters: [(adapter: any SessionAdapter, limit: Int)]
    private let userDefaults: UserDefaults
    private let pollQueue = DispatchQueue(label: "com.sessionorb.poll", qos: .utility)
    private let sidebarQueue = DispatchQueue(label: "com.sessionorb.sidebar", qos: .utility)
    private var pollInFlight = false
    private var refreshPending = false
    private var sidebarInFlight = false
    private var nextSidebarScan = Date.distantPast
    private var sidebar = AntigravitySidebar()
    private var localSessions: [AgentSession] = []
    private var events = SessionEvents()
    private var previousStatuses: [String: (status: SessionStatus, updatedAt: Date)] = [:]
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
        let choice = LanguageChoice(rawValue: userDefaults.string(forKey: Self.languageKey) ?? "") ?? .system
        self.languageChoice = choice
        self.language = choice.resolved()
        self.showActivityOnHover = userDefaults.object(forKey: Self.hoverStorageKey) as? Bool ?? true
        self.useAccessibility = userDefaults.object(forKey: Self.accessibilityStorageKey) as? Bool ?? true
        let saved = userDefaults.stringArray(forKey: Self.hiddenIdsStorageKey) ?? []
        self.hiddenSessionIds = Set(saved)
        self.trackedUnreadTimestamps = userDefaults.dictionary(forKey: Self.unreadStorageKey) as? [String: TimeInterval] ?? [:]
        self.manuallyReadTimestamps = userDefaults.dictionary(forKey: Self.readStorageKey) as? [String: TimeInterval] ?? [:]
        localeObservation = NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.languageChoice == .system else { return }
                self.language = self.languageChoice.resolved()
            }
    }

    func showNotice(_ text: OrbText) {
        notice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.notice == text { self?.notice = nil }
        }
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
        guard session.status == .unread else { return }
        acknowledge([session], now: now)
    }

    public func markAllAsRead(now: Date = Date()) {
        acknowledge(flattenedVisibleSessions.filter { $0.status == .unread }, now: now)
    }

    private func acknowledge(_ items: [AgentSession], now: Date) {
        guard !items.isEmpty else { return }
        for item in items {
            trackedUnreadTimestamps[item.id] = nil
            manuallyReadTimestamps[item.id] = max(now.timeIntervalSince1970, item.updatedAt.timeIntervalSince1970)
            previousStatuses[item.id] = (.done, item.updatedAt)
        }
        persistReadState(now: now)
        let ids = Set(items.map(\.id))
        func update(_ item: AgentSession) -> AgentSession {
            var row = item
            if ids.contains(row.id), row.status == .unread {
                row.status = now.timeIntervalSince(row.updatedAt) < 7200 ? .done : .idle
            }
            row.sideChats = row.sideChats.map(update).sorted(by: AgentSession.sortOrder)
            return row
        }
        allSessions = allSessions.map(update).sorted(by: AgentSession.sortOrder)
        recomputeVisibleSessions()
    }

    private func persistReadState(now: Date) {
        let cutoff = now.timeIntervalSince1970 - 48 * 3600
        trackedUnreadTimestamps = trackedUnreadTimestamps.filter { $0.value >= cutoff }
        manuallyReadTimestamps = manuallyReadTimestamps.filter { $0.value >= cutoff }
        userDefaults.set(trackedUnreadTimestamps, forKey: Self.unreadStorageKey)
        userDefaults.set(manuallyReadTimestamps, forKey: Self.readStorageKey)
    }

    /// Applies cross-client "completed & unread" tracking (running/waiting -> done) and
    /// reconciles with native unread flags (e.g. Codex) and user read actions.
    public func applyUnreadTracking(to items: [AgentSession], now: Date = Date()) -> [AgentSession] {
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
        let currentIDs = Set(items.map(\.id) + items.flatMap { $0.sideChats.map(\.id) })
        previousStatuses = previousStatuses.filter { currentIDs.contains($0.key) }
        if dirty { persistReadState(now: now) }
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

        if copy.status.isActive || copy.status == .error || !copy.canInferUnread || copy.status == .unread {
            if trackedUnreadTimestamps.removeValue(forKey: id) != nil {
                dirty = true
            }
        }
        if copy.status == .unread {
            if readEpoch >= updatedEpoch - 2 {
                // User already clicked/marked this completion as read in SessionOrb
                copy.status = now.timeIntervalSince(copy.updatedAt) < 7200 ? .done : .idle
            }
        } else if copy.canInferUnread && (copy.status == .done || copy.status == .idle) {
            if let prev, prev.status.isActive, copy.status == .done,
               copy.updatedAt >= prev.updatedAt.addingTimeInterval(-1) {
                // Just transitioned from running/waiting to done -> mark unread!
                let completionEpoch = max(now.timeIntervalSince1970, updatedEpoch)
                if readEpoch < completionEpoch - 2 {
                    trackedUnreadTimestamps[id] = completionEpoch
                    copy.status = .unread
                    dirty = true
                }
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

        previousStatuses[id] = (copy.status, copy.updatedAt)
        return copy
    }

    private func persistHiddenIds() {
        userDefaults.set(Array(hiddenSessionIds).sorted(), forKey: Self.hiddenIdsStorageKey)
    }

    private func applyHiddenFilter(to list: [AgentSession]) -> [AgentSession] {
        return list.compactMap { session in
            guard !hiddenSessionIds.contains(session.id) else { return nil }
            var copy = session
            copy.sideChats = session.sideChats.filter { !hiddenSessionIds.contains($0.id) }
            return copy
        }
    }

    private func recomputeVisibleSessions() {
        let pool = applyHiddenFilter(to: allSessions)
        let visible = Self.selectRelevantSessions(pool)
        if visible != sessions { sessions = visible }
    }

    public func start() {
        guard timer == nil else { return }
        refreshAccessibilityPermission()
        let debugEnabled = ProcessInfo.processInfo.environment["SESSION_ORB_DEBUG"] == "1"
        let server = LocalEventServer(
            onEvent: { [weak self] payload in
                DispatchQueue.main.async { self?.handleWebhook(payload) }
            },
            onDebug: debugEnabled ? { [weak self] in
                DispatchQueue.main.sync { self?.buildDebugJSON() ?? "{}" }
            } : nil
        )
        server.start()
        eventServer = server
        let timer = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in self?.refreshNow() }
        timer.tolerance = 0.3
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        refreshNow()
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        refreshPending = false
        eventServer?.stop()
        eventServer = nil
    }

    /// Fetch off the main thread. Only the main thread merges state and acknowledges badges.
    public func refreshNow() {
        guard !pollInFlight else { refreshPending = true; return }
        pollInFlight = true
        let sources = adapters
        pollQueue.async { [weak self] in
            let fetched = sources.flatMap { $0.adapter.fetchSessions(limit: $0.limit) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.pollInFlight = false
                self.receiveLocalSessions(fetched)
                self.refreshSidebarIfNeeded()
                if self.refreshPending {
                    self.refreshPending = false
                    self.refreshNow()
                }
            }
        }
    }

    func receiveLocalSessions(_ items: [AgentSession]) {
        localSessions = items
        publishSessions()
        if !hasLoaded { hasLoaded = true }
    }

    private func publishSessions() {
        var merged = events.merge(localSessions)
        let native = merged + merged.flatMap(\.sideChats)
        merged += sidebar.sessions.filter { remote in
            !native.contains { item in
                guard item.source == .antigravity && item.isRemote else { return false }
                if remote.rawId.hasPrefix("rc~"), item.rawId.hasPrefix("rc~") { return remote.rawId == item.rawId }
                return AXSidebarNavigator.matchesTitle(candidate: remote.title, target: item.title)
            }
        }
        let sorted = applyUnreadTracking(to: merged).sorted(by: AgentSession.sortOrder)
        if sorted != allSessions { allSessions = sorted }
        recomputeVisibleSessions()
    }

    public func setAccessibilityEnabled(_ enabled: Bool) {
        useAccessibility = enabled
        userDefaults.set(enabled, forKey: Self.accessibilityStorageKey)
        nextSidebarScan = .distantPast
        refreshAccessibilityPermission()
    }

    /// Refresh the switch immediately when returning from System Settings.
    /// Polling the permission must not trigger a sidebar crawl on every tick.
    func refreshAccessibilityPermission(check: () -> Bool = AXSidebarNavigator.hasAccessibilityPermission) {
        let trusted = useAccessibility && check()
        guard trusted != accessibilityTrusted else { return }
        accessibilityTrusted = trusted
        nextSidebarScan = .distantPast
        if !trusted && !sidebar.sessions.isEmpty {
            sidebar.update(.unavailable, excluding: [])
            publishSessions()
        }
    }

    private func refreshSidebarIfNeeded() {
        guard timer != nil, useAccessibility, !sidebarInFlight, Date() >= nextSidebarScan else { return }
        refreshAccessibilityPermission()
        nextSidebarScan = Date().addingTimeInterval(AntigravitySidebar.interval)
        guard canUseAccessibility else { return }
        sidebarInFlight = true
        sidebarQueue.async { [weak self] in
            let result = AntigravitySidebar.scan()
            DispatchQueue.main.async {
                guard let self else { return }
                self.sidebarInFlight = false
                guard self.timer != nil, self.canUseAccessibility else { return }
                self.receiveSidebar(result)
            }
        }
    }

    func receiveSidebar(_ result: AntigravitySidebar.Scan) {
        let saved = hiddenSessionIds.union(trackedUnreadTimestamps.keys).union(manuallyReadTimestamps.keys)
        sidebar.update(result, excluding: localSessions + localSessions.flatMap(\.sideChats), preserving: saved)
        publishSessions()
    }

    private static func recentGroup(_ session: AgentSession, now: Date) -> AgentSession {
        guard session.source == .antigravity, !session.sideChats.isEmpty else { return session }
        var recent = session
        recent.sideChats.removeAll {
            !$0.status.isActive && $0.status != .unread && now.timeIntervalSince($0.updatedAt) > fallbackRecentWindow
        }
        return recent
    }

    /// Keeps only active sessions (waiting/running/error) plus recently used sessions
    /// within the last 24h (falling back to up to 4 within 72h if very quiet), capped cleanly.
    public static func selectRelevantSessions(
        _ all: [AgentSession],
        now: Date = Date(),
        maxCount: Int = SessionStore.defaultMaxSessions,
        recentWindow: TimeInterval = SessionStore.defaultRecentWindow
    ) -> [AgentSession] {
        let sorted = all.map { recentGroup($0, now: now) }.sorted(by: AgentSession.sortOrder)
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
        guard events.receive(payload) else { return }
        // A burst of hook events does not require a new disk/AX scan for each event.
        publishSessions()
    }

    public var filteredSessions: [AgentSession] {
        if selectedFilter == .all && !showHiddenSessions { return sessions }
        var pool = showHiddenSessions ? allSessions : applyHiddenFilter(to: allSessions)
        if let source = selectedFilter.source { pool = pool.filter { $0.source == source } }
        if selectedFilter == .active {
            let now = Date()
            return pool.filter { $0.effectiveStatus.isActive }.map { Self.recentGroup($0, now: now) }
                .sorted(by: AgentSession.sortOrder)
        }
        if showHiddenSessions { return pool.sorted(by: AgentSession.sortOrder) }
        let recent = Self.selectRelevantSessions(pool)
        if selectedFilter == .antigravity {
            // Keep saved Side Questions discoverable without filling up Recent.
            let recentIDs = Set(recent.map(\.id))
            return pool.filter { recentIDs.contains($0.id) || !$0.sideChats.isEmpty }
        }
        return recent
    }

    private var flattenedVisibleSessions: [AgentSession] {
        sessions + sessions.flatMap(\.sideChats)
    }

    private func buildDebugJSON() -> String {
        let visibleSummary: [[String: Any]] = sessions.map { s in
            [
                "id": s.id,
                "source": s.source.rawValue,
                "title": s.title,
                "subtitle": s.subtitle ?? "",
                "status": s.status.rawValue,
                "isRemote": s.isRemote,
                "relativeTime": s.relativeTime(at: Date(), in: language),
                "sideChats": s.sideChats.map { c in
                    ["id": c.id, "title": c.title, "status": c.status.rawValue, "relativeTime": c.relativeTime(at: Date(), in: language)]
                }
            ]
        }
        let payload: [String: Any] = [
            "accessibilityEnabled": useAccessibility,
            "accessibilityTrusted": accessibilityTrusted,
            "visibleSessions": visibleSummary,
            "remoteSidebarCount": sidebar.sessions.count,
            "lastJumpTrace": AXSidebarNavigator.shared.lastTrace
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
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
        let counts: [(Int, OrbText)] = [(waitingCount, .waiting), (runningCount, .running), (unreadCount, .unread)]
        let parts = counts.compactMap { count, label in
            count > 0 ? "\(count) \(language[label].lowercased())" : nil
        }
        if parts.isEmpty {
            if !hasLoaded { return language[.reading] }
            return sessions.isEmpty ? "" : language[.recentCount(sessions.count)]
        }
        return parts.joined(separator: " · ")
    }
}
