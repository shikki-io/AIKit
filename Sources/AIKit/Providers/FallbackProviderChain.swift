import Foundation
import Logging

// MARK: - FallbackProviderChain

/// Wraps multiple ``AgentProviding`` implementations in priority order.
struct FallbackProviderChain: AgentProviding, Sendable {
    private let providers: [any AgentProviding]
    private let logger: Logger
    /// Caller-supplied rule for error types this package does not know about.
    /// Consulted after the built-in LMStudio / URLError rules.
    private let extraFallbackEligible: @Sendable (any Error) -> Bool
    /// Reads monotonic time. Injected so a test can spend the chain's budget
    /// without spending real seconds, and so a loaded machine cannot turn a
    /// budget assertion into a failure.
    private let now: @Sendable () -> ContinuousClock.Instant

    /// What this chain is called. A chain is itself a backend, so a chain
    /// nested in a chain names itself in the outer one's attempt list.
    let id: String

    // MARK: - Init

    init(
        providers: [any AgentProviding],
        id: String = "fallback-chain",
        logger: Logger = Logger(label: "aikit.fallback-chain"),
        extraFallbackEligible: @escaping @Sendable (any Error) -> Bool = { _ in false },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.providers = providers
        self.id = id
        self.logger = logger
        self.extraFallbackEligible = extraFallbackEligible
        self.now = now
    }

    /// Asks each provider in turn, within one shared deadline.
    func run(prompt: String, timeout: TimeInterval) async throws -> String {
        guard !providers.isEmpty else {
            throw AIKitError.allProvidersFailed([])
        }

        let deadline = now().advanced(by: .seconds(timeout))
        var attempts: [AIProviderAttempt] = []

        for (index, provider) in providers.enumerated() {
            try Task.checkCancellation()

            let remaining = now().duration(to: deadline)
            guard remaining > .zero else {
                attempts.append(
                    AIProviderAttempt(
                        providerID: provider.id,
                        cause: "not asked: the chain's \(Int(timeout))s budget was already spent"
                    )
                )
                break
            }

            do {
                logger.info(
                    "Trying provider \(index + 1)/\(providers.count)",
                    metadata: [
                        "provider": "\(provider.id)",
                        "remaining": "\(remaining.timeIntervalValue)s",
                    ])
                return try await provider.run(prompt: prompt, timeout: remaining.timeIntervalValue)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                attempts.append(AIProviderAttempt(providerID: provider.id, error: error))
                guard isFallbackEligible(error) else {
                    logger.error(
                        "Provider \(provider.id) failed (non-recoverable)",
                        metadata: ["error": "\(error)"]
                    )
                    if attempts.count == 1 {
                        throw error
                    }
                    throw AIKitError.allProvidersFailed(attempts)
                }
                logger.warning(
                    "Provider \(provider.id) failed (fallback-eligible), trying next",
                    metadata: ["error": "\(error)"]
                )
            }
        }

        throw AIKitError.allProvidersFailed(attempts)
    }

    // MARK: - Fallback Eligibility

    /// Determines whether an error should trigger fallback to the next provider.
    static func isFallbackEligible(_ error: any Error) -> Bool {
        FallbackEligibility.allows(error)
    }

    /// Instance check: the built-in rules, then the caller's own.
    func isFallbackEligible(_ error: any Error) -> Bool {
        Self.isFallbackEligible(error) || extraFallbackEligible(error)
    }
}
