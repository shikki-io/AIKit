import CoreKit
import Foundation

// MARK: - MCPToolClient

/// One MCP server, as the tool loop needs it: who it is, what it exports, and how to run one of its tools.
///
/// A protocol rather than the concrete ``MCPEngine`` so the loop binds over the three shikki MCP surfaces —
/// `shikki-db`, `shikki-cli`, `shikki-chat` — without naming any of them, and so W3 can dispatch a call without
/// reaching into an engine's internals. ``MCPEngine`` conforms as it stands; nothing was added to it to make the
/// loop possible.
protocol MCPToolClient: Sendable {

    /// Which server this is. It travels with every bound tool, so a refusal — and, from W3, a journal entry — names
    /// the server that owns the call.
    var id: String { get }

    /// The tools this server exports.
    ///
    /// `@concurrent` (BR-62-03): a JSON-RPC round trip to the server, and the
    /// decode of a tool list that can be large.
    @concurrent
    func discoverTools() async throws -> [MCPTool]

    /// Runs one of them.
    ///
    /// `@concurrent`: the round trip plus whatever the tool itself does, which
    /// this package cannot bound.
    @concurrent
    func callTool(name: String, arguments: [String: String]) async throws -> MCPToolResult
}

// MARK: - ToolLoopError

/// Why a tool loop could not be bound, or could not route a call.
///
/// Its own type rather than cases of ``AIKitError``: the loop is internal to AIKit until a consumer links it (W4–W6
/// of this spec), while `AIKitError` is public, so every case added to it is an edit to `AIKitPublicAPI.txt`. The
/// wave that opens the door makes that edit once, for the loop's symbols and its error together, instead of twice.
enum ToolLoopError: Error, Equatable, Sendable, LocalizedError {

    /// The loop would have offered the model nothing (BR-TL-05).
    case noTools(clients: [String])

    /// A registered client did not answer its tool-list route. Never a partial toolset: a dropped server would let
    /// the model answer as though the tool did not exist.
    case discoveryFailed(client: String, reason: String)

    /// Two registered clients claim the same id, so a bound tool's provenance would be ambiguous.
    case duplicateClientID(String)

    /// Two clients export the same tool name, so a call naming it cannot be routed to one of them.
    case ambiguousTool(name: String, clients: [String])

    /// The model named a tool the loop does not carry.
    case unknownTool(name: String, available: [String])

    /// A client's declared input schema could not be written as the JSON Schema object an OpenAI `function` carries.
    case schemaUnrenderable(tool: String, client: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .noTools(let clients):
            clients.isEmpty
                ? """
                A tool loop was built over no MCP client, so it has nothing to offer the model. \
                Register at least one MCP client — shikki-db, shikki-cli or shikki-chat — before binding the loop: \
                a model with no tools does not fail loudly, it produces plausible fiction (BR-TL-05).
                """
                : """
                The \(clients.count) registered MCP client(s) — \(clients.joined(separator: ", ")) — export no tool, \
                so the loop has nothing to offer the model. Check that each server answers its tool-list route: \
                a model with no tools does not fail loudly, it produces plausible fiction (BR-TL-05).
                """

        case .discoveryFailed(let client, let reason):
            """
            The MCP client '\(client)' did not say what it exports, so no loop was bound: \(reason). \
            A loop is bound over every registered client or over none — a partial toolset is a silent capability loss.
            """

        case .duplicateClientID(let id):
            """
            Two registered MCP clients both call themselves '\(id)', so a bound tool could not say which server \
            owns it. Give each client its own id.
            """

        case .ambiguousTool(let name, let clients):
            """
            '\(name)' is exported by \(clients.joined(separator: " and ")), so a call naming it cannot be routed. \
            Rename one of them, or register only one of the two clients.
            """

        case .unknownTool(let name, let available):
            available.isEmpty
                ? "The model asked for '\(name)' and this loop carries no tool at all."
                : """
                The model asked for '\(name)', which this loop does not carry. It carries: \
                \(available.joined(separator: ", ")).
                """

        case .schemaUnrenderable(let tool, let client, let reason):
            """
            The input schema '\(client)' declares for '\(tool)' could not be written as a JSON Schema object, \
            so the tool was not offered rather than offered malformed: \(reason).
            """
        }
    }
}

// MARK: - BoundTool

/// One tool the loop offers the model, bound to the client that owns it.
struct BoundTool: Sendable, Equatable {

    /// The ``MCPToolClient/id`` that exports this tool.
    let clientID: String

    /// The tool as its server declared it.
    let tool: MCPTool

    /// The tool's input schema as the JSON Schema object an OpenAI `function` carries, written once at bind time so
    /// the projection cannot fail halfway through a conversation.
    let parametersSchema: String

    /// The name the model calls.
    var name: String { tool.name }
}

// MARK: - ToolLoop

/// The in-process tool loop's bound toolset (BR-TL-05, BR-TL-06).
///
/// W1 is the BINDING half: it discovers what every registered MCP client exports, refuses a toolless loop, and routes
/// a tool name back to the client that owns it. W2 bounds the projected toolset by the caller's capability grant
/// (`ToolProjection`, BR-TL-07); W3 executes a `tool_calls` response against these routes, bounded and journalled
/// (BR-TL-08, BR-TL-09).
///
/// In process, deliberately: `shikki-client` on iOS cannot spawn a child process at all, so a subprocess loop answers
/// the CLI only and would have to be written twice. AIKit is the one layer the CLI, the shield seats and the app can
/// all link.
struct ToolLoop: Sendable {

    /// Every bound tool, in a deterministic order: the clients in the order they were registered, and each client's
    /// tools in the order it declared them.
    let tools: [BoundTool]

    /// The registered clients, by id.
    private let clients: [String: any MCPToolClient]

    /// Tool name to the id of the client that exports it.
    private let routes: [String: String]

    private init(tools: [BoundTool], clients: [String: any MCPToolClient], routes: [String: String]) {
        self.tools = tools
        self.clients = clients
        self.routes = routes
    }

    // MARK: Binding

    /// Binds every tool the given clients export.
    ///
    /// - Throws: ``ToolLoopError/duplicateClientID(_:)`` before a byte is sent;
    ///   ``ToolLoopError/discoveryFailed(client:reason:)`` when a client does not answer;
    ///   ``ToolLoopError/ambiguousTool(name:clients:)`` when two clients export one name; and
    ///   ``ToolLoopError/noTools(clients:)`` when the result would be empty. Zero tools is refused, never silently
    ///   continued — that is the whole point of the wave.
    static func bind(clients: [any MCPToolClient]) async throws(ToolLoopError) -> ToolLoop {
        var registered: [String: any MCPToolClient] = [:]
        for client in clients {
            guard registered[client.id] == nil else {
                throw .duplicateClientID(client.id)
            }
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
                for tool in declared {
                    if let owner = routes[tool.name] {
                        throw .ambiguousTool(name: tool.name, clients: [owner, client.id])
                    }
                    routes[tool.name] = client.id
                    bound.append(
                        BoundTool(
                            clientID: client.id,
                            tool: tool,
                            parametersSchema: try parametersSchema(of: tool, client: client.id)
                        )
                    )
                }
            }
        }

        guard !bound.isEmpty else {
            throw .noTools(clients: clients.map(\.id))
        }

        return ToolLoop(tools: bound, clients: registered, routes: routes)
    }

    /// What every client declares, in registration order rather than in the order the servers happened to answer, so
    /// the toolset and the first refusal are both deterministic.
    ///
    /// A slot nobody filled becomes a named refusal rather than a vanished client: `zip` would otherwise shorten the
    /// toolset in silence.
    private static func discover(
        from clients: [any MCPToolClient]
    ) async -> [Result<[MCPTool], ToolLoopError>] {
        guard !clients.isEmpty else { return [] }

        return await withTaskGroup(
            of: (offset: Int, outcome: Result<[MCPTool], ToolLoopError>).self
        ) { group in
            for (offset, client) in clients.enumerated() {
                group.addTask {
                    do {
                        return (offset, .success(try await client.discoverTools()))
                    } catch {
                        return (
                            offset,
                            .failure(
                                .discoveryFailed(
                                    client: client.id,
                                    reason: AIProviderAttempt.describe(error)
                                )
                            )
                        )
                    }
                }
            }

            var outcomes: [Result<[MCPTool], ToolLoopError>] = clients.map {
                .failure(.discoveryFailed(client: $0.id, reason: "the client was never asked"))
            }
            for await answer in group {
                outcomes[answer.offset] = answer.outcome
            }
            return outcomes
        }
    }

    // MARK: Routing

    /// The client that exports `name`.
    func client(forTool name: String) throws(ToolLoopError) -> any MCPToolClient {
        guard let owner = routes[name], let client = clients[owner] else {
            throw .unknownTool(name: name, available: tools.map(\.name))
        }
        return client
    }

    /// The bound tool `name` names, or nil when the loop does not carry it.
    func tool(named name: String) -> BoundTool? {
        tools.first { $0.name == name }
    }

    // MARK: Projection

    /// The toolset as the native OpenAI `tools` array AIKit's wire already carries (BR-TL-06).
    ///
    /// Never a textual tool protocol: prompting a model to write a tool call as prose is the shield defect this spec
    /// exists to end, and `OpenAIChatCodec` has carried a real `tools` array since AIKit #18.
    ///
    /// W2 moves this projection into `ToolProjection` and bounds it by the caller's capability grant (BR-TL-07); the
    /// shape it produces is this one.
    var openAITools: [AITool] {
        tools.map {
            AITool(name: $0.name, description: $0.tool.description, parametersSchema: $0.parametersSchema)
        }
    }

    /// A tool's input schema as the JSON Schema object an OpenAI `function` carries.
    ///
    /// A server that declares no schema still gets a valid object schema: an empty `properties` says "this tool takes
    /// no argument", which is a schema, whereas an absent `type` is not — and a provider refuses the latter.
    ///
    /// Written through the fleet codec, whose `sortedKeys` makes the bytes deterministic: the same tool renders the
    /// same schema on every host and in every run.
    static func parametersSchema(of tool: MCPTool, client: String) throws(ToolLoopError) -> String {
        let properties = (tool.inputSchema?.properties ?? [:]).mapValues { property in
            var member: [String: JSONValue] = ["type": .string(property.type)]
            if let description = property.description {
                member["description"] = .string(description)
            }
            return JSONValue.object(member)
        }

        let schema = JSONValue.object([
            "type": .string(tool.inputSchema?.type ?? "object"),
            "properties": .object(properties),
        ])

        let rendered: Data
        do {
            rendered = try JSONCodec().encode(schema)
        } catch {
            throw .schemaUnrenderable(tool: tool.name, client: client, reason: "\(error)")
        }

        guard let text = String(bytes: rendered, encoding: .utf8) else {
            throw .schemaUnrenderable(
                tool: tool.name, client: client, reason: "the rendered schema is not valid UTF-8")
        }
        return text
    }
}
