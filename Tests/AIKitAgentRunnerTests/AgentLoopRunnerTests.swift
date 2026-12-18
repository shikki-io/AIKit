import AIKit
import AIKitAgentRunner
import CoreKit
import Foundation
import SwiftMCPCore
import Testing

/// A tool the example client offers: it answers what it was given.
private struct EchoTool: MCPTool {
    static let name = "echo"
    static let description = "Repeats the text it is given."
    static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object(["text": .object(["type": .string("string")])]),
        "required": .array([.string("text")]),
    ])

    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.success("echo: \(params?["text"]?.stringValue ?? "")")
    }
}

private struct BrokenTool: MCPTool {
    static let name = "broken"
    static let description = "Always reports an error."
    static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema

    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.error("the server is down")
    }
}

/// A model that answers from a script, the last reply repeated; or fails the way a server does.
private actor ScriptedModel: AIProvider {
    nonisolated let id = "scripted"
    nonisolated let displayName = "Scripted"
    nonisolated let capabilities: AICapabilities = [.textGeneration]
    private var replies: [AIResponse]
    private let failure: (any Error)?

    init(_ replies: [AIResponse] = [], failing failure: (any Error)? = nil) {
        self.replies = replies
        self.failure = failure
    }

    var status: AIProviderStatus { get async { .ready } }

    func complete(request: AIRequest) async throws -> AIResponse {
        if let failure { throw failure }
        return replies.count > 1 ? replies.removeFirst() : replies[0]
    }

    static func calling(_ name: String, _ arguments: JSONValue = .object([:])) -> AIResponse {
        let text = (try? JSONCodec().encode(arguments)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        return reply("", calls: [AIToolCall(id: "c-\(name)", name: name, arguments: text)])
    }

    static func reply(_ text: String, calls: [AIToolCall]? = nil) -> AIResponse {
        AIResponse(
            content: text, model: "m", tokensUsed: TokenUsage(prompt: nil, completion: nil), latencyMs: 0,
            toolCalls: calls, providerID: "scripted")
    }
}

@Suite("AgentLoopRunner runs a prompt through a provider and MCP tools, and always returns its evidence")
struct AgentLoopRunnerTests {
    private let client = InProcessMCPToolClient(
        id: "example", tools: [MCPToolEntry(tool: EchoTool()), MCPToolEntry(tool: BrokenTool())])

    private func run(
        _ model: ScriptedModel, clients: [any MCPToolClient]? = nil, maxIterations: Int = 8
    ) async -> AgentLoopOutcome {
        await AgentLoopRunner.run(
            prompt: "do it", provider: model, clients: clients ?? [client],
            configuration: AgentLoopConfiguration(systemPrompt: "be brief", maxIterations: maxIterations))
    }

    @Test("an answer with no tool call is a completed run that stopped by itself")
    func answeredWithoutTools() async {
        let outcome = await run(ScriptedModel([ScriptedModel.reply("done")]))
        #expect(outcome.terminalReason == .modelStopped)
        #expect(outcome.status == .completed)
        #expect(outcome.finalText == "done")
        #expect(outcome.failure == nil)
        #expect(outcome.entries.map(\.kind) == [.prompt, .assistant])
    }

    @Test("a tool call is run, its result fed back, and both recorded in order")
    func calledATool() async {
        let model = ScriptedModel([
            ScriptedModel.calling("echo", .object(["text": .string("hi")])), ScriptedModel.reply("said hi"),
        ])
        let outcome = await run(model)
        #expect(outcome.status == .completed)
        #expect(outcome.toolCallCount == 1)
        #expect(outcome.entries.map(\.kind) == [.prompt, .toolCall, .toolResult, .assistant])
        #expect(outcome.entries[2].detail.contains("echo: hi"))
        #expect(outcome.entries[1].name == "echo")
    }

    @Test("a tool that reports an error is recorded as a tool error, without the transport prefix")
    func aToolError() async {
        let model = ScriptedModel([ScriptedModel.calling("broken"), ScriptedModel.reply("gave up")])
        let outcome = await run(model)
        let error = outcome.entries.first { $0.kind == .toolError }
        #expect(error?.name == "broken")
        #expect(error?.detail.hasPrefix("error: ") == false)
        #expect(error?.detail.contains("the server is down") == true)
    }

    @Test("a model that never stops calling tools ends incomplete on the iteration budget, with its calls kept")
    func iterationBudget() async {
        let outcome = await run(ScriptedModel([ScriptedModel.calling("echo", .object(["text": .string("again")]))]), maxIterations: 2)
        #expect(outcome.terminalReason == .iterationBudgetSpent)
        #expect(outcome.status == .incomplete)
        #expect(outcome.toolCallCount >= 1)
        #expect(outcome.entries.contains { $0.kind == .toolCall })
        #expect(outcome.entries.last?.kind == .toolResult)
    }

    @Test("a server that answers something unusable is a protocol failure; one that never answers is transport")
    func providerFailures() async throws {
        let target = AIRequestTarget(
            entryID: "local", address: try AIServerAddress(validating: "https://models.example.test"),
            route: "/v1/chat/completions")
        let unusable = await run(ScriptedModel(failing: AIKitError.http(status: 500, body: "boom", target: target)))
        #expect(unusable.terminalReason == .protocolFailure)
        #expect(unusable.status == .failed)
        #expect(unusable.entries.last?.kind == .error)

        let silent = await run(ScriptedModel(failing: URLError(.cannotConnectToHost)))
        #expect(silent.terminalReason == .transportFailure)
        #expect(silent.failure != nil)
    }

    @Test("a run with no tool to offer is a configuration failure, and still carries its prompt")
    func noTools() async {
        let outcome = await run(ScriptedModel([ScriptedModel.reply("x")]), clients: [])
        #expect(outcome.terminalReason == .configurationFailure)
        #expect(outcome.status == .failed)
        #expect(outcome.entries.first?.kind == .prompt)
    }

    @Test("a run the host could not form is recorded the same way as one the loop could not")
    func hostConfigurationFailure() {
        let outcome = AgentLoopOutcome.configurationFailure(prompt: "p", detail: "no model is configured")
        #expect(outcome.terminalReason == .configurationFailure)
        #expect(outcome.entries.map(\.kind) == [.prompt, .error])
        #expect(outcome.failure == "no model is configured")
    }

    @Test("an entry longer than the cap is cut, and the cut says how much")
    func truncation() {
        let long = String(repeating: "x", count: AgentTranscriptEntry.maxDetailCharacters + 500)
        let entry = AgentTranscriptEntry(kind: .toolResult, name: "t", detail: long)
        #expect(entry.detail.count < long.count)
        #expect(entry.detail.hasSuffix("… truncated 500 characters"))
        #expect(AgentTranscriptEntry(kind: .prompt, detail: "short").detail == "short")
    }
}
