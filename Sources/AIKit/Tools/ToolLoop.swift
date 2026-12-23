import CoreKit
import Foundation
import SwiftMCPCore

// MARK: - ToolLoopError

/// Why a tool loop could not be bound, or could not finish.
public enum ToolLoopError: Error, Equatable, Sendable, LocalizedError {
    /// The loop would have offered the model nothing.
    case noTools(clients: [String])
    /// A registered client did not answer its tool-list route. Never a partial toolset.
    case discoveryFailed(client: String, reason: String)
    /// Two registered clients claim the same id, so a bound tool's provenance would be ambiguous.
    case duplicateClientID(String)
    /// Two clients export the same tool name, so a call naming it cannot be routed to one of them.
    case ambiguousTool(name: String, clients: [String])
    /// The loop does not carry the named tool.
    case unknownTool(name: String, available: [String])
    /// The model kept calling tools until the iteration budget ran out.
    case iterationLimit(Int)
    /// The wall clock ran out before the model stopped calling tools.
    case deadlineExceeded(Duration)
    /// The system prompt and the projected toolset cost more than the run may spend on every turn.
    case promptBudgetExceeded(characters: Int, budget: Int, tools: Int)

    public var errorDescription: String? {
        switch self {
        case .noTools(let clients):
            clients.isEmpty
                ? """
                A tool loop was built over no MCP client, so it has nothing to offer the model. \
                Register at least one MCP client before binding the loop: a model with no tools does not fail \
                loudly, it produces plausible fiction (BR-TL-05).
                """
                : """
                The registered MCP client(s) — \(clients.joined(separator: ", ")) — offer no tool the grant allows, \
                so the loop has nothing to offer the model. Check that each server answers its tool-list route and \
                that the grant names a tool one of them exports: a model with no tools does not fail loudly, it \
                produces plausible fiction (BR-TL-05).
                """
        case .discoveryFailed(let client, let reason):
            """
            The MCP client '\(client)' did not say what it exports, so no loop was bound: \(reason). \
            A loop is bound over every registered client or over none — a partial toolset is a silent capability loss.
            """
        case .duplicateClientID(let id):
            "Two registered MCP clients both call themselves '\(id)'. Give each client its own id."
        case .ambiguousTool(let name, let clients):
            "'\(name)' is exported by \(clients.joined(separator: " and ")), so a call naming it cannot be routed."
        case .unknownTool(let name, let available):
            available.isEmpty
                ? "The model asked for '\(name)' and this loop carries no tool at all."
                : "The model asked for '\(name)', which this loop does not carry. It carries: \(available.joined(separator: ", "))."
        case .iterationLimit(let limit):
            "The model was still calling tools after \(limit) iterations; the loop stopped (BR-TL-09). Raise the limit or narrow the task."
        case .deadlineExceeded(let limit):
            "The loop did not finish within \(limit); it stopped (BR-TL-09). Raise the wall clock or narrow the task."
        case .promptBudgetExceeded(let characters, let budget, let tools):
            """
            The system prompt and \(tools) projected tool(s) cost \(characters) characters and this run may spend \
            \(budget). Every turn re-sends the whole prefix, so this is refused before the first one rather than \
            paid repeatedly. Remedy: narrow the toolset with ToolGrant.only(_:) or ToolGrant.clients(_:), or raise \
            ToolLoopLimits.maxPromptCharacters knowing what the prefill costs. Measured 2026-12-23: binding \
            shikki-db, shikki-cli and moto whole is 62 tools and ~60,000 characters, and on Qwen 4 35B-A3B a cold \
            prefill runs about 5.5 s per 1,000 tokens.
            """
        }
    }
}

// MARK: - BoundTool

/// One tool the loop carries, bound to the client that owns it.
public struct BoundTool: Sendable, Equatable {
    /// The ``MCPToolClient/id`` that exports this tool.
    public let clientID: String
    /// The tool as its server declared it.
    public let descriptor: MCPToolDescriptor

    /// The name the server knows the tool by.
    public var name: String { descriptor.name }
}

// MARK: - ToolLoop

/// The in-process tool loop: binds every tool the registered MCP clients export, projects them to the
/// model's native `tools` array bounded by a grant, and executes the model's `tool_calls` against the.
public struct ToolLoop: Sendable {
    /// Every bound tool, clients in registration order and each client's tools in the order it declared them.
    public let tools: [BoundTool]
    private let clients: [String: any MCPToolClient]
    private let routes: [String: String]

    /// Binds every tool the given clients export.
    public static func bind(clients: [any MCPToolClient]) async throws(ToolLoopError) -> ToolLoop {
        var registered: [String: any MCPToolClient] = [:]
        for client in clients {
            guard registered[client.id] == nil else { throw .duplicateClientID(client.id) }
            registered[client.id] = client
        }
        let discovered = await discover(from: clients)
        var bound: [BoundTool] = []
        var routes: [String: String] = [:]
        for (client, outcome) in zip(clients, discovered) {
            switch outcome {
            case .failure(let refusal):
                throw refusal
            case .success(let declared):
                for descriptor in declared {
                    if let owner = routes[descriptor.name] {
                        throw .ambiguousTool(name: descriptor.name, clients: [owner, client.id])
                    }
                    routes[descriptor.name] = client.id
                    bound.append(BoundTool(clientID: client.id, descriptor: descriptor))
                }
            }
        }
        guard !bound.isEmpty else { throw .noTools(clients: clients.map(\.id)) }
        return ToolLoop(tools: bound, clients: registered, routes: routes)
    }

    private static func discover(
        from clients: [any MCPToolClient]
    ) async -> [Result<[MCPToolDescriptor], ToolLoopError>] {
        guard !clients.isEmpty else { return [] }
        return await withTaskGroup(
            of: (offset: Int, outcome: Result<[MCPToolDescriptor], ToolLoopError>).self
        ) { group in
            for (offset, client) in clients.enumerated() {
                group.addTask {
                    do {
                        return (offset, .success(try await client.listTools()))
                    } catch {
                        return (
                            offset,
                            .failure(.discoveryFailed(client: client.id, reason: AIProviderAttempt.describe(error)))
                        )
                    }
                }
            }
            var outcomes: [Result<[MCPToolDescriptor], ToolLoopError>] = clients.map {
                .failure(.discoveryFailed(client: $0.id, reason: "the client was never asked"))
            }
            for await answer in group { outcomes[answer.offset] = answer.outcome }
            return outcomes
        }
    }

    /// The client that exports `name`.
    public func client(forTool name: String) throws(ToolLoopError) -> any MCPToolClient {
        guard let owner = routes[name], let client = clients[owner] else {
            throw .unknownTool(name: name, available: tools.map(\.name))
        }
        return client
    }

    /// The bound tool `name` names, or nil when the loop does not carry it.
    public func tool(named name: String) -> BoundTool? {
        tools.first { $0.name == name }
    }
}
