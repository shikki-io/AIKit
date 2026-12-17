import Foundation
import NetKit

/// `openai-chat` — `POST /v1/chat/completions`.
struct OpenAIChatCodec: WireCodec {

    init() {}

    var family: AIProviderFamily { .openAIChat }

    var capabilities: WireCodecCapabilities {
        WireCodecCapabilities(
            roles: [.system, .user, .assistant, .tool],
            systemPrompt: true,
            tools: true,
            responseFormats: [.text, .json],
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
        return try chatRequest(for: request, model: model, stream: stream)
    }

    func endpoint(
        for request: AIRequest,
        entry: AIProviderEntry,
        credential: String?,
        stream: Bool
    ) throws(AIKitError) -> any EndPoint {
        try refuseWhatItCannotCarry(request, streaming: stream)
        let body = try chatRequest(for: request, model: entry.model, stream: stream)
        return OpenAIEndPoint.chatCompletions(address: try entry.serverAddress(), credential: credential, body: try encoded(body))
    }

    /// Renders a typed request onto the chat-completions shape.
    private func chatRequest(
        for request: AIRequest,
        model: String,
        stream: Bool
    ) throws(AIKitError) -> ChatCompletionRequest {
        var messages: [ChatCompletionRequest.ChatMessage] = []
        if let systemPrompt = request.systemPrompt, !systemPrompt.isEmpty {
            messages.append(.init(role: "system", content: systemPrompt))
        }
        for message in request.messages {
            var wireToolCalls: [ChatCompletionRequest.ToolCallRequest]?
            if let calls = message.toolCalls {
                var rendered: [ChatCompletionRequest.ToolCallRequest] = []
                for call in calls {
                    guard let id = call.id, !id.isEmpty else {
                        throw .unsupported(field: "messages[].toolCalls[].id is missing", family: family)
                    }
                    rendered.append(
                        .init(id: id, type: "function", function: .init(name: call.name, arguments: call.arguments))
                    )
                }
                wireToolCalls = rendered
            }
            messages.append(
                .init(
                    role: message.role.rawValue,
                    content: message.content.isEmpty ? nil : message.content,
                    toolCalls: wireToolCalls,
                    toolCallId: message.toolCallId
                )
            )
        }

        let tools: [ChatCompletionRequest.ToolDefinition]? = request.tools?.map { tool in
            .init(
                type: "function",
                function: .init(
                    name: tool.name,
                    description: tool.description,
                    parameters: JSONFragment(rawJSON: tool.parametersSchema)
                )
            )
        }

        return ChatCompletionRequest(
            model: model.isEmpty ? nil : model,
            messages: messages,
            temperature: request.temperature,
            maxTokens: request.maxTokens,
            stream: stream,
            tools: tools,
            responseFormat: request.responseFormat.map { .init(type: $0 == .json ? "json_object" : "text") },
            reasoningEffort: request.reasoningEffort?.rawValue
        )
    }

    func response(from data: Data, context: WireReplyContext) throws(AIKitError) -> AIResponse {
        let reply = try decode(ChatCompletionReply.self, from: data, context: context)
        let completion: ChatCompletionResponseDTO
        switch reply {
        case .completion(let value):
            completion = value
        case .serverError(let message):
            throw .requestFailed("\(message) — from \(context.target)")
        }

        guard let choice = completion.choices.first else {
            throw .emptyReply(target: context.target)
        }

        let content = choice.message.content ?? ""
        let toolCalls = choice.message.toolCalls?.map {
            AIToolCall(id: $0.id, name: $0.function.name, arguments: $0.function.arguments)
        }

        // An empty answer is a refusal that says why. The thinking of a reasoning model is NOT the answer
        // (`reasoning_content` is kept apart, on `AIResponse.reasoning`); when it spends the whole budget the
        // server stops at `length` with `content` empty, and that is the one case with a known remedy.
        if content.isEmpty, toolCalls?.isEmpty ?? true {
            if choice.finishReason == "length" {
                throw .reasoningExhaustedOutputBudget(
                    target: context.target,
                    completionTokens: completion.usage?.completionTokens,
                    maxTokens: context.requestedMaxTokens)
            }
            throw .emptyAnswer(target: context.target, finishReason: choice.finishReason)
        }

        return AIResponse(
            content: content,
            model: completion.model ?? context.requestedModel,
            tokensUsed: TokenUsage(
                prompt: completion.usage?.promptTokens,
                completion: completion.usage?.completionTokens
            ),
            latencyMs: context.latencyMs,
            toolCalls: toolCalls,
            providerID: context.providerID,
            reasoning: choice.message.thinking,
            finishReason: choice.finishReason
        )
    }

    func chunk(fromLine line: String, context: WireReplyContext) throws(AIKitError) -> AIChunk? {
        guard let payload = ssePayload(of: line) else { return nil }
        if payload == "[DONE]" {
            return AIChunk(delta: "", isComplete: true)
        }
        guard let data = payload.data(using: .utf8) else {
            throw .replyUndecodable(target: context.target, reason: "an SSE chunk is not valid UTF-8")
        }
        let chunk = try decode(ChatCompletionChunkDTO.self, from: data, context: context)
        guard let choice = chunk.choices.first else { return nil }

        let delta = choice.delta.content ?? ""
        let isComplete = choice.finishReason != nil
        guard !delta.isEmpty || isComplete else { return nil }
        return AIChunk(delta: delta, isComplete: isComplete)
    }
}
