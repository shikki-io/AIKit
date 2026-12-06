import Foundation

/// AIProvider that wraps MCP tool calls as AI completions.
/// Translates AIRequest into MCP tool calls and maps responses back to AIResponse.
struct MCPProvider: AIProvider, Sendable {
    let id: String
    let displayName: String
    let capabilities: AICapabilities

    private let engine: MCPEngine

    init(
        id: String,
        displayName: String,
        capabilities: AICapabilities,
        engine: MCPEngine
    ) {
        self.id = id
        self.displayName = displayName
        self.capabilities = capabilities
        self.engine = engine
    }

    var status: AIProviderStatus {
        get async { .ready }
    }

    /// FIXME(backlog 97a377f8-be0c-4711-986e-a25d29827ec5): `isError`, `structuredContent` and non-text blocks are ignored.
    /// FIXME(backlog 534204d0-fca6-48c4-aabe-0b4c6be3efcf): fix it when the MCP client moves to obyw-one/SwiftMCP.
    func complete(request: AIRequest) async throws -> AIResponse {
        let startTime = ContinuousClock.now

        // Extract the last user message as the prompt.
        guard let lastMessage = request.messages.last(where: { $0.role == .user }) else {
            throw AIKitError.requestFailed("No user message in request")
        }

        // If tools are specified, call the first matching one.
        // Otherwise, use the message content as a generic "completion" tool call.
        let result: MCPToolResult
        if let tools = request.tools, let firstTool = tools.first {
            result = try await engine.callTool(
                name: firstTool.name,
                arguments: ["input": lastMessage.content]
            )
        } else {
            result = try await engine.callTool(
                name: "complete",
                arguments: ["prompt": lastMessage.content]
            )
        }

        let elapsed = startTime.duration(to: .now)
        let latencyMs = elapsed.wholeMilliseconds

        let content = result.text ?? result.content.compactMap(\.text).joined(separator: "\n")

        return AIResponse(
            content: content,
            model: id,
            tokensUsed: TokenUsage(prompt: nil, completion: nil),
            latencyMs: latencyMs,
            providerID: id
        )
    }
}
