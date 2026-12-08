import Foundation
import Logging

/// The in-process tool loop: the one place a model is handed native tools and asked to act.
///
/// W1 of spec 08782a59 (`local-provider-in-process-tool-loop`), BR-TL-05 and BR-TL-06.
///
/// WHY IT IS HERE AND NOT IN THE CLI. Three consumers need the same loop — `shikki dispatch-impl`, the shield
/// seats, and `shikki-client`'s chat — and `shikki-client` on iOS cannot spawn a child process at all. A
/// subprocess loop answers the CLI only and has to be written twice, so the loop is in-process and lives in the
/// one package all three link.
///
/// WHAT THIS WAVE LANDS. The BINDING: a loop is bound over N ``MCPToolClient``s, it caches the tools they report,
/// and it REFUSES to exist with an empty toolset. That refusal is the whole point. A toolless model does not fail
/// loudly — it answers "Task completed" without editing a file (flow `01a24803`) — so "no tools" has to be an
/// error at construction rather than a quiet `tools: []` on the wire.
///
/// WHY IT IS INTERNAL. BR-AIL-21 makes a `public` keyword a decision recorded in `AIKitPublicAPI.txt` and reviewed
/// as an allowlist edit. Nothing outside this package links the loop yet — W4, W5 and W6 are the consumer waves,
/// one per repo — and the surface is still growing (W2 adds the projection, W3 the turn loop). Exporting an
/// unfinished API would churn that allowlist three times, so the `public` edit belongs to the wave that completes
/// the type, not to this one.
///
/// WHAT IT DOES NOT LAND YET, by wave:
///   * W2 projects a bound tool onto an OpenAI `function`, bounded by the caller's capability grant (BR-TL-07).
///     Until then this type exposes the MCP tools it bound, not a wire-ready `tools` array.
///   * W3 adds the turn loop itself — dispatching a `tool_calls` reply to its client, feeding the result back as a
///     `tool` message, the injected iteration and wall-clock bounds, the one-concurrent-24B cap, and the journal
///     (BR-TL-08, BR-TL-09).
final class ToolLoop: Sendable {

    /// Every tool the loop bound, in client order and then in the order each client reported them. Never empty: a
    /// loop with no tools is not constructed.
    let tools: [BoundTool]

    /// Tool names a later client also claimed and which were therefore NOT bound, each qualified by the client that
    /// lost it (`shikki-cli.search`). First registration wins, because the model calls a tool by its bare name and
    /// a silent re-bind would run the OTHER server's tool under the name the model read. Kept as data rather than
    /// only logged so the shadowing is assertable.
    let shadowedTools: [String]

    /// The clients, by id — the half of the binding W3's dispatch needs.
    private let clientsByID: [String: any MCPToolClient]

    /// Binds a loop over `clients`, asking each one for its tools.
    ///
    /// Discovery happens HERE, once, rather than per turn: the toolset a model is offered must not change under it
    /// mid-conversation, and a server that is down must be found before a prompt is spent.
    ///
    /// - Parameters:
    ///   - clients: the MCP servers to bind. Each must carry a distinct ``MCPToolClient/id``.
    ///   - logger: where the shadowing warnings go.
    /// - Throws: ``ToolLoopError`` — and nothing partial. One unreachable server fails the whole binding, because a
    ///   partial toolset is a quietly weaker model and the caller cannot tell the difference from the answer.
    init(
        clients: [any MCPToolClient],
        logger: Logger = Logger(label: "aikit.tools.loop")
    ) async throws(ToolLoopError) {
        guard !clients.isEmpty else { throw .noClientsRegistered }

        var bound: [BoundTool] = []
        var shadowed: [String] = []
        var boundNames: Set<String> = []
        var byID: [String: any MCPToolClient] = [:]

        for client in clients {
            guard byID.updateValue(client, forKey: client.id) == nil else {
                throw .duplicateClientID(client.id)
            }

            let discovered: [MCPTool]
            do {
                discovered = try await client.discoverTools()
            } catch {
                throw ToolLoopError.discoveryFailed(
                    client: client.id,
                    cause: AIProviderAttempt.describe(error)
                )
            }

            for tool in discovered {
                guard boundNames.insert(tool.name).inserted else {
                    let qualified = "\(client.id).\(tool.name)"
                    shadowed.append(qualified)
                    logger.warning(
                        """
                        \(qualified) was NOT offered to the model: a tool named '\(tool.name)' is already bound \
                        from another client, and a model calls a tool by its bare name. Rename one of the two.
                        """
                    )
                    continue
                }
                bound.append(BoundTool(clientID: client.id, tool: tool))
            }
        }

        guard !bound.isEmpty else {
            throw .noToolsDiscovered(clients: clients.map(\.id))
        }

        tools = bound
        shadowedTools = shadowed
        clientsByID = byID
    }

    /// The bound tool a model's call names, or nil when the model asked for something that was never offered.
    func boundTool(named name: String) -> BoundTool? {
        tools.first { $0.name == name }
    }

    /// The client that owns the tool a model's call names — which server a `tool_calls` entry dispatches to.
    func client(owning toolName: String) -> (any MCPToolClient)? {
        guard let bound = boundTool(named: toolName) else { return nil }
        return clientsByID[bound.clientID]
    }
}

// MARK: - One bound tool

/// One tool the loop may offer a model, and the client that owns it.
///
/// The pair, not the tool alone: a `tool_calls` entry names a tool and nothing else, so without the owning client
/// recorded at bind time the loop would have to guess which server to dispatch to.
struct BoundTool: Sendable, Equatable {

    /// The ``MCPToolClient/id`` that reported this tool.
    let clientID: String

    /// The tool as its server described it.
    let tool: MCPTool

    /// The name a model calls it by.
    var name: String { tool.name }

    /// `clientID.name` — how a log line or an error names this tool unambiguously.
    var qualifiedName: String { "\(clientID).\(name)" }
}

// MARK: - Errors

/// Why a tool loop could not be bound. Every case names the remedy, because the alternative to an error here is a
/// model that answers plausibly without having touched anything.
enum ToolLoopError: Error, LocalizedError, Equatable, Sendable {

    /// The loop was handed no MCP client at all.
    case noClientsRegistered

    /// Clients were registered, and every one of them reported zero tools.
    case noToolsDiscovered(clients: [String])

    /// One client's discovery call failed, so the toolset would have been partial.
    case discoveryFailed(client: String, cause: String)

    /// Two clients claim the same id, which would have collapsed one of them.
    case duplicateClientID(String)

    var errorDescription: String? {
        switch self {
        case .noClientsRegistered:
            """
            No MCP client was registered, so no tool loop was bound and nothing was sent to the model. Register at \
            least one MCP server (shikki-db, shikki-cli, shikki-chat) before constructing the loop — a model with \
            no tools cannot act, it can only describe acting.
            """

        case .noToolsDiscovered(let clients):
            """
            \(clients.count) MCP client(s) answered and none exposed a tool: \(clients.joined(separator: ", ")). \
            Nothing was sent to the model. Check that each server is the one you meant and that its /tools/list \
            really lists tools — an empty toolset is refused here rather than sent as `tools: []`.
            """

        case .discoveryFailed(let client, let cause):
            """
            The MCP client '\(client)' could not be asked for its tools, so the loop was NOT bound with a partial \
            toolset: \(cause). Fix or deregister that server — a model offered some of the tools answers as \
            confidently as one offered all of them.
            """

        case .duplicateClientID(let id):
            """
            Two MCP clients are both registered as '\(id)', and the second would have replaced the first. Give each \
            server a distinct id so a tool call can name the server it dispatches to.
            """
        }
    }
}
