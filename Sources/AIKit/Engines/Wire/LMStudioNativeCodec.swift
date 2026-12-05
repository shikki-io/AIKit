import Foundation
import NetKit

/// `lmstudio-native` — `POST /api/v1/chat`.
struct LMStudioNativeCodec: WireCodec {

    init() {}

    var family: AIProviderFamily { .lmStudioNative }

    var capabilities: WireCodecCapabilities {
        WireCodecCapabilities(
            roles: [.system, .user],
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
        return try nativeRequest(for: request, model: model, stream: stream)
    }

    func endpoint(
        for request: AIRequest,
        entry: AIProviderEntry,
        credential: String?,
        stream: Bool
    ) throws(AIKitError) -> any EndPoint {
        try refuseWhatItCannotCarry(request, streaming: stream)
        return LMStudioEndPoint.chat(
            address: try entry.serverAddress(),
            credential: credential,
            body: try encoded(try nativeRequest(for: request, model: entry.model, stream: stream))
        )
    }

    private func nativeRequest(
        for request: AIRequest,
        model: String,
        stream: Bool
    ) throws(AIKitError) -> LMStudioNativeRequest {
        let parts = request.messages
            .filter { $0.role == .user }
            .map { LMStudioInputPart.text($0.content) }
        guard !parts.isEmpty else {
            throw .unsupported(field: "messages: no user message to send as 'input'", family: family)
        }

        return LMStudioNativeRequest(
            model: model,
            input: parts,
            systemPrompt: Self.systemPrompt(for: request),
            temperature: request.temperature,
            maxOutputTokens: request.maxTokens > 0 ? request.maxTokens : nil,
            stream: stream
        )
    }

    /// The `system_prompt` this surface documents: the request's own, plus any
    /// system message that arrived in the array, joined in order.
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
        let reply = try decode(LMStudioNativeReply.self, from: data, context: context)
        let value: LMStudioNativeResponseDTO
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
            model: value.modelInstanceId ?? context.requestedModel,
            tokensUsed: TokenUsage(prompt: value.stats?.inputTokens, completion: value.stats?.totalOutputTokens),
            latencyMs: context.latencyMs,
            providerID: context.providerID
        )
    }

    func chunk(fromLine line: String, context: WireReplyContext) throws(AIKitError) -> AIChunk? {
        guard let payload = ssePayload(of: line) else { return nil }
        guard let data = payload.data(using: .utf8) else {
            throw .replyUndecodable(target: context.target, reason: "an SSE chunk is not valid UTF-8")
        }
        let event = try decode(LMStudioStreamEvent.self, from: data, context: context)
        switch LMStudioStreamEvent.Kind(rawValue: event.type) {
        case .messageDelta:
            let delta = event.content ?? ""
            return delta.isEmpty ? nil : AIChunk(delta: delta, isComplete: false)
        case .chatEnd:
            return AIChunk(delta: "", isComplete: true)
        case nil:
            return nil
        }
    }
}
