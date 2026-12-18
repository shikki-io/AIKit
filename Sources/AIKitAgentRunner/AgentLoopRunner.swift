import AIKit
import CoreKit
import Foundation
import SwiftMCPCore

/// How one agent run is sized and told what to do.
public struct AgentLoopConfiguration: Sendable {
    /// What the model is told before the task: how to act, not what to do.
    public var systemPrompt: String
    public var temperature: Double
    public var maxTokens: Int
    public var maxIterations: Int
    public var wallClock: Duration
    public var grant: ToolGrant

    public init(
        systemPrompt: String,
        temperature: Double = 0.2,
        maxTokens: Int = 4096,
        maxIterations: Int = 40,
        wallClock: Duration = .seconds(3600),
        grant: ToolGrant = .all
    ) {
        self.systemPrompt = systemPrompt
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.maxIterations = maxIterations
        self.wallClock = wallClock
        self.grant = grant
    }
}

/// How a run ended, in the three words a host acts on.
public enum AgentLoopStatus: String, Sendable, Codable, Equatable {
    /// The model answered without a tool call: it considers itself done.
    case completed
    /// A limit stopped it while it was still working; what it did is kept.
    case incomplete
    /// The run could not be formed, or the server never answered something readable.
    case failed
}

/// What a run produced: why it stopped, what it said, and the evidence of how it got there.
public struct AgentLoopOutcome: Sendable, Equatable {
    public let terminalReason: ToolLoopTerminalReason
    public let status: AgentLoopStatus
    /// The model's last answer; empty when the run did not end on one.
    public let finalText: String
    public let entries: [AgentTranscriptEntry]
    public let toolCallCount: Int
    /// The failure as an operator should read it, nil on a clean stop.
    public let failure: String?
    public let startedAt: Date
    public let finishedAt: Date

    /// A run that never started: the host could not form it (no model, no provider), recorded like any other.
    public static func configurationFailure(prompt: String, detail: String, at start: Date = Date()) -> AgentLoopOutcome {
        AgentLoopOutcome(
            terminalReason: .configurationFailure, status: .failed, finalText: "",
            entries: [AgentTranscriptEntry(kind: .prompt, detail: prompt), AgentTranscriptEntry(kind: .error, detail: detail)],
            toolCallCount: 0, failure: detail, startedAt: start, finishedAt: Date())
    }
}

/// Runs a prompt through a provider and the tools of any MCP clients under AIKit's tool loop, and returns an outcome
/// that is always complete: a failure is an outcome with its reason, never a throw that loses the evidence.
public enum AgentLoopRunner {

    public static func run(
        prompt: String,
        provider: any AIProvider,
        clients: [any MCPToolClient],
        configuration: AgentLoopConfiguration
    ) async -> AgentLoopOutcome {
        let start = Date()
        let journal = InMemoryRepository<String, ToolJournalEntry>()
        var entries = [AgentTranscriptEntry(kind: .prompt, detail: prompt)]

        func finish(_ reason: ToolLoopTerminalReason, _ status: AgentLoopStatus, _ failure: String?, text: String = "")
            async -> AgentLoopOutcome
        {
            let called = await journalled(journal).sorted { $0.id < $1.id }
            if reason != .modelStopped { entries += callEntries(called) }
            return AgentLoopOutcome(
                terminalReason: reason, status: status, finalText: text, entries: entries, toolCallCount: called.count,
                failure: failure, startedAt: start, finishedAt: Date())
        }

        let loop: ToolLoop
        do {
            loop = try await ToolLoop.bind(clients: clients)
        } catch {
            entries.append(AgentTranscriptEntry(kind: .error, detail: error.localizedDescription))
            return await finish(.configurationFailure, .failed, error.localizedDescription)
        }
        let request = AIRequest(
            messages: [
                AIMessage(role: .system, content: configuration.systemPrompt),
                AIMessage(role: .user, content: prompt),
            ],
            temperature: configuration.temperature, maxTokens: configuration.maxTokens)
        do {
            let result = try await loop.run(
                request: request, provider: provider, grant: configuration.grant,
                limits: ToolLoopLimits(maxIterations: configuration.maxIterations, wallClock: configuration.wallClock),
                journal: journal)
            let called = Dictionary(uniqueKeysWithValues: await journalled(journal).map { ($0.callID, $0) })
            entries += messageEntries(result.messages.dropFirst(2), called: called)
            return await finish(.modelStopped, .completed, nil, text: result.response.content)
        } catch {
            let reason = ToolLoopTerminalReason(classifying: error)
            entries.append(AgentTranscriptEntry(kind: .error, detail: error.localizedDescription))
            let status: AgentLoopStatus = reason == .iterationBudgetSpent || reason == .wallClockSpent ? .incomplete : .failed
            return await finish(reason, status, error.localizedDescription)
        }
    }

    /// What the journal holds; a journal that cannot be read leaves the outcome without its call entries, never without itself.
    private static func journalled(_ journal: InMemoryRepository<String, ToolJournalEntry>) async -> [ToolJournalEntry] {
        do {
            return try await journal.list()
        } catch {
            return []
        }
    }

    private static func messageEntries(
        _ messages: ArraySlice<AIMessage>, called: [String: ToolJournalEntry]
    ) -> [AgentTranscriptEntry] {
        var entries: [AgentTranscriptEntry] = []
        for message in messages where message.role == .assistant {
            if !message.content.isEmpty { entries.append(AgentTranscriptEntry(kind: .assistant, detail: message.content)) }
            entries += callEntries(message.toolCalls?.compactMap { called[$0.id ?? ""] } ?? [])
        }
        return entries
    }

    private static func callEntries(_ journalled: [ToolJournalEntry]) -> [AgentTranscriptEntry] {
        journalled.flatMap { call in
            [
                AgentTranscriptEntry(kind: .toolCall, name: call.tool, detail: call.arguments),
                AgentTranscriptEntry(
                    kind: call.isError ? .toolError : .toolResult, name: call.tool,
                    detail: call.isError ? String(call.result.dropFirst("error: ".count)) : call.result),
            ]
        }
    }
}
