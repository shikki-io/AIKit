import Foundation

// MARK: - AIProviderID

/// Stable identifier for an AI provider in the routing layer.
public enum AIProviderID: String, CaseIterable, Codable, Sendable, Hashable {
    // MARK: Cloud
    case claudeCode = "claude-code"
    case claudeApi = "claude-api"
    case openaiApi = "openai-api"
    case mistralLaPlateforme = "mistral-la-plateforme"
    case groq = "groq"
    case together = "together"
    case fireworks = "fireworks"
    case deepinfra = "deepinfra"
    // MARK: Cloud (CN-jurisdiction)
    case deepseekApi = "deepseek-api"
    case qwenDashScope = "qwen-dashscope"
    case moonshotKimi = "moonshot-kimi"
    case zhipuGlm = "zhipu-glm"

    // MARK: Local (Swift-native preferred per swift-empire memory)
    case mlxLocal = "mlx-local"
    case llamaSwift = "llama-swift"

    // MARK: Local (Swift-bridged HTTP)
    case ollamaLocal = "ollama-local"
    case mistralRsLocal = "mistralrs-local"
    case llamacppLocal = "llamacpp-local"
}
