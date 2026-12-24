import CoreKit
import Foundation
import Logging
import SwiftMCPCore

// MARK: - ToolLoopLimits

/// How far one run may go (BR-TL-09), and what it may spend on context. Every number is injected so a caller sizes
/// the loop for its model and device.
///
/// The two character limits exist because a local model pays for context in wall-clock seconds, not in money.
/// Measured 2026-12-23 on Qwen 4 35B-A3B: a 24,050-character prompt took 33.1 s to first token cold against 1.8 s
/// once the server had the prefix cached, so prefill costs roughly 5.5 s per 1,000 tokens. The prefix is re-sent on
/// every turn, and one oversized tool result poisons every turn after it.
public struct ToolLoopLimits: Sendable, Equatable {
    public var maxIterations: Int
    public var wallClock: Duration
    /// The most the system prompt and the projected toolset may cost together, checked before the first turn.
    public var maxPromptCharacters: Int
    /// The most one tool result may add to the conversation before it is trimmed.
    public var maxToolResultCharacters: Int

    public init(
        maxIterations: Int = 8,
        wallClock: Duration = .seconds(300),
        maxPromptCharacters: Int = 8_000,
        maxToolResultCharacters: Int = 4_000
    ) {
        self.maxIterations = maxIterations
        self.wallClock = wallClock
        self.maxPromptCharacters = maxPromptCharacters
        self.maxToolResultCharacters = maxToolResultCharacters
    }
}

// MARK: - ToolLoopResult

/// What a finished run produced.
public struct ToolLoopResult: Sendable, Equatable {
    /// The model's last answer, the one that called no tool.
    public let response: AIResponse
    /// The whole conversation, tool calls and their results included.
    public let messages: [AIMessage]
    /// Model turns taken.
    public let iterations: Int
    /// Tool calls executed.
    public let toolCallCount: Int
}

// MARK: - Run

extension ToolLoop {
    private static let logger = Logger(label: "aikit.tools.loop")

    /// Runs `request` against `provider`, executing every tool call the model makes, in process, until it answers
    /// without one (BR-TL-06, BR-TL-09).
    ///
    /// A call that fails comes back to the model as that tool's result. A call the loop cannot route does too, naming
    /// the tools it does carry. The loop itself ends only on an answer, on ``ToolLoopLimits/maxIterations``, or on
    /// ``ToolLoopLimits/wallClock``.
    ///
    /// - Throws: ``ToolLoopError/noTools(clients:)`` when the grant leaves nothing to offer;
    ///   ``ToolLoopError/iterationLimit(_:)``; ``ToolLoopError/deadlineExceeded(_:)``; and whatever `provider` throws.
    public func run(
        request: AIRequest,
        provider: any AIProvider,
        grant: ToolGrant = .all,
        limits: ToolLoopLimits = ToolLoopLimits(),
        journal: any RepositoryProtocol<String, ToolJournalEntry> = InMemoryRepository()
    ) async throws -> ToolLoopResult {
        let projection = projection(grant: grant)
        guard !projection.tools.isEmpty else {
            throw ToolLoopError.noTools(clients: Set(tools.map(\.clientID)).sorted())
        }
        let prompt = projection.characterCount + (request.systemPrompt?.count ?? 0)
        guard prompt <= limits.maxPromptCharacters else {
            throw ToolLoopError.promptBudgetExceeded(
                characters: prompt, budget: limits.maxPromptCharacters, tools: projection.tools.count)
        }
        return try await withThrowingTaskGroup(of: ToolLoopResult?.self) { group in
            group.addTask {
                try await self.turns(
                    request: request, provider: provider, projection: projection, limits: limits, journal: journal)
            }
            group.addTask {
                try await Task.sleep(for: limits.wallClock)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let result = first else { throw ToolLoopError.deadlineExceeded(limits.wallClock) }
            return result
        }
    }

    private func turns(
        request: AIRequest,
        provider: any AIProvider,
        projection: ToolProjection,
        limits: ToolLoopLimits,
        journal: any RepositoryProtocol<String, ToolJournalEntry>
    ) async throws -> ToolLoopResult {
        let maxIterations = limits.maxIterations
        var messages = request.messages
        var calls = 0
        for iteration in 1...max(1, maxIterations) {
            var turn = request
            turn.messages = messages
            turn.tools = projection.functions
            let response = try await provider.complete(request: turn)
            guard let requested = response.toolCalls, !requested.isEmpty else {
                messages.append(AIMessage(role: .assistant, content: response.content))
                return ToolLoopResult(
                    response: response, messages: messages, iterations: iteration, toolCallCount: calls)
            }
            let identified = requested.enumerated().map { offset, call in
                AIToolCall(id: call.id ?? "call_\(iteration)_\(offset)", name: call.name, arguments: call.arguments)
            }
            messages.append(AIMessage(role: .assistant, content: response.content, toolCalls: identified))
            for call in identified {
                try Task.checkCancellation()
                let outcome = await execute(call, iteration: iteration, projection: projection)
                do {
                    try await journal.save(outcome.entry.id, data: outcome.entry)
                } catch {
                    Self.logger.warning("tool journal could not record \(outcome.entry.id): \(error)")
                }
                let carried = TrimmedText.trimming(
                    outcome.entry.result,
                    to: limits.maxToolResultCharacters,
                    note: TrimmedText.toolResultNote)
                messages.append(AIMessage(role: .tool, content: carried.text, toolCallId: call.id))
                calls += 1
            }
        }
        throw ToolLoopError.iterationLimit(maxIterations)
    }

    private func execute(
        _ call: AIToolCall, iteration: Int, projection: ToolProjection
    ) async -> (entry: ToolJournalEntry, isError: Bool) {
        let started = ContinuousClock.now
        func entry(tool: String, client: String?, result: String, isError: Bool) -> ToolJournalEntry {
            ToolJournalEntry(
                at: Date(), iteration: iteration, callID: call.id ?? "", tool: tool, clientID: client,
                arguments: call.arguments, result: result, isError: isError,
                durationMs: started.duration(to: .now).wholeMilliseconds)
        }
        guard let projected = projection.resolve(wireName: call.name) else {
            let known = projection.tools.map(\.wireName).joined(separator: ", ")
            return (entry(tool: call.name, client: nil, result: "error: this loop carries no tool '\(call.name)'. It carries: \(known).", isError: true), true)
        }
        let owner = projected.bound
        let arguments: JSONValue?
        do {
            arguments = try Self.decodeArguments(call.arguments)
        } catch {
            return (entry(tool: owner.name, client: owner.clientID, result: "error: the arguments are not valid JSON: \(error)", isError: true), true)
        }
        do {
            let client = try client(forTool: owner.name)
            let reply = try await client.call(tool: owner.name, arguments: arguments)
            let (text, failed) = Self.read(reply)
            return (entry(tool: owner.name, client: owner.clientID, result: text, isError: failed), failed)
        } catch {
            let text = "error: \(owner.name) failed: \(AIProviderAttempt.describe(error))"
            return (entry(tool: owner.name, client: owner.clientID, result: text, isError: true), true)
        }
    }

    /// The arguments a model wrote as a typed value; an empty string is no arguments.
    static func decodeArguments(_ text: String) throws -> JSONValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try JSONCodec().decode(JSONValue.self, from: Data(trimmed.utf8))
    }

    /// A reply carrying no content blocks, as the text a model reads.
    ///
    /// A server may answer with any JSON, and then the JSON itself is the answer. Encoding a value that was just
    /// decoded cannot fail in practice, so the failure is reported rather than passed off as an empty string: a
    /// model given "" cannot tell an empty answer from one that could not be read.
    private static func jsonText(of reply: JSONValue) -> String {
        do {
            let encoded = try JSONCodec().encode(reply)
            guard let text = String(bytes: encoded, encoding: .utf8) else {
                return "[the server's reply is not UTF-8 text]"
            }
            return text
        } catch {
            return "[the server's reply could not be read back as JSON: \(error)]"
        }
    }

    /// A tool's reply as the text a model reads, and whether the server reported it as an error.
    static func read(_ reply: JSONValue) -> (text: String, isError: Bool) {
        let failed = reply["isError"]?.boolValue ?? false
        guard let blocks = reply["content"]?.arrayValue else {
            return (jsonText(of: reply), failed)
        }
        let text = blocks.map { block -> String in
            if block["type"]?.stringValue == "text", let text = block["text"]?.stringValue { return text }
            return "[\(block["type"]?.stringValue ?? "unknown") content not shown]"
        }.joined(separator: "\n")
        return ((failed ? "error: " : "") + text, failed)
    }
}
