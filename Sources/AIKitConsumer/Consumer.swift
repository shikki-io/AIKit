import AIKit
import CoreKit
import Foundation

/// Proves AIKit is usable from a plain consumer on every platform the manifest declares.
enum AIKitConsumer {
    /// The limits a tool loop runs under, constructed through the public initialiser.
    static func defaultLoopLimits() -> ToolLoopLimits { ToolLoopLimits() }

    /// Round-trips a journal entry through the public `Codable` door.
    static func decodeJournalEntry(from data: Data) throws -> ToolJournalEntry {
        try JSONCodec().decode(ToolJournalEntry.self, from: data)
    }
}
