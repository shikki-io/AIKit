import Foundation

// MARK: - AIProviderProbe

/// One provider's health as of the last time it was read.
/// `lastProbedAt` is nil when the provider has never been probed: unknown, not unhealthy.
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
    public func register(_ provider: any AIProvider) {
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[index] = provider
            probedAt[provider.id] = nil
        } else {
            providers.append(provider)
        }
    }

    /// Reads every provider's status, in registration order, and stamps each probe's instant.
    /// Registering an id that is already present replaces it, so the order stays the first one.
    public func probeAll() async {
        for provider in providers {
            _ = await provider.status
            probedAt[provider.id] = now()
        }
    }

    /// Every provider's last known state, in registration order.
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
    public func allLastProbeDates() -> [String: Date] {
        probedAt.compactMapValues { $0 }
    }
}
