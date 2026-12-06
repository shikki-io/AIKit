import CoreKit
import Foundation
import Testing

@testable import AIKit

@Suite("AIRequest and AIResponse")
struct AIRequestResponseTests {

    @Test("AIRequest Codable round-trip")
    func requestCodable() throws {
        let request = AIRequest(
            messages: [
                AIMessage(role: .system, content: "You are helpful."),
                AIMessage(role: .user, content: "Hello"),
            ],
            systemPrompt: "Be concise",
            temperature: 0.5,
            maxTokens: 256,
            model: ModelIdentifier(provider: "openai", modelId: "gpt-5"),
            tools: [AITool(name: "search", description: "Search the web", parametersSchema: fixtureEmptyJSONObject)],
            responseFormat: .json
        )

        let encoder = JSONCodec()
        let decoder = JSONCodec()
        let data = try encoder.encode(request)
        let decoded = try decoder.decode(AIRequest.self, from: data)

        #expect(decoded.messages.count == 2)
        #expect(decoded.messages[0].role == .system)
        #expect(decoded.messages[1].content == "Hello")
        #expect(decoded.systemPrompt == "Be concise")
        #expect(decoded.temperature == 0.5)
        #expect(decoded.maxTokens == 256)
        #expect(decoded.model?.provider == "openai")
        #expect(decoded.tools?.first?.name == "search")
        #expect(decoded.responseFormat == .json)
    }

    @Test("AIResponse Codable round-trip")
    func responseCodable() throws {
        let response = AIResponse(
            content: "Hello!",
            model: "gpt-5",
            tokensUsed: TokenUsage(prompt: 10, completion: 5),
            latencyMs: 42,
            toolCalls: [AIToolCall(name: "search", arguments: fixtureToolArguments)],
            providerID: "openai"
        )

        let encoder = JSONCodec()
        let decoder = JSONCodec()
        let data = try encoder.encode(response)
        let decoded = try decoder.decode(AIResponse.self, from: data)

        #expect(decoded.content == "Hello!")
        #expect(decoded.model == "gpt-5")
        #expect(decoded.tokensUsed.prompt == 10)
        #expect(decoded.tokensUsed.completion == 5)
        #expect(decoded.latencyMs == 42)
        #expect(decoded.toolCalls?.first?.name == "search")
    }

    @Test("TokenUsage total is computed from prompt + completion")
    func tokenUsageTotal() {
        let usage = TokenUsage(prompt: 100, completion: 50)
        #expect(usage.total == 150)
    }

    @Test("TokenUsage Codable encodes total but ignores it on decode")
    func tokenUsageCodable() throws {
        let usage = TokenUsage(prompt: 20, completion: 10)
        let encoder = JSONCodec()
        let data = try encoder.encode(usage)

        // Verify total is encoded
        let json = try JSONCodec().decode(JSONValue.self, from: data)
        #expect(json["total"]?.intValue == 30)

        // Verify decode recomputes total
        let decoded = try JSONCodec().decode(TokenUsage.self, from: data)
        #expect(decoded.prompt == 20)
        #expect(decoded.completion == 10)
        #expect(decoded.total == 30)
    }

    @Test("AIMessage roles cover all cases")
    func messageRoles() throws {
        let roles: [AIMessage.Role] = [.system, .user, .assistant, .tool]
        for role in roles {
            let msg = AIMessage(role: role, content: "test")
            let data = try JSONCodec().encode(msg)
            let decoded = try JSONCodec().decode(AIMessage.self, from: data)
            #expect(decoded.role == role)
        }
    }

    @Test("AIMessage Codable round-trip with toolCalls and toolCallId")
    func messageToolFieldsRoundTrip() throws {
        let toolMsg = AIMessage(
            role: .tool,
            content: "Paris",
            toolCallId: "call_42"
        )
        let assistantMsg = AIMessage(
            role: .assistant,
            content: "",
            toolCalls: [AIToolCall(id: "call_42", name: "get_capital", arguments: fixtureToolArgumentsCity)]
        )

        for original in [toolMsg, assistantMsg] {
            let data = try JSONCodec().encode(original)
            let decoded = try JSONCodec().decode(AIMessage.self, from: data)
            #expect(decoded.role == original.role)
            #expect(decoded.content == original.content)
            #expect(decoded.toolCallId == original.toolCallId)
            #expect(decoded.toolCalls?.count == original.toolCalls?.count)
            #expect(decoded.toolCalls?.first?.id == original.toolCalls?.first?.id)
        }
    }

    @Test("AIMessage decodes a payload that carries no tool keys at all")
    func messageBackwardCompatDecode() throws {
        let json = try mintJSONText(AIMessage(role: .user, content: "Hello"))
        let wire = try JSONCodec().decode(JSONValue.self, from: Data(json.utf8))
        #expect(wire["toolCalls"] == nil)
        #expect(wire["toolCallId"] == nil)

        let decoded = try JSONCodec().decode(AIMessage.self, from: Data(json.utf8))
        #expect(decoded.role == .user)
        #expect(decoded.content == "Hello")
        #expect(decoded.toolCalls == nil)
        #expect(decoded.toolCallId == nil)
    }

    @Test("AIToolCall carries id through Codable round-trip")
    func toolCallIdRoundTrip() throws {
        let call = AIToolCall(id: "call_abc", name: "search", arguments: fixtureToolArguments)
        let data = try JSONCodec().encode(call)
        let decoded = try JSONCodec().decode(AIToolCall.self, from: data)
        #expect(decoded.id == "call_abc")
        #expect(decoded.name == "search")
        #expect(decoded.arguments == fixtureToolArguments)
    }

    @Test("AIToolCall decodes a payload that carries no id")
    func toolCallBackwardCompatDecode() throws {
        let json = try mintJSONText(AIToolCall(name: "search", arguments: fixtureEmptyJSONObject))
        let wire = try JSONCodec().decode(JSONValue.self, from: Data(json.utf8))
        #expect(wire["id"] == nil, "a nil id must be ABSENT, or this proves nothing about an old row")

        let decoded = try JSONCodec().decode(AIToolCall.self, from: Data(json.utf8))
        #expect(decoded.id == nil)
        #expect(decoded.name == "search")
    }
}
