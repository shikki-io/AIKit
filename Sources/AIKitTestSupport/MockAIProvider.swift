import AIKit
import CoreKit
import Foundation
import Logging

private let mockLogger = Logger(label: "aikit.testsupport.mock")

/// Says, once per process, that a test double answered a real request.
private actor MockUsageAnnouncement {
    static let shared = MockUsageAnnouncement()
    private var announced = false

    func announceOnce(_ body: @Sendable () -> Void) {
        guard !announced else { return }
        announced = true
        body()
    }
}

/// Configurable mock AI provider with call tracking and canned responses.
public final class MockAIProvider: AIProvider, Sendable {
    private struct Calls: Sendable {
        var responseIndex = 0
        var completeCount = 0
        var streamCount = 0
        var requests: [AIRequest] = []
        var failure: (any Error)?
        var installed: [String]?
        var inventoryFailure: (any Error)?
    }

    public let id: String
    public let displayName: String
    public let capabilities: AICapabilities
    private let _status: AIProviderStatus
    private let cannedResponses: [AIResponse]
    private let calls = LockedState(Calls())

    /// What ``installedModels()`` answers. `nil` (the default) means the question
    /// does not apply, which the facade reads as USABLE — set an array to gate the
    /// mock on a declared model, or `[]` to model a host with nothing installed.
    public var installedModelsResult: [String]? {
        get { calls.withLock { $0.installed } }
        set { calls.withLock { $0.installed = newValue } }
    }

    /// When set, ``installedModels()`` throws it instead of answering.
    public var inventoryFailure: (any Error)? {
        get { calls.withLock { $0.inventoryFailure } }
        set { calls.withLock { $0.inventoryFailure = newValue } }
    }

    /// When set, every request throws it.
    public var shouldThrow: (any Error)? {
        get { calls.withLock { $0.failure } }
        set { calls.withLock { $0.failure = newValue } }
    }

    public var completeCallCount: Int { calls.withLock { $0.completeCount } }
    public var streamCallCount: Int { calls.withLock { $0.streamCount } }

    /// Every request this mock was asked to serve, in order. Lets a test prove that what the caller put in a request —
    /// an audio input, a system prompt — actually reached the provider.
    public var receivedRequests: [AIRequest] { calls.withLock { $0.requests } }

    /// The most recent request, or nil if the mock was never called.
    public var lastRequest: AIRequest? { receivedRequests.last }

    public var status: AIProviderStatus {
        get async { _status }
    }

    public init(
        id: String = "mock",
        displayName: String = "Mock Provider",
        capabilities: AICapabilities = .textGeneration,
        status: AIProviderStatus = .ready,
        responses: [AIResponse] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.capabilities = capabilities
        self._status = status
        self.cannedResponses = responses
        mockLogger.debug("MockAIProvider built", metadata: ["provider.id": .string(id)])
    }

    /// Logs, on the first served request in this process, that a test double
    /// is answering. See the note on the type.
    private func announceMockUse(_ path: String) async {
        let providerID = id
        await MockUsageAnnouncement.shared.announceOnce {
            mockLogger.warning(
                """
                MockAIProvider is serving AI requests in this process. It is a TEST DOUBLE from \
                AIKitTestSupport: it returns canned text and reaches no model, so any answer it \
                gives is fabricated. If this line appears outside a test run, a mock provider was \
                registered in production — look at which AIKit assembly was built and remove the \
                AIKitTestSupport dependency from the shipping target.
                """,
                metadata: [
                    "provider.id": .string(providerID),
                    "provider.path": .string(path),
                ]
            )
        }
    }

    /// Serves the next canned response, stamped with this mock's own `id` when the canned value does not already name a
    /// provider.
    public func complete(request: AIRequest) async throws -> AIResponse {
        await announceMockUse("complete")
        let (failure, turn) = calls.withLock { calls in
            calls.completeCount += 1
            calls.requests.append(request)
            let turn = calls.responseIndex
            if calls.failure == nil, !cannedResponses.isEmpty { calls.responseIndex += 1 }
            return (calls.failure, turn)
        }
        if let failure {
            throw failure
        }
        guard !cannedResponses.isEmpty else {
            return AIResponse(
                content: "mock response",
                model: "mock-model",
                tokensUsed: TokenUsage(prompt: 10, completion: 5),
                latencyMs: 1,
                providerID: id
            )
        }
        let index = min(turn, cannedResponses.count - 1)
        var response = cannedResponses[index]
        if response.providerID.isEmpty {
            response.providerID = id
        }
        return response
    }

    public func stream(request: AIRequest) async throws -> AsyncThrowingStream<AIChunk, Error> {
        await announceMockUse("stream")
        let failure = calls.withLock { calls in
            calls.streamCount += 1
            return calls.failure
        }
        if let failure {
            throw failure
        }
        let response = try await complete(request: request)
        return AsyncThrowingStream { continuation in
            continuation.yield(AIChunk(delta: response.content, isComplete: true))
            continuation.finish()
        }
    }
}

// MARK: - Inventory

extension MockAIProvider: AIModelInventory {

    /// Answers ``installedModelsResult``, or throws ``inventoryFailure``.
    /// Defaults to `nil` so an existing test's mock stays usable without change.
    public func installedModels(timeout: TimeInterval) async throws -> [String]? {
        if let inventoryFailure { throw inventoryFailure }
        return installedModelsResult
    }
}
