import Foundation

// MARK: - AIModelPrice
//
// Spec `model-ids-live-in-data-not-in-aikit-2026-12-15` (c6411128), W1,
// decision §8.1: price is USD per million tokens, input and output, and it is
// OPTIONAL — a model running on this machine costs no money per token.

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

    /// A rate is a number of dollars: it may be zero (a free tier) and it may
    /// not be negative. A negative rate credits the caller for talking, which
    /// is never what anybody meant to write.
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
//
// Spec `model-ids-live-in-data-not-in-aikit-2026-12-15` (c6411128), W1,
// BR-MD-01 and BR-MD-04.
//
// ONE MODEL, AS THE OPERATOR DECLARED IT. This type is the shape of a
// `[models.<id>]` table in `providers.toml`, and the validation that table
// passes through: there is no second validator, so a model that reaches a
// caller has already been refused or accepted here (BR-EC-02 — one code path).
//
// The failure it removes, measured 2026-12-15: AIKit's hand-written catalogue
// pointed its `fable` alias at a superseded id while the current one had
// shipped, and nothing in the kit could say so, because the kit was the thing
// that had to be edited. Here the ids are data and the kit holds only the
// shape — so a vendor release is a `providers.toml` edit, not an AIKit release.

/// One model as the operator declared it: who serves it, what it can do, what
/// it holds, and what it costs.
///
/// Every initializer VALIDATES (BR-MD-02): an unknown capability, a
/// non-positive context or output budget, a blank id or provider, a capability
/// set that contradicts the `reasoning` flag and a negative rate are each
/// refused with the entry named and a remedy. Nothing is defaulted silently.
public struct AIModelDeclaration: Sendable, Equatable, Hashable, Codable {

    /// The model id as the serving provider knows it — the `<id>` of
    /// `[models.<id>]`, and the string that reaches the wire.
    public let id: String

    /// The id of the provider row that serves this model. A plain string here:
    /// whether a provider by that name is declared is a question the document
    /// holding both can answer, and this type cannot.
    public let provider: String

    /// What the model can do, declared (BR-MD-04). Never empty.
    public let capabilities: Set<AIModelCapability>

    /// How many tokens the model can hold at once. Positive.
    public let contextWindow: Int

    /// The output budget, thinking included, when the declaration names one.
    /// Positive when present.
    public let maxOutputTokens: Int?

    /// Whether the model thinks before it answers. Must agree with
    /// ``capabilities`` carrying ``AIModelCapability/reasoning`` — two spellings
    /// of one fact, so a disagreement is a refusal and not a guess.
    public let reasoning: Bool

    /// The published rate, when there is one. A local model has none.
    public let price: AIModelPrice?

    /// A model the vendor has withdrawn (BR-MD-07). It stays resolvable by id
    /// so a stored telemetry row still prices, it carries no alias, and it is
    /// not offered by ``AIModelRegistry/models(providing:)``.
    public let retired: Bool

    /// Declares a model from typed capabilities.
    ///
    /// - Throws: ``AIModelRegistryError``, naming this entry.
    public init(
        id: String,
        provider: String,
        capabilities: Set<AIModelCapability>,
        contextWindow: Int,
        maxOutputTokens: Int? = nil,
        reasoning: Bool = false,
        price: AIModelPrice? = nil,
        retired: Bool = false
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

        self.id = entry
        self.provider = provider
        self.capabilities = capabilities
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.reasoning = reasoning
        self.price = price
        self.retired = retired
    }

    /// Declares a model from the capability WORDS a configuration file carries.
    ///
    /// This is the seam a `providers.toml` loader calls: it resolves each word
    /// through ``AIModelCapability`` first, so an
    /// unknown capability is refused naming this entry rather than dropped.
    public init(
        id: String,
        provider: String,
        capabilities: [String],
        contextWindow: Int,
        maxOutputTokens: Int? = nil,
        reasoning: Bool = false,
        price: AIModelPrice? = nil,
        retired: Bool = false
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
            retired: retired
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
    }

    /// Decodes one model table, VALIDATING it as it goes — the same code path
    /// as the initializers above, so a decoded declaration cannot be one the
    /// typed seam would have refused (BR-EC-02).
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
            retired: try container.decodeIfPresent(Bool.self, forKey: .retired) ?? false
        )
    }

    /// Encodes the capability set in a STABLE order, so a declaration written
    /// back is byte-identical to the one that was read.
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
    }
}

extension AIModelDeclaration: CustomStringConvertible {
    public var description: String {
        "\(id) (\(provider))" + (retired ? " — retired" : "")
    }
}
