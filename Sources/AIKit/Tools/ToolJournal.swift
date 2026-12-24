import CoreKit
import Foundation

// MARK: - ToolJournalEntry

/// One tool call and what came back, recorded so a session is auditable without NATS (BR-TL-09).
///
/// Stored through CoreKit's ``RepositoryProtocol``, keyed by ``id``: an ``InMemoryRepository`` for a test or a short
/// session, ``ToolJournalEntry/files(in:)`` for a directory of one file per call a person can read after the process is
/// gone. No journal type of AIKit's own.
public struct ToolJournalEntry: Sendable, Codable, Equatable, Identifiable {
    public let at: Date
    public let iteration: Int
    public let callID: String
    /// The server's name for the tool, or the name the model asked for when the loop does not carry it.
    public let tool: String
    public let clientID: String?
    /// The arguments exactly as the model wrote them.
    public let arguments: String
    /// The tool's result in full, whatever the conversation carried.
    ///
    /// The journal is evidence and the conversation is context, and since W12 of spec f8a3c2d9 they can differ: a
    /// result longer than ``ToolLoopLimits/maxToolResultCharacters`` is trimmed on its way into `messages` so it
    /// cannot crowd out a local model's window, and is recorded here whole so the trim loses nothing auditable.
    public let result: String
    public let isError: Bool
    public let durationMs: Int

    /// The key the entry is stored under: unique within a run, and sorting by it is call order.
    public var id: String { "\(String(format: "%04d", iteration))-\(callID)" }

    /// Builds an entry.
    ///
    /// Explicit because the implicit memberwise initialiser is internal: without this the type is public,
    /// appears in the public surface, and still cannot be constructed by any consumer — so a client mapping
    /// the journal into its own UI cannot write a test for that mapping.
    public init(
        at: Date, iteration: Int, callID: String, tool: String, clientID: String?, arguments: String,
        result: String, isError: Bool, durationMs: Int
    ) {
        self.at = at
        self.iteration = iteration
        self.callID = callID
        self.tool = tool
        self.clientID = clientID
        self.arguments = arguments
        self.result = result
        self.isError = isError
        self.durationMs = durationMs
    }
}

extension ToolJournalEntry {
    /// A journal of one JSON file per call, under `directory`.
    public static func files(in directory: URL) -> AsyncCacheRepository<ToolJournalEntry> {
        AsyncCacheRepository(
            "tool-journal", invalidateTime: .never, envelope: .raw, naming: .bareId(ext: "json"), codec: JSONCodec(),
            backing: LocalFolderCacheBacking(directory: directory))
    }
}
