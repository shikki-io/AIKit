import CoreKit
import Foundation
import Testing

@testable import AIKit

/// The provider profile surface AIKit took over from shikki.
///
/// WHY these exist: the move changed exactly one thing about how the store
/// finds its file — an injected URL instead of shikki's path layer — and that
/// is the seam most likely to be wrong in a way nothing else notices.
///
/// WHY no address is typed here: `fixtureServerRoot` is the one place a test
/// may spell the operator's server, and a ratchet enforces it.
@Suite("Provider profiles read from an injected file")
struct ProviderProfileStoreTests {

    private static let model = "fixture-profile-model"

    private func write(_ toml: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "profiles-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "providers.toml")
        try toml.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func providersTOML(name: String, baseURL: String, model: String? = nil) -> String {
        var toml = "[providers.\(name)]\nbase_url = \"\(baseURL)\"\n"
        if let model { toml += "default_model = \"\(model)\"\n" }
        return toml
    }

    @Test("The store reads the file it was given, not a well-known location")
    func readsTheInjectedFile() throws {
        let url = try write(providersTOML(
            name: "lmstudio", baseURL: fixtureServerRoot, model: Self.model))
        let store = ProviderProfileStore(fileURL: url)

        #expect(store.canonicalURL == url)
        #expect(store.providerBaseURL("lmstudio") == fixtureServerRoot)
        #expect(store.providerDefaultModel("lmstudio") == Self.model)
    }

    @Test("Two stores over two files do not see each other's providers")
    func storesAreIndependent() throws {
        let a = ProviderProfileStore(fileURL: try write(
            providersTOML(name: "alpha", baseURL: fixtureServerRoot)))
        let b = ProviderProfileStore(fileURL: try write(
            providersTOML(name: "beta", baseURL: fixtureMCPServerRoot)))

        #expect(a.providerBaseURL("alpha") != nil)
        #expect(a.providerBaseURL("beta") == nil)
        #expect(b.providerBaseURL("alpha") == nil)
    }

    @Test("An absent file yields no document rather than a crash or a default")
    func absentFileIsEmpty() {
        let missing = FileManager.default.temporaryDirectory
            .appending(path: "absent-\(UUID().uuidString)")
            .appending(path: "providers.toml")
        let store = ProviderProfileStore(fileURL: missing)

        #expect(store.document() == nil)
        #expect(store.providerBaseURL("lmstudio") == nil)
    }

    @Test("An unconfigured provider resolves to nothing, never to a guessed address")
    func unconfiguredProviderHasNoAddress() throws {
        let store = ProviderProfileStore(fileURL: try write(
            providersTOML(name: "lmstudio", baseURL: fixtureServerRoot)))

        #expect(store.resolvedServerRoot(for: "a-provider-nobody-configured") == nil)
    }

    @Test("The server root drops the version component the provider API appends itself")
    func serverRootDropsVersionComponent() throws {
        let versioned = fixtureServerRoot + PathVocabulary.wireSeparator + "v1"
        let store = ProviderProfileStore(fileURL: try write(
            providersTOML(name: "lmstudio", baseURL: versioned)))

        #expect(store.resolvedServerRoot(for: "lmstudio") == fixtureServerRoot)
    }
}
