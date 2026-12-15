import CoreKit
import Foundation
import Logging
import SwiftMCPCore

// MARK: - ToolLoopLimits

/// How far one run may go (BR-TL-09). Both numbers are injected so a caller sizes the loop for its model and device.
public struct ToolLoopLimits: Sendable, Equatable {
    public var maxIterations: Int
    public var wallClock: Duration

    public init(maxIterations: Int = 8, wallClock: Duration = .seconds(300)) {
        self.maxIterations = maxIterations
        self.wallClock = wallClock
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
        return try await withThrowingTaskGroup(of: ToolLoopResult?.self) { group in
            group.addTask {
                try await self.turns(
                    request: request, provider: provider, projection: projection, maxIterations: limits.maxIterations,
                    journal: journal)
            }
            group.addTask {
                try await Task.sleep(for: limits.wallClock)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw ToolLoopError.deadlineExceeded(limits.wallClock) }
            guard let result = first else { throw ToolLoopError.deadlineExceeded(limits.wallClock) }
            return result
        }
    }

    private func turns(
        request: AIRequest,
        provider: any AIProvider,
        projection: ToolProjection,
        maxIterations: Int,
        journal: any RepositoryProtocol<String, ToolJournalEntry>
    ) async throws -> ToolLoopResult {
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
                messages.append(AIMessage(role: .tool, content: outcome.entry.result, toolCallId: call.id))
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

    /// A tool's reply as the text a model reads, and whether the server reported it as an error.
    static func read(_ reply: JSONValue) -> (text: String, isError: Bool) {
        let failed = reply["isError"]?.boolValue ?? false
        guard let blocks = reply["content"]?.arrayValue else {
            return ((try? JSONCodec().encode(reply)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "", failed)
        }
        let text = blocks.map { block -> String in
            if block["type"]?.stringValue == "text", let text = block["text"]?.stringValue { return text }
            return "[\(block["type"]?.stringValue ?? "unknown") content not shown]"
        }.joined(separator: "\n")
        return ((failed ? "error: " : "") + text, failed)
    }
}
