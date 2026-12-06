import CoreKit
import Foundation
import NetKit
@testable import AIKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// The mutable half of ``MockHTTPTransport``.
private struct TransportState: Sendable {
    var status: Int = 200
    var body: Data = Data()
    var error: (any Error)?
    var lines: [String] = []
    var lineStreamError: (any Error)?
    var timeout: TimeInterval = AIProviderEntry.defaultRequestTimeout
    var sentRequests: [URLRequest] = []
    var observedLineByteCap: Int?
}

/// A stub ``AIHTTPTransport``: answers with what a test configured, and records every request it was asked to send.
final class MockHTTPTransport: AIHTTPTransport, Sendable {

    private let state = LockedState(TransportState())

    /// Status `send` and `open` report. Default 200.
    var status: Int {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }

    /// Body `send` answers with.
    var body: Data {
        get { state.withLock { $0.body } }
        set { state.withLock { $0.body = newValue } }
    }

    /// Error `send` and `open` throw instead of answering.
    var error: (any Error)? {
        get { state.withLock { $0.error } }
        set { state.withLock { $0.error = newValue } }
    }

    /// Lines `open` yields, in order, when the status is 2xx.
    var lines: [String] {
        get { state.withLock { $0.lines } }
        set { state.withLock { $0.lines = newValue } }
    }

    /// Error the LINE STREAM finishes with, after yielding `lines`.
    var lineStreamError: (any Error)? {
        get { state.withLock { $0.lineStreamError } }
        set { state.withLock { $0.lineStreamError = newValue } }
    }

    /// Seconds the transport puts on a request it builds.
    var timeout: TimeInterval {
        get { state.withLock { $0.timeout } }
        set { state.withLock { $0.timeout = newValue } }
    }

    /// Every request actually SENT, in order. Not every request built.
    var sentRequests: [URLRequest] { state.withLock { $0.sentRequests } }
    /// The byte cap `open` was called with, if it was.
    var observedLineByteCap: Int? { state.withLock { $0.observedLineByteCap } }

    /// The first request sent, for a test that only sends one.
    var sentRequest: URLRequest? { sentRequests.first }

    /// The JSON body of the first request sent.
    func sentBodyObject() throws -> JSONValue? {
        guard let data = sentRequests.first?.httpBody else { return nil }
        return try JSONCodec().decode(JSONValue.self, from: data)
    }

    /// Answers `send` with this JSON text and a 200.
    func answer(json: String, status: Int = 200) {
        self.status = status
        self.body = Data(json.utf8)
    }

    func createRequest(endPoint: EndPoint) throws(NetworkError) -> URLRequest {
        var request = try NetworkService().createRequest(endPoint: endPoint)
        request.timeoutInterval = timeout
        return request
    }

    /// Answers from the configured state, and records the request.
    func sendRequest<T: Decodable & Sendable>(endpoint: EndPoint) async throws -> T {
        let reply = try await send(try createRequest(endPoint: endpoint))
        guard 200..<300 ~= reply.status else {
            throw NetworkError.unexpectedStatusCode(reply.status)
        }
        do {
            return try JSONCodec().decode(T.self, from: reply.body)
        } catch let error as DecodingError {
            throw NetworkError.jsonParsingFailed(error)
        }
    }

    func sendRequest<T: Decodable>(
        endpoint: EndPoint,
        resultHandler: @escaping @Sendable (Result<T, NetworkError>) -> Void
    ) {
        resultHandler(.failure(.requestFailed(description: "MockHTTPTransport has no callback path")))
    }

    func send(_ request: URLRequest) async throws -> AIHTTPReply {
        state.withLock { $0.sentRequests.append(request) }
        if let error { throw error }
        return AIHTTPReply(status: status, body: body)
    }

    func open(_ request: URLRequest, lineByteCap: Int) async throws -> AIHTTPStream {
        state.withLock {
            $0.sentRequests.append(request)
            $0.observedLineByteCap = lineByteCap
        }
        if let error { throw error }

        guard 200..<300 ~= status else {
            let text =
                String(data: body.prefix(lineByteCap), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .rejected(status: status, body: text)
        }

        let lines = self.lines
        let streamError = self.lineStreamError
        let cap = lineByteCap
        return .open(
            status: status,
            lines: AsyncThrowingStream { continuation in
                for line in lines {
                    guard line.utf8.count <= cap else {
                        continuation.finish(throwing: AIHTTPTransportError.lineExceededCap(cap))
                        return
                    }
                    continuation.yield(line)
                }
                continuation.finish(throwing: streamError)
            }
        )
    }
}

extension MockHTTPTransport {

    /// A transport factory that hands the SAME stub whatever the deadline.
    static func factory(_ transport: MockHTTPTransport = MockHTTPTransport())
        -> @Sendable (TimeInterval) -> any AIHTTPTransport {
        { _ in transport }
    }

    /// A factory that also RECORDS every deadline it was asked for, so a test
    /// can prove the caller's shorter timeout still narrows the transport.
    static func recordingFactory(
        _ transport: MockHTTPTransport = MockHTTPTransport(),
        into deadlines: DeadlineLog
    ) -> @Sendable (TimeInterval) -> any AIHTTPTransport {
        { deadline in
            deadlines.record(deadline)
            return transport
        }
    }
}

/// Every deadline a transport factory was asked for, in order.
final class DeadlineLog: Sendable {
    private let recorded = LockedState<[TimeInterval]>([])
    var deadlines: [TimeInterval] { recorded.withLock { $0 } }

    func record(_ deadline: TimeInterval) {
        recorded.withLock { $0.append(deadline) }
    }
}
