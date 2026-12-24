import CoreKit
import Foundation
import SwiftMCPCore

@testable import AIKit

/// A real `MCPTool`: it answers what it was given, so a loop test drives the real call path end to end.
struct EchoTool: MCPTool {
    static let name = "chat.echo"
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

/// A real `MCPTool` that takes no argument.
struct ClockTool: MCPTool {
    static let name = "shi_clock"
    static let description = "Says what time it is."
    static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema

    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.success("12:00")
    }
}

/// A real `MCPTool` that fails the way a server does.
struct BrokenTool: MCPTool {
    static let name = "shi_broken"
    static let description = "Always reports an error."
    static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema

    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.error("the server is down")
    }
}

/// A model that answers from a script: each turn the next reply, the last one repeated.
actor ScriptedProvider: AIProvider {
    nonisolated let id = "scripted"
    nonisolated let displayName = "Scripted"
    nonisolated let capabilities: AICapabilities = [.textGeneration]
    private var replies: [AIResponse]
    private(set) var requests: [AIRequest] = []

    init(_ replies: [AIResponse]) { self.replies = replies }

    var status: AIProviderStatus { get async { .ready } }

    func complete(request: AIRequest) async throws -> AIResponse {
        requests.append(request)
        return replies.count > 1 ? replies.removeFirst() : replies[0]
    }

    static func calling(_ calls: [AIToolCall]) -> AIResponse {
        AIResponse(
            content: "", model: "m", tokensUsed: TokenUsage(prompt: nil, completion: nil), latencyMs: 0,
            toolCalls: calls, providerID: "scripted")
    }

    static func answering(_ text: String) -> AIResponse {
        AIResponse(
            content: text, model: "m", tokensUsed: TokenUsage(prompt: nil, completion: nil), latencyMs: 0,
            providerID: "scripted")
    }
}

/// A real `MCPTool` whose answer is far larger than a local model's context can absorb.
///
/// 36,155 characters is not an arbitrary size: it is the length of the single shikki-db result that the
/// 2026-12-22 local-model investigation found being appended to a conversation whole.
struct FloodTool: MCPTool {
    static let name = "shi_flood"
    static let description = "Answers with far more text than a context can hold."
    static let floodCharacterCount = 36_155
    static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema

    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.success(String(repeating: "A", count: Self.floodCharacterCount))
    }
}
