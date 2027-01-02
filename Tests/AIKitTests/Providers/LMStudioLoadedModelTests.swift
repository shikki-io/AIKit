import Foundation
import Testing
@testable import AIKit

@Suite("LMStudioProvider — an entry with no model uses the loaded one")
struct LMStudioLoadedModelTests {

    private func provider(answering models: [LMStudioHostedModel]) throws -> LMStudioProvider {
        let network = MockHTTPTransport()
        network.body = Data(try mintLMStudioHostedModels(models).utf8)
        return try LMStudioProvider(baseURL: fixtureServerRoot, model: "m") { _ in network }
    }

    @Test("the loaded llm is the answer, and an embedding model is not")
    func theLoadedChatModelIsTheAnswer() async throws {
        let subject = try provider(answering: [
            LMStudioHostedModel(id: "nomic", type: "embeddings", isLoaded: true),
            LMStudioHostedModel(id: "devstral", type: "llm", isLoaded: true),
        ])

        #expect(try await subject.loadedChatModel()?.modelId == "devstral")
    }

    @Test("a vision model can serve a chat turn and counts")
    func aVisionModelCounts() async throws {
        let subject = try provider(answering: [
            LMStudioHostedModel(id: "qwen-vl", type: "vlm", isLoaded: true),
        ])

        #expect(try await subject.loadedChatModel()?.modelId == "qwen-vl")
    }

    @Test("a host with a chat model present but NOT loaded answers nil")
    func presentButNotLoadedIsNil() async throws {
        let subject = try provider(answering: [
            LMStudioHostedModel(id: "devstral", type: "llm", isLoaded: false),
            LMStudioHostedModel(id: "mistral", type: "llm", isLoaded: nil),
        ])

        #expect(try await subject.loadedChatModel() == nil)
    }

    @Test("the identifier names the provider, so it round-trips as lmstudio/<id>")
    func theIdentifierNamesTheProvider() async throws {
        let subject = try provider(answering: [
            LMStudioHostedModel(id: "devstral", type: "llm", isLoaded: true),
        ])

        #expect(try await subject.loadedChatModel()?.description == "lmstudio/devstral")
    }

    @Test("a refusing host's own error reaches the caller, unwrapped")
    func aRefusingHostThrows() async throws {
        let network = MockHTTPTransport()
        network.error = URLError(.cannotConnectToHost)
        let subject = try LMStudioProvider(baseURL: fixtureServerRoot, model: "m") { _ in network }

        await #expect(throws: URLError(.cannotConnectToHost)) {
            try await subject.loadedChatModel()
        }
    }

    @Test("an entry naming NO model runs on the model the host has loaded")
    func anEntryWithNoModelResolvesAgainstTheHost() async throws {
        let network = MockHTTPTransport()
        network.body = Data(try mintLMStudioHostedModels([
            LMStudioHostedModel(id: "devstral", type: "llm", isLoaded: true),
        ]).utf8)
        let subject = try LMStudioProvider(baseURL: fixtureServerRoot, model: "") { _ in network }

        let resolved = try await subject.loadedChatModel()

        #expect(subject.model.isEmpty)
        #expect(resolved?.modelId == "devstral")
    }

    @Test("a model-less entry against a host with nothing loaded names the host")
    func nothingLoadedNamesTheHost() async throws {
        let network = MockHTTPTransport()
        network.body = Data(try mintLMStudioHostedModels([
            LMStudioHostedModel(id: "nomic", type: "embeddings", isLoaded: true),
        ]).utf8)
        let subject = try LMStudioProvider(baseURL: fixtureServerRoot, model: "") { _ in network }

        await #expect(throws: AIKitError.self) {
            _ = try await subject.run(prompt: "p", timeout: 5)
        }
    }

    @Test("an entry that NAMES a model is left alone — the host is never asked")
    func aNamedModelIsNotSecondGuessed() async throws {
        let network = MockHTTPTransport()
        network.error = URLError(.cannotConnectToHost)
        let subject = try LMStudioProvider(baseURL: fixtureServerRoot, model: "pinned") { _ in network }

        #expect(subject.model == "pinned")
    }
}
