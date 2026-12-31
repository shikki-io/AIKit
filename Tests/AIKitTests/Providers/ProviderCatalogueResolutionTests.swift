import CoreKit
import Foundation
import Testing

@testable import AIKit

/// The catalogue resolves without reading a file.
@Suite("The provider catalogue resolves from the typed document")
struct ProviderCatalogueResolutionTests {
    private func document(baseURL: String?) -> ProvidersConfigDocument {
        ProvidersConfigDocument(
            activeProfile: "local-first",
            providers: ["lmstudio": ProviderEntry(baseURL: baseURL)],
            profiles: [:],
            transcription: nil
        )
    }

    @Test("An unconfigured provider resolves to nothing, never to a guessed address")
    func unconfiguredProviderHasNoAddress() {
        #expect(document(baseURL: nil).resolvedBaseURL(for: "lmstudio") == nil)
        #expect(document(baseURL: "").resolvedBaseURL(for: "lmstudio") == nil)
        #expect(document(baseURL: nil).resolvedBaseURL(for: "absent-provider") == nil)
    }

    @Test("The server root drops the version component the provider API appends itself")
    func serverRootDropsTheVersionComponent() {
        let versioned = fixtureServerRoot + PathVocabulary.wireSeparator + "v1"
        let trailing = versioned + PathVocabulary.wireSeparator
        #expect(ProvidersConfigDocument.serverRoot(ofBaseURL: versioned) == fixtureServerRoot)
        #expect(ProvidersConfigDocument.serverRoot(ofBaseURL: trailing) == fixtureServerRoot)
        #expect(ProvidersConfigDocument.serverRoot(ofBaseURL: fixtureServerRoot) == fixtureServerRoot)
        #expect(document(baseURL: versioned).resolvedServerRoot(for: "lmstudio") == fixtureServerRoot)
    }

    @Test("An unassigned dispatch stage resolves to a named provider, never the empty string")
    func unassignedStageResolvesToANamedProvider() {
        let resolved = document(baseURL: nil).resolvedStageProvider(stage: "dispatch-impl")
        #expect(resolved == ProvidersConfigDocument.defaultProviderName)
        #expect(!resolved.isEmpty)
    }

    /// The port is implementable by something that is not a file.
    private struct InMemoryCatalogue: ProviderCatalogueRepository {
        let entries: [String: ProviderEntry]

        func get(_ id: String) async throws -> ProviderEntry {
            guard let entry = entries[id] else { throw CancellationError() }
            return entry
        }

        func list() async throws -> [ProviderEntry] { Array(entries.values) }
        func save(_ id: String, data: ProviderEntry) async throws {}
        func delete(_ id: String) async throws {}

        func document() async throws -> ProvidersConfigDocument {
            ProvidersConfigDocument(
                activeProfile: nil, providers: entries, profiles: [:], transcription: nil)
        }
    }

    @Test("The catalogue port is satisfied by a store that is not a file")
    func portIsSatisfiedWithoutAFile() async throws {
        let catalogue = InMemoryCatalogue(entries: ["lmstudio": ProviderEntry(baseURL: fixtureServerRoot)])
        #expect(try await catalogue.list().count == 1)
        #expect(try await catalogue.get("lmstudio").baseURL == fixtureServerRoot)
        let resolved = try await catalogue.document().resolvedBaseURL(for: "lmstudio")
        #expect(resolved == fixtureServerRoot)
    }
}
