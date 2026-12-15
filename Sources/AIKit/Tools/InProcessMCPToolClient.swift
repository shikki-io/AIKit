import CoreKit
import Foundation
import Logging
import SwiftMCPCore

/// An ``MCPToolClient`` over tools linked into this process: no child process, no socket.
///
/// The transport iOS can use (`shikki-client` cannot spawn a process), and the one a test drives the whole loop through
/// with real ``MCPTool`` conformers instead of a fixture.
public struct InProcessMCPToolClient: MCPToolClient {
    public let id: String
    private let entries: [MCPToolEntry]
    private let logger: Logger

    public init(id: String, tools: [MCPToolEntry], logger: Logger = Logger(label: "aikit.tools.in-process")) {
        self.id = id
        self.entries = tools
        self.logger = logger
    }

    public func listTools() async throws -> [MCPToolDescriptor] {
        entries.map { MCPToolDescriptor(name: $0.name, description: $0.description, inputSchema: $0.inputSchema) }
    }

    public func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
        guard let entry = entries.first(where: { $0.name == name }) else {
            throw MCPToolClientError.noSuchTool(name)
        }
        return try await entry.handler(arguments, MCPContext(logger: logger, requestNumber: 0, requestId: nil))
    }
}
