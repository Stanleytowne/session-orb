import SwiftUI

enum PanelStyle {
    static let width: CGFloat = 382
    static let corner: CGFloat = 20
    static let headerHeight: CGFloat = 48
    static let tabsHeight: CGFloat = 34
    static let rowHeight: CGFloat = 56
    static let sideHeight: CGFloat = 32
    static let bannerHeight: CGFloat = 32
    static let inset: CGFloat = 8
    static let maxHeight: CGFloat = 492

    static func height(items: [AgentSession], showBanner: Bool) -> CGFloat {
        let top = headerHeight + tabsHeight + (showBanner ? bannerHeight : 0)
        let list = items.reduce(inset * 2) { $0 + rowHeight + CGFloat($1.sideChats.count) * sideHeight }
        return min(maxHeight, top + (items.isEmpty ? 112 : list))
    }

    static func surface(_ mode: ColorScheme) -> Color {
        Color(orbRGB: mode == .dark ? 0x202329 : 0xF9FAFC)
    }

    static func text(_ mode: ColorScheme) -> Color {
        Color(orbRGB: mode == .dark ? 0xF6F8FC : 0x171C24)
    }

    static func secondary(_ mode: ColorScheme) -> Color {
        Color(orbRGB: mode == .dark ? 0xA9B2C0 : 0x616A79)
    }

    static func hover(_ mode: ColorScheme) -> Color {
        text(mode).opacity(mode == .dark ? 0.085 : 0.055)
    }
}

struct PanelButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 26
    var selected = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var mode

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size == 21 ? 11 : 12.5, weight: .medium))
                .foregroundStyle(selected ? SessionStatus.running.ink(mode) :
                                   (hovered ? PanelStyle.text(mode) : PanelStyle.secondary(mode)))
                .frame(width: size, height: size)
                .background(Circle().fill(selected ? SessionStatus.running.ink(mode).opacity(0.12)
                                           : (hovered ? PanelStyle.hover(mode) : Color.clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
        .onHover { hovered = $0 }
    }
}

enum FloatingGeometry {
    static func orbOrigin(for orb: CGRect, in screen: CGRect) -> CGPoint {
        CGPoint(x: min(max(orb.minX, screen.minX + 4), screen.maxX - orb.width - 4),
                y: min(max(orb.minY, screen.minY + 4), screen.maxY - orb.height - 4))
    }

    static func popoverFrame(near orb: CGRect, height: CGFloat, in screen: CGRect, anchorTop: CGFloat? = nil) -> CGRect {
        let width = PanelStyle.width
        let x = orb.midX > screen.midX ? orb.minX - width - 8 : orb.maxX + 8
        let y = anchorTop.map { $0 - height } ?? (orb.midY - height / 2)
        return CGRect(x: round(min(max(x, screen.minX + 8), screen.maxX - width - 8)),
                      y: round(min(max(y, screen.minY + 10), screen.maxY - height - 10)),
                      width: width, height: height)
    }

    static func contains(_ point: CGPoint, orb: CGRect, popover: CGRect) -> Bool {
        if orb.insetBy(dx: -2, dy: -2).contains(point) || popover.contains(point) { return true }
        let left = min(orb.maxX, popover.maxX) - 2
        let right = max(orb.minX, popover.minX) + 2
        guard right > left else { return false }
        // A short filtered list keeps its top edge anchored and can end above the orb.
        let bottom = min(orb.minY, popover.maxY)
        let top = max(orb.maxY, popover.minY)
        return CGRect(x: left, y: bottom - 5, width: right - left, height: top - bottom + 10).contains(point)
    }
}
