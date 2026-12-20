import AppKit
import SwiftUI

/// Build the application icon from the same lens used by the live widget.
private struct AppIcon: View {
    private let tile = RoundedRectangle(cornerRadius: 185, style: .continuous)

    var body: some View {
        ZStack {
            tile.fill(LinearGradient(colors: [Color(orbRGB: 0x29486C), Color(orbRGB: 0x102440), Color(orbRGB: 0x111C35)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(tile.strokeBorder(.white.opacity(0.16), lineWidth: 7))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.27), radius: 24, y: 15)
            Circle().fill(Color(orbRGB: 0x328FFF).opacity(0.42))
                .frame(width: 490, height: 490)
                .blur(radius: 85)
            Ellipse().stroke(Color(orbRGB: 0x7FE7FF).opacity(0.72), lineWidth: 27)
                .frame(width: 696, height: 249)
                .rotationEffect(.degrees(-28))
            OrbArtwork(palette: .ocean, size: 492)
                .shadow(color: .black.opacity(0.2), radius: 17, y: 14)
            Ellipse().trim(from: 0.0, to: 0.5)
                .stroke(LinearGradient(colors: [Color(orbRGB: 0x8CD6FF), .white, Color(orbRGB: 0x81F2FF)],
                                       startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 27, lineCap: .round))
                .frame(width: 696, height: 249)
                .rotationEffect(.degrees(-28))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 8)
            Circle().fill(RadialGradient(colors: [.white, Color(orbRGB: 0xB0F5FF)], center: .topLeading,
                                         startRadius: 12, endRadius: 102))
                .frame(width: 106, height: 106)
                .shadow(color: Color.cyan.opacity(0.7), radius: 21)
                .offset(x: 310, y: -119)
        }
        .frame(width: 1024, height: 1024)
    }
}

@main
struct RenderIcon {
    @MainActor static func main() throws {
        let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let renderer = ImageRenderer(content: AppIcon())
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                renderer.scale = CGFloat(size * scale) / 1024
                guard let image = renderer.cgImage,
                      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
                try data.write(to: destination.appendingPathComponent(name))
            }
        }
    }
}
