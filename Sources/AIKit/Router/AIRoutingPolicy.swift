import Foundation

/// A LOCAL provider's model, and the memory that would hold it.
public struct AILocalModelPlacement: Sendable, Equatable {

    /// The model this provider would load. Its ``ModelDescriptor/minRAMGB`` is what the filter reads; a descriptor that
    /// carries none is UNMEASURED and is never refused, exactly as ``DeviceCapability/canLoad(_:)`` says.
    public let model: ModelDescriptor

    /// The device whose memory would hold it, or `nil` for "this host", in
    /// which case ``AIRoutingPolicy/device`` is used.
    public let device: DeviceCapability?

    public init(model: ModelDescriptor, device: DeviceCapability? = nil) {
        self.model = model
        self.device = device
    }
}

/// Why a provider is not a candidate.
public enum AIRoutingRejection: Sendable, Equatable {

    /// The provider does not offer everything the request needs.
    case missingCapabilities(required: AICapabilities, offered: AICapabilities)

    /// This device cannot hold the model this local provider would load.
    case deviceCannotLoad(model: String, requiredGB: Double, availableGB: Double)

    /// The provider is not ready to take a request.
    case notReady(AIProviderStatus)

    /// One sentence, for a log line or a `shi providers` row.
    public var reason: String {
        switch self {
        case .missingCapabilities(let required, let offered):
            let missing = required.subtracting(offered)
            return "does not offer \(Self.names(of: missing))"
        case .deviceCannotLoad(let model, let required, let available):
            return String(
                format: "cannot load %@ here: it needs %.1f GB and %.1f GB is free",
                model, required, available
            )
        case .notReady(let status):
            return "is not ready: \(Self.describe(status))"
        }
    }

    /// Capability flags as the names they are declared under.
    static func names(of capabilities: AICapabilities) -> String {
        let named: [(AICapabilities, String)] = [
            (.textGeneration, "textGeneration"),
            (.translation, "translation"),
            (.ocr, "ocr"),
            (.imageGeneration, "imageGeneration"),
            (.voiceToText, "voiceToText"),
            (.textToVoice, "textToVoice"),
            (.inpainting, "inpainting"),
            (.embedding, "embedding"),
            (.vision, "vision"),
            (.toolUse, "toolUse"),
            (.videoGeneration, "videoGeneration"),
            (.synthesis, "synthesis"),
            (.streamingOutput, "streamingOutput"),
            (.streamingInput, "streamingInput"),
            (.warmUp, "warmUp"),
        ]
        let hits = named.filter { capabilities.contains($0.0) }.map(\.1)
        guard !hits.isEmpty else { return "nothing (the request asked for no capability)" }
        return hits.joined(separator: ", ")
    }

    /// A status as a phrase, keeping the progress a loading provider reports.
    static func describe(_ status: AIProviderStatus) -> String {
        switch status {
        case .ready: "ready"
        case .loading(let progress): String(format: "loading (%.0f%%)", progress * 100)
        case .downloading(let progress, let total):
            String(format: "downloading (%.0f%% of %lld bytes)", progress * 100, total)
        case .error(let message): "error — \(message)"
        case .unavailable: "unavailable on this platform"
        }
    }
}

/// One provider and why it is out.
public struct AIProviderRejection: Sendable, Equatable, CustomStringConvertible {

    /// The ``AIProvider/id`` that was considered.
    public let providerID: String

    /// Why it is not a candidate.
    public let rejection: AIRoutingRejection

    public init(providerID: String, rejection: AIRoutingRejection) {
        self.providerID = providerID
        self.rejection = rejection
    }

    public var description: String { "\(providerID) \(rejection.reason)" }
}

/// Who qualified, in the order to ask them, and who did not, with reasons.
public struct AIRoutingPlan: Sendable {

    /// The providers that qualified, in the order the policy ranks them.
    public let selected: [any AIProvider]

    /// Every provider that did not qualify, in the order they were considered.
    public let rejected: [AIProviderRejection]

    public init(selected: [any AIProvider], rejected: [AIProviderRejection]) {
        self.selected = selected
        self.rejected = rejected
    }

    /// The selected ids, in order — the whole plan in one readable value.
    public var selectedIDs: [String] { selected.map(\.id) }

    /// Whether anything qualified.
    public var isEmpty: Bool { selected.isEmpty }
}

/// What a caller wants routed where: the capabilities a request needs, which providers a topic prefers, and what this
/// device can hold (BR-AIL-22).
public struct AIRoutingPolicy: Sendable, Equatable {

    /// What the caller requires beyond what the request itself implies.
    public var capabilities: AICapabilities

    /// The topic this request is about, in the caller's own vocabulary, or
    /// `nil` for no topic.
    public var topic: String?

    /// Topic → provider ids, best first. Caller-owned (BR-AIL-04).
    public var topicRanking: [String: [String]]

    /// This device, for the local filter, or `nil` to apply no device filter.
    public var device: DeviceCapability?

    /// Provider id → the local model it would load. Absent means remote.
    public var localModels: [String: AILocalModelPlacement]

    public init(
        capabilities: AICapabilities = [],
        topic: String? = nil,
        topicRanking: [String: [String]] = [:],
        device: DeviceCapability? = nil,
        localModels: [String: AILocalModelPlacement] = [:]
    ) {
        self.capabilities = capabilities
        self.topic = topic
        self.topicRanking = topicRanking
        self.device = device
        self.localModels = localModels
    }

    /// Everything a provider must offer to serve this request: what the policy states, plus what the request's own
    /// content requires.
    public func requiredCapabilities(for request: AIRequest) -> AICapabilities {
        var required = capabilities
        for input in request.inputs {
            switch input.kind {
            case .audio: required.insert(.voiceToText)
            case .image, .video: required.insert(.vision)
            case .document, .text: break
            }
        }
        if let tools = request.tools, !tools.isEmpty {
            required.insert(.toolUse)
        }
        return required
    }

    /// Why this device cannot serve `providerID`'s local model, or `nil` when it can — including when the provider is
    /// remote, has no placement, or no device was given to filter against.
    func deviceRejection(forProviderID providerID: String) -> AIRoutingRejection? {
        guard let placement = localModels[providerID], let device = placement.device ?? device, let shortfall = device.shortfall(for: placement.model) else { return nil }
        return .deviceCannotLoad(
            model: placement.model.name,
            requiredGB: shortfall.required,
            availableGB: shortfall.available
        )
    }

    /// Where `providerID` sits in the current topic's ranking, or `nil` when the topic does not name it (or there is no
    /// topic).
    func rank(ofProviderID providerID: String) -> Int? {
        guard let topic, let ranking = topicRanking[topic] else { return nil }
        return ranking.firstIndex(of: providerID)
    }

    /// Whether this policy ranks anything at all right now.
    var ranksByTopic: Bool {
        guard let topic, let ranking = topicRanking[topic] else { return false }
        return !ranking.isEmpty
    }
}
