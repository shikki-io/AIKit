import AIKitTestSupport
import Foundation
import os
import Testing

@testable import AIKit

@Suite("A backend that ran out of time is not asked twice")
struct SameBackendSuppressionTests {

    private func router() -> ProviderRouter { ProviderRouter(providers: []) }

    private func request() -> AIRequest {
        AIRequest(messages: [AIMessage(role: .user, content: "ping")])
    }

    private let lmStudio = AIProviderBackend(server: fixtureServerHostPort, model: "qwen")

    @Test("a later provider on the same server and model is never asked")
    func skipsTheSameBackend() async throws {
        let slow = MockAIProvider(id: "lmstudio", capabilities: .textGeneration)
        slow.shouldThrow = URLError(.timedOut)
        let twin = MockAIProvider(id: "lmstudio-fast", capabilities: .textGeneration)

        // `onSkip` is @Sendable, so the log cannot be a captured local var.
        let skipped = OSAllocatedUnfairLock(initialState: [String]())

        do {
            _ = try await router().routeWithFallback(
                request: request(),
                providers: [slow, twin],
                backends: ["lmstudio": lmStudio, "lmstudio-fast": lmStudio],
                onSkip: { line in skipped.withLock { $0.append(line) } }
            )
            Issue.record("expected the chain to fail")
        } catch is AIKitError {
            // expected: both providers are unusable
        }

        #expect(slow.completeCallCount == 1)
        #expect(twin.completeCallCount == 0, "the twin shares the backend that just timed out")
        let lines = skipped.withLock { $0 }
        #expect(lines.count == 1)
        #expect(lines.first?.contains("lmstudio-fast") == true)
    }

    @Test("a provider on a DIFFERENT backend is still asked")
    func doesNotSkipAnotherBackend() async throws {
        let slow = MockAIProvider(id: "lmstudio", capabilities: .textGeneration)
        slow.shouldThrow = URLError(.timedOut)
        let other = MockAIProvider(id: "mlx", capabilities: .textGeneration)

        let response = try await router().routeWithFallback(
            request: request(),
            providers: [slow, other],
            backends: [
                "lmstudio": lmStudio,
                "mlx": AIProviderBackend(server: "in-process", model: "qwen"),
            ]
        )

        #expect(response.providerID == "mlx")
        #expect(other.completeCallCount == 1)
    }

    @Test("a failure that is NOT a timeout suppresses nothing")
    func onlyTimeoutsSuppress() async throws {
        let refused = MockAIProvider(id: "lmstudio", capabilities: .textGeneration)
        refused.shouldThrow = URLError(.cannotConnectToHost)
        let twin = MockAIProvider(id: "lmstudio-fast", capabilities: .textGeneration)

        let response = try await router().routeWithFallback(
            request: request(),
            providers: [refused, twin],
            backends: ["lmstudio": lmStudio, "lmstudio-fast": lmStudio]
        )

        #expect(response.providerID == "lmstudio-fast")
        #expect(twin.completeCallCount == 1, "a refusal is not a clock running out")
    }

    @Test("a provider with no known backend is never skipped")
    func unknownBackendIsNotSharedBackend() async throws {
        let slow = MockAIProvider(id: "lmstudio", capabilities: .textGeneration)
        slow.shouldThrow = URLError(.timedOut)
        let unmapped = MockAIProvider(id: "mystery", capabilities: .textGeneration)

        let response = try await router().routeWithFallback(
            request: request(),
            providers: [slow, unmapped],
            backends: ["lmstudio": lmStudio]
        )

        #expect(response.providerID == "mystery")
    }

    @Test("the skipped provider still appears in the failure's attempts")
    func theSkipIsEvidence() async throws {
        let slow = MockAIProvider(id: "lmstudio", capabilities: .textGeneration)
        slow.shouldThrow = URLError(.timedOut)
        let twin = MockAIProvider(id: "lmstudio-fast", capabilities: .textGeneration)
        twin.shouldThrow = URLError(.timedOut)

        do {
            _ = try await router().routeWithFallback(
                request: request(),
                providers: [slow, twin],
                backends: ["lmstudio": lmStudio, "lmstudio-fast": lmStudio]
            )
            Issue.record("expected the chain to fail")
        } catch let error as AIKitError {
            guard case .allProvidersFailed(let attempts) = error else {
                Issue.record("expected allProvidersFailed, got \(error)")
                return
            }
            #expect(attempts.count == 2, "a provider that was not asked is still accounted for")
            #expect(attempts.last?.cause.contains("not asked") == true)
        }
    }

    @Test("an exhausted ceiling stops the walk between providers")
    func theCeilingBoundsTheWholeWalk() async throws {
        let slow = MockAIProvider(id: "lmstudio", capabilities: .textGeneration)
        slow.shouldThrow = URLError(.cannotConnectToHost)
        let later = MockAIProvider(id: "mlx", capabilities: .textGeneration)

        do {
            _ = try await router().routeWithFallback(
                request: request(),
                providers: [slow, later],
                backends: [:],
                timeout: 0          // already spent before the first provider returns
            )
            Issue.record("expected the walk to fail")
        } catch let error as AIKitError {
            guard case .allProvidersFailed(let attempts) = error else {
                Issue.record("expected allProvidersFailed, got \(error)")
                return
            }
            #expect(later.completeCallCount == 0, "the ceiling was spent before it was reached")
            #expect(attempts.last?.cause.contains("ceiling") == true)
        }
    }

    @Test("only transport timeouts count by default")
    func defaultTimeoutPredicate() {
        #expect(AIProviderBackend.isTimeout(URLError(.timedOut)))
        #expect(!AIProviderBackend.isTimeout(URLError(.cannotConnectToHost)))
        #expect(!AIProviderBackend.isTimeout(AIKitError.streamingNotSupported))
    }
}
