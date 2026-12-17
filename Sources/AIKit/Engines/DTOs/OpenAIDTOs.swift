import CoreKit
import Foundation

// MARK: - Chat Completion Request

private enum ChatMessageKey: String, CodingKey {
    case role, content
    case toolCalls = "tool_calls"
    case toolCallId = "tool_call_id"
}

/// Function call details inside a ToolCallRequest.
/// Defined at file scope to avoid a 2-level nesting violation (SwiftLint `nesting`).
struct ToolCallFunctionRequest: Encodable, Sendable {
    let name: String
    let arguments: String
}

/// OpenAI-compatible chat completion request body.
struct ChatCompletionRequest: Encodable, Sendable {
    /// Omitted when nil: the server answers with the model it has loaded.
    let model: String?
    let messages: [ChatMessage]
    let temperature: Double
    let maxTokens: Int
    let stream: Bool
    let tools: [ToolDefinition]?
    let responseFormat: ResponseFormatDTO?
    /// `low` | `medium` | `high`, for servers that take it; omitted when nil.
    var reasoningEffort: String? = nil

    enum CodingKeys: String, CodingKey {
        case model, messages, temperature, stream, tools
        case maxTokens = "max_tokens"
        case responseFormat = "response_format"
        case reasoningEffort = "reasoning_effort"
    }

    struct ChatMessage: Encodable, Sendable {
        let role: String
        /// Nil for an assistant message that carries only `toolCalls`.
        let content: String?
        /// Tool calls the assistant is requesting (`role == "assistant"`).
        let toolCalls: [ToolCallRequest]?
        /// ID of the tool call being responded to (`role == "tool"`).
        let toolCallId: String?

        init(role: String, content: String?, toolCalls: [ToolCallRequest]? = nil, toolCallId: String? = nil) {
            self.role = role
            self.content = content
            self.toolCalls = toolCalls
            self.toolCallId = toolCallId
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: ChatMessageKey.self)
            try container.encode(role, forKey: .role)
            if let content {
                try container.encode(content, forKey: .content)
            }
            try container.encodeIfPresent(toolCalls, forKey: .toolCalls)
            try container.encodeIfPresent(toolCallId, forKey: .toolCallId)
        }
    }

    /// A tool call sent IN a request (assistant-turn replay).
    struct ToolCallRequest: Encodable, Sendable {
        let id: String
        let type: String
        let function: ToolCallFunctionRequest
    }

    struct ToolDefinition: Encodable, Sendable {
        let type: String
        let function: FunctionDef
    }

    struct ResponseFormatDTO: Encodable, Sendable {
        let type: String
    }
}

// MARK: - Chat Completion Response

/// OpenAI-compatible chat completion response.
struct ChatCompletionResponseDTO: Codable, Sendable, Equatable {
    let id: String
    /// The model that actually answered.
    let model: String?
    let choices: [Choice]
    let usage: Usage?

    struct Choice: Codable, Sendable, Equatable {
        let index: Int
        let message: Message
        let finishReason: String?
    }

    struct Message: Codable, Sendable, Equatable {
        let role: String
        let content: String?
        let toolCalls: [ToolCall]?
        /// A reasoning model's thinking, on servers that separate it from the answer (LM Studio, vLLM, DeepSeek:
        /// `reasoning_content`). It is NEVER the answer.
        var reasoningContent: String? = nil
        /// The same thing under the name OpenRouter and Ollama use (`reasoning`).
        var reasoning: String? = nil

        var thinking: String? {
            [reasoningContent, reasoning].compactMap { $0 }.first { !$0.isEmpty }
        }
    }

    struct ToolCall: Codable, Sendable, Equatable {
        let id: String?
        let type: String?
        let function: FunctionCall
    }

    struct Usage: Codable, Sendable, Equatable {
        let promptTokens: Int?
        let completionTokens: Int?
        let totalTokens: Int?
    }
}

// MARK: - Streaming Chunk

/// A single SSE chunk from a streaming chat completion.
struct ChatCompletionChunkDTO: Codable, Sendable, Equatable {
    let id: String
    let choices: [Choice]

    struct Choice: Codable, Sendable, Equatable {
        let index: Int
        let delta: Delta
        let finishReason: String?
    }

    struct Delta: Codable, Sendable, Equatable {
        let role: String?
        let content: String?
        let toolCalls: [ToolCallDelta]?
        /// Thinking deltas: decoded so they are known, never emitted as answer text.
        var reasoningContent: String? = nil
        var reasoning: String? = nil
    }

    struct ToolCallDelta: Codable, Sendable, Equatable {
        let index: Int?
        let id: String?
        let type: String?
        let function: FunctionDelta?
    }
}

// MARK: - Models List

/// Response from /v1/models endpoint.
struct ModelsListResponseDTO: Codable, Sendable, Equatable {
    let data: [ModelInfo]

    struct ModelInfo: Codable, Sendable, Equatable {
        let id: String
        let ownedBy: String?
        let created: Int?
    }
}

// MARK: - JSON Fragment

/// Wraps a raw JSON string so it encodes as a JSON object (not an escaped string).
struct JSONFragment: Encodable, Sendable {
    let rawJSON: String

    func encode(to encoder: Encoder) throws {
        let value = try JSONValue(parsingJSON: rawJSON)
        switch value {
        case .object, .array:
            try value.encode(to: encoder)
        case .string, .integer, .double, .bool, .null:
            throw EncodingError.invalidValue(
                rawJSON,
                EncodingError.Context(
                    codingPath: encoder.codingPath,
                    debugDescription: "JSONFragment: rawJSON is not a JSON object or array"
                )
            )
        }
    }
}

/// One reply from `/v1/chat/completions`, in either shape the surface answers with.
enum ChatCompletionReply: Decodable, Sendable {
    /// The server answered with choices.
    case completion(ChatCompletionResponseDTO)
    /// The server answered 2xx and named what went wrong.
    case serverError(message: String)

    /// Error bodies are read by the shared `wireErrorMessage`, which tests for an absent or null `error` explicitly and
    /// throws on a malformed one, so a decode failure is never mistaken for "no error, so a completion".
    init(from decoder: Decoder) throws {
        if let message = try wireErrorMessage(in: decoder) {
            self = .serverError(message: message)
            return
        }
        self = .completion(try ChatCompletionResponseDTO(from: decoder))
    }
}

extension ChatCompletionRequest.ToolDefinition {
    struct FunctionDef: Encodable, Sendable {
        let name: String
        let description: String
        let parameters: JSONFragment
    }
}

extension ChatCompletionResponseDTO.Choice {
    enum CodingKeys: String, CodingKey {
        case index, message
        case finishReason = "finish_reason"
    }
}

extension ChatCompletionResponseDTO.Message {
    enum CodingKeys: String, CodingKey {
        case role, content, reasoning
        case toolCalls = "tool_calls"
        case reasoningContent = "reasoning_content"
    }
}

extension ChatCompletionResponseDTO.ToolCall {
    struct FunctionCall: Codable, Sendable, Equatable {
        let name: String
        let arguments: String
    }
}

extension ChatCompletionResponseDTO.Usage {
    enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case totalTokens = "total_tokens"
    }
}

extension ChatCompletionChunkDTO.Choice {
    enum CodingKeys: String, CodingKey {
        case index, delta
        case finishReason = "finish_reason"
    }
}

extension ChatCompletionChunkDTO.Delta {
    enum CodingKeys: String, CodingKey {
        case role, content, reasoning
        case toolCalls = "tool_calls"
        case reasoningContent = "reasoning_content"
    }
}

extension ChatCompletionChunkDTO.ToolCallDelta {
    struct FunctionDelta: Codable, Sendable, Equatable {
        let name: String?
        let arguments: String?
    }
}

extension ModelsListResponseDTO.ModelInfo {
    enum CodingKeys: String, CodingKey {
        case id
        case ownedBy = "owned_by"
        case created
    }
}
