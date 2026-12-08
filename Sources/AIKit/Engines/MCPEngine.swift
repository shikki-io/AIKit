import CoreKit
import Foundation
import Logging
import NetKit

private let endpointLogger = Logger(label: "aikit.endpoints.mcp")

/// Generic MCP (Model Context Protocol) client engine.
/// Connects to any MCP server exposing tools — Koharu, LM Studio MCP, custom servers.
final class MCPEngine: RuntimeEngine, Sendable {
    let id: String
    let displayName: String
    let supportedFormats: [ModelFormat] = [.api]

    private let baseURL: String
    private let networkService: any NetworkProtocol

    init(
        id: String = "mcp",
        displayName: String = "MCP Server",
        baseURL: String,
        networkService: any NetworkProtocol = NetworkService()
    ) {
        self.id = id
        self.displayName = displayName
        self.baseURL = baseURL
        self.networkService = networkService
    }

    var isAvailable: Bool {
        // MCP engines are available if configured — actual health is checked at call time.
        true
    }

    // MARK: - MCP Tool Discovery

    /// The configured server, validated.
    private func server() throws(AIKitError) -> MCPServerLocation {
        try MCPServerLocation(validating: baseURL)
    }

    /// Discover tools from the MCP server.
    func discoverTools() async throws -> [MCPTool] {
        let response: MCPToolsListResponse = try await networkService.sendRequest(
            endpoint: MCPEndPoint.toolsList(server: try server())
        )
        return response.tools
    }

    /// Call an MCP tool by name with arguments.
    func callTool(name: String, arguments: [String: String]) async throws -> MCPToolResult {
        try await networkService.sendRequest(
            endpoint: MCPEndPoint.callTool(
                server: try server(), body: try EncodedBody(MCPCallToolRequest(name: name, arguments: arguments)))
        )
    }

    // MARK: - RuntimeEngine

    func loadModel(_ descriptor: ModelDescriptor) async throws -> any AIProvider {
        MCPProvider(
            id: "\(id)/\(descriptor.id.modelId)",
            displayName: "\(displayName) — \(descriptor.name)",
            capabilities: descriptor.capabilities,
            engine: self
        )
    }

    func unloadModel(_ id: ModelIdentifier) async throws {
        // MCP engines are stateless — nothing to unload.
    }

    func loadedModels() -> [ModelIdentifier] {
        // MCP engines are stateless — no loaded models to track.
        []
    }
}

// MARK: - The loop's view of an MCP server

/// One MCP server, as the in-process tool loop sees it: what to call it, the tools it exposes, and a way to run one.
///
/// W1 of spec 08782a59 (BR-TL-05). Extracted from ``MCPEngine`` rather than invented beside it: all four members
/// below are ones the engine already had, so the conformance adds no code and there is still ONE MCP client in this
/// package. What it buys is a loop that can be bound over N servers — and tested — without a socket.
protocol MCPToolClient: Sendable {

    /// The client's id. It qualifies every tool this server owns, so a failure names the server and not just the
    /// tool.
    var id: String { get }

    /// What to call this server in a message a human reads.
    var displayName: String { get }

    /// The tools this server exposes, as the server reports them.
    func discoverTools() async throws -> [MCPTool]

    /// Runs one tool and answers with what it returned.
    func callTool(name: String, arguments: [String: String]) async throws -> MCPToolResult
}

extension MCPEngine: MCPToolClient {}

// MARK: - MCP DTOs

/// A tool exposed by an MCP server.
struct MCPTool: Sendable, Codable, Equatable {
    let name: String
    let description: String
    let inputSchema: MCPInputSchema?

    init(name: String, description: String, inputSchema: MCPInputSchema? = nil) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

/// JSON Schema-like description of a tool's input.
struct MCPInputSchema: Sendable, Codable, Equatable {
    let type: String
    let properties: [String: MCPPropertySchema]?

    init(type: String = "object", properties: [String: MCPPropertySchema]? = nil) {
        self.type = type
        self.properties = properties
    }
}

/// Schema for a single property in an MCP tool input.
struct MCPPropertySchema: Sendable, Codable, Equatable {
    let type: String
    let description: String?

    init(type: String, description: String? = nil) {
        self.type = type
        self.description = description
    }
}

/// Result from an MCP tool call.
struct MCPToolResult: Sendable, Codable, Equatable {
    let content: [MCPContent]

    init(content: [MCPContent]) {
        self.content = content
    }

    /// Convenience: first text content value.
    var text: String? {
        content.first { $0.type == "text" }?.text
    }
}

/// A content block in an MCP response.
struct MCPContent: Sendable, Codable, Equatable {
    let type: String
    let text: String?

    init(type: String = "text", text: String? = nil) {
        self.type = type
        self.text = text
    }
}

// MARK: - Internal DTOs

struct MCPToolsListResponse: Sendable, Codable {
    let tools: [MCPTool]
}

/// Body of `POST /tools/call`.
struct MCPCallToolRequest: Codable, Sendable, Equatable {
    let name: String
    let arguments: [String: String]
}

/// Where an MCP server is mounted: scheme, host, port, and the mount path its tool routes hang off.
struct MCPServerLocation: Sendable, Equatable {
    let scheme: String
    let host: String
    let port: Int?
    /// The mount path, with no trailing slash. Empty when the server is
    /// mounted at the root.
    let mountPath: String

    /// - Throws: ``AIKitError/invalidServerAddress(value:reason:)``.
    init(validating text: String) throws(AIKitError) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw .invalidServerAddress(value: text, reason: "it is empty")
        }
        guard let components = URLComponents(string: trimmed) else {
            throw .invalidServerAddress(value: trimmed, reason: "it is not a URL")
        }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw .invalidServerAddress(
                value: trimmed,
                reason: "it names no http or https scheme — write http:// in front of the host"
            )
        }
        guard let host = components.host, !host.isEmpty else {
            throw .invalidServerAddress(value: trimmed, reason: "it names no host")
        }
        self.scheme = scheme
        self.host = host
        self.port = components.port
        var path = components.path
        while path.hasSuffix(RoutePath.separator) { path.removeLast() }
        self.mountPath = path
    }

    var description: String {
        var text = "\(scheme)://\(host)"
        if let port { text += ":\(port)" }
        return text + mountPath
    }
}

/// Every call this engine makes to an MCP server, one case each — the same shape as NetKit's `UmamiEndPoint`: the
/// server travels with the case, so the endpoint holds no state.
enum MCPEndPoint: EndPoint {
    /// `GET /tools/list` — discover the tools a server exposes.
    case toolsList(server: MCPServerLocation)
    /// `POST /tools/call` — run one tool with string arguments.
    case callTool(server: MCPServerLocation, body: EncodedBody)

    private var server: MCPServerLocation {
        switch self {
        case .toolsList(let server): server
        case .callTool(let server, _): server
        }
    }

    var scheme: String { server.scheme }
    var host: String { server.host }
    var port: Int? { server.port }
    /// The server's mount path. The tool routes below hang off it, so a server
    /// at `http://host:9999/mcp` is called at `/mcp/tools/list`.
    var apiPath: String { server.mountPath }

    var path: String {
        switch self {
        case .toolsList: "/tools/list"
        case .callTool: "/tools/call"
        }
    }

    var method: RequestMethod {
        switch self {
        case .toolsList: .GET
        case .callTool: .POST
        }
    }

    var header: [String: String]? { ["Content-Type": "application/json"] }

    var queryParams: [String: Any]? { nil }

    var body: [String: Any]? {
        switch self {
        case .callTool(_, let body): body.netKitBody
        case .toolsList: nil
        }
    }
}
