import CoreKit
import Foundation
import MLXLMCommon
import Testing

@testable import AIKit
@testable import AIKitMLX

/// Stub `MLXModelSession` — the seam that keeps this suite off the real MLX runtime.
final class MockMLXModelSession: MLXModelSession, Sendable {
    private let seen = LockedState<[AIRequest]>([])
    private let unloads = LockedState(0)

    /// Deltas this session yields, in order.
    let chunks: [String]
    /// Injected failure, thrown instead of yielding anything.
    let shouldThrow: (any Error)?

    init(chunks: [String] = ["Hello", " world"], shouldThrow: Error? = nil) {
        self.chunks = chunks
        self.shouldThrow = shouldThrow
    }

    /// Every request that reached this session.
    var requests: [AIRequest] { seen.withLock { $0 } }
    /// How many times the provider released it.
    var unloadCount: Int { unloads.withLock { $0 } }

    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIChunk, Error> {
        seen.withLock { $0.append(request) }
        let chunks = chunks
        let shouldThrow = shouldThrow
        return AsyncThrowingStream { continuation in
            if let shouldThrow {
                continuation.finish(throwing: shouldThrow)
                return
            }
            for chunk in chunks {
                continuation.yield(AIChunk(delta: chunk))
            }
            continuation.yield(AIChunk(delta: "", isComplete: true))
            continuation.finish()
        }
    }

    func unload() async {
        unloads.withLock { $0 += 1 }
    }
}

/// Stands in for `MLXContainerSession.load`, counting loads so a test can tell
/// a cached session from a reloaded one.
final class MockMLXSessionLoader: Sendable {
    let session: MockMLXModelSession
    /// Injected failure, thrown instead of returning a session.
    let shouldThrow: (any Error)?
    /// Fractions handed to the progress callback before returning.
    let progressToReport: [Double]

    private let asked = LockedState<[ModelDescriptor]>([])

    init(
        session: MockMLXModelSession = MockMLXModelSession(),
        shouldThrow: Error? = nil,
        progressToReport: [Double] = []
    ) {
        self.session = session
        self.shouldThrow = shouldThrow
        self.progressToReport = progressToReport
    }

    /// Descriptors this loader was asked for, one per load.
    var descriptors: [ModelDescriptor] { asked.withLock { $0 } }
    var callCount: Int { asked.withLock { $0.count } }

    /// The `MLXSessionLoader` to hand the provider.
    var load: MLXSessionLoader {
        { [self] descriptor, progress in
            asked.withLock { $0.append(descriptor) }
            for fraction in progressToReport {
                progress(fraction)
            }
            if let shouldThrow {
                throw shouldThrow
            }
            return session
        }
    }
}

private let gemmaID = "mlx-community/gemma-4-4b-it-4bit"

private func makeModel(
    modelId: String = gemmaID,
    name: String = "Gemma 4 4B Instruct",
    minRAMGB: Double? = 3.2,
    estimatedTokPerSec: [DeviceClass: Double] = [.iPhoneA16: 20, .macM4: 60],
    huggingFaceId: String? = gemmaID,
    localPath: URL? = nil,
    sizeBytes: Int64 = 2_400_000_000
) -> ModelDescriptor {
    ModelDescriptor(
        id: ModelIdentifier(provider: "huggingface", modelId: modelId),
        name: name,
        author: "mlx-community",
        description: "4-bit quantized, MLX-ready",
        capabilities: [.textGeneration, .synthesis],
        format: .mlx,
        parameters: "4B",
        quantization: "Q4",
        sizeBytes: sizeBytes,
        architecture: "gemma",
        domain: .llm,
        isLocal: localPath != nil,
        localPath: localPath,
        huggingFaceId: huggingFaceId,
        tags: ["instruction-following", "reasoning"],
        minRAMGB: minRAMGB,
        estimatedTokPerSec: estimatedTokPerSec
    )
}

private func makeDevice(
    deviceClass: DeviceClass = .iPhoneA16,
    totalRAMGB: Double = 6.0,
    availableRAMGB: Double = 4.5
) -> DeviceCapability {
    DeviceCapability(
        deviceClass: deviceClass,
        totalRAMGB: totalRAMGB,
        availableRAMGB: availableRAMGB
    )
}

private func makeRequest(
    content: String = "Say hello in one word",
    systemPrompt: String? = nil,
    maxTokens: Int = 50
) -> AIRequest {
    AIRequest(
        messages: [AIMessage(role: .user, content: content)],
        systemPrompt: systemPrompt,
        maxTokens: maxTokens
    )
}

@Suite("MLXInProcessProvider")
struct MLXInProcessProviderTests {

    /// T-AIL-14 — a stub model container reaches `stream`.
    @Test("streamsThroughAIProvider")
    func streamsThroughAIProvider() async throws {
        let loader = MockMLXSessionLoader(
            session: MockMLXModelSession(chunks: ["Hel", "lo"])
        )
        let provider = MLXInProcessProvider(
            model: makeModel(),
            device: makeDevice(),
            loadSession: loader.load
        )

        var deltas: [String] = []
        var sawCompletion = false
        for try await chunk in try await provider.stream(request: makeRequest(content: "Hi")) {
            if chunk.isComplete {
                sawCompletion = true
            } else {
                deltas.append(chunk.delta)
            }
        }

        #expect(deltas == ["Hel", "lo"])
        #expect(sawCompletion, "the stream must mark its own end")
        #expect(loader.session.requests.count == 1)
        #expect(loader.session.requests.first?.messages.first?.content == "Hi")
        #expect(loader.callCount == 1)
    }

    /// T-AIL-15 — typed refusal from `DeviceCapability`.
    @Test("refusesWhatTheDeviceCannotLoad")
    func refusesWhatTheDeviceCannotLoad() async throws {
        let loader = MockMLXSessionLoader()
        let provider = MLXInProcessProvider(
            model: makeModel(minRAMGB: 12.0),
            device: makeDevice(totalRAMGB: 6.0, availableRAMGB: 4.0),
            loadSession: loader.load
        )

        do {
            _ = try await provider.stream(request: makeRequest())
            Issue.record("expected the provider to refuse a model this device cannot hold")
        } catch let error as MLXProviderError {
            #expect(
                error == .insufficientRAM(model: gemmaID, required: 12.0, available: 4.0)
            )
            let message = error.errorDescription ?? ""
            #expect(message.contains("12.0"))
            #expect(message.contains("4.0"))
            #expect(message.contains(gemmaID))
        }

        #expect(loader.callCount == 0, "a refused model must never be loaded")
    }

    @Test("status is unavailable before anything is asked of an oversized model")
    func statusUnavailableUpFront() async {
        let provider = MLXInProcessProvider(
            model: makeModel(minRAMGB: 12.0),
            device: makeDevice(availableRAMGB: 4.0),
            loadSession: MockMLXSessionLoader().load
        )
        #expect(await provider.status == .unavailable)
    }

    @Test("status is ready when the model fits")
    func statusReadyWhenItFits() async {
        let provider = MLXInProcessProvider(
            model: makeModel(minRAMGB: 3.2),
            device: makeDevice(availableRAMGB: 4.5),
            loadSession: MockMLXSessionLoader().load
        )
        #expect(await provider.status == .ready)
    }

    @Test("a load failure surfaces and leaves the status in error")
    func loadFailureSurfaces() async throws {
        let loader = MockMLXSessionLoader(
            shouldThrow: AIKitError.downloadFailed("no network"),
            progressToReport: [0.25, 0.5]
        )
        let provider = MLXInProcessProvider(
            model: makeModel(),
            device: makeDevice(),
            loadSession: loader.load
        )

        await #expect(throws: AIKitError.downloadFailed("no network")) {
            try await provider.load()
        }
        #expect(await provider.status == .error("Download failed: no network"))
        #expect(await provider.isLoaded == false)
    }

    @Test("completeDrainsTheStreamAndNamesWhoAnswered")
    func completeNamesWhoAnswered() async throws {
        let loader = MockMLXSessionLoader(
            session: MockMLXModelSession(chunks: ["on", "-device"])
        )
        let provider = MLXInProcessProvider(
            model: makeModel(),
            device: makeDevice(),
            loadSession: loader.load
        )

        let response = try await provider.complete(request: makeRequest())

        #expect(response.content == "on-device")
        #expect(response.providerID == ["mlx", gemmaID].joined(separator: PathSeparator.posix.rawValue))
        #expect(response.model == gemmaID)
        #expect(response.latencyMs >= 0)
    }

    @Test("default id and display name come from the model")
    func defaultIdentity() {
        let provider = MLXInProcessProvider(
            model: makeModel(),
            device: makeDevice(),
            loadSession: MockMLXSessionLoader().load
        )
        #expect(provider.id == ["mlx", gemmaID].joined(separator: PathSeparator.posix.rawValue))
        #expect(provider.displayName == "Apple MLX — Gemma 4 4B Instruct")
        #expect(provider.capabilities.contains(.textGeneration))
        #expect(provider.capabilities.contains(.synthesis))
    }

    @Test("an injected id wins, so two MLX providers can coexist in a router")
    func injectedIdentity() {
        let provider = MLXInProcessProvider(
            model: makeModel(),
            device: makeDevice(),
            id: "mlx/fallback",
            displayName: "Fallback",
            loadSession: MockMLXSessionLoader().load
        )
        #expect(provider.id == "mlx/fallback")
        #expect(provider.displayName == "Fallback")
    }

    @Test("the session is loaded once and reused across requests")
    func sessionLoadedOnceAndReused() async throws {
        let loader = MockMLXSessionLoader()
        let provider = MLXInProcessProvider(
            model: makeModel(),
            device: makeDevice(),
            loadSession: loader.load
        )

        _ = try await provider.complete(request: makeRequest())
        _ = try await provider.complete(request: makeRequest())

        #expect(loader.callCount == 1, "a second request must not reload the weights")
        #expect(loader.session.requests.count == 2)
        #expect(await provider.isLoaded)
    }

    @Test("unload releases the session and the next request loads again")
    func unloadReleasesAndReloads() async throws {
        let loader = MockMLXSessionLoader()
        let provider = MLXInProcessProvider(
            model: makeModel(),
            device: makeDevice(),
            loadSession: loader.load
        )

        try await provider.load()
        #expect(await provider.isLoaded)

        await provider.unload()
        #expect(await provider.isLoaded == false)
        #expect(loader.session.unloadCount == 1, "the GPU cache must be released, not just dropped")
        #expect(await provider.status == .ready)

        _ = try await provider.complete(request: makeRequest())
        #expect(loader.callCount == 2)
    }

    @Test("nothing loads until something is asked")
    func loadingIsLazy() async {
        let loader = MockMLXSessionLoader()
        _ = MLXInProcessProvider(
            model: makeModel(),
            device: makeDevice(),
            loadSession: loader.load
        )
        #expect(loader.callCount == 0)
    }

    @Test("a model with no measured minimum is not refused")
    func unmeasuredModelIsNotRefused() async throws {
        let loader = MockMLXSessionLoader()
        let provider = MLXInProcessProvider(
            model: makeModel(minRAMGB: nil),
            device: makeDevice(availableRAMGB: 0.2),
            loadSession: loader.load
        )

        _ = try await provider.complete(request: makeRequest())
        #expect(loader.callCount == 1)
        #expect(await provider.status == .ready)
    }

    @Test("the loader is handed the model it must load")
    func loaderReceivesTheModel() async throws {
        let loader = MockMLXSessionLoader()
        let model = makeModel(modelId: "mlx-community/gemma-2-2b-it-4bit")
        let provider = MLXInProcessProvider(
            model: model,
            device: makeDevice(),
            loadSession: loader.load
        )

        try await provider.load()
        #expect(loader.descriptors.first?.id == model.id)
    }

    @Test("a session failure reaches the caller instead of an empty answer")
    func sessionFailureSurfaces() async throws {
        let loader = MockMLXSessionLoader(
            session: MockMLXModelSession(shouldThrow: AIKitError.requestFailed("evaluation failed"))
        )
        let provider = MLXInProcessProvider(
            model: makeModel(),
            device: makeDevice(),
            loadSession: loader.load
        )

        await #expect(throws: AIKitError.requestFailed("evaluation failed")) {
            _ = try await provider.complete(request: makeRequest())
        }
    }
}

@Suite("MLXContainerSession.turns")
struct MLXContainerSessionTurnsTests {

    @Test("the system prompt leads, then every message in order")
    func systemPromptLeads() {
        let request = AIRequest(
            messages: [
                AIMessage(role: .user, content: "first"),
                AIMessage(role: .assistant, content: "second"),
            ],
            systemPrompt: "You answer briefly"
        )

        let turns = MLXContainerSession.turns(for: request)

        #expect(turns.map(\.role) == [.system, .user, .assistant])
        #expect(turns.map(\.content) == ["You answer briefly", "first", "second"])
    }

    @Test("every AIKit role maps onto an MLX role, tool included")
    func everyRoleMaps() {
        let request = AIRequest(
            messages: [
                AIMessage(role: .system, content: "s"),
                AIMessage(role: .user, content: "u"),
                AIMessage(role: .assistant, content: "a"),
                AIMessage(role: .tool, content: "t"),
            ]
        )

        let turns = MLXContainerSession.turns(for: request)

        #expect(turns.map(\.role) == [.system, .user, .assistant, .tool])
        #expect(turns.map(\.content) == ["s", "u", "a", "t"])
    }

    @Test("no persona is invented when the caller supplies none")
    func noInventedPersona() {
        let turns = MLXContainerSession.turns(for: makeRequest(content: "hi"))

        #expect(turns.map(\.role) == [.user])
        #expect(turns.map(\.content) == ["hi"])
    }

    @Test("an empty system prompt adds no turn")
    func emptySystemPromptAddsNothing() {
        let turns = MLXContainerSession.turns(
            for: makeRequest(content: "hi", systemPrompt: "")
        )
        #expect(turns.map(\.role) == [.user])
    }
}

@Suite("DeviceCapability")
struct DeviceCapabilityTests {

    @Test("current() returns a capability with positive RAM")
    func currentReturnsValidCapability() {
        let capability = DeviceCapability.current()
        #expect(capability.totalRAMGB > 0)
        #expect(capability.availableRAMGB > 0)
        #expect(capability.availableRAMGB <= capability.totalRAMGB + 0.01)
    }

    @Test("current() detects a Mac class on macOS")
    func currentDetectsMac() {
        let capability = DeviceCapability.current()
        #if os(macOS)
            let macClasses = Set(
                DeviceCapability.deviceTable
                    .filter { $0.platform == .macOS }
                    .map(\.deviceClass)
            )
            #expect(
                macClasses.contains(capability.deviceClass),
                "expected a macMx class on macOS, got \(capability.deviceClass.rawValue)"
            )
        #endif
    }

    @Test("canLoad refuses a model needing more RAM than is free")
    func canLoadRefusesOversized() {
        let capability = makeDevice(totalRAMGB: 6.0, availableRAMGB: 4.0)
        #expect(capability.canLoad(makeModel(minRAMGB: 12.0)) == false)
    }

    @Test("canLoad accepts a model that fits")
    func canLoadAcceptsFitting() {
        let capability = makeDevice(deviceClass: .macM4, totalRAMGB: 16.0, availableRAMGB: 12.0)
        #expect(capability.canLoad(makeModel(minRAMGB: 3.0)))
    }

    @Test("canLoad treats an exact fit as loadable")
    func canLoadExactBoundary() {
        let capability = makeDevice(availableRAMGB: 4.5)
        #expect(capability.canLoad(makeModel(minRAMGB: 4.5)))
    }

    @Test("shortfall names both numbers, and is nil when the model fits")
    func shortfallNamesBothNumbers() {
        let capability = makeDevice(totalRAMGB: 6.0, availableRAMGB: 4.0)

        let shortfall = capability.shortfall(for: makeModel(minRAMGB: 12.0))
        #expect(shortfall?.required == 12.0)
        #expect(shortfall?.available == 4.0)

        #expect(capability.shortfall(for: makeModel(minRAMGB: 3.2)) == nil)
        #expect(capability.shortfall(for: makeModel(minRAMGB: nil)) == nil)
    }

    @Test("estimatedTokPerSec reads the model's measurement for this class")
    func estimatedTokPerSecKnown() {
        let capability = makeDevice(deviceClass: .iPhoneA16)
        #expect(capability.estimatedTokPerSec(makeModel()) == 20)
    }

    @Test("estimatedTokPerSec falls back to the floor for an unmeasured class")
    func estimatedTokPerSecFallsBackToFloor() {
        let capability = makeDevice(deviceClass: .iPhoneA15)
        #expect(
            capability.estimatedTokPerSec(makeModel())
                == DeviceCapability.estimatedTokPerSecFloor
        )
    }
}

/// These cover `ModelDescriptor`'s new device fields, which W7 folded in from shikki-client's `CatalogEntry`. They live
/// in this wave's suite because this is the wave that added the fields.
@Suite("ModelDescriptor device fields")
struct ModelDescriptorDeviceFieldsTests {

    @Test("a round trip preserves the device fields")
    func roundTripPreservesDeviceFields() throws {
        let model = makeModel(minRAMGB: 3.2, estimatedTokPerSec: [.iPhoneA16: 20, .macM4: 60])
        let data = try JSONCodec().encode(model)
        let decoded = try JSONCodec().decode(ModelDescriptor.self, from: data)

        #expect(decoded == model)
        #expect(decoded.minRAMGB == 3.2)
        #expect(decoded.estimatedTokPerSec[.macM4] == 60)
    }

    @Test("a descriptor stored before the device fields existed still decodes")
    func decodesPreW7Payload() throws {
        let stored = """
            {
              "id": { "provider": "huggingface", "modelId": "\(gemmaID)" },
              "name": "Gemma 4 4B Instruct",
              "author": "mlx-community",
              "description": "",
              "capabilities": 2049,
              "format": "mlx",
              "parameters": "4B",
              "sizeBytes": 2400000000,
              "architecture": "gemma",
              "domain": "llm",
              "isLocal": false,
              "tags": []
            }
            """

        let decoded = try JSONCodec().decode(
            ModelDescriptor.self,
            from: Data(stored.utf8)
        )

        #expect(decoded.minRAMGB == nil)
        #expect(decoded.estimatedTokPerSec.isEmpty)
        #expect(decoded.name == "Gemma 4 4B Instruct")
    }

    @Test("formattedSize reads the byte count")
    func formattedSize() {
        #expect(makeModel(sizeBytes: 2_400_000_000).formattedSize.contains("2"))
        #expect(makeModel(sizeBytes: 0).formattedSize.isEmpty == false)
    }
}

// MARK: - One heavy model at a time (spec 08782a59 W3, T-TL-10, BR-TL-08)

@Suite("A second concurrent heavy on-device request is refused, not admitted to swap")
struct LocalSeatLimiterTests {
    @Test("T-TL-10: the second request is refused with a named error and a retry hint; a small model never competes")
    func theSecondSeatIsRefused() async throws {
        let seats = LocalSeatLimiter(capacity: 1, heavyBytes: 1_000, retryAfter: .seconds(45))

        #expect(try await seats.acquire(model: "devstral-24b", sizeBytes: 13_000))
        let refusal = await #expect(throws: MLXProviderError.self) {
            _ = try await seats.acquire(model: "devstral-24b", sizeBytes: 13_000)
        }
        #expect(refusal == .seatBusy(model: "devstral-24b", capacity: 1, retryAfterSeconds: 45))
        #expect(refusal?.errorDescription?.contains("Retry in about 45 s") == true)
        #expect(try await seats.acquire(model: "tiny", sizeBytes: 10) == false, "a small model holds no seat")

        await seats.release()
        #expect(try await seats.acquire(model: "devstral-24b", sizeBytes: 13_000), "a released seat is reusable")
    }
}

@Suite("MLXContainerSession tool conversion")
struct MLXContainerSessionToolConversionTests {
    @Test("toolSpecs preserves the function name and parameter properties")
    func toolSpecsPreserveFunctionAndProperties() throws {
        let schema: [String: MLXLMCommon.JSONValue] = [
            "type": .string("object"),
            "properties": .object([
                "status": .object(["type": .string("string")]),
                "limit": .object(["type": .string("integer")]),
            ]),
        ]
        let schemaText = String(bytes: try JSONCodec().encode(schema), encoding: .utf8) ?? ""
        let tool = AITool(
            name: "get_plans",
            description: "Get plans",
            parametersSchema: schemaText
        )

        let specs = MLXContainerSession.toolSpecs(for: [tool])
        #expect(specs?.count == 1)
        let function = specs?.first?["function"] as? [String: any Sendable]
        #expect(function?["name"] as? String == "get_plans")
        let parameters = function?["parameters"] as? [String: any Sendable]
        let properties = parameters?["properties"] as? [String: any Sendable]
        let propertyNames = properties.map { Set($0.keys) }
        #expect(propertyNames?.contains("status") == true)
        #expect(propertyNames?.contains("limit") == true)
    }

    @Test("toolSpecs returns nil for nil and empty tool lists")
    func toolSpecsReturnNilForNoTools() {
        #expect(MLXContainerSession.toolSpecs(for: nil) == nil)
        #expect(MLXContainerSession.toolSpecs(for: []) == nil)
    }

    @Test("aiToolCall preserves the id, name, and JSON arguments")
    func aiToolCallPreservesArguments() throws {
        let call = MLXLMCommon.ToolCall(
            function: .init(
                name: "get_plans",
                arguments: [
                    "status": MLXLMCommon.JSONValue.string("in_progress"),
                    "limit": MLXLMCommon.JSONValue.int(5),
                ]
            ),
            id: "c1"
        )

        let result = MLXContainerSession.aiToolCall(from: call)
        #expect(result.id == "c1")
        #expect(result.name == "get_plans")
        let arguments = try JSONCodec().decode(
            [String: MLXLMCommon.JSONValue].self,
            from: Data(result.arguments.utf8)
        )
        #expect(arguments["status"] == MLXLMCommon.JSONValue.string("in_progress"))
        #expect(arguments["limit"] == MLXLMCommon.JSONValue.int(5))
    }
}
