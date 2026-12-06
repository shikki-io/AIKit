import AIKit
import CoreKit
import Foundation

/// Mock runtime engine for testing.
public final class MockRuntimeEngine: RuntimeEngine, Sendable {
    private struct Memory: Sendable {
        var loaded: [ModelIdentifier] = []
        var failure: (any Error)?
    }

    public let id: String
    public let displayName: String
    public let supportedFormats: [ModelFormat]
    public let isAvailable: Bool
    private let memory = LockedState(Memory())

    /// When set, loading and unloading throw it.
    public var shouldThrow: (any Error)? {
        get { memory.withLock { $0.failure } }
        set { memory.withLock { $0.failure = newValue } }
    }

    public init(
        id: String = "mock-engine",
        displayName: String = "Mock Engine",
        supportedFormats: [ModelFormat] = [.gguf],
        isAvailable: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.supportedFormats = supportedFormats
        self.isAvailable = isAvailable
    }

    public func loadModel(_ descriptor: ModelDescriptor) async throws -> any AIProvider {
        if let error = shouldThrow { throw error }
        memory.withLock { $0.loaded.append(descriptor.id) }
        return MockAIProvider(
            id: descriptor.id.description,
            displayName: descriptor.name,
            capabilities: descriptor.capabilities
        )
    }

    public func unloadModel(_ id: ModelIdentifier) async throws {
        if let error = shouldThrow { throw error }
        memory.withLock { $0.loaded.removeAll { $0 == id } }
    }

    public func loadedModels() -> [ModelIdentifier] {
        memory.withLock { $0.loaded }
    }
}
