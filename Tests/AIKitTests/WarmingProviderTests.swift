import Foundation
import Testing

@testable import AIKit

/// W40 of spec ai-layer-aikit-core-2026-10-31, BR-AIL-24 and BR-AIL-25.
@Suite("A provider is warmed behind the facade (W40)")
struct WarmingProviderTests {

    private actor Counter {
        private(set) var count = 0
        private(set) var failUntil = 0
        func bump() { count += 1 }
        func setFailUntil(_ n: Int) { failUntil = n }
        func bumpAndMaybeFail() throws {
            count += 1
            if count <= failUntil { throw AIKitError.requestFailed("host not up yet") }
        }
    }

    private struct StubProvider: AIProvider {
        let id = "stub"
        let displayName = "Stub"
        let capabilities: AICapabilities = [.textGeneration, .streamingOutput]
        var status: AIProviderStatus { get async { .ready } }
        let answers: Counter

        func complete(request: AIRequest) async throws -> AIResponse {
            await answers.bump()
            return AIResponse(
                content: "answered", model: "stub",
                tokensUsed: TokenUsage(prompt: nil, completion: nil), latencyMs: 0,
                providerID: "stub")
        }
    }

    private func request() -> AIRequest {
        AIRequest(messages: [AIMessage(role: .user, content: "go")])
    }

    @Test("T-AIL-58: construction warms nothing; the first answer warms once")
    func warmsOnFirstUseOnly() async throws {
        let warms = Counter()
        let sut = WarmingProvider(wrapping: StubProvider(answers: Counter())) {
            await warms.bump()
        }
        #expect(await warms.count == 0, "building a provider must not load a model")

        _ = try await sut.complete(request: request())
        _ = try await sut.complete(request: request())

        #expect(await warms.count == 1, "the second answer must not warm again")
    }

    @Test("T-AIL-59: concurrent first calls queue on one warm-up instead of racing the host")
    func concurrentFirstCallsWarmOnce() async throws {
        let warms = Counter()
        let sut = WarmingProvider(wrapping: StubProvider(answers: Counter())) {
            // WHY: a suspension point is what lets a second caller arrive mid-warm-up,
            // which is the race this gate exists to remove.
            await Task.yield()
            await warms.bump()
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { _ = try await sut.complete(request: self.request()) }
            }
            try await group.waitForAll()
        }

        #expect(await warms.count == 1)
    }

    @Test("T-AIL-60: a failed warm-up still answers, and the next call retries")
    func failedWarmUpDoesNotBlockTheAnswer() async throws {
        let warms = Counter()
        await warms.setFailUntil(1)
        let answers = Counter()
        let sut = WarmingProvider(wrapping: StubProvider(answers: answers)) {
            try await warms.bumpAndMaybeFail()
        }

        let first = try await sut.complete(request: request())
        #expect(first.content == "answered", "a cold host may still answer, slowly")

        _ = try await sut.complete(request: request())
        #expect(await warms.count == 2, "a failed warm-up is not remembered as done")
        #expect(await answers.count == 2)
    }

    @Test("T-AIL-61: the caller cannot tell it holds a wrapped provider")
    func forwardsIdentityAndCapabilities() async throws {
        let inner = StubProvider(answers: Counter())
        let sut = WarmingProvider(wrapping: inner) {}

        #expect(sut.id == inner.id)
        #expect(sut.displayName == inner.displayName)
        #expect(sut.capabilities == inner.capabilities)
        #expect(await sut.status == .ready)
    }
}
