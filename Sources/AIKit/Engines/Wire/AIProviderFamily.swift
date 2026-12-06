import Foundation

/// What an AI provider is, and for an HTTP one which protocol its server speaks.
public enum AIProviderFamily: String, Sendable, Codable, CaseIterable {

    /// `POST /v1/chat/completions` — OpenAI, LM Studio, Ollama, any proxy.
    case openAIChat = "openai-chat"
    /// `POST /v1/responses` — OpenAI's newer surface.
    case openAIResponses = "openai-responses"
    /// `POST /v1/messages` — Anthropic, and LM Studio's Anthropic-compatible
    /// surface.
    case anthropicMessages = "anthropic-messages"
    /// `POST /api/v1/chat` — LM Studio's own API.
    case lmStudioNative = "lmstudio-native"

    /// A CLI run as a subprocess (`CLISubprocessProvider`). macOS and Linux.
    case cliSubprocess = "cli-subprocess"
    /// MLX in-process on the device (`AIKitMLX`).
    case mlxInProcess = "mlx-in-process"
    /// Core ML on the device (`CoreMLEngine`).
    case coreML = "coreml"

    /// The four families reached over HTTP, in the order they are declared.
    public static let httpFamilies: [AIProviderFamily] = [
        .openAIChat, .openAIResponses, .anthropicMessages, .lmStudioNative,
    ]

    /// The three families served on the host itself rather than over a wire.
    public static let localFamilies: [AIProviderFamily] = [.cliSubprocess, .mlxInProcess, .coreML]

    /// Whether this family is served by ``HTTPAIProvider``.
    public var isHTTP: Bool { Self.httpFamilies.contains(self) }

    /// Whether a `[[providers]]` row of this family carries ``AICLISubprocessOptions`` beyond the common fields.
    public var carriesCLIOptions: Bool { self == .cliSubprocess }

    /// Human-readable name, for `shi providers discover` output and errors.
    public var displayName: String {
        switch self {
        case .openAIChat: "OpenAI chat completions"
        case .openAIResponses: "OpenAI responses"
        case .anthropicMessages: "Anthropic messages"
        case .lmStudioNative: "LM Studio native"
        case .cliSubprocess: "CLI subprocess"
        case .mlxInProcess: "MLX in-process"
        case .coreML: "Core ML"
        }
    }

    /// The codec that translates ``AIRequest`` onto this family's wire, and the reply back.
    func codec() throws(AIKitError) -> any WireCodec {
        switch self {
        case .openAIChat: OpenAIChatCodec()
        case .openAIResponses: OpenAIResponsesCodec()
        case .anthropicMessages: AnthropicMessagesCodec()
        case .lmStudioNative: LMStudioNativeCodec()
        case .cliSubprocess, .mlxInProcess, .coreML:
            throw .engineUnavailable(
                "\(displayName) is a local family and has no wire codec: it is served by its own provider"
            )
        }
    }

    /// Reads the family a settings `kind` names, accepting the spellings already written in operators'
    /// `providers.toml`.
    public init?(kind: String) {
        let normalised = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalised {
        case "openai-compatible", "openai", "lmstudio", "ollama",
            "mistral", AIProviderID.mistralLaPlateforme.rawValue, AIProviderID.mistralRsLocal.rawValue:
            self = .openAIChat
        case "anthropic":
            self = .anthropicMessages
        default:
            guard let parsed = AIProviderFamily(rawValue: normalised) else { return nil }
            self = parsed
        }
    }
}
