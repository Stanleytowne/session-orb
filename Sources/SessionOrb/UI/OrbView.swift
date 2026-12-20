import SwiftUI

extension SessionStatus {
    var orbPalette: OrbPalette {
        switch self {
        case .waitingApproval: return OrbPalette(0xFFE39B, 0xF59020, 0xC64A07)
        case .running: return .ocean
        case .unread: return OrbPalette(0x91FFE2, 0x06B585, 0x006754)
        case .error: return OrbPalette(0xFFBEB3, 0xF25755, 0xA41C42)
        case .done: return OrbPalette(0xDEFFF8, 0x6EABA5, 0x3F686E)
        case .idle: return OrbPalette(0xF4F7FF, 0xA1ACBC, 0x526177)
        }
    }
}

public struct OrbView: View {
    @ObservedObject var store: SessionStore
    let isHoveredOrPinned: Bool
    var onToggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public static let orbDiameter: CGFloat = 36
    public static let canvasSize: CGFloat = 68

    public init(store: SessionStore, isHoveredOrPinned: Bool, onToggle: @escaping () -> Void = {}) {
        self.store = store
        self.isHoveredOrPinned = isHoveredOrPinned
        self.onToggle = onToggle
    }

    private var count: Int {
        switch store.aggregateStatus {
        case .waitingApproval: return store.waitingCount
        case .running: return store.runningCount
        case .unread: return store.unreadCount
        default: return 0
        }
    }

    public var body: some View {
        let status = store.aggregateStatus
        let palette = status.orbPalette
        ZStack {
            OrbArtwork(palette: palette, size: Self.orbDiameter)
                .shadow(color: palette.shade.opacity(status.needsAttention ? 0.33 : 0.15), radius: 5, y: 3)
                .shadow(color: .black.opacity(0.16), radius: 1, y: 1)
            if status == .running && !reduceMotion {
                OrbitLight().frame(width: Self.orbDiameter, height: Self.orbDiameter).allowsHitTesting(false)
            }
            Group {
                if count > 0 {
                    Text(count > 99 ? "99+" : String(count))
                        .font(.system(size: count > 99 ? 12 : (count > 9 ? 14 : 17), weight: .bold, design: .rounded))
                        .monospacedDigit()
                } else if status == .idle {
                    Circle().strokeBorder(.white, lineWidth: 1.8).frame(width: 9, height: 9)
                } else {
                    Image(systemName: status == .error ? "exclamationmark" : "checkmark")
                        .font(.system(size: 14, weight: .bold))
                }
            }
            .foregroundStyle(.white)
            .shadow(color: palette.shade.opacity(0.6), radius: 1, y: 0.6)
            .offset(y: -0.5)
        }
        .frame(width: Self.canvasSize, height: Self.canvasSize)
        .scaleEffect(isHoveredOrPinned && !reduceMotion ? 1.06 : 1)
        .opacity(isHoveredOrPinned || status.needsAttention ? 1 : 0.86)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHoveredOrPinned)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("SessionOrb" + store.language.separator + store.activeSummaryText)
        .accessibilityHint(store.language[.orbHint])
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onToggle() }
    }
}

/// Animate the small highlight on the compositor without a SwiftUI timer or body invalidations.
private struct OrbitLight: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        view.wantsLayer = true
        let track = CALayer()
        track.frame = view.bounds
        let moon = CALayer()
        moon.frame = CGRect(x: 16.4, y: 31.9, width: 3.2, height: 3.2)
        moon.cornerRadius = 1.6
        moon.backgroundColor = NSColor.white.cgColor
        moon.shadowRadius = 2
        moon.shadowColor = NSColor.white.cgColor
        moon.shadowOffset = .zero
        moon.shadowOpacity = 1
        track.addSublayer(moon)
        view.layer?.addSublayer(track)
        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotation.fromValue = 0
        rotation.toValue = -2 * Double.pi
        rotation.duration = 3.2
        rotation.repeatCount = .infinity
        track.add(rotation, forKey: "orbit")
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
