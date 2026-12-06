import AIKit
import CoreKit
import Foundation

/// In-memory mock model registry for testing.
public final class MockModelRegistry: ModelRegistry, Sendable {
    private let state: LockedState<[ModelDescriptor]>

    public var models: [ModelDescriptor] {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    public init(models: [ModelDescriptor] = []) {
        self.state = LockedState(models)
    }

    public func listModels(filter: ModelFilter?) async throws -> [ModelDescriptor] {
        guard let filter else { return models }
        return models.filter { filter.matches($0) }
    }

    public func getModel(id: ModelIdentifier) async throws -> ModelDescriptor {
        guard let model = models.first(where: { $0.id == id }) else {
            throw AIKitError.modelNotFound(id)
        }
        return model
    }

    public func download(id: ModelIdentifier, onProgress: @Sendable @escaping (Double) -> Void) async throws {
        _ = try await getModel(id: id)
        onProgress(0.5)
        onProgress(1.0)
        try update(id) { $0.isLocal = true }
    }

    public func deleteLocal(id: ModelIdentifier) async throws {
        try update(id) {
            $0.isLocal = false
            $0.localPath = nil
        }
    }

    private func update(_ id: ModelIdentifier, _ change: @Sendable (inout ModelDescriptor) -> Void) throws {
        try state.withLock { models in
            guard let index = models.firstIndex(where: { $0.id == id }) else {
                throw AIKitError.modelNotFound(id)
            }
            change(&models[index])
        }
    }

    public func search(query: String, format: ModelFormat?) async throws -> [ModelDescriptor] {
        models.filter { model in
            let matchesQuery =
                model.name.localizedCaseInsensitiveContains(query)
                || model.description.localizedCaseInsensitiveContains(query)
            let matchesFormat = format == nil || model.format == format
            return matchesQuery && matchesFormat
        }
    }
}
