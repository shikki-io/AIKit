import CoreKit
import Foundation
import NetKit
import Testing

@testable import AIKit

/// A provider that answers in one piece and never overrides `stream()`.
///
/// What it declares is a parameter, so one type covers both sides of the gate:
/// the provider that claims `.streamingOutput` and the one that does not.
private struct BufferedOnlyProvider: AIProvider {
    let id = "buffered-only"
    let displayName = "Buffered Only"
    let capabilities: AICapabilities

    var status: AIProviderStatus {
        get async { .ready }
    }

    func complete(request: AIRequest) async throws -> AIResponse {
        AIResponse(
            content: "the whole answer",
            model: "buffered-model",
            tokensUsed: TokenUsage(prompt: nil, completion: nil),
            latencyMs: 1,
            providerID: id
        )
    }
}

/// `OpenAIChatCodec`'s wire with its streaming flag turned off, so the
/// derivation in ``HTTPAIProvider`` is read from the codec rather than assumed.
///
/// Every other member delegates: the only difference a test may attribute a
/// result to is `capabilities.streaming`.
private struct NonStreamingCodec: WireCodec {
    private let inner = OpenAIChatCodec()

    var family: AIProviderFamily { inner.family }

    var capabilities: WireCodecCapabilities {
        let served = inner.capabilities
        return WireCodecCapabilities(
            roles: served.roles,
            systemPrompt: served.systemPrompt,
            tools: served.tools,
            responseFormats: served.responseFormats,
            inputKinds: served.inputKinds,
            streaming: false
        )
    }

    func body(
        for request: AIRequest,
        model: String,
        stream: Bool
    ) throws(AIKitError) -> any Encodable & Sendable {
        try inner.body(for: request, model: model, stream: stream)
    }

    func endpoint(
        for request: AIRequest,
        entry: AIProviderEntry,
        credential: String?,
        stream: Bool
    ) throws(AIKitError) -> any EndPoint {
        try inner.endpoint(for: request, entry: entry, credential: credential, stream: stream)
    }

    func response(from data: Data, context: WireReplyContext) throws(AIKitError) -> AIResponse {
        try inner.response(from: data, context: context)
    }

    func chunk(fromLine line: String, context: WireReplyContext) throws(AIKitError) -> AIChunk? {
        try inner.chunk(fromLine: line, context: context)
    }
}

@Suite("AICapabilitiesStreamingTests — streaming is declared, not assumed")
struct AICapabilitiesStreamingTests {

    @Test("streamingOutput and streamingInput are declared capabilities")
    func streamingIsDeclarable() throws {
        let output = AICapabilities.streamingOutput
        let input = AICapabilities.streamingInput

        // Two separate claims: a provider may read a stream and not write one.
        #expect(output != input)
        #expect(!output.contains(input))
        #expect(!input.contains(output))

        // Neither may collide with a flag that already means something else.
        let existing = Self.declaredFlags
            .map(\.flag)
            .filter { $0 != output && $0 != input }
            .reduce(into: AICapabilities()) { $0.insert($1) }
        #expect(existing.isDisjoint(with: output))
        #expect(existing.isDisjoint(with: input))

        // They compose and survive the wire like every other flag.
        let both: AICapabilities = [.textGeneration, .streamingOutput, .streamingInput]
        #expect(both.contains(.streamingOutput))
        #expect(both.contains(.streamingInput))
        let codec: any JSONCoding = JSONCodec()
        let decoded = try codec.decode(AICapabilities.self, from: try codec.encode(both))
        #expect(decoded == both)
    }

    @Test("a routing refusal names the streaming flags, like every other capability")
    func aRefusalNamesEveryDeclaredFlag() throws {
        // A flag a router can be asked for and cannot name reads as "does not
        // offer nothing" in the refusal sentence — a capability the caller
        // required, reported as no requirement at all.
        for declared in Self.declaredFlags {
            #expect(AIRoutingRejection.names(of: declared.flag) == declared.name)
        }

        let rejection = AIRoutingRejection.missingCapabilities(
            required: [.textGeneration, .streamingOutput], offered: .textGeneration)
        #expect(rejection.reason == "does not offer streamingOutput")
    }

    @Test("a non-streaming provider refuses stream() instead of faking it")
    func aNonStreamingProviderRefuses() async throws {
        let provider = BufferedOnlyProvider(capabilities: .textGeneration)

        await #expect(throws: AIKitError.streamingNotSupported) {
            _ = try await provider.stream(request: Self.request)
        }
    }

    @Test("a provider that declares streamingOutput still gets the buffered default")
    func aDeclaredStreamerKeepsTheDefault() async throws {
        let provider = BufferedOnlyProvider(capabilities: [.textGeneration, .streamingOutput])

        var chunks: [AIChunk] = []
        for try await chunk in try await provider.stream(request: Self.request) {
            chunks.append(chunk)
        }

        #expect(chunks.map(\.delta) == ["the whole answer"])
        #expect(chunks.map(\.isComplete) == [true])
    }

    @Test("an HTTP provider declares streamingOutput exactly when its codec reads a stream")
    func httpProviderDerivesStreamingFromItsCodec() throws {
        let entry = try makeFixtureEntry(family: .openAIChat)

        let streaming = HTTPAIProvider(
            entry: entry, codec: OpenAIChatCodec(), network: MockHTTPTransport())
        let buffered = HTTPAIProvider(
            entry: entry, codec: NonStreamingCodec(), network: MockHTTPTransport())

        #expect(OpenAIChatCodec().capabilities.streaming)
        #expect(streaming.capabilities.contains(.streamingOutput))
        #expect(!NonStreamingCodec().capabilities.streaming)
        #expect(!buffered.capabilities.contains(.streamingOutput))
    }

    @Test("a provider that reads a stream natively declares it", arguments: wireFamilyFixtures)
    func everyShippedHTTPFamilyDeclaresWhatItDoes(fixture: WireFamilyFixture) throws {
        let provider = try HTTPAIProvider(
            entry: try makeFixtureEntry(family: fixture.family),
            network: MockHTTPTransport()
        )

        #expect(
            provider.capabilities.contains(.streamingOutput)
                == provider.codec.capabilities.streaming
        )
    }

    @Test("no shipped provider declares streamingInput, because none reads one")
    func nothingClaimsStreamingInputYet() throws {
        let provider = try HTTPAIProvider(
            entry: try makeFixtureEntry(family: .openAIChat), network: MockHTTPTransport())

        #expect(!provider.capabilities.contains(.streamingInput))
    }

    /// Every flag `AICapabilities` declares, with the name a refusal prints for
    /// it. Spelled out rather than derived: an `OptionSet` cannot enumerate its
    /// own members, so a flag added without a name is caught here or nowhere.
    private static let declaredFlags: [(flag: AICapabilities, name: String)] = [
        (.textGeneration, "textGeneration"),
        (.translation, "translation"),
        (.ocr, "ocr"),
        (.imageGeneration, "imageGeneration"),
        (.voiceToText, "voiceToText"),
        (.textToVoice, "textToVoice"),
        (.inpainting, "inpainting"),
        (.embedding, "embedding"),
        (.vision, "vision"),
        (.toolUse, "toolUse"),
        (.videoGeneration, "videoGeneration"),
        (.synthesis, "synthesis"),
        (.streamingOutput, "streamingOutput"),
        (.streamingInput, "streamingInput"),
        (.warmUp, "warmUp"),
    ]

    private static let request = AIRequest(
        messages: [AIMessage(role: .user, content: "Reply with exactly: pong")],
        temperature: 0,
        maxTokens: 16
    )
    /// Kept from the branch this epic consolidated (#79's T-AIL-57): an
    /// OptionSet makes it cheap to give a flag a value that overlaps another,
    /// and the bug is silent — a provider would gain a capability nobody
    /// declared.
    @Test("declaring streaming grants no other capability")
    func streamingGrantsNothingElse() {
        #expect(!AICapabilities.streamingOutput.contains(.textGeneration))
        #expect(!AICapabilities.streamingInput.contains(.textGeneration))
        #expect(!AICapabilities.streamingOutput.contains(.warmUp))
        #expect(AICapabilities.streamingOutput.isDisjoint(with: .streamingInput))
    }

}
