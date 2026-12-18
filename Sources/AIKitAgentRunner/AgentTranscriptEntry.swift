import Foundation

/// One line of what an agent run did: the prompt, each answer, each tool call and what came back.
public struct AgentTranscriptEntry: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable {
        case prompt
        case assistant
        case toolCall
        case toolResult
        case toolError
        case error
    }

    /// A transcript entry is evidence, not a copy of a repository; a longer detail is cut and the cut is announced.
    public static let maxDetailCharacters = 8000

    public let kind: Kind
    /// The tool's name for the tool kinds, nil otherwise.
    public let name: String?
    public let detail: String
    public let at: Date

    public init(kind: Kind, name: String? = nil, detail: String, at: Date = Date()) {
        self.kind = kind
        self.name = name
        self.detail = Self.truncated(detail)
        self.at = at
    }

    static func truncated(_ text: String) -> String {
        guard text.count > maxDetailCharacters else { return text }
        let dropped = text.count - maxDetailCharacters
        return String(text.prefix(maxDetailCharacters)) + "\n… truncated \(dropped) characters"
    }
}
