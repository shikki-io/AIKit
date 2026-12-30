import Foundation

// MARK: - Transcription

/// `[transcription]`: where speech-to-text finds its binary and model.
public struct TranscriptionEntry: Codable, Sendable, Equatable {
    /// `whisper_cli`: absolute path; absent means search `PATH`.
    public var whisperCLI: String?
    /// `whisper_model`: a model file, absolute or `~`-prefixed.
    public var whisperModel: String?
    /// `whisper_model_dirs`: searched before the layer's models directory.
    public var whisperModelDirs: [String]?

    public init(whisperCLI: String? = nil, whisperModel: String? = nil, whisperModelDirs: [String]? = nil) {
        self.whisperCLI = whisperCLI
        self.whisperModel = whisperModel
        self.whisperModelDirs = whisperModelDirs
    }

    private enum CodingKeys: String, CodingKey {
        case whisperCLI = "whisper_cli"
        case whisperModel = "whisper_model"
        case whisperModelDirs = "whisper_model_dirs"
    }
}

// MARK: - Document

/// The typed provider catalogue: the entries, and the profiles that assign them.
public struct ProvidersConfigDocument: Codable, Sendable, Equatable {
    /// `active_profile = "…"` at the top level.
    public var activeProfile: String?
    /// `[providers.<name>]` sections, keyed by provider name.
    public var providers: [String: ProviderEntry]
    /// `[profiles.<name>]` sections, keyed by profile name.
    public var profiles: [String: ProfileEntry]
    /// `[transcription]` — the local speech-to-text model, beside the LLM models.
    public var transcription: TranscriptionEntry?

    public init(
        activeProfile: String? = nil,
        providers: [String: ProviderEntry] = [:],
        profiles: [String: ProfileEntry] = [:],
        transcription: TranscriptionEntry? = nil
    ) {
        self.activeProfile = activeProfile
        self.providers = providers
        self.profiles = profiles
        self.transcription = transcription
    }

    private enum CodingKeys: String, CodingKey {
        case activeProfile = "active_profile"
        case providers
        case profiles
        case transcription
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activeProfile = try c.decodeIfPresent(String.self, forKey: .activeProfile)
        providers = try c.decodeIfPresent([String: ProviderEntry].self, forKey: .providers) ?? [:]
        profiles = try c.decodeIfPresent([String: ProfileEntry].self, forKey: .profiles) ?? [:]
        transcription = try c.decodeIfPresent(TranscriptionEntry.self, forKey: .transcription)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(activeProfile, forKey: .activeProfile)
        if !providers.isEmpty { try c.encode(providers, forKey: .providers) }
        if !profiles.isEmpty { try c.encode(profiles, forKey: .profiles) }
        try c.encodeIfPresent(transcription, forKey: .transcription)
    }

    // MARK: Typed lookups (the resolving vocabulary; see ProviderCatalogueRepository)

    /// The profile a lookup targets: the named one, else `active_profile`,
    /// else the historical default.
    public static let defaultProfileName = "frontier-full"

    public func profile(named name: String? = nil) -> ProfileEntry? {
        profiles[name ?? activeProfile ?? Self.defaultProfileName]
    }

    /// `stages.<stage>.provider` of the resolved profile.
    public func stageProvider(stage: String, profileName: String? = nil) -> String? {
        profile(named: profileName)?.stages[stage]?.provider
    }

    /// `stages.<stage>.model` of the resolved profile; empty → nil (the
    /// provider's `default_model` applies).
    public func stageModel(stage: String, profileName: String? = nil) -> String? {
        let raw = profile(named: profileName)?.stages[stage]?.model
        return (raw?.isEmpty == false) ? raw : nil
    }

    /// `fallback_intent = "none"` — zero external calls permitted.
    public func isLocalOnly(profileName: String? = nil) -> Bool {
        profile(named: profileName)?.fallbackIntent == "none"
    }
}

// MARK: - ProviderEntry

/// One `[providers.<name>]` section.
public struct ProviderEntry: Codable, Sendable, Equatable {
    public var kind: String?
    public var baseURL: String?
    public var defaultModel: String?
    /// Some entries pin a single `model` instead of a `default_model`.
    public var model: String?
    /// `embedding_model` — the model this provider serves for EMBEDDINGS.
    public var embeddingModel: String?
    public var description: String?
    public var maxTokens: Int?
    public var temperature: Double?
    public var requestTimeoutSeconds: Double?
    public var healthCheckTimeoutSeconds: Double?
    /// Optional explicit URL for model enumeration (e.g. `http://127.0.0.1:1234/v1/models`).
    /// When absent, `shi providers discover` infers `<base_url>/models` per the OpenAI spec.
    public var discoveryEndpoint: String?
    /// `driver`: the agent CLI for this provider; absent keeps the routing its name implies.
    public var driver: AgentDriverKind?

    public init(
        kind: String? = nil,
        baseURL: String? = nil,
        defaultModel: String? = nil,
        model: String? = nil,
        embeddingModel: String? = nil,
        description: String? = nil,
        maxTokens: Int? = nil,
        temperature: Double? = nil,
        requestTimeoutSeconds: Double? = nil,
        healthCheckTimeoutSeconds: Double? = nil,
        discoveryEndpoint: String? = nil,
        driver: AgentDriverKind? = nil
    ) {
        self.kind = kind
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.model = model
        self.embeddingModel = embeddingModel
        self.description = description
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.healthCheckTimeoutSeconds = healthCheckTimeoutSeconds
        self.discoveryEndpoint = discoveryEndpoint
        self.driver = driver
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case baseURL = "base_url"
        case defaultModel = "default_model"
        case model
        case embeddingModel = "embedding_model"
        case description
        case maxTokens = "max_tokens"
        case temperature
        case requestTimeoutSeconds = "request_timeout_seconds"
        case healthCheckTimeoutSeconds = "health_check_timeout_seconds"
        case discoveryEndpoint = "discovery_endpoint"
        case driver
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL)
        defaultModel = try c.decodeIfPresent(String.self, forKey: .defaultModel)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        embeddingModel = try c.decodeIfPresent(String.self, forKey: .embeddingModel)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        maxTokens = try Self.flexibleInt(c, .maxTokens)
        temperature = try Self.flexibleDouble(c, .temperature)
        requestTimeoutSeconds = try Self.flexibleDouble(c, .requestTimeoutSeconds)
        healthCheckTimeoutSeconds = try Self.flexibleDouble(c, .healthCheckTimeoutSeconds)
        discoveryEndpoint = try c.decodeIfPresent(String.self, forKey: .discoveryEndpoint)
        driver = try c.decodeIfPresent(AgentDriverKind.self, forKey: .driver)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(baseURL, forKey: .baseURL)
        try c.encodeIfPresent(defaultModel, forKey: .defaultModel)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(embeddingModel, forKey: .embeddingModel)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(maxTokens, forKey: .maxTokens)
        try c.encodeIfPresent(temperature, forKey: .temperature)
        try c.encodeIfPresent(requestTimeoutSeconds, forKey: .requestTimeoutSeconds)
        try c.encodeIfPresent(healthCheckTimeoutSeconds, forKey: .healthCheckTimeoutSeconds)
        try c.encodeIfPresent(discoveryEndpoint, forKey: .discoveryEndpoint)
        try c.encodeIfPresent(driver, forKey: .driver)
    }

    /// `0.2` or `1` — both are a temperature. A strict decoder refuses to read
    /// an integer literal as Double, so try both before giving up.
    private static func flexibleDouble(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Double? {
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return d }
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return Double(i) }
        guard c.contains(key) else { return nil }
        throw DecodingError.typeMismatch(
            Double.self,
            DecodingError.Context(codingPath: c.codingPath + [key], debugDescription: "expected a number"))
    }

    /// `8192` or `8192.0` — both are a token count.
    private static func flexibleInt(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Int? {
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i }
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return Int(d) }
        guard c.contains(key) else { return nil }
        throw DecodingError.typeMismatch(
            Int.self,
            DecodingError.Context(codingPath: c.codingPath + [key], debugDescription: "expected a number"))
    }
}

// MARK: - ProfileEntry

/// One `[profiles.<name>]` section.
public struct ProfileEntry: Codable, Sendable, Equatable {
    public var description: String?
    /// `"none"` = local-only (zero external calls). Other values are
    /// provider-chain intents; nil = unconstrained.
    public var fallbackIntent: String?
    /// `stages.<stage> = { provider, model }`, keyed by stage name.
    public var stages: [String: StageAssignment]

    public init(description: String? = nil, fallbackIntent: String? = nil, stages: [String: StageAssignment] = [:]) {
        self.description = description
        self.fallbackIntent = fallbackIntent
        self.stages = stages
    }

    private enum CodingKeys: String, CodingKey {
        case description
        case fallbackIntent = "fallback_intent"
        case stages
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        fallbackIntent = try c.decodeIfPresent(String.self, forKey: .fallbackIntent)
        stages = try c.decodeIfPresent([String: StageAssignment].self, forKey: .stages) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(fallbackIntent, forKey: .fallbackIntent)
        if !stages.isEmpty { try c.encode(stages, forKey: .stages) }
    }
}

// MARK: - StageAssignment

/// `{ provider = "lmstudio", model = "" }` — which provider serves a stage
/// and, optionally, which model (empty → the provider's `default_model`).
public struct StageAssignment: Codable, Sendable, Equatable {
    public var provider: String
    public var model: String?

    public init(provider: String, model: String? = nil) {
        self.provider = provider
        self.model = model
    }
}
