import CoreKit
import CoreKitTestSupport
import Foundation
import Testing

@testable import AIKit

/// Proves the registry resolves, refuses and offers models from declared data alone. Every fixture id is made up,
/// because a registry that only works on ids somebody hardcoded is the bug.
@Suite("AIModelRegistry — ids are data, the kit holds the shape")
struct AIModelRegistryTests {

    // MARK: - Fixtures

    fileprivate static let frontierID = "acme-frontier-5-5"
    private static let balancedID = "acme-balanced-5-5"
    private static let localID = "studio-local-30b"
    private static let withdrawnID = "acme-frontier-4-6"

    private static func frontier() throws -> AIModelDeclaration {
        try AIModelDeclaration(
            id: frontierID,
            provider: "acme",
            capabilities: [.completion, .tools, .reasoning],
            contextWindow: 1_000_000,
            maxOutputTokens: 128_000,
            reasoning: true,
            price: AIModelPrice(inputPerMTok: 5.0, outputPerMTok: 25.0)
        )
    }

    private static func balanced() throws -> AIModelDeclaration {
        try AIModelDeclaration(
            id: balancedID,
            provider: "acme",
            capabilities: [.completion, .tools],
            contextWindow: 400_000,
            price: AIModelPrice(inputPerMTok: 1.0, outputPerMTok: 5.0)
        )
    }

    /// A model served by the machine on the desk: no price, no reasoning.
    private static func local() throws -> AIModelDeclaration {
        try AIModelDeclaration(
            id: localID, provider: "studio", capabilities: [.completion, .embedding], contextWindow: 131_072)
    }

    /// Withdrawn by the vendor, kept so a stored telemetry row still prices.
    private static func withdrawn() throws -> AIModelDeclaration {
        try AIModelDeclaration(
            id: withdrawnID,
            provider: "acme",
            capabilities: [.completion],
            contextWindow: 200_000,
            price: AIModelPrice(inputPerMTok: 15.0, outputPerMTok: 75.0),
            retired: true
        )
    }

    private static func registry(
        aliases: [String: String] = ["frontier": frontierID, "balanced": balancedID]
    ) throws -> AIModelRegistry {
        try AIModelRegistry(
            models: [try frontier(), try balanced(), try local(), try withdrawn()], aliases: aliases)
    }

    // MARK: - a declared id and an alias, in one hop

    @Test("T-MD-01 a declared id resolves to its own declaration, fields and all")
    func anIdResolvesToItsDeclaration() throws {
        let resolved = try Self.registry().resolve(Self.frontierID)
        #expect(resolved.id == Self.frontierID)
        #expect(resolved.provider == "acme")
        #expect(resolved.capabilities == [.completion, .tools, .reasoning])
        #expect(resolved.contextWindow == 1_000_000)
        #expect(resolved.maxOutputTokens == 128_000)
        #expect(resolved.reasoning)
        #expect(resolved.price == AIModelPrice(inputPerMTok: 5.0, outputPerMTok: 25.0))
        #expect(!resolved.retired)
    }

    @Test("T-MD-01 an alias resolves to the same declaration the id does")
    func anAliasResolvesInOneHop() throws {
        let registry = try Self.registry()
        #expect(try registry.resolve("frontier") == (try registry.resolve(Self.frontierID)))
        #expect(try registry.resolve("balanced").id == Self.balancedID)
        #expect(registry.aliasNames == ["balanced", "frontier"])
    }

    @Test("T-MD-01 the registry declares no id of its own — it has exactly what it was given")
    func theRegistryHoldsOnlyWhatItWasGiven() throws {
        let registry = try Self.registry()
        #expect(registry.declaredIDs == [Self.withdrawnID, Self.balancedID, Self.frontierID, Self.localID].sorted())
        #expect(registry.declares(Self.localID))
        #expect(!registry.declares("a-model-nobody-wrote-down"))

        let empty = try AIModelRegistry(models: [])
        #expect(empty.declaredIDs.isEmpty)
        #expect(empty.aliasNames.isEmpty)
    }

    /// An alias whose target is another alias is not a chain the registry walks: the document is refused.
    @Test("T-MD-01 an alias pointing at another alias is refused, not followed")
    func anAliasChainIsRefusedRatherThanWalked() throws {
        let error = try #require(throws: AIModelRegistryError.self) {
            try AIModelRegistry(
                models: [try Self.frontier()],
                aliases: ["frontier": Self.frontierID, "best": "frontier"])
        }
        #expect(error == .aliasToUndeclaredModel(alias: "best", target: "frontier", closest: [Self.frontierID]))
        let sentence = try #require(error.errorDescription)
        #expect(sentence.contains("ONE hop"))
    }

    /// A caller asks for a capability, never for a model family.
    @Test("T-MD-01 a caller asks by capability, and a retired model is never offered")
    func capabilitiesAreTheQuestionACallerAsks() throws {
        let registry = try Self.registry()
        #expect(registry.models(providing: .reasoning).map(\.id) == [Self.frontierID])
        #expect(registry.models(providing: .embedding).map(\.id) == [Self.localID])
        #expect(registry.models(providing: .transcription).isEmpty)

        #expect(try registry.resolve(Self.withdrawnID).retired)
        #expect(registry.models(providing: .completion).map(\.id) == [Self.balancedID, Self.frontierID, Self.localID])
    }

    // MARK: - an unknown name is refused, never substituted

    @Test("T-MD-02 an unknown name is refused, named, with the closest declared ids")
    func anUnknownNameIsRefusedWithTheClosestIds() throws {
        let registry = try Self.registry()
        let typo = "acme-frontier-5-4"
        let error = try #require(throws: AIModelRegistryError.self) { try registry.resolve(typo) }

        guard case .unknownModel(let name, let closest) = error else {
            Issue.record("expected .unknownModel, got \(error)")
            return
        }
        #expect(name == typo)
        #expect(closest.first == Self.frontierID, "one character apart from the typo")
        #expect(closest.count == 3)

        let sentence = try #require(error.errorDescription)
        #expect(sentence.contains(typo))
        #expect(sentence.contains(Self.frontierID))
    }

    /// The refusal must not be a fallback in disguise: nothing is returned and the registry is unchanged.
    @Test("T-MD-02 nothing is substituted for an unknown name, not even the nearest one")
    func anUnknownNameNeverFallsBack() throws {
        let registry = try Self.registry()
        var resolved: AIModelDeclaration?
        do {
            resolved = try registry.resolve("acme-frontier-5-4")
        } catch {
            resolved = nil
        }
        #expect(resolved == nil)
        #expect(!registry.declares("acme-frontier-5-4"))
        #expect(registry.declaredIDs.count == 4, "a failed lookup declares nothing")
    }

    @Test("T-MD-02 a name nothing resembles is still refused, and says so plainly")
    func anEmptyRegistryRefusesWithoutSuggesting() throws {
        let empty = try AIModelRegistry(models: [])
        let error = try #require(throws: AIModelRegistryError.self) { try empty.resolve("anything") }
        #expect(error == .unknownModel(name: "anything", closest: []))
        let sentence = try #require(error.errorDescription)
        #expect(sentence.contains("[models.<id>]"), "with nothing to suggest, it names the remedy instead")
    }

    @Test("T-MD-02 the suggestion is by edit distance, and it is stable across runs")
    func suggestionsAreNearestFirstAndDeterministic() {
        let candidates = [Self.balancedID, Self.frontierID, Self.localID]
        #expect(AIModelRegistry.closest(to: "acme-balanced-5-6", among: candidates, limit: 1) == [Self.balancedID])
        #expect(AIModelRegistry.editDistance("abc", "abc") == 0)
        #expect(AIModelRegistry.editDistance("abc", "abd") == 1)
        #expect(AIModelRegistry.editDistance("", "abc") == 3)
        #expect(AIModelRegistry.editDistance("abc", "") == 3)
        #expect(AIModelRegistry.editDistance("kitten", "sitting") == 3)
        #expect(AIModelRegistry.closest(to: "zzz", among: ["bbb", "aaa"], limit: 2) == ["aaa", "bbb"])
    }

    // MARK: - an alias to an undeclared model is refused at construction

    @Test("T-MD-03 an alias pointing at an undeclared model is refused when the registry is built")
    func anAliasToAnUndeclaredModelIsRefusedAtConstruction() throws {
        let error = try #require(throws: AIModelRegistryError.self) {
            try AIModelRegistry(
                models: [try Self.frontier(), try Self.balanced()],
                aliases: ["frontier": Self.frontierID, "fast": "acme-swift-5-5"])
        }
        guard case .aliasToUndeclaredModel(let alias, let target, let closest) = error else {
            Issue.record("expected .aliasToUndeclaredModel, got \(error)")
            return
        }
        #expect(alias == "fast")
        #expect(target == "acme-swift-5-5")
        #expect(!closest.isEmpty)
        let sentence = try #require(error.errorDescription)
        #expect(sentence.contains("fast"))
        #expect(sentence.contains("acme-swift-5-5"))
    }

    @Test("T-MD-03 an alias that shadows a declared id is refused rather than given a precedence rule")
    func anAliasMayNotShadowADeclaredId() throws {
        let error = try #require(throws: AIModelRegistryError.self) {
            try AIModelRegistry(models: [try Self.frontier(), try Self.balanced()],
                                aliases: [Self.frontierID: Self.balancedID])
        }
        #expect(error == .aliasShadowsDeclaredModel(alias: Self.frontierID))
    }

    /// A retired model keeps its row for telemetry and carries no alias: an alias is an offer.
    @Test("T-MD-03 an alias pointing at a retired model is refused")
    func anAliasMayNotPointAtARetiredModel() throws {
        let error = try #require(throws: AIModelRegistryError.self) {
            try AIModelRegistry(
                models: [try Self.frontier(), try Self.withdrawn()],
                aliases: ["frontier": Self.withdrawnID])
        }
        #expect(error == .aliasToRetiredModel(alias: "frontier", target: Self.withdrawnID))
        let sentence = try #require(error.errorDescription)
        #expect(sentence.contains("retired"))
    }

    @Test("T-MD-03 two models claiming one id are refused")
    func aDuplicateIdIsRefused() throws {
        let error = try #require(throws: AIModelRegistryError.self) {
            try AIModelRegistry(models: [try Self.frontier(), try Self.frontier()])
        }
        #expect(error == .duplicateModel(id: Self.frontierID))
    }

    @Test("T-MD-03 a blank alias name is refused")
    func aBlankAliasNameIsRefused() throws {
        let error = try #require(throws: AIModelRegistryError.self) {
            try AIModelRegistry(models: [try Self.frontier()], aliases: ["  ": Self.frontierID])
        }
        #expect(error == .blankField(entry: "[aliases]", field: "alias name"))
    }

    // MARK: - a declaration that cannot be meant is refused, naming the entry

    @Test("T-MD-04 an unknown capability is refused naming the entry and listing the known words")
    func anUnknownCapabilityIsRefused() throws {
        let error = try #require(throws: AIModelRegistryError.self) {
            try AIModelDeclaration(
                id: Self.frontierID, provider: "acme", capabilities: ["completion", "telepathy"],
                contextWindow: 1000)
        }
        #expect(
            error
                == .unknownCapability(
                    entry: Self.frontierID, value: "telepathy", known: AIModelCapability.vocabulary))
        let sentence = try #require(error.errorDescription)
        #expect(sentence.contains(Self.frontierID), "a refusal that does not name the entry cannot be acted on")
        #expect(sentence.contains("telepathy"))
        #expect(sentence.contains("completion"), "the remedy lists the vocabulary")
    }

    @Test("T-MD-04 every capability word AIKit knows is accepted, and the vocabulary is the one it prints")
    func theCapabilityVocabularyIsClosedAndComplete() throws {
        for capability in AIModelCapability.allCases {
            #expect(try AIModelCapability.named(capability.rawValue, entry: "entry") == capability)
            #expect(AIModelCapability.vocabulary.contains(capability.rawValue))
        }
        #expect(AIModelCapability.allCases.count == 5)
    }

    @Test(
        "T-MD-04 a non-positive context or output budget is refused naming the entry",
        arguments: [0, -1, -131_072])
    func aNonPositiveBudgetIsRefused(_ value: Int) throws {
        let context = try #require(throws: AIModelRegistryError.self) {
            try AIModelDeclaration(
                id: Self.localID, provider: "studio", capabilities: [.completion], contextWindow: value)
        }
        #expect(context == .nonPositiveBudget(entry: Self.localID, field: "context_window", value: value))
        #expect(try #require(context.errorDescription).contains(Self.localID))

        let output = try #require(throws: AIModelRegistryError.self) {
            try AIModelDeclaration(
                id: Self.localID, provider: "studio", capabilities: [.completion], contextWindow: 1000,
                maxOutputTokens: value)
        }
        #expect(output == .nonPositiveBudget(entry: Self.localID, field: "max_output_tokens", value: value))
        #expect(try #require(output.errorDescription).contains(Self.localID))
    }

    @Test("T-MD-04 a blank id or provider, and an empty capability list, are refused")
    func theRequiredFieldsAreRequired() throws {
        let blankID = try #require(throws: AIModelRegistryError.self) {
            try AIModelDeclaration(id: "   ", provider: "acme", capabilities: [.completion], contextWindow: 1000)
        }
        #expect(blankID == .blankField(entry: AIModelDeclaration.anonymousEntry, field: "id"))

        let blankProvider = try #require(throws: AIModelRegistryError.self) {
            try AIModelDeclaration(id: Self.localID, provider: "", capabilities: [.completion], contextWindow: 1000)
        }
        #expect(blankProvider == .blankField(entry: Self.localID, field: "provider"))

        let noCapabilities = try #require(throws: AIModelRegistryError.self) {
            try AIModelDeclaration(id: Self.localID, provider: "studio", capabilities: [], contextWindow: 1000)
        }
        #expect(noCapabilities == .noCapabilities(entry: Self.localID))
    }

    /// `reasoning = true` and `capabilities = [..., "reasoning"]` are two spellings of one fact, so a
    /// disagreement is refused and never resolved by picking one.
    @Test("T-MD-04 a reasoning flag that contradicts the capability list is refused, both ways round")
    func theReasoningFlagMustAgreeWithTheCapabilities() throws {
        let flagWithoutCapability = try #require(throws: AIModelRegistryError.self) {
            try AIModelDeclaration(
                id: Self.frontierID, provider: "acme", capabilities: [.completion], contextWindow: 1000,
                reasoning: true)
        }
        #expect(flagWithoutCapability == .reasoningContradiction(entry: Self.frontierID, flag: true))

        let capabilityWithoutFlag = try #require(throws: AIModelRegistryError.self) {
            try AIModelDeclaration(
                id: Self.frontierID, provider: "acme", capabilities: [.completion, .reasoning],
                contextWindow: 1000, reasoning: false)
        }
        #expect(capabilityWithoutFlag == .reasoningContradiction(entry: Self.frontierID, flag: false))
    }

    @Test("T-MD-04 a negative rate is refused; a free one is not")
    func aNegativeRateIsRefused() throws {
        let error = try #require(throws: AIModelRegistryError.self) {
            try AIModelDeclaration(
                id: Self.balancedID, provider: "acme", capabilities: [.completion], contextWindow: 1000,
                price: AIModelPrice(inputPerMTok: -1, outputPerMTok: 5))
        }
        #expect(error == .negativePrice(entry: Self.balancedID, field: "input_per_mtok", value: -1))

        let free = try AIModelDeclaration(
            id: Self.localID, provider: "studio", capabilities: [.completion], contextWindow: 1000,
            price: AIModelPrice(inputPerMTok: 0, outputPerMTok: 0))
        #expect(free.price == AIModelPrice(inputPerMTok: 0, outputPerMTok: 0))
    }

    /// The decoder is the same code path as the typed initializer, so a document cannot carry what the seam
    /// refuses. The payload is minted from ``ModelTableFixture``, which also pins the snake_case wire keys.
    @Test("T-MD-04 decoding runs the same validation, and a declaration round-trips to the same bytes")
    func decodingValidatesAndRoundTrips() throws {
        let minted = try Self.codec.encode(ModelTableFixture())
        let decoded = try Self.codec.decode(AIModelDeclaration.self, from: minted)
        #expect(decoded == (try Self.frontier()))
        #expect(decoded.capabilities.sortedRawValues == ["completion", "reasoning", "tools"])

        let reDecoded = try Self.codec.decode(AIModelDeclaration.self, from: try Self.codec.encode(decoded))
        #expect(reDecoded == decoded, "re-encoding a declaration yields the declaration again")

        var broken = ModelTableFixture()
        broken.contextWindow = 0
        let payload = try Self.codec.encode(broken)
        #expect(
            throws: AIModelRegistryError.nonPositiveBudget(
                entry: Self.frontierID, field: "context_window", value: 0)
        ) {
            try Self.codec.decode(AIModelDeclaration.self, from: payload)
        }

        var unknown = ModelTableFixture()
        unknown.capabilities = ["completion", "telepathy"]
        unknown.reasoning = false
        let unknownPayload = try Self.codec.encode(unknown)
        #expect(
            throws: AIModelRegistryError.unknownCapability(
                entry: Self.frontierID, value: "telepathy", known: AIModelCapability.vocabulary)
        ) {
            try Self.codec.decode(AIModelDeclaration.self, from: unknownPayload)
        }
    }

    // MARK: - the source ratchet

    /// If a vendor's model id can be written in these three files the stale-alias failure comes back, so the
    /// scan is by text: a literal that compiles is what a build cannot complain about.
    @Test("T-MD-05 the registry source carries no vendor model-id literal")
    func theRegistrySourceNamesNoModelId() throws {
        var offenders: [String] = []
        var scanned = 0
        for file in Self.registrySourceFiles {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.isEmpty, "\(file.lastPathComponent) read as empty — the scan would pass on nothing")
            scanned += 1
            offenders += Self.vendorIdLiterals(in: text).map { "\(file.lastPathComponent): \($0)" }
        }
        #expect(scanned == 3, "the three registry files were read, not a subset of them")
        #expect(
            offenders.isEmpty,
            """
            A vendor model-id literal is back in the registry source: \(offenders).
            Model ids are data (BR-MD-01) — declare them in providers.toml, never here.
            """
        )
    }

    @Test("T-MD-05 the scanner catches a planted literal and spares the words around it")
    func theRatchetBites() {
        #expect(Self.vendorIdLiterals(in: "let id = \"claude-opus-5-5\"") == ["claude-"])
        #expect(Self.vendorIdLiterals(in: "case gpt52 = \"gpt-5-2\"") == ["gpt-"])
        #expect(Self.vendorIdLiterals(in: "\"gemini-3-pro\"") == ["gemini-"])
        #expect(Self.vendorIdLiterals(in: "// anthropic, openai and google models are data").isEmpty)
        #expect(Self.vendorIdLiterals(in: "the gpt family").isEmpty, "the prefix is the id's hyphen, not the word")
    }

    /// The three registry files, named rather than globbed so a fourth is a deliberate edit here.
    private static var registrySourceFiles: [URL] {
        let models = TestPackagePaths.packageRoot().appending(
            components: "Sources", "AIKit", "Models", directoryHint: .isDirectory)
        return ["AIModelCapability.swift", "AIModelDeclaration.swift", "AIModelRegistry.swift"]
            .map { models.appending(path: $0) }
    }

    /// A vendor id is the family prefix with its hyphen: `claude-opus-5-5` is an id, `anthropic` a provider.
    private static func vendorIdLiterals(in text: String) -> [String] {
        ["claude-", "gpt-", "gemini-"].filter { text.contains($0) }
    }

    // MARK: - Codec

    /// The fleet codec, never a bare `JSONDecoder()`.
    private static var codec: any JSONCoding { JSONCodec() }
}

/// One `[models.<id>]` table as a document writes it, with no validation, so a test can mint a payload the
/// typed seam would refuse. Its keys are spelled out here so a renamed key in the declaration is caught.
private struct ModelTableFixture: Encodable {
    var id = AIModelRegistryTests.frontierID
    var provider = "acme"
    var capabilities = ["reasoning", "completion", "tools"]
    var contextWindow = 1_000_000
    var maxOutputTokens: Int? = 128_000
    var reasoning = true
    var price: AIModelPrice? = AIModelPrice(inputPerMTok: 5.0, outputPerMTok: 25.0)

    enum CodingKeys: String, CodingKey {
        case id
        case provider
        case capabilities
        case contextWindow = "context_window"
        case maxOutputTokens = "max_output_tokens"
        case reasoning
        case price
    }
}
