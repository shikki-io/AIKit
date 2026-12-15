import CoreKit
import Foundation
import NetKit

/// What a family's wire can actually express.
struct WireCodecCapabilities: Sendable, Equatable {

    /// Roles this wire can keep as roles. A role outside the set is refused — never flattened into `"role: text"`,
    /// which forged a transcript the model then read as content (AIKit#18, `AIWireStandard.swift:310-322`).
    let roles: Set<AIMessage.Role>
    /// Whether a system prompt has somewhere to go.
    let systemPrompt: Bool
    /// Whether tool definitions are carried onto this wire by this codec.
    let tools: Bool
    /// Response formats this codec sends. Empty means it sends none.
    let responseFormats: Set<ResponseFormat>
    /// Media input kinds this codec carries. Empty means it carries none.
    let inputKinds: Set<AIMediaKind>
    /// Whether this codec can read a streamed reply.
    let streaming: Bool
}

/// What a codec needs to turn bytes into an ``AIResponse``.
struct WireReplyContext: Sendable, Equatable {
    /// Where the request went, for an error that must name it.
    let target: AIRequestTarget
    /// The model that was ASKED for — used only when the reply names none.
    let requestedModel: String
    /// The id every answer carries (BR-AIL-06).
    let providerID: String
    /// Measured round trip.
    let latencyMs: Int
    /// The `max_tokens` the request carried (after the provider's own budget was applied), for an error that
    /// reports how much of it was used.
    let requestedMaxTokens: Int?

    init(target: AIRequestTarget, requestedModel: String, providerID: String, latencyMs: Int, requestedMaxTokens: Int? = nil) {
        self.target = target
        self.requestedModel = requestedModel
        self.providerID = providerID
        self.latencyMs = latencyMs
        self.requestedMaxTokens = requestedMaxTokens
    }
}

/// Translates ``AIRequest`` onto one family's wire, and the reply back.
protocol WireCodec: Sendable {

    /// The family this codec speaks for.
    var family: AIProviderFamily { get }

    /// What this codec's wire can express.
    var capabilities: WireCodecCapabilities { get }

    /// The wire body for one request.
    func body(
        for request: AIRequest,
        model: String,
        stream: Bool
    ) throws(AIKitError) -> any Encodable & Sendable

    /// The endpoint carrying that body, built from the family's route enum.
    func endpoint(
        for request: AIRequest,
        entry: AIProviderEntry,
        credential: String?,
        stream: Bool
    ) throws(AIKitError) -> any EndPoint

    /// Reads a complete 2xx reply.
    func response(from data: Data, context: WireReplyContext) throws(AIKitError) -> AIResponse

    /// Reads one line of a streamed reply.
    func chunk(fromLine line: String, context: WireReplyContext) throws(AIKitError) -> AIChunk?
}

extension WireCodec {

    /// Refuses everything this codec's wire cannot carry, before a byte is sent (BR-AIL-17).
    func refuseWhatItCannotCarry(_ request: AIRequest, streaming: Bool) throws(AIKitError) {
        if streaming, !capabilities.streaming {
            throw .unsupported(field: "stream", family: family)
        }

        let systemPrompt = request.systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !systemPrompt.isEmpty, !capabilities.systemPrompt {
            throw .unsupported(field: "systemPrompt", family: family)
        }

        if let tools = request.tools, !tools.isEmpty, !capabilities.tools {
            throw .unsupported(field: "tools", family: family)
        }

        if let format = request.responseFormat, !capabilities.responseFormats.contains(format) {
            throw .unsupported(field: "responseFormat=\(format.rawValue)", family: family)
        }

        for input in request.inputs where !capabilities.inputKinds.contains(input.kind) {
            throw .unsupported(field: "inputs[].kind=\(input.kind.rawValue)", family: family)
        }

        for message in request.messages {
            guard capabilities.roles.contains(message.role) else {
                throw .unsupported(field: "messages[].role=\(message.role.rawValue)", family: family)
            }
            for call in message.toolCalls ?? [] where (call.id ?? "").isEmpty {
                throw .unsupported(field: "messages[].toolCalls[].id is missing", family: family)
            }
            if message.role == .tool, (message.toolCallId ?? "").isEmpty {
                throw .unsupported(field: "messages[].toolCallId is missing", family: family)
            }
            if !message.images.isNilOrEmpty, !capabilities.inputKinds.contains(.image) {
                throw .unsupported(field: "messages[].images", family: family)
            }
        }
    }

    /// `body` encoded for its endpoint, or the request is refused.
    func encoded(_ body: some Encodable) throws(AIKitError) -> EncodedBody {
        do {
            return try EncodedBody(body)
        } catch {
            throw .requestFailed(
                "The \(family.displayName) request body could not be encoded, so nothing was sent: \(error)"
            )
        }
    }

    /// The text payload of an SSE line, or nil when the line is not one.
    func ssePayload(of line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        let payload = trimmed.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        return payload.isEmpty ? nil : payload
    }

    /// Decodes one JSON value, reporting a failure against the target.
    func decode<T: Decodable>(
        _ type: T.Type,
        from data: Data,
        context: WireReplyContext
    ) throws(AIKitError) -> T {
        do {
            return try JSONCodec().decode(type, from: data)
        } catch {
            throw .replyUndecodable(target: context.target, reason: "\(error)")
        }
    }
}

extension Optional where Wrapped == [Data] {
    /// True when there is nothing there, either way of having nothing.
    var isNilOrEmpty: Bool { self?.isEmpty ?? true }
}
