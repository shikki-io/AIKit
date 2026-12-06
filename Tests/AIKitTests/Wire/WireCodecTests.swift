import CoreKit
import Foundation
import NetKit
import Testing

@testable import AIKit

@Suite("WireCodecTests — a codec refuses what it cannot carry")
struct WireCodecRefusalTests {

    @Test("tools are refused by every family that does not carry them", arguments: wireFamilyFixtures)
    func refusesTools(fixture: WireFamilyFixture) async throws {
        var request = makeFixtureRequest()
        request.tools = [AITool(name: "grep", description: "search", parametersSchema: fixtureToolSchema)]

        if fixture.codec.capabilities.tools {
            let body = try await sentBody(fixture, request: request)
            let tools = try #require(body["tools"]?.arrayValue)
            #expect(tools.count == 1)
        } else {
            try await expectRefusal(fixture, request: request, field: "tools")
        }
    }

    @Test("a response format is refused by every family that does not send one", arguments: wireFamilyFixtures)
    func refusesResponseFormat(fixture: WireFamilyFixture) async throws {
        var request = makeFixtureRequest()
        request.responseFormat = .json

        if fixture.codec.capabilities.responseFormats.contains(.json) {
            let body = try await sentBody(fixture, request: request)
            let format = try #require(body["response_format"]?.objectValue)
            #expect(format["type"]?.stringValue == "json_object")
        } else {
            try await expectRefusal(fixture, request: request, field: "responseFormat=json")
        }
    }

    @Test(
        "every media input kind is refused, by every family",
        arguments: wireFamilyFixtures,
        [AIMediaKind.audio, .image, .video, .document, .text]
    )
    func refusesEveryInputKind(fixture: WireFamilyFixture, kind: AIMediaKind) async throws {
        #expect(fixture.codec.capabilities.inputKinds.isEmpty)

        var request = makeFixtureRequest()
        request.inputs = [AIInput(kind: kind, url: URL(fileURLWithPath: fixturePath("tmp", "sample")))]
        try await expectRefusal(fixture, request: request, field: "inputs[].kind=\(kind.rawValue)")
    }

    @Test("an image attached to a message is refused, not dropped", arguments: wireFamilyFixtures)
    func refusesMessageImages(fixture: WireFamilyFixture) async throws {
        let request = AIRequest(
            messages: [AIMessage(role: .user, content: "what is this", images: [Data([0x89, 0x50])])],
            maxTokens: 16
        )
        try await expectRefusal(fixture, request: request, field: "messages[].images")
    }

    @Test("a role a family cannot keep is refused, never relabelled", arguments: wireFamilyFixtures)
    func refusesRolesItCannotKeep(fixture: WireFamilyFixture) async throws {
        for role in [AIMessage.Role.system, .user, .assistant, .tool] {
            let message =
                role == .tool
                ? AIMessage(role: .tool, content: "42", toolCallId: "call_1")
                : AIMessage(role: role, content: "hi")
            let request = AIRequest(messages: [AIMessage(role: .user, content: "hi"), message], maxTokens: 16)

            if fixture.codec.capabilities.roles.contains(role) {
                _ = try await sentBody(fixture, request: request)
            } else {
                try await expectRefusal(fixture, request: request, field: "messages[].role=\(role.rawValue)")
            }
        }
    }

    @Test("a tool call with no id is refused instead of being given a fresh one")
    func refusesAMissingToolCallID() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIChat })
        let request = AIRequest(
            messages: [
                AIMessage(role: .user, content: "search"),
                AIMessage(
                    role: .assistant,
                    content: "",
                    toolCalls: [AIToolCall(id: nil, name: "grep", arguments: fixtureEmptyJSONObject)]
                ),
            ],
            maxTokens: 16
        )
        try await expectRefusal(fixture, request: request, field: "messages[].toolCalls[].id is missing")
    }

    @Test("a tool call with an empty id is refused too")
    func refusesAnEmptyToolCallID() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIChat })
        let request = AIRequest(
            messages: [
                AIMessage(role: .user, content: "search"),
                AIMessage(
                    role: .assistant,
                    content: "",
                    toolCalls: [AIToolCall(id: "", name: "grep", arguments: fixtureEmptyJSONObject)]
                ),
            ],
            maxTokens: 16
        )
        try await expectRefusal(fixture, request: request, field: "messages[].toolCalls[].id is missing")
    }

    @Test("the server's tool-call id is the one that goes back out")
    func keepsTheServersToolCallID() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIChat })
        let request = AIRequest(
            messages: [
                AIMessage(role: .user, content: "search"),
                AIMessage(
                    role: .assistant,
                    content: "",
                    toolCalls: [AIToolCall(id: "call_abc123", name: "grep", arguments: fixtureToolArguments)]
                ),
                AIMessage(role: .tool, content: "found", toolCallId: "call_abc123"),
            ],
            maxTokens: 16
        )
        let body = try await sentBody(fixture, request: request)
        let messages = try #require(body["messages"]?.arrayValue)
        let assistant = try #require(messages.first { $0["role"]?.stringValue == "assistant" })
        let calls = try #require(assistant["tool_calls"]?.arrayValue)
        #expect(calls.first?["id"]?.stringValue == "call_abc123")
        let tool = try #require(messages.first { $0["role"]?.stringValue == "tool" })
        #expect(tool["tool_call_id"]?.stringValue == "call_abc123")
    }

    @Test("a tool result with no id to echo is refused")
    func refusesAToolResultWithNoID() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIChat })
        let request = AIRequest(
            messages: [AIMessage(role: .user, content: "x"), AIMessage(role: .tool, content: "42")],
            maxTokens: 16
        )
        try await expectRefusal(fixture, request: request, field: "messages[].toolCallId is missing")
    }

    @Test("the native family refuses a multi-role conversation rather than flattening it")
    func nativeRefusesAConversation() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .lmStudioNative })
        let request = AIRequest(
            messages: [
                AIMessage(role: .user, content: "Name a colour."),
                AIMessage(role: .assistant, content: "Blue."),
                AIMessage(role: .user, content: "Another."),
            ],
            maxTokens: 16
        )
        try await expectRefusal(fixture, request: request, field: "messages[].role=assistant")
    }

    @Test("the native family keeps the system prompt in its own documented field")
    func nativeKeepsTheSystemPromptStructurally() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .lmStudioNative })
        let body = try await sentBody(
            fixture,
            request: makeFixtureRequest("Name a colour.", systemPrompt: "Reply with one word only.")
        )
        #expect(body["system_prompt"]?.stringValue == "Reply with one word only.")
        let input = try #require(body["input"]?.arrayValue)
        #expect(input.count == 1)
        #expect(input.first?["content"]?.stringValue == "Name a colour.")
        #expect(input.first?["type"]?.stringValue == "text")
    }

    @Test("the native family sends every user turn as its own typed part, in order")
    func nativeKeepsUserTurnsInOrder() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .lmStudioNative })
        let request = AIRequest(
            messages: [
                AIMessage(role: .user, content: "Name a colour."),
                AIMessage(role: .user, content: "Make it blue."),
            ],
            maxTokens: 16
        )
        let body = try await sentBody(fixture, request: request)
        let input = try #require(body["input"]?.arrayValue)
        #expect(input.map { $0["content"]?.stringValue } == ["Name a colour.", "Make it blue."])
        #expect(input.allSatisfy { $0["content"] != nil && $0["text"] == nil })
    }

    @Test("the native family refuses a request with no user message to send")
    func nativeRefusesAnEmptyInput() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .lmStudioNative })
        let request = AIRequest(messages: [AIMessage(role: .system, content: "be brief")], maxTokens: 16)
        try await expectRefusal(fixture, request: request, field: "messages: no user message to send as 'input'")
    }

    @Test("the native family uses max_output_tokens, never max_tokens")
    func nativeUsesTheBudgetFieldItAccepts() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .lmStudioNative })
        let body = try await sentBody(fixture, request: makeFixtureRequest(maxTokens: 64))
        #expect(body["max_output_tokens"]?.intValue == 64)
        #expect(body["max_tokens"] == nil)
    }

    @Test("the native family omits a non-positive budget rather than sending -1")
    func nativeOmitsANonPositiveBudget() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .lmStudioNative })
        let body = try await sentBody(fixture, request: makeFixtureRequest(maxTokens: -1))
        #expect(body["max_output_tokens"] == nil)
    }

    @Test("anthropic sends the system prompt top-level, never as a message")
    func anthropicLiftsTheSystemPrompt() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .anthropicMessages })
        let request = AIRequest(
            messages: [AIMessage(role: .system, content: "from the array"), AIMessage(role: .user, content: "hi")],
            systemPrompt: "from the field",
            maxTokens: 16
        )
        let body = try await sentBody(fixture, request: request)
        #expect(body["system"]?.stringValue == "from the field\n\nfrom the array")
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages.allSatisfy { $0["role"]?.stringValue != "system" })
    }

    @Test("responses sends the system prompt as instructions")
    func responsesUsesInstructions() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIResponses })
        let body = try await sentBody(fixture, request: makeFixtureRequest(systemPrompt: "be brief"))
        #expect(body["instructions"]?.stringValue == "be brief")
    }

    @Test("chat completions sends the system prompt as the first message")
    func chatUsesAFirstMessage() async throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIChat })
        let body = try await sentBody(fixture, request: makeFixtureRequest(systemPrompt: "be brief"))
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages.first?["role"]?.stringValue == "system")
        #expect(messages.first?["content"]?.stringValue == "be brief")
    }

    /// Sends a request through the family's real provider on a stub transport,
    /// and returns the JSON body that went out.
    private func sentBody(_ fixture: WireFamilyFixture, request: AIRequest) async throws -> JSONValue {
        let network = MockHTTPTransport()
        network.answer(json: try fixture.exchange.reply())
        let provider = HTTPAIProvider(
            entry: try makeFixtureEntry(family: fixture.family),
            codec: fixture.codec,
            network: network
        )
        _ = try await provider.complete(request: request)
        return try fixtureBodyObject(try #require(network.sentRequest))
    }

    /// Asserts the family refuses this request by name, AND that nothing was
    /// sent — the mock network sees zero requests.
    private func expectRefusal(
        _ fixture: WireFamilyFixture,
        request: AIRequest,
        field: String
    ) async throws {
        let network = MockHTTPTransport()
        network.answer(json: try fixture.exchange.reply())
        let provider = HTTPAIProvider(
            entry: try makeFixtureEntry(family: fixture.family),
            codec: fixture.codec,
            network: network
        )

        await #expect(throws: AIKitError.unsupported(field: field, family: fixture.family)) {
            _ = try await provider.complete(request: request)
        }
        #expect(network.sentRequests.isEmpty, "\(fixture.family.rawValue) sent a request it should have refused")
    }
}

@Suite("WireCodecTests — every family round-trips its captured reply")
struct WireCodecRoundTripTests {

    @Test("the fixture table covers every HTTP family, and nothing else")
    func theTableCoversEveryHTTPFamily() {
        #expect(Set(wireFamilyFixtures.map(\.family)) == Set(AIProviderFamily.httpFamilies))
        #expect(wireFamilyFixtures.count == AIProviderFamily.httpFamilies.count)
    }

    @Test("a declared codec speaks the family it was asked for", arguments: AIProviderFamily.httpFamilies)
    func aCodecSpeaksItsFamily(family: AIProviderFamily) throws {
        #expect(try family.codec().family == family)
    }

    @Test(
        "a local family has no codec, and says so",
        arguments: [
            AIProviderFamily.cliSubprocess, .mlxInProcess, .coreML,
        ])
    func aLocalFamilyHasNoCodec(family: AIProviderFamily) {
        #expect(!family.isHTTP)
        #expect(throws: AIKitError.self) { _ = try family.codec() }
    }

    @Test("a captured reply becomes an AIResponse", arguments: wireFamilyFixtures)
    func aCapturedReplyBecomesAResponse(fixture: WireFamilyFixture) throws {
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        let response = try fixture.codec.response(from: Data(fixture.exchange.reply().utf8), context: context)

        #expect(response.content == "pong")
        #expect(response.model == capturedModel)
        #expect(response.providerID == "lmstudio")
        #expect(response.tokensUsed.prompt == fixture.promptTokens)
        #expect(response.tokensUsed.completion == fixture.completionTokens)
        #expect(response.latencyMs == 7)
    }

    @Test("a captured stream becomes the same answer, chunk by chunk", arguments: wireFamilyFixtures)
    func aCapturedStreamBecomesTheSameAnswer(fixture: WireFamilyFixture) throws {
        let chunks = try fixtureChunks(fixture)
        #expect(chunks.map(\.delta).joined() == "pong")
        #expect(chunks.last?.isComplete == true)

        let firstComplete = try #require(chunks.firstIndex { $0.isComplete })
        let tailIsAllTerminators = chunks[firstComplete...].allSatisfy { $0.isComplete }
        #expect(tailIsAllTerminators)
        #expect(chunks.allSatisfy { $0.delta.isEmpty || !$0.isComplete })
    }

    @Test("a lifecycle or label line yields no chunk", arguments: wireFamilyFixtures)
    func lifecycleLinesYieldNothing(fixture: WireFamilyFixture) throws {
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        for line in ["", "event: whatever", ": keep-alive", "id: 7"] {
            #expect(try fixture.codec.chunk(fromLine: line, context: context) == nil, "line: \(line)")
        }
    }

    @Test("a malformed data payload is reported, not skipped", arguments: wireFamilyFixtures)
    func aMalformedChunkIsReported(fixture: WireFamilyFixture) throws {
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        #expect(throws: AIKitError.self) {
            _ = try fixture.codec.chunk(fromLine: "data: {not json", context: context)
        }
    }

    @Test("a 2xx carrying an error body surfaces the server's words", arguments: wireFamilyFixtures)
    func anErrorBodyOnSuccessSurfaces(fixture: WireFamilyFixture) throws {
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        let body = try mintErrorReply("Model unloaded, try again")
        let error = #expect(throws: AIKitError.self) {
            _ = try fixture.codec.response(from: Data(body.utf8), context: context)
        }
        let described = try #require(error?.errorDescription)
        #expect(described.contains("Model unloaded, try again"))
        #expect(described.contains(fixtureServerHostPort))
        #expect(described.contains(fixture.route))
    }

    @Test("a bare string error body surfaces too", arguments: wireFamilyFixtures)
    func aBareStringErrorBodySurfaces(fixture: WireFamilyFixture) throws {
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        let error = #expect(throws: AIKitError.self) {
            _ = try fixture.codec.response(from: Data(try mintBareErrorReply("no model").utf8), context: context)
        }
        #expect(error?.errorDescription?.contains("no model") == true)
    }

    @Test("a reply with no content is a typed empty reply, naming the target", arguments: wireFamilyFixtures)
    func anEmptyReplyIsTyped(fixture: WireFamilyFixture) throws {
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        let empty = try mintEmptyReply(family: fixture.family)

        #expect(throws: AIKitError.emptyReply(target: context.target)) {
            _ = try fixture.codec.response(from: Data(empty.utf8), context: context)
        }
    }

    @Test("the server's tool-call id survives the reply mapping")
    func aReplyKeepsTheServersToolCallID() throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIChat })
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        let call = ChatCompletionResponseDTO.ToolCall(
            id: "call_abc123", type: "function", function: .init(name: "grep", arguments: fixtureToolArguments))
        let message = ChatCompletionResponseDTO.Message(role: "assistant", content: "", toolCalls: [call])
        let reply = try mintJSONText(
            ChatCompletionResponseDTO(
                id: fakeReplyID, model: fakeReplyModel,
                choices: [.init(index: 0, message: message, finishReason: "tool_calls")], usage: nil))

        let response = try fixture.codec.response(from: Data(reply.utf8), context: context)

        #expect(response.toolCalls?.map(\.id) == ["call_abc123"])
    }

    @Test("a null error on a successful responses reply is not an error")
    func aNullErrorIsNotAnError() throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIResponses })
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        #expect(try fixture.codec.response(from: Data(fixture.exchange.reply().utf8), context: context).content == "pong")
    }

    @Test("an error value that is present but malformed throws, rather than reading as a success")
    func aMalformedErrorBodyThrows() throws {
        let fixture = try #require(wireFamilyFixtures.first { $0.family == .openAIChat })
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        #expect(throws: AIKitError.self) {
            _ = try fixture.codec.response(from: Data(#"{"error": 42}"#.utf8), context: context)
        }
    }

    @Test("a reply that does not decode at all is reported against its target", arguments: wireFamilyFixtures)
    func anUndecodableReplyIsReported(fixture: WireFamilyFixture) throws {
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        let error = #expect(throws: AIKitError.self) {
            _ = try fixture.codec.response(from: Data(#"{"unexpected":true}"#.utf8), context: context)
        }
        guard case .replyUndecodable(let target, _) = try #require(error) else {
            Issue.record("expected .replyUndecodable, got \(String(describing: error))")
            return
        }
        #expect(target == context.target)
    }
}

@Suite("WireCodecTests — a codec's declaration matches what it sends")
struct WireCodecCapabilityTests {

    @Test("every family can stream, and every family reads its own stream", arguments: wireFamilyFixtures)
    func everyFamilyStreams(fixture: WireFamilyFixture) throws {
        #expect(fixture.codec.capabilities.streaming)
        #expect(try !fixtureChunks(fixture).isEmpty)
    }

    @Test("every family can carry a system prompt somewhere", arguments: wireFamilyFixtures)
    func everyFamilyCarriesASystemPrompt(fixture: WireFamilyFixture) {
        #expect(fixture.codec.capabilities.systemPrompt)
    }

    @Test("a user role is the one role every family keeps", arguments: wireFamilyFixtures)
    func everyFamilyKeepsAUserRole(fixture: WireFamilyFixture) {
        #expect(fixture.codec.capabilities.roles.contains(.user))
    }

    @Test("only chat completions claims tools, and it is the only one that sends them")
    func onlyChatClaimsTools() {
        let claiming = wireFamilyFixtures.filter { $0.codec.capabilities.tools }.map(\.family)
        #expect(claiming == [.openAIChat])
    }

    @Test("a provider never advertises a capability its codec drops", arguments: wireFamilyFixtures)
    func aProviderAdvertisesOnlyWhatItsCodecCarries(fixture: WireFamilyFixture) throws {
        let provider = HTTPAIProvider(
            entry: try makeFixtureEntry(family: fixture.family),
            codec: fixture.codec,
            network: MockHTTPTransport()
        )
        #expect(provider.capabilities.contains(.toolUse) == fixture.codec.capabilities.tools)
        #expect(provider.capabilities.contains(.vision) == fixture.codec.capabilities.inputKinds.contains(.image))
    }

    @Test("a credential goes in the header its family reads it from", arguments: wireFamilyFixtures)
    func aCredentialGoesInTheRightHeader(fixture: WireFamilyFixture) async throws {
        let network = MockHTTPTransport()
        network.answer(json: try fixture.exchange.reply())
        let provider = HTTPAIProvider(
            entry: try makeFixtureEntry(family: fixture.family),
            codec: fixture.codec,
            network: network,
            credential: TestCredential.other.rawValue
        )
        _ = try await provider.complete(request: makeFixtureRequest())
        let headers = try #require(network.sentRequest?.allHTTPHeaderFields)

        if fixture.family == .anthropicMessages {
            #expect(headers["x-api-key"] == TestCredential.other.rawValue)
            #expect(headers["anthropic-version"] == "2023-06-01")
        } else {
            #expect(headers["Authorization"] == "Bearer \(TestCredential.other.rawValue)")
        }
    }

    @Test("no credential means no auth header", arguments: wireFamilyFixtures)
    func noCredentialMeansNoHeader(fixture: WireFamilyFixture) async throws {
        let network = MockHTTPTransport()
        network.answer(json: try fixture.exchange.reply())
        let provider = HTTPAIProvider(
            entry: try makeFixtureEntry(family: fixture.family),
            codec: fixture.codec,
            network: network
        )
        _ = try await provider.complete(request: makeFixtureRequest())
        let headers = try #require(network.sentRequest?.allHTTPHeaderFields)
        #expect(headers["Authorization"] == nil)
        #expect(headers["x-api-key"] == nil)
    }
}
