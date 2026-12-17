import CoreKit
import Foundation
import Testing

@testable import AIKit

@Suite("OpenAIChatCodec leaves the model to the server when the entry names none")
struct OpenAIChatCodecModelTests {
    private struct SentModel: Decodable {
        let model: String?
    }

    private func wire(model: String) throws -> Data {
        let request = AIRequest(messages: [AIMessage(role: .user, content: "hi")])
        return try JSONCodec().encode(try OpenAIChatCodec().body(for: request, model: model, stream: false))
    }

    @Test("an entry that names a model sends it")
    func aNamedModelIsSent() throws {
        #expect(try JSONCodec().decode(SentModel.self, from: wire(model: "devstral")).model == "devstral")
    }

    @Test("an entry that names none omits the field, so the server answers with the model it has loaded")
    func noModelOmitsTheField() throws {
        let data = try wire(model: "")
        #expect(try JSONCodec().decode(SentModel.self, from: data).model == nil)
        #expect(!String(decoding: data, as: UTF8.self).contains("\"model\""))
    }
}
