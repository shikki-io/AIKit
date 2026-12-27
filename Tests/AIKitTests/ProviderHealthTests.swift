import Foundation
import Testing

@testable import AIKit

/// Provider health is a DOOR, not a thing each host rebuilds.
///
/// Operator ruling de4653c7: AIKit is the one entry point to every AI provider.
/// shikki had its own `ProviderRegistry` + `AIProviderHealthMonitor` + two local
/// drivers purely to answer "which providers are up, and when did we last look?"
/// AIKit already published `id`, `displayName` and `status` per provider; what
/// was missing was the aggregate and the clock. This wave adds exactly those, so
/// `shi doctor` keeps its probe dates while the duplicate plane is deleted.
@Suite("Provider health is readable through the facade")
struct ProviderHealthTests {

    /// Status is injected so one stub covers ready, loading and unavailable.
    private struct StubProvider: AIProvider {
        let id: String
        let displayName: String
        let capabilities: AICapabilities = .textGeneration
        let reported: AIProviderStatus
        var status: AIProviderStatus { get async { reported } }

        func complete(request: AIRequest) async throws -> AIResponse {
            AIResponse(
                content: "answer", model: "stub",
                tokensUsed: TokenUsage(prompt: nil, completion: nil), latencyMs: 0,
                providerID: id)
        }
    }

    @Test("every registered provider is read, and each report carries the instant")
    func probeAllReadsEveryProvider() async {
        let fixed = Date(timeIntervalSince1970: 1_000)
        let sut = AIProviderHealth(
            providers: [
                StubProvider(id: "a", displayName: "Alpha", reported: .ready),
                StubProvider(id: "b", displayName: "Beta", reported: .unavailable),
            ],
            now: { fixed })

        let reports = await sut.probeAll()

        #expect(reports.map(\.providerID) == ["a", "b"])
        #expect(reports.map(\.status) == [.ready, .unavailable])
        #expect(reports.allSatisfy { $0.probedAt == fixed })
    }

    @Test("an unavailable provider is reported, never silently dropped")
    func anUnavailableProviderIsReported() async {
        let sut = AIProviderHealth(providers: [
            StubProvider(id: "down", displayName: "Down", reported: .unavailable)
        ])

        let reports = await sut.probeAll()

        #expect(reports.count == 1)
        #expect(reports.first?.status == .unavailable)
    }

    @Test("a provider never probed has no date, which is not the same as unhealthy")
    func anUnprobedProviderHasNoDate() async {
        let sut = AIProviderHealth(providers: [
            StubProvider(id: "a", displayName: "Alpha", reported: .ready)
        ])

        #expect(await sut.allLastProbeDates().isEmpty)
        #expect(await sut.lastProbe(of: "a") == nil)

        await sut.probeAll()

        #expect(await sut.allLastProbeDates().keys.sorted() == ["a"])
        #expect(await sut.lastProbe(of: "a")?.status == .ready)
    }

    @Test("a provider registered after construction is probed too")
    func registerAddsToThePlane() async {
        let sut = AIProviderHealth(providers: [])
        await sut.register(StubProvider(id: "late", displayName: "Late", reported: .ready))

        let reports = await sut.probeAll()

        #expect(reports.map(\.providerID) == ["late"])
        #expect(await sut.lastProbe(of: "late") != nil)
    }
}
