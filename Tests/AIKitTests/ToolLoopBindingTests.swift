import CoreKit
import Foundation
import Testing

@testable import AIKit

/// An MCP server that answers with a fixed toolset, or fails, and records what it was asked.
///
/// A stub rather than a `MockHTTPTransport` behind a real ``MCPEngine``: the subject here is the BINDING over N
/// servers, and `MCPEngineTests` already proves that one engine's `/tools/list` and `/tools/call` parse.
private final class StubMCPToolClient: MCPToolClient, Sendable {
    let id: String
    let displayName: String
    private let tools: [MCPTool]
    private let failure: (any Error)?
    private let discoveries = LockedState(0)

    /// How many times this client was asked for its tools.
    var discoveryCount: Int { discoveries.withLock { $0 } }

    init(id: String, displayName: String? = nil, tools: [MCPTool] = [], failure: (any Error)? = nil) {
        self.id = id
        self.displayName = displayName ?? id
        self.tools = tools
        self.failure = failure
    }

    func discoverTools() async throws -> [MCPTool] {
        discoveries.withLock { $0 += 1 }
        if let failure { throw failure }
        return tools
    }

    func callTool(name: String, arguments: [String: String]) async throws -> MCPToolResult {
        if let failure { throw failure }
        return MCPToolResult(content: [MCPContent(type: "text", text: name)])
    }
}

/// `shikki-db`'s two tools, as its MCP surface reports them.
private func makeDBClient() -> StubMCPToolClient {
    StubMCPToolClient(
        id: "shikki-db",
        displayName: "@db",
        tools: [
            MCPTool(
                name: "shi_search",
                description: "Search @db",
                inputSchema: MCPInputSchema(
                    type: "object",
                    properties: ["query": MCPPropertySchema(type: "string", description: "What to search for")]
                )
            ),
            MCPTool(name: "shi_get_plans", description: "Plans by status"),
        ]
    )
}

/// `shikki-cli`'s one tool.
private func makeCLIClient(toolName: String = "shi_list_commands") -> StubMCPToolClient {
    StubMCPToolClient(
        id: "shikki-cli",
        displayName: "shi",
        tools: [MCPTool(name: toolName, description: "The verb surface")]
    )
}

private func makeSUT(_ clients: [any MCPToolClient]) async throws -> ToolLoop {
    try await ToolLoop(clients: clients)
}

// MARK: - T-TL-01 / T-TL-02 — the binding

@Suite("ToolLoop — the loop binds a non-empty toolset, or it refuses to exist")
struct ToolLoopBindingTests {

    @Test("T-TL-01: a loop over N clients caches every tool they report, each one owned by its client")
    func bindsTheToolsOfEveryClient() async throws {
        let db = makeDBClient()
        let cli = makeCLIClient()

        let loop = try await makeSUT([db, cli])

        // The whole spec in one assertion: the cached toolset is NOT zero.
        #expect(!loop.tools.isEmpty, "a bound loop with no tools is the `0 tools cached from 0 clients` defect")
        #expect(loop.tools.count == 3)
        #expect(loop.tools.map(\.name) == ["shi_search", "shi_get_plans", "shi_list_commands"])
        #expect(loop.tools.map(\.clientID) == ["shikki-db", "shikki-db", "shikki-cli"])
        #expect(loop.tools.map(\.qualifiedName).contains("shikki-cli.shi_list_commands"))
        #expect(loop.shadowedTools.isEmpty)

        // The schema a server reported survives the binding — W2 projects it, so it has to still be there.
        let search = try #require(loop.boundTool(named: "shi_search"))
        #expect(search.tool.inputSchema?.properties?["query"]?.type == "string")
    }

    @Test("T-TL-01: a tool call dispatches to the client that reported the tool, not to the first one")
    func eachToolResolvesToItsOwnClient() async throws {
        let db = makeDBClient()
        let cli = makeCLIClient()

        let loop = try await makeSUT([db, cli])

        #expect(loop.client(owning: "shi_search")?.id == "shikki-db")
        #expect(loop.client(owning: "shi_list_commands")?.id == "shikki-cli")
        #expect(loop.client(owning: "shi_nonexistent") == nil, "a tool never offered resolves to no client")
    }

    @Test("T-TL-01: discovery happens once, at bind time, not per turn")
    func discoveryHappensOncePerClient() async throws {
        let db = makeDBClient()

        _ = try await makeSUT([db])

        #expect(db.discoveryCount == 1)
    }

    @Test("T-TL-02: a loop with no client at all is refused, and the error names the remedy")
    func noClientIsRefused() async throws {
        await #expect(throws: ToolLoopError.noClientsRegistered) {
            _ = try await ToolLoop(clients: [])
        }

        let message = try #require(ToolLoopError.noClientsRegistered.errorDescription)
        #expect(message.contains("shikki-db"), "the refusal has to say WHICH servers to register")
        #expect(message.contains("nothing was sent to the model"))
    }

    @Test("T-TL-02: clients that expose no tool are refused, never silently continued")
    func anEmptyToolsetIsRefused() async throws {
        let empty = StubMCPToolClient(id: "shikki-db", tools: [])
        let alsoEmpty = StubMCPToolClient(id: "shikki-cli", tools: [])

        await #expect(throws: ToolLoopError.noToolsDiscovered(clients: ["shikki-db", "shikki-cli"])) {
            _ = try await ToolLoop(clients: [empty, alsoEmpty])
        }

        let message = try #require(
            ToolLoopError.noToolsDiscovered(clients: ["shikki-db"]).errorDescription
        )
        #expect(message.contains("shikki-db"), "the refusal names the clients that answered empty")
        #expect(message.contains("tools: []"), "the refusal names the defect it exists to prevent")
    }

    @Test("T-TL-02: one unreachable server fails the whole binding rather than binding a partial toolset")
    func aPartialToolsetIsRefused() async throws {
        let working = makeDBClient()
        let down = StubMCPToolClient(
            id: "shikki-chat",
            failure: AIKitError.engineUnavailable("shikki-chat")
        )

        let thrown = await #expect(throws: ToolLoopError.self) {
            _ = try await ToolLoop(clients: [working, down])
        }
        let error = try #require(thrown)

        guard case .discoveryFailed(let client, let cause) = error else {
            Issue.record("expected a discovery failure, got \(error)")
            return
        }
        #expect(client == "shikki-chat")
        #expect(cause.contains("shikki-chat"), "the cause carries the client's own words, not a rewritten one")
        #expect(try #require(error.errorDescription).contains("partial"))
    }

    @Test("T-TL-02: two clients sharing an id are refused — one would have replaced the other")
    func aDuplicateClientIDIsRefused() async throws {
        let first = makeDBClient()
        let second = StubMCPToolClient(id: "shikki-db", tools: [MCPTool(name: "other", description: "x")])

        await #expect(throws: ToolLoopError.duplicateClientID("shikki-db")) {
            _ = try await ToolLoop(clients: [first, second])
        }
    }

    @Test("a tool name a second client also claims is NOT bound twice, and the shadowing is recorded")
    func aDuplicateToolNameIsShadowedAndNamed() async throws {
        let db = makeDBClient()
        let colliding = makeCLIClient(toolName: "shi_search")

        let loop = try await makeSUT([db, colliding])

        #expect(loop.tools.count == 2, "the second `shi_search` is dropped, not bound under the same name")
        #expect(loop.shadowedTools == ["shikki-cli.shi_search"])
        #expect(
            loop.client(owning: "shi_search")?.id == "shikki-db",
            "first registration wins, so the tool the model reads is the one that runs"
        )
    }
}

// MARK: - T-TL-03 — the OpenAI tool round-trip, end to end

/// The Devstral evaluation of 2026-12-06 measured a full native round-trip against LM Studio: a `tools` array goes
/// out, a `tool_calls` object comes back, a `tool` result goes out, and the final answer comes back. @db decision
/// `2755b892` concluded the model and the chat template are NOT the cause of any prior failure — the integration
/// was. This suite asserts that measurement in code, as one sequence over one conversation.
///
/// The individual legs are already pinned in `WireCodecTests` (a tool call's id goes back out; a reply's id
/// survives the mapping; a tool result with no id is refused). What is asserted HERE and nowhere else is that the
/// legs COMPOSE: the same `AIRequest`, grown by the loop's own two messages, still renders a request the surface
/// accepts.
@Suite("ToolLoop — the OpenAI tool round-trip the Devstral eval measured")
struct ToolLoopWireRoundTripTests {

    private static let callID = "call_devstral_1"

    /// The tools a loop would offer, in `AIRequest`'s vocabulary.
    private var offeredTools: [AITool] {
        [AITool(name: "shi_search", description: "Search @db", parametersSchema: fixtureToolSchemaWithProperties)]
    }

    /// A reply whose `finish_reason` is `tool_calls` and which carries one call — what LM Studio answered.
    private func mintToolCallsReply() throws -> String {
        try mintJSONText(
            ChatCompletionResponseDTO(
                id: fakeReplyID,
                model: fakeReplyModel,
                choices: [
                    .init(
                        index: 0,
                        message: ChatCompletionResponseDTO.Message(
                            role: "assistant",
                            content: nil,
                            toolCalls: [
                                ChatCompletionResponseDTO.ToolCall(
                                    id: Self.callID,
                                    type: "function",
                                    function: .init(name: "shi_search", arguments: fixtureToolArguments)
                                ),
                            ]
                        ),
                        finishReason: "tool_calls"
                    ),
                ],
                usage: nil
            )
        )
    }

    @Test("T-TL-03: tools go out, tool_calls comes back, the tool result goes out, the answer comes back")
    func theFullRoundTripComposes() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIChat })
        let network = MockHTTPTransport()
        let provider = HTTPAIProvider(
            entry: try makeFixtureEntry(family: fixture.family),
            codec: fixture.codec,
            network: network
        )

        // LEG 1 — a non-empty `tools` array goes out, and the model asks for one.
        var request = AIRequest(messages: [AIMessage(role: .user, content: "find the spec")], maxTokens: 16)
        request.tools = offeredTools
        network.answer(json: try mintToolCallsReply())

        let asked = try await provider.complete(request: request)

        let firstBody = try fixtureBodyObject(try #require(network.sentRequests.first))
        let sentTools = try #require(firstBody["tools"]?.arrayValue)
        #expect(sentTools.count == 1, "the defect this spec exists to end is `tools: []` on this line")
        #expect(sentTools.first?["type"]?.stringValue == "function")
        let function = try #require(sentTools.first?["function"]?.objectValue)
        #expect(function["name"]?.stringValue == "shi_search")
        #expect(
            function["parameters"]?.objectValue?["type"]?.stringValue == "object",
            "the JSON Schema is sent as a JSON OBJECT, not as the escaped string the type stores it in"
        )

        let call = try #require(asked.toolCalls?.first)
        #expect(call.id == Self.callID)
        #expect(call.name == "shi_search")
        #expect(call.arguments == fixtureToolArguments, "the arguments string arrives byte-identical")

        // LEG 2 — the loop replays the assistant turn and feeds the tool result back.
        request.messages.append(
            AIMessage(role: .assistant, content: "", toolCalls: [call])
        )
        request.messages.append(
            AIMessage(role: .tool, content: "spec 08782a59", toolCallId: call.id)
        )
        network.answer(json: try mintReply(family: .openAIChat, text: "It is spec 08782a59."))

        let answered = try await provider.complete(request: request)

        #expect(answered.content == "It is spec 08782a59.", "the model consumed the tool result and answered")
        #expect(answered.toolCalls == nil, "the second turn asks for no further tool")

        let secondBody = try fixtureBodyObject(try #require(network.sentRequests.last))
        let messages = try #require(secondBody["messages"]?.arrayValue)
        #expect(messages.count == 3)
        let assistant = try #require(messages.first { $0["role"]?.stringValue == "assistant" })
        #expect(assistant["tool_calls"]?.arrayValue?.first?["id"]?.stringValue == Self.callID)
        #expect(assistant["content"] == nil, "an assistant turn that only calls a tool sends no content key")
        let result = try #require(messages.first { $0["role"]?.stringValue == "tool" })
        #expect(result["tool_call_id"]?.stringValue == Self.callID, "the server's id is echoed, never reissued")
        #expect(result["content"]?.stringValue == "spec 08782a59")
        #expect(try #require(secondBody["tools"]?.arrayValue).count == 1, "the toolset stays offered across turns")
    }

    @Test("T-TL-03: the chat-completions family is the one that carries native tools — BR-TL-06 has a wire")
    func onlyChatCompletionsCarriesNativeTools() {
        let carrying = wireFamilyFixtures.filter { $0.codec.capabilities.tools }.map(\.family)
        #expect(carrying == [.openAIChat], "the loop's native-tools path is openai-chat; nothing else claims it")
    }
}
