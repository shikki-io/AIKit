import CoreKit
import Foundation
import SwiftMCPCore
import Testing

@testable import AIKit

/// W2 of spec 08782a59 (BR-TL-07): the toolset is data, bounded by the caller's grant.
@Suite("ToolProjection bounds the toolset by the grant (W2)")
struct ToolProjectionTests {
    private func bind() async throws -> ToolLoop {
        try await ToolLoop.bind(clients: [
            InProcessMCPToolClient(id: "shikki-chat", tools: [MCPToolEntry(tool: EchoTool())]),
            InProcessMCPToolClient(
                id: "shikki-cli", tools: [MCPToolEntry(tool: ClockTool()), MCPToolEntry(tool: BrokenTool())]),
        ])
    }

    @Test("T-TL-04: every registered tool projects to a function whose schema is a JSON object, names within the wire alphabet")
    func everyRegisteredToolProjects() async throws {
        let projection = try await bind().projection()

        #expect(projection.warnings.isEmpty)
        #expect(projection.tools.count == 3)
        for tool in projection.tools {
            let schema = try JSONCodec().decode(JSONValue.self, from: Data(tool.function.parametersSchema.utf8))
            #expect(schema["type"]?.stringValue == "object", "\(tool.wireName): a provider refuses a schema with no object type")
            #expect(schema["properties"]?.objectValue != nil)
            #expect(tool.wireName.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" })
        }
        #expect(
            projection.resolve(wireName: "chat_echo")?.bound.name == "chat.echo",
            "a dotted server name is written within what a provider accepts and still routes back to the server's name")
    }

    @Test("T-TL-05: a tool outside the grant is not offered, and an unprojectable schema is dropped with a named warning")
    func theGrantBoundsTheToolset() async throws {
        let loop = try await bind()

        let granted = loop.projection(grant: .only(["shi_clock"]))
        #expect(granted.tools.map(\.wireName) == ["shi_clock"])
        #expect(granted.warnings.isEmpty, "a tool outside the grant is not a warning, it is simply not offered")

        let byClient = loop.projection(grant: .clients(["shikki-chat"]))
        #expect(byClient.tools.map(\.wireName) == ["chat_echo"])

        let malformed = BoundTool(
            clientID: "shikki-db",
            descriptor: MCPToolDescriptor(name: "shi_bad", description: "bad", inputSchema: .string("not a schema")))
        let mixed = ToolProjection.project(loop.tools + [malformed])
        #expect(mixed.tools.count == 3)
        #expect(mixed.warnings.map(\.tool) == ["shi_bad"])
        #expect(mixed.warnings.first?.description.contains("'shi_bad' of 'shikki-db' was not offered") == true)
    }

    @Test("T-TL-05: a grant that leaves nothing is refused by the run, never silently continued")
    func anEmptyGrantIsRefused() async throws {
        let loop = try await bind()
        let provider = ScriptedProvider([ScriptedProvider.answering("hello")])

        await #expect(throws: ToolLoopError.noTools(clients: ["shikki-chat", "shikki-cli"])) {
            _ = try await loop.run(
                request: AIRequest(messages: [AIMessage(role: .user, content: "hi")]), provider: provider,
                grant: .only(["nothing_exports_this"]))
        }
    }

    @Test("T-TL-06: the projection is pure and deterministic, and two names that collapse stay distinct")
    func theProjectionIsDeterministic() async throws {
        let loop = try await bind()
        #expect(loop.projection() == loop.projection())
        #expect(loop.projection().functions == loop.projection().functions)

        let collide = [
            BoundTool(clientID: "a", descriptor: MCPToolDescriptor(name: "x.y", description: "")),
            BoundTool(clientID: "b", descriptor: MCPToolDescriptor(name: "x_y", description: "")),
        ]
        let names = ToolProjection.project(collide).tools.map(\.wireName)
        #expect(names == ["x_y", "x_y_2"])
        #expect(ToolProjection.project(collide) == ToolProjection.project(collide))
    }
}
