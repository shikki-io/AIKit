/// Universal AI provider protocol — any model, any backend.
public protocol AIProvider: Sendable {
    /// Unique identifier for this provider instance.
    var id: String { get }
    /// Human-readable name.
    var displayName: String { get }
    /// What this provider can do.
    var capabilities: AICapabilities { get }
    /// Current provider status.
    var status: AIProviderStatus { get async }

    /// Send a completion request and get a full response.
    @concurrent
    func complete(request: AIRequest) async throws -> AIResponse

    /// Stream a completion request as chunks.
    @concurrent
    func stream(request: AIRequest) async throws -> AsyncThrowingStream<AIChunk, Error>

    /// Ask the host to hold `model` resident, so the next request does not pay the load.
    @concurrent
    func warmUp(model: String, ttl: Duration?) async throws
}

/// Default streaming implementation that wraps complete() for providers that declare
/// ``AICapabilities/streamingOutput`` without implementing a native stream.
extension AIProvider {
    @concurrent
    public func stream(request: AIRequest) async throws -> AsyncThrowingStream<AIChunk, Error> {
        guard capabilities.contains(.streamingOutput) else {
            throw AIKitError.streamingNotSupported
        }
        let response = try await complete(request: request)
        return AsyncThrowingStream { continuation in
            continuation.yield(AIChunk(delta: response.content, isComplete: true))
            continuation.finish()
        }
    }

    /// Default: refuse. A provider that can hold a model resident declares
    /// ``AICapabilities/warmUp`` and overrides this.
    @concurrent
    public func warmUp(model: String, ttl: Duration?) async throws {
        throw AIKitError.warmUpNotSupported
    }
}
