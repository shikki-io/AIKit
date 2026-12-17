import Foundation

// MARK: - AIModelCapability

/// One thing a declared model can do, as the word written in a `capabilities = [...]` list.
/// A caller asks for a capability, never for a model family.
public enum AIModelCapability: String, CaseIterable, Sendable, Codable, Hashable {

    /// Answers a prompt with text.
    case completion

    /// Turns text into a vector.
    case embedding

    /// Turns audio into text.
    case transcription

    /// Carries a tool list and can answer with a tool call.
    case tools

    /// Thinks before answering, and may separate that thinking from the answer.
    /// Must agree with the declaration's own `reasoning` flag.
    case reasoning

    /// Turns an image into an embedding vector; the model runs locally, so it declares a `source`.
    case visionEmbedding = "vision-embedding"

    /// Every capability this kit knows, in declaration order: the list a remedy prints.
    public static var vocabulary: String {
        allCases.map(\.rawValue).joined(separator: ", ")
    }

    /// Resolves the capability `name` declares in `entry`, refusing an unknown word
    /// and naming where it was written.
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
