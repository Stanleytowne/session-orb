import AppKit
import ApplicationServices

/// Short-lived, foreground-only AX reader. Make one batched call per node,
/// keep the handles local to the sample and never write to the URL/search box.
struct AXSideChatReader {
    let app: AXUIElement
    let window: AXUIElement
    private let frame: CGRect

    init?(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let window = AXElementHelpers.orderedWindows(for: app).first,
              let frame = AXElementHelpers.frame(of: window), frame.width > 300 else { return nil }
        self.app = app
        self.window = window
        self.frame = frame
    }

    var isCurrent: Bool {
        guard AXIsProcessTrusted(), AXElementHelpers.belongsToActiveApp(window),
              let focused = AXElementHelpers.orderedWindows(for: app).first else { return false }
        return CFEqual(focused, window)
    }

    struct Sample {
        let panel: AntigravitySidePanel
        let elements: [AXUIElement]

        func press(_ index: Int) -> Bool {
            let button = elements[index]
            return AXElementHelpers.belongsToActiveApp(button)
                && AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
        }
    }

    func read(_ target: AntigravitySideQuestion) -> Sample {
        let keys = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute,
                    kAXChildrenAttribute, kAXIdentifierAttribute, "AXDOMIdentifier"] as CFArray
        var nodes: [AntigravitySidePanel.Node] = []
        var location: AntigravitySidePanel.Location?
        var elements = [AXUIElement]()
        var queue: [(element: AXUIElement, parent: Int?, depth: Int)] = [(window, nil, 0)]
        let deadline = Date().addingTimeInterval(0.42)
        var cursor = 0
        // Electron exposes many anonymous layout groups. In 2.42 the
        // breadcrumb is already 19 levels deep and New Tab is at level 23.
        // Budget the remaining depth relative to the controls we actually see.
        var maxDepth = 48
        while cursor < queue.count, cursor < 2000, Date() < deadline {
            let (el, parent, depth) = queue[cursor]
            cursor += 1
            if depth > maxDepth { break }
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, keys, [], &result) == .success,
                  let fields = result as? [Any], fields.count == 7,
                  let role = fields[0] as? String else { continue }
            if ["AXTextArea", "AXListBox", "AXMenu", "AXLink", "AXImage", "AXPopUpButton"].contains(role) {
                continue
            }
            if role == "AXWebArea", location == nil {
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXURLAttribute as CFString, &value) == .success,
                   let address = value as? URL {
                    location = AntigravitySidePanel.Location(address)
                }
            }
            // Labels are sufficient. Never request AXValue from the message
            // log, the user's composer, browser address bar or search field.
            let label = fields[1...3].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
            let name = label.utf8.count <= 2048 ? label : ""
            let id = fields[5...6].compactMap { $0 as? String }.first { UUID(uuidString: $0) != nil }
            var node = AntigravitySidePanel.Node(parent: parent, role: role, label: name, identifier: id)
            let key = AXSidebarNavigator.normalize(name)
            if node.isButton && (AntigravitySidePanel.newTabLabels.contains(key) || AntigravitySidePanel.panelLabels.contains(key)),
               let rect = AXElementHelpers.frame(of: el), rect.width > 0, rect.height > 0,
               rect.midY < frame.minY + 160, rect.midX > frame.minX + 180, frame.contains(CGPoint(x: rect.midX, y: rect.midY)) {
                node.inToolbar = true
                if AntigravitySidePanel.newTabLabels.contains(key) { maxDepth = min(maxDepth, depth + 10) }
            }
            let index = nodes.count
            nodes.append(node)
            elements.append(el)
            if key == "breadcrumb" { maxDepth = min(maxDepth, depth + 14) }
            guard depth < maxDepth, !["AXStaticText", "AXTextField", "AXSearchField", "AXComboBox", "AXHeading"].contains(role),
                  !["conversation log", "side question conversation log", "chat messages"].contains(key),
                  let children = fields[4] as? [AXUIElement] else { continue }
            for child in children.prefix(min(240, 2500 - queue.count)) { queue.append((child, index, depth + 1)) }
        }
        return Sample(panel: AntigravitySidePanel(nodes: nodes, target: target, location: location), elements: elements)
    }
}
