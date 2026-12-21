import Foundation

/// Response from an AI provider.
public struct AIResponse: Sendable, Codable, Equatable {
    public var content: String
    public var model: String
    public var tokensUsed: TokenUsage
    public var latencyMs: Int
    public var toolCalls: [AIToolCall]?
    /// The `AIProvider.id` that actually answered.
    public var providerID: String
    /// Media the provider produced, by reference or by value.
    /// Empty for a text-only answer, which arrives in `content`.
    public var outputs: [AIOutput]
    /// The model's thinking, when the server returned it apart from the answer. Kept as thinking: it is never `content`.
    public var reasoning: String?
    /// Why the server stopped (`stop`, `length`, `tool_calls`, …), nil when it did not say.
    public var finishReason: String?

    /// Builds a response, naming the provider that produced it.
    public init(
        content: String,
        model: String,
        tokensUsed: TokenUsage,
        latencyMs: Int,
        toolCalls: [AIToolCall]? = nil,
        providerID: String,
        outputs: [AIOutput] = [],
        reasoning: String? = nil,
        finishReason: String? = nil
    ) {
        self.content = content
        self.model = model
        self.tokensUsed = tokensUsed
        self.latencyMs = latencyMs
        self.toolCalls = toolCalls
        self.providerID = providerID
        self.outputs = outputs
        self.reasoning = reasoning
        self.finishReason = finishReason
    }

    enum CodingKeys: String, CodingKey {
        case content
        case model
        case tokensUsed
        case latencyMs
        case toolCalls
        case providerID
        case outputs
        case reasoning
        case finishReason
    }

    /// Decodes a response, including one stored before `providerID` and `outputs` existed. Responses are cached by
    /// callers, so a payload from an earlier version must not throw on read: it simply has no provenance.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        content = try container.decode(String.self, forKey: .content)
        model = try container.decode(String.self, forKey: .model)
        tokensUsed = try container.decode(TokenUsage.self, forKey: .tokensUsed)
        latencyMs = try container.decode(Int.self, forKey: .latencyMs)
        toolCalls = try container.decodeIfPresent([AIToolCall].self, forKey: .toolCalls)
        providerID = try container.decodeIfPresent(String.self, forKey: .providerID) ?? ""
        outputs = try container.decodeIfPresent([AIOutput].self, forKey: .outputs) ?? []
        reasoning = try container.decodeIfPresent(String.self, forKey: .reasoning)
        finishReason = try container.decodeIfPresent(String.self, forKey: .finishReason)
    }
}

/// A media output produced by a provider.
public struct AIOutput: Sendable, Codable, Equatable {
    public var kind: AIMediaKind
    public var source: AIMediaSource
    /// IANA media type when the provider reports one, for example `video/mp4`.
    public var mimeType: String?

    public init(kind: AIMediaKind, source: AIMediaSource, mimeType: String? = nil) {
        self.kind = kind
        self.source = source
        self.mimeType = mimeType
    }

    public init(kind: AIMediaKind, url: URL, mimeType: String? = nil) {
        self.init(kind: kind, source: .url(url), mimeType: mimeType)
    }

    public init(kind: AIMediaKind, data: Data, mimeType: String? = nil) {
        self.init(kind: kind, source: .data(data), mimeType: mimeType)
    }

    /// The output's location, when it is carried by reference.
    public var url: URL? {
        if case .url(let url) = source { return url }
        return nil
    }

    /// The output's bytes, when it is carried by value.
    public var data: Data? {
        if case .data(let data) = source { return data }
        return nil
    }
}

/// A tool call returned by the model.
public struct AIToolCall: Sendable, Codable, Equatable {
    /// The server-assigned ID for this call.
    public var id: String?
    public var name: String
    public var arguments: String

    public init(id: String? = nil, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case arguments
    }

    /// Decodes a tool call, tolerating an absent `id` for backward-compat.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        arguments = try container.decode(String.self, forKey: .arguments)
    }
}

/// Token usage statistics.
public struct TokenUsage: Sendable, Codable, Equatable {
    public var prompt: Int?
    public var completion: Int?
    /// The sum, or `nil` when either side is unknown: half a sum is not a total.
    public var total: Int? {
        guard let prompt, let completion else { return nil }
        return prompt + completion
    }

    public init(prompt: Int?, completion: Int?) {
        self.prompt = prompt
        self.completion = completion
    }

    enum CodingKeys: String, CodingKey {
        case prompt
        case completion
        case total
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        prompt = try container.decodeIfPresent(Int.self, forKey: .prompt)
        completion = try container.decodeIfPresent(Int.self, forKey: .completion)
        // total is computed, ignore decoded value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(prompt, forKey: .prompt)
        try container.encodeIfPresent(completion, forKey: .completion)
        try container.encodeIfPresent(total, forKey: .total)
    }
}

/// A single chunk from a streaming response.
public struct AIChunk: Sendable {
    public var delta: String
    public var isComplete: Bool
    public var toolCalls: [AIToolCall]?

    public init(delta: String, isComplete: Bool = false, toolCalls: [AIToolCall]? = nil) {
        self.delta = delta
        self.isComplete = isComplete
        self.toolCalls = toolCalls
    }
}
