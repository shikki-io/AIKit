import Foundation

/// One provider as the operator configured it: who it is, what it speaks, where it is, and which model to ask for.
public struct AIProviderEntry: Sendable, Equatable, Codable {
    /// The key an ``AIProviderRepository`` stores a row under: the entry's own ``AIProviderEntry/id``, as the operator
    /// wrote it.
    public typealias EntryID = String

    /// How many bytes one line of a streamed reply may reach before the reader gives up on it.
    public static let defaultStreamLineByteCap = 1 << 20

    /// How long one request may take, in seconds.
    public static let defaultRequestTimeout: TimeInterval = 300

    /// The id this provider reports, and the value every answer it gives
    /// carries in ``AIResponse/providerID``.
    public let id: String
    /// What this provider is, and for an HTTP one what its server speaks.
    public let family: AIProviderFamily
    /// The server root, for a family reached over HTTP. Validated when settings loaded.
    public let address: AIServerAddress?
    /// The model name as the server knows it.
    public let model: String
    /// A broker reference to the secret, never the secret.
    public let apiKeyRef: String?
    /// Seconds one request may take. Defaults to
    /// ``AIProviderEntry/defaultRequestTimeout``.
    public let requestTimeout: TimeInterval
    /// Byte ceiling for one line of a streamed reply. Defaults to
    /// ``AIProviderEntry/defaultStreamLineByteCap``.
    public let streamLineByteCap: Int
    /// What this family carries beyond the fields above.
    public let options: AIProviderOptions
    /// `reasoning = true`: the model thinks before it answers and may separate that thinking from the answer
    /// (`reasoning_content`). Declared, never guessed from a model name.
    public let reasoning: Bool
    /// `max_output_tokens`: the output budget a reasoning model needs, thinking included. A request that asks for
    /// less is raised to it; one that asks for more keeps its own. Only with `reasoning = true`.
    public let maxOutputTokens: Int?
    /// `reasoning_effort` (`low`, `medium`, `high`), sent where the family carries it. Only with `reasoning = true`.
    public let reasoningEffort: AIReasoningEffort?

    public init(
        id: String,
        family: AIProviderFamily,
        address: AIServerAddress?,
        model: String,
        apiKeyRef: String? = nil,
        requestTimeout: TimeInterval = AIProviderEntry.defaultRequestTimeout,
        streamLineByteCap: Int = AIProviderEntry.defaultStreamLineByteCap,
        options: AIProviderOptions = .none,
        reasoning: Bool = false,
        maxOutputTokens: Int? = nil,
        reasoningEffort: AIReasoningEffort? = nil
    ) {
        self.id = id
        self.family = family
        self.address = address
        self.model = model
        self.apiKeyRef = apiKeyRef
        self.requestTimeout = requestTimeout
        self.streamLineByteCap = streamLineByteCap
        self.options = options
        self.reasoning = reasoning
        self.maxOutputTokens = maxOutputTokens
        self.reasoningEffort = reasoningEffort
    }

    /// Builds an entry from a configured address string, validating it.
    public init(
        id: String,
        family: AIProviderFamily,
        address: String,
        model: String,
        apiKeyRef: String? = nil,
        requestTimeout: TimeInterval = AIProviderEntry.defaultRequestTimeout,
        streamLineByteCap: Int = AIProviderEntry.defaultStreamLineByteCap,
        options: AIProviderOptions = .none,
        reasoning: Bool = false,
        maxOutputTokens: Int? = nil,
        reasoningEffort: AIReasoningEffort? = nil
    ) throws(AIKitError) {
        self.init(
            id: id,
            family: family,
            address: try AIServerAddress(validating: address),
            model: model,
            apiKeyRef: apiKeyRef,
            requestTimeout: requestTimeout,
            streamLineByteCap: streamLineByteCap,
            options: options,
            reasoning: reasoning,
            maxOutputTokens: maxOutputTokens,
            reasoningEffort: reasoningEffort
        )
    }

    /// The request as this provider needs it sent: a reasoning provider's output budget is a floor under the request's
    /// own `maxTokens` (the thinking spends it first), and its effort is carried unless the request names one.
    public func applyingReasoning(to request: AIRequest) -> AIRequest {
        guard reasoning else { return request }
        var effective = request
        if let maxOutputTokens { effective.maxTokens = max(request.maxTokens, maxOutputTokens) }
        if effective.reasoningEffort == nil { effective.reasoningEffort = reasoningEffort }
        return effective
    }

    /// The server root this entry points at.
    public func serverAddress() throws(AIKitError) -> AIServerAddress {
        guard let address else {
            throw .settings(
                file: "the provider settings",
                entry: id,
                reason: "family '\(family.rawValue)' is reached over HTTP and the row names no address"
            )
        }
        return address
    }

    /// The keys of one `[[providers]]` row, snake_case as TOML is written.
    enum CodingKeys: String, CodingKey {
        case id
        case family
        case address
        case model
        case apiKeyRef = "api_key_ref"
        case requestTimeout = "request_timeout"
        case streamLineByteCap = "stream_line_byte_cap"
        case binary
        case argsTemplate = "args_template"
        case modelAliases = "model_aliases"
        case environment = "env"
        case workingDirectory = "cwd"
        case reasoning
        case maxOutputTokens = "max_output_tokens"
        case reasoningEffort = "reasoning_effort"
    }

    /// Decodes one row, VALIDATING its address as it goes.

    /// The row's address, validated against what the family can reach.
    private static func decodeAddress(
        from container: KeyedDecodingContainer<CodingKeys>,
        family: AIProviderFamily,
        kind: String,
        id: String,
        file: String
    ) throws -> AIServerAddress? {
        guard let text = try container.decodeIfPresent(String.self, forKey: .address) else {
            guard !family.isHTTP else {
                throw AIKitError.settings(
                    file: file,
                    entry: id,
                    reason: "family '\(kind)' is reached over HTTP and the row names no address"
                )
            }
            return nil
        }
        guard family.isHTTP else {
            throw AIKitError.settings(
                file: file,
                entry: id,
                reason: "family '\(kind)' runs on this host and names an address ('\(text)'). "
                    + "Drop the address, or write an HTTP family."
            )
        }
        do {
            return try AIServerAddress(validating: text)
        } catch {
            throw AIKitError.settings(file: file, entry: id, reason: error.localizedDescription)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let file = Self.fileName(in: decoder)
        let id = try container.decode(String.self, forKey: .id)
        let kind = try container.decode(String.self, forKey: .family)

        guard let family = AIProviderFamily(kind: kind) else {
            throw AIKitError.settings(
                file: file,
                entry: id,
                reason: "family '\(kind)' is not one AIKit serves. Write one of: "
                    + AIProviderFamily.allCases.map(\.rawValue).joined(separator: ", ")
            )
        }

        let address: AIServerAddress?
        address = try Self.decodeAddress(
            from: container, family: family, kind: kind, id: id, file: file)

        let options: AIProviderOptions
        if family.carriesCLIOptions {
            do {
                options = .cliSubprocess(try AICLISubprocessOptions(from: decoder))
            } catch let error as AIKitError {
                throw error
            } catch {
                throw AIKitError.settings(file: file, entry: id, reason: "\(error)")
            }
        } else {
            options = .none
        }

        let reasoning = try container.decodeIfPresent(Bool.self, forKey: .reasoning) ?? false
        let maxOutputTokens = try container.decodeIfPresent(Int.self, forKey: .maxOutputTokens)
        let effortText = try container.decodeIfPresent(String.self, forKey: .reasoningEffort)
        var effort: AIReasoningEffort?
        if let effortText {
            guard let parsed = AIReasoningEffort(rawValue: effortText) else {
                throw AIKitError.settings(
                    file: file, entry: id,
                    reason: "reasoning_effort '\(effortText)' is not one AIKit sends. Write one of: "
                        + AIReasoningEffort.allCases.map(\.rawValue).joined(separator: ", "))
            }
            effort = parsed
        }
        if let maxOutputTokens, maxOutputTokens <= 0 {
            throw AIKitError.settings(file: file, entry: id, reason: "max_output_tokens must be a positive number of tokens")
        }
        if !reasoning, maxOutputTokens != nil || effort != nil {
            throw AIKitError.settings(
                file: file, entry: id,
                reason: "max_output_tokens and reasoning_effort describe a reasoning model: write reasoning = true, or drop them")
        }

        self.init(
            id: id,
            family: family,
            address: address,
            model: try container.decode(String.self, forKey: .model),
            apiKeyRef: try container.decodeIfPresent(String.self, forKey: .apiKeyRef),
            requestTimeout: try Self.decodeSeconds(from: container) ?? Self.defaultRequestTimeout,
            streamLineByteCap: try container.decodeIfPresent(Int.self, forKey: .streamLineByteCap)
                ?? Self.defaultStreamLineByteCap,
            options: options,
            reasoning: reasoning,
            maxOutputTokens: maxOutputTokens,
            reasoningEffort: effort
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(family.rawValue, forKey: .family)
        try container.encodeIfPresent(address?.description, forKey: .address)
        try container.encode(model, forKey: .model)
        try container.encodeIfPresent(apiKeyRef, forKey: .apiKeyRef)
        try container.encode(requestTimeout, forKey: .requestTimeout)
        try container.encode(streamLineByteCap, forKey: .streamLineByteCap)
        if reasoning { try container.encode(true, forKey: .reasoning) }
        try container.encodeIfPresent(maxOutputTokens, forKey: .maxOutputTokens)
        try container.encodeIfPresent(reasoningEffort?.rawValue, forKey: .reasoningEffort)
        if case .cliSubprocess(let options) = options {
            try container.encode(options.binary, forKey: .binary)
            try container.encode(options.argsTemplate, forKey: .argsTemplate)
            try container.encode(options.modelAliases, forKey: .modelAliases)
            try container.encode(options.environment, forKey: .environment)
            try container.encodeIfPresent(options.workingDirectory, forKey: .workingDirectory)
        }
    }

    /// `request_timeout`, written as a whole number or with decimals.
    /// The TOML decoder reports a present whole number read as `Double` as a missing key, hence that catch.
    private static func decodeSeconds(
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> TimeInterval? {
        guard container.contains(.requestTimeout) else { return nil }
        do {
            return try container.decodeIfPresent(TimeInterval.self, forKey: .requestTimeout)
        } catch DecodingError.typeMismatch, DecodingError.keyNotFound {
            return try container.decodeIfPresent(Int.self, forKey: .requestTimeout).map(TimeInterval.init)
        }
    }

    /// The settings file an error should name, as the loader put it on the decoder.
    static func fileName(in decoder: any Decoder) -> String {
        decoder.userInfo[AIProviderSettings.fileNameKey] as? String ?? "the provider settings"
    }
}

/// Where one request went, and as whom.
public struct AIRequestTarget: Sendable, Equatable, Hashable, CustomStringConvertible {
    /// ``AIProviderEntry/id`` of the entry the request was built from.
    public let entryID: String
    /// The server it was sent to.
    public let address: AIServerAddress
    /// The route it posted to, as the endpoint enum declares it.
    public let route: String

    public init(entryID: String, address: AIServerAddress, route: String) {
        self.entryID = entryID
        self.address = address
        self.route = route
    }

    /// Builds a target from an entry, the address its request actually went to, and the route that was called.
    public init(entry: AIProviderEntry, address: AIServerAddress, route: String) {
        self.init(entryID: entry.id, address: address, route: route)
    }

    /// The platform the process that sent the request is running on.
    public var hostPlatform: HostPlatform { .current }

    /// `<entry> at <address><route>, from <platform>`.
    public var description: String { "\(entryID) at \(address)\(route), from \(hostPlatform.rawValue)" }
}

/// What a `[[providers]]` row carries beyond id, family, address, model and the key reference.
public enum AIProviderOptions: Sendable, Equatable {
    /// Nothing beyond the common fields.
    case none
    /// A `cli-subprocess` row's own fields.
    case cliSubprocess(AICLISubprocessOptions)

    /// The CLI fields, when this row has them.
    public var cliSubprocess: AICLISubprocessOptions? {
        guard case .cliSubprocess(let options) = self else { return nil }
        return options
    }
}

/// A `cli-subprocess` row's own fields: what to spawn, how, and where.
public struct AICLISubprocessOptions: Sendable, Equatable, Codable {
    /// The binary to spawn, looked up on `PATH`.
    public let binary: String
    /// Arguments, with `{model}` always substituted and `{prompt}` only when
    /// ``promptDelivery`` is `.argv` (``ArgsTemplate``).
    public let argsTemplate: [String]
    /// Short-name to canonical-id map (``ModelAliasMap``).
    public let modelAliases: [String: String]
    /// Extra environment variables for the CHILD process.
    public let environment: [String: String]
    /// Working directory for the child; nil inherits the caller's.
    public let workingDirectory: String?
    /// Where the prompt goes: piped on stdin (default), or into `argsTemplate`.
    public let promptDelivery: AICLIPromptDelivery

    enum CodingKeys: String, CodingKey {
        case binary
        case argsTemplate = "args_template"
        case modelAliases = "model_aliases"
        case environment = "env"
        case workingDirectory = "cwd"
        case promptDelivery = "prompt_delivery"
    }

    public init(
        binary: String,
        argsTemplate: [String] = [],
        modelAliases: [String: String] = [:],
        environment: [String: String] = [:],
        workingDirectory: String? = nil,
        promptDelivery: AICLIPromptDelivery = .stdin
    ) {
        self.binary = binary
        self.argsTemplate = argsTemplate
        self.modelAliases = modelAliases
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.promptDelivery = promptDelivery
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let binary = try container.decodeIfPresent(String.self, forKey: .binary) ?? ""
        guard !binary.isEmpty else {
            throw AIKitError.settings(
                file: AIProviderEntry.fileName(in: decoder),
                entry: try decoder.container(keyedBy: AIProviderEntry.CodingKeys.self)
                    .decodeIfPresent(String.self, forKey: .id),
                reason: "a cli-subprocess row names no binary to spawn"
            )
        }
        self.init(
            binary: binary,
            argsTemplate: try container.decodeIfPresent([String].self, forKey: .argsTemplate) ?? [],
            modelAliases: try container.decodeIfPresent([String: String].self, forKey: .modelAliases) ?? [:],
            environment: try container.decodeIfPresent([String: String].self, forKey: .environment) ?? [:],
            workingDirectory: try container.decodeIfPresent(String.self, forKey: .workingDirectory),
            promptDelivery: try container.decodeIfPresent(
                AICLIPromptDelivery.self, forKey: .promptDelivery) ?? .stdin
        )
    }
}

extension AIProviderEntry {
    /// The same entry with its model set.
    ///
    /// - Parameter model: the model the request must name.
    /// - Returns: a copy carrying that model.
    func resolving(model: String) -> AIProviderEntry {
        AIProviderEntry(
            id: id,
            family: family,
            address: address,
            model: model,
            apiKeyRef: apiKeyRef,
            requestTimeout: requestTimeout,
            streamLineByteCap: streamLineByteCap,
            options: options,
            reasoning: reasoning,
            maxOutputTokens: maxOutputTokens,
            reasoningEffort: reasoningEffort
        )
    }
}
