import AIKit
import CoreKit
import Foundation

/// Proves AIKit is usable from a plain consumer on every platform the manifest declares.
///
/// A library that merely COMPILES on a platform has not been shown to be usable there: a target builds its
/// own sources, while a consumer resolves the public surface and links it. This target exists so adding
/// tvOS and visionOS to the manifest is checked rather than asserted — the declaration is a promise, and
/// without a consumer nothing on those platforms ever tests it.
///
/// Its members are INTERNAL on purpose. The target exists to link and compile AIKit's public surface, not
/// to add to it — making these public would put them in `AIKitPublicAPI.txt`, growing the very allowlist
/// this repo ratchets, for symbols no client will ever call.
///
/// It deliberately touches only portable API. tvOS and visionOS have no `Process`, no subprocess `FileHandle`
/// and no AppKit, so anything here that needed them would fail the build rather than the review.
enum AIKitConsumer {

    /// The limits a tool loop runs under, constructed through the public initialiser.
    static func defaultLoopLimits() -> ToolLoopLimits { ToolLoopLimits() }

    /// Round-trips a journal entry through the public `Codable` door.
    ///
    /// Chosen as the probe because it is what a real client does — shikki-client reads the journal to show
    /// what the model called — and because it exercises decoding rather than only type resolution.
    static func decodeJournalEntry(from data: Data) throws -> ToolJournalEntry {
        try JSONCodec().decode(ToolJournalEntry.self, from: data)
    }
}
