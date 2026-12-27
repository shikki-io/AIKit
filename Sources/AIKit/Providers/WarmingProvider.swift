import Foundation

// MARK: - WarmUpOnce

/// Runs a warm-up at most once, so concurrent first calls queue instead of
/// racing the host with the same load request.
///
/// Internal: callers reach this through ``WarmingProvider`` and never build one.
actor WarmUpOnce {
    private var finished = false
    private var inFlight: Task<Void, Error>?

    /// Runs `body` on the first call and awaits that same run on every other.
    ///
    /// A failed warm-up is NOT remembered as finished: the next call tries
    /// again, because a host that was starting up a moment ago may be ready now,
    /// and a provider permanently poisoned by one early failure would be worse
    /// than a cold call.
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

/// Any provider, with its model made resident before the first answer.
///
/// BR-AIL-24 and BR-AIL-25, W40 of spec ai-layer-aikit-core-2026-10-31.
///
/// WHY A DECORATOR AND NOT A WARM-UP CALL AT EACH SITE. A caller holds
/// `any AIProvider` and asks; making every one of them remember to warm first
/// is the branch BR-AIL-24 forbids, and it only takes one site forgetting for a
/// cold host to surface as a timeout nobody can place. Wrapping reaches every
/// caller of a provider at the point the provider is built, which is one place.
///
/// WHY IT IS NOT CALLED `Local`. Needing to be loaded is not the same as running
/// locally: a remote host that unloads an idle model needs exactly this, and a
/// local provider holding its weights in-process needs none of it. The caller
/// never learns which it has (BR-AIL-24) — it holds `any AIProvider` either way.
///
/// WHY WARM-UP RUNS ON FIRST USE, NOT AT CONSTRUCTION. Building a provider is
/// synchronous and must stay cheap, and a provider that is built and never asked
/// anything must not load a model it will not use.
public struct WarmingProvider: AIProvider {
    private let wrapped: any AIProvider
    private let gate: WarmUpOnce
    private let warmUp: @Sendable () async throws -> Void

    /// - Parameters:
    ///   - wrapped: the provider that answers once its model is resident.
    ///   - warmUp: makes the model resident. For an LM Studio host this is
    ///     ``LMStudioProvider/load(model:contextLength:ttl:)``, which already
    ///     carries the time-to-live, so no second notion of residency is needed.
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

    /// Forwards an explicit warm-up to the wrapped provider.
    ///
    /// WHY FORWARD RATHER THAN RUN THE GATE: this type's own gate exists to warm
    /// ONCE, lazily, before the first call. A caller reaching for `warmUp`
    /// directly is asking the host for something specific — a named model, a
    /// chosen ttl — and is entitled to the host's answer, including its refusal.
    public func warmUp(model: String, ttl: Duration?) async throws {
        try await wrapped.warmUp(model: model, ttl: ttl)
    }

    /// Warms, and lets the request proceed when warming failed.
    ///
    /// A refused or unreachable load is not itself an answer failure: the host
    /// may still serve a cold request, slowly. Turning a warm-up error into a
    /// thrown call would REMOVE answers that work today, so the real error — the
    /// one from the call that follows — is the one the caller sees.
    private func warmQuietly() async {
        try? await gate.run(warmUp)
    }
}
