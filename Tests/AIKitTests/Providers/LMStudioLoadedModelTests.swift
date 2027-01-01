import Foundation
import Testing
@testable import AIKit

@Suite("LMStudioModels — the one public loaded-chat-model query")
struct LMStudioLoadedModelTests {

    private func transport(_ network: MockHTTPTransport) -> @Sendable (TimeInterval) -> any AIHTTPTransport {
        { _ in network }
    }

    @Test("the loaded llm is the answer, and an embedding model is not")
    func theLoadedChatModelIsTheAnswer() async throws {
        let network = MockHTTPTransport()
        network.body = Data(
            try mintLMStudioHostedModels([
                LMStudioHostedModel(id: "nomic", type: "embeddings", isLoaded: true),
                LMStudioHostedModel(id: "devstral", type: "llm", isLoaded: true),
            ]).utf8)

        let model = try await LMStudioModels.loadedChatModel(
            on: fixtureServerRoot, transport: transport(network))

        #expect(model?.modelId == "devstral")
    }

    @Test("a vision model can serve a chat turn and counts")
    func aVisionModelCounts() async throws {
        let network = MockHTTPTransport()
        network.body = Data(
            try mintLMStudioHostedModels([
                LMStudioHostedModel(id: "qwen-vl", type: "vlm", isLoaded: true),
            ]).utf8)

        let model = try await LMStudioModels.loadedChatModel(
            on: fixtureServerRoot, transport: transport(network))

        #expect(model?.modelId == "qwen-vl")
    }

    @Test("a host with a chat model present but NOT loaded answers nil")
    func presentButNotLoadedIsNil() async throws {
        let network = MockHTTPTransport()
        network.body = Data(
            try mintLMStudioHostedModels([
                LMStudioHostedModel(id: "devstral", type: "llm", isLoaded: false),
                LMStudioHostedModel(id: "mistral", type: "llm", isLoaded: nil),
            ]).utf8)

        let model = try await LMStudioModels.loadedChatModel(
            on: fixtureServerRoot, transport: transport(network))

        #expect(model == nil)
    }

    @Test("the identifier names the provider, so it round-trips as lmstudio/<id>")
    func theIdentifierNamesTheProvider() async throws {
        let network = MockHTTPTransport()
        network.body = Data(
            try mintLMStudioHostedModels([
                LMStudioHostedModel(id: "devstral", type: "llm", isLoaded: true),
            ]).utf8)

        let model = try await LMStudioModels.loadedChatModel(
            on: fixtureServerRoot, transport: transport(network))

        #expect(model?.description == "lmstudio/devstral")
    }

    @Test("a refusing host throws rather than answering nil")
    func aRefusingHostThrows() async throws {
        let network = MockHTTPTransport()
        network.error = URLError(.cannotConnectToHost)

        await #expect(throws: (any Error).self) {
            try await LMStudioModels.loadedChatModel(
                on: fixtureServerRoot, transport: transport(network))
        }
    }
}
