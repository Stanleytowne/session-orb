import SwiftUI

public struct OrbView: View {
    @ObservedObject var store: SessionStore
    let isHoveredOrPinned: Bool

    @State private var spinAngle: Double = 0
    @State private var pulseOpacity: Double = 0.45

    public static let orbDiameter: CGFloat = 36
    public static let canvasSize: CGFloat = 68

    public init(store: SessionStore, isHoveredOrPinned: Bool) {
        self.store = store
        self.isHoveredOrPinned = isHoveredOrPinned
    }

    private var status: SessionStatus {
        store.aggregateStatus
    }

    private var badgeCount: Int {
        if store.waitingCount > 0 { return store.waitingCount }
        if store.runningCount > 0 { return store.runningCount }
        if store.unreadCount > 0 { return store.unreadCount }
        return 0
    }

    private var restingOpacity: Double {
        if isHoveredOrPinned || status.needsAttention {
            return 1.0
        }
        return 0.88
    }

    public var body: some View {
        ZStack {
            // Soft ambient aura when waiting, running, or freshly completed unread
            if status == .waitingApproval || status == .running || status == .unread {
                Circle()
                    .fill(status.color.opacity(status == .unread ? 0.24 : pulseOpacity * 0.34))
                    .frame(width: 46, height: 46)
                    .blur(radius: 5)
            }

            // Adaptive Liquid Glass sphere:
            // Uses a circularly masked behind-window frosted material so it naturally looks
            // bright frosted glass on white pages and smoked dark glass on dark apps.
            ZStack {
                VisualEffectView(
                    material: .popover,
                    blendingMode: .behindWindow,
                    cornerRadius: Self.orbDiameter / 2,
                    circularMask: true
                )
                .frame(width: Self.orbDiameter, height: Self.orbDiameter)

                // Subtle adaptive glass tint for gentle depth without turning into a heavy black blob
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.white.opacity(0.28),
                                Color.white.opacity(0.06),
                                Color.black.opacity(0.08)
                            ],
                            center: .init(x: 0.32, y: 0.26),
                            startRadius: 1,
                            endRadius: 20
                        )
                    )
                    .frame(width: Self.orbDiameter, height: Self.orbDiameter)

                // Top specular glass highlight
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isHoveredOrPinned ? 0.50 : 0.36),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                    .frame(width: Self.orbDiameter - 2, height: Self.orbDiameter - 2)

                // Dual-contrast Apple bezel:
                // 1) Inner luminous white rim (pops cleanly on dark backgrounds)
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isHoveredOrPinned ? 0.85 : 0.65),
                                Color.white.opacity(0.18)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
                    .frame(width: Self.orbDiameter - 1, height: Self.orbDiameter - 1)

                // 2) Crisp ultra-thin outer dark hairline (razor-sharp edge on pure white backgrounds)
                Circle()
                    .strokeBorder(
                        (status.isActive || status == .unread) ? status.color.opacity(0.55) : Color.black.opacity(0.16),
                        lineWidth: 0.6
                    )
                    .frame(width: Self.orbDiameter, height: Self.orbDiameter)

                // Sleek animated progress arc when running or waiting
                if status == .running || status == .waitingApproval {
                    Circle()
                        .trim(from: 0.0, to: status == .waitingApproval ? 0.78 : 0.38)
                        .stroke(
                            AngularGradient(
                                colors: [status.color.opacity(0.0), status.color],
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                        )
                        .frame(width: Self.orbDiameter - 3, height: Self.orbDiameter - 3)
                        .rotationEffect(.degrees(spinAngle))
                }

                // Minimalist center status dot
                Circle()
                    .fill(coreColor)
                    .frame(width: coreDiameter, height: coreDiameter)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.45), lineWidth: 0.6)
                    )
                    .shadow(color: coreColor.opacity(0.45), radius: status.isActive ? 4 : 2)
            }
            // Soft unclipped shadow: 16pt transparent margin all around -> zero square cutoff
            .shadow(color: Color.black.opacity(0.18), radius: 5, x: 0, y: 2)

            // Compact corner badge only when actively waiting or running
            if badgeCount > 0 {
                Text("\(min(badgeCount, 9))")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .frame(minWidth: 15, minHeight: 15)
                    .padding(.horizontal, badgeCount > 9 ? 3 : 0)
                    .background(status.color)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.75), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.20), radius: 2, x: 0, y: 1)
                    .offset(x: 13, y: -13)
            }
        }
        .frame(width: Self.canvasSize, height: Self.canvasSize)
        .scaleEffect(isHoveredOrPinned ? 1.05 : 1.0)
        .opacity(restingOpacity)
        .animation(.easeOut(duration: 0.14), value: isHoveredOrPinned)
        .onAppear { startAnimations() }
        .onChange(of: status) { _, _ in startAnimations() }
    }

    private var coreColor: Color {
        switch status {
        case .waitingApproval, .running, .unread, .error, .done:
            return status.color
        case .idle:
            return Color(red: 0.45, green: 0.50, blue: 0.58)
        }
    }

    private var coreDiameter: CGFloat {
        switch status {
        case .waitingApproval: return 10
        case .running: return 9.5
        case .unread: return 9.5
        case .error: return 9.5
        case .done: return 8.0
        case .idle: return 7.5
        }
    }

    private func startAnimations() {
        spinAngle = 0
        pulseOpacity = 0.45
        if status == .running || status == .waitingApproval {
            withAnimation(.linear(duration: status == .running ? 1.5 : 2.8).repeatForever(autoreverses: false)) {
                spinAngle = 360
            }
            withAnimation(.easeInOut(duration: status == .waitingApproval ? 0.95 : 1.6).repeatForever(autoreverses: true)) {
                pulseOpacity = 0.92
            }
        }
    }
}
