import AIKitTestSupport
import CoreKit
import Foundation
import Testing

@testable import AIKit

@Suite("ProviderRouter — one request, N providers, in parallel")
struct ProviderRouterFanOutTests {

    private func request(model: ModelIdentifier? = nil) -> AIRequest {
        AIRequest(
            messages: [AIMessage(role: .user, content: "ask everyone")],
            model: model
        )
    }

    private func router() -> ProviderRouter {
        ProviderRouter(providers: [])
    }

    /// A budget no stub in this suite needs, for the cases where the deadline
    /// is not what is under test.
    private let generous: Duration = .seconds(30)

    /// Whether this branch ended at the shared deadline.
    private static func timedOut(_ outcome: AIProviderOutcome) -> Bool {
        if case .timedOut = outcome.verdict { return true }
        return false
    }

    /// The budget a timed-out branch reported, for the cases that compare the
    /// figure across branches.
    private static func reportedBudget(_ outcome: AIProviderOutcome) -> Duration? {
        guard case .timedOut(let budget) = outcome.verdict else { return nil }
        return budget
    }

    @Test("every provider is asked at the same time, not one after another")
    func everyProviderIsAskedInParallel() async throws {
        let party = 4
        let gate = InFlightGate(party: party)
        let providers = (0..<party).map { index in
            ParallelProbeProvider(id: "probe-\(index)", gate: gate)
        }

        let outcomes = try await router().fanOut(
            request(), to: providers, within: generous)

        #expect(outcomes.count == party)
        #expect(outcomes.allSatisfy { $0.isAnswer })
        #expect(await gate.peak == party)
        #expect(outcomes.map(\.providerID) == providers.map(\.id))
    }

    @Test("one deadline covers the whole fan-out, not one deadline each")
    func oneDeadlineIsSharedByEveryBranch() async throws {
        let budget = Duration.milliseconds(500)
        let providers = (0..<4).map { NeverAnsweringProvider(id: "stuck-\($0)") }
        let clock = TestClock()
        let router = router()
        let requested = request()
        let deadline = clock.now.advanced(by: budget)

        let fanOut = Task {
            try await router.fanOut(requested, to: providers, deadline: deadline, clock: clock)
        }
        await clock.waitForSleepers(4)
        clock.advance(by: budget)
        let outcomes = try await fanOut.value

        #expect(outcomes.count == 4)
        #expect(outcomes.allSatisfy { Self.timedOut($0) })
        #expect(Set(outcomes.compactMap(Self.reportedBudget)) == [budget])
        #expect(clock.now == TestClock.Instant(offset: budget), "one budget was spent, not four")
    }

    @Test("a slow provider times out and the fast ones still answer")
    func aSlowProviderDoesNotBlockTheRest() async throws {
        let clock = TestClock()
        let slow = VirtualDelayProvider(id: "cold-mlx", delay: .seconds(60), clock: clock)
        let fastA = MockAIProvider(id: "lmstudio-local", capabilities: .textGeneration)
        let fastB = MockAIProvider(id: "anthropic-cloud", capabilities: .textGeneration)
        let router = router()
        let requested = request()
        let deadline = clock.now.advanced(by: .seconds(2))

        let fanOut = Task {
            try await router.fanOut(
                requested, to: [slow, fastA, fastB], deadline: deadline, clock: clock)
        }
        await clock.waitForSleepers(1)
        await clock.settle { fastA.completeCallCount == 1 && fastB.completeCallCount == 1 }
        clock.advance(by: .seconds(2))
        let outcomes = try await fanOut.value

        #expect(outcomes.map(\.providerID) == ["cold-mlx", "lmstudio-local", "anthropic-cloud"])
        #expect(Self.timedOut(outcomes[0]))
        #expect(outcomes[1].isAnswer)
        #expect(outcomes[2].isAnswer)
        #expect(outcomes[0].cause?.contains("did not answer") == true)
    }

    @Test("a deadline already spent asks nobody")
    func aSpentBudgetAsksNobody() async throws {
        let provider = MockAIProvider(id: "never-asked", capabilities: .textGeneration)

        let outcomes = try await router().fanOut(
            request(),
            to: [provider],
            deadline: ContinuousClock.now.advanced(by: .seconds(-1))
        )

        #expect(outcomes.count == 1)
        #expect(!outcomes[0].isAnswer)
        #expect(provider.completeCallCount == 0)
    }

    @Test("an empty fan-out asks nobody and reports no failure")
    func anEmptyFanOutIsNotAFailure() async throws {
        let outcomes = try await router().fanOut(request(), to: [], within: generous)

        #expect(outcomes.isEmpty)
    }

    @Test("outcomes keep the order the providers were given, not the order they finished")
    func outcomesKeepTheInputOrder() async throws {
        let finishes = FinishLog()
        let providers = [
            DelayedProvider(id: "slowest", delay: .milliseconds(240), finishes: finishes),
            DelayedProvider(id: "middle", delay: .milliseconds(120), finishes: finishes),
            DelayedProvider(id: "fastest", delay: .milliseconds(10), finishes: finishes),
        ]

        let outcomes = try await router().fanOut(request(), to: providers, within: generous)

        #expect(outcomes.map(\.providerID) == ["slowest", "middle", "fastest"])
        #expect(outcomes.allSatisfy { $0.isAnswer })
        #expect(await finishes.order.last == "slowest")
    }

    @Test("the same provider asked twice gets two outcomes, both in place")
    func duplicateProvidersEachGetTheirOwnOutcome() async throws {
        let provider = MockAIProvider(id: "twice", capabilities: .textGeneration)

        let outcomes = try await router().fanOut(
            request(), to: [provider, provider], within: generous)

        #expect(outcomes.map(\.providerID) == ["twice", "twice"])
        #expect(provider.completeCallCount == 2)
    }

    @Test("each answer names its provider, its model and its latency")
    func eachOutcomeNamesItsProviderAndModel() async throws {
        let local = MockAIProvider(
            id: "mlx/local",
            capabilities: .textGeneration,
            responses: [
                AIResponse(
                    content: "from the device",
                    model: "gemma-4-4b",
                    tokensUsed: TokenUsage(prompt: 2, completion: 3),
                    latencyMs: 9,
                    providerID: "mlx/local"
                ),
            ]
        )
        let cloud = MockAIProvider(
            id: "anthropic-cloud",
            capabilities: .textGeneration,
            responses: [
                AIResponse(
                    content: "from the server",
                    model: "claude-sonnet-5-5",
                    tokensUsed: TokenUsage(prompt: 2, completion: 4),
                    latencyMs: 410,
                    providerID: "anthropic-cloud"
                ),
            ]
        )

        let outcomes = try await router().fanOut(
            request(), to: [local, cloud], within: generous)

        #expect(outcomes.map(\.providerID) == ["mlx/local", "anthropic-cloud"])
        #expect(outcomes.map(\.model) == ["gemma-4-4b", "claude-sonnet-5-5"])
        #expect(outcomes.compactMap(\.response).map(\.content) == ["from the device", "from the server"])
        #expect(outcomes.allSatisfy { $0.latency >= .zero })
        #expect(outcomes[0].description.contains("mlx/local"))
        #expect(outcomes[0].description.contains("gemma-4-4b"))
    }

    @Test("a branch that never answered still names the model it was asked for")
    func aFailedBranchNamesTheRequestedModel() async throws {
        let stuck = NeverAnsweringProvider(id: "stuck")

        let outcomes = try await router().fanOut(
            request(model: ModelIdentifier(provider: "lmstudio", modelId: "devstral-small-2507")),
            to: [stuck],
            within: .milliseconds(120)
        )

        #expect(outcomes[0].model == "lmstudio/devstral-small-2507")
        #expect(outcomes[0].response == nil)
    }

    @Test("a branch with no answer and no requested model names no model rather than guessing")
    func aFailedBranchWithNoModelNamesNone() async throws {
        let stuck = NeverAnsweringProvider(id: "stuck")

        let outcomes = try await router().fanOut(
            request(), to: [stuck], within: .milliseconds(120))

        #expect(outcomes[0].model == nil)
    }

    @Test("a provider that throws keeps its cause, and its type when AIKit owns it")
    func aFailureKeepsItsCauseAndItsType() async throws {
        let typed = MockAIProvider(id: "mlx/local", capabilities: .textGeneration)
        typed.shouldThrow = AIKitError.engineUnavailable("MLX requires macOS on Apple Silicon")
        let foreign = MockAIProvider(id: "lmstudio-local", capabilities: .textGeneration)
        foreign.shouldThrow = URLError(.cannotConnectToHost)

        let outcomes = try await router().fanOut(
            request(), to: [typed, foreign], within: generous)

        #expect(outcomes[0].error == .engineUnavailable("MLX requires macOS on Apple Silicon"))
        #expect(outcomes[0].cause?.contains("MLX requires macOS") == true)
        #expect(outcomes[1].error == nil)
        #expect(outcomes[1].cause?.isEmpty == false)
    }

    @Test("a fan-out where nobody answered builds one error naming every provider")
    func everyBranchFailingBuildsOneAllProvidersFailed() async throws {
        let refused = MockAIProvider(id: "lmstudio-local", capabilities: .textGeneration)
        refused.shouldThrow = AIKitError.requestFailed("connection refused")
        let limited = MockAIProvider(id: "openai-cloud", capabilities: .textGeneration)
        limited.shouldThrow = AIKitError.requestFailed("HTTP 429")

        let outcomes = try await router().fanOut(
            request(), to: [refused, limited], within: generous)

        #expect(!outcomes.contains { $0.isAnswer })
        let error = AIKitError.allProvidersFailed(outcomes.compactMap(\.attempt))
        let message = error.errorDescription ?? ""
        #expect(message.contains("lmstudio-local"))
        #expect(message.contains("openai-cloud"))
        #expect(message.contains("2 provider(s) failed"))
    }

    @Test("an answered branch has no attempt to report")
    func anAnsweringBranchIsNotAnAttempt() async throws {
        let answering = MockAIProvider(id: "answers", capabilities: .textGeneration)

        let outcomes = try await router().fanOut(request(), to: [answering], within: generous)

        #expect(outcomes[0].attempt == nil)
        #expect(outcomes[0].cause == nil)
    }

    @Test("cancelling the caller stops every branch and throws CancellationError")
    func cancellationStopsEveryBranch() async throws {
        let observed = CancellationLog()
        let providers = (0..<3).map {
            CancellationObservingProvider(id: "watcher-\($0)", log: observed)
        }
        let router = router()
        let requested = request()

        let task = Task {
            try await router.fanOut(requested, to: providers, within: .seconds(30))
        }

        try await observed.waitUntilStarted(3)
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await observed.cancelled.count == 3)
    }

    @Test("a caller already cancelled when the fan-out starts asks nobody")
    func alreadyCancelledAsksNobody() async throws {
        let provider = MockAIProvider(id: "never-asked", capabilities: .textGeneration)
        let router = router()
        let requested = request()
        let gate = GoSignal()

        let task = Task {
            await gate.waitForGo()
            return try await router.fanOut(requested, to: [provider], within: .seconds(30))
        }
        task.cancel()
        await gate.go()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(provider.completeCallCount == 0)
    }
}

/// A barrier that counts how many branches were in flight at once.
private actor InFlightGate {
    private let party: Int
    private var current = 0
    private(set) var peak = 0

    init(party: Int) {
        self.party = party
    }

    func enter() {
        current += 1
        peak = max(peak, current)
    }

    func leave() {
        current -= 1
    }

    var allArrived: Bool { peak >= party }
}

/// Answers only once every sibling has arrived.
private struct ParallelProbeProvider: AIProvider {
    let id: String
    let gate: InFlightGate

    var displayName: String { id }
    var capabilities: AICapabilities { .textGeneration }
    var status: AIProviderStatus { get async { .ready } }

    func complete(request: AIRequest) async throws -> AIResponse {
        await gate.enter()
        var polls = 0
        while polls < 600 {
            if await gate.allArrived { break }
            try await Task.sleep(for: .milliseconds(5))
            polls += 1
        }
        await gate.leave()
        return AIResponse(
            content: "arrived with the others",
            model: "fixture",
            tokensUsed: TokenUsage(prompt: 1, completion: 1),
            latencyMs: 1,
            providerID: id
        )
    }
}

/// Records which providers finished, in the order they did.
private actor FinishLog {
    private(set) var order: [String] = []

    func record(_ id: String) { order.append(id) }
}

/// Answers after a delay. The delay is a `Task.sleep`, so it honours
/// cancellation the way every provider in this package does.
private struct DelayedProvider: AIProvider {
    let id: String
    let delay: Duration
    var finishes: FinishLog?

    var displayName: String { id }
    var capabilities: AICapabilities { .textGeneration }
    var status: AIProviderStatus { get async { .ready } }

    func complete(request: AIRequest) async throws -> AIResponse {
        try await Task.sleep(for: delay)
        await finishes?.record(id)
        return AIResponse(
            content: "answered after \(delay)",
            model: "fixture",
            tokensUsed: TokenUsage(prompt: 1, completion: 1),
            latencyMs: 1,
            providerID: id
        )
    }
}

/// Never answers inside any budget a test sets.
private struct NeverAnsweringProvider: AIProvider {
    let id: String

    var displayName: String { id }
    var capabilities: AICapabilities { .textGeneration }
    var status: AIProviderStatus { get async { .ready } }

    func complete(request: AIRequest) async throws -> AIResponse {
        try await Task.sleep(for: .seconds(600))
        return AIResponse(
            content: "unreachable",
            model: "fixture",
            tokensUsed: TokenUsage(prompt: 1, completion: 1),
            latencyMs: 1,
            providerID: id
        )
    }
}

/// A clock that moves only when a test advances it, so a deadline and a
/// provider's delay are decided by what the test says, never by a busy machine.
private final class TestClock: Clock, Sendable {
    struct Instant: InstantProtocol, Sendable {
        let offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (left: Instant, right: Instant) -> Bool { left.offset < right.offset }
    }

    private struct Sleeper {
        let id: Int
        let wakeAt: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = Instant(offset: .zero)
        var issued = 0
        var sleepers: [Sleeper] = []
    }

    private let state = LockedState(State())

    var now: Instant { state.withLock { $0.now } }
    var minimumResolution: Duration { .zero }
    var sleeperCount: Int { state.withLock { $0.sleepers.count } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = state.withLock { state -> Int in
            state.issued += 1
            return state.issued
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let verdict: Result<Void, any Error>? = state.withLock { state in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if deadline <= state.now { return .success(()) }
                    state.sleepers.append(Sleeper(id: id, wakeAt: deadline, continuation: continuation))
                    return nil
                }
                if let verdict { continuation.resume(with: verdict) }
            }
        } onCancel: {
            let cancelled = state.withLock { state -> Sleeper? in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return state.sleepers.remove(at: index)
            }
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves time forward and wakes every sleeper whose moment has come.
    func advance(by duration: Duration) {
        let due = state.withLock { state -> [Sleeper] in
            state.now = state.now.advanced(by: duration)
            let due = state.sleepers.filter { $0.wakeAt <= state.now }
            state.sleepers.removeAll { $0.wakeAt <= state.now }
            return due
        }
        for sleeper in due { sleeper.continuation.resume() }
    }

    /// Returns once `count` sleepers are waiting, so a test advances only after
    /// the branches it is timing have started.
    func waitForSleepers(_ count: Int) async {
        await settle { sleeperCount >= count }
    }

    /// Returns once the condition holds, then lets any task it released run on.
    func settle(until condition: () -> Bool) async {
        var polls = 0
        while !condition(), polls < 5_000 {
            try? await Task.sleep(for: .milliseconds(1))
            polls += 1
        }
        for _ in 0..<200 { await Task.yield() }
    }
}

/// Answers after a delay measured on a test clock.
private struct VirtualDelayProvider: AIProvider {
    let id: String
    let delay: Duration
    let clock: TestClock

    var displayName: String { id }
    var capabilities: AICapabilities { .textGeneration }
    var status: AIProviderStatus { get async { .ready } }

    func complete(request: AIRequest) async throws -> AIResponse {
        try await clock.sleep(for: delay)
        return AIResponse(
            content: "answered after \(delay)",
            model: "fixture",
            tokensUsed: TokenUsage(prompt: 1, completion: 1),
            latencyMs: 1,
            providerID: id
        )
    }
}

/// A gate a cancelled task can still wait at.
private actor GoSignal {
    private var released = false

    func go() { released = true }

    func waitForGo() async {
        var spins = 0
        while !released, spins < 100_000 {
            await Task.yield()
            spins += 1
        }
    }
}

/// Who started, and who saw the cancellation.
private actor CancellationLog {
    private(set) var started: [String] = []
    private(set) var cancelled: [String] = []

    func recordStart(_ id: String) { started.append(id) }
    func recordCancellation(_ id: String) { cancelled.append(id) }

    /// Waits until `count` branches have started, so a test cancels DURING the
    /// fan-out. Bounded, so a broken fan-out fails rather than hangs.
    func waitUntilStarted(_ count: Int) async throws {
        var polls = 0
        while started.count < count, polls < 600 {
            try await Task.sleep(for: .milliseconds(5))
            polls += 1
        }
    }
}

/// Reports whether its own branch was cancelled.
private struct CancellationObservingProvider: AIProvider {
    let id: String
    let log: CancellationLog

    var displayName: String { id }
    var capabilities: AICapabilities { .textGeneration }
    var status: AIProviderStatus { get async { .ready } }

    func complete(request: AIRequest) async throws -> AIResponse {
        await log.recordStart(id)
        do {
            try await Task.sleep(for: .seconds(600))
        } catch {
            await log.recordCancellation(id)
            throw error
        }
        return AIResponse(
            content: "unreachable",
            model: "fixture",
            tokensUsed: TokenUsage(prompt: 1, completion: 1),
            latencyMs: 1,
            providerID: id
        )
    }
}
