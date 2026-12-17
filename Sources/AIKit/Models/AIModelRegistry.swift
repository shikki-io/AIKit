import Foundation

// MARK: - AIModelRegistryError

/// Why a model declaration, an alias or a lookup was refused. Every case names its entry and
/// ``errorDescription`` states the remedy; none is recoverable by trying something else.
public enum AIModelRegistryError: Error, LocalizedError, Equatable, Sendable {

    /// Nothing is declared under `name`, and nothing was substituted for it.
    /// `closest` holds the nearest declared ids, for the remedy.
    case unknownModel(name: String, closest: [String])

    /// Two `[models.<id>]` tables claim the same id.
    case duplicateModel(id: String)

    /// An alias points at a model nobody declared.
    case aliasToUndeclaredModel(alias: String, target: String, closest: [String])

    /// An alias has the same name as a declared model id, so a lookup of that name has two answers.
    case aliasShadowsDeclaredModel(alias: String)

    /// An alias points at a withdrawn model: retired models stay resolvable by id and carry no alias.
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

    /// A `vision-embedding` model declares no `[models.<id>.source]`.
    case missingSource(entry: String)

    /// A source checksum that is not 64 hex digits.
    case badChecksum(entry: String, value: String)

    /// A source size that is zero or negative.
    case nonPositiveSize(entry: String, value: Int64)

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
        case .missingSource(let entry):
            "\(entry): a vision-embedding model runs locally but declares no [models.\"\(entry)\".source]. "
                + "Remedy: add repo, file, sha256 and size_bytes."
        case .badChecksum(let entry, let value):
            "\(entry): source.sha256 '\(value)' is not 64 hex digits. Remedy: copy it from the repository's file page."
        case .nonPositiveSize(let entry, let value):
            "\(entry): source.size_bytes is \(value). It is the file's size in bytes, so it must be above zero."
        case .negativePrice(let entry, let field, let value):
            "\(entry): price.\(field) is \(value). A rate is USD per million tokens: zero is free, below zero is "
                + "not a price."
        }
    }

    /// The "did you mean" half of a refusal, saying so plainly when there is nothing to suggest.
    private static func remedy(closest: [String]) -> String {
        guard !closest.isEmpty else { return "Remedy: declare it as a [models.<id>] table." }
        return "Closest declared: \(closest.joined(separator: ", "))."
    }
}

// MARK: - AIModelRegistry

/// Resolves a model name or alias to its declaration in one hop; an alias whose target is another
/// alias is refused when the registry is built.
public struct AIModelRegistry: Sendable, Equatable {

    private let declarations: [String: AIModelDeclaration]
    private let aliases: [String: String]

    /// Every declared id, sorted, retired ones included.
    public let declaredIDs: [String]

    /// Builds a registry from validated declarations and an `alias → id` table, throwing
    /// ``AIModelRegistryError`` for a set that cannot be resolved unambiguously.
    public init(models: [AIModelDeclaration], aliases: [String: String] = [:]) throws(AIModelRegistryError) {
        var byID: [String: AIModelDeclaration] = [:]
        for model in models {
            let alreadyThere = byID.updateValue(model, forKey: model.id)
            guard alreadyThere == nil else { throw .duplicateModel(id: model.id) }
        }
        let ids = byID.keys.sorted()

        for alias in aliases.keys.sorted() {
            try Self.refuseUnresolvable(alias: alias, target: aliases[alias] ?? "", among: byID, ids: ids)
        }

        declarations = byID
        self.aliases = aliases
        declaredIDs = ids
    }

    /// Resolves `nameOrAlias` to its declaration in one hop, throwing
    /// ``AIModelRegistryError/unknownModel(name:closest:)`` and never substituting another model.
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

    /// The models that declare `capability`, by id, retired ones excluded: a withdrawn model resolves
    /// but is never offered.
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

    /// The `limit` declared ids nearest to `name` by edit distance, ties broken alphabetically, with no
    /// distance ceiling so a refusal always has something to suggest.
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
