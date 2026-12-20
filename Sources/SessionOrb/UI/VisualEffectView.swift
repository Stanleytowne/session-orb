import AppKit
import SwiftUI

public struct VisualEffectView: NSViewRepresentable {
    public let material: NSVisualEffectView.Material
    public let blendingMode: NSVisualEffectView.BlendingMode
    public let cornerRadius: CGFloat
    public let circularMask: Bool

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        cornerRadius: CGFloat = 0,
        circularMask: Bool = false
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.cornerRadius = cornerRadius
        self.circularMask = circularMask
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        applyMask(to: view)
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        applyMask(to: nsView)
    }

    private func applyMask(to view: NSVisualEffectView) {
        if circularMask {
            let diameter = max(cornerRadius * 2, 36)
            view.maskImage = Self.makeCircleMask(diameter: diameter)
            view.layer?.cornerRadius = 0
        } else {
            view.maskImage = nil
            view.layer?.cornerRadius = cornerRadius
            view.layer?.masksToBounds = cornerRadius > 0
        }
    }

    private static func makeCircleMask(diameter: CGFloat) -> NSImage {
        let size = NSSize(width: diameter, height: diameter)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.clear.setFill()
        NSRect(origin: .zero, size: size).fill()
        NSColor.black.setFill()
        NSBezierPath(ovalIn: NSRect(origin: .zero, size: size)).fill()
        image.unlockFocus()
        image.isTemplate = false
        return image
    }
}
