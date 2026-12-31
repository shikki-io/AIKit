import Foundation

// MARK: - AICLIPromptDelivery

/// How a CLI-backed provider receives its prompt.
public enum AICLIPromptDelivery: String, Sendable, Codable, Equatable, CaseIterable {
    /// Piped to the child on stdin. `args_template` carries no `{prompt}`.
    case stdin
    /// Rendered into `args_template` at `{prompt}`.
    case argv

    /// What `{prompt}` becomes when a provider's arguments are BUILT, to be replaced with the real
    /// prompt when it RUNS.
    public static let promptToken = "\u{1}aikit.prompt\u{1}"
}
