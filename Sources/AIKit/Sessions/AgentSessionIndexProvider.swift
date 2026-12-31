import Foundation

// MARK: - AgentSessionIndexProvider

/// Provider-agnostic surface for "what agent sessions can I resume on disk".
public protocol AgentSessionIndexProvider: Sendable {
    /// Human/provider identifier ("claude-code", "gemma", …).
    var providerID: String { get }
    /// Scan the provider's session store, newest-first.
    func scanSessions(limit: Int?) throws -> [AgentSessionEntry]
    /// The shell invocation that resumes a given session id.
    func resumeInvocation(sessionID: String) -> [String]
}

/// claude-code conformer — thin instance facade over the static scanner.
public struct ClaudeSessionIndexProvider: AgentSessionIndexProvider {
    public let providerID = "claude-code"
    public init() {}

    public func scanSessions(limit: Int?) throws -> [AgentSessionEntry] {
        try ClaudeSessionIndex.scan(limit: limit)
    }

    public func resumeInvocation(sessionID: String) -> [String] {
        ["claude", "--resume", sessionID]
    }
}
