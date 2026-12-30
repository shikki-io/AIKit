import Foundation

/// Every provider a settings document could be turned into, and every row it could not.
public struct AIProviderSet: Sendable {

    /// The providers that were built, IN SETTINGS ORDER (BR-AIL-11).
    public let providers: [any AIProvider]
    /// One record per row that could not be built: its id and the cause.
    public let unavailable: [AIProviderAttempt]

    public init(providers: [any AIProvider], unavailable: [AIProviderAttempt]) {
        self.providers = providers
        self.unavailable = unavailable
    }

    /// The provider with this entry id, or nil.
    public func provider(id: AIProviderEntry.EntryID) -> (any AIProvider)? {
        providers.first { $0.id == id }
    }
}

/// Turns a settings entry into a provider.
public struct AIProviderFactory: Sendable {

    /// Builds a provider for a row of a family this factory does not serve itself. Takes the entry and the resolved
    /// credential.
    public typealias Builder = @Sendable (AIProviderEntry, String?) throws -> any AIProvider

    private let credentials: @Sendable (String) -> String?
    private let transport: @Sendable (AIProviderEntry) -> any AIHTTPTransport
    private let builders: [AIProviderFamily: Builder]

    /// - Parameters:
    public init(
        credentials: @escaping @Sendable (String) -> String? = { _ in nil },
        builders: [AIProviderFamily: Builder] = [:]
    ) {
        self.init(
            credentials: credentials,
            transport: AIKitAssembly.urlSessionTransport,
            builders: builders
        )
    }

    /// The full init, including the transport factory.
    init(
        credentials: @escaping @Sendable (String) -> String? = { _ in nil },
        transport: @escaping @Sendable (AIProviderEntry) -> any AIHTTPTransport,
        builders: [AIProviderFamily: Builder] = [:]
    ) {
        self.credentials = credentials
        self.transport = transport
        self.builders = builders
    }

    /// The same factory with one more family it can serve.
    public func registering(_ family: AIProviderFamily, builder: @escaping Builder) -> AIProviderFactory {
        var builders = self.builders
        builders[family] = builder
        return AIProviderFactory(credentials: credentials, transport: transport, builders: builders)
    }

    /// Builds the provider one row describes.
    public func make(_ entry: AIProviderEntry) throws(AIKitError) -> any AIProvider {
        let credential = entry.apiKeyRef.flatMap(credentials)

        if let builder = builders[entry.family] {
            do {
                return try builder(entry, credential)
            } catch let error as AIKitError {
                throw error
            } catch {
                throw .engineUnavailable(
                    "the \(entry.family.rawValue) builder refused '\(entry.id)': \(error.localizedDescription)"
                )
            }
        }

        if entry.family.isHTTP {
            return try HTTPAIProvider(
                entry: entry,
                network: transport(entry),
                credential: credential
            )
        }

        switch entry.family {
        case .cliSubprocess:
            return try makeCLISubprocess(entry)
        case .mlxInProcess:
            throw .engineUnavailable(
                "'\(entry.id)' is an mlx-in-process provider, and this build links no MLX. "
                    + "Depend on the AIKitMLX product and register its family with the factory."
            )
        case .coreML:
            throw .engineUnavailable(
                "'\(entry.id)' is a coreml provider, and no Core ML provider is registered with the factory."
            )
        case .openAIChat, .openAIResponses, .anthropicMessages, .lmStudioNative:
            throw .engineUnavailable("'\(entry.id)' names the HTTP family \(entry.family.rawValue)")
        }
    }

    /// Builds every row, keeping the refusals.
    public func makeAll(_ settings: AIProviderSettings) throws(AIKitError) -> AIProviderSet {
        var providers: [any AIProvider] = []
        var unavailable: [AIProviderAttempt] = []

        for entry in settings.providers {
            do {
                providers.append(try make(entry))
            } catch {
                unavailable.append(AIProviderAttempt(providerID: entry.id, error: error))
            }
        }

        guard !providers.isEmpty || unavailable.isEmpty else {
            throw .allProvidersFailed(unavailable)
        }
        return AIProviderSet(providers: providers, unavailable: unavailable)
    }

    /// The `cli-subprocess` provider for one row, presented as an
    /// `AIProvider` through ``AgentProviderAdapter``.
    private func makeCLISubprocess(_ entry: AIProviderEntry) throws(AIKitError) -> any AIProvider {
        guard let options = entry.options.cliSubprocess else {
            throw .settings(
                file: "the provider settings",
                entry: entry.id,
                reason: "a cli-subprocess row names no binary to spawn"
            )
        }

        #if canImport(ShellKit)
            // A routing id means the run can be METERED: budget and concurrency
            // are accounted against it. An operator-defined CLI may legitimately
            // carry an id of its own — the caller's pickup stages name `claude` and
            // `codex-exec` — so a non-routing id is ALLOWED and simply runs
            // unmetered, rather than being refused outright.
            let routingID = AIProviderID(rawValue: entry.id)

            let model = options.modelAliases[entry.model] ?? entry.model
            let rendered: [String]
            do {
                rendered = try ArgsTemplate.render(
                    template: options.argsTemplate,
                    substitutions: options.promptDelivery == .argv
                        ? ["model": model, "prompt": AICLIPromptDelivery.promptToken]
                        : ["model": model]
                )
            } catch ArgsTemplate.RenderError.unresolvedPlaceholder(let key) {
                throw .settings(
                    file: "the provider settings",
                    entry: entry.id,
                    reason: "args_template names '{\(key)}', which a cli-subprocess row cannot fill. "
                        + "Only '{model}' is substituted, plus '{prompt}' when "
                        + "prompt_delivery is 'argv'; otherwise the prompt is piped."
                )
            } catch {
                throw .settings(file: "the provider settings", entry: entry.id, reason: "\(error)")
            }

            return AgentProviderAdapter(
                id: entry.id,
                displayName: "\(entry.id) (\(entry.family.displayName))",
                modelName: model,
                timeout: entry.requestTimeout,
                agent: CLISubprocessProvider(
                    providerID: routingID,
                    entryID: entry.id,
                    arguments: [options.binary] + rendered,
                    promptDelivery: options.promptDelivery,
                    workingDirectory: options.workingDirectory,
                    environment: options.environment
                )
            )
        #else
            throw .engineUnavailable(
                "'\(entry.id)' spawns '\(options.binary)', and \(HostPlatform.current.rawValue) "
                    + "has no subprocess API. Route this stage to an HTTP or on-device provider."
            )
        #endif
    }
}
