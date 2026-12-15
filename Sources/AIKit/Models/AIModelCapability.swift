import Foundation

// MARK: - AIModelCapability
//
// Spec `model-ids-live-in-data-not-in-aikit-2026-12-15` (c6411128), W1, BR-MD-04.
//
// WHAT A MODEL CAN DO, TYPED — and the whole of what AIKit knows about any
// model. A caller asks for a capability, never for a model family: asking the
// registry for everything that carries ``AIModelCapability/tools`` is a
// question AIKit can answer about a model it has never heard of, and matching
// a prefix against a vendor's naming scheme is not.
//
// The values below are a CLOSED vocabulary — AIKit's half of the contract. The
// ids they describe are data (BR-MD-01): they arrive from `providers.toml` and
// no string in this file, or in the two beside it, names one.

/// One thing a declared model can do.
///
/// Declared as data, never inferred from a model's name. The raw value is the
/// word written in a `capabilities = [...]` list in `providers.toml`.
public enum AIModelCapability: String, CaseIterable, Sendable, Codable, Hashable {

    /// Answers a prompt with text.
    case completion

    /// Turns text into a vector.
    case embedding

    /// Turns audio into text.
    case transcription

    /// Carries a tool list and can answer with a tool call.
    case tools

    /// Thinks before answering, and may separate that thinking from the answer
    /// (`reasoning_content`). Paired with the declaration's own `reasoning`
    /// flag, which must agree with it — see ``AIModelDeclaration``.
    case reasoning

    /// Every capability this kit knows, in declaration order, as a reader of a
    /// refusal needs them: the list a remedy prints.
    public static var vocabulary: String {
        allCases.map(\.rawValue).joined(separator: ", ")
    }

    /// Resolves the capability `name` declares.
    ///
    /// - Parameters:
    ///   - name: the word as the operator wrote it.
    ///   - entry: the `[models.<id>]` entry it was read from, so a refusal says
    ///     WHERE the unknown word is and not only that one exists.
    /// - Throws: ``AIModelRegistryError/unknownCapability(entry:value:known:)``.
    public static func named(_ name: String, entry: String) throws(AIModelRegistryError) -> AIModelCapability {
        guard let capability = AIModelCapability(rawValue: name) else {
            throw .unknownCapability(entry: entry, value: name, known: vocabulary)
        }
        return capability
    }

    /// Resolves a whole `capabilities = [...]` list, refusing at the first word
    /// this kit does not know.
    public static func named(_ names: [String], entry: String) throws(AIModelRegistryError) -> Set<AIModelCapability> {
        var resolved: Set<AIModelCapability> = []
        for name in names {
            resolved.insert(try named(name, entry: entry))
        }
        return resolved
    }
}

extension Set where Element == AIModelCapability {
    /// The capabilities in a stable order, so a declaration round-trips to the
    /// same bytes it was read from (a `Set` has no order of its own).
    var sortedRawValues: [String] {
        map(\.rawValue).sorted()
    }
}
