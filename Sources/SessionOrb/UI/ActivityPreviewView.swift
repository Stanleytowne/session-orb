import SwiftUI

struct ActivityPreviewView: View {
    let session: AgentSession
    let activity: SessionActivity
    let width: CGFloat
    let language: AppLanguage
    @Environment(\.colorScheme) private var mode
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var muted: Color { PanelStyle.secondary(mode) }
    private var ink: Color { PanelStyle.text(mode) }
    private var surface: Color { PanelStyle.surface(mode) }
    private var title: String {
        switch activity.origin {
        case .transcript: return language[.activity]
        case .summary: return language[.summary]
        case .status: return language[.history]
        }
    }

    private var limitation: String? {
        switch activity.origin {
        case .transcript: return nil
        case .summary: return language[.summaryOnly]
        case .status:
            if session.isRemote { return language[.remoteOnly] }
            return activity.steps.isEmpty ? language[.noSteps] : language[.statusOnly]
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11.5, weight: .medium))
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer(minLength: 0)
                if language == .chinese || width >= 225 {
                    Text(language[session.status.label])
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(session.status.ink(mode))
                }
            }
            .foregroundStyle(muted)
            Text(session.displayTitle(in: language))
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 7)
                .foregroundStyle(ink)
            if !activity.steps.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(activity.steps.indices, id: \.self) { index in
                        let last = index == activity.steps.count - 1
                        step(activity.steps[index], latest: last)
                            .padding(.bottom, last ? 0 : 13)
                            .background(alignment: .leading) {
                                if !last {
                                    Rectangle().fill(muted.opacity(0.25)).frame(width: 1)
                                        .padding(.leading, 9.5).offset(y: 10)
                                }
                            }
                    }
                }
                .padding(.top, 16)
            }
            if let limitation {
                Text(limitation)
                    .font(.system(size: 11.5))
                    .foregroundStyle(muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            }
        }
        .padding(16)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            ZStack {
                if !reduceTransparency { VisualEffectView() }
                surface.opacity(reduceTransparency ? 1 : 0.94)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(ink.opacity(mode == .dark ? 0.16 : 0.11), lineWidth: 0.8))
    }

    private func step(_ step: ActivityStep, latest: Bool) -> some View {
        let tint: Color = {
            switch step.kind {
            case .error: return SessionStatus.error.ink(mode)
            case .question: return SessionStatus.waitingApproval.ink(mode)
            case .done, .reply: return SessionStatus.unread.ink(mode)
            default: return latest ? SessionStatus.running.ink(mode) : muted
            }
        }()
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: step.kind.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 20, height: 20)
                .background(Circle().fill(surface).frame(width: 24, height: 24))
                .overlay(Circle().fill(tint.opacity(0.10)))
            Text(language[step.text])
                .font(.system(size: 12.5, weight: latest ? .medium : .regular))
                .foregroundStyle(ink.opacity(latest ? 1 : 0.86))
                .lineSpacing(2)
                .lineLimit(latest ? 3 : 2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
            if let date = step.time, width >= 260 {
                Text(Self.timeString(date))
                    .font(.system(size: 10.5, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(muted)
                    .frame(height: 20)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static func timeString(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute, .second], from: date)
        if Calendar.current.isDateInToday(date) {
            return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        }
        return String(format: "%02d/%02d %02d:%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }
}

private extension ActivityStep.Kind {
    var symbol: String {
        switch self {
        case .start: return "play.fill"
        case .progress: return "waveform"
        case .read: return "doc.text"
        case .edit: return "pencil"
        case .search: return "magnifyingglass"
        case .tool: return "terminal"
        case .test: return "checklist"
        case .question: return "questionmark"
        case .reply: return "text.bubble"
        case .done: return "checkmark"
        case .error: return "exclamationmark"
        case .stopped: return "stop.fill"
        }
    }
}
