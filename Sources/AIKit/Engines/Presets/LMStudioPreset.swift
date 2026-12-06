import NetKit

extension OpenAICompatibleEngine {
    /// Pre-configured for LM Studio local server.
    static func lmStudio(
        baseURL: String = "http://127.0.0.1:1234",
        transport: any AIHTTPTransport
    ) throws(AIKitError) -> OpenAICompatibleEngine {
        try OpenAICompatibleEngine(
            id: "lmstudio",
            displayName: "LM Studio",
            baseURL: baseURL,
            supportedFormats: [.gguf, .mlx, .api],
            transport: transport
        )
    }

    /// Pre-configured for Ollama.
    static func ollama(
        baseURL: String = "http://127.0.0.1:11434",
        transport: any AIHTTPTransport
    ) throws(AIKitError) -> OpenAICompatibleEngine {
        try OpenAICompatibleEngine(
            id: "ollama",
            displayName: "Ollama",
            baseURL: baseURL,
            supportedFormats: [.gguf, .api],
            transport: transport
        )
    }

    /// Pre-configured for OpenAI API.
    static func openAI(
        apiKey: String,
        transport: any AIHTTPTransport
    ) throws(AIKitError) -> OpenAICompatibleEngine {
        try OpenAICompatibleEngine(
            id: "openai",
            displayName: "OpenAI",
            baseURL: "https://api.openai.com",
            apiKey: apiKey,
            transport: transport
        )
    }

    /// Pre-configured for Anthropic Claude (via OpenAI-compatible proxy).
    static func anthropic(
        apiKey: String,
        baseURL: String = "https://api.anthropic.com",
        transport: any AIHTTPTransport
    ) throws(AIKitError) -> OpenAICompatibleEngine {
        try OpenAICompatibleEngine(
            id: "anthropic",
            displayName: "Anthropic",
            baseURL: baseURL,
            apiKey: apiKey,
            transport: transport
        )
    }
}
