import AppKit
import SwiftUI

/// The two icons and their localized names are drawn by Finder.
private struct InstallerBackground: View {
    private let blue = Color(orbRGB: 0x2165D3)
    private let ink = Color(orbRGB: 0x142D52)

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(orbRGB: 0xF2F9FF), .white, Color(orbRGB: 0xE6EFFF)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay {
                    ForEach(0..<4) { index in
                        Ellipse()
                            .stroke(blue.opacity(index == 1 ? 0.18 : 0.07), lineWidth: 0.85)
                            .frame(width: 924 + CGFloat(index) * 51, height: 315 + CGFloat(index) * 37)
                            .rotationEffect(.degrees(-18))
                    }
                }
            Text("SessionOrb")
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(ink)
                .position(x: 320, y: 52)
            Path { path in
                path.move(to: CGPoint(x: 281, y: 164))
                path.addLine(to: CGPoint(x: 359, y: 164))
                path.move(to: CGPoint(x: 342, y: 147))
                path.addLine(to: CGPoint(x: 359, y: 164))
                path.addLine(to: CGPoint(x: 342, y: 181))
            }
            .stroke(blue, style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
            VStack(spacing: 6) {
                Text("Drag SessionOrb to Applications")
                    .font(.system(size: 15, weight: .medium))
                Text("将 SessionOrb 拖入「应用程序」")
                    .font(.system(size: 13))
                    .foregroundStyle(ink.opacity(0.8))
            }
            .foregroundStyle(ink)
            .position(x: 320, y: 302)
        }
        .frame(width: 640, height: 368)
        .clipped()
    }
}

@main
struct RenderInstaller {
    @MainActor static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let renderer = ImageRenderer(content: InstallerBackground())
        for scale in [1, 2] {
            renderer.scale = CGFloat(scale)
            guard let image = renderer.cgImage,
                  let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try bytes.write(to: folder.appendingPathComponent(scale == 1 ? "installer.png" : "installer@2x.png"))
        }
    }
}
