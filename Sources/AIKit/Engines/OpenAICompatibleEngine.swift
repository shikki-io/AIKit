import CoreKit
import Foundation
import NetKit

/// Discovers what an OpenAI-compatible server serves, and builds a provider per model.
final class OpenAICompatibleEngine: RuntimeEngine, Sendable {
    let id: String
    let displayName: String
    let supportedFormats: [ModelFormat]

    /// The server root. Validated, never defaulted (BR-AIL-18).
    let address: AIServerAddress
    private let apiKey: String?
    /// The ONE transport: discovery sends on it, and so does every provider this engine builds.
    private let transport: any AIHTTPTransport
    private let loaded = LockedState<[ModelIdentifier]>([])

    /// - Throws: ``AIKitError/invalidServerAddress(value:reason:)`` when
    init(
        id: String = "openai-compatible",
        displayName: String = "OpenAI Compatible",
        baseURL: String,
        apiKey: String? = nil,
        supportedFormats: [ModelFormat] = [.api],
        transport: any AIHTTPTransport
    ) throws(AIKitError) {
        self.id = id
        self.displayName = displayName
        self.address = try AIServerAddress(validating: baseURL)
        self.apiKey = apiKey
        self.supportedFormats = supportedFormats
        self.transport = transport
    }

    var isAvailable: Bool { true }

    /// Discover models from `GET /v1/models`.
    func discoverModels() async throws -> [ModelDescriptor] {
        let endpoint = try OpenAIEndPoint.models(address: address, credential: apiKey)
        let response: ModelsListResponseDTO = try await transport.sendRequest(endpoint: endpoint)

        return response.data.map { model in
            let modelId = ModelIdentifier(provider: id, modelId: model.id)
            return ModelDescriptor(
                id: modelId,
                name: model.id,
                author: model.ownedBy ?? "unknown",
                description: "Model \(model.id) via \(displayName)",
                capabilities: inferCapabilities(from: model.id),
                format: .api,
                parameters: "unknown",
                sizeBytes: 0,
                architecture: "unknown",
                domain: inferDomain(from: model.id),
                isLocal: address.reach != .remote,
                tags: []
            )
        }
    }

    func loadModel(_ descriptor: ModelDescriptor) async throws -> any AIProvider {
        let entry = AIProviderEntry(
            id: "\(id)/\(descriptor.id.modelId)",
            family: .openAIChat,
            address: address,
            model: descriptor.id.modelId
        )
        let provider = HTTPAIProvider(
            entry: entry,
            codec: OpenAIChatCodec(),
            network: transport,
            credential: apiKey,
            displayName: "\(displayName) — \(descriptor.name)",
            capabilities: descriptor.capabilities
        )
        loaded.withLock { if !$0.contains(descriptor.id) { $0.append(descriptor.id) } }
        return provider
    }

    func unloadModel(_ id: ModelIdentifier) async throws {
        loaded.withLock { $0.removeAll { $0 == id } }
    }

    func loadedModels() -> [ModelIdentifier] {
        loaded.withLock { $0 }
    }

    // MARK: - Heuristics

    private func inferCapabilities(from modelId: String) -> AICapabilities {
        let lower = modelId.lowercased()
        var caps: AICapabilities = .textGeneration

        if lower.contains("vision") || lower.contains("llava") {
            caps.insert(.vision)
        }
        if lower.contains("embed") {
            caps = .embedding
        }
        if lower.contains("tool") || lower.contains("function") || lower.contains("gpt") {
            caps.insert(.toolUse)
        }
        return caps
    }

    private func inferDomain(from modelId: String) -> ModelDomain {
        let lower = modelId.lowercased()
        if lower.contains("embed") { return .embedding }
        if lower.contains("whisper") || lower.contains("tts") { return .voice }
        if lower.contains("vision") || lower.contains("llava") { return .vision }
        return .llm
    }
}
