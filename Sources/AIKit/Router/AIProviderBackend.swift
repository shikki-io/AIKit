import Foundation

// MARK: - AIProviderBackend

/// The server and model a provider reaches.
///
/// Two providers with the same backend are the same process under two names —
/// `lmstudio` and `lmstudio-fast` can both point at one LM Studio holding one
/// model. The distinction matters only when something goes wrong: a backend
/// that just ran out of time will run out of time again, and asking it twice
/// can make the host abort the model process it was still loading.
public struct AIProviderBackend: Hashable, Sendable {
    /// The address the provider talks to.
    public let server: String
    /// The model asked of that server.
    public let model: String

    public init(server: String, model: String) {
        self.server = server
        self.model = model
    }

    /// Whether an error means "this backend ran out of time", as opposed to
    /// refusing, erroring or answering badly.
    ///
    /// Only transport-level timeouts are recognised here. A caller whose
    /// providers throw their own budget type passes its own predicate —
    /// AIKit cannot know every caller's clock.
    public static func isTimeout(_ error: any Error) -> Bool {
        if let urlError = error as? URLError {
            return urlError.code == .timedOut
        }
        return false
    }
}

// MARK: - Same-backend suppression

extension ProviderRouter {

    /// ``routeWithFallback(request:providers:)``, but a provider is not asked
    /// when an EARLIER provider on the same server and model already ran out
    /// of time.
    ///
    /// Without this, a chain of three names over one LM Studio spends three
    /// full timeouts discovering one fact. The skip is recorded as an attempt
    /// so the failure still names every provider the caller listed, and is
    /// reported through `onSkip` for an operator-facing line.
    ///
    /// - Parameters:
    ///   - backends: provider id → the server and model it reaches. A provider
    ///     absent from this map is never skipped: an unknown backend is not a
    ///     shared one.
    ///   - isTimeout: what counts as running out of time. Defaults to
    ///     transport timeouts only.
    ///   - onSkip: one line per provider that was not asked.
    ///   - timeout: a ceiling shared by the WHOLE walk. It bounds the chain
    ///     BETWEEN providers — a provider already running is not interrupted,
    ///     so the real worst case is this ceiling plus one provider's own
    ///     transport limit. Pass `nil` to let each provider's transport decide.
    public func routeWithFallback(
        request: AIRequest,
        providers fallbackProviders: [any AIProvider],
        backends: [String: AIProviderBackend],
        timeout: TimeInterval? = nil,
        ceiling: (@Sendable () async throws -> Void)? = nil,
        isTimeout: @Sendable (any Error) -> Bool = { AIProviderBackend.isTimeout($0) },
        onSkip: @Sendable (String) -> Void = { _ in }
    ) async throws -> AIResponse {
        var attempts: [AIProviderAttempt] = []
        var timedOut: [AIProviderBackend: String] = [:]
        let deadline = timeout.map { ContinuousClock.now.advanced(by: .seconds($0)) }

        for provider in fallbackProviders {
            try Task.checkCancellation()

            if let deadline, ContinuousClock.now >= deadline {
                let spent = timeout.map { Int($0) } ?? 0
                attempts.append(
                    AIProviderAttempt(
                        providerID: provider.id,
                        cause: "not asked: the walk's \(spent)s ceiling was already spent"
                    )
                )
                onSkip("skipping \(provider.id): the walk's \(spent)s ceiling was already spent")
                continue
            }

            if let backend = backends[provider.id], let culprit = timedOut[backend] {
                let cause =
                    "not asked: same server \(backend.server) and model \(backend.model) "
                    + "as \(culprit), which just ran out of time"
                attempts.append(AIProviderAttempt(providerID: provider.id, cause: cause))
                onSkip("skipping \(provider.id): \(cause)")
                continue
            }

            do {
                return try await Self.answer(
                    from: provider, request: request, timeout: timeout, ceiling: ceiling)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                attempts.append(AIProviderAttempt(providerID: provider.id, error: error))

                if isTimeout(error), let backend = backends[provider.id] {
                    timedOut[backend] = provider.id
                }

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
}

extension ProviderRouter {

    /// Thrown when the ceiling ends a call that was still running.
    public struct CeilingReached: Error, LocalizedError, Equatable {
        public let providerID: String
        public let seconds: TimeInterval?
        public var errorDescription: String? {
            let bound = seconds.map { "\(Int($0))s" } ?? "the caller's budget"
            return "\(providerID) did not answer within \(bound)"
        }
    }

    /// One provider's answer, ABANDONED if the ceiling arrives first.
    ///
    /// W45 checked the deadline only BETWEEN providers, which never interrupts a
    /// call in flight — a provider that goes quiet hung the caller forever. The
    /// race is the enforcement; the between-providers check is only an optimisation
    /// that avoids starting a call there is no time left for.
    ///
    /// `ceiling` lets a caller whose budget runs on ITS OWN clock drive the bound:
    /// The kernel's pickup budget is tested with a manual clock, so hardwiring
    /// `ContinuousClock` here makes that budget untestable and, worse, unenforced.
    static func answer(
        from provider: any AIProvider,
        request: AIRequest,
        timeout: TimeInterval?,
        ceiling: (@Sendable () async throws -> Void)?
    ) async throws -> AIResponse {
        guard timeout != nil || ceiling != nil else {
            return try await provider.complete(request: request)
        }
        let id = provider.id
        return try await withThrowingTaskGroup(of: AIResponse?.self) { group in
            group.addTask { try await provider.complete(request: request) }
            group.addTask {
                if let ceiling {
                    try await ceiling()
                } else if let timeout {
                    try await Task.sleep(for: .seconds(timeout))
                }
                return nil
            }
            defer { group.cancelAll() }
            while let finished = try await group.next() {
                if let response = finished { return response }
                throw CeilingReached(providerID: id, seconds: timeout)
            }
            throw CeilingReached(providerID: id, seconds: timeout)
        }
    }
}
