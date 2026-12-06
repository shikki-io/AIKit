import CoreKit
import Foundation

/// Registers AIKit's providers into a CoreKit container, from settings.
public struct AIKitAssembly: DIAssembly {

    /// The document, as the host read it.
    public let settings: AIProviderSettings
    /// How a row becomes a provider in `.production`.
    public let factory: AIProviderFactory
    /// How a row becomes a provider in `.mock`. Builds the provider an entry gets in the `.mock` environment.
    private let mockProvider: (@Sendable (AIProviderEntry) -> any AIProvider)?
    /// The document's path, for an error that must name it.
    private let source: String

    /// How a settings row becomes an HTTP transport in production: `URLSession` with the row's own timeout.
    static let urlSessionTransport: @Sendable (AIProviderEntry) -> any AIHTTPTransport = { entry in
        URLSessionHTTPTransport(timeout: entry.requestTimeout)
    }

    /// - Parameters:
    public init(
        settings: AIProviderSettings,
        factory: AIProviderFactory = AIProviderFactory(),
        source: String = "the provider settings",
        mockProvider: (@Sendable (AIProviderEntry) -> any AIProvider)? = nil
    ) {
        self.settings = settings
        self.factory = factory
        self.source = source
        self.mockProvider = mockProvider
    }

    public func assemble(container: Container, environment: DIEnvironment) {
        let settings = self.settings
        let source = self.source

        container.register(AIProviderSettings.self) { _ in settings }
        container.register(AIProviderRepository.self) { _ in
            AIProviderRepository(settings: settings, source: source)
        }

        let set = providerSet(for: environment)
        container.register(AIProviderSet.self) { _ in set }
        container.register([any AIProvider].self) { _ in set.providers }
        container.register(ProviderRouter.self) { _ in ProviderRouter(providers: set.providers) }

        for entry in settings.providers {
            let id = entry.id
            container.register((any AIProvider).self, name: id) { resolver in
                guard let provider = try resolver.resolve(AIProviderSet.self).provider(id: id) else {
                    throw Self.refusal(of: id, in: try resolver.resolve(AIProviderSet.self), file: source)
                }
                return provider
            }
        }
    }

    /// The providers for an environment.
    private func providerSet(for environment: DIEnvironment) -> AIProviderSet {
        switch environment {
        case .mock:
            guard let mockProvider else {
                let reason = "the .mock environment needs a mock provider: build the assembly with AIKitAssembly.mock(settings:) from AIKitTestSupport"
                return AIProviderSet(
                    providers: [],
                    unavailable: settings.providers.map {
                        AIProviderAttempt(providerID: $0.id, error: AIKitError.settings(file: source, entry: $0.id, reason: reason))
                    }
                )
            }
            return AIProviderSet(providers: settings.providers.map(mockProvider), unavailable: [])
        case .production:
            var providers: [any AIProvider] = []
            var unavailable: [AIProviderAttempt] = []
            for entry in settings.providers {
                do {
                    providers.append(try factory.make(entry))
                } catch {
                    unavailable.append(AIProviderAttempt(providerID: entry.id, error: error))
                }
            }
            return AIProviderSet(providers: providers, unavailable: unavailable)
        }
    }

    /// Why a named row has no provider.
    private static func refusal(of id: AIProviderEntry.EntryID, in set: AIProviderSet, file: String) -> AIKitError {
        if let attempt = set.unavailable.first(where: { $0.providerID == id }) {
            return .settings(file: file, entry: id, reason: attempt.cause)
        }
        return .settings(file: file, entry: id, reason: "no [[providers]] row carries this id")
    }
}
