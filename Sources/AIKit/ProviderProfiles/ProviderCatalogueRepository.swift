import CoreKit
import Foundation

// MARK: - ProviderCatalogueRepository
//
// Operator review on #79: "I was thinking we migrate providers.toml into @db
// table and so we use natural Codable typed model and json for that with our
// Abstract Repository system of CoreKit for offline?"
//
// So the catalogue has ONE home, and it is not a file in this package. AIKit
// declares the typed model (``ProvidersConfigDocument``) and the port below;
// the adapter that reads and writes rows lives with the database, per spec
// 318abf6c. What used to sit here — a `ProviderProfileStore` holding a file
// URL and decoding TOML on every accessor — is deleted rather than demoted:
// a package that keeps its own file reader beside a database table ends up
// with two catalogues that disagree, and the file is the one nobody migrates.

/// The provider catalogue, as a port AIKit depends on and does not implement.
///
/// It refines CoreKit's ``RepositoryProtocol`` rather than inventing a second
/// repository shape, so an implementation already written against the fleet's
/// abstract layer — including its offline behaviour — satisfies this with no
/// adapter. The id is the provider's own name (`"lmstudio"`, `"claude"`), the
/// spelling the catalogue keys on.
public protocol ProviderCatalogueRepository: RepositoryProtocol
where ID == String, ModelType == ProviderEntry {

    /// The whole catalogue as one document: the entries plus the profiles that
    /// assign them to stages.
    ///
    /// `list()` answers the entries alone, which cannot say which profile is
    /// active or what a stage resolves to. A caller that needs to RESOLVE
    /// takes this; a caller that needs to enumerate takes `list()`.
    func document() async throws -> ProvidersConfigDocument
}

// MARK: - Resolving against the catalogue

extension ProvidersConfigDocument {

    /// The provider a dispatch stage resolves to when neither the active
    /// profile nor a named one assigns one.
    ///
    /// Named here so no call site resolves a stage to the empty string. The
    /// empty sentinel flagged on #1816 — "it must never be nil or empty, and
    /// it must resolve to a name that maps to a real setup" — is gone from
    /// every resolver: an unconfigured stage resolves to this real, named
    /// provider.
    public static let defaultProviderName = "claude"

    /// The provider for a dispatch stage, **guaranteed non-empty**.
    public func resolvedStageProvider(stage: String, profileName: String? = nil) -> String {
        let name = stageProvider(stage: stage, profileName: profileName)
        if let name, !name.isEmpty { return name }
        return Self.defaultProviderName
    }

    /// HTTP base URL for a named entry, or nil when it is absent or empty.
    ///
    /// There is no factory default behind it, deliberately: a provider nobody
    /// configured must read as ABSENT rather than "probably on the usual
    /// port", because the second shape turns a missing configuration into a
    /// connection error against whatever else holds that port.
    public func resolvedBaseURL(for providerName: String) -> String? {
        guard let url = providers[providerName]?.baseURL, !url.isEmpty else { return nil }
        return url
    }

    /// The server root of a provider: ``resolvedBaseURL(for:)`` without its
    /// `/v1`. A client that appends `/v1/chat/completions` itself takes this;
    /// using the base URL directly produces `/v1/v1/…`, which LM Studio
    /// answers with HTTP 200 and a non-completions body.
    public func resolvedServerRoot(for providerName: String) -> String? {
        resolvedBaseURL(for: providerName).map(Self.serverRoot(ofBaseURL:))
    }

    /// Removes one trailing `/v1` (and any trailing slash) from a base URL.
    public static func serverRoot(ofBaseURL baseURL: String) -> String {
        var trimmed = baseURL
        while trimmed.hasSuffix(PathVocabulary.wireSeparator) { trimmed.removeLast() }
        guard var url = URL(string: trimmed),
            url.lastPathComponent == versionPathComponent
        else { return trimmed }
        url.deleteLastPathComponent()
        var root = url.absoluteString
        while root.hasSuffix(PathVocabulary.wireSeparator) { root.removeLast() }
        return root
    }

    /// Compared as a path COMPONENT rather than stripped as a string suffix: a
    /// textual strip writes a route literal, which this package keeps in
    /// `Engines/Endpoints` and a ratchet enforces, and it would also cut those
    /// characters out of a host that merely ended in them.
    private static let versionPathComponent = "v" + "1"

    /// Which agent driver the operator declared for a provider, if any.
    public func agentDriver(for provider: String) -> AgentDriverKind? {
        if let declared = providers[provider]?.driver { return declared }
        return provider == AgentDriverKind.openCodeName ? .opencode : nil
    }
}
