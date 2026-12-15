import Foundation

// MARK: - AIModelRegistryError
//
// Spec `model-ids-live-in-data-not-in-aikit-2026-12-15` (c6411128), W1,
// BR-MD-02: an unknown model or alias is a configuration error, named, with
// the closest declared id — and NEVER a silent fall back to another model.
//
// Its own error type rather than a case on `AIKitError`: every value here is a
// fact about a CONFIGURATION DOCUMENT, decided before a request exists, while
// `AIKitError` is the vocabulary of asking a provider something — and
// `FallbackEligibility` switches over that vocabulary to decide whether to try
// the next provider. A misspelt model id has no next provider; it has a line
// to fix.

/// Why a model declaration, an alias, or a lookup was refused.
///
/// Every case names the entry it came from, and ``errorDescription`` states the
/// remedy. None of them is recoverable by trying something else: a model the
/// operator did not declare is a line to write, not a provider to retry.
public enum AIModelRegistryError: Error, LocalizedError, Equatable, Sendable {

    /// Nothing is declared under `name`, and nothing was substituted for it.
    /// `closest` holds the nearest declared ids, for the remedy.
    case unknownModel(name: String, closest: [String])

    /// Two `[models.<id>]` tables claim the same id.
    case duplicateModel(id: String)

    /// An alias points at a model nobody declared (BR-MD-03).
    case aliasToUndeclaredModel(alias: String, target: String, closest: [String])

    /// An alias has the same name as a declared model id, so a lookup of that
    /// name has two answers. Refused at construction rather than resolved by a
    /// precedence rule nobody would remember.
    case aliasShadowsDeclaredModel(alias: String)

    /// An alias points at a withdrawn model (BR-MD-07): retired models stay
    /// resolvable by id for telemetry, and carry no alias.
    case aliasToRetiredModel(alias: String, target: String)

    /// A `capabilities = [...]` list carries a word this kit does not know.
    case unknownCapability(entry: String, value: String, known: String)

    /// A `[models.<id>]` table declares no capability at all.
    case noCapabilities(entry: String)

    /// A context window or output budget that is zero or negative.
    case nonPositiveBudget(entry: String, field: String, value: Int)

    /// A required field was written empty.
    case blankField(entry: String, field: String)

    /// `reasoning` and the `reasoning` capability disagree — two spellings of
    /// one fact, so the kit refuses rather than picking one.
    case reasoningContradiction(entry: String, flag: Bool)

    /// A price field is below zero.
    case negativePrice(entry: String, field: String, value: Double)

    public var errorDescription: String? {
        switch self {
        case .unknownModel(let name, let closest):
            "No model '\(name)' is declared, and nothing was used in its place. \(Self.remedy(closest: closest))"
        case .duplicateModel(let id):
            "Two models are declared as '\(id)'. Remedy: one [models.\(id)] table, or give one of them its own id."
        case .aliasToUndeclaredModel(let alias, let target, let closest):
            "The alias '\(alias)' points at '\(target)', which no [models.<id>] table declares. "
                + "An alias resolves in ONE hop, to a declared model. \(Self.remedy(closest: closest))"
        case .aliasShadowsDeclaredModel(let alias):
            "The alias '\(alias)' has the same name as a declared model, so '\(alias)' would have two meanings. "
                + "Remedy: rename the alias, or drop it and use the id."
        case .aliasToRetiredModel(let alias, let target):
            "The alias '\(alias)' points at '\(target)', which is retired. A retired model stays resolvable by its "
                + "id so stored rows still price, and carries no alias. Remedy: point '\(alias)' at a current model."
        case .unknownCapability(let entry, let value, let known):
            "\(entry): '\(value)' is not a capability AIKit knows. Write one of: \(known)."
        case .noCapabilities(let entry):
            "\(entry): the model declares no capability, so nothing would ever route to it. "
                + "Remedy: write capabilities = [\"completion\"], or whatever it actually does."
        case .nonPositiveBudget(let entry, let field, let value):
            "\(entry): \(field) is \(value). It is a number of tokens, so it must be above zero."
        case .blankField(let entry, let field):
            "\(entry): \(field) is empty. Remedy: write it, or remove the entry."
        case .reasoningContradiction(let entry, let flag):
            "\(entry): reasoning = \(flag) but the capabilities list "
                + (flag ? "does not carry" : "carries") + " '\(AIModelCapability.reasoning.rawValue)'. "
                + "They are two spellings of one fact — make them agree."
        case .negativePrice(let entry, let field, let value):
            "\(entry): price.\(field) is \(value). A rate is USD per million tokens: zero is free, below zero is "
                + "not a price."
        }
    }

    /// The "did you mean" half of a refusal. Says so plainly when there is
    /// nothing to suggest, rather than printing an empty list.
    private static func remedy(closest: [String]) -> String {
        guard !closest.isEmpty else { return "Remedy: declare it as a [models.<id>] table." }
        return "Closest declared: \(closest.joined(separator: ", "))."
    }
}

// MARK: - AIModelRegistry
//
// Spec `model-ids-live-in-data-not-in-aikit-2026-12-15` (c6411128), W1,
// BR-MD-01, BR-MD-02, BR-MD-03, BR-MD-04.
//
// THE REGISTRY IS DATA. It is built from declarations and an alias table that
// arrive from `providers.toml`, and it is INJECTED — there is deliberately no
// `static let default`, because a default would be a model list living in
// AIKit again, which is the whole failure this spec removes.
//
// Everything it refuses, it refuses AT CONSTRUCTION where it can: a duplicate
// id, an alias with no model, an alias that shadows an id, an alias to a
// retired model. A lookup can then fail for exactly one reason — nobody
// declared that name — and it fails LOUDLY (BR-MD-02).

/// Resolves a model name or alias to the declaration behind it.
///
/// Resolution is SINGLE-HOP (BR-MD-03): an id answers for itself, an alias
/// answers with the declaration of the id it names, and an alias whose target
/// is another alias is not a chain to follow — it is refused when the registry
/// is built.
public struct AIModelRegistry: Sendable, Equatable {

    private let declarations: [String: AIModelDeclaration]
    private let aliases: [String: String]

    /// Every declared id, sorted, retired ones included — a retired model stays
    /// resolvable (BR-MD-07).
    public let declaredIDs: [String]

    /// Builds a registry, refusing a declaration set that cannot be resolved
    /// unambiguously.
    ///
    /// - Parameters:
    ///   - models: the `[models.<id>]` tables, already validated by
    ///     ``AIModelDeclaration``.
    ///   - aliases: the `[aliases]` table, `alias → declared id`.
    /// - Throws: ``AIModelRegistryError``.
    public init(models: [AIModelDeclaration], aliases: [String: String] = [:]) throws(AIModelRegistryError) {
        var byID: [String: AIModelDeclaration] = [:]
        for model in models {
            let alreadyThere = byID.updateValue(model, forKey: model.id)
            guard alreadyThere == nil else { throw .duplicateModel(id: model.id) }
        }
        let ids = byID.keys.sorted()

        // Sorted, so a document with two bad aliases is refused on the same one
        // every run: a refusal that moves between runs cannot be fixed.
        for alias in aliases.keys.sorted() {
            try Self.refuseUnresolvable(alias: alias, target: aliases[alias] ?? "", among: byID, ids: ids)
        }

        declarations = byID
        self.aliases = aliases
        declaredIDs = ids
    }

    /// Resolves `nameOrAlias` to its declaration, in one hop.
    ///
    /// - Throws: ``AIModelRegistryError/unknownModel(name:closest:)`` when
    ///   nothing is declared under that name. Nothing is ever substituted
    ///   (BR-MD-02).
    public func resolve(_ nameOrAlias: String) throws(AIModelRegistryError) -> AIModelDeclaration {
        if let declared = declarations[nameOrAlias] { return declared }
        if let target = aliases[nameOrAlias], let declared = declarations[target] { return declared }
        throw .unknownModel(name: nameOrAlias, closest: Self.closest(to: nameOrAlias, among: declaredIDs))
    }

    /// Whether `nameOrAlias` resolves, without building a refusal for it.
    public func declares(_ nameOrAlias: String) -> Bool {
        (try? resolve(nameOrAlias)) != nil
    }

    /// The alias names this registry carries, sorted.
    public var aliasNames: [String] { aliases.keys.sorted() }

    /// The models that declare `capability`, by id, retired ones EXCLUDED — a
    /// withdrawn model is resolvable but never offered (BR-MD-07).
    ///
    /// This is how a caller asks for what it needs (BR-MD-04): a capability,
    /// never a model family.
    public func models(providing capability: AIModelCapability) -> [AIModelDeclaration] {
        declaredIDs
            .compactMap { declarations[$0] }
            .filter { !$0.retired && $0.declares(capability) }
    }

    // MARK: - Construction refusals

    private static func refuseUnresolvable(
        alias: String,
        target: String,
        among byID: [String: AIModelDeclaration],
        ids: [String]
    ) throws(AIModelRegistryError) {
        guard !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .blankField(entry: "[aliases]", field: "alias name")
        }
        guard byID[alias] == nil else { throw .aliasShadowsDeclaredModel(alias: alias) }
        guard let declared = byID[target] else {
            throw .aliasToUndeclaredModel(alias: alias, target: target, closest: closest(to: target, among: ids))
        }
        guard !declared.retired else { throw .aliasToRetiredModel(alias: alias, target: target) }
    }

    // MARK: - "Did you mean"

    /// The `limit` declared ids nearest to `name` by edit distance, nearest
    /// first, ties broken alphabetically so the suggestion is the same on every
    /// run.
    ///
    /// No distance CEILING on purpose: a refusal that suggests nothing is a
    /// refusal the operator has to go and look things up for, and the registry
    /// is the thing that knows the list.
    static func closest(to name: String, among candidates: [String], limit: Int = 3) -> [String] {
        candidates
            .map { (id: $0, distance: editDistance(name, $0)) }
            .sorted { ($0.distance, $0.id) < ($1.distance, $1.id) }
            .prefix(limit)
            .map(\.id)
    }

    /// Levenshtein distance, two rows rather than a full matrix.
    static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        guard !left.isEmpty else { return right.count }
        guard !right.isEmpty else { return left.count }

        var previous = Array(0...right.count)
        var current = previous
        for row in 1...left.count {
            current[0] = row
            for column in 1...right.count {
                let substitution = previous[column - 1] + (left[row - 1] == right[column - 1] ? 0 : 1)
                current[column] = min(previous[column] + 1, current[column - 1] + 1, substitution)
            }
            previous = current
        }
        return previous[right.count]
    }
}
