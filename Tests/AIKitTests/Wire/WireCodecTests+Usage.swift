import CoreKit
import Foundation
import NetKit
import Testing

@testable import AIKit

@Suite("WireCodecTests — a reply that claims no usage claims none")
struct WireCodecUsageTests {

    /// A reply with no `usage` and no `model`, for one family.
    private func mintUsagelessReply(_ family: AIProviderFamily) throws -> String {
        try mintReply(family: family, model: nil, promptTokens: nil, completionTokens: nil)
    }

    @Test("a reply without usage decodes to nil counts", arguments: AIProviderFamily.httpFamilies)
    func absentUsageIsNil(family: AIProviderFamily) throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == family })
        let context = try makeFixtureContext(family: family, route: fixture.route)
        let response = try fixture.codec.response(
            from: Data(try mintUsagelessReply(family).utf8), context: context)

        #expect(response.content == fakeReplyText)
        #expect(response.tokensUsed.prompt == nil)
        #expect(response.tokensUsed.completion == nil)
        #expect(response.tokensUsed.total == nil)
    }

    @Test(
        "a reply that names no model falls back to the model that was asked for",
        arguments: AIProviderFamily.httpFamilies
    )
    func absentModelFallsBackToTheRequested(family: AIProviderFamily) throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == family })
        let context = try makeFixtureContext(family: family, route: fixture.route)
        let response = try fixture.codec.response(
            from: Data(try mintUsagelessReply(family).utf8), context: context)
        #expect(response.model == context.requestedModel)
    }

    @Test("a minted reply omits the keys it was minted without", arguments: AIProviderFamily.httpFamilies)
    func theMintedReplyReallyOmitsThem(family: AIProviderFamily) throws {
        let minted = try mintUsagelessReply(family)
        let object = try JSONCodec().decode(JSONValue.self, from: Data(minted.utf8))

        for key in ["usage", "stats", "model", "model_instance_id"] {
            #expect(object[key] == nil, "\(family.rawValue) minted a '\(key)' it was asked to omit")
        }
    }

    @Test("a total is only claimed when both sides are known")
    func totalNeedsBothSides() {
        #expect(TokenUsage(prompt: 3, completion: nil).total == nil)
        #expect(TokenUsage(prompt: nil, completion: 4).total == nil)
        #expect(TokenUsage(prompt: 3, completion: 4).total == 7)
    }

    @Test("unknown counts survive an encode and decode round trip as unknown")
    func unknownRoundTrips() throws {
        let data = try JSONCodec().encode(TokenUsage(prompt: 5, completion: nil))
        let decoded = try JSONCodec().decode(TokenUsage.self, from: data)
        #expect(decoded.prompt == 5)
        #expect(decoded.completion == nil)
        #expect(decoded.total == nil)
    }

    @Test("an error body that is present but malformed throws instead of reading as a completion")
    func malformedErrorBodyThrows() throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIChat })
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        #expect(throws: AIKitError.self) {
            _ = try fixture.codec.response(
                from: Data(#"{"error":{"code":7},"id":"x","choices":[]}"#.utf8),
                context: context
            )
        }
    }
}
