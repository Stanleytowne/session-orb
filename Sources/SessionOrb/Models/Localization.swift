import Foundation

/// A saved choice is independent of the language in which it is displayed.
enum LanguageChoice: String, CaseIterable {
    case system
    case chinese = "zh-Hans"
    case english = "en"

    func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        switch self {
        case .chinese: return .chinese
        case .english: return .english
        case .system:
            for tag in preferredLanguages {
                switch Locale.Language(identifier: tag).languageCode?.identifier.lowercased() {
                case "zh": return .chinese
                case "en": return .english
                default: continue
                }
            }
            return .english
        }
    }

    func name(in language: AppLanguage) -> String {
        switch self {
        case .system: return language[.systemDefault]
        case .chinese: return "简体中文"
        case .english: return "English"
        }
    }
}

enum AppLanguage {
    case chinese, english

    subscript(_ text: OrbText) -> String {
        self == .chinese ? text.chinese : text.english
    }

    var separator: String { self == .chinese ? "，" : ", " }
}

/// Only the presentation layer selects a translation. Background readers can
/// keep their caches when the language changes. Client-provided prose is literal.
public struct OrbText: Equatable, Sendable {
    let chinese: String
    let english: String

    init(_ chinese: String, _ english: String) {
        self.chinese = chinese
        self.english = english
    }

    public init(verbatim text: String) {
        self.init(text, text)
    }

    static let language = OrbText("语言", "Language")
    static let systemDefault = OrbText("跟随系统", "System Default")
    static let hideOrb = OrbText("隐藏悬浮球", "Hide Orb")
    static let showOrb = OrbText("显示悬浮球", "Show Orb")
    static let resetPosition = OrbText("重置悬浮球位置", "Reset Orb Position")
    static let refresh = OrbText("刷新会话", "Refresh Sessions")
    static let pin = OrbText("固定展开", "Pin List")
    static let unpin = OrbText("取消固定", "Unpin List")
    static let more = OrbText("更多操作", "More Actions")
    static let preview = OrbText("悬停预览最近活动", "Preview Activity on Hover")
    static let accessibility = OrbText("使用辅助功能", "Use Accessibility")
    static let accessibilitySetup = OrbText("设置辅助功能…", "Set Up Accessibility…")
    static let welcome = OrbText("欢迎使用 SessionOrb", "Welcome to SessionOrb")
    static let welcomeHint = OrbText("把指针移到悬浮球上查看进度，点选会话继续工作。", "Hover over the orb for updates. Click a session to return to it.")
    static let accessTitle = OrbText("辅助功能", "Accessibility")
    static let accessInfo = OrbText(
        "直接跳转到 Antigravity 和 DSH 的指定会话，并从 Antigravity 侧栏识别远程会话。",
        "Jump to conversations in Antigravity and DSH, and find remote sessions in the Antigravity sidebar."
    )
    static let localFeatures = OrbText(
        "无需授权也能查看本地进度、预览活动和跳转到 Codex。",
        "Local status, activity previews and Codex links work without access."
    )
    static let accessPath = OrbText("系统设置 → 隐私与安全性 → 辅助功能", "System Settings → Privacy & Security → Accessibility")
    static let accessInstruction = OrbText(
        "打开 SessionOrb 旁的开关，授权状态会自动更新。",
        "Turn on SessionOrb. This window updates automatically."
    )
    static let accessGranted = OrbText("已授权", "Granted")
    static let accessControl = OrbText("可随时在「…」菜单中关闭「使用辅助功能」。", "You can turn off Use Accessibility in the … menu at any time.")
    static let accessPending = OrbText("待授权", "Not granted")
    static let accessOff = OrbText("已停用", "Off")
    static let accessEnable = OrbText("启用辅助功能", "Enable Accessibility")
    static let accessRequest = OrbText("申请辅助功能权限", "Request Access")
    static let accessSettings = OrbText("打开系统设置", "Open System Settings")
    static let setupLater = OrbText("稍后设置", "Set Up Later")
    static let setupDone = OrbText("开始使用", "Get Started")
    static let quit = OrbText("退出 SessionOrb", "Quit SessionOrb")
    static let restoreAll = OrbText("恢复全部已隐藏会话", "Restore All Hidden Sessions")
    static func showHidden(_ count: Int) -> OrbText {
        OrbText("显示已隐藏会话（\(count)）", "Show Hidden Sessions (\(count))")
    }
    static func markAllRead(_ count: Int) -> OrbText {
        OrbText("全部标为已读（\(count)）", "Mark All as Read (\(count))")
    }

    static let sessions = OrbText("会话", "Sessions")
    static let recent = OrbText("近期", "Recent")
    static let active = OrbText("进行中", "Active")
    static let reading = OrbText("正在读取…", "Loading…")
    static let loading = OrbText("正在读取本地会话…", "Loading local sessions…")
    static let noActive = OrbText("暂无进行中的会话", "No active sessions")
    static let noRecent = OrbText("暂无近期会话", "No recent sessions")
    static func noSessions(_ client: String) -> OrbText {
        OrbText("最近没有 \(client) 会话", "No recent \(client) sessions")
    }
    static func recentCount(_ count: Int) -> OrbText {
        OrbText("近期 \(count) 项", "\(count) recent")
    }
    static let seeRemote = OrbText("授权后可识别远程会话并精确跳转", "Find and open remote sessions")
    static let locateDSH = OrbText("授权后可在 DSH 中定位到指定会话", "Open specific sessions in DSH")
    static let grant = OrbText("去授权", "Grant Access")
    static let activated = OrbText("已打开应用，定位会话需辅助功能", "App opened. Grant access to jump.")
    static let sideNotFound = OrbText("请在侧栏 ＋ 中查看子会话", "Check + for Side Questions")
    static let notFound = OrbText("未找到对应会话，已保留原状态", "Session not found")
    static let unavailable = OrbText("未找到可打开此会话的应用", "No compatible app found")

    static let waiting = OrbText("待确认", "Waiting")
    static let running = OrbText("运行中", "Running")
    static let unread = OrbText("待查收", "Unread")
    static let error = OrbText("出错", "Error")
    static let done = OrbText("已完成", "Done")
    static let idle = OrbText("空闲", "Idle")
    static let earlier = OrbText("更早", "Earlier")
    static let justNow = OrbText("刚刚", "Just now")
    static let remote = OrbText("远程", "Remote")
    static let remoteSession = OrbText("远程会话", "Remote session")
    static let defaultWorkspace = OrbText("默认工作区", "Default workspace")
    static let sideChat = OrbText("子会话", "Side chat")
    static func untitled(_ client: String) -> OrbText { OrbText("\(client) 会话", "\(client) session") }
    static let openSession = OrbText("打开会话", "Open Session")
    static let openApp = OrbText("打开应用", "Open App")
    static let markRead = OrbText("标为已读", "Mark as Read")
    static let restore = OrbText("恢复显示", "Restore Session")
    static let hide = OrbText("隐藏会话", "Hide Session")
    static func openAppHint(_ client: String) -> OrbText {
        OrbText("打开 \(client)（精确跳转需辅助功能）", "Open \(client). Enable Accessibility to jump to this session.")
    }
    static let orbHint = OrbText("悬停查看会话，单击固定，拖动可移动悬浮球",
                                 "Hover to see sessions, click to pin, or drag to move the orb.")

    static let activity = OrbText("最近活动", "Recent activity")
    static let summary = OrbText("会话摘要", "Session summary")
    static let history = OrbText("状态记录", "Status history")
    static let summaryOnly = OrbText("当前仅能读取 DSH 的本地摘要。", "Only the local DSH summary is available.")
    static let remoteOnly = OrbText("这台 Mac 上没有远程会话的详细步骤。", "This Mac has no detailed steps for this remote session.")
    static let noSteps = OrbText("暂时没有可读取的活动记录。", "No activity is available yet.")
    static let statusOnly = OrbText("仅显示状态变化，暂无详细步骤。", "Only status changes are available.")
}
