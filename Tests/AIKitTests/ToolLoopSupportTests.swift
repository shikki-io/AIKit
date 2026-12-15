import CoreKit
import Foundation
import SwiftMCPCore
import Testing

@testable import AIKit

/// The pieces the loop stands on: the in-process transport, the argument reader and the reply reader.
@Suite("ToolLoop support: in-process transport, arguments, replies")
struct ToolLoopSupportTests {
    @Test("the in-process client lists what it carries, with the schema each tool declared")
    func theInProcessClientLists() async throws {
        let client = InProcessMCPToolClient(id: "local", tools: [MCPToolEntry(tool: EchoTool())])
        let listed = try await client.listTools()
        #expect(listed.map(\.name) == ["chat.echo"])
        #expect(listed.first?.inputSchema == EchoTool.inputSchema)
    }

    @Test("the in-process client names a tool it does not carry")
    func theInProcessClientRefusesUnknown() async throws {
        let client = InProcessMCPToolClient(id: "local", tools: [])
        await #expect(throws: MCPToolClientError.noSuchTool("absent")) {
            _ = try await client.call(tool: "absent", arguments: nil)
        }
    }

    @Test("arguments are read as a typed value: an object keeps its numbers and arrays, an empty string is none")
    func argumentsAreTyped() throws {
        let decoded = try ToolLoop.decodeArguments(#"{"limit":5,"tags":["a","b"],"deep":{"on":true}}"#)
        #expect(decoded?["limit"]?.intValue == 5, "a number stays a number, not the string \"5\"")
        #expect(decoded?["tags"]?.arrayValue?.count == 2)
        #expect(decoded?["deep"]?["on"]?.boolValue == true)
        #expect(try ToolLoop.decodeArguments("   ") == nil)
        #expect(throws: (any Error).self) { _ = try ToolLoop.decodeArguments("{oops") }
    }

    @Test("a reply is read as its text blocks, and a non-text block is named rather than dropped")
    func repliesAreRead() {
        let reply: JSONValue = .object([
            "content": .array([
                .object(["type": .string("text"), "text": .string("one")]),
                .object(["type": .string("image")]),
                .object(["type": .string("text"), "text": .string("two")]),
            ])
        ])
        let read = ToolLoop.read(reply)
        #expect(read.text == "one\n[image content not shown]\ntwo")
        #expect(read.isError == false)
        #expect(ToolLoop.read(ToolResultBuilder.error("boom")).text == "error: boom")
    }

    @Test("a reply with no content array is carried as its JSON, never as an empty result")
    func aBareReplyIsCarried() {
        let read = ToolLoop.read(.object(["ok": .bool(true)]))
        #expect(read.text.contains("\"ok\""))
    }

    @Test("a wire name longer than the provider accepts is cut, and a name with nothing usable still gets one")
    func wireNamesAreBounded() {
        #expect(ToolProjection.wireName(for: String(repeating: "a", count: 90), avoiding: []).count == 64)
        #expect(ToolProjection.wireName(for: "...", avoiding: []) == "___")
        #expect(ToolProjection.wireName(for: "", avoiding: []) == "tool")
    }

    @Test("the in-memory journal keeps entries in order, and the grant helpers compose")
    func journalAndGrants() async throws {
        let journal = InMemoryRepository<String, ToolJournalEntry>()
        let loop = try await ToolLoop.bind(clients: [
            InProcessMCPToolClient(id: "c", tools: [MCPToolEntry(tool: EchoTool()), MCPToolEntry(tool: ClockTool())])
        ])
        let provider = ScriptedProvider([
            ScriptedProvider.calling([
                AIToolCall(id: "1", name: "shi_clock", arguments: ""),
                AIToolCall(id: "2", name: "chat_echo", arguments: #"{"text":"z"}"#),
            ]),
            ScriptedProvider.answering("fin"),
        ])
        _ = try await loop.run(
            request: AIRequest(messages: [AIMessage(role: .user, content: "go")]), provider: provider, journal: journal)
        #expect(try await journal.list().map(\.tool) == ["shi_clock", "chat.echo"])
        #expect(try await journal.list().map(\.iteration) == [1, 1])
        #expect(ToolGrant.all.permits(loop.tools[0]) && !ToolGrant.only([]).permits(loop.tools[0]))
    }

    @Test("a call without an id gets one, so its result can be attached")
    func missingCallIDsAreMinted() async throws {
        let loop = try await ToolLoop.bind(clients: [
            InProcessMCPToolClient(id: "c", tools: [MCPToolEntry(tool: ClockTool())])
        ])
        let provider = ScriptedProvider([
            ScriptedProvider.calling([AIToolCall(id: nil, name: "shi_clock", arguments: "")]),
            ScriptedProvider.answering("fin"),
        ])
        let result = try await loop.run(
            request: AIRequest(messages: [AIMessage(role: .user, content: "go")]), provider: provider)
        let tool = try #require(result.messages.first { $0.role == .tool })
        #expect(tool.toolCallId == "call_1_0")
    }
}
