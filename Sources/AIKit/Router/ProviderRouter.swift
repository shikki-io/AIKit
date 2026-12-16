/// Routes AI requests to the best available provider.
public struct ProviderRouter: Sendable {
    private let providers: [any AIProvider]
    private let performanceStore: PerformanceStore?

    public init(
        providers: [any AIProvider],
        performanceStore: PerformanceStore? = nil
    ) {
        self.providers = providers
        self.performanceStore = performanceStore
    }

    /// Select best provider for the given capabilities.
    /// Returns the first provider whose capabilities are a superset of the requested ones.
    public func route(capabilities: AICapabilities) async -> (any AIProvider)? {
        for provider in providers where provider.capabilities.contains(capabilities) {
            let status = await provider.status
            if case .ready = status {
                return provider
            }
        }
        return nil
    }

    /// Pick the best provider based on historical performance data.
    /// Falls back to capability-based routing if no performance data exists.
    ///
    /// Synthesis preference (G7 / local-first profile):
    /// When the request requires `.synthesis`, ready MLX providers (id prefix "mlx/")
    /// are tried first — this routes Synthesizer traffic to the local MLX LLM
    /// before falling back to cloud providers.
    public func routeSmart(
        request: AIRequest,
        context: UsageContext,
        providers candidateProviders: [any AIProvider]? = nil
    ) async -> (any AIProvider)? {
        let candidates = candidateProviders ?? providers

        // Synthesis fast-path: if the model is an MLX LLM provider and is ready,
        // prefer it unconditionally — local-first, zero cost.
        if request.model?.provider == "mlx" {
            for provider in candidates where provider.id.hasPrefix("mlx/") {
                if provider.capabilities.contains(.synthesis) {
                    let status = await provider.status
                    if case .ready = status {
                        return provider
                    }
                }
            }
        }

        guard let store = performanceStore else {
            // No performance data — fall back to first ready provider.
            return await firstReady(from: candidates)
        }

        // Check if there's a best model for this context.
        if let bestModelId = store.bestModel(for: context) {
            // Find the provider that matches the best model.
            for provider in candidates {
                if provider.id.contains(bestModelId.modelId) || provider.id == bestModelId.description {
                    let status = await provider.status
                    if case .ready = status {
                        return provider
                    }
                }
            }
        }

        // No performance match — return first ready provider.
        return await firstReady(from: candidates)
    }

    private func firstReady(from candidates: [any AIProvider]) async -> (any AIProvider)? {
        for provider in candidates {
            let status = await provider.status
            if case .ready = status {
                return provider
            }
        }
        return nil
    }

    /// Try providers in order until one succeeds, keeping every failure.
    public func routeWithFallback(
        request: AIRequest,
        providers fallbackProviders: [any AIProvider]
    ) async throws -> AIResponse {
        var attempts: [AIProviderAttempt] = []

        for provider in fallbackProviders {
            try Task.checkCancellation()

            do {
                return try await provider.complete(request: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                attempts.append(AIProviderAttempt(providerID: provider.id, error: error))

                guard FallbackEligibility.allows(error) else {
                    if attempts.count == 1 {
                        throw error
                    }
                    throw AIKitError.allProvidersFailed(attempts)
                }
            }
        }

        throw AIKitError.allProvidersFailed(attempts)
    }

    /// Try THIS router's own providers in order until one succeeds.
    public func routeWithFallback(request: AIRequest) async throws -> AIResponse {
        try await routeWithFallback(request: request, providers: providers)
    }

    /// The providers this router holds, in the order it will try them.
    public var orderedProviders: [any AIProvider] { providers }

    /// The providers that qualify for this request under this policy, in the order to ask them — and every provider
    /// that does not, with its reason.
    public func candidates(
        for request: AIRequest,
        policy: AIRoutingPolicy,
        providers candidateProviders: [any AIProvider]? = nil
    ) async -> AIRoutingPlan {
        let pool = candidateProviders ?? providers
        let required = policy.requiredCapabilities(for: request)

        var kept: [any AIProvider] = []
        var rejected: [AIProviderRejection] = []

        for provider in pool {
            guard provider.capabilities.contains(required) else {
                rejected.append(
                    AIProviderRejection(
                        providerID: provider.id,
                        rejection: .missingCapabilities(
                            required: required, offered: provider.capabilities
                        )
                    ))
                continue
            }

            if let deviceRejection = policy.deviceRejection(forProviderID: provider.id) {
                rejected.append(
                    AIProviderRejection(providerID: provider.id, rejection: deviceRejection))
                continue
            }

            let status = await provider.status
            guard case .ready = status else {
                rejected.append(
                    AIProviderRejection(providerID: provider.id, rejection: .notReady(status)))
                continue
            }

            kept.append(provider)
        }

        return AIRoutingPlan(selected: Self.ranked(kept, by: policy), rejected: rejected)
    }

    /// `providers` reordered by the policy's topic ranking, stably.
    private static func ranked(
        _ providers: [any AIProvider], by policy: AIRoutingPolicy
    ) -> [any AIProvider] {
        guard policy.ranksByTopic else { return providers }
        return providers.enumerated()
            .sorted { left, right in
                let leftRank = policy.rank(ofProviderID: left.element.id) ?? Int.max
                let rightRank = policy.rank(ofProviderID: right.element.id) ?? Int.max
                if leftRank != rightRank { return leftRank < rightRank }
                return left.offset < right.offset
            }
            .map(\.element)
    }

    /// Asks EVERY provider the same request at once, and returns what each one said.
    public func fanOut(
        _ request: AIRequest,
        to fanOutProviders: [any AIProvider],
        deadline: ContinuousClock.Instant
    ) async throws -> [AIProviderOutcome] {
        try await fanOut(request, to: fanOutProviders, deadline: deadline, clock: ContinuousClock())
    }

    /// ``fanOut(_:to:deadline:)`` measured on the given clock.
    func fanOut<C: Clock>(
        _ request: AIRequest,
        to fanOutProviders: [any AIProvider],
        deadline: C.Instant,
        clock: C
    ) async throws -> [AIProviderOutcome] where C.Duration == Duration, C.Instant: Sendable {
        guard !fanOutProviders.isEmpty else { return [] }
        try Task.checkCancellation()

        let model = request.model?.description
        let budget = clock.now.duration(to: deadline)

        guard budget > .zero else {
            return fanOutProviders.map { provider in
                AIProviderOutcome(
                    providerID: provider.id,
                    model: model,
                    latency: .zero,
                    verdict: .timedOut(budget: .zero)
                )
            }
        }

        return try await withThrowingTaskGroup(of: (Int, AIProviderOutcome).self) { group in
            for (index, provider) in fanOutProviders.enumerated() {
                group.addTask {
                    (
                        index,
                        try await Self.ask(
                            provider,
                            request: request,
                            deadline: deadline,
                            clock: clock,
                            budget: budget
                        )
                    )
                }
            }

            var outcomes = [AIProviderOutcome?](repeating: nil, count: fanOutProviders.count)
            for try await (index, outcome) in group {
                outcomes[index] = outcome
            }
            return outcomes.compactMap { $0 }
        }
    }

    /// ``fanOut(_:to:deadline:)`` with the deadline stated as a budget from now.
    public func fanOut(
        _ request: AIRequest,
        to fanOutProviders: [any AIProvider],
        within budget: Duration
    ) async throws -> [AIProviderOutcome] {
        try await fanOut(
            request,
            to: fanOutProviders,
            deadline: ContinuousClock.now.advanced(by: budget)
        )
    }

    /// One branch: ask this provider, racing its answer against the shared deadline.
    private static func ask<C: Clock>(
        _ provider: any AIProvider,
        request: AIRequest,
        deadline: C.Instant,
        clock: C,
        budget: Duration
    ) async throws -> AIProviderOutcome where C.Duration == Duration, C.Instant: Sendable {
        let requestedModel = request.model?.description
        let started = clock.now

        func outcome(_ verdict: AIProviderOutcome.Verdict, model: String?) -> AIProviderOutcome {
            AIProviderOutcome(
                providerID: provider.id,
                model: model,
                latency: started.duration(to: clock.now),
                verdict: verdict
            )
        }

        let first = await withTaskGroup(of: Result<AIResponse?, any Error>.self) { race in
            race.addTask {
                do {
                    return .success(try await provider.complete(request: request))
                } catch {
                    return .failure(error)
                }
            }
            race.addTask {
                do {
                    try await Task.sleep(until: deadline, clock: clock)
                    return .success(nil)
                } catch {
                    return .failure(error)
                }
            }
            let first = await race.next() ?? .success(nil)
            race.cancelAll()
            return first
        }

        do {
            guard let answered = try first.get() else {
                return outcome(.timedOut(budget: budget), model: requestedModel)
            }
            return outcome(.answered(answered), model: answered.model)
        } catch where Task.isCancelled {
            throw CancellationError()
        } catch {
            return outcome(
                .failed(
                    cause: AIProviderAttempt.describe(error),
                    error: error as? AIKitError
                ),
                model: requestedModel
            )
        }
    }
}

/// User preferences for provider selection.
public struct ProviderPreferences: Sendable, Codable, Equatable {
    /// Prefer local models over API.
    public var preferLocal: Bool
    /// Maximum acceptable latency (ms). 0 = no limit.
    public var maxLatencyMs: Int
    /// Budget: max cost per request (USD). 0 = free only.
    public var maxCostPerRequest: Double
    /// Required capabilities.
    public var requiredCapabilities: AICapabilities

    public init(
        preferLocal: Bool = true,
        maxLatencyMs: Int = 0,
        maxCostPerRequest: Double = 0,
        requiredCapabilities: AICapabilities = []
    ) {
        self.preferLocal = preferLocal
        self.maxLatencyMs = maxLatencyMs
        self.maxCostPerRequest = maxCostPerRequest
        self.requiredCapabilities = requiredCapabilities
    }
}
