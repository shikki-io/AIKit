import AIKitTestSupport
import Foundation
import Testing

@testable import AIKit

@Suite("ProviderRouter — candidates by capability, device and topic")
struct ProviderRouterPolicyTests {

    private func request(
        inputs: [AIInput] = [],
        tools: [AITool]? = nil,
        model: ModelIdentifier? = nil
    ) -> AIRequest {
        AIRequest(
            messages: [AIMessage(role: .user, content: "who can serve this?")],
            model: model,
            tools: tools,
            inputs: inputs
        )
    }

    /// A model descriptor with a declared memory floor, or none.
    private func model(_ name: String, minRAMGB: Double?) -> ModelDescriptor {
        ModelDescriptor(
            id: ModelIdentifier(provider: "mlx", modelId: name),
            name: name,
            author: "fixture",
            description: "described here, never loaded",
            capabilities: .textGeneration,
            format: .mlx,
            parameters: "4B",
            sizeBytes: 2_400_000_000,
            architecture: "fixture-arch",
            domain: .llm,
            minRAMGB: minRAMGB
        )
    }

    /// A phone with 3 GB free: small enough that a 12 GB model does not fit and
    /// a 2 GB one does.
    private var smallPhone: DeviceCapability {
        DeviceCapability(deviceClass: .iPhoneA16, totalRAMGB: 6, availableRAMGB: 3)
    }

    private func ready(_ id: String, _ capabilities: AICapabilities = .textGeneration)
        -> MockAIProvider {
        MockAIProvider(id: id, capabilities: capabilities)
    }

    private func router() -> ProviderRouter {
        ProviderRouter(providers: [])
    }

    @Test("the required capabilities are the policy's plus what the request carries")
    func requiredCapabilitiesComeFromThePolicyAndTheRequest() {
        let policy = AIRoutingPolicy(capabilities: .synthesis)

        let audio = policy.requiredCapabilities(
            for: request(inputs: [AIInput(kind: .audio, url: URL(fileURLWithPath: fixturePath("tmp", "a.wav")))]))
        #expect(audio.contains(.synthesis))
        #expect(audio.contains(.voiceToText))

        let image = policy.requiredCapabilities(
            for: request(inputs: [AIInput(kind: .image, data: Data([0x01]))]))
        #expect(image.contains(.vision))
        let video = policy.requiredCapabilities(
            for: request(inputs: [AIInput(kind: .video, url: URL(fileURLWithPath: fixturePath("tmp", "a.mp4")))]))
        #expect(video.contains(.vision))

        let tooled = policy.requiredCapabilities(
            for: request(tools: [
                AITool(name: "search", description: "search", parametersSchema: fixtureToolSchema)
            ]))
        #expect(tooled.contains(.toolUse))

        let document = policy.requiredCapabilities(
            for: request(inputs: [AIInput(kind: .document, data: Data([0x02]))]))
        #expect(document == .synthesis)
        let text = policy.requiredCapabilities(
            for: request(inputs: [AIInput(kind: .text, data: Data([0x03]))]))
        #expect(text == .synthesis)

        #expect(policy.requiredCapabilities(for: request(tools: [])) == .synthesis)
    }

    @Test("a provider that does not offer everything the request needs is rejected by name")
    func capabilityFilterKeepsOnlyProvidersThatOfferEverything() async {
        let textOnly = ready("text-only", .textGeneration)
        let transcriber = ready("whisper-cli", [.textGeneration, .voiceToText])

        let plan = await router().candidates(
            for: request(inputs: [AIInput(kind: .audio, url: URL(fileURLWithPath: fixturePath("tmp", "a.wav")))]),
            policy: AIRoutingPolicy(),
            providers: [textOnly, transcriber]
        )

        #expect(plan.selectedIDs == ["whisper-cli"])
        #expect(plan.rejected.count == 1)
        #expect(plan.rejected[0].providerID == "text-only")
        #expect(
            plan.rejected[0].rejection
                == .missingCapabilities(required: .voiceToText, offered: .textGeneration))
        #expect(plan.rejected[0].rejection.reason.contains("voiceToText"))
    }

    @Test("a local model this device cannot load is rejected, with both numbers")
    func aLocalModelTheDeviceCannotLoadIsRejectedWithItsNumbers() async {
        let onDevice = ready("mlx/big")
        let policy = AIRoutingPolicy(
            capabilities: .textGeneration,
            device: smallPhone,
            localModels: [
                "mlx/big": AILocalModelPlacement(model: model("Big 70B", minRAMGB: 12))
            ]
        )

        let plan = await router().candidates(
            for: request(), policy: policy, providers: [onDevice])

        #expect(plan.isEmpty)
        #expect(
            plan.rejected[0].rejection
                == .deviceCannotLoad(model: "Big 70B", requiredGB: 12, availableGB: 3))
        let reason = plan.rejected[0].rejection.reason
        #expect(reason.contains("12.0 GB"))
        #expect(reason.contains("3.0 GB"))
        #expect(reason.contains("Big 70B"))
        #expect(onDevice.completeCallCount == 0)
    }

    @Test("a local model that fits is kept")
    func aLocalModelThatFitsIsKept() async {
        let onDevice = ready("mlx/small")
        let policy = AIRoutingPolicy(
            capabilities: .textGeneration,
            device: smallPhone,
            localModels: [
                "mlx/small": AILocalModelPlacement(model: model("Small 4B", minRAMGB: 2))
            ]
        )

        let plan = await router().candidates(
            for: request(), policy: policy, providers: [onDevice])

        #expect(plan.selectedIDs == ["mlx/small"])
        #expect(plan.rejected.isEmpty)
    }

    @Test("an unmeasured model is not refused: no number is not a big number")
    func anUnmeasuredModelIsNotRefused() async {
        let onDevice = ready("mlx/uncatalogued")
        let policy = AIRoutingPolicy(
            capabilities: .textGeneration,
            device: smallPhone,
            localModels: [
                "mlx/uncatalogued": AILocalModelPlacement(model: model("Unknown", minRAMGB: nil))
            ]
        )

        let plan = await router().candidates(
            for: request(), policy: policy, providers: [onDevice])

        #expect(plan.selectedIDs == ["mlx/uncatalogued"])
    }

    @Test("a remote provider is never refused for this device's memory")
    func aRemoteProviderIsNeverRefusedForThisDevicesMemory() async {
        let cloud = ready("anthropic-cloud")
        let policy = AIRoutingPolicy(capabilities: .textGeneration, device: smallPhone)

        let plan = await router().candidates(for: request(), policy: policy, providers: [cloud])

        #expect(plan.selectedIDs == ["anthropic-cloud"])
    }

    @Test("no device in the policy means no device filter")
    func noDeviceMeansNoDeviceFilter() async {
        let onDevice = ready("mlx/big")
        let policy = AIRoutingPolicy(
            capabilities: .textGeneration,
            localModels: [
                "mlx/big": AILocalModelPlacement(model: model("Big 70B", minRAMGB: 12))
            ]
        )

        let plan = await router().candidates(
            for: request(), policy: policy, providers: [onDevice])

        #expect(plan.selectedIDs == ["mlx/big"])
    }

    @Test("a cluster is one provider, filtered against its pooled memory")
    func aClusterIsOneProviderWithItsPooledMemory() async {
        let big = model("Big 120B", minRAMGB: 120)
        let host = ready("mlx/local")
        let cluster = ready("mlx/harbor-pool")

        let policy = AIRoutingPolicy(
            capabilities: .textGeneration,
            device: DeviceCapability(deviceClass: .macM4, totalRAMGB: 24, availableRAMGB: 18),
            localModels: [
                "mlx/local": AILocalModelPlacement(model: big),
                "mlx/harbor-pool": AILocalModelPlacement(
                    model: big,
                    device: DeviceCapability(
                        deviceClass: .macM4, totalRAMGB: 512, availableRAMGB: 448)
                ),
            ]
        )

        let plan = await router().candidates(
            for: request(), policy: policy, providers: [host, cluster])

        #expect(plan.selectedIDs == ["mlx/harbor-pool"])
        #expect(plan.rejected.map(\.providerID) == ["mlx/local"])
        #expect(
            plan.rejected[0].rejection
                == .deviceCannotLoad(model: "Big 120B", requiredGB: 120, availableGB: 18))
    }

    @Test("a provider that is not ready is rejected, and its status is in the reason")
    func notReadyIsRejectedWithItsStatus() async {
        let loading = MockAIProvider(
            id: "mlx/loading", capabilities: .textGeneration, status: .loading(progress: 0.4))
        let broken = MockAIProvider(
            id: "lmstudio", capabilities: .textGeneration, status: .error("connection refused"))
        let absent = MockAIProvider(
            id: "coreml", capabilities: .textGeneration, status: .unavailable)

        let plan = await router().candidates(
            for: request(), policy: AIRoutingPolicy(), providers: [loading, broken, absent])

        #expect(plan.isEmpty)
        #expect(plan.rejected.map(\.providerID) == ["mlx/loading", "lmstudio", "coreml"])
        #expect(plan.rejected[0].rejection.reason.contains("loading (40%)"))
        #expect(plan.rejected[1].rejection.reason.contains("connection refused"))
        #expect(plan.rejected[2].rejection.reason.contains("unavailable"))
    }

    @Test("a provider already out on capability or device is never asked for its status")
    func statusIsNotAskedOfAProviderAlreadyOut() async {
        let reads = StatusReadLog()
        let wrongCapability = CountingStatusProvider(
            id: "text-only", capabilities: .textGeneration, reported: .ready, log: reads)
        let tooBig = CountingStatusProvider(
            id: "mlx/big", capabilities: [.textGeneration, .voiceToText], reported: .ready,
            log: reads)
        let fits = CountingStatusProvider(
            id: "whisper-cli", capabilities: [.textGeneration, .voiceToText], reported: .ready,
            log: reads)

        let policy = AIRoutingPolicy(
            device: smallPhone,
            localModels: [
                "mlx/big": AILocalModelPlacement(model: model("Big 70B", minRAMGB: 12))
            ]
        )
        let plan = await router().candidates(
            for: request(inputs: [AIInput(kind: .audio, url: URL(fileURLWithPath: fixturePath("tmp", "a.wav")))]),
            policy: policy,
            providers: [wrongCapability, tooBig, fits]
        )

        #expect(plan.selectedIDs == ["whisper-cli"])
        #expect(await reads.asked == ["whisper-cli"])
    }

    @Test("the topic's order is honoured, and an unnamed provider keeps its place behind it")
    func topicOrderIsHonoured() async {
        let a = ready("a")
        let b = ready("b")
        let c = ready("c")
        let d = ready("d")

        let plan = await router().candidates(
            for: request(),
            policy: AIRoutingPolicy(
                topic: "security",
                topicRanking: ["security": ["c", "a"]]
            ),
            providers: [a, b, c, d]
        )

        #expect(plan.selectedIDs == ["c", "a", "b", "d"])
    }

    @Test("a ranking is an ordering, not an allowlist")
    func aTopicRankingIsNotAnAllowlist() async {
        let a = ready("a")
        let b = ready("b")

        let plan = await router().candidates(
            for: request(),
            policy: AIRoutingPolicy(topic: "cost", topicRanking: ["cost": ["b"]]),
            providers: [a, b]
        )

        #expect(plan.selectedIDs == ["b", "a"])
        #expect(plan.rejected.isEmpty)
    }

    @Test("no topic, or a topic the table does not name, keeps the configured order")
    func noTopicKeepsTheConfiguredOrder() async {
        let a = ready("a")
        let b = ready("b")
        let table = ["security": ["b"]]

        let untopiced = await router().candidates(
            for: request(),
            policy: AIRoutingPolicy(topicRanking: table),
            providers: [a, b]
        )
        #expect(untopiced.selectedIDs == ["a", "b"])

        let unknownTopic = await router().candidates(
            for: request(),
            policy: AIRoutingPolicy(topic: "pricing", topicRanking: table),
            providers: [a, b]
        )
        #expect(unknownTopic.selectedIDs == ["a", "b"])

        let emptyRanking = await router().candidates(
            for: request(),
            policy: AIRoutingPolicy(topic: "security", topicRanking: ["security": []]),
            providers: [a, b]
        )
        #expect(emptyRanking.selectedIDs == ["a", "b"])
    }

    @Test("an id repeated in a ranking keeps its best position")
    func aDuplicateInARankingKeepsItsBestPosition() async {
        let a = ready("a")
        let b = ready("b")
        let c = ready("c")

        let plan = await router().candidates(
            for: request(),
            policy: AIRoutingPolicy(topic: "t", topicRanking: ["t": ["c", "a", "c"]]),
            providers: [a, b, c]
        )

        #expect(plan.selectedIDs == ["c", "a", "b"])
    }

    @Test("the ranking reorders survivors only, after the filters have run")
    func rankingAppliesAfterTheFilters() async {
        let preferred = MockAIProvider(
            id: "preferred", capabilities: .textGeneration, status: .unavailable)
        let serving = ready("serving")

        let plan = await router().candidates(
            for: request(),
            policy: AIRoutingPolicy(topic: "t", topicRanking: ["t": ["preferred", "serving"]]),
            providers: [serving, preferred]
        )

        #expect(plan.selectedIDs == ["serving"])
        #expect(plan.rejected.map(\.providerID) == ["preferred"])
    }

    @Test("every provider in the pool is either selected or rejected with a reason")
    func nothingIsSilentlySkipped() async {
        let pool: [any AIProvider] = [
            ready("keeps"),
            ready("wrong-capability", .embedding),
            MockAIProvider(id: "down", capabilities: .textGeneration, status: .unavailable),
            ready("too-big"),
        ]
        let policy = AIRoutingPolicy(
            capabilities: .textGeneration,
            device: smallPhone,
            localModels: [
                "too-big": AILocalModelPlacement(model: model("Big 70B", minRAMGB: 12))
            ]
        )

        let plan = await router().candidates(for: request(), policy: policy, providers: pool)

        #expect(plan.selected.count + plan.rejected.count == pool.count)
        #expect(plan.selectedIDs == ["keeps"])
        #expect(plan.rejected.map(\.providerID) == ["wrong-capability", "down", "too-big"])
        for rejection in plan.rejected {
            #expect(rejection.description.hasPrefix(rejection.providerID))
            #expect(!rejection.rejection.reason.isEmpty)
        }
    }

    @Test("an empty pool is an empty plan, not a thrown error")
    func anEmptyPoolIsAnEmptyPlan() async {
        let plan = await router().candidates(
            for: request(), policy: AIRoutingPolicy(), providers: [])

        #expect(plan.isEmpty)
        #expect(plan.rejected.isEmpty)
    }

    @Test("with no pool given, the router filters its own providers in its own order")
    func defaultsToTheRoutersOwnProviders() async {
        let first = ready("first")
        let second = ready("second")
        let router = ProviderRouter(providers: [first, second])

        let plan = await router.candidates(for: request(), policy: AIRoutingPolicy())

        #expect(plan.selectedIDs == ["first", "second"])
    }

    @Test("a policy with no required capability keeps a provider that offers nothing")
    func anEmptyRequirementRejectsNobody() async {
        let bare = MockAIProvider(id: "bare", capabilities: [])

        let plan = await router().candidates(
            for: request(), policy: AIRoutingPolicy(), providers: [bare])

        #expect(plan.selectedIDs == ["bare"])
        #expect(
            AIRoutingRejection.names(of: []).contains("the request asked for no capability"))
    }
}

/// Who was asked for a status, in order.
private actor StatusReadLog {
    private(set) var asked: [String] = []

    func record(_ id: String) { asked.append(id) }
}

/// A provider that records every read of its ``status``.
private struct CountingStatusProvider: AIProvider {
    let id: String
    let capabilities: AICapabilities
    let reported: AIProviderStatus
    let log: StatusReadLog

    var displayName: String { id }

    var status: AIProviderStatus {
        get async {
            await log.record(id)
            return reported
        }
    }

    func complete(request: AIRequest) async throws -> AIResponse {
        AIResponse(
            content: "unused by this suite",
            model: "fixture",
            tokensUsed: TokenUsage(prompt: 1, completion: 1),
            latencyMs: 1,
            providerID: id
        )
    }
}
