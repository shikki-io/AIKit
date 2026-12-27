import Foundation

/// One provider's status at one moment, with the instant it was read.
///
/// A host that diagnoses a fleet of providers needs the date as much as the
/// status: a `.ready` read an hour ago and a `.ready` read a second ago are
/// different claims, and only the second one is evidence.
public struct AIProviderProbe: Sendable, Equatable {
    public let providerID: String
    public let displayName: String
    public let status: AIProviderStatus
    public let probedAt: Date

    public init(providerID: String, displayName: String, status: AIProviderStatus, probedAt: Date) {
        self.providerID = providerID
        self.displayName = displayName
        self.status = status
        self.probedAt = probedAt
    }
}

/// Reads the status of many providers and remembers when each was last read.
///
/// This is the one door for provider health: a host asks AIKit rather than
/// keeping its own driver registry and probe clock beside it. ``AIProvider``
/// already publishes `id`, `displayName` and `status`; the only thing missing
/// from the facade was the aggregate and the clock, which is all this adds.
///
/// Probing is serial on purpose. A probe is a network read against a local
/// host, hosts are few, and a serial loop keeps the order of the reports
/// stable for a diagnostic that prints them.
///
/// `now` is injectable so a test can assert on probe dates without sleeping.
public actor AIProviderHealth {
    private var providers: [any AIProvider]
    private var probes: [String: AIProviderProbe] = [:]
    private let now: @Sendable () -> Date

    public init(providers: [any AIProvider] = [], now: @escaping @Sendable () -> Date = { Date() }) {
        self.providers = providers
        self.now = now
    }

    /// Adds a provider to the set this health plane reads.
    public func register(_ provider: any AIProvider) {
        providers.append(provider)
    }

    /// Reads every registered provider's status and records the instant.
    @discardableResult
    public func probeAll() async -> [AIProviderProbe] {
        var reports: [AIProviderProbe] = []
        reports.reserveCapacity(providers.count)
        for provider in providers {
            let probe = AIProviderProbe(
                providerID: provider.id,
                displayName: provider.displayName,
                status: await provider.status,
                probedAt: now()
            )
            probes[provider.id] = probe
            reports.append(probe)
        }
        return reports
    }

    /// The most recent probe of one provider, or `nil` if it was never read.
    public func lastProbe(of providerID: String) -> AIProviderProbe? {
        probes[providerID]
    }

    /// When each provider was last read. Absent means never probed, which a
    /// diagnostic should report as unknown rather than as unhealthy.
    public func allLastProbeDates() -> [String: Date] {
        probes.mapValues(\.probedAt)
    }
}
