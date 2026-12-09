import Foundation

// MARK: - AgentProviding
//
// The provider-agnostic seam: give a prompt, get raw output, or throw.
// Moved from shikki (`SpecPipeline.swift`, BR-SP-01) with CLISubprocessProvider,
// FallbackProviderChain and LMStudioProvider, which implement it.

/// Protocol for agent invocation (AI-provider agnostic).
protocol AgentProviding: Sendable {

    /// What this backend is called, as settings name it.
    var id: String { get }

    /// Run a prompt through the agent and return the raw output.
    ///
    /// `@concurrent` (BR-62-03): a conformer spawns a CLI and drains its
    /// stdout until the process exits — a subprocess's whole lifetime, which
    /// no caller's actor may be made to hold.
    @concurrent
    func run(prompt: String, timeout: TimeInterval) async throws -> String
}
