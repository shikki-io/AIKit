import Foundation
import NetKit

/// `openai-responses` — `POST /v1/responses`.
struct OpenAIResponsesCodec: WireCodec {

    init() {}

    var family: AIProviderFamily { .openAIResponses }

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
        return responsesRequest(for: request, model: model, stream: stream)
    }

    func endpoint(
        for request: AIRequest,
        entry: AIProviderEntry,
        credential: String?,
        stream: Bool
    ) throws(AIKitError) -> any EndPoint {
        try refuseWhatItCannotCarry(request, streaming: stream)
        return OpenAIEndPoint.responses(
            address: try entry.serverAddress(),
            credential: credential,
            body: try encoded(responsesRequest(for: request, model: entry.model, stream: stream))
        )
    }

    private func responsesRequest(for request: AIRequest, model: String, stream: Bool) -> ResponsesRequest {
        ResponsesRequest(
            model: model,
            input: request.messages.map { .init(role: $0.role.rawValue, content: $0.content) },
            instructions: request.systemPrompt.flatMap { $0.isEmpty ? nil : $0 },
            maxOutputTokens: request.maxTokens,
            temperature: request.temperature,
            stream: stream
        )
    }

    func response(from data: Data, context: WireReplyContext) throws(AIKitError) -> AIResponse {
        let reply = try decode(ResponsesReply.self, from: data, context: context)
        let value: ResponsesResponseDTO
        switch reply {
        case .response(let decoded):
            value = decoded
        case .serverError(let message):
            throw .requestFailed("\(message) — from \(context.target)")
        }

        let text = value.text
        guard !text.isEmpty else {
            throw .emptyReply(target: context.target)
        }

        return AIResponse(
            content: text,
            model: value.model ?? context.requestedModel,
            tokensUsed: TokenUsage(prompt: value.usage?.inputTokens, completion: value.usage?.outputTokens),
            latencyMs: context.latencyMs,
            providerID: context.providerID
        )
    }

    func chunk(fromLine line: String, context: WireReplyContext) throws(AIKitError) -> AIChunk? {
        guard let payload = ssePayload(of: line) else { return nil }
        guard let data = payload.data(using: .utf8) else {
            throw .replyUndecodable(target: context.target, reason: "an SSE chunk is not valid UTF-8")
        }
        let event = try decode(ResponsesStreamEvent.self, from: data, context: context)
        switch ResponsesStreamEvent.Kind(rawValue: event.type) {
        case .textDelta:
            let delta = event.delta ?? ""
            return delta.isEmpty ? nil : AIChunk(delta: delta, isComplete: false)
        case .completed:
            return AIChunk(delta: "", isComplete: true)
        case nil:
            return nil
        }
    }
}
