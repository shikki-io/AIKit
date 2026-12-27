import Foundation

/// Errors thrown by AIKit operations.
public enum AIKitError: Error, LocalizedError, Equatable {
    case noProviderAvailable(AICapabilities)
    case modelNotFound(ModelIdentifier)
    case downloadFailed(String)
    case engineUnavailable(String)
    case requestFailed(String)
    case streamingNotSupported
    case warmUpNotSupported
    /// Every provider in a fallback list was tried and none answered.
    case allProvidersFailed([AIProviderAttempt])

    /// A configured server address is not one (BR-AIL-18).
    case invalidServerAddress(value: String, reason: String)

    /// The settings document could not be read as a provider list (BR-AIL-18, BR-AIL-20).
    case settings(file: String, entry: String?, reason: String)

    /// The request carries something this family's wire cannot express (BR-AIL-17).
    case unsupported(field: String, family: AIProviderFamily)

    /// The server answered with a non-2xx status (BR-AIL-19).
    case http(status: Int, body: String, target: AIRequestTarget)

    /// The server answered 2xx, and the reply carried no text at all.
    case emptyReply(target: AIRequestTarget)

    /// A reasoning model spent the whole output budget thinking and stopped (`finish_reason` `length`) before it
    /// wrote an answer: `content` is empty, the text is in `reasoning_content`. Not a broken model: the budget was
    /// too small for it. A different candidate may still answer.
    case reasoningExhaustedOutputBudget(target: AIRequestTarget, completionTokens: Int?, maxTokens: Int?)

    /// The server answered 2xx with no answer text and no tool call, and the reason was not the output budget.
    /// `finishReason` is what the server said (`stop`, `content_filter`, …), nil when it said nothing.
    case emptyAnswer(target: AIRequestTarget, finishReason: String?)

    /// A 2xx reply did not decode into the shape its family declares.
    case replyUndecodable(target: AIRequestTarget, reason: String)

    /// One line of a streamed reply passed the entry's byte cap.
    case streamLineTooLong(cap: Int, target: AIRequestTarget)

    /// The destination volume cannot hold a model download (BR-AIL-23).
    case insufficientSpace(model: String, neededBytes: Int64, freeBytes: Int64)

    /// A download would run over a metered or constrained path and nobody has allowed it (BR-AIL-23).
    case downloadNeedsConsent(
        model: String, reason: ModelDownloadConsentReason, network: ModelDownloadNetwork)

    public var errorDescription: String? {
        switch self {
        case .noProviderAvailable(let capabilities):
            "No provider available for capabilities: \(capabilities)"
        case .modelNotFound(let id):
            "Model not found: \(id)"
        case .downloadFailed(let reason):
            "Download failed: \(reason)"
        case .engineUnavailable(let engine):
            "Engine unavailable: \(engine)"
        case .requestFailed(let reason):
            "Request failed: \(reason)"
        case .streamingNotSupported:
            "Streaming is not supported by this provider"
        case .warmUpNotSupported:
            "Holding a model resident is not supported by this provider"
        case .allProvidersFailed(let attempts):
            AIProviderAttempt.summary(of: attempts)
        case .invalidServerAddress(let value, let reason):
            "Not a server address: '\(value)' — \(reason)"
        case .settings(let file, let entry, let reason):
            entry.map { "\(file): provider '\($0)' — \(reason)" } ?? "\(file): \(reason)"

        case .unsupported(let field, let family):
            "\(family.displayName) cannot carry '\(field)', so nothing was sent"
        case .http(let status, let body, let target):
            "HTTP \(status) from \(target): \(body.isEmpty ? "<the server sent no body>" : body)"
        case .emptyReply(let target):
            "\(target) answered with no content"
        case .reasoningExhaustedOutputBudget(let target, let used, let asked):
            "reasoning exhausted the output budget — \(target) stopped at its output limit"
                + (used.map { " (\($0) tokens" + (asked.map { " of \($0)" } ?? "") + ")" } ?? "")
                + " before writing an answer. Remedy: raise max_output_tokens on this provider (reasoning = true), "
                + "or use a model that answers directly"
        case .emptyAnswer(let target, let finishReason):
            "\(target) returned no answer (finish_reason: \(finishReason ?? "none")). Nothing to use; "
                + "the next candidate, if any, is asked"
        case .replyUndecodable(let target, let reason):
            "The reply from \(target) could not be read: \(reason)"
        case .streamLineTooLong(let cap, let target):
            "A streamed line from \(target) passed the \(cap)-byte cap without a newline"
        case .insufficientSpace(let model, let needed, let free):
            """
            \(model) needs \(DownloadProgress.formatBytes(needed)) free \
            (download plus margin) and the volume has \
            \(DownloadProgress.formatBytes(free)). Nothing was downloaded.
            """
        case .downloadNeedsConsent(let model, let reason, let network):
            """
            \(model) was not downloaded: the network path is \
            \(network.rawValue) and no one allowed it. \(reason.question) \
            Set models.download.allow_expensive_network, or pass a \
            per-download consent.
            """
        }
    }
}

/// One provider's failed turn in a fallback list: who was asked, and why it did not answer.
public struct AIProviderAttempt: Sendable, Equatable, CustomStringConvertible {
    /// The `AIProvider.id` that was asked.
    public let providerID: String
    /// Why it did not answer, in the error's own words.
    public let cause: String

    public init(providerID: String, cause: String) {
        self.providerID = providerID
        self.cause = cause
    }

    /// Records an attempt from the error a provider threw.
    public init(providerID: String, error: any Error) {
        self.init(providerID: providerID, cause: Self.describe(error))
    }

    public var description: String { "\(providerID) — \(cause)" }

    /// The error's own sentence when it writes one, its value otherwise.
    static func describe(_ error: any Error) -> String {
        if let described = (error as? any LocalizedError)?.errorDescription {
            return described
        }
        return String(describing: error)
    }

    /// One line naming every provider that was asked and what it said.
    static func summary(of attempts: [AIProviderAttempt]) -> String {
        guard !attempts.isEmpty else {
            return "No provider was tried: the fallback list was empty"
        }
        let causes = attempts.map(\.description).joined(separator: "; ")
        return "All \(attempts.count) provider(s) failed: \(causes)"
    }
}

/// Whether a failed attempt may be retried on the next provider.
public enum FallbackEligibility {

    /// HTTP statuses that mean "this server, right now" rather than "this request, anywhere" (BR-AIL-19).
    static func allowsStatus(_ status: Int) -> Bool {
        status == 408 || status == 429 || status >= 500
    }

    /// Whether `error` means "ask the next provider".
    public static func allows(_ error: any Error) -> Bool {
        if let aiKitError = error as? AIKitError {
            return allows(aiKitError)
        }

        if let lmError = error as? LMStudioProvider.LMStudioError {
            switch lmError {
            case .connectionRefused, .rateLimited:
                return true
            case .invalidResponse, .httpError, .emptyContent:
                return false
            }
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .networkConnectionLost, .timedOut, .cannotFindHost:
                return true
            default:
                return false
            }
        }

        return false
    }

    private static func allows(_ error: AIKitError) -> Bool {
        switch error {
        case .engineUnavailable,
            .noProviderAvailable,
            .modelNotFound,
            .unsupported,
            .requestFailed,
            // A candidate that spent its budget thinking, or answered nothing, says nothing about the next one.
            .reasoningExhaustedOutputBudget,
            .emptyAnswer:
            return true

        case .http(let status, _, _):
            return allowsStatus(status)

        case .emptyReply, .replyUndecodable, .streamLineTooLong,
            .invalidServerAddress, .settings,
            .downloadFailed,
            .insufficientSpace, .downloadNeedsConsent,
            .streamingNotSupported, .warmUpNotSupported,
            .allProvidersFailed:
            return false
        }
    }
}
