import AppKit
import ApplicationServices
import Foundation

/// Low-level, safe helpers for inspecting and interacting with macOS Accessibility (`AXUIElement`) trees.
enum AXElementHelpers {
    static func role(of element: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &ref) == .success else {
            return nil
        }
        return ref as? String
    }

    static func children(of element: AXUIElement) -> [AXUIElement]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success else {
            return nil
        }
        return ref as? [AXUIElement]
    }

    static func parent(of element: AXUIElement) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &ref) == .success,
              let cfValue = ref,
              CFGetTypeID(cfValue) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeBitCast(cfValue, to: AXUIElement.self)
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posCF = posRef, CFGetTypeID(posCF) == AXValueGetTypeID(),
              let sizeCF = sizeRef, CFGetTypeID(sizeCF) == AXValueGetTypeID() else {
            return nil
        }

        let posVal = unsafeBitCast(posCF, to: AXValue.self)
        let sizeVal = unsafeBitCast(sizeCF, to: AXValue.self)
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal, .cgPoint, &point),
              AXValueGetValue(sizeVal, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    static func orderedWindows(for appElement: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let cfValue = focusedRef,
           CFGetTypeID(cfValue) == AXUIElementGetTypeID() {
            result.append(unsafeBitCast(cfValue, to: AXUIElement.self))
        }

        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let all = windowsRef as? [AXUIElement] {
            for win in all where !result.contains(where: { CFEqual($0, win) }) {
                result.append(win)
            }
        }
        return result
    }

    static func candidateStrings(of element: AXUIElement) -> [String] {
        var output: [String] = []
        for attr in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
               let text = ref as? String, !text.isEmpty {
                output.append(text)
            }
        }
        return output
    }

    struct RowAttributes {
        var labels = [String]()
        var staticText = [String]()
        var hasRowActions = false
        var complete = true
    }

    /// One bounded traversal, with the role, text, classes and children batched per element.
    static func rowAttributes(_ row: AXUIElement, deadline: Date) -> RowAttributes {
        var result = RowAttributes()
        let keys = [kAXRoleAttribute, kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute,
                    "AXDOMClassList", kAXChildrenAttribute] as CFArray
        var visited = 0
        func visit(_ node: AXUIElement, depth: Int) {
            guard visited < 80, Date() < deadline else { result.complete = false; return }
            visited += 1
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(node, keys, [], &values) == .success,
                  let fields = values as? [Any], fields.count == 6 else { return }
            if depth <= 4 { result.labels += fields[1...3].compactMap { $0 as? String }.filter { !$0.isEmpty } }
            if fields[0] as? String == kAXStaticTextRole as String,
               let label = (fields[2] as? String) ?? (fields[1] as? String) {
                let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { result.staticText.append(text) }
            }
            if let classes = fields[4] as? [String], classes.contains(where: { $0.contains("agy-row-actions") }) {
                result.hasRowActions = true
            }
            guard depth < 7, let children = fields[5] as? [AXUIElement] else { return }
            for child in children.prefix(12) { visit(child, depth: depth + 1) }
        }
        visit(row, depth: 0)
        return result
    }

    static func supportsAction(_ element: AXUIElement, action: String) -> Bool {
        var namesRef: CFArray?
        guard AXUIElementCopyActionNames(element, &namesRef) == .success,
              let names = namesRef as? [String] else {
            return false
        }
        return names.contains(action)
    }

    static func enableElectronAccessibility(for appElement: AXUIElement) -> (AXError, AXError) {
        let manual = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let enhanced = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        return (manual, enhanced)
    }

    static func activateElement(_ element: AXUIElement) -> Bool {
        guard belongsToActiveApp(element) else { return false }
        var current: AXUIElement? = element
        for _ in 0..<5 {
            guard let node = current else { break }
            if supportsAction(node, action: kAXPressAction as String),
               AXUIElementPerformAction(node, kAXPressAction as CFString) == .success {
                return true
            }
            current = parent(of: node)
        }

        return false
    }

    static func belongsToActiveApp(_ element: AXUIElement) -> Bool {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success &&
            NSRunningApplication(processIdentifier: pid)?.isActive == true
    }
}
