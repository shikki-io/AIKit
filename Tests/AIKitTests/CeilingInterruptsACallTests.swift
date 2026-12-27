import Foundation
import Testing
@testable import AIKit

/// The ceiling must bound EACH provider call, not merely the gaps between them.
///
/// W45 checked the deadline only between providers, so a provider that never
/// answers was never interrupted — the caller waited forever. shikki's
/// `PickupLocalBudgetTests` exists to prove a silent local model hits its 240 s
/// first-answer budget, and that suite hung for 28 minutes because of it.
@Suite("the ceiling interrupts a call in flight, not just the walk")
struct CeilingInterruptsACallTests {

    /// Answers only after `delay` — a model that has gone quiet.
    private struct SilentProvider: AIProvider {
        let id: String
        let delay: Duration
        var displayName: String { id }
        var capabilities: AICapabilities { .textGeneration }
        var status: AIProviderStatus { get async { .ready } }

        func complete(request: AIRequest) async throws -> AIResponse {
            try await Task.sleep(for: delay)
            return AIResponse(
                content: "eventually", model: "m",
                tokensUsed: TokenUsage(prompt: 0, completion: 0),
                latencyMs: 0, providerID: id)
        }
    }

    private func request() -> AIRequest {
        AIRequest(messages: [AIMessage(role: .user, content: "hi")])
    }

    @Test("a provider that never answers does not outlive the ceiling")
    func silentProviderIsInterrupted() async throws {
        let router = ProviderRouter(providers: [])
        let silent = SilentProvider(id: "quiet", delay: .seconds(60))
        let started = ContinuousClock.now

        await #expect(throws: (any Error).self) {
            _ = try await router.routeWithFallback(
                request: request(), providers: [silent], backends: [:], timeout: 0.2)
        }

        let elapsed = ContinuousClock.now - started
        #expect(
            elapsed < .seconds(5),
            "the 0.2 s ceiling must END the call, not wait out the provider's 60 s")
    }

    @Test("the ceiling still lets a prompt provider answer")
    func promptProviderStillAnswers() async throws {
        let router = ProviderRouter(providers: [])
        let quick = SilentProvider(id: "quick", delay: .milliseconds(1))
        let response = try await router.routeWithFallback(
            request: request(), providers: [quick], backends: [:], timeout: 5)
        #expect(response.content == "eventually", "a bound is not a refusal")
    }

    @Test("a caller's own clock drives the ceiling, not the wall clock")
    func callerSuppliedCeilingIsHonoured() async throws {
        let router = ProviderRouter(providers: [])
        let silent = SilentProvider(id: "quiet", delay: .seconds(60))
        let started = ContinuousClock.now

        // shikki's budget runs on its OWN clock (a ManualClock in tests), so the
        // ceiling cannot be hardwired to ContinuousClock.
        await #expect(throws: (any Error).self) {
            _ = try await router.routeWithFallback(
                request: request(), providers: [silent], backends: [:], timeout: 600,
                ceiling: { try await Task.sleep(for: .milliseconds(100)) })
        }
        #expect(ContinuousClock.now - started < .seconds(5), "the caller's signal ended it")
    }
}
