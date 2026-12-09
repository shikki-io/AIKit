import CoreKit
import Foundation
import NetKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// One complete HTTP answer: the status, and the bytes, both kept.
struct AIHTTPReply: Sendable, Equatable {
    let status: Int
    let body: Data

    init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }

    /// The body as text, for an error that has to carry the server's own words.
    var text: String {
        String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

/// What opening a streaming request produced, decided by the status BEFORE any
/// body byte is handed to a caller (BR-AIL-19).
enum AIHTTPStream: Sendable {
    /// 2xx: the line stream is live.
    case open(status: Int, lines: AsyncThrowingStream<String, any Error>)
    /// Non-2xx: nothing was streamed, and this is what the server said
    /// instead, read up to the caller's byte cap.
    case rejected(status: Int, body: String)
}

/// What the transport itself can fail at, as opposed to what a server says.
enum AIHTTPTransportError: Error, Sendable, Equatable {
    /// One line passed the byte cap with no newline in sight. The provider re-throws this as
    /// ``AIKitError/streamLineTooLong(cap:target:)``, which can name where the request went.
    case lineExceededCap(Int)
    /// The answer was not an HTTP answer at all, so it has no status.
    case notAnHTTPResponse
}

/// How AIKit sends an HTTP request and reads what comes back.
protocol AIHTTPTransport: NetworkProtocol {

    /// Sends a request and returns the status with the whole body.
    ///
    /// `@concurrent` (BR-62-03): the network leaf. Marked here AND on the
    /// `URLSessionHTTPTransport` witness, so a direct call on the concrete
    /// type leaves the caller too and not only a call through this protocol.
    @concurrent
    func send(_ request: URLRequest) async throws -> AIHTTPReply

    /// Opens a streaming request, reading the status before any body byte.
    ///
    /// `@concurrent`: the same, and it holds a line-by-line read open for the
    /// life of the answer.
    @concurrent
    func open(_ request: URLRequest, lineByteCap: Int) async throws -> AIHTTPStream
}

/// The production transport: `URLSession`, with the entry's timeout on every request it builds.
struct URLSessionHTTPTransport: AIHTTPTransport {

    /// Seconds a single request may take.
    let timeout: TimeInterval
    /// The `URLSession` requests go out on. Its own `timeoutIntervalForRequest`
    /// is left alone; the per-request value below is what applies.
    private let session: URLSession
    /// NetKit's own request builder, reached through a type that does not
    /// override it, so URL, header and body construction stay in one place.
    private let builder = NetworkService()

    init(timeout: TimeInterval = AIProviderEntry.defaultRequestTimeout, session: URLSession = .shared) {
        self.timeout = timeout
        self.session = session
    }

    /// `throws(NetworkError)` since NetKit 3.0.0: the inherited builder reports an endpoint that forms no URL, and a
    /// body JSON cannot represent, instead of trapping on the first and dropping the second.
    func createRequest(endPoint: EndPoint) throws(NetworkError) -> URLRequest {
        var request = try builder.createRequest(endPoint: endPoint)
        request.timeoutInterval = timeout
        return request
    }

    @concurrent
    func send(_ request: URLRequest) async throws -> AIHTTPReply {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIHTTPTransportError.notAnHTTPResponse
        }
        return AIHTTPReply(status: http.statusCode, body: data)
    }

    @concurrent
    func open(_ request: URLRequest, lineByteCap: Int) async throws -> AIHTTPStream {
        #if canImport(FoundationNetworking)
            let (status, bytes) = try await Self.openByDelegate(request, timeout: timeout)
            return try await Self.reading(status: status, bytes: bytes, cap: lineByteCap)
        #else
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIHTTPTransportError.notAnHTTPResponse
            }
            return try await Self.reading(status: http.statusCode, bytes: bytes, cap: lineByteCap)
        #endif
    }

    /// Turns a status and a byte sequence into the stream a caller sees.
    private static func reading<Bytes: AsyncSequence & Sendable>(
        status: Int,
        bytes: Bytes,
        cap: Int
    ) async throws -> AIHTTPStream where Bytes.Element == UInt8 {
        guard 200..<300 ~= status else {
            var collected = Data()
            for try await byte in bytes {
                collected.append(byte)
                if collected.count >= cap { break }
            }
            let text =
                String(data: collected, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .rejected(status: status, body: text)
        }

        return .open(status: status, lines: Self.lines(of: bytes, cap: cap))
    }

    /// Splits a byte sequence into newline-terminated lines, refusing a line that passes `cap` without one.
    private static func lines<Bytes: AsyncSequence & Sendable>(
        of bytes: Bytes,
        cap: Int
    ) -> AsyncThrowingStream<String, any Error> where Bytes.Element == UInt8 {
        AsyncThrowingStream { continuation in
            let task = Task {
                var line = Data()
                do {
                    for try await byte in bytes {
                        if byte == UInt8(ascii: "\n") {
                            continuation.yield(Self.text(of: line))
                            line.removeAll(keepingCapacity: true)
                            continue
                        }
                        line.append(byte)
                        guard line.count <= cap else {
                            throw AIHTTPTransportError.lineExceededCap(cap)
                        }
                    }
                    if !line.isEmpty {
                        continuation.yield(Self.text(of: line))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    /// One line's text. A line that is not UTF-8 is handed over as empty rather than throwing: SSE keep-alives and
    /// comment lines are not payload, and a codec reading an empty line returns no chunk.
    private static func text(of line: Data) -> String {
        var bytes = line
        if bytes.last == UInt8(ascii: "\r") { bytes.removeLast() }
        return String(data: bytes, encoding: .utf8) ?? ""
    }
}

#if canImport(FoundationNetworking)

    extension URLSessionHTTPTransport {

        /// Sends `request` and resolves when the response HEAD arrives, with the status and a live byte stream of the
        /// body (W30).
        fileprivate static func openByDelegate(
            _ request: URLRequest,
            timeout: TimeInterval
        ) async throws -> (status: Int, bytes: AsyncThrowingStream<UInt8, any Error>) {
            let (bytes, continuation) = AsyncThrowingStream<UInt8, any Error>.makeStream()
            let delegate = ByteStreamDelegate(continuation: continuation)

            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = timeout
            let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            let task = session.dataTask(with: request)

            continuation.onTermination = { @Sendable _ in
                task.cancel()
                session.invalidateAndCancel()
            }

            let status: Int = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { head in
                    delegate.awaitHead(head)
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
            return (status, bytes)
        }
    }

    /// Feeds a byte stream from `URLSessionDataDelegate` callbacks, and resolves the status once.
    private final class ByteStreamDelegate: NSObject, URLSessionDataDelegate, Sendable {

        private struct Head: Sendable {
            var waiting: CheckedContinuation<Int, any Error>?
            var verdict: Result<Int, any Error>?
        }

        private let continuation: AsyncThrowingStream<UInt8, any Error>.Continuation
        private let head = LockedState(Head())

        init(continuation: AsyncThrowingStream<UInt8, any Error>.Continuation) {
            self.continuation = continuation
            super.init()
        }

        /// Takes the caller's continuation, or resumes it at once if the HEAD already landed.
        func awaitHead(_ continuation: CheckedContinuation<Int, any Error>) {
            let verdict = head.withLock { head in
                if head.verdict == nil { head.waiting = continuation }
                return head.verdict
            }
            if let verdict { continuation.resume(with: verdict) }
        }

        /// Resumes the waiting caller exactly once; later calls do nothing.
        private func settle(_ result: Result<Int, any Error>) {
            let waiting: CheckedContinuation<Int, any Error>? = head.withLock { head in
                guard head.verdict == nil else { return nil }
                head.verdict = result
                defer { head.waiting = nil }
                return head.waiting
            }
            waiting?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                settle(.failure(AIHTTPTransportError.notAnHTTPResponse))
                completionHandler(.cancel)
                return
            }
            settle(.success(http.statusCode))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            for byte in data {
                continuation.yield(byte)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            if let error {
                settle(.failure(error))
                continuation.finish(throwing: error)
            } else {
                settle(.failure(AIHTTPTransportError.notAnHTTPResponse))
                continuation.finish()
            }
            session.finishTasksAndInvalidate()
        }
    }

#endif

/// A `NetworkProtocol` that puts a caller's timeout on the request it builds.
struct TimeoutNetworkService: NetworkProtocol {
    /// Seconds a single request may take.
    let timeoutInterval: TimeInterval
    private let base = NetworkService()

    init(timeoutInterval: TimeInterval) {
        self.timeoutInterval = timeoutInterval
    }

    func createRequest(endPoint: EndPoint) throws(NetworkError) -> URLRequest {
        var request = try base.createRequest(endPoint: endPoint)
        request.timeoutInterval = timeoutInterval
        return request
    }
}
