import Foundation
import Logging
import NetKit

// MARK: - LMStudioProvider

/// What is LM Studio-specific about an LM Studio server, beyond the wire.
struct LMStudioProvider: AgentProviding, Sendable {

    /// The settings row this provider serves: who it is, where it is, which model, and how long a request may take.
    let entry: AIProviderEntry

    /// What settings call this provider, and what a failed attempt in a
    /// fallback chain names (``AgentProviding/id``).
    var id: String { entry.id }
    /// The LM Studio server root. A server ROOT, no path (BR-AIL-09).
    let baseURL: String
    /// Model identifier as loaded in LM Studio.
    var model: String { entry.model }
    /// Request timeout in seconds, as a ceiling on the caller's own timeout.
    var requestTimeout: TimeInterval { entry.requestTimeout }
    /// Logger for diagnostics.
    private let logger: Logger
    /// How this provider gets a transport, for a given per-call deadline.
    private let transport: @Sendable (TimeInterval) -> any AIHTTPTransport

    // MARK: - Errors

    enum LMStudioError: Error, Equatable, Sendable {
        case connectionRefused(String)
        case rateLimited
        case invalidResponse(String)
        case httpError(Int, String)
        case emptyContent
    }

    /// Serves one configured LM Studio entry.
    init(
        entry: AIProviderEntry,
        logger: Logger = Logger(label: "shikki.lmstudio-provider"),
        transport: @escaping @Sendable (TimeInterval) -> any AIHTTPTransport
    ) throws(AIKitError) {
        baseURL = try entry.serverAddress().description
        self.entry = entry
        self.logger = logger
        self.transport = transport
    }

    /// Serves an LM Studio server at a configured address.
    init(
        id: String = "lmstudio",
        baseURL: String,
        model: String,
        requestTimeout: TimeInterval = AIProviderEntry.defaultRequestTimeout,
        logger: Logger = Logger(label: "shikki.lmstudio-provider"),
        transport: @escaping @Sendable (TimeInterval) -> any AIHTTPTransport
    ) throws(AIKitError) {
        try self.init(
            entry: try AIProviderEntry(
                id: id,
                family: .openAIChat,
                address: baseURL,
                model: model,
                requestTimeout: requestTimeout
            ),
            logger: logger,
            transport: transport
        )
    }

    func run(prompt: String, timeout: TimeInterval) async throws -> String {
        logger.info(
            "LM Studio request",
            metadata: [
                "model": "\(model)",
                "url": "\(baseURL)",
            ])

        let response: AIResponse
        do {
            response = try await provider(timeout: timeout).complete(request: makeRequest(prompt: prompt))
        } catch {
            throw mapped(error)
        }

        let content = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            throw LMStudioError.emptyContent
        }
        return content
    }

    /// The provider that does the wire work, built for one call because the timeout it must honour is that call's
    /// argument.
    func provider(timeout: TimeInterval) -> HTTPAIProvider {
        HTTPAIProvider(
            entry: entry,
            codec: OpenAIChatCodec(),
            network: transport(min(timeout, requestTimeout)),
            displayName: "LM Studio"
        )
    }

    /// The typed request for a raw prompt.
    func makeRequest(prompt: String) -> AIRequest {
        AIRequest(
            messages: [AIMessage(role: .user, content: prompt)],
            temperature: 0.7,
            maxTokens: -1
        )
    }

    /// Every model on the host, loaded or not — `GET /api/v1/models`.
    func hostedModels() async throws -> [LMStudioHostedModel] {
        let address = try entry.serverAddress()
        let transport = self.transport(requestTimeout)
        let reply: LMStudioModelsReply = try await transport.sendRequest(
            endpoint: LMStudioEndPoint.models(address: address, credential: nil)
        )
        return reply.data
    }

    /// Asks the host to load a model — `POST /api/v1/models/load`.
    func load(model: String, contextLength: Int? = nil, ttl: Int? = nil) async throws {
        let address = try entry.serverAddress()
        try await send(
            LMStudioEndPoint.loadModel(
                address: address,
                credential: nil,
                body: try EncodedBody(LMStudioModelLoadRequest(model: model, contextLength: contextLength, ttl: ttl))
            ),
            address: address
        )
    }

    /// Asks the host to unload a model — `POST /api/v1/models/unload`.
    func unload(model: String) async throws {
        let address = try entry.serverAddress()
        try await send(
            LMStudioEndPoint.unloadModel(
                address: address, credential: nil, body: try EncodedBody(LMStudioModelUnloadRequest(model: model))
            ),
            address: address
        )
    }

    /// Sends a management call and reads the status, so a refusal is an error rather than a silently discarded reply
    /// (BR-AIL-19).
    private func send(_ endPoint: any EndPoint, address: AIServerAddress) async throws {
        let transport = self.transport(requestTimeout)
        let reply = try await transport.send(try transport.createRequest(endPoint: endPoint))
        guard 200..<300 ~= reply.status else {
            throw AIKitError.http(
                status: reply.status,
                body: reply.text,
                target: AIRequestTarget(entryID: id, address: address, route: endPoint.path)
            )
        }
    }

    /// Translates what the transport and ``HTTPAIProvider`` throw into this provider's own cases, which
    /// `FallbackProviderChain.isFallbackEligible` reads.
    func mapped(_ error: any Error) -> LMStudioError {
        switch error {
        case let error as LMStudioError:
            return error
        case let error as AIKitError:
            return mapped(aiKitError: error)
        case let error as AIHTTPTransportError:
            return mapped(transportError: error)
        case let error as NetworkError:
            return mapped(networkError: error)
        case let error as URLError:
            return mapped(urlError: error)
        default:
            return .invalidResponse("\(error)")
        }
    }

    private func mapped(aiKitError: AIKitError) -> LMStudioError {
        switch aiKitError {
        case .emptyReply:
            return .emptyContent
        case .http(let status, let body, _):
            if status == 429 {
                return .rateLimited
            }
            return .httpError(status, body.isEmpty ? "HTTP \(status) from \(baseURL)" : body)
        case .requestFailed(let message):
            return .invalidResponse(message)
        case .replyUndecodable(_, let reason):
            return .invalidResponse("Failed to decode response: \(reason)")
        case .streamLineTooLong(let cap, _):
            return .invalidResponse("A streamed line passed the \(cap)-byte cap")
        case .unsupported(let field, let family):
            return .invalidResponse("\(family.displayName) cannot carry '\(field)'")
        case .invalidServerAddress(let value, let reason):
            return .invalidResponse("Not a server address: '\(value)' — \(reason)")
        case .settings:
            return .invalidResponse(aiKitError.localizedDescription)
        default:
            return .invalidResponse(aiKitError.localizedDescription)
        }
    }

    private func mapped(transportError: AIHTTPTransportError) -> LMStudioError {
        switch transportError {
        case .lineExceededCap(let cap):
            return .invalidResponse("A streamed line passed the \(cap)-byte cap")
        case .notAnHTTPResponse:
            return .invalidResponse("The answer was not an HTTP answer")
        }
    }

    private func mapped(networkError: NetworkError) -> LMStudioError {
        switch networkError {
        case .unexpectedStatusCode(429, _):
            return .rateLimited
        case .unexpectedStatusCode(let code, _):
            return .httpError(code, "HTTP \(code) from \(baseURL)")
        case .jsonParsingFailed(let error):
            return .invalidResponse("Failed to decode response: \(error)")
        case .requestFailed(let description):
            return .invalidResponse(description)
        case .invalidData:
            return .invalidResponse("Empty response body")
        case .wsError(let description):
            return .invalidResponse(description)
        case .invalidURL(let description):
            return .invalidResponse("Endpoint formed no URL: \(description)")
        case .bodyEncodingFailed(let cause):
            return .invalidResponse("Request body could not be encoded: \(cause)")
        case .unknown(let underlying):
            return mapped(underlying)
        }
    }

    private func mapped(urlError: URLError) -> LMStudioError {
        switch urlError.code {
        case .cannotConnectToHost, .networkConnectionLost, .timedOut, .cannotFindHost:
            return .connectionRefused(
                "Cannot connect to LM Studio at \(baseURL): \(urlError.localizedDescription)"
            )
        default:
            return .connectionRefused(
                "Network error: \(urlError.localizedDescription)"
            )
        }
    }
}

/// One model on an LM Studio host, as `GET /api/v1/models` reports it.
struct LMStudioHostedModel: Sendable, Codable, Equatable {
    let id: String
    /// `llm`, `embeddings`, … as the host classifies it.
    let type: String?
    /// Whether the host currently has it in memory.
    let isLoaded: Bool?

    enum CodingKeys: String, CodingKey {
        case id, type
        case isLoaded = "is_loaded"
    }
}

/// The `GET /api/v1/models` envelope.
struct LMStudioModelsReply: Sendable, Codable, Equatable {
    let data: [LMStudioHostedModel]
}
