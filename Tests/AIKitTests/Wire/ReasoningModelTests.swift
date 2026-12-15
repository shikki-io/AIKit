import Foundation
import Testing

@testable import AIKit

// MARK: - ReasoningModelTests
//
// A reasoning model that spends the whole output budget thinking returns `content: ""`, the thinking in
// `reasoning_content`, and `finish_reason: "length"`. That is not "no answer": it is a budget, and a chain must be
// able to tell it from a model that has nothing to say.

private func recorded(_ name: String, ext: String = "json") throws -> Data {
    let url = try #require(
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/Recorded"))
    return try Data(contentsOf: url)
}

private func recordedLine(_ name: String) throws -> String {
    String(decoding: try recorded(name, ext: "txt"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

@Suite("Reasoning models — thinking is kept apart, an exhausted budget is named")
struct ReasoningModelTests {

    private let codec = OpenAIChatCodec()

    private func context(maxTokens: Int? = 4096) throws -> WireReplyContext {
        let base = try makeFixtureContext(family: .openAIChat, route: "/v1/chat/completions")
        return WireReplyContext(
            target: base.target, requestedModel: base.requestedModel, providerID: base.providerID,
            latencyMs: base.latencyMs, requestedMaxTokens: maxTokens)
    }

    @Test("a reply cut at length with no content is 'reasoning exhausted the output budget', naming the numbers")
    func reasoningCutAtLength() throws {
        let context = try context()

        let error = #expect(throws: AIKitError.self) {
            _ = try codec.response(from: try recorded("reasoning-cut-at-length"), context: context)
        }

        guard case .reasoningExhaustedOutputBudget(let target, let used, let asked) = try #require(error) else {
            Issue.record("expected .reasoningExhaustedOutputBudget, got \(String(describing: error))")
            return
        }
        #expect(target == context.target)
        #expect(used == 4095)
        #expect(asked == 4096)
        let text = try #require(error?.errorDescription)
        #expect(text.contains("reasoning exhausted the output budget"))
        #expect(text.contains("4095 tokens of 4096"))
        #expect(text.contains("max_output_tokens"))
    }

    @Test("a normal reasoning reply: the answer is the content, the thinking is kept as thinking, never returned as the answer")
    func reasoningAnswered() throws {
        let response = try codec.response(from: try recorded("reasoning-answered"), context: try context())

        #expect(response.content.hasPrefix("{\"summary\""))
        #expect(!response.content.contains("The risk is low"))
        #expect(response.reasoning == "The PR removes a token that nothing used. The risk is low. The verdict is approve.")
        #expect(response.finishReason == "stop")
        #expect(response.tokensUsed.completion == 777)
    }

    @Test("the captured LM Studio reply of a model that does not think (empty reasoning_content) has no reasoning and its answer intact")
    func capturedReplyWithEmptyReasoning() throws {
        let body = try CapturedExchange.chatCompletions.reply()
        let response = try codec.response(from: Data(body.utf8), context: try context())

        #expect(response.content == "pong")
        #expect(response.reasoning == nil)
        #expect(response.finishReason == "stop")
    }

    @Test("empty content that did not hit the limit is a named refusal carrying the finish reason")
    func emptyForAnotherReason() throws {
        let context = try context()

        let error = #expect(throws: AIKitError.self) {
            _ = try codec.response(from: try recorded("empty-content-filter"), context: context)
        }

        #expect(error == .emptyAnswer(target: context.target, finishReason: "content_filter"))
        #expect(error?.errorDescription?.contains("finish_reason: content_filter") == true)
    }

    @Test("empty content with a tool call is not empty: the call is the answer")
    func aToolCallIsAnAnswer() throws {
        let response = try codec.response(from: try recorded("tool-call-empty-content"), context: try context())

        #expect(response.toolCalls?.first?.name == "lookup")
        #expect(response.finishReason == "tool_calls")
    }

    @Test("a reply that names its thinking `reasoning` (OpenRouter, Ollama) is read the same way")
    func theOtherSpelling() throws {
        let response = try codec.response(from: try recorded("reasoning-alt-spelling"), context: try context())

        #expect(response.content == "done")
        #expect(response.reasoning == "thought")
    }

    @Test("both new errors let a chain fall through to the next candidate")
    func bothFallThrough() throws {
        let target = try context().target
        #expect(FallbackProviderChain.isFallbackEligible(
            AIKitError.reasoningExhaustedOutputBudget(target: target, completionTokens: 1, maxTokens: 1)))
        #expect(FallbackProviderChain.isFallbackEligible(AIKitError.emptyAnswer(target: target, finishReason: "stop")))
        // An empty 2xx with no reason at all keeps its old classification: it is not eligible.
        #expect(!FallbackProviderChain.isFallbackEligible(AIKitError.emptyReply(target: target)))
    }

    @Test("a thinking delta in a stream is never emitted as answer text")
    func streamedThinkingIsNotAnswer() throws {
        let thinking = try recordedLine("stream-thinking-delta")
        let answer = try recordedLine("stream-answer-delta")

        #expect(try codec.chunk(fromLine: thinking, context: try context()) == nil)
        #expect(try codec.chunk(fromLine: answer, context: try context())?.delta == "ok")
    }
}

@Suite("Reasoning providers — the provider declares the budget, and the wire carries it")
struct ReasoningProviderEntryTests {

    private func entry(_ extra: [String: Any]) throws -> AIProviderEntry {
        var row: [String: Any] = ["id": "lms-qwen", "family": "openai-chat", "address": fixtureServerRoot, "model": "qwen3.8-27b-oq4"]
        row.merge(extra) { _, new in new }
        return try JSONDecoder().decode(AIProviderEntry.self, from: JSONSerialization.data(withJSONObject: row))
    }

    @Test("reasoning = true with a budget and an effort decodes, and round-trips")
    func decodesAndRoundTrips() throws {
        let entry = try entry(["reasoning": true, "max_output_tokens": 16384, "reasoning_effort": "low"])

        #expect(entry.reasoning)
        #expect(entry.maxOutputTokens == 16384)
        #expect(entry.reasoningEffort == .low)
        let again = try JSONDecoder().decode(AIProviderEntry.self, from: JSONEncoder().encode(entry))
        #expect(again == entry)
    }

    @Test("a budget or an effort without reasoning = true is a settings error naming the entry")
    func budgetWithoutReasoningIsRefused() {
        for extra in [["max_output_tokens": 8192], ["reasoning_effort": "high"]] as [[String: Any]] {
            let error = #expect(throws: AIKitError.self) { _ = try entry(extra) }
            #expect(error?.errorDescription?.contains("lms-qwen") == true)
            #expect(error?.errorDescription?.contains("reasoning = true") == true)
        }
    }

    @Test("an unknown effort and a non-positive budget are settings errors that say what to write")
    func badValuesAreRefused() {
        let effort = #expect(throws: AIKitError.self) { _ = try entry(["reasoning": true, "reasoning_effort": "extreme"]) }
        #expect(effort?.errorDescription?.contains("low, medium, high") == true)
        let budget = #expect(throws: AIKitError.self) { _ = try entry(["reasoning": true, "max_output_tokens": 0]) }
        #expect(budget?.errorDescription?.contains("positive") == true)
    }

    @Test("the declared budget is a floor under the request's own; a larger request keeps its own")
    func budgetIsAFloor() throws {
        let reasoning = try entry(["reasoning": true, "max_output_tokens": 16384, "reasoning_effort": "medium"])
        let plain = try entry([:])

        #expect(reasoning.applyingReasoning(to: makeFixtureRequest(maxTokens: 1024)).maxTokens == 16384)
        #expect(reasoning.applyingReasoning(to: makeFixtureRequest(maxTokens: 32768)).maxTokens == 32768)
        #expect(reasoning.applyingReasoning(to: makeFixtureRequest()).reasoningEffort == .medium)
        #expect(plain.applyingReasoning(to: makeFixtureRequest(maxTokens: 1024)).maxTokens == 1024)
    }

    @Test("on the wire: max_tokens is the raised budget and reasoning_effort is sent; a plain provider sends neither")
    func theWireCarriesIt() async throws {
        let network = MockHTTPTransport()
        network.answer(json: try String(decoding: recorded("reasoning-answered"), as: UTF8.self), status: 200)
        let reasoning = HTTPAIProvider(
            entry: try entry(["reasoning": true, "max_output_tokens": 16384, "reasoning_effort": "low"]),
            codec: OpenAIChatCodec(), network: network)

        _ = try await reasoning.complete(request: makeFixtureRequest(maxTokens: 1024))

        let body = try fixtureBodyObject(try #require(network.sentRequests.last))
        #expect(body["max_tokens"] == .integer(16384))
        #expect(body["reasoning_effort"] == .string("low"))

        let plainNetwork = MockHTTPTransport()
        plainNetwork.answer(json: try String(decoding: recorded("reasoning-answered"), as: UTF8.self), status: 200)
        let plain = HTTPAIProvider(entry: try entry([:]), codec: OpenAIChatCodec(), network: plainNetwork)
        _ = try await plain.complete(request: makeFixtureRequest(maxTokens: 1024))
        let plainBody = try fixtureBodyObject(try #require(plainNetwork.sentRequests.last))
        #expect(plainBody["max_tokens"] == .integer(1024))
        #expect(plainBody["reasoning_effort"] == nil)
    }

    @Test("through a real provider, a reply cut at length throws the named error with the raised budget in it")
    func providerThrowsTheNamedError() async throws {
        let network = MockHTTPTransport()
        network.answer(json: try String(decoding: recorded("reasoning-cut-at-length"), as: UTF8.self), status: 200)
        let provider = HTTPAIProvider(
            entry: try entry(["reasoning": true, "max_output_tokens": 4096]), codec: OpenAIChatCodec(), network: network)

        let error = await #expect(throws: AIKitError.self) {
            _ = try await provider.complete(request: makeFixtureRequest(maxTokens: 1024))
        }

        guard case .reasoningExhaustedOutputBudget(_, let used, let asked) = try #require(error) else {
            Issue.record("expected the named error, got \(String(describing: error))")
            return
        }
        #expect(used == 4095)
        #expect(asked == 4096)
    }
}
