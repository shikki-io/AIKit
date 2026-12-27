// ProvidersConfigDocument.swift — the typed model of `settings/providers.toml`.
//
// WHY (operator review on #1656, 2026-09-09): "We don't have a typed model we
// can use like Codable to encode / decode and init with typed models? How we
// improve that to have some SSoT for the definition and the usage and the
// encoder / decoder?" Until now the file had no model at all: five hand-rolled
// line scanners in ProviderProfileStore read it, every test hand-typed TOML
// strings, and nothing could WRITE it. This is the one definition; the codec
// below is the one encoder/decoder (TOMLKit, the fleet's sovereign TOML lib);
// ProviderProfileStore reads through it and a fixture writes through it.
//
// Shape (mirrors the operator file 1:1, snake_case on disk):
//
//     active_profile = "local-first"
//
//     [providers.lmstudio]
//     kind = "openai-compatible"
//     base_url = "http://127.0.0.1:1234/v1"
//     default_model = "…"
//     max_tokens = 8192            # optional request knobs
//     temperature = 0.2
//     request_timeout_seconds = 300
//     health_check_timeout_seconds = 5
//
//     [profiles.local-first]
//     description = "…"
//     fallback_intent = "none"     # the local-only contract
//     stages.dispatch-impl = { provider = "lmstudio", model = "" }
//
// Unknown keys (`models_by_tier`, comments, future knobs) are preserved by
// being ignored — Codable never fails on extra keys, so an operator file that
// is richer than this model still loads. Numeric knobs accept an integer OR a
// float literal: operators write `temperature = 1` as readily as `0.2`, and
// TOMLKit's decoder is strict about the distinction.
//
// `schema_version` is deliberately NOT required yet: the operator file
// predates the config registry and carries none. `ConfigFileDescriptor`
// registers providers.toml at schema v1; adding the key is a `shi config`
// migration, tracked separately, at which point this codec moves onto
// ``TOMLCodec``.

import Foundation
import TOMLKit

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

/// The typed `settings/providers.toml`.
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

    // MARK: Typed lookups (the vocabulary ProviderProfileStore exposes)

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

    // MARK: Codec (TOMLKit — the fleet's TOML SSoT)

    /// Decode a providers document from TOML text.
    public static func decode(toml: String) throws -> ProvidersConfigDocument {
        // TOMLDecoder is not Sendable — create locally per call.
        try TOMLDecoder().decode(ProvidersConfigDocument.self, from: toml)
    }

    /// Decode the document at `path`; nil when the file is absent or unreadable.
    public static func load(path: String) -> ProvidersConfigDocument? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return try? decode(toml: text)
    }

    /// Encode to TOML text. Tables are emitted in standard `[a.b]` form;
    /// inline `{ … }` tables in an operator-authored file decode identically.
    public func encodeTOML() throws -> String {
        try TOMLEncoder().encode(self)
    }

    /// Encode and write atomically, creating parent directories.
    public func write(to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(encodeTOML().utf8).write(to: url, options: .atomic)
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
    ///
    /// Separate from `default_model`/`model`, which are chat/completions models: a
    /// provider commonly serves both, and embedding a query with a chat model is a
    /// silent garbage answer, not an error. Declaring it here is what lets the
    /// embedding chain come from this file instead of from literals in a call site
    /// ([[settings-are-the-ssot-env-only-for-launch-particulars]]). A provider with no
    /// `embedding_model` is simply not an embedding candidate.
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
        // DECODED since #1930 but never ENCODED, which made `shi providers discover`
        // destructive: it decodes providers.toml, sets `default_model`, and writes the
        // document back, so every `embedding_model` line in the operator's real
        // settings was silently dropped on the next discover — and `shi indy recall`
        // would fall straight back to the hash vector it was just fixed to stop using.
        // A key is only in the model when it travels BOTH ways
        // ([[a-wire-fixture-must-be-pinned-to-its-model-in-both-directions]]); found by
        // following review #1930 :466's "check also in all the files of this PR".
        try c.encodeIfPresent(embeddingModel, forKey: .embeddingModel)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(maxTokens, forKey: .maxTokens)
        try c.encodeIfPresent(temperature, forKey: .temperature)
        try c.encodeIfPresent(requestTimeoutSeconds, forKey: .requestTimeoutSeconds)
        try c.encodeIfPresent(healthCheckTimeoutSeconds, forKey: .healthCheckTimeoutSeconds)
        try c.encodeIfPresent(discoveryEndpoint, forKey: .discoveryEndpoint)
        try c.encodeIfPresent(driver, forKey: .driver)
    }

    /// `0.2` or `1` — both are a temperature. TOMLKit refuses to read an
    /// integer literal as Double, so try both before giving up.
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

// WHY the example template is not here: `exampleTemplate()` rendered the
// document `shi providers example` prints and seeds, down to the shi verbs in
// its own header, and it seeded every local provider with a guessed localhost
// address. That is a shikki command's output, not the provider configuration
// model, so it stays in shikki — which extends this public type with its own
// template.
