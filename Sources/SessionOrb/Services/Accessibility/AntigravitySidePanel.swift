import Foundation

/// A single snapshot of Antigravity's controls. Indices refer only to this
/// snapshot. No conversation body or search result is a navigation target.
struct AntigravitySidePanel {
    /// Read the current address from Electron's AXWebArea. Extract only
    /// the IDs necessary for verification. Never open or fetch the URL.
    struct Location: Equatable {
        let parent: String
        let side: String?
        var isRemote: Bool { parent.hasPrefix("rc~") }

        init?(_ url: URL) {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let scheme = parts.scheme, ["http", "https"].contains(scheme.lowercased()),
                  let host = parts.host, ["127.0.0.1", "localhost", "[::1]"].contains(host.lowercased()),
                  parts.user == nil, parts.password == nil, parts.path.hasPrefix("/c/") else { return nil }
            let id = String(parts.path.dropFirst(3))
            let prefix = "side_question__"
            let tab = parts.queryItems?.first { $0.name == "tab" }?.value ?? ""
            let child = tab.hasPrefix(prefix) ? String(tab.dropFirst(prefix.count)) : ""
            if UUID(uuidString: id) != nil {
                parent = id
                side = UUID(uuidString: child) != nil ? child : nil
            } else if let remote = AXSidebarScanner.validatedRemoteID(id) {
                parent = remote
                // Only associate a Side Question with its own connection.
                if let candidate = AXSidebarScanner.validatedRemoteID(child),
                   candidate != remote, candidate.dropLast(36) == remote.dropLast(36) {
                    side = candidate
                } else {
                    side = nil
                }
            } else {
                return nil
            }
        }
    }

    struct Node {
        let parent: Int?
        let role: String
        let label: String
        var identifier: String?
        var inToolbar = false

        var isButton: Bool { role == "AXButton" || role == "AXTab" || role == "AXRadioButton" }
    }

    var parentMatches = false
    var parentIdentified = false
    var active = false
    var ambiguous = false
    var tab: Int?
    var historyRow: Int?
    var newTab: Int?
    var showPanel: Int?
    var pickerOpen = false

    init(nodes: [Node], target: AntigravitySideQuestion, location: Location? = nil) {
        let normalize = AXSidebarNavigator.normalize
        let parentTitle = normalize(target.parentTitle)
        let sideTitle = normalize(target.title)
        let labels = nodes.map { normalize($0.label) }
        func hasAncestor(_ index: Int, named names: [String]) -> Bool {
            var parent = nodes[index].parent
            for _ in 0..<4 {
                guard let p = parent else { return false }
                if names.contains(labels[p]) { return true }
                parent = nodes[p].parent
            }
            return false
        }
        func title(_ name: String, after prefixes: [String]) -> String? {
            guard let prefix = prefixes.first(where: name.hasPrefix) else { return nil }
            return String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        func matches(_ i: Int, id: String, name: String?, expected: String) -> Bool {
            if let exposed = nodes[i].identifier { return exposed.caseInsensitiveCompare(id) == .orderedSame }
            return !expected.isEmpty && name == expected
        }
        func unique(_ candidates: [Int]) -> Int? {
            let identified = candidates.filter { nodes[$0].identifier != nil }
            let options = identified.isEmpty ? candidates : identified
            if options.count > 1 { ambiguous = true }
            return options.count == 1 ? options[0] : nil
        }
        // Chromium may wrap a row or its actions in an extra group. Do not
        // cross an unrelated interactive ancestor to find a matching section.
        func closestParent(_ index: Int, satisfying predicate: (Int) -> Bool) -> Int? {
            var parent = nodes[index].parent
            for _ in 0..<3 {
                guard let p = parent else { return nil }
                if predicate(p) { return p }
                if nodes[p].isButton { return nil }
                parent = nodes[p].parent
            }
            return nil
        }

        var newTabs = [Int]()
        var toggles = [Int]()
        var sections = Set<Int>()
        var pickerGroups = Set<Int>()
        var hasActiveHeader = false
        for i in nodes.indices {
            let node = nodes[i]
            let name = labels[i]
            if node.isButton, hasAncestor(i, named: ["breadcrumb", "breadcrumbs", "面包屑导航", "面包屑"]),
               let heading = title(name, after: ["conversation:", "对话：", "会话：", "对话:", "会话:"]) {
                parentIdentified = true
                parentMatches = matches(i, id: target.parentId, name: heading, expected: parentTitle)
            }
            if hasAncestor(i, named: ["side question header", "side chat header", "子会话标题", "侧边问题标题"]),
               let heading = title(name, after: ["side question:", "edit side question title:", "side chat:",
                                                "子会话：", "编辑子会话标题：", "侧边问题：", "编辑侧边问题标题："]) {
                hasActiveHeader = true
                active = active || matches(i, id: target.id, name: heading, expected: sideTitle)
            }
            if node.inToolbar && node.isButton {
                if Self.newTabLabels.contains(name) { newTabs.append(i) }
                if Self.panelLabels.contains(name) { toggles.append(i) }
            }
            if let parent = node.parent, name.hasPrefix("side ") || name.hasPrefix("子会话") || name.hasPrefix("侧边问题"),
               name.range(
                of: #"^(?:side questions|side chats|子会话|侧边问题)(?:\s*[\(（]?\d+[\)）]?)?$"#,
                options: .regularExpression
            ) != nil {
                sections.insert(parent)
            }
            if ["AXTextField", "AXSearchField", "AXComboBox"].contains(node.role),
               Self.pickerLabels.contains(name) {
                pickerOpen = true
                // Chromium sometimes exposes the section count as AXValue only.
                // The input and the rows may live in adjacent wrapper groups.
                if let parent = node.parent {
                    pickerGroups.insert(parent)
                    if let container = nodes[parent].parent { pickerGroups.insert(container) }
                }
            }
        }
        if let location {
            parentIdentified = true
            parentMatches = target.parentId.caseInsensitiveCompare(location.parent) == .orderedSame
            // The tab parameter survives a collapsed panel. Require proof
            // that a Side Question is actually on screen as well.
            if let side = location.side {
                active = hasActiveHeader && target.id.caseInsensitiveCompare(side) == .orderedSame
            }
        }
        if newTabs.count > 1 { ambiguous = true }
        newTab = newTabs.count == 1 ? newTabs[0] : nil
        showPanel = toggles.count == 1 ? toggles[0] : nil
        if !pickerGroups.isEmpty { sections = pickerGroups }

        var tabs = [Int]()
        var rows = [Int]()
        for i in nodes.indices where nodes[i].isButton {
            guard let parent = nodes[i].parent else { continue }
            let name = labels[i]
            // A tab lives in the strip beside New Tab and has a sibling Close
            // button. The label alone could equally be text in the transcript.
            if let plus = newTab, i != plus, let strip = nodes[plus].parent,
               closestParent(i, satisfying: { $0 == strip }) != nil,
               matches(i, id: target.id, name: name, expected: sideTitle),
               nodes.indices.contains(where: { j in
                   nodes[j].isButton && ["close \(name)", "关闭 \(name)", "关闭\(name)"].contains(labels[j])
                       && closestParent(j, satisfying: { $0 == parent }) != nil
               }) {
                tabs.append(i)
            }
            // In Overview and New Tab the outer row's accessible name includes
            // both the title and the nested delete command. Use the command's
            // label only as evidence. Never return that nested button.
            guard let rowTitle = title(name, after: ["delete side question:", "delete side chat:",
                                                      "删除子会话：", "删除侧边问题："]),
                  let row = closestParent(i, satisfying: { nodes[$0].role == "AXButton" }),
                  closestParent(row, satisfying: sections.contains) != nil,
                  labels[row].isEmpty || labels[row].hasPrefix(rowTitle),
                  matches(row, id: target.id, name: rowTitle, expected: sideTitle) else { continue }
            rows.append(row)
        }
        tab = unique(tabs)
        historyRow = unique(rows)
    }

    static let newTabLabels: Set<String> = ["new tab", "新建标签页", "新建标签"]
    static let panelLabels: Set<String> = ["toggle side panel", "show side panel", "切换侧边面板", "显示侧边面板"]
    static let pickerLabels: Set<String> = ["search for content to open", "search or enter a url", "搜索要打开的内容", "搜索或输入网址"]
}

/// Evaluate fresh snapshots after every action. The panel can take several
/// frames to animate in, so each toggle and the + button may be pressed once.
struct SideChatNavigation {
    enum Control: String { case panel, tab, plus, history }
    enum Action: Equatable {
        case press(Control, Int)
        case wait, opened, stop
    }

    private var pressed = Set<Control>()
    private var matchedParent = false
    private var lastPress: TimeInterval = -.infinity

    mutating func next(_ panel: AntigravitySidePanel, elapsed: TimeInterval) -> Action {
        guard panel.parentMatches else { return matchedParent && panel.parentIdentified ? .stop : .wait }
        matchedParent = true
        guard !panel.ambiguous else { return .stop }
        if panel.active && !panel.pickerOpen { return .opened }
        if pressed.contains(.history) || elapsed - lastPress < 0.18 { return .wait }

        func press(_ control: Control, _ index: Int) -> Action {
            pressed.insert(control)
            lastPress = elapsed
            return .press(control, index)
        }
        if let tab = panel.tab, !pressed.contains(.tab), !pressed.contains(.plus) {
            return press(.tab, tab)
        }
        if let row = panel.historyRow { return press(.history, row) }
        if panel.pickerOpen || pressed.contains(.plus) { return .wait }
        if let plus = panel.newTab { return press(.plus, plus) }
        if let toggle = panel.showPanel, !pressed.contains(.panel), !pressed.contains(.tab), elapsed >= 0.24 {
            return press(.panel, toggle)
        }
        return .wait
    }
}
