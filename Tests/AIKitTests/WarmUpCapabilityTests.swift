import Foundation
import Testing

@testable import AIKit

/// Holding a model resident is a DECLARED capability with a PUBLIC door.
@Suite("Warm-up is a declared capability with a public door")
struct WarmUpCapabilityTests {
    /// A provider that does not override `warmUp`, so the protocol extension's default is what
    /// runs. Capabilities are injected so one stub covers both sides of the gate.
    private struct PlainProvider: AIProvider {
        let id = "plain"
        let displayName = "Plain"
        let capabilities: AICapabilities
        var status: AIProviderStatus { get async { .ready } }

        func complete(request: AIRequest) async throws -> AIResponse {
            AIResponse(
                content: "answer", model: "stub",
                tokensUsed: TokenUsage(prompt: nil, completion: nil), latencyMs: 0,
                providerID: "plain")
        }
    }

    @Test("a provider that never declared warm-up refuses instead of pretending")
    func refusesWhenUndeclared() async throws {
        let sut = PlainProvider(capabilities: .textGeneration)

        await #expect(throws: AIKitError.warmUpNotSupported) {
            try await sut.warmUp(model: "any", ttl: .seconds(60))
        }
    }

    @Test("the default refuses even when the capability IS declared, so a claim needs code")
    func declaringWithoutImplementingStillRefuses() async throws {
        let sut = PlainProvider(capabilities: [.textGeneration, .warmUp])

        await #expect(throws: AIKitError.warmUpNotSupported) {
            try await sut.warmUp(model: "any", ttl: nil)
        }
    }

    @Test("an LM Studio host declares warm-up; an OpenAI-compatible one does not")
    func onlyTheHostThatCanWarmDeclaresIt() throws {
        let lmStudio = try AIProviderEntry(
            id: "lm", family: .lmStudioNative,
            address: fixtureServerRoot, model: "qwen")
        let openAI = try AIProviderEntry(
            id: "oa", family: .openAIChat,
            address: fixtureServerRoot, model: "gpt")

        #expect(try HTTPAIProvider(entry: lmStudio).capabilities.contains(.warmUp))
        #expect(try !HTTPAIProvider(entry: openAI).capabilities.contains(.warmUp))
    }

    @Test("WarmingProvider forwards an explicit warm-up rather than swallowing it")
    func warmingProviderForwards() async throws {
        let wrapped = PlainProvider(capabilities: .textGeneration)
        let sut = WarmingProvider(wrapping: wrapped, warmUp: {})

        await #expect(throws: AIKitError.warmUpNotSupported) {
            try await sut.warmUp(model: "any", ttl: .seconds(30))
        }
    }
}
