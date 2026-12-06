import CoreKit
import Foundation

/// The error body every one of these surfaces answers with, in both forms seen in the wild: `{"error": {"message":
/// "…"}}` and the bare `{"error": "…"}`.
struct WireErrorBody: Decodable, Sendable {
    let message: String

    private enum Key: String, CodingKey {
        case message
    }

    init(from decoder: Decoder) throws {
        do {
            let single = try decoder.singleValueContainer()
            message = try single.decode(String.self)
            return
        } catch DecodingError.typeMismatch {}
        let container = try decoder.container(keyedBy: Key.self)
        message = try container.decode(String.self, forKey: .message)
    }
}

/// The key a reply envelope looks for an error object under.
enum WireErrorEnvelopeKey: String, CodingKey {
    case error
}

/// Reads an error body out of a reply envelope, or nil when there is none.
func wireErrorMessage(in decoder: Decoder) throws -> String? {
    let container = try decoder.container(keyedBy: WireErrorEnvelopeKey.self)
    guard container.contains(.error), try !container.decodeNil(forKey: .error) else {
        return nil
    }
    return try container.decode(WireErrorBody.self, forKey: .error).message
}

/// Request body for the legacy `POST /v1/completions`.
struct CompletionsRequest: Encodable, Sendable, Equatable {
    let model: String
    let prompt: String
    let maxTokens: Int?
    let temperature: Double?
    let stream: Bool?

    enum CodingKeys: String, CodingKey {
        case model, prompt, temperature, stream
        case maxTokens = "max_tokens"
    }
}

/// Request body for `POST /v1/embeddings`. Declared for the reason above.
struct EmbeddingsRequest: Encodable, Sendable, Equatable {
    let model: String
    let input: [String]
}

/// Request body for `/v1/responses`.
struct ResponsesRequest: Encodable, Sendable {
    let model: String
    let input: [ResponsesInputMessage]
    let instructions: String?
    let maxOutputTokens: Int
    let temperature: Double
    let stream: Bool

    enum CodingKeys: String, CodingKey {
        case model, input, instructions, temperature, stream
        case maxOutputTokens = "max_output_tokens"
    }
}

/// One turn in a `/v1/responses` request.
struct ResponsesInputMessage: Encodable, Sendable, Equatable {
    let role: String
    let content: String
}

/// One reply from `/v1/responses`, in either shape the surface answers with.
enum ResponsesReply: Decodable, Sendable {
    case response(ResponsesResponseDTO)
    case serverError(message: String)

    init(from decoder: Decoder) throws {
        if let message = try wireErrorMessage(in: decoder) {
            self = .serverError(message: message)
            return
        }
        self = .response(try ResponsesResponseDTO(from: decoder))
    }
}

/// A successful `/v1/responses` reply.
struct ResponsesResponseDTO: Codable, Sendable, Equatable {
    let id: String
    /// `completed`, or `incomplete` when the token budget cut the answer off.
    let status: String?
    /// The model that actually answered. Measured: this surface ignores an unknown `model` in the request and answers
    /// with whatever is loaded, so the reply's own value is the only honest provenance (BR-AIL-06).
    let model: String?
    let output: [ResponsesOutputItem]
    let usage: ResponsesUsage?

    /// The assistant's text, concatenated across every `output_text` part.
    var text: String {
        output
            .filter { $0.type == "message" }
            .flatMap { $0.content ?? [] }
            .filter { $0.type == "output_text" }
            .compactMap(\.text)
            .joined()
    }
}

/// One item in a `/v1/responses` reply's `output` array.
struct ResponsesOutputItem: Codable, Sendable, Equatable {
    let type: String
    let role: String?
    let content: [ResponsesContentPart]?
}

/// One content part inside a `/v1/responses` output item.
struct ResponsesContentPart: Codable, Sendable, Equatable {
    let type: String
    let text: String?
}

/// Token usage on `/v1/responses`.
struct ResponsesUsage: Codable, Sendable, Equatable {
    let inputTokens: Int?
    let outputTokens: Int?

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
    }
}

/// One SSE event from a streamed `/v1/responses`.
struct ResponsesStreamEvent: Codable, Sendable, Equatable {
    let type: String
    /// Present on `response.output_text.delta`, and only there.
    let delta: String?

    /// The event types a reply stream is read for; any other `type` is skipped.
    enum Kind: String {
        case textDelta = "response.output_text.delta"
        case completed = "response.completed"
    }
}

/// Request body for `/v1/messages`.
struct AnthropicMessagesRequest: Encodable, Sendable {
    let model: String
    let messages: [AnthropicMessage]
    let system: String?
    let maxTokens: Int
    let temperature: Double
    let stream: Bool

    enum CodingKeys: String, CodingKey {
        case model, messages, system, temperature, stream
        case maxTokens = "max_tokens"
    }
}

/// Request body for `/v1/messages/count_tokens`.
struct AnthropicCountTokensRequest: Encodable, Sendable {
    let model: String
    let messages: [AnthropicMessage]
    let system: String?
}

/// One turn in a `/v1/messages` request.
struct AnthropicMessage: Encodable, Sendable, Equatable {
    let role: String
    let content: String
}

/// One reply from `/v1/messages`, in either shape the surface answers with.
enum AnthropicMessagesReply: Decodable, Sendable {
    case message(AnthropicMessagesResponseDTO)
    case serverError(message: String)

    init(from decoder: Decoder) throws {
        if let message = try wireErrorMessage(in: decoder) {
            self = .serverError(message: message)
            return
        }
        self = .message(try AnthropicMessagesResponseDTO(from: decoder))
    }
}

/// A successful `/v1/messages` reply.
struct AnthropicMessagesResponseDTO: Codable, Sendable, Equatable {
    let id: String
    let role: String?
    /// The model that answered; see `ResponsesResponseDTO.model`.
    let model: String?
    let content: [AnthropicContentBlock]
    /// `end_turn`, or `max_tokens` when the budget cut the answer off.
    let stopReason: String?
    let usage: AnthropicUsage?

    enum CodingKeys: String, CodingKey {
        case id, role, model, content, usage
        case stopReason = "stop_reason"
    }

    /// The assistant's text, concatenated across every `text` block. A `tool_use` block is skipped for the reason given
    /// on `ResponsesResponseDTO.text`.
    var text: String {
        content.filter { $0.type == "text" }.compactMap(\.text).joined()
    }
}

/// One block in a `/v1/messages` reply's `content` array.
struct AnthropicContentBlock: Codable, Sendable, Equatable {
    let type: String
    let text: String?
}

/// Token usage on `/v1/messages`.
struct AnthropicUsage: Codable, Sendable, Equatable {
    let inputTokens: Int?
    let outputTokens: Int?

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
    }
}

/// One SSE event from a streamed `/v1/messages`.
struct AnthropicStreamEvent: Codable, Sendable, Equatable {
    let type: String
    let delta: AnthropicStreamDelta?

    /// The event types a reply stream is read for; any other `type` is skipped.
    enum Kind: String {
        case contentBlockDelta = "content_block_delta"
        case messageStop = "message_stop"
    }
}

/// The `delta` of a `content_block_delta`. `text` is nil for a delta that is
/// not a `text_delta` — a `thinking_delta` or an `input_json_delta`.
struct AnthropicStreamDelta: Codable, Sendable, Equatable {
    let type: String?
    let text: String?
}

/// Request body for `/api/v1/chat`.
struct LMStudioNativeRequest: Encodable, Sendable {
    let model: String
    let input: [LMStudioInputPart]
    let systemPrompt: String?
    let temperature: Double?
    let maxOutputTokens: Int?
    let stream: Bool?

    enum CodingKeys: String, CodingKey {
        case model, input, temperature, stream
        case systemPrompt = "system_prompt"
        case maxOutputTokens = "max_output_tokens"
    }
}

/// One part of an `/api/v1/chat` `input` array.
struct LMStudioInputPart: Encodable, Sendable, Equatable {
    let type: String
    let content: String?
    let dataURL: String?

    enum CodingKeys: String, CodingKey {
        case type, content
        case dataURL = "data_url"
    }

    /// A text part, the only kind AIKit sends today.
    static func text(_ content: String) -> LMStudioInputPart {
        LMStudioInputPart(type: "text", content: content, dataURL: nil)
    }
}

/// Request body for `POST /api/v1/models/load`.
struct LMStudioModelLoadRequest: Encodable, Sendable, Equatable {
    let model: String
    /// Context length to load with, when the caller wants one. Omitted
    /// otherwise, so the host's own default applies.
    let contextLength: Int?
    /// Seconds of idleness after which the host may evict the model.
    let ttl: Int?

    enum CodingKeys: String, CodingKey {
        case model, ttl
        case contextLength = "context_length"
    }
}

/// Request body for `POST /api/v1/models/unload`.
struct LMStudioModelUnloadRequest: Encodable, Sendable, Equatable {
    let model: String
}

/// Request body for `POST /api/v1/models/download`.
struct LMStudioModelDownloadRequest: Encodable, Sendable, Equatable {
    let model: String
}

/// One reply from `/api/v1/chat`, in either shape the surface answers with.
enum LMStudioNativeReply: Decodable, Sendable {
    case response(LMStudioNativeResponseDTO)
    case serverError(message: String)

    init(from decoder: Decoder) throws {
        if let message = try wireErrorMessage(in: decoder) {
            self = .serverError(message: message)
            return
        }
        self = .response(try LMStudioNativeResponseDTO(from: decoder))
    }
}

/// A successful `/api/v1/chat` reply.
struct LMStudioNativeResponseDTO: Codable, Sendable, Equatable {
    let responseId: String?
    /// The loaded model instance that answered — this surface's `model` field.
    let modelInstanceId: String?
    let output: [LMStudioNativeOutputItem]
    let stats: LMStudioNativeStats?

    enum CodingKeys: String, CodingKey {
        case output, stats
        case responseId = "response_id"
        case modelInstanceId = "model_instance_id"
    }

    /// The assistant's text, concatenated across every `message` item.
    var text: String {
        output.filter { $0.type == "message" }.compactMap(\.content).joined()
    }
}

/// One item in an `/api/v1/chat` reply's `output` array.
struct LMStudioNativeOutputItem: Codable, Sendable, Equatable {
    let type: String
    let content: String?
}

/// Token counts on `/api/v1/chat`, which calls them stats.
struct LMStudioNativeStats: Codable, Sendable, Equatable {
    let inputTokens: Int?
    let totalOutputTokens: Int?

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case totalOutputTokens = "total_output_tokens"
    }
}

/// One SSE event from a streamed `/api/v1/chat`.
struct LMStudioStreamEvent: Codable, Sendable, Equatable {
    let type: String
    /// Present on `message.delta`, and only there.
    let content: String?

    /// The event types a reply stream is read for; any other `type` is skipped.
    enum Kind: String {
        case messageDelta = "message.delta"
        case chatEnd = "chat.end"
    }
}
