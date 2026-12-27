import CoreKit
import Foundation
import NetKit

/// The one entry point for talking to an AI server over HTTP, local or remote.
struct HTTPAIProvider: AIProvider, Sendable {

    let id: String
    let displayName: String
    let capabilities: AICapabilities

    /// Who, where, which model — as the operator configured it.
    let entry: AIProviderEntry
    /// Request in, reply out, for this entry's family.
    let codec: any WireCodec
    /// Bytes out, status and bytes in.
    let network: any AIHTTPTransport
    /// The resolved secret, when the entry names one. Never stored in settings (BR-AIL-20): the entry carries an
    /// `apiKeyRef` and a broker resolves it before the provider is built.
    let credential: String?

    /// Builds a provider for one settings entry, with its codec given explicitly.
    init(
        entry: AIProviderEntry,
        codec: any WireCodec,
        network: any AIHTTPTransport,
        credential: String? = nil,
        displayName: String? = nil,
        capabilities: AICapabilities? = nil
    ) {
        self.id = entry.id
        self.displayName = displayName ?? "\(entry.id) (\(entry.family.displayName))"
        self.capabilities = capabilities ?? Self.capabilities(of: codec, entry: entry)
        self.entry = entry
        self.codec = codec
        self.network = network
        self.credential = credential
    }

    /// Builds a provider for one settings entry, resolving the codec from its family.
    init(
        entry: AIProviderEntry,
        network: any AIHTTPTransport,
        credential: String? = nil,
        displayName: String? = nil,
        capabilities: AICapabilities? = nil
    ) throws(AIKitError) {
        self.init(
            entry: entry,
            codec: try entry.family.codec(),
            network: network,
            credential: credential,
            displayName: displayName,
            capabilities: capabilities
        )
    }

    /// Builds a provider for one settings entry on the production transport, carrying the entry's own timeout.
    init(
        entry: AIProviderEntry,
        credential: String? = nil,
        displayName: String? = nil,
        capabilities: AICapabilities? = nil
    ) throws(AIKitError) {
        try self.init(
            entry: entry,
            network: URLSessionHTTPTransport(timeout: entry.requestTimeout),
            credential: credential,
            displayName: displayName,
            capabilities: capabilities
        )
    }

    /// What a codec's wire can actually serve, as `AICapabilities`.
    private static func capabilities(
        of codec: any WireCodec,
        entry: AIProviderEntry
    ) -> AICapabilities {
        var capabilities: AICapabilities = .textGeneration
        if codec.capabilities.tools {
            capabilities.insert(.toolUse)
        }
        // WHY: the codec already states whether its wire carries a stream, so the
        // provider's declared capability is derived from it rather than assumed (BR-AIL-26).
        if codec.capabilities.streaming {
            capabilities.insert(.streamingOutput)
        }
        if codec.capabilities.inputKinds.contains(.image) {
            capabilities.insert(.vision)
        }
        // WHY the family and not the codec: holding a model resident is a HOST
        // facility (LM Studio's own load endpoint), not a property of the wire
        // format. An OpenAI-compatible server speaking the same codec has no
        // such endpoint, so deriving this from the codec would claim a
        // capability most hosts do not have.
        if entry.family == .lmStudioNative {
            capabilities.insert(.warmUp)
        }
        return capabilities
    }

    /// Ask LM Studio to hold `model` resident — `POST /api/v1/models/load`.
    @concurrent
    public func warmUp(model: String, ttl: Duration?) async throws {
        guard capabilities.contains(.warmUp) else {
            throw AIKitError.warmUpNotSupported
        }
        let address = try entry.serverAddress()
        let endpoint = LMStudioEndPoint.loadModel(
            address: address,
            credential: credential,
            body: try EncodedBody(
                LMStudioModelLoadRequest(
                    model: model,
                    contextLength: nil,
                    // The host counts seconds; Duration is the caller's unit.
                    ttl: ttl.map { Int($0.components.seconds) }
                )
            )
        )
        let reply = try await network.send(try network.createRequest(endPoint: endpoint))
        guard 200..<300 ~= reply.status else {
            throw AIKitError.http(
                status: reply.status,
                body: reply.text,
                target: AIRequestTarget(entry: entry, address: address, route: endpoint.path)
            )
        }
    }

    var status: AIProviderStatus {
        get async { .ready }
    }

    @concurrent
    func complete(request asked: AIRequest) async throws -> AIResponse {
        let start = ContinuousClock.now
        // A reasoning provider's declared output budget and effort apply here, once, for every family.
        let request = entry.applyingReasoning(to: asked)
        let endpoint = try codec.endpoint(for: request, entry: entry, credential: credential, stream: false)
        let target = AIRequestTarget(entry: entry, address: try entry.serverAddress(), route: endpoint.path)
        let urlRequest = try network.createRequest(endPoint: endpoint)

        let reply = try await network.send(urlRequest)
        guard 200..<300 ~= reply.status else {
            throw AIKitError.http(status: reply.status, body: reply.text, target: target)
        }

        return try codec.response(
            from: reply.body,
            context: WireReplyContext(
                target: target,
                requestedModel: entry.model,
                providerID: id,
                latencyMs: Self.milliseconds(since: start),
                requestedMaxTokens: request.maxTokens
            )
        )
    }

    @concurrent
    func stream(request asked: AIRequest) async throws -> AsyncThrowingStream<AIChunk, Error> {
        let start = ContinuousClock.now
        let request = entry.applyingReasoning(to: asked)
        let endpoint = try codec.endpoint(for: request, entry: entry, credential: credential, stream: true)
        let target = AIRequestTarget(entry: entry, address: try entry.serverAddress(), route: endpoint.path)
        let urlRequest = try network.createRequest(endPoint: endpoint)

        let lines: AsyncThrowingStream<String, any Error>
        switch try await network.open(urlRequest, lineByteCap: entry.streamLineByteCap) {
        case .open(_, let opened):
            lines = opened
        case .rejected(let status, let body):
            throw AIKitError.http(status: status, body: body, target: target)
        }

        let context = WireReplyContext(
            target: target,
            requestedModel: entry.model,
            providerID: id,
            latencyMs: Self.milliseconds(since: start)
        )
        let codec = self.codec

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in lines {
                        if let chunk = try codec.chunk(fromLine: line, context: context) {
                            continuation.yield(chunk)
                        }
                    }
                    continuation.finish()
                } catch AIHTTPTransportError.lineExceededCap(let cap) {
                    continuation.finish(throwing: AIKitError.streamLineTooLong(cap: cap, target: target))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        start.duration(to: .now).wholeMilliseconds
    }
}

// MARK: - Inventory

/// The OpenAI `/v1/models` envelope: `{"data": [{"id": "..."}]}`. At file scope
/// beside `LMStudioModelsReply`, which answers the same question for its host.
struct OpenAIModelsReply: Sendable, Codable, Equatable {
    let data: [OpenAIModelRow]
}

/// One row of that envelope. Only the id is read: the rest varies by host.
struct OpenAIModelRow: Sendable, Codable, Equatable {
    let id: String
}

/// What the host actually holds, asked over the OpenAI-compatible `/v1/models`
/// that LM Studio, Ollama, mlx-lm and llama.cpp all serve.
///
/// Deliberately NOT folded into ``status``, which answers `.ready` without a
/// request: callers treat `status` as free, and a network round trip behind a
/// property that reads as a constant would surprise every one of them.
extension HTTPAIProvider: AIModelInventory {

    func installedModels(timeout: TimeInterval) async throws -> [String]? {
        let address = try entry.serverAddress()
        let endpoint = OpenAIEndPoint.models(address: address, credential: credential)
        var request = try network.createRequest(endPoint: endpoint)
        // The probe's own bound, NOT the entry's request timeout: on a budgeted
        // pickup stage that is the ceiling plus a minute, and an unreachable host
        // would park the caller for all of it.
        request.timeoutInterval = timeout
        let reply = try await network.send(request)
        guard 200..<300 ~= reply.status else {
            throw AIKitError.http(
                status: reply.status, body: reply.text,
                target: AIRequestTarget(entry: entry, address: address, route: endpoint.path))
        }
        return try JSONCodec().decode(OpenAIModelsReply.self, from: reply.body).data.map(\OpenAIModelRow.id)
    }
}
