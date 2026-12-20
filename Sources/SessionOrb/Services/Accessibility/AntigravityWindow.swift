import ApplicationServices
import Foundation

/// The project list can be collapsed. Match the controls of the open remote
/// conversation, keeping the main composer separate from a visible Side Chat.
struct AntigravityWindow {
    typealias Location = AntigravitySidePanel.Location

    struct Side: Equatable {
        let id: String
        let title: String
        let status: SessionStatus
    }

    private var parents: [Int?] = []
    private var breadcrumbs = Set<Int>()
    private var sideHeaders = Set<Int>()
    private var parentTitle: (index: Int, text: String)?
    private var sideTitle: (index: Int, text: String)?
    private var contextGroups = Set<Int>()
    private var inputGroups = Set<Int>()
    private var actions = [Int: SessionStatus]()

    /// Keep only control identities and their parent indices. No editor
    /// values, transcript text, URLs or accessibility handles are stored.
    @discardableResult
    mutating func observe(parent: Int?, role: String, label: String) -> Int {
        let index = parents.count
        parents.append(parent)
        let key = AXSidebarNavigator.normalize(label)
        if ["breadcrumb", "breadcrumbs", "面包屑导航", "面包屑"].contains(key) { breadcrumbs.insert(index) }
        if ["side question header", "side chat header", "子会话标题", "侧边问题标题"].contains(key) {
            sideHeaders.insert(index)
        }
        guard let parent else { return index }
        if role == "AXTextArea" {
            inputGroups.formUnion(ancestors(of: index, limit: 10))
        } else if role == "AXPopUpButton", ["add context", "添加上下文"].contains(key) {
            contextGroups.insert(parent)
        } else if role == "AXButton" {
            if ["cancel (⌃c)", "cancel (ctrl+c)", "取消 (⌃c)", "停止 (⌃c)"].contains(key) {
                actions[parent] = .running
            } else if ["send message", "send (↵)", "send (⏎)", "发送消息", "发送 (↵)"].contains(key) {
                actions[parent] = .idle
            } else if let text = Self.title(label, prefixes: ["Conversation:", "对话：", "会话：", "对话:", "会话:"]),
                      !ancestors(of: index, limit: 4).isDisjoint(with: breadcrumbs) {
                parentTitle = (index, text)
            } else if let text = Self.title(label, prefixes: ["Edit side question title:", "Side question:", "Side chat:",
                                                               "编辑子会话标题：", "子会话：", "侧边问题："]),
                      !ancestors(of: index, limit: 4).isDisjoint(with: sideHeaders) {
                sideTitle = (index, text)
            }
        }
        return index
    }

    private static func title(_ text: String, prefixes: [String]) -> String? {
        guard let prefix = prefixes.first(where: { text.lowercased().hasPrefix($0.lowercased()) }) else { return nil }
        let value = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func ancestors(of node: Int, limit: Int = 48) -> Set<Int> {
        var current = node
        var result = Set<Int>()
        for _ in 0..<limit {
            guard let parent = parents[current] else { break }
            result.insert(parent)
            current = parent
        }
        return result
    }

    func row(at location: Location, matching row: SidebarConversationItem? = nil) -> SidebarConversationItem? {
        guard location.isRemote, let parentTitle, row == nil || row?.remoteID == location.parent else { return nil }
        let main = ancestors(of: parentTitle.index)
        let side = sideTitle.map { ancestors(of: $0.index) } ?? []
        var primary: SessionStatus?
        var secondary: SessionStatus?
        let verifiedGroups = contextGroups.intersection(inputGroups).intersection(actions.keys)
        guard verifiedGroups.count == 1 || (verifiedGroups.count == 2 && sideTitle != nil) else { return nil }
        for group in verifiedGroups {
            let status = actions[group]
            let branch = ancestors(of: group).union([group])
            if !branch.isDisjoint(with: side.subtracting(main)) {
                secondary = status
            } else if !branch.isDisjoint(with: main.subtracting(side)) {
                primary = status
            }
        }
        guard let primary, verifiedGroups.count == 1 || secondary != nil else { return nil }
        // A coarse sidebar timestamp is still useful for an idle main task.
        let status: SessionStatus = row?.statusHint == .waitingApproval ? .waitingApproval
            : (primary == .idle && row?.relativeTimeText != nil ? row?.statusHint ?? .idle : primary)
        var item = SidebarConversationItem(
            title: AgentSession.cleanTitle(parentTitle.text, fallback: ""), statusHint: status, isRemoteHint: true,
            remoteHostLabel: row?.remoteHostLabel, remoteID: location.parent,
            relativeTimeText: row?.relativeTimeText, isVerifiedConversationRow: true, yPosition: row?.yPosition ?? 0
        )
        if let id = location.side, let sideTitle, let secondary {
            item.visibleSide = Side(id: id, title: sideTitle.text, status: secondary)
        }
        return item
    }

    static func location(of webArea: AXUIElement) -> Location? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(webArea, kAXURLAttribute as CFString, &value) == .success,
              let url = value as? URL, let location = Location(url), location.isRemote else { return nil }
        return location
    }

    static func read(
        _ page: AXUIElement, location: Location, matching row: SidebarConversationItem?, deadline: Date
    ) -> SidebarConversationItem? {
        let keys = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXChildrenAttribute] as CFArray
        var queue: [(AXUIElement, Int?)] = [(page, nil)]
        var state = Self()
        var index = 0
        while index < queue.count, index < 1800, Date() < deadline {
            let (element, parent) = queue[index]
            index += 1
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &result) == .success,
                  let fields = result as? [Any], fields.count == 4, let role = fields[0] as? String else { continue }
            if ["AXStaticText", "AXLink", "AXImage", "AXMenu", "AXListBox", "AXHeading", "AXTable"].contains(role) { continue }
            if role == "AXWebArea" && index != 1 { continue }
            let label = fields[1...2].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
            if ["conversation log", "side question conversation log", "chat messages", "sidebar"].contains(label.lowercased()) {
                continue
            }
            let node = state.observe(parent: parent, role: role, label: label)
            guard !["AXTextArea", "AXTextField", "AXComboBox", "AXButton", "AXPopUpButton"].contains(role),
                  let kids = fields[3] as? [AXUIElement] else { continue }
            for child in kids.prefix(min(160, 2200 - queue.count)) { queue.append((child, node)) }
        }
        guard Self.location(of: page) == location else { return nil }
        return state.row(at: location, matching: row)
    }
}
