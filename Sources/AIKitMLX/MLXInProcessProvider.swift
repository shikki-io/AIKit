import AIKit
import Foundation
import MLX

import MLXLLM
import MLXLMCommon

/// Errors raised by on-device MLX inference.
enum MLXProviderError: Error, LocalizedError, Equatable, Sendable {
    /// The device has less free memory than the model needs.
    /// Carries both numbers so the refusal names the limit, per S3.7.
    case insufficientRAM(model: String, required: Double, available: Double)
    /// MLX evaluates on the Apple GPU and has no CPU fallback.
    case unsupportedHardware(String)
    /// The weights are not on disk and no downloader was injected.
    case noDownloader(model: String)

    var errorDescription: String? {
        switch self {
        case .insufficientRAM(let model, let required, let available):
            String(
                format: "Insufficient RAM to load %@: need %.1f GB, have %.1f GB available.",
                model,
                required,
                available
            )
        case .unsupportedHardware(let reason):
            "On-device MLX is unavailable: \(reason)"
        case .noDownloader(let model):
            """
            \(model) is not on disk and no downloader was injected. AIKit has \
            no default model root: build one from the host's path layer — \
            MLXHubDownloader(store: ModelStore(paths: paths)) — and pass it in.
            """
        }
    }
}

/// A model that is loaded in this process and can answer.
protocol MLXModelSession: Sendable {
    /// Stream the model's answer to a request, one chunk at a time.
    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIChunk, Error>

    /// Release the weights and whatever GPU cache they hold.
    func unload() async
}

/// Loads the weights a descriptor names and returns a session that can answer.
typealias MLXSessionLoader =
    @Sendable (
        ModelDescriptor,
        @Sendable @escaping (Double) -> Void
    ) async throws -> any MLXModelSession

/// On-device LLM inference through Apple MLX, served as an `AIProvider`.
actor MLXInProcessProvider: AIProvider {

    nonisolated public let id: String
    nonisolated public let displayName: String
    nonisolated public let capabilities: AICapabilities

    /// The model this provider serves.
    nonisolated public let model: ModelDescriptor

    /// The device measurement every load is refused or allowed against.
    private let device: DeviceCapability
    private let loadSession: MLXSessionLoader
    private var session: (any MLXModelSession)?
    private var state: AIProviderStatus

    /// Whether the weights are in memory right now.
    var isLoaded: Bool { session != nil }

    /// Create a provider for one model.
    init(
        model: ModelDescriptor,
        device: DeviceCapability = .current(),
        id: String? = nil,
        displayName: String? = nil,
        capabilities: AICapabilities = [.textGeneration, .synthesis],
        downloader: (any Downloader)? = nil,
        loadSession: MLXSessionLoader? = nil
    ) {
        self.model = model
        self.device = device
        self.id = id ?? RoutePath.joined("mlx", model.id.modelId)
        self.displayName = displayName ?? "Apple MLX — \(model.name)"
        self.capabilities = capabilities
        self.loadSession =
            loadSession ?? { descriptor, progress in
                try await MLXContainerSession.load(
                    descriptor, downloader: downloader, progress: progress)
            }
        self.state = device.canLoad(model) ? .ready : .unavailable
    }

    /// Current status.
    var status: AIProviderStatus {
        get async { state }
    }

    func complete(request: AIRequest) async throws -> AIResponse {
        let startTime = ContinuousClock.now
        var content = ""
        for try await chunk in try await stream(request: request) {
            content += chunk.delta
        }
        let elapsed = startTime.duration(to: .now)
        let latencyMs = elapsed.wholeMilliseconds

        return AIResponse(
            content: content,
            model: modelName,
            tokensUsed: TokenUsage(prompt: nil, completion: nil),
            latencyMs: latencyMs,
            providerID: id
        )
    }

    func stream(request: AIRequest) async throws -> AsyncThrowingStream<AIChunk, Error> {
        let session = try await loadedSession()
        return session.stream(request)
    }

    /// Load the weights now, instead of on the first request.
    func load() async throws {
        _ = try await loadedSession()
    }

    /// Drop the weights and free the GPU memory they hold.
    func unload() async {
        await session?.unload()
        session = nil
        state = device.canLoad(model) ? .ready : .unavailable
    }

    /// The model name a response reports: the HuggingFace id when there is one,
    /// because that is what identifies the weights that actually answered.
    private var modelName: String {
        model.huggingFaceId ?? model.id.modelId
    }

    private func loadedSession() async throws -> any MLXModelSession {
        if let session { return session }

        if let shortfall = device.shortfall(for: model) {
            let error = MLXProviderError.insufficientRAM(
                model: modelName,
                required: shortfall.required,
                available: shortfall.available
            )
            state = .unavailable
            throw error
        }

        state = .loading(progress: 0)
        do {
            let loaded = try await loadSession(model) { [weak self] fraction in
                Task { await self?.report(loadProgress: fraction) }
            }
            session = loaded
            state = .ready
            return loaded
        } catch {
            state = .error(error.localizedDescription)
            throw error
        }
    }

    /// Record download/load progress, ignoring a report that arrives after the
    /// load already finished or failed.
    private func report(loadProgress fraction: Double) {
        guard case .loading = state else { return }
        state = .loading(progress: fraction)
    }
}

/// `MLXModelSession` backed by `mlx-swift-lm` evaluating in this process.
struct MLXContainerSession: MLXModelSession {

    private let container: ModelContainer

    /// Wrap a container that is already loaded.
    init(container: ModelContainer) {
        self.container = container
    }

    /// Load the weights a descriptor names.
    static func load(
        _ model: ModelDescriptor,
        downloader: (any Downloader)? = nil,
        tokenizerLoader: any TokenizerLoader = TransformersTokenizerLoader(),
        progress: @Sendable @escaping (Double) -> Void
    ) async throws -> any MLXModelSession {
        guard hasAppleSiliconGPU else {
            throw MLXProviderError.unsupportedHardware("MLX needs an Apple silicon GPU")
        }

        MLX.Memory.cacheLimit = 512 * 1024 * 1024

        let container: ModelContainer
        if let directory = model.localPath {
            container = try await loadModelContainer(from: directory, using: tokenizerLoader)
            progress(1)
        } else {
            guard let downloader else {
                throw MLXProviderError.noDownloader(model: model.id.modelId)
            }
            container = try await loadModelContainer(
                from: downloader,
                using: tokenizerLoader,
                id: model.huggingFaceId ?? model.id.modelId
            ) {
                progress($0.fractionCompleted)
            }
        }
        return MLXContainerSession(container: container)
    }

    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIChunk, Error> {
        let parameters = GenerateParameters(
            maxTokens: request.maxTokens,
            temperature: Float(request.temperature)
        )
        let container = container

        let (stream, continuation) = AsyncThrowingStream.makeStream(of: AIChunk.self)
        let task = Task {
            do {
                let input = try await container.prepare(
                    input: UserInput(chat: Self.turns(for: request))
                )
                for await event in try await container.generate(
                    input: input,
                    parameters: parameters
                ) {
                    switch event {
                    case .chunk(let text):
                        if !text.isEmpty {
                            continuation.yield(AIChunk(delta: text))
                        }
                    case .info:
                        continue
                    case .toolCall:
                        continue
                    case .rejectedToolCall, .reasoning, .steering:
                        continue
                    }
                }
                continuation.yield(AIChunk(delta: "", isComplete: true))
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    func unload() async {
        MLX.Memory.cacheLimit = 0
        MLX.Memory.clearCache()
    }

    /// MLX evaluates on the Apple GPU; there is no Intel path.
    static var hasAppleSiliconGPU: Bool {
        #if arch(arm64)
            true
        #else
            false
        #endif
    }

    /// Map a request onto MLX's chat turns.
    static func turns(for request: AIRequest) -> [Chat.Message] {
        var turns: [Chat.Message] = []

        if let systemPrompt = request.systemPrompt, !systemPrompt.isEmpty {
            turns.append(.system(systemPrompt))
        }

        for message in request.messages {
            switch message.role {
            case .system:
                turns.append(.system(message.content))
            case .user:
                turns.append(.user(message.content))
            case .assistant:
                turns.append(.assistant(message.content))
            case .tool:
                turns.append(.tool(message.content))
            }
        }

        return turns
    }
}
