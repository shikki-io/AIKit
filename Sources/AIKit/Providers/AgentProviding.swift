import Foundation

// MARK: - AgentProviding

/// Protocol for agent invocation (AI-provider agnostic).
protocol AgentProviding: Sendable {
    /// What this backend is called, as settings name it.
    var id: String { get }

    /// Run a prompt through the agent and return the raw output.
    @concurrent
    func run(prompt: String, timeout: TimeInterval) async throws -> String
}
