import Foundation
import SwiftUI

public enum SessionSource: String, Codable, CaseIterable, Identifiable {
    case codex
    case antigravity
    case deepseekHarness
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .deepseekHarness: return "DSH"
        case .custom: return "Agent"
        }
    }

    /// Keep persisted row IDs consistent across file adapters and hooks.
    func sessionID(_ rawID: String) -> String {
        "\(self == .deepseekHarness ? "dsh" : rawValue):\(rawID)"
    }

    public var accentColor: Color {
        switch self {
        case .codex: return Color(red: 0.16, green: 0.78, blue: 0.62)
        case .antigravity: return Color(red: 0.36, green: 0.56, blue: 1.0)
        case .deepseekHarness: return Color(red: 0.64, green: 0.48, blue: 1.0)
        case .custom: return Color(red: 0.68, green: 0.72, blue: 0.78)
        }
    }
}

public enum SessionStatus: String, Codable, Comparable {
    case waitingApproval = "waiting_approval"
    case running = "running"
    case unread = "unread"
    case error = "error"
    case done = "done"
    case idle = "idle"

    public var priority: Int {
        switch self {
        case .waitingApproval: return 0
        case .running: return 1
        case .unread: return 2
        case .error: return 3
        case .done: return 4
        case .idle: return 5
        }
    }

    public static func < (lhs: SessionStatus, rhs: SessionStatus) -> Bool {
        lhs.priority < rhs.priority
    }

    public var label: OrbText {
        switch self {
        case .waitingApproval: return .waiting
        case .running: return .running
        case .unread: return .unread
        case .error: return .error
        case .done: return .done
        case .idle: return .idle
        }
    }

    public var isActive: Bool {
        self == .waitingApproval || self == .running
    }

    public var needsAttention: Bool {
        self == .waitingApproval || self == .running || self == .unread || self == .error
    }
}

public enum JumpTarget: Equatable, Hashable, Codable {
    case codexThread(id: String, hostId: String?)
    case antigravityConversation(id: String, title: String, workspacePath: String?)
    case antigravitySideChat(parentId: String, parentTitle: String, sideId: String, sideTitle: String, workspacePath: String?)
    case deepseekHarnessSession(id: String, title: String, workspacePath: String?)
    case url(String)
    case claudeSession(UUID?)
    case bundleIdentifier(String, windowHint: String?)
}

public struct AgentSession: Identifiable, Equatable {
    public let id: String
    public let rawId: String
    public let source: SessionSource
    public var title: String
    public var subtitle: String?
    public var workspace: String?
    public var status: SessionStatus
    public var detail: OrbText?
    public var isRemote: Bool
    public var remoteHostLabel: String?
    public var updatedAt: Date
    public var jumpTarget: JumpTarget
    public var parentSessionId: String?
    public var sideChats: [AgentSession]
    /// A native read receipt, explicit interruption or lost signal must not create a new badge.
    var canInferUnread = true
    var activitySource: ActivitySource?
    var recentActivity: [ActivityStep] = []

    public init(
        id: String,
        rawId: String,
        source: SessionSource,
        title: String,
        subtitle: String? = nil,
        workspace: String? = nil,
        status: SessionStatus,
        detail: OrbText? = nil,
        isRemote: Bool = false,
        remoteHostLabel: String? = nil,
        updatedAt: Date,
        jumpTarget: JumpTarget,
        parentSessionId: String? = nil,
        sideChats: [AgentSession] = []
    ) {
        self.id = id
        self.rawId = rawId
        self.source = source
        self.title = title
        self.subtitle = subtitle
        self.workspace = workspace
        self.status = status
        self.detail = detail
        self.isRemote = isRemote
        self.remoteHostLabel = remoteHostLabel
        self.updatedAt = updatedAt
        self.jumpTarget = jumpTarget
        self.parentSessionId = parentSessionId
        self.sideChats = sideChats
    }

    /// Highest-priority status considering both this session and any nested side chats.
    public var effectiveStatus: SessionStatus {
        sideChats.reduce(status) { min($0, $1.status) }
    }

    /// Most recent activity timestamp across this session and its nested side chats.
    public var effectiveUpdatedAt: Date {
        sideChats.reduce(updatedAt) { max($0, $1.updatedAt) }
    }

    func displayTitle(in language: AppLanguage) -> String {
        if !title.isEmpty { return title }
        if parentSessionId != nil { return language[.sideChat] }
        return isRemote ? language[.remoteSession] : language[.untitled(source.displayName)]
    }

    func displaySubtitle(in language: AppLanguage) -> String? {
        if source == .deepseekHarness, subtitle == "default-workspace" { return language[.defaultWorkspace] }
        return subtitle
    }

    func relativeTime(at now: Date, in language: AppLanguage) -> String {
        let age = now.timeIntervalSince(updatedAt)
        guard age.isFinite, age < Double(Int.max) else { return language[.earlier] }
        if age < 60 { return language[.justNow] }
        let delta = Int(age)
        if delta < 3600 { return language[OrbText("\(delta / 60)分钟前", "\(delta / 60)m ago")] }
        if delta < 86400 { return language[OrbText("\(delta / 3600)小时前", "\(delta / 3600)h ago")] }
        let days = delta / 86400
        if days < 7 { return language[OrbText("\(days)天前", "\(days)d ago")] }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd"
        return formatter.string(from: updatedAt)
    }

    public static func cleanTitle(_ raw: String, fallback: String) -> String {
        let firstLine = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
            .first
            .map(String.init) ?? ""
        let trimmed = firstLine
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
        guard !trimmed.isEmpty else { return fallback }
        if trimmed.count > 64 {
            return String(trimmed.prefix(63)) + "…"
        }
        return trimmed
    }

    public static func sortOrder(_ lhs: AgentSession, _ rhs: AgentSession) -> Bool {
        let lStatus = lhs.effectiveStatus
        let rStatus = rhs.effectiveStatus
        let lTier = sortTier(for: lStatus)
        let rTier = sortTier(for: rStatus)
        if lTier != rTier {
            return lTier < rTier
        }
        if lTier == 0 && lStatus != rStatus {
            return lStatus < rStatus
        }
        let lDate = lhs.effectiveUpdatedAt
        let rDate = rhs.effectiveUpdatedAt
        if lDate != rDate {
            return lDate > rDate
        }
        return lhs.id < rhs.id
    }

    private static func sortTier(for status: SessionStatus) -> Int {
        switch status {
        case .waitingApproval, .running: return 0
        case .unread: return 1
        case .error, .done, .idle: return 2
        }
    }
}

public struct WebhookEventPayload: Codable {
    public let source: String
    public let sessionId: String
    public let title: String?
    public let workspace: String?
    public let status: String
    public let detail: String?
    public let hostId: String?
    public let timestamp: Double?
    var hookEvent: String? = nil
    var toolName: String? = nil
}
