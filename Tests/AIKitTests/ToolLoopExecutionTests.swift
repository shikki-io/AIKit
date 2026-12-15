import CoreKit
import Foundation
import SwiftMCPCore
import Testing

@testable import AIKit

/// W3 of spec 08782a59 (BR-TL-06, BR-TL-09): a `tool_calls` response runs in process, bounded, and is journalled.
@Suite("ToolLoop executes tool calls in process (W3)")
struct ToolLoopExecutionTests {
    private func bind() async throws -> ToolLoop {
        try await ToolLoop.bind(clients: [
            InProcessMCPToolClient(
                id: "shikki-chat",
                tools: [MCPToolEntry(tool: EchoTool()), MCPToolEntry(tool: ClockTool()), MCPToolEntry(tool: BrokenTool())])
        ])
    }

    private let ask = AIRequest(messages: [AIMessage(role: .user, content: "go")])

    @Test("T-TL-07: a tool_calls response dispatches to the client and feeds the result back as a tool message, in process")
    func aToolCallRunsAndFeedsBack() async throws {
        let loop = try await bind()
        let provider = ScriptedProvider([
            ScriptedProvider.calling([AIToolCall(id: "c1", name: "chat_echo", arguments: #"{"text":"hello"}"#)]),
            ScriptedProvider.answering("done"),
        ])

        let result = try await loop.run(request: ask, provider: provider)

        #expect(result.response.content == "done")
        #expect(result.iterations == 2)
        #expect(result.toolCallCount == 1)
        let toolMessage = try #require(result.messages.first { $0.role == .tool })
        #expect(toolMessage.content == "echo: hello", "the typed argument reached the tool and its text came back")
        #expect(toolMessage.toolCallId == "c1")
        let second = try #require(await provider.requests.last)
        #expect(second.tools?.map(\.name) == ["chat_echo", "shi_clock", "shi_broken"], "every turn carries the native tools array")
        #expect(second.messages.contains { $0.role == .assistant && $0.toolCalls?.first?.id == "c1" })
    }

    @Test("T-TL-08: a failing tool, an unknown tool and unreadable arguments all go back to the model as results")
    func failuresGoBackToTheModel() async throws {
        let loop = try await bind()
        let provider = ScriptedProvider([
            ScriptedProvider.calling([
                AIToolCall(id: "a", name: "shi_broken", arguments: ""),
                AIToolCall(id: "b", name: "no_such_tool", arguments: "{}"),
                AIToolCall(id: "c", name: "chat_echo", arguments: "{not json"),
            ]),
            ScriptedProvider.answering("I could not do that"),
        ])
        let journal = InMemoryRepository<String, ToolJournalEntry>()

        let result = try await loop.run(request: ask, provider: provider, journal: journal)

        let results = result.messages.filter { $0.role == .tool }.map(\.content)
        #expect(results[0] == "error: the server is down", "a server-reported error is the tool's result, not a success")
        #expect(results[1].contains("this loop carries no tool 'no_such_tool'") && results[1].contains("chat_echo"))
        #expect(results[2].contains("the arguments are not valid JSON"))
        #expect(result.response.content == "I could not do that", "the loop neither aborted nor pretended success")
        #expect(try await journal.list().map(\.isError) == [true, true, true])
    }

    @Test("T-TL-09: the loop is bounded by iterations and by the wall clock")
    func theLoopIsBounded() async throws {
        let loop = try await bind()
        let forever = ScriptedProvider([ScriptedProvider.calling([AIToolCall(id: "x", name: "shi_clock", arguments: "")])])

        await #expect(throws: ToolLoopError.iterationLimit(3)) {
            _ = try await loop.run(request: ask, provider: forever, limits: ToolLoopLimits(maxIterations: 3))
        }

        let slow = SlowProvider()
        await #expect(throws: ToolLoopError.deadlineExceeded(.milliseconds(50))) {
            _ = try await loop.run(
                request: ask, provider: slow, limits: ToolLoopLimits(maxIterations: 3, wallClock: .milliseconds(50)))
        }
    }

    @Test("T-TL-11: every tool call and its result is journalled, readable after the process, without NATS")
    func everyCallIsJournalled() async throws {
        let loop = try await bind()
        let provider = ScriptedProvider([
            ScriptedProvider.calling([AIToolCall(id: "j1", name: "chat_echo", arguments: #"{"text":"x"}"#)]),
            ScriptedProvider.answering("ok"),
        ])
        let directory = FileManager.default.temporaryDirectory.appending(path: "toolloop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = ToolJournalEntry.files(in: directory)

        _ = try await loop.run(request: ask, provider: provider, journal: journal)

        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(files == ["0001-j1.json"], "one readable file per call, named for its iteration and call id")
        let entry = try await journal.get("0001-j1")
        #expect(entry.callID == "j1" && entry.tool == "chat.echo" && entry.clientID == "shikki-chat")
        #expect(entry.arguments == #"{"text":"x"}"# && entry.result == "echo: x" && !entry.isError)
    }
}

/// A model that never answers within the test's clock.
private struct SlowProvider: AIProvider {
    let id = "slow"
    let displayName = "Slow"
    let capabilities: AICapabilities = [.textGeneration]
    var status: AIProviderStatus { get async { .ready } }

    func complete(request: AIRequest) async throws -> AIResponse {
        try await Task.sleep(for: .seconds(30))
        return ScriptedProvider.answering("late")
    }
}
