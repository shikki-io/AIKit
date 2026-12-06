import CoreKit
import Foundation
import Testing
@testable import AIKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// What a real server answered, kept verbatim in the test bundle: one reply and one stream per HTTP family.
enum CapturedExchange: String, CaseIterable {
    case chatCompletions = "chat-completions"
    case responses
    case anthropicMessages = "anthropic-messages"
    case lmStudioNative = "lmstudio-native"

    /// The complete 2xx reply.
    func reply() throws -> String { try text(withExtension: "json") }

    /// The same answer streamed, one element per line, blank separators kept.
    func sseLines() throws -> [String] {
        try text(withExtension: "sse").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private func text(withExtension fileExtension: String) throws -> String {
        let url = try #require(
            Bundle.module.url(
                forResource: rawValue, withExtension: fileExtension, subdirectory: "Fixtures/Captured"),
            "no captured \(fileExtension) for \(rawValue)")
        return try String(contentsOf: url, encoding: .utf8)
    }
}

/// The model every capture was answered by.
let capturedModel = "mistralai_devstral-small-2-24b-instruct-2512-mlx"

/// One family, with the captures and route that belong to it.
struct WireFamilyFixture: Sendable, CustomTestStringConvertible {
    let family: AIProviderFamily
    let codec: any WireCodec
    let route: String
    /// The captured reply and stream of this family.
    let exchange: CapturedExchange
    let promptTokens: Int
    let completionTokens: Int

    /// Names the case in test output by its family, so a failure reads
    /// `anthropic-messages` rather than a struct dump.
    var testDescription: String { family.rawValue }
}

let wireFamilyFixtures: [WireFamilyFixture] = [
    WireFamilyFixture(
        family: .openAIChat,
        codec: OpenAIChatCodec(),
        route: "/v1/chat/completions",
        exchange: .chatCompletions,
        promptTokens: 9,
        completionTokens: 3
    ),
    WireFamilyFixture(
        family: .openAIResponses,
        codec: OpenAIResponsesCodec(),
        route: "/v1/responses",
        exchange: .responses,
        promptTokens: 9,
        completionTokens: 2
    ),
    WireFamilyFixture(
        family: .anthropicMessages,
        codec: AnthropicMessagesCodec(),
        route: "/v1/messages",
        exchange: .anthropicMessages,
        promptTokens: 9,
        completionTokens: 3
    ),
    WireFamilyFixture(
        family: .lmStudioNative,
        codec: LMStudioNativeCodec(),
        route: "/api/v1/chat",
        exchange: .lmStudioNative,
        promptTokens: 9,
        completionTokens: 3
    ),
]

/// The one server address every suite builds from, through the validating init. No test writes a URL string of its own
/// (W21's rule, adopted here as the type arrives).
let fixtureServerRoot = "http://127.0.0.1:1234"

func makeFixtureAddress(_ root: String = fixtureServerRoot) throws -> AIServerAddress {
    try AIServerAddress(validating: root)
}

/// Where a test pretends `mlx_lm.server` listens.
let fixtureMLXServerRoot = "http://127.0.0.1:8080"

func makeFixtureMLXAddress() throws -> AIServerAddress {
    try AIServerAddress(validating: fixtureMLXServerRoot)
}

/// A settings entry for one family at the fixture address.
func makeFixtureEntry(
    family: AIProviderFamily,
    id: String = "lmstudio",
    model: String = "requested-model",
    root: String = fixtureServerRoot,
    streamLineByteCap: Int = AIProviderEntry.defaultStreamLineByteCap
) throws -> AIProviderEntry {
    try AIProviderEntry(
        id: id,
        family: family,
        address: root,
        model: model,
        streamLineByteCap: streamLineByteCap
    )
}

/// A plain single-turn request — what every family can carry.
func makeFixtureRequest(
    _ prompt: String = "Reply with exactly: pong",
    systemPrompt: String? = nil,
    maxTokens: Int = 16,
    temperature: Double = 0
) -> AIRequest {
    AIRequest(
        messages: [AIMessage(role: .user, content: prompt)],
        systemPrompt: systemPrompt,
        temperature: temperature,
        maxTokens: maxTokens
    )
}

/// A reply context pointing at the fixture address.
func makeFixtureContext(
    family: AIProviderFamily,
    route: String,
    requestedModel: String = "requested-model",
    providerID: String = "lmstudio"
) throws -> WireReplyContext {
    WireReplyContext(
        target: AIRequestTarget(entryID: providerID, address: try makeFixtureAddress(), route: route),
        requestedModel: requestedModel,
        providerID: providerID,
        latencyMs: 7
    )
}

/// The JSON body of a request.
func fixtureBodyObject(_ request: URLRequest) throws -> JSONValue {
    let data = try #require(request.httpBody)
    return try JSONCodec().decode(JSONValue.self, from: data)
}

/// Every chunk a codec reads out of a captured stream.
func fixtureChunks(_ fixture: WireFamilyFixture) throws -> [AIChunk] {
    let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
    return try fixture.exchange.sseLines().compactMap { try fixture.codec.chunk(fromLine: $0, context: context) }
}

/// A minimal JSON Schema for a tool that takes an object.
let fixtureToolSchema = #"{"type":"object"}"#

/// A schema with a declared property, for a test that needs the nesting.
let fixtureToolSchemaWithProperties = #"{"type":"object","properties":{"city":{"type":"string"}}}"#

/// The empty JSON object, `{}`.
let fixtureEmptyJSONObject = "{}"

/// A tool call's `arguments`, the one-field form.
let fixtureToolArguments = #"{"q":"swift"}"#

/// A tool call's `arguments`, a different field, so a test asserting the string
/// arrived unchanged is not asserting against the same bytes as its neighbour.
let fixtureToolArgumentsCity = #"{"city":"Paris"}"#

/// `127.0.0.1:1234` — the host and port of ``fixtureServerRoot``, for an
/// assertion against an error message that quotes the server but not a scheme.
let fixtureServerHostPort = "127.0.0.1:1234"

/// Where a test pretends an MCP server listens. A different service from the
/// AI provider, hence its own root.
let fixtureMCPServerRoot = "http://127.0.0.1:9999"

/// A port nothing listens on, for a health check that must report a server as
/// down. Deliberately high and unregistered.
let fixtureUnreachableServerRoot = "http://127.0.0.1:59999"

/// The answer every minted reply carries.
let fakeReplyText = "minted pong"

/// The model every minted reply says answered. Not ``capturedModel``.
let fakeReplyModel = "fixture-model-7b-minted"

let fakeReplyPromptTokens = 11
let fakeReplyCompletionTokens = 5

/// An id a minted reply carries, so two minted replies are told apart.
let fakeReplyID = "minted-reply-1"

/// Encodes `value` to the JSON text a fixture hands a decoder.
func mintJSONText(_ value: some Encodable) throws -> String {
    let encoder = JSONCodec()
    return try #require(String(data: try encoder.encode(value), encoding: .utf8))
}

/// A complete 2xx reply for `family`, built from that family's own reply DTO.
func mintReply(
    family: AIProviderFamily,
    text: String = fakeReplyText,
    model: String? = fakeReplyModel,
    promptTokens: Int? = fakeReplyPromptTokens,
    completionTokens: Int? = fakeReplyCompletionTokens
) throws -> String {
    switch family {
    case .openAIChat:
        return try mintJSONText(
            ChatCompletionResponseDTO(
                id: fakeReplyID,
                model: model,
                choices: [
                    ChatCompletionResponseDTO.Choice(
                        index: 0,
                        message: ChatCompletionResponseDTO.Message(role: "assistant", content: text, toolCalls: nil),
                        finishReason: "stop"
                    ),
                ],
                usage: mintChatUsage(promptTokens, completionTokens)
            )
        )

    case .openAIResponses:
        return try mintJSONText(
            ResponsesResponseDTO(
                id: fakeReplyID,
                status: "completed",
                model: model,
                output: [
                    ResponsesOutputItem(
                        type: "message",
                        role: "assistant",
                        content: [ResponsesContentPart(type: "output_text", text: text)]
                    ),
                ],
                usage: promptTokens == nil && completionTokens == nil
                    ? nil
                    : ResponsesUsage(inputTokens: promptTokens, outputTokens: completionTokens)
            )
        )

    case .anthropicMessages:
        return try mintJSONText(
            AnthropicMessagesResponseDTO(
                id: fakeReplyID,
                role: "assistant",
                model: model,
                content: [AnthropicContentBlock(type: "text", text: text)],
                stopReason: "end_turn",
                usage: promptTokens == nil && completionTokens == nil
                    ? nil
                    : AnthropicUsage(inputTokens: promptTokens, outputTokens: completionTokens)
            )
        )

    case .lmStudioNative:
        return try mintJSONText(
            LMStudioNativeResponseDTO(
                responseId: fakeReplyID,
                modelInstanceId: model,
                output: [LMStudioNativeOutputItem(type: "message", content: text)],
                stats: promptTokens == nil && completionTokens == nil
                    ? nil
                    : LMStudioNativeStats(inputTokens: promptTokens, totalOutputTokens: completionTokens)
            )
        )

    case .cliSubprocess, .mlxInProcess, .coreML:
        throw AIKitError.unsupported(field: "a wire reply", family: family)
    }
}

/// `usage` for a chat completion, or nil when neither side is known.
private func mintChatUsage(_ prompt: Int?, _ completion: Int?) -> ChatCompletionResponseDTO.Usage? {
    guard prompt != nil || completion != nil else { return nil }
    let total = prompt.flatMap { p in completion.map { p + $0 } }
    return ChatCompletionResponseDTO.Usage(promptTokens: prompt, completionTokens: completion, totalTokens: total)
}

/// A 2xx reply that carries no answer — the empty-reply case every codec must report as
/// ``AIKitError/emptyReply(target:)`` rather than as a decode failure.
func mintEmptyReply(family: AIProviderFamily) throws -> String {
    switch family {
    case .openAIChat:
        return try mintJSONText(
            ChatCompletionResponseDTO(id: fakeReplyID, model: fakeReplyModel, choices: [], usage: nil)
        )
    case .openAIResponses:
        return try mintJSONText(
            ResponsesResponseDTO(
                id: fakeReplyID, status: "completed", model: fakeReplyModel, output: [], usage: nil)
        )
    case .anthropicMessages:
        return try mintJSONText(
            AnthropicMessagesResponseDTO(
                id: fakeReplyID, role: "assistant", model: fakeReplyModel,
                content: [], stopReason: "end_turn", usage: nil)
        )
    case .lmStudioNative:
        return try mintJSONText(
            LMStudioNativeResponseDTO(
                responseId: fakeReplyID, modelInstanceId: fakeReplyModel, output: [], stats: nil)
        )
    case .cliSubprocess, .mlxInProcess, .coreML:
        throw AIKitError.unsupported(field: "a wire reply", family: family)
    }
}

/// A models-list reply, as `/v1/models` answers it.
func mintModelsList(_ models: [(id: String, ownedBy: String?)]) throws -> String {
    try mintJSONText(
        ModelsListResponseDTO(
            data: models.map {
                ModelsListResponseDTO.ModelInfo(id: $0.id, ownedBy: $0.ownedBy, created: nil)
            }
        )
    )
}

/// The error body a wire surface answers with, in the nested form `{"error": {"message": "…"}}`.
struct FixtureWireError: Encodable, Sendable, Equatable {
    struct Body: Encodable, Sendable, Equatable {
        let message: String
        let type: String?
    }

    let error: Body
}

/// The bare form, `{"error": "…"}`, which LM Studio also answers with.
struct FixtureBareWireError: Encodable, Sendable, Equatable {
    let error: String
}

/// `{"error": {"message": message, "type": type}}`.
func mintErrorReply(_ message: String, type: String? = "server_error") throws -> String {
    try mintJSONText(FixtureWireError(error: FixtureWireError.Body(message: message, type: type)))
}

/// `{"error": message}` — the bare-string form.
func mintBareErrorReply(_ message: String) throws -> String {
    try mintJSONText(FixtureBareWireError(error: message))
}

/// One Hugging Face model row, with the fields the suites assert on.
func makeFixtureHFModel(
    modelId: String = "nvidia/nemotron-3-nano-4b",
    author: String? = "nvidia",
    tags: [String] = ["gguf", "text-generation"],
    downloads: Int = 50_000,
    likes: Int = 1_200,
    lastModified: String? = "2025-11-20T10:30:00.000Z",
    pipelineTag: String? = "text-generation",
    library: String? = "transformers"
) -> HFModelInfo {
    HFModelInfo(
        modelId: modelId,
        author: author,
        tags: tags,
        downloads: downloads,
        likes: likes,
        lastModified: lastModified,
        pipelineTag: pipelineTag,
        library: library
    )
}

/// A `GET /api/models` search reply: a JSON array of rows.
func mintHFSearchReply(_ models: [HFModelInfo]) throws -> Data {
    Data(try mintJSONText(models).utf8)
}

/// A `GET /api/models/<id>` reply: one row.
func mintHFModelReply(_ model: HFModelInfo) throws -> Data {
    Data(try mintJSONText(model).utf8)
}

/// LM Studio's native `GET /api/v1/models` reply.
func mintLMStudioHostedModels(_ models: [LMStudioHostedModel]) throws -> String {
    try mintJSONText(LMStudioModelsReply(data: models))
}
