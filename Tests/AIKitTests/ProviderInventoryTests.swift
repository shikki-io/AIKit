import AIKitTestSupport
import Foundation
import os
import Testing
@testable import AIKit

@Suite("the facade answers which declared providers can actually serve")
struct ProviderInventoryTests {

    /// A provider with NO inventory capability, to prove it is kept rather than
    /// skipped. `MockAIProvider` cannot play this part: it conforms.
    private struct Opaque: AIProvider {
        let id: String
        var displayName: String { id }
        var capabilities: AICapabilities { .textGeneration }
        var status: AIProviderStatus { get async { .ready } }
        func complete(request: AIRequest) async throws -> AIResponse {
            AIResponse(
                content: "unused", model: "m",
                tokensUsed: TokenUsage(prompt: 0, completion: 0),
                latencyMs: 0, providerID: id)
        }
    }

    private struct Unreachable: Error, LocalizedError {
        var errorDescription: String? { "connection refused" }
    }

    private func mock(_ id: String, installed: [String]?) -> MockAIProvider {
        let provider = MockAIProvider(id: id)
        provider.installedModelsResult = installed
        return provider
    }

    @Test("a host holding the declared model is usable")
    func declaredModelPresent() async {
        let found = await ProviderRouter(providers: []).availableProviders(
            [mock("lmstudio", installed: ["qwen3-30b", "gemma"])],
            models: ["lmstudio": "qwen3-30b"])
        #expect(found.usable == ["lmstudio"])
        #expect(found.skipped.isEmpty)
    }

    @Test("a host missing the declared model is skipped, and the model is named")
    func declaredModelAbsent() async {
        // `onSkip` is @Sendable, so the log cannot be a captured local var.
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let found = await ProviderRouter(providers: []).availableProviders(
            [mock("ollama", installed: ["llama3"])],
            models: ["ollama": "qwen3-30b"],
            onSkip: { line in lines.withLock { $0.append(line) } })
        #expect(found.usable.isEmpty)
        #expect(found.skipped.first?.model == "qwen3-30b")
        #expect(
            lines.withLock(\.first)?.contains("qwen3-30b") == true,
            "the operator must see WHICH model is missing, not just that one is")
    }

    @Test("preference order is preserved, not sorted")
    func orderIsPreserved() async {
        let found = await ProviderRouter(providers: []).availableProviders([
            mock("zeta", installed: nil),
            mock("alpha", installed: nil),
        ])
        #expect(found.usable == ["zeta", "alpha"], "declared order IS the preference")
    }

    @Test("nil means the question does not apply — the provider is KEPT, not skipped")
    func nilInventoryIsUsable() async {
        let found = await ProviderRouter(providers: []).availableProviders(
            [mock("claude-cli", installed: nil)], models: ["claude-cli": "sonnet"])
        #expect(found.usable == ["claude-cli"])
        #expect(found.skipped.isEmpty, "a CLI tool has no model list; that is not an absence")
    }

    @Test("a provider that cannot be asked at all is kept")
    func opaqueProviderIsUsable() async {
        let found = await ProviderRouter(providers: []).availableProviders(
            [Opaque(id: "on-device")], models: ["on-device": "whatever"])
        #expect(found.usable == ["on-device"])
    }

    @Test("an unreachable host is skipped in the transport's own words")
    func unreachableHostIsSkipped() async {
        let provider = mock("mlx", installed: nil)
        provider.inventoryFailure = Unreachable()
        let found = await ProviderRouter(providers: []).availableProviders(
            [provider], models: ["mlx": "qwen"])
        #expect(found.usable.isEmpty)
        #expect(found.skipped.first?.reason.contains("connection refused") == true)
    }

    @Test("an empty host says so, rather than reporting a count of zero models")
    func emptyHostReads() async {
        let found = await ProviderRouter(providers: []).availableProviders(
            [mock("fresh", installed: [])], models: ["fresh": "qwen"])
        #expect(found.skipped.first?.reason == "the host has no model installed")
    }

    @Test("no declared model means the row is not model-gated")
    func noDeclaredModelIsUsable() async {
        let found = await ProviderRouter(providers: []).availableProviders(
            [mock("any", installed: ["x"])])
        #expect(found.usable == ["any"], "nothing was asked for, so nothing is missing")
    }

    @Test("a mixed chain keeps the usable ones and reports every skip")
    func mixedChain() async {
        let found = await ProviderRouter(providers: []).availableProviders(
            [
                mock("has-it", installed: ["qwen"]),
                mock("lacks-it", installed: ["other"]),
                mock("cli", installed: nil),
            ],
            models: ["has-it": "qwen", "lacks-it": "qwen", "cli": "qwen"])
        #expect(found.usable == ["has-it", "cli"])
        #expect(found.skipped.map(\.providerID) == ["lacks-it"])
    }

    /// Ollama lists `llama3:latest` for a model pulled as `llama3` and accepts
    /// either spelling, so an exact compare skips a provider that can serve.
    /// The tag is implicit on either side and nowhere else.
    /// Ollama lists `llama3:latest` for a model pulled as `llama3` and accepts
    /// either spelling, so an exact compare skips a provider that can serve.
    /// The tag is implicit on either side and nowhere else.
    @Test(
        "the implicit :latest matches on either side",
        arguments: [
            (["llama3:latest"], "llama3"),
            (["llama3"], "llama3:latest"),
            (["LLAMA3:LATEST"], "llama3"),
        ] as [([String], String)]
    )
    func theLatestTagIsImplicit(installed: [String], model: String) {
        #expect(ProviderRouter.holds(installed, model: model))
    }

    /// A different tag is a different model: `llama3:70b-q4` is another
    /// quantisation, not a near-enough match.
    @Test(
        "another tag is a different model",
        arguments: [
            (["llama3:70b-q4"], "llama3"),
            (["llama3"], "llama3:70b-q4"),
            (["mistral:latest"], "llama3"),
        ] as [([String], String)]
    )
    func anotherTagIsNotTheSameModel(installed: [String], model: String) {
        #expect(!ProviderRouter.holds(installed, model: model))
    }

}
