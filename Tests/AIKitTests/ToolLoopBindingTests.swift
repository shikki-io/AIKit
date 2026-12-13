import CoreKit
import Foundation
import NetKit
import Testing

@testable import AIKit

// MARK: - Doubles

/// A refusal a stub client answers with, so a test can assert the loop NAMES the client instead of swallowing its
/// error and binding a partial toolset.
private struct StubRefusal: Error, Equatable, Sendable, LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

/// An MCP client that answers with what the test declares.
///
/// A stub rather than a mock: it records nothing, because the provenance a test needs is already carried by
/// `BoundTool.clientID` and by `ToolLoop.client(forTool:)`.
private struct StubMCPToolClient: MCPToolClient {
    let id: String
    var tools: [MCPTool] = []
    var refusal: StubRefusal?
    var result = MCPToolResult(content: [MCPContent(type: "text", text: "stub result")])

    func discoverTools() async throws -> [MCPTool] {
        if let refusal { throw refusal }
        return tools
    }

    func callTool(name: String, arguments: [String: String]) async throws -> MCPToolResult {
        if let refusal { throw refusal }
        return result
    }
}

// MARK: - Fixtures

/// A tool with no declared input schema — the common shape of an MCP export.
private func stubTool(_ name: String, description: String = "a stub tool") -> MCPTool {
    MCPTool(name: name, description: description)
}

/// A tool that declares one property, so the projection has nesting to carry.
private let stubSchemaTool = MCPTool(
    name: "shi_search",
    description: "Search @db",
    inputSchema: MCPInputSchema(
        type: "object",
        properties: ["query": MCPPropertySchema(type: "string", description: "What to search for")]
    )
)

/// The chat-completions route, read from the wire fixture that already declares it rather than retyped.
private func openAIChatRoute() throws -> String {
    try #require(wireFamilyFixtures.first { $0.family == .openAIChat }).route
}

/// The array inside `value`, or a failure naming what was missing.
private func jsonArray(_ value: JSONValue?, _ what: String) throws -> [JSONValue] {
    guard case .array(let members) = try #require(value, "\(what) is absent") else {
        throw StubRefusal(message: "\(what) is not an array: \(String(describing: value))")
    }
    return members
}

/// The object inside `value`, or a failure naming what was missing.
private func jsonObject(_ value: JSONValue?, _ what: String) throws -> [String: JSONValue] {
    guard case .object(let members) = try #require(value, "\(what) is absent") else {
        throw StubRefusal(message: "\(what) is not an object: \(String(describing: value))")
    }
    return members
}

// MARK: - Tests

/// W1 of spec 08782a59 (`local-provider-in-process-tool-loop-2026-10-29`), BR-TL-05 and BR-TL-06: the in-process tool
/// loop lives in AIKit, over `MCPEngine`, and it passes the model a native OpenAI `tools` array.
@Suite("ToolLoop binds the MCP surface in process (W1)")
struct ToolLoopBindingTests {

    // MARK: T-TL-01 — a loop over N clients caches N > 0 tools

    @Test("T-TL-01: a loop over three registered MCP clients caches every tool they export")
    func aLoopCachesTheToolsOfEveryClient() async throws {
        let loop = try await ToolLoop.bind(clients: [
            StubMCPToolClient(id: "shikki-db", tools: [stubSchemaTool, stubTool("shi_get_plans")]),
            StubMCPToolClient(id: "shikki-cli", tools: [stubTool("shi_list_commands")]),
            StubMCPToolClient(id: "shikki-chat", tools: [stubTool("chat_intent"), stubTool("chat_status")]),
        ])

        #expect(
            !loop.tools.isEmpty,
            "a bound loop that offers the model nothing is the defect this spec exists to end"
        )
        #expect(loop.tools.count == 5)
        #expect(
            loop.tools.map(\.name) == [
                "shi_search", "shi_get_plans", "shi_list_commands", "chat_intent", "chat_status",
            ],
            "the toolset keeps registration order, so the projection is deterministic"
        )
        #expect(
            loop.tools.map(\.clientID) == [
                "shikki-db", "shikki-db", "shikki-cli", "shikki-chat", "shikki-chat",
            ]
        )
    }

    @Test("T-TL-01: the loop binds the real MCPEngine, through the engine's own discovery route")
    func theLoopBindsRealEngines() async throws {
        let codec = JSONCodec()

        let dbNetwork = MockNetworkService()
        dbNetwork.resultData = try codec.encode(
            MCPToolsListResponse(tools: [stubSchemaTool, stubTool("shi_get_plans")]))

        let cliNetwork = MockNetworkService()
        cliNetwork.resultData = try codec.encode(
            MCPToolsListResponse(tools: [stubTool("shi_list_commands")]))

        let loop = try await ToolLoop.bind(clients: [
            MCPEngine(
                id: "shikki-db",
                displayName: "shikki @db",
                baseURL: fixtureMCPServerRoot,
                networkService: dbNetwork
            ),
            MCPEngine(
                id: "shikki-cli",
                displayName: "shikki CLI",
                baseURL: fixtureAddress(fixtureMCPServerRoot, "cli"),
                networkService: cliNetwork
            ),
        ])

        #expect(loop.tools.count == 3, "the real engine is the loop's client — not a re-implementation of it")
        #expect(try loop.client(forTool: "shi_search").id == "shikki-db")
        #expect(try loop.client(forTool: "shi_list_commands").id == "shikki-cli")
    }

    // MARK: T-TL-02 — zero tools is refused, never silently continued

    @Test("T-TL-02: a loop over no client at all is refused, and the refusal names the remedy")
    func aLoopOverNoClientIsRefused() async throws {
        await #expect(throws: ToolLoopError.noTools(clients: [])) {
            _ = try await ToolLoop.bind(clients: [])
        }

        let message = try #require(ToolLoopError.noTools(clients: []).errorDescription)
        #expect(message.contains("Register at least one MCP client"), "a refusal that names no remedy is a dead end")
    }

    @Test("T-TL-02: a loop whose clients export nothing is refused, naming the clients that answered empty")
    func aToollessLoopIsRefused() async throws {
        await #expect(throws: ToolLoopError.noTools(clients: ["shikki-db", "shikki-cli"])) {
            _ = try await ToolLoop.bind(clients: [
                StubMCPToolClient(id: "shikki-db"),
                StubMCPToolClient(id: "shikki-cli"),
            ])
        }
    }

    @Test("T-TL-02: a client that does not answer is named, and no partial toolset is bound")
    func aClientThatDoesNotAnswerIsNamed() async throws {
        let refused = await #expect(throws: ToolLoopError.self) {
            _ = try await ToolLoop.bind(clients: [
                StubMCPToolClient(id: "shikki-db", tools: [stubTool("shi_search")]),
                StubMCPToolClient(id: "shikki-cli", refusal: StubRefusal(message: "connection refused")),
            ])
        }

        #expect(
            refused == ToolLoopError.discoveryFailed(client: "shikki-cli", reason: "connection refused"),
            "binding the one client that did answer would hide a whole capability from the model"
        )
    }

    @Test("T-TL-02: two clients exporting the same tool name is refused, naming both")
    func anAmbiguousToolNameIsRefused() async throws {
        let refused = await #expect(throws: ToolLoopError.self) {
            _ = try await ToolLoop.bind(clients: [
                StubMCPToolClient(id: "shikki-db", tools: [stubTool("shi_search")]),
                StubMCPToolClient(id: "shikki-cli", tools: [stubTool("shi_search")]),
            ])
        }

        #expect(
            refused
                == ToolLoopError.ambiguousTool(name: "shi_search", clients: ["shikki-db", "shikki-cli"]),
            "first-wins would route a call to a server the operator never meant"
        )
    }

    @Test("T-TL-02: two clients claiming the same id is refused before a byte is sent")
    func aDuplicateClientIDIsRefused() async throws {
        let refused = await #expect(throws: ToolLoopError.self) {
            _ = try await ToolLoop.bind(clients: [
                StubMCPToolClient(id: "shikki-db", tools: [stubTool("shi_search")]),
                StubMCPToolClient(id: "shikki-db", tools: [stubTool("shi_get_plans")]),
            ])
        }

        #expect(refused == ToolLoopError.duplicateClientID("shikki-db"))
    }

    @Test("T-TL-02: a tool nobody exports is refused with the names the loop does carry")
    func anUnknownToolIsRefused() async throws {
        let loop = try await ToolLoop.bind(clients: [
            StubMCPToolClient(id: "shikki-db", tools: [stubTool("shi_search")]),
        ])

        #expect(loop.tool(named: "shi_delete_everything") == nil)
        #expect(throws: ToolLoopError.unknownTool(name: "shi_delete_everything", available: ["shi_search"])) {
            _ = try loop.client(forTool: "shi_delete_everything")
        }
    }

    // MARK: T-TL-03 — the OpenAI tools array round-trips through OpenAIDTOs

    @Test("T-TL-03: the bound toolset renders a native OpenAI tools array, its schema a JSON object")
    func theToolsetRendersTheOpenAIToolsArray() async throws {
        let loop = try await ToolLoop.bind(clients: [
            StubMCPToolClient(id: "shikki-db", tools: [stubSchemaTool]),
        ])

        let request = AIRequest(
            messages: [AIMessage(role: .user, content: "find the licence decision")],
            tools: loop.openAITools
        )
        let body = try EncodedBody(try OpenAIChatCodec().body(for: request, model: capturedModel, stream: false))

        let entries = try jsonArray(body.members["tools"], "tools")
        #expect(entries.count == 1, "a non-empty tools array is the end of `tools: []`")

        let entry = try jsonObject(entries.first, "tools[0]")
        #expect(entry["type"] == .string("function"))

        let function = try jsonObject(entry["function"], "tools[0].function")
        #expect(function["name"] == .string("shi_search"))
        #expect(function["description"] == .string("Search @db"))
        #expect(
            function["parameters"]
                == .object([
                    "type": .string("object"),
                    "properties": .object([
                        "query": .object([
                            "type": .string("string"),
                            "description": .string("What to search for"),
                        ]),
                    ]),
                ]),
            "a provider reads `parameters` as a JSON Schema OBJECT, never as an escaped string"
        )
    }

    @Test("T-TL-03: a tool_calls response decodes, and the call routes back to the client that exported it")
    func aToolCallsResponseDecodes() async throws {
        let loop = try await ToolLoop.bind(clients: [
            StubMCPToolClient(id: "shikki-db", tools: [stubSchemaTool]),
        ])

        let reply = try mintJSONText(
            ChatCompletionResponseDTO(
                id: fakeReplyID,
                model: capturedModel,
                choices: [
                    ChatCompletionResponseDTO.Choice(
                        index: 0,
                        message: ChatCompletionResponseDTO.Message(
                            role: "assistant",
                            content: nil,
                            toolCalls: [
                                ChatCompletionResponseDTO.ToolCall(
                                    id: "call_0",
                                    type: "function",
                                    function: ChatCompletionResponseDTO.ToolCall.FunctionCall(
                                        name: stubSchemaTool.name,
                                        arguments: fixtureToolArguments
                                    )
                                ),
                            ]
                        ),
                        finishReason: "tool_calls"
                    ),
                ],
                usage: nil
            )
        )

        let response = try OpenAIChatCodec().response(
            from: Data(reply.utf8),
            context: try makeFixtureContext(family: .openAIChat, route: try openAIChatRoute())
        )

        let calls = try #require(response.toolCalls, "a tool_calls reply must arrive as tool calls, not as text")
        #expect(calls.count == 1)
        #expect(calls[0].id == "call_0")
        #expect(calls[0].name == "shi_search")
        #expect(
            calls[0].arguments == fixtureToolArguments,
            "the arguments string arrives unchanged, for the tool rather than the wire to parse"
        )
        #expect(
            loop.tool(named: calls[0].name)?.clientID == "shikki-db",
            "the model's call routes back to the client that exported the tool"
        )
    }

    @Test("T-TL-03: the tool result re-encodes as a tool message carrying its tool_call_id")
    func theToolResultReEncodes() async throws {
        let loop = try await ToolLoop.bind(clients: [
            StubMCPToolClient(id: "shikki-db", tools: [stubSchemaTool]),
        ])

        let request = AIRequest(
            messages: [
                AIMessage(role: .user, content: "find the licence decision"),
                AIMessage(
                    role: .assistant,
                    content: "",
                    toolCalls: [
                        AIToolCall(id: "call_0", name: stubSchemaTool.name, arguments: fixtureToolArguments),
                    ]
                ),
                AIMessage(role: .tool, content: "decision 093291be", toolCallId: "call_0"),
            ],
            tools: loop.openAITools
        )

        let body = try EncodedBody(try OpenAIChatCodec().body(for: request, model: capturedModel, stream: false))
        let messages = try jsonArray(body.members["messages"], "messages")
        #expect(messages.count == 3, "the round trip is user, assistant tool_calls, tool result")

        let assistant = try jsonObject(messages[1], "messages[1]")
        #expect(assistant["role"] == .string("assistant"))
        #expect(assistant["content"] == nil, "an assistant turn that only calls a tool sends no content key")

        let calls = try jsonArray(assistant["tool_calls"], "messages[1].tool_calls")
        let call = try jsonObject(calls.first, "messages[1].tool_calls[0]")
        #expect(call["id"] == .string("call_0"))
        #expect(call["type"] == .string("function"))
        #expect(
            try jsonObject(call["function"], "messages[1].tool_calls[0].function")["name"]
                == .string("shi_search")
        )

        let toolResult = try jsonObject(messages[2], "messages[2]")
        #expect(toolResult["role"] == .string("tool"))
        #expect(
            toolResult["tool_call_id"] == .string("call_0"),
            "a tool result without its call id is an orphan the model cannot attach"
        )
        #expect(toolResult["content"] == .string("decision 093291be"))
    }

    @Test("T-TL-03: a tool that declares no input schema still renders a valid JSON Schema object")
    func aSchemalessToolStillRendersAnObjectSchema() async throws {
        let loop = try await ToolLoop.bind(clients: [
            StubMCPToolClient(id: "shikki-cli", tools: [stubTool("shi_list_commands")]),
        ])

        let projected = try #require(loop.openAITools.first)
        #expect(
            try JSONValue(parsingJSON: projected.parametersSchema)
                == .object(["type": .string("object"), "properties": .object([:])]),
            "an absent schema becomes a tool that takes no argument — not a tool with no `type`"
        )

        let renderedAgain = try ToolLoop.parametersSchema(
            of: stubTool("shi_list_commands"), client: "shikki-cli")
        #expect(
            projected.parametersSchema == renderedAgain,
            "the projection is byte-deterministic: same tool, same bytes"
        )
    }
}
