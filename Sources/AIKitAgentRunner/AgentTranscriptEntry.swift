import AIKit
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

    /// Cuts an over-long detail through AIKit's one trimmer, keeping this entry's own wording.
    ///
    /// A transcript entry and a tool result carried into a model's context are cut for different reasons and say
    /// different things about it, but there is one mechanism: ``TrimmedText``.
    static func truncated(_ text: String) -> String {
        TrimmedText.trimming(text, to: maxDetailCharacters) { dropped, _ in
            "\n… truncated \(dropped) characters"
        }.text
    }
}
