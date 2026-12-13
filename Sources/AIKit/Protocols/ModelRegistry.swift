/// Discovers, downloads, and manages AI models.
///
/// Every requirement here is `@concurrent` (BR-62-03), and not as a blanket:
/// each one either calls a registry over the network and decodes its answer, or
/// moves bytes on disk. None of that may land on a caller's actor, which under
/// `NonisolatedNonsendingByDefault` is what a plain `nonisolated` async
/// requirement would do — a settings screen awaiting ``download(id:onProgress:)``
/// would otherwise copy gigabytes on the main actor.
public protocol ModelRegistry: Sendable {
    /// List all known models (local + available for download).
    @concurrent
    func listModels(filter: ModelFilter?) async throws -> [ModelDescriptor]
    /// Get a specific model by ID.
    @concurrent
    func getModel(id: ModelIdentifier) async throws -> ModelDescriptor
    /// Download a model to local storage.
    @concurrent
    func download(id: ModelIdentifier, onProgress: @Sendable @escaping (Double) -> Void) async throws
    /// Delete a local model.
    @concurrent
    func deleteLocal(id: ModelIdentifier) async throws
    /// Search model registries (e.g. HuggingFace).
    @concurrent
    func search(query: String, format: ModelFormat?) async throws -> [ModelDescriptor]
}
