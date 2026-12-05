import CoreKitTestSupport
import Foundation
import NetKit
import Testing

@testable import AIKit

/// What a document says an API's routes are.
struct DocumentedAPI: Sendable, CustomTestStringConvertible {
    let name: String
    /// The page the table was captured from.
    let reference: String
    /// Path and method, as documented.
    let routes: [String: RequestMethod]
    /// What the enum declares, as the enum declares it.
    let declared: [(path: String, method: RequestMethod)]

    var testDescription: String { name }
}

private let documentedAPIs: [DocumentedAPI] = [
    DocumentedAPI(
        name: "OpenAI-shaped",
        reference: "https://lmstudio.ai/docs/developer/openai-compat",
        routes: [
            "/v1/models": .GET,
            "/v1/responses": .POST,
            "/v1/chat/completions": .POST,
            "/v1/completions": .POST,
            "/v1/embeddings": .POST,
        ],
        declared: OpenAIEndPoint.routes
    ),
    DocumentedAPI(
        name: "Anthropic messages",
        reference: "https://docs.anthropic.com/en/api/messages",
        routes: [
            "/v1/messages": .POST,
            "/v1/messages/count_tokens": .POST,
            "/v1/models": .GET,
            "/v1/models/{model_id}": .GET,
        ],
        declared: AnthropicEndPoint.routes
    ),
    DocumentedAPI(
        name: "LM Studio native",
        reference: "https://lmstudio.ai/docs/developer/rest",
        routes: [
            "/api/v1/chat": .POST,
            "/api/v1/models": .GET,
            "/api/v1/models/load": .POST,
            "/api/v1/models/unload": .POST,
            "/api/v1/models/download": .POST,
            "/api/v1/models/download/status": .GET,
        ],
        declared: LMStudioEndPoint.routes
    ),
]

@Suite("EndPointRouteTests — every documented route is a case")
struct EndPointRouteTests {

    @Test("the enum declares exactly the routes its captured document lists", arguments: documentedAPIs)
    func everyDocumentedRouteIsACase(api: DocumentedAPI) throws {
        let declaredPaths = Set(api.declared.map(\.path))
        let documentedPaths = Set(api.routes.keys)

        #expect(
            declaredPaths == documentedPaths,
            """
            \(api.name) drifted from \(api.reference).
            missing from the enum: \(documentedPaths.subtracting(declaredPaths).sorted())
            declared but not documented: \(declaredPaths.subtracting(documentedPaths).sorted())
            """
        )
    }

    @Test("each case carries the method its document gives it", arguments: documentedAPIs)
    func everyRouteCarriesItsMethod(api: DocumentedAPI) throws {
        for route in api.declared {
            let documented = try #require(api.routes[route.path], "\(route.path) is not in \(api.reference)")
            #expect(route.method == documented, "\(api.name) \(route.path)")
        }
    }

    @Test("a declared route list has no duplicate", arguments: documentedAPIs)
    func noDuplicateRoute(api: DocumentedAPI) {
        #expect(Set(api.declared.map(\.path)).count == api.declared.count, "\(api.name)")
    }

    @Test("every OpenAI case builds the path and method its table declares")
    func openAICasesMatchTheTable() throws {
        let address = try makeFixtureAddress()
        let built: [(path: String, method: RequestMethod)] = [
            OpenAIEndPoint.models(address: address, credential: nil),
            OpenAIEndPoint.chatCompletions(
                address: address,
                credential: nil,
                body: try EncodedBody(ChatCompletionRequest(
                    model: "m",
                    messages: [.init(role: "user", content: "hi")],
                    temperature: 0,
                    maxTokens: 1,
                    stream: false,
                    tools: nil,
                    responseFormat: nil
                ))
            ),
            OpenAIEndPoint.responses(
                address: address,
                credential: nil,
                body: try EncodedBody(ResponsesRequest(
                    model: "m",
                    input: [.init(role: "user", content: "hi")],
                    instructions: nil,
                    maxOutputTokens: 1,
                    temperature: 0,
                    stream: false
                ))
            ),
            OpenAIEndPoint.completions(
                address: address,
                credential: nil,
                body: try EncodedBody(CompletionsRequest(model: "m", prompt: "p", maxTokens: 1, temperature: 0, stream: false))
            ),
            OpenAIEndPoint.embeddings(
                address: address,
                credential: nil,
                body: try EncodedBody(EmbeddingsRequest(model: "m", input: ["p"]))
            ),
        ].map { (path: $0.path, method: $0.method) }

        #expect(Set(built.map(\.path)) == Set(OpenAIEndPoint.routes.map(\.path)))
        for route in built {
            let declared = try #require(OpenAIEndPoint.routes.first { $0.path == route.path })
            #expect(route.method == declared.method, "\(route.path)")
        }
    }

    @Test("every Anthropic case builds the path and method its table declares")
    func anthropicCasesMatchTheTable() throws {
        let address = try makeFixtureAddress()
        let messages = [AnthropicMessage(role: "user", content: "hi")]
        let built: [(path: String, method: RequestMethod)] = [
            AnthropicEndPoint.messages(
                address: address,
                credential: nil,
                body: try EncodedBody(AnthropicMessagesRequest(
                    model: "m", messages: messages, system: nil, maxTokens: 1, temperature: 0, stream: false
                ))
            ),
            AnthropicEndPoint.countTokens(
                address: address,
                credential: nil,
                body: try EncodedBody(AnthropicCountTokensRequest(model: "m", messages: messages, system: nil))
            ),
            AnthropicEndPoint.models(address: address, credential: nil),
            AnthropicEndPoint.model(address: address, credential: nil, id: "claude-x"),
        ].map { (path: $0.path, method: $0.method) }

        #expect(built.map(\.path).contains("/v1/models/claude-x"))
        #expect(built.map(\.method) == AnthropicEndPoint.routes.map(\.method))
    }

    @Test("every LM Studio case builds the path and method its table declares")
    func lmStudioCasesMatchTheTable() throws {
        let address = try makeFixtureAddress()
        let built: [(path: String, method: RequestMethod)] = [
            LMStudioEndPoint.chat(
                address: address,
                credential: nil,
                body: try EncodedBody(LMStudioNativeRequest(
                    model: "m",
                    input: [.text("hi")],
                    systemPrompt: nil,
                    temperature: 0,
                    maxOutputTokens: 1,
                    stream: false
                ))
            ),
            LMStudioEndPoint.models(address: address, credential: nil),
            LMStudioEndPoint.loadModel(
                address: address,
                credential: nil,
                body: try EncodedBody(LMStudioModelLoadRequest(model: "m", contextLength: nil, ttl: nil))
            ),
            LMStudioEndPoint.unloadModel(
                address: address, credential: nil, body: try EncodedBody(LMStudioModelUnloadRequest(model: "m"))
            ),
            LMStudioEndPoint.downloadModel(
                address: address, credential: nil, body: try EncodedBody(LMStudioModelDownloadRequest(model: "m"))
            ),
            LMStudioEndPoint.downloadStatus(address: address, credential: nil),
        ].map { (path: $0.path, method: $0.method) }

        #expect(built.map(\.path) == LMStudioEndPoint.routes.map(\.path))
        #expect(built.map(\.method) == LMStudioEndPoint.routes.map(\.method))
    }

    @Test("the HuggingFace file-resolve route is a case, served from the host root")
    func huggingFaceResolveIsACase() throws {
        let request = try NetworkService().createRequest(
            endPoint: HuggingFaceEndPoint.resolveFile(
                id: "mlx-community/Mistral-7B-Instruct-v0.3-4bit",
                revision: "main",
                filename: "model.safetensors"
            )
        )
        #expect(
            request.url?.absoluteString
                == "https://huggingface.co/mlx-community/Mistral-7B-Instruct-v0.3-4bit/resolve/main/model.safetensors"
        )
        #expect(request.url?.path.hasPrefix("/api") == false)
    }

    @Test("the API routes stay under /api")
    func huggingFaceAPIRoutesStayUnderAPI() throws {
        let service = NetworkService()
        let tree = try service.createRequest(endPoint: HuggingFaceEndPoint.listTree(id: "a/b", revision: "main"))
        #expect(tree.url?.path == "/api/models/a/b/tree/main")
        let model = try service.createRequest(endPoint: HuggingFaceEndPoint.getModel(id: "a/b"))
        #expect(model.url?.path == "/api/models/a/b")
    }

    @Test("no AI route literal is written outside an Endpoints directory")
    func noRouteLiteralOutsideEndpoints() throws {
        let sources = Self.repositoryRoot.appending(path: "Sources")
        let offenders = try Self.swiftFiles(under: sources)
            .filter { !$0.path.contains("/Endpoints/") }
            .compactMap { file -> String? in
                let text = try String(contentsOf: file, encoding: .utf8)
                let hits = ["\"/v1", "\"/api/v1", "/resolve/"].filter { text.contains($0) }
                guard !hits.isEmpty else { return nil }
                return "\(file.lastPathComponent): \(hits.joined(separator: ", "))"
            }
        #expect(offenders.isEmpty, "route literals outside Endpoints/: \(offenders)")
    }

    /// The repository root, found from this file rather than from the process's
    /// working directory, which a test runner does not promise.
    static var repositoryRoot: URL {
        TestPackagePaths.packageRoot()
    }

    static func swiftFiles(under directory: URL) throws -> [URL] {
        guard
            let walker = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }
}
