import Foundation

// MARK: - WarmUpOnce

/// Runs a warm-up at most once, so concurrent first calls queue instead of racing the host with the
/// same load request.
actor WarmUpOnce {
    private var finished = false
    private var inFlight: Task<Void, Error>?

    /// Runs `body` on the first call and awaits that same run on every other.
    func run(_ body: @Sendable @escaping () async throws -> Void) async throws {
        if finished { return }
        if let inFlight {
            try await inFlight.value
            return
        }
        let task = Task { try await body() }
        inFlight = task
        defer { inFlight = nil }
        try await task.value
        finished = true
    }
}

// MARK: - WarmingProvider

/// Any provider, with its model made resident before the first answer; `status`
/// stays synchronous and cheap, and a provider never asked loads nothing.
public struct WarmingProvider: AIProvider {
    private let wrapped: any AIProvider
    private let gate: WarmUpOnce
    private let warmUp: @Sendable () async throws -> Void

    /// - Parameter wrapped: answers once its model is resident.
    /// - Parameter warmUp: makes the model resident, time-to-live included.
    public init(
        wrapping wrapped: any AIProvider,
        warmUp: @Sendable @escaping () async throws -> Void
    ) {
        self.wrapped = wrapped
        self.gate = WarmUpOnce()
        self.warmUp = warmUp
    }

    public var id: String { wrapped.id }
    public var displayName: String { wrapped.displayName }
    public var capabilities: AICapabilities { wrapped.capabilities }
    public var status: AIProviderStatus { get async { await wrapped.status } }

    @concurrent
    public func complete(request: AIRequest) async throws -> AIResponse {
        await warmQuietly()
        return try await wrapped.complete(request: request)
    }

    @concurrent
    public func stream(request: AIRequest) async throws -> AsyncThrowingStream<AIChunk, Error> {
        await warmQuietly()
        return try await wrapped.stream(request: request)
    }

    /// Forwards an explicit warm-up to the wrapped provider, gate and all bypassed,
    /// so an asking caller gets the host's own answer including its refusal.
    ///
    /// - Parameters:
    ///   - model: The model to make resident.
    ///   - ttl: How long the host should hold it; `nil` leaves the host's default.
    /// - Throws: Whatever the wrapped provider throws, unchanged.
    public func warmUp(model: String, ttl: Duration?) async throws {
        try await wrapped.warmUp(model: model, ttl: ttl)
    }

    /// Warms, and lets the request proceed when warming failed.
    private func warmQuietly() async {
        try? await gate.run(warmUp)
    }
}
