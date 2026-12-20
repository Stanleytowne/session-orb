import AppKit
import SwiftUI

public final class AppIconProvider {
    public static let shared = AppIconProvider()

    private var cache: [SessionSource: NSImage] = [:]

    private init() {}

    public func icon(for source: SessionSource) -> NSImage? {
        if let cached = cache[source] {
            return cached
        }

        let resolved: NSImage?
        switch source {
        case .codex:
            resolved = loadAppIcon(
                bundleIds: ["com.openai.codex", "com.openai.chat"],
                paths: ["/Applications/Codex.app", "/Applications/ChatGPT.app"]
            )
        case .antigravity:
            resolved = loadAppIcon(
                bundleIds: ["com.google.antigravity"],
                paths: ["/Applications/Antigravity.app"]
            )
        case .deepseekHarness:
            resolved = loadAppIcon(
                bundleIds: ["com.deepseek.dsh"],
                paths: ["/Applications/DeepSeek Harness.app"]
            )
        case .custom:
            resolved = nil
        }

        if let resolved {
            cache[source] = resolved
        }
        return resolved
    }

    private func loadAppIcon(bundleIds: [String], paths: [String]) -> NSImage? {
        for bundleId in bundleIds {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
                let img = NSWorkspace.shared.icon(forFile: url.path)
                img.size = NSSize(width: 64, height: 64)
                return img
            }
        }
        for path in paths where FileManager.default.fileExists(atPath: path) {
            let img = NSWorkspace.shared.icon(forFile: path)
            img.size = NSSize(width: 64, height: 64)
            return img
        }
        return nil
    }
}

public struct SourceLogoView: View {
    public let source: SessionSource
    public let size: CGFloat

    public init(source: SessionSource, size: CGFloat = 26) {
        self.source = source
        self.size = size
    }

    private var fallbackSymbol: String {
        switch source {
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .antigravity: return "paperplane.fill"
        case .deepseekHarness: return "bubble.left.fill"
        case .custom: return "sparkles"
        }
    }

    public var body: some View {
        if let nsImage = AppIconProvider.shared.icon(for: source) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(source.accentColor.opacity(0.22))
                .frame(width: size, height: size)
                .overlay(
                    Image(systemName: fallbackSymbol)
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundColor(source.accentColor)
                )
        }
    }
}
