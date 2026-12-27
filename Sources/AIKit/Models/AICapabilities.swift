import Foundation

/// Capability flags for AI providers and models.
public struct AICapabilities: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let textGeneration  = AICapabilities(rawValue: 1 << 0)
    public static let translation     = AICapabilities(rawValue: 1 << 1)
    public static let ocr             = AICapabilities(rawValue: 1 << 2)
    public static let imageGeneration = AICapabilities(rawValue: 1 << 3)
    public static let voiceToText     = AICapabilities(rawValue: 1 << 4)
    public static let textToVoice     = AICapabilities(rawValue: 1 << 5)
    public static let inpainting      = AICapabilities(rawValue: 1 << 6)
    public static let embedding       = AICapabilities(rawValue: 1 << 7)
    public static let vision          = AICapabilities(rawValue: 1 << 8)
    public static let toolUse         = AICapabilities(rawValue: 1 << 9)
    public static let videoGeneration = AICapabilities(rawValue: 1 << 10)

    /// Context-aware synthesis (local-first profile — routes to MLX LLM when available).
    /// Advertised by MLXEngine when loaded in LLM domain on Apple Silicon.
    public static let synthesis       = AICapabilities(rawValue: 1 << 11)

    /// This provider emits its answer in pieces as the model produces them.
    ///
    /// W39, BR-AIL-26. Declaring it is what makes ``AIProvider/stream(request:)``
    /// available: a provider that does not is refused rather than served a
    /// single chunk built from the whole answer, because a caller cannot tell
    /// those apart and the difference is the entire point of streaming.
    public static let streamingOutput = AICapabilities(rawValue: 1 << 12)

    /// This provider accepts input that arrives in pieces, rather than needing
    /// the whole request before it starts.
    ///
    /// W39, BR-AIL-26. Separate from ``streamingOutput`` because the two are
    /// independent: a speech model may take a live microphone and answer once,
    /// and a chat model takes a whole prompt and answers token by token.
    public static let streamingInput  = AICapabilities(rawValue: 1 << 13)
    /// The host can be asked to hold a model resident before it is used.
    /// Declared, never assumed — a provider that cannot warm says so, and a
    /// caller that asked for a warm model is told rather than silently served
    /// a cold one.
    public static let warmUp          = AICapabilities(rawValue: 1 << 14)
}
