import Foundation

/// Common interface implemented by every AI tool session adapter.
/// Conform to this protocol to add support for a new local or desktop AI assistant.
public protocol SessionAdapter {
    var source: SessionSource { get }
    func fetchSessions(limit: Int) -> [AgentSession]
}
