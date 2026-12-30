import AIKitTestSupport
import CoreKit
import Foundation
import Testing
@testable import AIKit

@Suite("ProviderHealth")
struct ProviderHealthTests {

    /// A clock the test moves by hand, so dates are asserted without sleeping.
    ///
    /// Each read advances by one second, so two reads are always ordered.
    private struct StepClock: Sendable {
        private let state: LockedState<Date>

        init(start: Date) { state = LockedState(start) }

        func now() -> Date {
            state.withLock { current in
                current = current.addingTimeInterval(1)
                return current
            }
        }
    }

    private static let epoch = Date(timeIntervalSince1970: 1_767_000_000)

    private static func provider(
        _ id: String,
        status: AIProviderStatus = .ready
    ) -> MockAIProvider {
        MockAIProvider(id: id, displayName: id.uppercased(), status: status)
    }

    @Test("every registered provider is read and each report carries the instant it was read")
    func probeAllReadsEveryProvider() async {
        let clock = StepClock(start: Self.epoch)
        let health = AIProviderHealth(
            providers: [Self.provider("alpha"), Self.provider("beta")],
            now: clock.now)

        await health.probeAll()
        let reports = await health.snapshot()

        #expect(reports.map(\.id) == ["alpha", "beta"])
        #expect(reports.allSatisfy { $0.lastProbedAt != nil })
        #expect(reports[0].lastProbedAt! < reports[1].lastProbedAt!)
        #expect(reports[0].displayName == "ALPHA")
    }

    @Test("an unavailable provider is reported, never silently dropped")
    func anUnavailableProviderIsReported() async {
        let health = AIProviderHealth(
            providers: [Self.provider("up"), Self.provider("down", status: .unavailable)])

        await health.probeAll()
        let reports = await health.snapshot()

        #expect(reports.count == 2)
        let down = reports.first { $0.id == "down" }
        #expect(down != nil)
        #expect(down?.status == .unavailable)
        #expect(down?.lastProbedAt != nil)
    }

    @Test("a provider never probed has no date, so a diagnostic says unknown rather than unhealthy")
    func anUnprobedProviderHasNoDate() async {
        let health = AIProviderHealth(providers: [Self.provider("never")])

        let reports = await health.snapshot()
        #expect(reports.count == 1)
        #expect(reports[0].lastProbedAt == nil)
        #expect(await health.allLastProbeDates().isEmpty)
    }

    @Test("a provider registered after construction is probed too")
    func registerAddsToThePlane() async {
        let health = AIProviderHealth(providers: [Self.provider("first")])
        await health.probeAll()

        await health.register(Self.provider("second"))
        #expect(await health.allLastProbeDates().count == 1)

        await health.probeAll()
        let dates = await health.allLastProbeDates()
        #expect(dates.count == 2)
        #expect(dates["second"] != nil)
    }

    @Test("registering the same id twice replaces rather than duplicates")
    func registerReplacesSameID() async {
        let health = AIProviderHealth(providers: [Self.provider("dup", status: .ready)])
        await health.register(Self.provider("dup", status: .unavailable))
        await health.probeAll()

        let reports = await health.snapshot()
        #expect(reports.count == 1)
        #expect(reports[0].status == .unavailable)
    }

    @Test("probe order is the registration order, so a report reads the same way twice")
    func probeOrderIsStable() async {
        let health = AIProviderHealth(
            providers: ["c", "a", "b"].map { Self.provider($0) })
        await health.probeAll()
        #expect(await health.snapshot().map(\.id) == ["c", "a", "b"])
        await health.probeAll()
        #expect(await health.snapshot().map(\.id) == ["c", "a", "b"])
    }
}
