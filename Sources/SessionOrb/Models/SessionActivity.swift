import Foundation

/// Locations come from the local adapters, never from webhook titles, IDs or workspaces.
enum ActivitySource: Equatable {
    case codex(URL)
    case antigravity(URL)
    case deepSeek(projection: URL, sessions: URL)
}

struct ActivityStep: Equatable {
    enum Kind {
        case start, progress, read, edit, search, tool, test, question, reply, done, error, stopped
    }

    let kind: Kind
    let text: OrbText
    let time: Date?

    static func status(_ status: SessionStatus, at date: Date, detail: OrbText? = nil) -> ActivityStep {
        let kind: Kind
        switch status {
        case .running: kind = .progress
        case .waitingApproval: kind = .question
        case .error: kind = .error
        case .idle: kind = .stopped
        case .done, .unread: kind = .done
        }
        return ActivityStep(kind, detail ?? status.label, date)
    }

    init(_ kind: Kind, _ text: String, _ time: Date? = nil) {
        self.init(kind, OrbText(verbatim: text), time)
    }

    init(_ kind: Kind, _ text: OrbText, _ time: Date? = nil) {
        self.kind = kind
        self.text = text
        self.time = time
    }
}

struct SessionActivity: Equatable {
    enum Origin {
        case transcript, summary, status
    }
    static let limit = 5
    let origin: Origin
    let steps: [ActivityStep]
}
