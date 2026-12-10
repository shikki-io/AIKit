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
    ///
    /// `@concurrent` (BR-62-03): this is the one boundary an app crosses to
    /// reach a model, and what happens past it is a network round trip and
    /// then a SYNCHRONOUS decode — `WireCodec.response(from:context:)` is not
    /// async, so it runs on whatever executor its caller is on. Under
    /// `NonisolatedNonsendingByDefault` a plain `nonisolated` async function
    /// inherits its caller, so a `@MainActor` ViewModel awaiting this would
    /// decode the reply ON THE MAIN ACTOR. The attribute puts the hop here, at
    /// the outermost edge, so every provider beneath it is off the caller
    /// whatever its own isolation says.
    @concurrent
    func complete(request: AIRequest) async throws -> AIResponse

    /// Stream a completion request as chunks.
    ///
    /// `@concurrent` for the same reason as ``complete(request:)``, and more
    /// sharply: a stream decodes one chunk per line for the whole life of the
    /// answer, not once.
    @concurrent
    func stream(request: AIRequest) async throws -> AsyncThrowingStream<AIChunk, Error>
}

/// Default streaming implementation that wraps complete() for providers
/// that do not support native streaming.
extension AIProvider {
    @concurrent
    public func stream(request: AIRequest) async throws -> AsyncThrowingStream<AIChunk, Error> {
        let response = try await complete(request: request)
        return AsyncThrowingStream { continuation in
            continuation.yield(AIChunk(delta: response.content, isComplete: true))
            continuation.finish()
        }
    }
}
