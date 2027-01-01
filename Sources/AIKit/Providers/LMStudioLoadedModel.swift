import Foundation

// MARK: - LMStudioModels

/// The one public way to ask an LM Studio host what it currently has loaded.
///
/// LM Studio's OpenAI-compatible `GET /v1/models` lists what the host COULD
/// serve. Only its native `GET /api/v1/models` says which of those is actually
/// resident, through `is_loaded`. Callers that need the difference reached for
/// `URLSession` and decoded that route themselves; this is the query they were
/// re-implementing.
public enum LMStudioModels {
    /// Model types that can serve a chat turn, as the host spells them.
    ///
    /// An embedding model is loaded the same way and reported the same way, so
    /// the type is what separates a chat model from one that cannot answer.
    private static let chatModelTypes: Set<String> = ["llm", "vlm"]

    /// The chat model an LM Studio host currently has loaded.
    ///
    /// - Parameters:
    ///   - host: the host's base address, e.g. `http://localhost:1234`.
    ///   - requestTimeout: how long the query may take.
    /// - Returns: the loaded `llm` or `vlm` model, or `nil` when the host has
    ///   none loaded — which is a fact about the host, not a failure.
    /// - Throws: ``AIKitError`` when the host cannot be reached, refuses the
    ///   request, or answers with something this package cannot read.
    public static func loadedChatModel(
        on host: String,
        requestTimeout: TimeInterval = AIProviderEntry.defaultRequestTimeout
    ) async throws(AIKitError) -> ModelIdentifier? {
        try await loadedChatModel(on: host, requestTimeout: requestTimeout) { timeout in
            URLSessionHTTPTransport(timeout: timeout)
        }
    }

    /// The same query against a supplied transport.
    ///
    /// - Parameters:
    ///   - host: the host's base address.
    ///   - requestTimeout: how long the query may take.
    ///   - transport: builds the transport the query speaks through.
    /// - Returns: the loaded `llm` or `vlm` model, or `nil`.
    /// - Throws: ``AIKitError``.
    static func loadedChatModel(
        on host: String,
        requestTimeout: TimeInterval = AIProviderEntry.defaultRequestTimeout,
        transport: @escaping @Sendable (TimeInterval) -> any AIHTTPTransport
    ) async throws(AIKitError) -> ModelIdentifier? {
        let provider = try LMStudioProvider(
            baseURL: host,
            model: "",
            requestTimeout: requestTimeout,
            transport: transport
        )

        let hosted: [LMStudioHostedModel]
        do {
            hosted = try await provider.hostedModels()
        } catch let error as AIKitError {
            throw error
        } catch {
            throw AIKitError.requestFailed(
                "LM Studio at \(host) could not be asked which model is loaded: \(error)"
            )
        }

        guard let loaded = hosted.first(where: isLoadedChatModel) else { return nil }
        return ModelIdentifier(provider: provider.id, modelId: loaded.id)
    }

    /// Whether one hosted entry is a chat model the host has resident.
    ///
    /// - Parameter model: one entry of the host's native model list.
    /// - Returns: true when it is loaded and can serve a chat turn.
    private static func isLoadedChatModel(_ model: LMStudioHostedModel) -> Bool {
        guard model.isLoaded == true, let type = model.type else { return false }
        return chatModelTypes.contains(type.lowercased())
    }
}
