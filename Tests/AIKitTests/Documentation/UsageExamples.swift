import AIKit
import AIKitTestSupport
import CoreKitTestSupport
import Foundation
import Testing

@Suite("The documentation's examples compile and run against the public API")
struct UsageExamples {

    private static let settingsDocument = """
        [[providers]]
        id      = "studio"
        family  = "openai-chat"
        address = "http://192.168.1.20:1234"
        model   = "devstral-small-2507"

        [[providers]]
        id          = "claude"
        family      = "anthropic-messages"
        address     = "https://api.anthropic.com"
        model       = "fixture-anthropic-model"
        api_key_ref = "broker://anthropic/api-key"
        """

    private static func reply(from providerID: String, _ content: String) -> AIResponse {
        AIResponse(
            content: content, model: "fixture", tokensUsed: TokenUsage(prompt: 1, completion: 1),
            latencyMs: 1, providerID: providerID)
    }

    private static var local: MockAIProvider {
        MockAIProvider(id: "studio", responses: [reply(from: "studio", "local")])
    }

    private static var cloud: MockAIProvider {
        MockAIProvider(id: "claude", responses: [reply(from: "claude", "cloud")])
    }

    @Test("a router is built from the settings document, rows in file order")
    func routerFromSettings() throws {
        let toml = Self.settingsDocument
        // snippet: settings
        let settings = try AIProviderSettings.parse(toml: toml, file: "ai.toml")
        let factory = AIProviderFactory(credentials: { reference in "resolved-by-the-host:\(reference)" })
        let providers = try factory.makeAll(settings)
        let router = ProviderRouter(providers: providers.providers)
        // end
        #expect(router.orderedProviders.map(\.id) == ["studio", "claude"])
    }

    @Test("a completion goes to the local provider first")
    func localFirstCompletion() async throws {
        let studio = Self.local
        let claude = Self.cloud
        // snippet: completion
        let router = ProviderRouter(providers: [studio, claude])
        let request = AIRequest(messages: [AIMessage(role: .user, content: "Summarise this diff.")])
        let response = try await router.routeWithFallback(request: request)
        // end
        #expect(response.providerID == "studio")
        #expect(claude.completeCallCount == 0)
    }

    @Test("an unreachable local server falls through to the next provider")
    func fallbackChain() async throws {
        let studio = Self.local
        let claude = Self.cloud
        // snippet: fallback
        studio.shouldThrow = URLError(.cannotConnectToHost)
        let router = ProviderRouter(providers: [studio, claude])
        let request = AIRequest(messages: [AIMessage(role: .user, content: "Hello")])
        let response = try await router.routeWithFallback(request: request)
        // end
        #expect(response.providerID == "claude")
    }

    @Test("a role is a topic the caller ranks providers for")
    func chooseByRole() async throws {
        let studio = Self.local
        let claude = Self.cloud
        // snippet: role
        let router = ProviderRouter(providers: [studio, claude])
        let request = AIRequest(messages: [AIMessage(role: .user, content: "Review this change.")])
        let policy = AIRoutingPolicy(
            topic: "review",
            topicRanking: ["review": ["claude", "studio"], "draft": ["studio", "claude"]])
        let plan = await router.candidates(for: request, policy: policy)
        let response = try await router.routeWithFallback(request: request, providers: plan.selected)
        // end
        #expect(plan.selectedIDs == ["claude", "studio"])
        #expect(response.providerID == "claude")
    }

    @Test("every Swift block in the catalog is one of the compiled snippets")
    func theCatalogShowsOnlyCompiledCode() throws {
        let root = TestPackagePaths.packageRoot()
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath), encoding: .utf8)
        let article = try String(
            contentsOf: root.appending(path: "Sources").appending(path: "AIKit")
                .appending(path: "AIKit.docc").appending(path: "Examples.md"),
            encoding: .utf8)

        func trimmedLines(_ text: Substring) -> [String] {
            text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let snippets = source.components(separatedBy: "// snippet: ").dropFirst().compactMap { part -> [String]? in
            guard let start = part.firstIndex(of: "\n"), let end = part.range(of: "// end") else { return nil }
            return trimmedLines(part[start..<end.lowerBound])
        }
        let blocks = article.components(separatedBy: "```swift\n").dropFirst().compactMap { part -> [String]? in
            guard let end = part.range(of: "```") else { return nil }
            return trimmedLines(part[..<end.lowerBound])
        }

        #expect(blocks.count == 4)
        for block in blocks {
            #expect(snippets.contains(block), "not compiled: \(block.first ?? "")")
        }
    }
}
