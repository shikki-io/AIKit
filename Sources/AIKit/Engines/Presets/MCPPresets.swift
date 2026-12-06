import NetKit

/// Two constructors, not a server registry: shikki's own MCP servers are the host's to name (BR-AIL-03).
extension MCPEngine {

    /// An engine pointed at a **Koharu manga-translator MCP server running on this machine**, at its default mount
    /// `http://127.0.0.1:<port>/mcp`.
    static func localKoharu(
        port: Int = 9_999,
        networkService: any NetworkProtocol = NetworkService()
    ) -> MCPEngine {
        MCPEngine(
            id: "koharu",
            displayName: "Koharu",
            baseURL: "http://127.0.0.1:\(port)/mcp",
            networkService: networkService
        )
    }

    /// An engine pointed at **LM Studio's MCP surface on this machine**, at `http://127.0.0.1:<port>/mcp`.
    static func localLMStudio(
        port: Int = 1_234,
        networkService: any NetworkProtocol = NetworkService()
    ) -> MCPEngine {
        MCPEngine(
            id: "lmstudio-mcp",
            displayName: "LM Studio MCP",
            baseURL: "http://127.0.0.1:\(port)/mcp",
            networkService: networkService
        )
    }
}
