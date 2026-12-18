import CoreKitTestSupport
import Foundation
import Testing
@testable import AIKit

/// T-MD-19 … T-MD-21: the hard-coded catalog is gone, aliases come from the operator's
/// declarations, and no vendor model id is written anywhere in AIKit's own source.
@Suite("the hard-coded model catalog is gone")
struct ModelCatalogRemovalTests {

    // MARK: - Fixtures

    private static let declaredID = "acme-frontier-1"

    private static func registry() throws -> AIModelRegistry {
        try AIModelRegistry(
            models: [
                AIModelDeclaration(
                    id: declaredID, provider: "acme", capabilities: [.completion],
                    contextWindow: 200_000),
            ],
            aliases: ["frontier": declaredID])
    }

    /// Every Swift file AIKit ships, so a literal cannot hide in a corner the ratchet does not walk.
    private static func sourceFiles() throws -> [URL] {
        let root = TestPackagePaths.packageRoot().appending(
            components: "Sources", "AIKit", directoryHint: .isDirectory)
        let walker = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    /// A vendor model id is the family prefix with its hyphen. A provider kind that happens to share
    /// the prefix is not one, so every declared routing id is removed before the text is read.
    private static func vendorIdLiterals(in text: String) -> [String] {
        var stripped = text
        for kind in AIProviderID.allCases.map(\.rawValue) {
            stripped = stripped.replacingOccurrences(of: kind, with: "")
        }
        return ["claude-", "gpt-", "gemini-"].filter { stripped.contains($0) }
    }

    // MARK: - T-MD-19 — the symbols are gone

    @Test("T-MD-19 no source file names the catalog, its family enum or its historical ids")
    func theCatalogSymbolsAreGone() throws {
        let banned = ["ProviderModelCatalog", "AnthropicFamily", "HistoricalAnthropicId"]
        var offenders: [String] = []
        var scanned = 0
        for file in try Self.sourceFiles() {
            let text = try String(contentsOf: file, encoding: .utf8)
            scanned += 1
            offenders += banned.filter { text.contains($0) }.map { "\(file.lastPathComponent): \($0)" }
        }
        #expect(scanned > 50, "only \(scanned) files were read — the walk found the wrong root")
        #expect(offenders.isEmpty, "the deleted catalog is referenced again: \(offenders)")
    }

    @Test("T-MD-19 the published API surface exports none of the three")
    func thePublicAPIDropsTheCatalog() throws {
        let surface = TestPackagePaths.packageRoot().appending(path: "AIKitPublicAPI.txt")
        let text = try String(contentsOf: surface, encoding: .utf8)
        #expect(!text.isEmpty, "the recorded API surface read as empty")
        let symbols = text.split(separator: "\n").filter { !$0.hasPrefix("#") }.joined(separator: "\n")
        #expect(!symbols.isEmpty, "only the header was read — the symbol lines are the surface")
        for name in ["ProviderModelCatalog", "AnthropicFamily", "HistoricalAnthropicId"] {
            #expect(!symbols.contains(name), "\(name) is still exported — regenerate the surface")
        }
        #expect(symbols.contains("AIModelRegistry"), "the registry that replaced it is absent from the surface")
    }

    // MARK: - T-MD-20 — aliases come from the registry

    #if canImport(ShellKit)
        @Test("T-MD-20 a cli-subprocess config resolves its aliases from an injected registry")
        func cliSubprocessResolvesThroughTheRegistry() throws {
            let config = try CLISubprocessProviderConfig(
                binary: "acme-cli", argsTemplate: ["--model", "{model}"],
                defaultModel: Self.declaredID, registry: Self.registry())

            #expect(config.modelAliases.resolve("frontier") == Self.declaredID)
            #expect(config.modelAliases.resolve(Self.declaredID) == Self.declaredID, "a declared id is itself")
            #expect(config.modelAliases.resolve("nobody-declared-this") == "nobody-declared-this",
                    "an unknown name passes through; the registry refuses it at use, not here")
        }
    #endif

    @Test("T-MD-20 the map carries exactly the registry's aliases, and an empty registry carries none")
    func theMapMirrorsTheRegistry() throws {
        #expect(try ModelAliasMap(registry: Self.registry()).mapping == ["frontier": Self.declaredID])
        let bare = try AIModelRegistry(models: [
            AIModelDeclaration(id: Self.declaredID, provider: "acme", capabilities: [.completion],
                               contextWindow: 200_000),
        ])
        #expect(try ModelAliasMap(registry: bare).mapping.isEmpty)
    }

    // MARK: - T-MD-21 — no vendor model id anywhere in Sources

    @Test("T-MD-21 no AIKit source carries a vendor model-id literal")
    func noSourceNamesAVendorModel() throws {
        var offenders: [String] = []
        var scanned = 0
        for file in try Self.sourceFiles() {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.isEmpty, "\(file.lastPathComponent) read as empty — the scan proves nothing")
            scanned += 1
            offenders += Self.vendorIdLiterals(in: text).map { "\(file.lastPathComponent): \($0)" }
        }
        #expect(scanned > 50, "only \(scanned) files were read — the walk found the wrong root")
        #expect(offenders.isEmpty, """
            A vendor model id is back in AIKit: \(offenders).
            Model ids are data: declare them in providers.toml and resolve through AIModelRegistry.
            """)
    }

    @Test("T-MD-21 the scanner bites on an id and spares a provider kind")
    func theRatchetBites() {
        #expect(Self.vendorIdLiterals(in: #"let id = "claude-opus-5-5""#) == ["claude-"])
        #expect(Self.vendorIdLiterals(in: #"case gpt52 = "gpt-5-2""#) == ["gpt-"])
        #expect(Self.vendorIdLiterals(in: #""gemini-3-pro""#) == ["gemini-"])
        #expect(Self.vendorIdLiterals(in: #"let providerID = "claude-code""#).isEmpty,
                "a routing id is a provider kind, not a model")
        #expect(Self.vendorIdLiterals(in: "the gpt family").isEmpty, "the prefix is the hyphen")
    }
}
