import Foundation

/// How much a reasoning model should think before it answers: the OpenAI-compatible `reasoning_effort` field,
/// honoured by servers that take it and ignored by the rest.
public enum AIReasoningEffort: String, Sendable, Codable, Equatable, CaseIterable {
    case low
    case medium
    case high
}
