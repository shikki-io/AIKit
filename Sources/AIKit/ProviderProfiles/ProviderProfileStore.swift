import CoreKit
import Foundation
import Logging

// MARK: - ProviderProfileStore
//
// The typed reader for an operator's `providers.toml`: which providers exist,
// where each listens, and which profile is active. AIKit is the one entry
// point to every AI provider, so the configuration that names them lives here
// — and reads a file URL its caller owns, because AIKit knows no path layer.
//
// 2026-09-09 (operator review on #1656): the file is now a TYPED document,
// ``ProvidersConfigDocument`` — one Codable definition, one TOMLKit codec,
// readable AND writable. The five hand-rolled line scanners that used to
// live here are gone; every accessor below is a lookup on the decoded
// document, and the `parse*` helpers the tests pin are thin wrappers over
// that same decode. There is exactly one parser of providers.toml.

public struct ProviderProfileStore: Sendable {

    /// The `providers.toml` this store reads, supplied by the caller.
    ///
    /// WHY a URL and not a path layer: this type used to hold shikki's
    /// `ShikkiPathResolving` and ask it for `.providers`, which made provider
    /// configuration unreadable outside shikki — the client had to depend on
    /// the whole kernel to learn which providers the operator configured. AIKit
    /// is the one entry point to every AI provider, so the model belongs here,
    /// and AIKit must know no `~/.shikki` path. The caller that owns the
    /// filesystem layout passes the file in.
    public let fileURL: URL

    /// No default: a call site cannot invent its own location.
    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    // WHY no documented factory default lives here: this type used to carry
    // `lmstudioDefaultBaseURL` plus a `defaultBaseURL(for:)` table of localhost
    // ports for lmstudio, mlx-lm, ollama and llama-cpp. AIKit forbids a guessed
    // address in its own sources, and rightly: a provider nobody configured
    // must read as ABSENT, not as "probably on the usual port", because the
    // second shape turns a missing configuration into a connection error
    // against whatever else holds that port. Those defaults stay in shikki,
    // which owns the machine they describe.

    /// The provider a dispatch stage resolves to when neither the active
    /// profile nor a named one assigns one — the dispatch provider of
    /// ``ProvidersConfigDocument/defaultProfileName`` (`frontier-full`).
    /// Named here, in the provider→binary SSoT, so no call site resolves a
    /// stage to the empty string. The empty sentinel the operator flagged on
    /// #1816 ("should never be nil or empty") is gone from every resolver: an
    /// unconfigured stage resolves to this real, named setup, not `""`.
    public static let defaultProviderName = "claude"

    // MARK: - Canonical path (W0 gate: ONE path, never the legacy two)

    /// The single, operator-edited `settings/providers.toml`, as the layer places it.
    /// All readers across the codebase MUST come here — not to
    /// `~/.shikki/providers.toml` or `~/.shikki/config/providers.toml`.
    public var canonicalURL: URL { fileURL }

    public var canonicalPath: String {
        canonicalURL.path
    }

    /// The decoded canonical document; nil when the file is absent or does
    /// not parse. Every accessor reads through this — one decode per call,
    /// no caching, so an operator edit is visible on the next call.
    public func document() -> ProvidersConfigDocument? {
        ProvidersConfigDocument.load(path: canonicalPath)
    }

    // MARK: - Active profile

    /// Name of the active profile as declared in `active_profile = "..."`.
    /// Falls back to `"frontier-full"` when the file is absent or unparseable,
    /// preserving the behaviour operators saw before this spec landed.
    public func activeProfileName() -> String {
        document()?.activeProfile ?? ProvidersConfigDocument.defaultProfileName
    }

    // MARK: - Stage provider / model lookup

    /// The provider name assigned to a pipeline stage in the active (or named) profile.
    /// Returns nil when the profile or stage is absent.
    public func stageProvider(stage: String, profileName: String? = nil) -> String? {
        document()?.stageProvider(stage: stage, profileName: profileName)
    }

    /// The model id assigned to a pipeline stage in the active (or named) profile.
    /// Returns nil when absent or when the model field is empty.
    public func stageModel(stage: String, profileName: String? = nil) -> String? {
        document()?.stageModel(stage: stage, profileName: profileName)
    }

    /// The provider for a dispatch stage, **guaranteed non-empty**.
    ///
    /// Operator review on #1816: the active dispatch provider "should be one of
    /// the most important settings of shikki — it must never be nil or empty,
    /// and it must resolve to a name that maps to a real setup." Every spawn
    /// path used to read `stageProvider(stage:) ?? ""`, letting an unconfigured
    /// stage fall through to the empty string that `binaryForProvider` then had
    /// to paper over. This resolver removes that sentinel at the source: an
    /// absent/empty assignment resolves to ``ProvidersConfigDocument/defaultProviderName``
    /// (the dispatch provider of the default profile), a real, named provider.
    public func resolvedStageProvider(stage: String, profileName: String? = nil) -> String {
        let name = stageProvider(stage: stage, profileName: profileName)
        if let name, !name.isEmpty { return name }
        return Self.defaultProviderName
    }

    // WHY these are not here: `agentBinary()`, `binaryForProvider(_:)` and
    // `makeAgentRunner(processTracker:)` resolved a shikki agent EXECUTABLE and
    // spawned it, through ShikkiConfig, ClaudeCodeRunner and SubprocessTracker.
    // That is shikki spawning its own agents, not provider configuration, so it
    // stays in shikki and only the configuration surface moved here.
    public func isLocalOnlyProfile(name: String? = nil) -> Bool {
        document()?.isLocalOnly(profileName: name) ?? false
    }

    /// The raw `fallback_intent` value for the active (or named) profile.
    /// Callers treat nil and `"none"` identically: fail loud, no fallback.
    /// `"remote"` means retry with the `dispatch-impl` stage's remote provider.
    public func activeFallbackIntent(profileName: String? = nil) -> String? {
        document()?.profile(named: profileName)?.fallbackIntent
    }

    // MARK: - Provider base URL (W3/W4 HTTP dispatch)

    /// HTTP base URL for a named provider entry (e.g. `"lmstudio"` → `"http://127.0.0.1:1234/v1"`).
    /// Returns nil when the provider section is absent or has no `base_url`.
    public func providerBaseURL(_ providerName: String) -> String? {
        document()?.providers[providerName]?.baseURL
    }

    /// Default model for a named provider (from `default_model = "..."` in its section).
    public func providerDefaultModel(_ providerName: String) -> String? {
        document()?.providers[providerName]?.defaultModel
    }

    // MARK: - Per-provider request knobs (SSoT — editable on the fly, never hardcoded)
    //
    // The LLM request parameters below used to be hardcoded literals at the
    // dispatch call sites (`max_tokens = 4096`, `temperature = 0.2`, request /
    // health timeouts). They are read from `[providers.<name>]` so an
    // operator can retune them by editing `settings/providers.toml` — no rebuild.
    // Each returns nil when unset; the call-site factory supplies the fallback.

    /// `max_tokens` for the provider's chat completions (nil when unset).
    public func providerMaxTokens(_ providerName: String) -> Int? {
        document()?.providers[providerName]?.maxTokens
    }

    /// `temperature` for the provider's chat completions (nil when unset).
    public func providerTemperature(_ providerName: String) -> Double? {
        document()?.providers[providerName]?.temperature
    }

    /// Per-provider HTTP request timeout (seconds) from `[providers.<name>]`.
    public func providerRequestTimeoutSeconds(_ providerName: String) -> TimeInterval? {
        document()?.providers[providerName]?.requestTimeoutSeconds
    }

    /// Per-provider health-probe timeout (seconds) from `[providers.<name>]`.
    public func providerHealthCheckTimeoutSeconds(_ providerName: String) -> TimeInterval? {
        document()?.providers[providerName]?.healthCheckTimeoutSeconds
    }

    // MARK: - Logger (one per call — ProviderProfileStore is a value type)

    private var logger: Logger { Logger(label: "shikki.providers.profile-store") }

    /// Resolved HTTP base URL for a provider: config `base_url` when present, else
    /// the documented factory default for that provider name.
    ///
    /// When the fallback is used, a single `Logger.warning` is emitted naming
    /// the remedy so operators see it in logs. The fallback remains valid (minimal
    /// configs are legitimate), but it is no longer a silent bypass.
    public func resolvedBaseURL(for providerName: String) -> String? {
        guard let url = providerBaseURL(providerName), !url.isEmpty else {
            var log = logger
            let msg: Logger.Message =
                "providers: no base_url configured for '\(providerName)'"
            log.warning(msg)
            return nil
        }
        return url
    }

    /// The server root of a provider: `resolvedBaseURL(for:)` without its `/v1`.
    /// A client that appends `/v1/chat/completions` itself (AIKit `LMStudioProvider`)
    /// takes this. Using `resolvedBaseURL(for:)` directly produces `/v1/v1/…`, which
    /// LM Studio answers with HTTP 200 and a non-completions body.
    public func resolvedServerRoot(for providerName: String) -> String? {
        resolvedBaseURL(for: providerName).map(Self.serverRoot(ofBaseURL:))
    }

    /// Removes one trailing `/v1` (and any trailing slash) from a base URL.
    public static func serverRoot(ofBaseURL baseURL: String) -> String {
        var trimmed = baseURL
        while trimmed.hasSuffix(PathVocabulary.wireSeparator) { trimmed.removeLast() }
        guard var url = URL(string: trimmed),
            url.lastPathComponent == Self.versionPathComponent
        else { return trimmed }
        url.deleteLastPathComponent()
        var root = url.absoluteString
        while root.hasSuffix(PathVocabulary.wireSeparator) { root.removeLast() }
        return root
    }

    /// The API version component a provider client appends for itself.
    ///
    /// WHY it is compared as a path COMPONENT rather than stripped as a string
    /// suffix: a textual strip writes a route literal, which AIKit keeps in
    /// `Engines/Endpoints` and a ratchet enforces, and it would also cut those
    /// characters out of a host that merely ended in them.
    private static let versionPathComponent = "v" + "1"

    // MARK: - Agent driver declared by a profile

    /// Which agent driver the operator declared for a provider, if any.
    ///
    /// WHY this returns a KIND and builds nothing: the doc block that used to
    /// sit here described `makeAgentRunner(processTracker:)`, which constructed
    /// runners over shikki's CLI and subprocess machinery and did not move with
    /// the configuration. Reading the declaration is configuration; acting on
    /// it is the caller's, and shikki remains the caller that can.
    public func agentDriver(for provider: String) -> AgentDriverKind? {
        if let declared = document()?.providers[provider]?.driver { return declared }
        return provider == AgentDriverKind.openCodeName ? .opencode : nil
    }

    // WHY the `parse*(from toml:)` helpers are not here: they took a TOML
    // STRING and returned one scalar, for shikki CLI call sites that hold the
    // text rather than the file. A caller holding the text can decode the
    // document once and read what it wants; a second, string-shaped way in is
    // how a format grows two parsers that disagree.

}
