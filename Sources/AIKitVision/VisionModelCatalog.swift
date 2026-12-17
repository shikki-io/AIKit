import AIKit

/// Why a name did not give a vision model.
public enum VisionModelCatalogError: Error, Equatable, Sendable {
    case notAVisionModel(name: String, capabilities: [String])
}

/// The `vision-embedding` models of an `AIModelRegistry`: a filter over the one registry, never a second one.
public struct VisionModelCatalog: Sendable, Equatable {

    public let registry: AIModelRegistry

    public init(registry: AIModelRegistry) {
        self.registry = registry
    }

    public var models: [AIModelDeclaration] {
        registry.models(providing: .visionEmbedding)
    }

    /// The declaration for an id or alias, refusing a model that is not a vision-embedding one.
    public func model(named nameOrAlias: String) throws -> AIModelDeclaration {
        let declaration = try registry.resolve(nameOrAlias)
        guard declaration.declares(.visionEmbedding) else {
            throw VisionModelCatalogError.notAVisionModel(
                name: nameOrAlias, capabilities: declaration.capabilities.map(\.rawValue).sorted())
        }
        return declaration
    }
}
