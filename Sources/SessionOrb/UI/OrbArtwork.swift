import SwiftUI

extension Color {
    init(orbRGB value: UInt32) {
        self.init(
            red: Double((value >> 16) & 255) / 255,
            green: Double((value >> 8) & 255) / 255,
            blue: Double(value & 255) / 255
        )
    }
}

struct OrbPalette {
    let light: Color
    let body: Color
    let shade: Color

    init(_ light: UInt32, _ body: UInt32, _ shade: UInt32) {
        self.light = Color(orbRGB: light)
        self.body = Color(orbRGB: body)
        self.shade = Color(orbRGB: shade)
    }

    static let ocean = OrbPalette(0x79EDFF, 0x1583F6, 0x253DA8)
}

/// Shared by the live orb and the app icon. All details scale with the glass lens.
struct OrbArtwork: View {
    let palette: OrbPalette
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(
                gradient: Gradient(stops: [
                    .init(color: palette.light, location: 0),
                    .init(color: palette.body, location: 0.48),
                    .init(color: palette.shade, location: 0.88),
                    .init(color: palette.body, location: 1)
                ]),
                center: UnitPoint(x: 0.32, y: 0.12), startRadius: 0, endRadius: size * 0.94
            ))
            Circle().fill(RadialGradient(
                colors: [palette.light.opacity(0.88), palette.light.opacity(0)],
                center: .init(x: 0.69, y: 1.02), startRadius: 0, endRadius: size * 0.47
            ))
            // The low crescent catches the edge light and leaves the center clear for the count.
            Path { path in
                path.move(to: CGPoint(x: size * 0.02, y: size * 0.58))
                path.addCurve(to: CGPoint(x: size * 0.96, y: size * 0.26),
                              control1: CGPoint(x: size * 0.20, y: size * 1.08),
                              control2: CGPoint(x: size * 0.87, y: size * 0.71))
                path.addCurve(to: CGPoint(x: size * 0.02, y: size * 0.58),
                              control1: CGPoint(x: size * 0.91, y: size * 0.89),
                              control2: CGPoint(x: size * 0.15, y: size * 1.14))
            }
            .fill(LinearGradient(colors: [.white.opacity(0.2), palette.light.opacity(0.88), .white.opacity(0.6)],
                                 startPoint: .leading, endPoint: .trailing))
            .clipShape(Circle())
            Circle().strokeBorder(
                LinearGradient(colors: [.white.opacity(0.85), .white.opacity(0.24), .white.opacity(0.64)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: size * 0.039
            )
            Circle().strokeBorder(palette.shade.opacity(0.36), lineWidth: size * 0.014)
            Ellipse().fill(.white.opacity(0.58))
                .frame(width: size * 0.21, height: size * 0.068)
                .rotationEffect(.degrees(-29))
                .offset(x: -size * 0.19, y: -size * 0.31)
                .blur(radius: size * 0.017)
        }
        .frame(width: size, height: size)
    }
}
