import Foundation
import NetKit

/// `anthropic-messages` — `POST /v1/messages`.
struct AnthropicMessagesCodec: WireCodec {

    init() {}

    var family: AIProviderFamily { .anthropicMessages }

    var capabilities: WireCodecCapabilities {
        WireCodecCapabilities(
            roles: [.system, .user, .assistant],
            systemPrompt: true,
            tools: false,
            responseFormats: [],
            inputKinds: [],
            streaming: true
        )
    }

    func body(
        for request: AIRequest,
        model: String,
        stream: Bool
    ) throws(AIKitError) -> any Encodable & Sendable {
        try refuseWhatItCannotCarry(request, streaming: stream)
        return messagesRequest(for: request, model: model, stream: stream)
    }

    func endpoint(
        for request: AIRequest,
        entry: AIProviderEntry,
        credential: String?,
        stream: Bool
    ) throws(AIKitError) -> any EndPoint {
        try refuseWhatItCannotCarry(request, streaming: stream)
        return AnthropicEndPoint.messages(
            address: try entry.serverAddress(),
            credential: credential,
            body: try encoded(messagesRequest(for: request, model: entry.model, stream: stream))
        )
    }

    private func messagesRequest(for request: AIRequest, model: String, stream: Bool) -> AnthropicMessagesRequest {
        AnthropicMessagesRequest(
            model: model,
            messages: request.messages
                .filter { $0.role != .system }
                .map { .init(role: $0.role.rawValue, content: $0.content) },
            system: Self.systemPrompt(for: request),
            maxTokens: request.maxTokens,
            temperature: request.temperature,
            stream: stream
        )
    }

    /// The system prompt this surface sends top-level: the request's own, plus any system message that arrived in the
    /// array, joined in order.
    static func systemPrompt(for request: AIRequest) -> String? {
        var parts: [String] = []
        if let prompt = request.systemPrompt, !prompt.isEmpty {
            parts.append(prompt)
        }
        parts.append(contentsOf: request.messages.filter { $0.role == .system }.map(\.content))
        let joined = parts.joined(separator: "\n\n")
        return joined.isEmpty ? nil : joined
    }

    func response(from data: Data, context: WireReplyContext) throws(AIKitError) -> AIResponse {
        let reply = try decode(AnthropicMessagesReply.self, from: data, context: context)
        let message: AnthropicMessagesResponseDTO
        switch reply {
        case .message(let value):
            message = value
        case .serverError(let text):
            throw .requestFailed("\(text) — from \(context.target)")
        }

        let text = message.text
        guard !text.isEmpty else {
            throw .emptyReply(target: context.target)
        }

        return AIResponse(
            content: text,
            model: message.model ?? context.requestedModel,
            tokensUsed: TokenUsage(prompt: message.usage?.inputTokens, completion: message.usage?.outputTokens),
            latencyMs: context.latencyMs,
            providerID: context.providerID
        )
    }

    func chunk(fromLine line: String, context: WireReplyContext) throws(AIKitError) -> AIChunk? {
        guard let payload = ssePayload(of: line) else { return nil }
        guard let data = payload.data(using: .utf8) else {
            throw .replyUndecodable(target: context.target, reason: "an SSE chunk is not valid UTF-8")
        }
        let event = try decode(AnthropicStreamEvent.self, from: data, context: context)
        switch AnthropicStreamEvent.Kind(rawValue: event.type) {
        case .contentBlockDelta:
            guard event.delta?.type == "text_delta", let delta = event.delta?.text, !delta.isEmpty else {
                return nil
            }
            return AIChunk(delta: delta, isComplete: false)
        case .messageStop:
            return AIChunk(delta: "", isComplete: true)
        case nil:
            return nil
        }
    }
}
