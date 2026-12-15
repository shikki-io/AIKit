import CoreKit
import Foundation
import Testing

@testable import AIKit

@Suite("FixturePinTests — a captured reply is pinned to its typed model")
struct FixturePinTests {

    @Test("every captured reply round trips through its typed model", arguments: wireFamilyFixtures)
    func everyCapturedReplyRoundTrips(fixture: WireFamilyFixture) throws {
        switch fixture.family {
        case .openAIChat:
            let model = try pinned(ChatCompletionResponseDTO.self, try fixture.exchange.reply())
            #expect(model.choices.first?.message.content == "pong")
            #expect(model.model == capturedModel)
            #expect(model.usage?.promptTokens == fixture.promptTokens)
            #expect(model.usage?.completionTokens == fixture.completionTokens)
            #expect(model.choices.first?.finishReason == "stop")

        case .openAIResponses:
            let model = try pinned(ResponsesResponseDTO.self, try fixture.exchange.reply())
            #expect(model.text == "pong")
            #expect(model.model == capturedModel)
            #expect(model.status == "completed")
            #expect(model.usage?.inputTokens == fixture.promptTokens)
            #expect(model.usage?.outputTokens == fixture.completionTokens)

        case .anthropicMessages:
            let model = try pinned(AnthropicMessagesResponseDTO.self, try fixture.exchange.reply())
            #expect(model.text == "pong")
            #expect(model.model == capturedModel)
            #expect(model.stopReason == "end_turn")
            #expect(model.usage?.inputTokens == fixture.promptTokens)
            #expect(model.usage?.outputTokens == fixture.completionTokens)

        case .lmStudioNative:
            let model = try pinned(LMStudioNativeResponseDTO.self, try fixture.exchange.reply())
            #expect(model.text == "pong")
            #expect(model.modelInstanceId == capturedModel)
            #expect(model.stats?.inputTokens == fixture.promptTokens)
            #expect(model.stats?.totalOutputTokens == fixture.completionTokens)

        case .cliSubprocess, .mlxInProcess, .coreML:
            Issue.record("\(fixture.family.rawValue) is in the HTTP fixture table and has no wire reply")
        }
    }

    @Test("a captured stream's events pin to their models too", arguments: wireFamilyFixtures)
    func everyCapturedStreamEventRoundTrips(fixture: WireFamilyFixture) throws {
        var pinnedEvents = 0
        for line in try fixture.exchange.sseLines() {
            guard let payload = Self.ssePayload(of: line), payload != "[DONE]" else { continue }
            switch fixture.family {
            case .openAIChat: _ = try pinned(ChatCompletionChunkDTO.self, payload)
            case .openAIResponses: _ = try pinned(ResponsesStreamEvent.self, payload)
            case .anthropicMessages: _ = try pinned(AnthropicStreamEvent.self, payload)
            case .lmStudioNative: _ = try pinned(LMStudioStreamEvent.self, payload)
            case .cliSubprocess, .mlxInProcess, .coreML:
                Issue.record("\(fixture.family.rawValue) has no stream to pin")
            }
            pinnedEvents += 1
        }
        #expect(pinnedEvents >= 3, "only \(pinnedEvents) events pinned for \(fixture.family.rawValue)")
    }

    @Test("a minted reply reads back as the answer it was minted with", arguments: wireFamilyFixtures)
    func aMintedReplyIsReadByTheRealCodec(fixture: WireFamilyFixture) throws {
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        let minted = try mintReply(family: fixture.family)

        let response = try fixture.codec.response(from: Data(minted.utf8), context: context)

        #expect(response.content == fakeReplyText)
        #expect(response.model == fakeReplyModel)
        #expect(response.tokensUsed.prompt == fakeReplyPromptTokens)
        #expect(response.tokensUsed.completion == fakeReplyCompletionTokens)
    }

    @Test("a minted error envelope is read by the real error decoder", arguments: wireFamilyFixtures)
    func aMintedErrorEnvelopeIsReadByTheRealDecoder(fixture: WireFamilyFixture) throws {
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)

        for body in [try mintErrorReply("minted refusal"), try mintBareErrorReply("minted refusal")] {
            let error = #expect(throws: AIKitError.self) {
                _ = try fixture.codec.response(from: Data(body.utf8), context: context)
            }
            #expect(error?.errorDescription?.contains("minted refusal") == true)
        }
    }

    @Test("a minted empty reply is the typed empty-reply error, not a decode failure", arguments: wireFamilyFixtures)
    func aMintedEmptyReplyIsTyped(fixture: WireFamilyFixture) throws {
        let context = try makeFixtureContext(family: fixture.family, route: fixture.route)
        let empty = try mintEmptyReply(family: fixture.family)

        #expect(throws: AIKitError.emptyReply(target: context.target)) {
            _ = try fixture.codec.response(from: Data(empty.utf8), context: context)
        }
    }

    @Test("a minted reply is not mistakeable for a captured one")
    func mintedAndCapturedAreToldApart() throws {
        #expect(fakeReplyText != "pong")
        #expect(fakeReplyModel != capturedModel)
        for fixture in wireFamilyFixtures {
            #expect(try fixture.exchange.reply().contains(fakeReplyText) == false)
            #expect(try mintReply(family: fixture.family).contains(fakeReplyText))
        }
    }

    @Test(
        "a local family has no reply to mint, and says so",
        arguments: [
            AIProviderFamily.cliSubprocess, .mlxInProcess, .coreML,
        ])
    func aLocalFamilyCannotBeMinted(family: AIProviderFamily) {
        #expect(throws: AIKitError.self) { _ = try mintReply(family: family) }
        #expect(throws: AIKitError.self) { _ = try mintEmptyReply(family: family) }
    }

    /// Decodes `json`, encodes the result, decodes that, and asserts the two models are equal — returning the first.
    private func pinned<T: Codable & Equatable>(_ type: T.Type, _ json: String) throws -> T {
        let decoder = JSONCodec()
        let first = try decoder.decode(T.self, from: Data(json.utf8))
        let reEncoded = try JSONCodec().encode(first)
        let second = try decoder.decode(T.self, from: reEncoded)
        #expect(
            first == second,
            """
            \(T.self) did not survive its own wire form. Re-encoded: \
            \(String(bytes: reEncoded, encoding: .utf8) ?? "<not utf8>")
            """
        )
        return first
    }

    /// The payload of an SSE line, or nil for a label, a comment or a blank.
    static func ssePayload(of line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        return payload.isEmpty ? nil : payload
    }
}

@Suite("FixturePinTests — no raw JSON payload outside what is declared")
struct FixtureLiteralRatchetTests {

    @Test("every raw JSON literal in Tests is declared evidence")
    func noUndeclaredJSONLiteral() throws {
        var offenders: [String] = []
        var counted: [String: Int] = [:]

        for file in try NoLocalhostFallbackRatchetTests.swiftFiles(
            under: NoLocalhostFallbackRatchetTests.testsRoot
        ) {
            let path = NoLocalhostFallbackRatchetTests.relativeToRepo(file)
            let literals = Self.jsonLiterals(in: try Self.code(of: file))
            guard !literals.isEmpty else { continue }
            counted[path] = literals.count

            guard DeclaredEvidence.byPath[path] != nil else {
                offenders.append(
                    "\(path) — \(literals.count) raw JSON literal(s), first at line \(literals[0].line)"
                )
                continue
            }
        }

        #expect(
            offenders.isEmpty,
            """
            W24: a payload a decoder reads is MINTED from the model that reads \
            it (`mintReply`, `mintEmptyReply`, `mintJSONText` and the rest in \
            WireFixtures.swift), not hand-written. If this literal really is \
            evidence — a captured server reply, a payload from an older shape \
            of a type, a deliberately malformed one, an opaque JSON value a \
            type carries as a String, or another tool's protocol — declare it \
            in `DeclaredEvidence.files` with its kind and reason. \
            Undeclared: \(offenders.joined(separator: " | "))
            """
        )

        for declared in DeclaredEvidence.files {
            let found = counted[declared.path] ?? 0
            #expect(
                found == declared.count,
                """
                \(declared.path) declares \(declared.count) raw JSON \
                literal(s) and holds \(found). \
                \(found > declared.count
                    ? "A new raw literal was added — mint it instead, or raise this number and say why."
                    : "One was removed — lower this number so the baseline still describes the tree.")
                """
            )
        }
    }

    @Test("the JSON detector recognises a payload, and leaves ordinary text alone")
    func theJSONDetectorStillWorks() {
        let payloads = [
            #"{"id":"x","choices":[]}"#,
            #"{ "kind": "audio", "source": { } }"#,
            #"[{"modelId":"a"}]"#,
            "{}",
            "[]",
        ]
        for payload in payloads {
            #expect(
                !Self.jsonLiterals(in: "let a = \"\"\"\n\(payload)\n\"\"\"").isEmpty,
                "the JSON rule no longer recognises: \(payload)"
            )
        }

        let notPayloads = [
            #"let a = "hello world""#,
            #"let a = "/v1/chat/completions""#,
            #"let a = "data: [DONE]""#,
            #"let a = "{not json""#,
        ]
        for line in notPayloads {
            #expect(
                Self.jsonLiterals(in: line).isEmpty,
                "the JSON rule flags something it should not: \(line)"
            )
        }
    }

    @Test("the detector reads raw and interpolated literals, which is how a payload hides")
    func theDetectorReadsEveryLiteralSpelling() {
        #expect(!Self.jsonLiterals(in: ##"let a = #"{"id":"x"}"#"##).isEmpty)
        #expect(!Self.jsonLiterals(in: #"let a = "{\"id\":\"x\"}""#).isEmpty)
        #expect(!Self.jsonLiterals(in: #"let a = "{\"model\":\"\(name)\"}""#).isEmpty)

        let commented = NoLocalhostFallbackRatchetTests.codeOnly(
            "// the old fixture was \"\"\"{\"id\":\"x\"}\"\"\"\nlet a = 1")
        #expect(Self.jsonLiterals(in: commented).isEmpty)
    }

    @Test("every declared file exists, so a rename cannot silently widen the rule")
    func everyDeclaredFileExists() throws {
        let present = Set(
            try NoLocalhostFallbackRatchetTests.swiftFiles(
                under: NoLocalhostFallbackRatchetTests.testsRoot
            ).map(NoLocalhostFallbackRatchetTests.relativeToRepo)
        )
        for path in DeclaredEvidence.files.map(\.path) {
            #expect(present.contains(path), "declared but absent: \(path) — a stale exemption")
        }
    }

    @Test("every declared kind is used, so the taxonomy describes the tree")
    func everyKindIsUsed() {
        let used = Set(DeclaredEvidence.files.map(\.kind))
        for kind in DeclaredEvidence.Kind.allCases {
            #expect(used.contains(kind), "no file declares \(kind.rawValue) — drop the case or use it")
        }
    }

    @Test("the scan actually read the Tests tree")
    func theScanFoundFiles() throws {
        let files = try NoLocalhostFallbackRatchetTests.swiftFiles(
            under: NoLocalhostFallbackRatchetTests.testsRoot)
        #expect(files.count >= 40, "only \(files.count) Swift files found under Tests/")
        #expect(files.contains { $0.lastPathComponent == "WireFixtures.swift" })
    }

    /// `file` with every comment replaced by spaces, so a rule reads code only
    /// and a documented pattern is not counted as a use of it.
    static func code(of file: URL) throws -> String {
        NoLocalhostFallbackRatchetTests.codeOnly(try String(contentsOf: file, encoding: .utf8))
    }

    /// Every string literal in `code` whose content is a JSON object or array.
    static func jsonLiterals(in code: String) -> [NoLocalhostFallbackRatchetTests.Hit] {
        NoLocalhostFallbackRatchetTests.stringLiterals(in: code).filter { hit in
            let text = hit.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.hasPrefix("{") || text.hasPrefix("[") else { return false }
            do {
                let value = try JSONValue(parsingJSON: text)
                return value.objectValue != nil || value.arrayValue != nil
            } catch {
                return false
            }
        }
    }
}

/// The raw JSON literals `Tests/` is allowed to hold, and why each one cannot be minted.
enum DeclaredEvidence {

    enum Kind: String, CaseIterable {
        /// Bytes an older shape of the type wrote, kept so a stored payload still decodes. Minting it with today's
        /// encoder would write today's shape and test nothing.
        case legacyPayload
        /// Bytes that are deliberately wrong, so a decoder's refusal can be
        /// asserted. A typed encoder cannot produce them.
        case malformedPayload
        /// A JSON *value* that a typed model carries as a `String` by design — a tool's JSON Schema, a tool call's
        /// `arguments`, an accepted call's empty body.
        case opaqueValue
        /// Another tool's wire or file format, which AIKit reads with a scanner or an untyped walk rather
        /// than with a `Codable` DTO. There is no typed model, and inventing one is its own wave.
        case foreignProtocol
    }

    struct File {
        let path: String
        let kind: Kind
        let count: Int
        let reason: String
    }

    /// Counts measured at the W24 commit by the detector above, not estimated.
    static let files: [File] = [
        File(
            path: "Tests/AIKitTests/ToolLoopExecutionTests.swift",
            kind: .opaqueValue,
            count: 4,
            reason: "A tool call's `arguments` as the model writes them: a JSON value `AIToolCall` carries as a String by design."
        ),
        File(
            path: "Tests/AIKitTests/ToolLoopSupportTests.swift",
            kind: .opaqueValue,
            count: 2,
            reason: "A tool call's `arguments` as the model writes them, read back as a typed value by the loop."
        ),
        File(
            path: "Tests/AIKitTests/Support/WireFixtures.swift",
            kind: .opaqueValue,
            count: 5,
            reason: """
                The suite's opaque JSON VALUES, spelled once here so they stop being spelled in six \
                suites: two tool schemas, two forms of tool-call arguments, and the empty object an \
                accepted call answers with. Captured server bytes live in Fixtures/Captured.
                """
        ),
        File(
            path: "Tests/AIKitTests/Wire/FixturePinTests.swift",
            kind: .malformedPayload,
            count: 5,
            reason: """
                This file, for the same reason the sibling ratchet quotes the expressions W21 \
                deleted: its detector is fed the five shapes it must recognise, so a rule that \
                has rotted goes red here instead of the gate going quietly green (BR-EC-02). \
                None of the five is a payload a decoder in this repo reads.
                """
        ),
        File(
            path: "Tests/AIKitTests/AIRequestInputTests.swift",
            kind: .legacyPayload,
            count: 4,
            reason: """
                Three payloads the PRE-W2 encoder wrote — no `inputs` on a request, no \
                `providerID` on a response — and one media source carrying neither a url nor \
                data. Today's encoder cannot write any of them: it always writes the new keys, \
                and `AIMediaSource` cannot be built sourceless. Minting these would delete the \
                stored-payload guarantee (T-AIL-03) instead of proving it.
                """
        ),
        File(
            path: "Tests/AIKitTests/MLXVideoPresetTests.swift",
            kind: .legacyPayload,
            count: 1,
            reason: """
                A `VideoGenerationOptions` as it was stored before W25 added `preset`. The key is \
                simply absent, which today's encoder cannot reproduce.
                """
        ),
        File(
            path: "Tests/AIKitMLXTests/MLXInProcessProviderTests.swift",
            kind: .legacyPayload,
            count: 1,
            reason: """
                A `ModelDescriptor` written by LocalModelStore before W7 added the device fields. \
                The synthesized decoder would have thrown `keyNotFound` on every row of such a \
                registry, which is the regression this payload exists to pin.
                """
        ),
        File(
            path: "Tests/AIKitTests/Wire/WireCodecTests.swift",
            kind: .malformedPayload,
            count: 2,
            reason: """
                An `error` whose value is a NUMBER, and a reply belonging to no family's shape. \
                Both are what they are because no typed encoder in this repo can produce them: \
                they prove a 2xx that cannot be read is reported as such rather than reading as \
                a success.
                """
        ),
        File(
            path: "Tests/AIKitTests/Wire/WireCodecTests+Usage.swift",
            kind: .malformedPayload,
            count: 1,
            reason: """
                An error envelope that is present, non-null and undecodable. `FixtureWireError` \
                writes a well-formed envelope by construction, so the only way to state "an \
                envelope the decoder cannot read" is to write one by hand.
                """
        ),
        File(
            path: "Tests/AIKitTests/Providers/CursorTextParserTests.swift",
            kind: .opaqueValue,
            count: 1,
            reason: """
                The tool INPUT blob inside Cursor's plain-text output. The parser carries it \
                through as a `String` — it is the tool's own argument object, not Cursor's \
                protocol — so this is the assertion that it arrived unchanged.
                """
        ),
        File(
            path: "Tests/AIKitTests/Providers/ClaudeCodeStreamJSONParserTests.swift",
            kind: .foreignProtocol,
            count: 9,
            reason: """
                Claude Code's own `--output-format stream-json` frames. `ClaudeCodeStreamJSONParser` \
                reads them with an untyped walk and a private envelope that decodes \
                only `type`, so there is no `Codable` DTO to mint from. Giving this protocol one \
                is its own wave, and W27 is about to make the CLI parsers internal.
                """
        ),
        File(
            path: "Tests/AIKitTests/AgentSessionIndexTests.swift",
            kind: .foreignProtocol,
            count: 4,
            reason: """
                Claude Code's `.jsonl` transcript lines. The function under test — \
                `ClaudeSessionIndex.extractStringField(json:key:)` — is a hand-rolled string \
                scanner over those lines, so its INPUT is raw JSON text by definition: two of \
                these four exist to prove it reads standard escapes. Minting is not just \
                unavailable here, it would remove the subject.
                """
        ),
        File(
            path: "Tests/AIKitTests/ModelStoreTests.swift",
            kind: .foreignProtocol,
            count: 2,
            reason: """
                The body of a Hugging Face `config.json`, written into a sandbox so the store \
                can find and HASH a real file on disk. AIKit never decodes it — the bytes matter, \
                not the shape — and a DTO for transformers' config format is not AIKit's to own.
                """
        ),
        File(
            path: "Tests/AIKitMLXTests/MLXHubDownloaderTests.swift",
            kind: .foreignProtocol,
            count: 1,
            reason: "The same `config.json` body, for the same reason, in the MLX target."
        ),
    ]

    static let byPath: [String: File] = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
}
