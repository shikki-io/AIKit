import Foundation

/// Uniquely identifies a model across providers.
public struct ModelIdentifier: Sendable, Codable, Hashable {
    /// Provider key, e.g. "lmstudio", "ollama", a ``ModelHub``, "openai".
    public var provider: String
    /// Model ID within the provider, exactly as the operator declared it.
    public var modelId: String

    public init(provider: String, modelId: String) {
        self.provider = provider
        self.modelId = modelId
    }
}

extension ModelIdentifier: CustomStringConvertible {
    public var description: String {
        "\(provider)/\(modelId)"
    }
}
