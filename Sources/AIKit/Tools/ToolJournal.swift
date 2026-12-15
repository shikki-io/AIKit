import CoreKit
import Foundation

// MARK: - ToolJournalEntry

/// One tool call and what came back, recorded so a session is auditable without NATS (BR-TL-09).
public struct ToolJournalEntry: Sendable, Codable, Equatable {
    public let at: Date
    public let iteration: Int
    public let callID: String
    /// The server's name for the tool, or the name the model asked for when the loop does not carry it.
    public let tool: String
    public let clientID: String?
    /// The arguments exactly as the model wrote them.
    public let arguments: String
    /// What went back to the model as the tool's result.
    public let result: String
    public let isError: Bool
    public let durationMs: Int
}

// MARK: - ToolJournal

/// Where the loop records every call.
public protocol ToolJournal: Sendable {
    func record(_ entry: ToolJournalEntry) async
}

/// A journal that keeps its entries in memory, for a test or a short session.
public actor InMemoryToolJournal: ToolJournal {
    public private(set) var entries: [ToolJournalEntry] = []

    public init() {}

    public func record(_ entry: ToolJournalEntry) {
        entries.append(entry)
    }
}

/// A journal that appends one JSON line per call to a file, so a session can be read after the process is gone.
public actor FileToolJournal: ToolJournal {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func record(_ entry: ToolJournalEntry) {
        guard let line = try? JSONCodec().encode(entry) else { return }
        var bytes = line
        bytes.append(0x0A)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: bytes)
            } else {
                try bytes.write(to: url, options: .atomic)
            }
        } catch {
            // A journal that cannot write must not stop the session it audits; the failed append is the only loss.
        }
    }
}
