import Foundation

/// Text cut to a length, with the cut announced in the text itself.
///
/// A cut that does not announce itself is the worst of both: the reader — a model or an
/// operator reading a transcript — works from a partial payload believing it is whole. So the
/// note is part of the value, and the caller supplies it because the right thing to say
/// depends on who reads it: evidence says how much was dropped, a model's context says how to
/// go and get the rest.
public struct TrimmedText: Sendable, Equatable {

    /// The text to hand on, note included when there was a cut.
    public let text: String

    /// Whether anything was dropped.
    public let wasTrimmed: Bool

    /// How long the text was before the cut.
    public let originalCharacterCount: Int

    /// Cuts `text` to `limit`, appending `note(dropped, total)` when it cuts.
    ///
    /// A `limit` of zero or less trims nothing: a caller that has not sized its budget should
    /// not silently erase its payload.
    public static func trimming(
        _ text: String,
        to limit: Int,
        note: (_ dropped: Int, _ total: Int) -> String
    ) -> TrimmedText {
        let total = text.count
        guard limit > 0, total > limit else {
            return TrimmedText(text: text, wasTrimmed: false, originalCharacterCount: total)
        }
        return TrimmedText(
            text: String(text.prefix(limit)) + note(total - limit, total),
            wasTrimmed: true,
            originalCharacterCount: total
        )
    }

    /// The note a tool result carries into a model's context: how much was dropped, and what to do about it.
    public static func toolResultNote(dropped: Int, total: Int) -> String {
        """

        [result trimmed: \(total) characters in total, the first \(total - dropped) kept, \(dropped) dropped. \
        Call the tool again with a narrower argument to see the rest.]
        """
    }
}
