import CoreKit
import Foundation
import SwiftMCPCore
import Testing

@testable import AIKit

/// Spec f8a3c2d9 W12: what one run may spend on context, and what happens when a tool answers with more than that.
///
/// The prefix is re-sent on every turn and a tool result stays in the conversation for the rest of the run, so both
/// are paid repeatedly. Measured 2026-12-23: binding shikki-db, shikki-cli and moto whole is 62 tools and ~60,000
/// characters of schema, and on Qwen 4 35B-A3B a cold prefill runs about 5.5 s per 1,000 tokens against 1.8 s for a
/// cached one.
@Suite("ToolLoop keeps a local model's context affordable (W12)")
struct ToolLoopBudgetTests {

    private func bind() async throws -> ToolLoop {
        try await ToolLoop.bind(clients: [
            InProcessMCPToolClient(
                id: "shikki-chat",
                tools: [
                    MCPToolEntry(tool: EchoTool()),
                    MCPToolEntry(tool: ClockTool()),
                    MCPToolEntry(tool: FloodTool()),
                ]),
        ])
    }

    private let ask = AIRequest(messages: [AIMessage(role: .user, content: "go")])

    @Test("T-W12-01: an oversized tool result is trimmed into the conversation and the trim is announced")
    func anOversizedResultIsTrimmedIntoTheConversation() async throws {
        let loop = try await bind()
        let provider = ScriptedProvider([
            ScriptedProvider.calling([AIToolCall(id: "c1", name: "shi_flood", arguments: fixtureEmptyJSONObject)]),
            ScriptedProvider.answering("done"),
        ])
        let limits = ToolLoopLimits(maxPromptCharacters: 8_000, maxToolResultCharacters: 2_000)

        let result = try await loop.run(request: ask, provider: provider, limits: limits)

        let toolMessage = try #require(result.messages.first { $0.role == .tool })
        #expect(toolMessage.content.count < FloodTool.floodCharacterCount)
        #expect(toolMessage.content.hasPrefix(String(repeating: "A", count: 2_000)))
        #expect(toolMessage.content.contains("trimmed"))
        #expect(
            toolMessage.content.contains("\(FloodTool.floodCharacterCount)"),
            "the model is told how much it is not seeing")
        #expect(toolMessage.content.contains("Call the tool again"), "and what to do about it")
    }

    @Test("T-W12-02: the journal keeps the whole result — the trim protects the context, not the evidence")
    func theJournalKeepsTheWholeResult() async throws {
        let loop = try await bind()
        let provider = ScriptedProvider([
            ScriptedProvider.calling([AIToolCall(id: "c1", name: "shi_flood", arguments: fixtureEmptyJSONObject)]),
            ScriptedProvider.answering("done"),
        ])
        let journal = InMemoryRepository<String, ToolJournalEntry>()

        _ = try await loop.run(
            request: ask, provider: provider,
            limits: ToolLoopLimits(maxToolResultCharacters: 2_000), journal: journal)

        let entries = try await journal.list()
        let flood = try #require(entries.first { $0.tool == "shi_flood" })
        #expect(flood.result.count == FloodTool.floodCharacterCount)
    }

    @Test("T-W12-03: a result inside the limit is carried whole")
    func aSmallResultIsCarriedWhole() async throws {
        let loop = try await bind()
        let provider = ScriptedProvider([
            ScriptedProvider.calling([
                AIToolCall(id: "c1", name: "chat_echo", arguments: try mintJSONText(["text": "hello"]))
            ]),
            ScriptedProvider.answering("done"),
        ])

        let result = try await loop.run(request: ask, provider: provider)

        let toolMessage = try #require(result.messages.first { $0.role == .tool })
        #expect(toolMessage.content == "echo: hello")
    }

    @Test("T-W12-04: a prefix over budget is refused before the model is ever called")
    func anOverBudgetPrefixIsRefusedBeforeTheFirstTurn() async throws {
        let loop = try await bind()
        let provider = ScriptedProvider([ScriptedProvider.answering("never reached")])

        await #expect(throws: ToolLoopError.self) {
            try await loop.run(
                request: ask, provider: provider, limits: ToolLoopLimits(maxPromptCharacters: 50))
        }
        #expect(await provider.requests.isEmpty, "the cost is refused, not paid once and then complained about")
    }

    @Test("T-W12-05: the refusal names the cost, the budget and the remedy")
    func theRefusalNamesTheRemedy() async throws {
        let loop = try await bind()
        let provider = ScriptedProvider([ScriptedProvider.answering("never reached")])

        do {
            _ = try await loop.run(
                request: ask, provider: provider, limits: ToolLoopLimits(maxPromptCharacters: 50))
            Issue.record("a three-tool projection must not fit a 50-character budget")
        } catch let error as ToolLoopError {
            let message = try #require(error.errorDescription)
            #expect(message.contains("50"))
            #expect(message.contains("ToolGrant.only"), "the remedy is named, not implied")
        }
    }

    @Test("T-W12-06: narrowing the grant brings the same loop back inside the budget")
    func narrowingTheGrantFitsTheBudget() async throws {
        let loop = try await bind()
        let whole = loop.projection()
        let narrowed = loop.projection(grant: .only(["shi_clock"]))
        #expect(narrowed.characterCount < whole.characterCount)

        let provider = ScriptedProvider([ScriptedProvider.answering("12:00")])
        let result = try await loop.run(
            request: ask, provider: provider, grant: .only(["shi_clock"]),
            limits: ToolLoopLimits(maxPromptCharacters: narrowed.characterCount + 1))

        #expect(result.response.content == "12:00")
    }

    @Test("T-W12-07: the projection's cost counts every name, description and schema it carries")
    func theProjectionCostsWhatItCarries() async throws {
        let loop = try await bind()
        let projection = loop.projection()
        let byHand = projection.functions.reduce(0) {
            $0 + $1.name.count + $1.description.count + $1.parametersSchema.count
        }
        #expect(projection.characterCount == byHand)
        #expect(projection.characterCount > 0)
    }

    @Test("T-W12-08: the budget counts the system prompt, because every turn re-sends it")
    func theBudgetCountsTheSystemPrompt() async throws {
        let loop = try await bind()
        let projection = loop.projection()
        let provider = ScriptedProvider([ScriptedProvider.answering("hi")])
        let withPrompt = AIRequest(
            messages: [AIMessage(role: .user, content: "go")],
            systemPrompt: String(repeating: "s", count: 500))

        await #expect(throws: ToolLoopError.self) {
            try await loop.run(
                request: withPrompt, provider: provider,
                limits: ToolLoopLimits(maxPromptCharacters: projection.characterCount + 100))
        }
    }

    @Test("T-W12-09: a limit of zero trims nothing, so an unsized budget never erases a payload")
    func aZeroLimitTrimsNothing() {
        let trimmed = TrimmedText.trimming("hello", to: 0, note: TrimmedText.toolResultNote)
        #expect(trimmed.text == "hello")
        #expect(trimmed.wasTrimmed == false)
        #expect(trimmed.originalCharacterCount == 5)
    }
}
