import Foundation

// MARK: - AIModelPrice

/// What one million tokens cost at a model's published rate, in USD.
public struct AIModelPrice: Sendable, Equatable, Hashable, Codable {

    /// USD per million input (prompt) tokens.
    public let inputPerMTok: Double
    /// USD per million output (completion) tokens.
    public let outputPerMTok: Double

    public init(inputPerMTok: Double, outputPerMTok: Double) {
        self.inputPerMTok = inputPerMTok
        self.outputPerMTok = outputPerMTok
    }

    /// The keys of a `price = { ... }` table, snake_case as TOML is written.
    enum CodingKeys: String, CodingKey {
        case inputPerMTok = "input_per_mtok"
        case outputPerMTok = "output_per_mtok"
    }

    /// A rate may be zero (a free tier) and may not be negative.
    func refuseNegativeRates(entry: String) throws(AIModelRegistryError) {
        if inputPerMTok < 0 {
            throw .negativePrice(entry: entry, field: CodingKeys.inputPerMTok.rawValue, value: inputPerMTok)
        }
        if outputPerMTok < 0 {
            throw .negativePrice(entry: entry, field: CodingKeys.outputPerMTok.rawValue, value: outputPerMTok)
        }
    }
}

// MARK: - AIModelDeclaration

/// One model as the operator declared it: who serves it, what it can do, what it holds and what it costs.
/// Every initializer validates, refusing with the entry named and a remedy.
public struct AIModelDeclaration: Sendable, Equatable, Hashable, Codable {

    /// The model id as the serving provider knows it — the `<id>` of
    /// `[models.<id>]`, and the string that reaches the wire.
    public let id: String

    /// The id of the provider row that serves this model. Whether such a row is declared is the
    /// enclosing document's question.
    public let provider: String

    /// What the model can do, declared. Never empty.
    public let capabilities: Set<AIModelCapability>

    /// How many tokens the model can hold at once. Positive.
    public let contextWindow: Int

    /// The output budget, thinking included, when the declaration names one.
    /// Positive when present.
    public let maxOutputTokens: Int?

    /// Whether the model thinks before it answers. Must agree with the `reasoning` capability;
    /// a disagreement is a refusal.
    public let reasoning: Bool

    /// The published rate, when there is one. A local model has none.
    public let price: AIModelPrice?

    /// A model the vendor has withdrawn: resolvable by id so stored rows still price, with no alias,
    /// and never offered by ``AIModelRegistry/models(providing:)``.
    public let retired: Bool

    /// Where the weights come from, for a model that runs locally.
    public let source: AIModelSource?

    /// Declares a model from typed capabilities, throwing ``AIModelRegistryError`` that names this entry.
    public init(
        id: String,
        provider: String,
        capabilities: Set<AIModelCapability>,
        contextWindow: Int,
        maxOutputTokens: Int? = nil,
        reasoning: Bool = false,
        price: AIModelPrice? = nil,
        retired: Bool = false,
        source: AIModelSource? = nil
    ) throws(AIModelRegistryError) {
        let entry = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.isEmpty else {
            throw .blankField(entry: AIModelDeclaration.anonymousEntry, field: CodingKeys.id.rawValue)
        }
        guard !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .blankField(entry: entry, field: CodingKeys.provider.rawValue)
        }
        guard !capabilities.isEmpty else { throw .noCapabilities(entry: entry) }
        guard contextWindow > 0 else {
            throw .nonPositiveBudget(entry: entry, field: CodingKeys.contextWindow.rawValue, value: contextWindow)
        }
        if let maxOutputTokens, maxOutputTokens <= 0 {
            throw .nonPositiveBudget(
                entry: entry, field: CodingKeys.maxOutputTokens.rawValue, value: maxOutputTokens)
        }
        guard capabilities.contains(.reasoning) == reasoning else {
            throw .reasoningContradiction(entry: entry, flag: reasoning)
        }
        try price?.refuseNegativeRates(entry: entry)
        try source?.validate(entry: entry)
        if capabilities.contains(.visionEmbedding), source == nil { throw .missingSource(entry: entry) }

        self.id = entry
        self.provider = provider
        self.capabilities = capabilities
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.reasoning = reasoning
        self.price = price
        self.retired = retired
        self.source = source
    }

    /// Declares a model from the capability words a configuration file carries, refusing an unknown word
    /// with this entry named.
    public init(
        id: String,
        provider: String,
        capabilities: [String],
        contextWindow: Int,
        maxOutputTokens: Int? = nil,
        reasoning: Bool = false,
        price: AIModelPrice? = nil,
        retired: Bool = false,
        source: AIModelSource? = nil
    ) throws(AIModelRegistryError) {
        let entry = id.trimmingCharacters(in: .whitespacesAndNewlines)
        try self.init(
            id: id,
            provider: provider,
            capabilities: try AIModelCapability.named(
                capabilities, entry: entry.isEmpty ? AIModelDeclaration.anonymousEntry : entry),
            contextWindow: contextWindow,
            maxOutputTokens: maxOutputTokens,
            reasoning: reasoning,
            price: price,
            retired: retired,
            source: source
        )
    }

    /// Whether this model declares `capability`.
    public func declares(_ capability: AIModelCapability) -> Bool {
        capabilities.contains(capability)
    }

    /// What a refusal calls an entry whose own id is the thing missing.
    static let anonymousEntry = "[models] (the entry declares no id)"

    /// The keys of a `[models.<id>]` table, snake_case as TOML is written.
    enum CodingKeys: String, CodingKey {
        case id
        case provider
        case capabilities
        case contextWindow = "context_window"
        case maxOutputTokens = "max_output_tokens"
        case reasoning
        case price
        case retired
        case source
    }

    /// Decodes one model table through the same validation as the initializers, so a decoded declaration
    /// is never one the typed seam would refuse.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: try container.decode(String.self, forKey: .id),
            provider: try container.decode(String.self, forKey: .provider),
            capabilities: try container.decode([String].self, forKey: .capabilities),
            contextWindow: try container.decode(Int.self, forKey: .contextWindow),
            maxOutputTokens: try container.decodeIfPresent(Int.self, forKey: .maxOutputTokens),
            reasoning: try container.decodeIfPresent(Bool.self, forKey: .reasoning) ?? false,
            price: try container.decodeIfPresent(AIModelPrice.self, forKey: .price),
            retired: try container.decodeIfPresent(Bool.self, forKey: .retired) ?? false,
            source: try container.decodeIfPresent(AIModelSource.self, forKey: .source)
        )
    }

    /// Encodes the capability set in a stable order, so a declaration written back is byte-identical.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(provider, forKey: .provider)
        try container.encode(capabilities.sortedRawValues, forKey: .capabilities)
        try container.encode(contextWindow, forKey: .contextWindow)
        try container.encodeIfPresent(maxOutputTokens, forKey: .maxOutputTokens)
        try container.encode(reasoning, forKey: .reasoning)
        try container.encodeIfPresent(price, forKey: .price)
        try container.encode(retired, forKey: .retired)
        try container.encodeIfPresent(source, forKey: .source)
    }
}

extension AIModelDeclaration: CustomStringConvertible {
    public var description: String {
        "\(id) (\(provider))" + (retired ? " — retired" : "")
    }
}
