import Foundation
import Testing

@testable import AIKit

/// W39 of spec ai-layer-aikit-core-2026-10-31, BR-AIL-26: streaming is a
/// DECLARED capability, not something every provider silently appears to have.
///
/// Operator ruling de4653c7: a facade must say "if we can stream input or
/// output" as a capability. Before this wave `AIProvider` shipped a default
/// `stream()` that called `complete()` and yielded ONE chunk marked finished,
/// so a caller asking "can this provider stream?" got yes from every provider
/// in the package — including a CLI subprocess that buffers a whole answer
/// before saying a word. The flag and this gate make the answer truthful.
@Suite("Streaming is a declared capability (W39, BR-AIL-26)")
struct StreamingCapabilityTests {

    /// A provider that does NOT implement `stream()`, so the protocol
    /// extension's default is what runs. Its capabilities are injected so one
    /// stub covers both sides of the gate.
    private struct BufferingProvider: AIProvider {
        let id = "buffering"
        let displayName = "Buffering"
        let capabilities: AICapabilities
        var status: AIProviderStatus { get async { .ready } }

        func complete(request: AIRequest) async throws -> AIResponse {
            AIResponse(
                content: "whole answer", model: "stub",
                tokensUsed: TokenUsage(prompt: nil, completion: nil), latencyMs: 0,
                providerID: "buffering")
        }
    }

    @Test("T-AIL-54: a provider that never declared streaming refuses instead of faking one chunk")
    func refusesWhenUndeclared() async throws {
        let sut = BufferingProvider(capabilities: .textGeneration)

        await #expect(throws: AIKitError.streamingNotSupported) {
            // WHY: the throw must happen on the call, not on first iteration — a
            // caller that never iterates would otherwise read the refusal as success.
            _ = try await sut.stream(request: AIRequest(messages: [AIMessage(role: .user, content: "hi")]))
        }
    }

    @Test("T-AIL-55: a provider that declares streamingOutput still gets the buffered fallback")
    func declaredProviderStillStreams() async throws {
        let sut = BufferingProvider(capabilities: [.textGeneration, .streamingOutput])

        var chunks: [AIChunk] = []
        for try await chunk in try await sut.stream(request: AIRequest(messages: [AIMessage(role: .user, content: "hi")])) {
            chunks.append(chunk)
        }

        #expect(chunks.count == 1)
        #expect(chunks.first?.delta == "whole answer")
        #expect(chunks.first?.isComplete == true)
    }

    @Test("T-AIL-56: the two new flags are distinct bits and collide with nothing shipped")
    func flagsAreDistinct() {
        #expect(!AICapabilities.streamingOutput.contains(.streamingInput))
        #expect(!AICapabilities.streamingInput.contains(.streamingOutput))

        let shipped: [AICapabilities] = [
            .textGeneration, .translation, .ocr, .imageGeneration, .voiceToText,
            .textToVoice, .inpainting, .embedding, .vision, .toolUse,
            .videoGeneration, .synthesis,
        ]
        for flag in shipped {
            #expect(!flag.contains(.streamingOutput))
            #expect(!flag.contains(.streamingInput))
        }
    }

    @Test("T-AIL-57: declaring streaming does not quietly grant any other capability")
    func streamingIsNotTextGeneration() {
        #expect(!AICapabilities.streamingOutput.contains(.textGeneration))
        #expect(!AICapabilities.streamingInput.contains(.textGeneration))
    }
}
