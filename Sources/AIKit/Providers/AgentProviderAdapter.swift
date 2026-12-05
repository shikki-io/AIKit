import Foundation

/// An `AIProvider` over any `AgentProviding`, so a prompt-and-text backend routes like every other provider.
struct AgentProviderAdapter: AIProvider, Sendable {
    let id: String
    let displayName: String
    let capabilities: AICapabilities
    /// The model name every answer reports, as the caller knows it. A prompt backend does not name the model it used,
    /// so this is the only source for `AIResponse.model`.
    let modelName: String
    /// Seconds a call may take, passed through to `AgentProviding.run`.
    let timeout: TimeInterval

    private let agent: any AgentProviding

    /// Present an `AgentProviding` backend as an `AIProvider`.
    init(
        id: String,
        displayName: String,
        capabilities: AICapabilities = .textGeneration,
        modelName: String,
        timeout: TimeInterval,
        agent: any AgentProviding
    ) {
        self.id = id
        self.displayName = displayName
        self.capabilities = capabilities
        self.modelName = modelName
        self.timeout = timeout
        self.agent = agent
    }

    var status: AIProviderStatus {
        get async { .ready }
    }

    func complete(request: AIRequest) async throws -> AIResponse {
        guard request.inputs.isEmpty else {
            throw AIKitError.requestFailed(
                "\(displayName) takes a prompt and returns text, so it cannot carry "
                    + "\(request.inputs.count) media input(s). Route media to a provider whose "
                    + "capabilities declare it."
            )
        }

        let startTime = ContinuousClock.now
        let text = try await agent.run(prompt: Self.renderPrompt(request), timeout: timeout)
        let elapsed = startTime.duration(to: .now)
        let latencyMs = elapsed.wholeMilliseconds

        return AIResponse(
            content: text,
            model: modelName,
            tokensUsed: TokenUsage(prompt: nil, completion: nil),
            latencyMs: latencyMs,
            toolCalls: nil,
            providerID: id
        )
    }

    /// Renders a typed request as the single prompt string an `AgentProviding` backend takes.
    static func renderPrompt(_ request: AIRequest) -> String {
        var blocks: [String] = []
        if let systemPrompt = request.systemPrompt, !systemPrompt.isEmpty {
            blocks.append(systemPrompt)
        }

        let labelRoles = request.messages.count > 1
        for message in request.messages {
            blocks.append(labelRoles ? "\(message.role.rawValue): \(message.content)" : message.content)
        }

        return blocks.joined(separator: "\n\n")
    }
}
