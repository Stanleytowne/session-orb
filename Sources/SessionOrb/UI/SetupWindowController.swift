import AppKit
import SwiftUI

/// The orb is an accessory app. Keep setup in a regular, non-modal window so
/// the user can switch to System Settings without dismissing the instructions.
final class SetupWindowController: NSObject, NSWindowDelegate {
    private let store: SessionStore
    private var window: NSWindow?
    private var permissionTimer: Timer?

    init(store: SessionStore) {
        self.store = store
    }

    func show() {
        let panel = prepareWindow()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func prepareWindow() -> NSWindow {
        store.refreshAccessibilityPermission()
        if let window { return window }
        let panel = NSWindow(
            contentRect: NSRect(origin: .zero, size: SetupView.size),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.title = "SessionOrb"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.moveToActiveSpace]
        panel.delegate = self
        let host = NSHostingView(rootView: SetupView(store: store) { [weak panel] in
            panel?.close()
        })
        host.safeAreaRegions = []
        panel.contentView = host
        panel.center()
        window = panel
        let timer = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
            self?.store.refreshAccessibilityPermission()
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
        return panel
    }

    deinit { permissionTimer?.invalidate() }

    func windowWillClose(_ notification: Notification) {
        permissionTimer?.invalidate()
        permissionTimer = nil
        window = nil
        store.dismissSetup()
    }
}

enum SetupStep: Equatable {
    case enable, request, settings, ready

    init(enabled: Bool, trusted: Bool, requested: Bool) {
        if !enabled { self = .enable }
        else if trusted { self = .ready }
        else { self = requested ? .settings : .request }
    }

    var status: OrbText {
        switch self {
        case .enable: return .accessOff
        case .request, .settings: return .accessPending
        case .ready: return .accessGranted
        }
    }

    var action: OrbText {
        switch self {
        case .enable: return .accessEnable
        case .request: return .accessRequest
        case .settings: return .accessSettings
        case .ready: return .setupDone
        }
    }
}

struct SetupView: View {
    static let size = CGSize(width: 486, height: 436)
    @ObservedObject var store: SessionStore
    @State var requested = false
    let close: () -> Void

    @Environment(\.colorScheme) private var mode
    private var language: AppLanguage { store.language }
    private var ink: Color { PanelStyle.text(mode) }
    private var muted: Color { PanelStyle.secondary(mode) }
    private var step: SetupStep {
        SetupStep(enabled: store.useAccessibility, trusted: store.accessibilityTrusted, requested: requested)
    }

    var body: some View {
        VStack(spacing: 0) {
            emblem
            Text(language[.welcome])
                .font(.system(size: 25, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(language[.welcomeHint])
                .font(.system(size: 13))
                .foregroundStyle(muted)
                .padding(.top, 6)
            accessCard
                .padding(.top, 24)
            Spacer(minLength: 8)
            HStack(spacing: 14) {
                if step != .ready {
                    Button(language[.setupLater], action: close)
                        .buttonStyle(.plain)
                        .foregroundStyle(muted)
                        .keyboardShortcut(.cancelAction)
                }
                Button(action: performAction) {
                    Text(language[step.action])
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 21)
                        .frame(height: 34)
                        .background(Color(orbRGB: 0x1468D6), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 30)
        .padding(.top, 36)
        .padding(.bottom, 28)
        .frame(width: Self.size.width, height: Self.size.height)
        .foregroundStyle(ink)
        .overlay(alignment: .topTrailing) {
            Menu {
                Picker(language[.language], selection: $store.languageChoice) {
                    ForEach(LanguageChoice.allCases, id: \.self) { choice in
                        Text(choice.name(in: language)).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.inline)
            } label: {
                Label(store.languageChoice.name(in: language), systemImage: "globe")
                    .font(.system(size: 12))
            }
            .accessibilityLabel(language[.language])
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.top, 34)
            .padding(.trailing, 16)
        }
        .background {
            RadialGradient(colors: [
                Color(orbRGB: mode == .dark ? 0x1D3B61 : 0xD7EDFF), PanelStyle.surface(mode)
            ], center: UnitPoint(x: 0.5, y: 0.07), startRadius: 0, endRadius: 235)
        }
    }

    private var emblem: some View {
        ZStack {
            Ellipse()
                .stroke(Color.blue.opacity(0.24), lineWidth: 1)
                .frame(width: 129, height: 40)
                .rotationEffect(.degrees(-17))
            Circle().fill(Color(orbRGB: 0x57A5FC)).frame(width: 7).offset(x: 58, y: -22)
            Circle().fill(Color(orbRGB: 0x41C5DE)).frame(width: 5).offset(x: -52, y: 27)
            OrbArtwork(palette: .ocean, size: 68)
                .shadow(color: Color.blue.opacity(0.24), radius: 10, y: 5)
        }
        .frame(height: 92)
        .padding(.bottom, 8)
        .accessibilityHidden(true)
    }

    private var accessCard: some View {
        let ready = step == .ready
        let accent = ready ? Color(orbRGB: mode == .dark ? 0x54E2AB : 0x087251) : SessionStatus.running.ink(mode)
        let footnote: OrbText = ready ? .accessControl : (step == .settings ? .accessInstruction : .localFeatures)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "accessibility").foregroundStyle(accent).font(.system(size: 18))
                Text(language[.accessTitle]).font(.system(size: 15, weight: .semibold))
                Spacer()
                Label(language[step.status], systemImage: ready ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ready ? accent : muted)
            }
            Text(language[step == .settings ? .accessPath : .accessInfo])
                .font(.system(size: 13))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Text(language[footnote])
                .font(.system(size: 12))
                .foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .background(.white.opacity(mode == .dark ? 0.045 : 0.78),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(ink.opacity(0.09)))
    }

    private func performAction() {
        switch step {
        case .enable:
            store.setAccessibilityEnabled(true)
        case .request:
            requested = true
            AXSidebarNavigator.requestAccessibilityPermission()
        case .settings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        case .ready:
            close()
        }
    }
}
