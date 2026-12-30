import CoreKit
import Foundation

// MARK: - ProviderCatalogueRepository

/// The provider catalogue, as a port AIKit depends on and does not implement.
public protocol ProviderCatalogueRepository: RepositoryProtocol
where ID == String, ModelType == ProviderEntry {
    /// The whole catalogue as one document: the entries plus the profiles that assign them to
    /// stages.
    func document() async throws -> ProvidersConfigDocument
}

// MARK: - Resolving against the catalogue

extension ProvidersConfigDocument {
    /// The provider a dispatch stage resolves to when neither the active profile nor a named one
    /// assigns one.
    public static let defaultProviderName = "claude"

    /// The provider for a dispatch stage, **guaranteed non-empty**.
    public func resolvedStageProvider(stage: String, profileName: String? = nil) -> String {
        let name = stageProvider(stage: stage, profileName: profileName)
        if let name, !name.isEmpty { return name }
        return Self.defaultProviderName
    }

    /// HTTP base URL for a named entry, or nil when it is absent or empty.
    public func resolvedBaseURL(for providerName: String) -> String? {
        guard let url = providers[providerName]?.baseURL, !url.isEmpty else { return nil }
        return url
    }

    /// The server root of a provider: ``resolvedBaseURL(for:)`` without its `/v1`.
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

    /// The API version a provider client appends for itself, matched as a path
    /// component so a host merely ending in those characters is left whole.
    private static let versionPathComponent = "v" + "1"

    /// Which agent driver the operator declared for a provider, if any.
    public func agentDriver(for provider: String) -> AgentDriverKind? {
        if let declared = providers[provider]?.driver { return declared }
        return provider == AgentDriverKind.openCodeName ? .opencode : nil
    }
}
