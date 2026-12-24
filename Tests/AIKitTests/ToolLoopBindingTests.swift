import CoreKit
import Foundation
import NetKit
import SwiftMCPCore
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
    var tools: [MCPToolDescriptor] = []
    var refusal: StubRefusal?

    func listTools() async throws -> [MCPToolDescriptor] {
        if let refusal { throw refusal }
        return tools
    }

    func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
        if let refusal { throw refusal }
        return ToolResultBuilder.success("stub result")
    }
}

/// A client whose discovery genuinely suspends, as every real transport's does.
///
/// ``StubMCPToolClient`` and ``InProcessMCPToolClient`` both answer without ever suspending, so every existing
/// multi-client binding test runs its task group to completion on one hop. Measured against the real `shikki-mcp`,
/// `shi mcp-serve` and `moto mcp-serve` on 2026-12-24, binding two clients failed while each bound alone — so the
/// suspension, not the server, is the condition the tests were missing.
private struct SuspendingMCPToolClient: MCPToolClient {
    let id: String
    var tools: [MCPToolDescriptor] = []

    func listTools() async throws -> [MCPToolDescriptor] {
        try await Task.sleep(for: .milliseconds(20))
        return tools
    }

    func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
        ToolResultBuilder.success("stub result")
    }
}

/// The same suspending client, as an ACTOR rather than a struct.
///
/// Every client in these tests is a struct, and so every call to `listTools()` is a direct call. The real transports
/// are actors, so each call is a cross-actor hop through an existential. Measured 2026-12-24: `ToolLoop.bind` over
/// two real stdio clients failed while a task group of the same shape, over the same two clients, succeeded — the
/// actor hop is the one variable those runs did not share.
private actor SuspendingActorMCPToolClient: MCPToolClient {
    nonisolated let id: String
    private let declared: [MCPToolDescriptor]

    init(id: String, tools: [MCPToolDescriptor]) {
        self.id = id
        self.declared = tools
    }

    func listTools() async throws -> [MCPToolDescriptor] {
        try await Task.sleep(for: .milliseconds(20))
        return declared
    }

    func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
        ToolResultBuilder.success("stub result")
    }
}

// MARK: - Fixtures

/// A tool with no declared input schema — the common shape of an MCP export.
private func stubTool(_ name: String, description: String = "a stub tool") -> MCPToolDescriptor {
    MCPToolDescriptor(name: name, description: description)
}

/// A tool that declares one property, so the projection has nesting to carry.
private let stubSchemaTool = MCPToolDescriptor(
    name: "shi_search",
    description: "Search @db",
    inputSchema: .object([
        "type": .string("object"),
        "properties": .object([
            "query": .object(["type": .string("string"), "description": .string("What to search for")])
        ]),
    ])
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
/// loop lives in AIKit, over SwiftMCP's `MCPToolClient`, and it passes the model a native OpenAI `tools` array.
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

    @Test("T-TL-01b: discovery that SUSPENDS still binds every client, not only the first")
    func discoveryThatSuspendsBindsEveryClient() async throws {
        let loop = try await ToolLoop.bind(clients: [
            SuspendingMCPToolClient(id: "shikki-db", tools: [stubTool("shi_spec_get")]),
            SuspendingMCPToolClient(id: "shikki-cli", tools: [stubTool("shi_describe_command")]),
            SuspendingMCPToolClient(id: "moto", tools: [stubTool("moto_search")]),
        ])

        #expect(
            loop.tools.map(\.name).sorted() == ["moto_search", "shi_describe_command", "shi_spec_get"],
            """
            Only the clients whose discovery answered are bound. Every existing multi-client test uses a client that \
            never suspends, so a lost answer could not show: a real server's answer arrives on a later hop, and the \
            slot keeps the "never asked" the pre-fill put there — reported as the WRONG client refusing.
            """)
    }

    @Test("T-TL-01c: ACTOR clients whose discovery suspends all bind, not only the first")
    func actorClientsThatSuspendAllBind() async throws {
        let loop = try await ToolLoop.bind(clients: [
            SuspendingActorMCPToolClient(id: "shikki-db", tools: [stubTool("shi_spec_get")]),
            SuspendingActorMCPToolClient(id: "shikki-cli", tools: [stubTool("shi_describe_command")]),
            SuspendingActorMCPToolClient(id: "moto", tools: [stubTool("moto_search")]),
        ])

        #expect(
            loop.tools.map(\.name).sorted() == ["moto_search", "shi_describe_command", "shi_spec_get"],
            """
            A real transport is an actor, so discovery is a cross-actor hop through an existential rather than a \
            direct call. Against the live shikki-db, shikki-cli and moto servers, binding any two failed with the \
            SECOND client reported as "never asked" while each bound alone — so this is the shape that matters.
            """)
    }

    @Test("T-TL-01: the loop binds real in-process tools, through the client's own discovery")
    func theLoopBindsRealInProcessTools() async throws {
        let loop = try await ToolLoop.bind(clients: [
            InProcessMCPToolClient(id: "shikki-db", tools: [MCPToolEntry(tool: EchoTool())]),
            InProcessMCPToolClient(id: "shikki-cli", tools: [MCPToolEntry(tool: ClockTool())]),
        ])

        #expect(loop.tools.map(\.name) == [EchoTool.name, ClockTool.name])
        #expect(try loop.client(forTool: EchoTool.name).id == "shikki-db")
        #expect(try loop.client(forTool: ClockTool.name).id == "shikki-cli")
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
            tools: loop.projection().functions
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
            loop.projection().resolve(wireName: calls[0].name)?.bound.clientID == "shikki-db",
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
            tools: loop.projection().functions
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

        let projected = try #require(loop.projection().functions.first)
        #expect(
            try JSONValue(parsingJSON: projected.parametersSchema)
                == .object(["type": .string("object"), "properties": .object([:])]),
            "an absent schema becomes a tool that takes no argument — not a tool with no `type`"
        )

        #expect(
            projected.parametersSchema == loop.projection().functions.first?.parametersSchema,
            "the projection is byte-deterministic: same tool, same bytes"
        )
    }
}
