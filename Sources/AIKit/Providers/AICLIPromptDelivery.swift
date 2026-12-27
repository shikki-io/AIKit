import Foundation

// MARK: - AICLIPromptDelivery

/// How a CLI-backed provider receives its prompt.
///
/// Most CLIs read a piped prompt, which is the default and the safer one: it
/// cannot collide with the binary's own flags and carries no argument-length
/// limit. Some take the prompt as an argument instead (`claude -p <prompt>`)
/// and quietly IGNORE a piped one — which surfaces as an empty answer rather
/// than as a misuse, so the choice is declared rather than guessed.
public enum AICLIPromptDelivery: String, Sendable, Codable, Equatable, CaseIterable {
    /// Piped to the child on stdin. `args_template` carries no `{prompt}`.
    case stdin
    /// Rendered into `args_template` at `{prompt}`.
    case argv

    /// What `{prompt}` becomes when a provider's arguments are BUILT, to be
    /// replaced with the real prompt when it RUNS.
    ///
    /// Arguments are rendered once per provider; the prompt differs per call,
    /// so it cannot be baked in. The token is control characters precisely
    /// because no plausible argument contains them.
    public static let promptToken = "\u{1}aikit.prompt\u{1}"
}
