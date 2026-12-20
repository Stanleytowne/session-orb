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

    static func collectSubtreeStrings(of root: AXUIElement, maxDepth: Int) -> [String] {
        var result: [String] = []
        func visit(_ element: AXUIElement, depth: Int) {
            result.append(contentsOf: candidateStrings(of: element))
            guard depth < maxDepth, let kids = children(of: element) else { return }
            for kid in kids.prefix(12) {
                visit(kid, depth: depth + 1)
            }
        }
        visit(root, depth: 0)
        return result
    }

    static func collectStaticTexts(of root: AXUIElement, maxDepth: Int) -> [String] {
        var result: [String] = []
        func visit(_ element: AXUIElement, depth: Int) {
            if role(of: element) == (kAXStaticTextRole as String) {
                for attr in [kAXValueAttribute, kAXTitleAttribute] {
                    var ref: CFTypeRef?
                    if AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
                       let text = ref as? String, !text.isEmpty {
                        result.append(text)
                        break
                    }
                }
            }
            guard depth < maxDepth, let kids = children(of: element) else { return }
            for kid in kids.prefix(10) {
                visit(kid, depth: depth + 1)
            }
        }
        visit(root, depth: 0)
        return result
    }

    static func collectDOMClasses(of root: AXUIElement, maxDepth: Int) -> [String] {
        var result: [String] = []
        func visit(_ element: AXUIElement, depth: Int) {
            var classRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, "AXDOMClassList" as CFString, &classRef) == .success,
               let list = classRef as? [String] {
                result.append(contentsOf: list)
            }
            guard depth < maxDepth, let kids = children(of: element) else { return }
            for kid in kids.prefix(10) {
                visit(kid, depth: depth + 1)
            }
        }
        visit(root, depth: 0)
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
        var current: AXUIElement? = element
        for _ in 0..<5 {
            guard let node = current else { break }
            if supportsAction(node, action: kAXPressAction as String),
               AXUIElementPerformAction(node, kAXPressAction as CFString) == .success {
                return true
            }
            current = parent(of: node)
        }

        guard let rect = frame(of: element), rect.width > 2, rect.height > 2 else {
            return false
        }
        return syntheticClick(at: CGPoint(x: rect.midX, y: rect.midY))
    }

    static func syntheticClick(at point: CGPoint) -> Bool {
        let savedLocation = CGEvent(source: nil)?.location
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            return false
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        if let savedLocation {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                CGWarpMouseCursorPosition(savedLocation)
            }
        }
        return true
    }

    static func sendKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
