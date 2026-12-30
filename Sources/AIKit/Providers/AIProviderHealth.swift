import Foundation

// MARK: - AIProviderProbe

/// One provider's health as of the last time it was read.
///
/// `lastProbedAt` is nil when the provider has never been probed. Treat that as
/// unknown, never as unhealthy: a provider nobody has asked about is not a
/// provider that answered badly.
public struct AIProviderProbe: Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let status: AIProviderStatus
    public let lastProbedAt: Date?

    public init(id: String, displayName: String, status: AIProviderStatus, lastProbedAt: Date?) {
        self.id = id
        self.displayName = displayName
        self.status = status
        self.lastProbedAt = lastProbedAt
    }
}

// MARK: - AIProviderHealth

/// The aggregate health plane over a set of providers.
///
/// `AIProvider.status` answers for one provider and carries no instant. This
/// door answers for all of them and records WHEN each was read, which is what a
/// diagnostic needs to avoid presenting an hour-old `.ready` as current.
///
/// Call ``probeAll()`` to read every provider, then ``snapshot()`` for the
/// reports or ``allLastProbeDates()`` for just the instants. ``register(_:)``
/// adds a provider after construction; registering an id that is already
/// present replaces it. Reports come back in registration order.
public actor AIProviderHealth {
    private var providers: [any AIProvider]
    private var probedAt: [String: Date]
    private let now: @Sendable () -> Date

    public init(
        providers: [any AIProvider] = [],
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.providers = providers
        self.probedAt = [:]
        self.now = now
    }

    /// Adds a provider, replacing any already registered under the same id.
    ///
    /// Replacing clears that id's recorded instant: the new provider has not
    /// been read yet, and keeping the old date would attribute one provider's
    /// reading to another.
    public func register(_ provider: any AIProvider) {
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[index] = provider
            probedAt[provider.id] = nil
        } else {
            providers.append(provider)
        }
    }

    /// Reads every provider's status, in registration order.
    ///
    /// Serial on purpose: hosts are few, and a diagnostic that prints them
    /// wants the same order twice.
    public func probeAll() async {
        for provider in providers {
            _ = await provider.status
            probedAt[provider.id] = now()
        }
    }

    /// Every provider's last known state, in registration order.
    ///
    /// Reads each provider's current status, so a provider that has never been
    /// probed still appears — with a nil `lastProbedAt`.
    public func snapshot() async -> [AIProviderProbe] {
        var reports: [AIProviderProbe] = []
        reports.reserveCapacity(providers.count)
        for provider in providers {
            reports.append(
                AIProviderProbe(
                    id: provider.id,
                    displayName: provider.displayName,
                    status: await provider.status,
                    lastProbedAt: probedAt[provider.id]))
        }
        return reports
    }

    /// When each provider was last read, keyed by provider id.
    ///
    /// A provider that has never been probed is ABSENT rather than present with
    /// a placeholder, so a caller cannot mistake "not asked" for "asked and
    /// found down".
    public func allLastProbeDates() -> [String: Date] {
        probedAt.compactMapValues { $0 }
    }
}
