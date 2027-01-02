import CoreKit
import Foundation
import Testing

@testable import AIKit

// MARK: - FallbackProviderChainTests
//
// The chain's own rules (LMStudio connection/rate-limit errors, URLError network
// failures) plus `extraFallbackEligible`, the seam a caller uses for error types
// this package does not know — shikki passes its `SpecPipelineError` rule there.

@Suite("FallbackProviderChain — fallback eligibility and ordering")
struct FallbackProviderChainTests {

    /// A backend that answers, throws, or takes its time.
    private struct StubProvider: AgentProviding {
        let id: String
        let output: String?
        let error: (any Error)?
        /// Seconds this provider consumes before answering or throwing.
        let delay: TimeInterval
        /// Advanced by `delay` instead of sleeping, when a test supplies one.
        let clock: TestClock?
        /// Set to the `timeout` each call was handed.
        let observed: TimeoutRecorder?

        init(
            id: String = "stub",
            output: String? = nil,
            error: (any Error)? = nil,
            delay: TimeInterval = 0,
            observed: TimeoutRecorder? = nil,
            clock: TestClock? = nil
        ) {
            self.clock = clock
            self.id = id
            self.output = output
            self.error = error
            self.delay = delay
            self.observed = observed
        }

        func run(prompt: String, timeout: TimeInterval) async throws -> String {
            observed?.record(id: id, timeout: timeout)
            if delay > 0 {
                if let clock {
                    clock.advance(by: delay)
                } else {
                    try await Task.sleep(for: .seconds(delay))
                }
            }
            if let error { throw error }
            return output ?? ""
        }
    }

    /// A clock a test moves by hand.
    ///
    /// The chain's budget used to be measured against the wall, so a slow or
    /// loaded machine could spend a 5s budget on two 0.2s stubs and report
    /// that a provider was "not asked". Time now advances only when a stub
    /// says it does, which makes the budget assertions a statement about the
    /// chain rather than about the machine.
    private final class TestClock: Sendable {
        private let elapsed = LockedState<Duration>(.zero)
        private let origin = ContinuousClock.now

        /// Reads the clock, for injection as the chain's `now`.
        var now: @Sendable () -> ContinuousClock.Instant {
            { [origin, elapsed] in origin.advanced(by: elapsed.withLock { $0 }) }
        }

        /// Moves the clock forward.
        ///
        /// - Parameter seconds: how far to advance.
        func advance(by seconds: TimeInterval) {
            elapsed.withLock { $0 += .seconds(seconds) }
        }
    }

    /// What timeout each provider was handed, in call order.
    private final class TimeoutRecorder: Sendable {
        private let calls = LockedState<[(id: String, timeout: TimeInterval)]>([])

        func record(id: String, timeout: TimeInterval) {
            calls.withLock { $0.append((id, timeout)) }
        }

        var observed: [(id: String, timeout: TimeInterval)] {
            return calls.withLock { $0 }
        }
    }

    private struct UnknownError: Error {}

    @Test("a rate-limited provider falls back to the next one")
    func rateLimitedFallsBack() async throws {
        let chain = FallbackProviderChain(providers: [
            StubProvider(id: "local", error: LMStudioProvider.LMStudioError.rateLimited),
            StubProvider(id: "cloud", output: "second"),
        ])
        let result = try await chain.run(prompt: "p", timeout: 5)
        #expect(result == "second")
    }

    @Test("a network failure falls back to the next provider")
    func urlErrorFallsBack() async throws {
        let chain = FallbackProviderChain(providers: [
            StubProvider(id: "local", error: URLError(.cannotConnectToHost)),
            StubProvider(id: "cloud", output: "second"),
        ])
        let result = try await chain.run(prompt: "p", timeout: 5)
        #expect(result == "second")
    }

    @Test("an unknown error type propagates instead of falling back")
    func unknownErrorPropagates() async {
        let chain = FallbackProviderChain(providers: [
            StubProvider(id: "local", error: UnknownError()),
            StubProvider(id: "cloud", output: "second"),
        ])
        await #expect(throws: UnknownError.self) {
            try await chain.run(prompt: "p", timeout: 5)
        }
    }

    @Test("extraFallbackEligible makes a caller's own error type fall back")
    func callerRuleFallsBack() async throws {
        let chain = FallbackProviderChain(
            providers: [
                StubProvider(id: "local", error: UnknownError()),
                StubProvider(id: "cloud", output: "second"),
            ],
            extraFallbackEligible: { $0 is UnknownError }
        )
        let result = try await chain.run(prompt: "p", timeout: 5)
        #expect(result == "second")
    }

    @Test("an empty chain reports that nothing was asked")
    func emptyChainThrows() async throws {
        let chain = FallbackProviderChain(providers: [])
        do {
            _ = try await chain.run(prompt: "p", timeout: 5)
            Issue.record("Expected allProvidersFailed")
        } catch let error as AIKitError {
            guard case .allProvidersFailed(let attempts) = error else {
                Issue.record("Expected allProvidersFailed, got \(error)")
                return
            }
            #expect(attempts.isEmpty)
            #expect(error.localizedDescription.contains("No provider was tried"))
        }
    }

    @Test("the first healthy provider wins and later ones are never called")
    func firstHealthyWins() async throws {
        let chain = FallbackProviderChain(providers: [
            StubProvider(id: "local", output: "first"),
            StubProvider(id: "cloud", error: UnknownError()),
        ])
        let result = try await chain.run(prompt: "p", timeout: 5)
        #expect(result == "first")
    }

    @Test("every attempt names the provider by its settings id, not by its type")
    func attemptsCarryTheProviderID() async throws {
        let chain = FallbackProviderChain(providers: [
            StubProvider(id: "lmstudio-local", error: LMStudioProvider.LMStudioError.connectionRefused("down")),
            StubProvider(id: "lmstudio-desk", error: LMStudioProvider.LMStudioError.rateLimited),
        ])

        do {
            _ = try await chain.run(prompt: "p", timeout: 5)
            Issue.record("Expected allProvidersFailed")
        } catch let error as AIKitError {
            guard case .allProvidersFailed(let attempts) = error else {
                Issue.record("Expected allProvidersFailed, got \(error)")
                return
            }
            #expect(attempts.map(\.providerID) == ["lmstudio-local", "lmstudio-desk"])
            #expect(!attempts.contains { $0.providerID.contains("StubProvider") })
        }
    }

    @Test("a real provider's id is the id its settings entry carries")
    func aRealProviderNamesItsEntry() throws {
        let lmStudio = try LMStudioProvider(
            id: "lmstudio-desk",
            baseURL: fixtureServerRoot,
            model: "m",
            transport: MockHTTPTransport.factory()
        )
        #expect(lmStudio.id == "lmstudio-desk")

        let nested = FallbackProviderChain(providers: [], id: "local-first")
        #expect(nested.id == "local-first")

        #expect(throws: AIKitError.self) {
            try LMStudioProvider(
                entry: AIProviderEntry(
                    id: "claude-code",
                    family: .cliSubprocess,
                    address: nil,
                    model: "sonnet",
                    options: .cliSubprocess(AICLISubprocessOptions(binary: "claude"))
                ),
                transport: MockHTTPTransport.factory()
            )
        }
    }

    @Test("the timeout is the whole chain's budget, not each provider's")
    func slowProvidersShareOneDeadline() async throws {
        let recorder = TimeoutRecorder()
        let clock = TestClock()
        let chain = FallbackProviderChain(
            providers: [
                StubProvider(
                    id: "a", error: URLError(.timedOut), delay: 0.2,
                    observed: recorder, clock: clock),
                StubProvider(
                    id: "b", error: URLError(.timedOut), delay: 0.2,
                    observed: recorder, clock: clock),
                StubProvider(id: "c", output: "answer", delay: 0, observed: recorder, clock: clock),
            ],
            now: clock.now)

        let result = try await chain.run(prompt: "p", timeout: 5)
        #expect(result == "answer")

        let observed = recorder.observed
        #expect(observed.map(\.id) == ["a", "b", "c"])
        #expect(observed[0].timeout <= 5)
        #expect(observed[1].timeout < observed[0].timeout)
        #expect(observed[2].timeout < observed[1].timeout)
        #expect(observed.allSatisfy { $0.timeout <= 5 })
    }

    @Test("a chain whose budget is already spent says so and asks nobody")
    func anExhaustedBudgetAsksNobody() async throws {
        let recorder = TimeoutRecorder()
        let chain = FallbackProviderChain(providers: [
            StubProvider(id: "slow", error: URLError(.timedOut), delay: 0.3, observed: recorder),
            StubProvider(id: "never-asked", output: "unreachable", observed: recorder),
        ])

        do {
            _ = try await chain.run(prompt: "p", timeout: 0.1)
            Issue.record("Expected allProvidersFailed")
        } catch let error as AIKitError {
            guard case .allProvidersFailed(let attempts) = error else {
                Issue.record("Expected allProvidersFailed, got \(error)")
                return
            }
            #expect(attempts.map(\.providerID) == ["slow", "never-asked"])
            #expect(attempts[1].cause.contains("not asked"))
        }
        #expect(recorder.observed.map(\.id) == ["slow"], "the second provider was never run")
    }

    @Test("a cancelled task stops the chain between attempts")
    func cancellationStopsTheWalk() async throws {
        let recorder = TimeoutRecorder()
        let chain = FallbackProviderChain(providers: [
            StubProvider(id: "first", error: URLError(.timedOut), delay: 0.2, observed: recorder),
            StubProvider(id: "second", output: "late", delay: 0, observed: recorder),
        ])

        let task = Task {
            try await chain.run(prompt: "p", timeout: 30)
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(!recorder.observed.map(\.id).contains("second"))
    }
}
