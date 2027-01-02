import Foundation
import Testing

@testable import AIKitVision

/// The weights download must be bounded in wall-clock time.
///
/// A real model pull is the one place in the vision path that waits on a
/// stranger's server. `URLSession.shared` bounds it at seven days, which is
/// indistinguishable from never for anything that runs in a test suite.
@Suite("WeightFetcherIsBounded")
struct WeightFetcherIsBoundedTests {
    /// Seven days is the default this suite exists to refuse.
    private static let urlSessionDefaultResourceTimeout: TimeInterval = 604_800

    @Test("the default fetcher bounds the whole download, not just the idle gap")
    func defaultFetcherBoundsTheResource() {
        let configuration = URLSessionWeightFetcher().session.configuration
        #expect(configuration.timeoutIntervalForResource < Self.urlSessionDefaultResourceTimeout)
        #expect(configuration.timeoutIntervalForResource <= 3600)
        #expect(configuration.timeoutIntervalForResource > 0)
    }

    @Test("the idle timeout is bounded too, and is not the only bound")
    func idleTimeoutIsBoundedAndNotAlone() {
        let configuration = URLSessionWeightFetcher().session.configuration
        #expect(configuration.timeoutIntervalForRequest <= 300)
        // WHY both: the request timeout RESETS on every byte, so a trickling
        // server defeats it; only the resource timeout is a real deadline.
        #expect(configuration.timeoutIntervalForResource
            >= configuration.timeoutIntervalForRequest)
    }

    @Test("a caller may still bound it tighter, or inject its own session")
    func callerMayOverrideTheBound() {
        let tight = URLSessionWeightFetcher.boundedSession(
            requestTimeout: 5, resourceTimeout: 30
        )
        #expect(tight.configuration.timeoutIntervalForResource == 30)
        #expect(URLSessionWeightFetcher(session: tight).session === tight)
    }
}
