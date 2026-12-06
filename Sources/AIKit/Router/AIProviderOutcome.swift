import Foundation

/// What ONE provider did with a request that was fanned out to several (BR-AIL-22).
public struct AIProviderOutcome: Sendable, Equatable {

    /// The three things a branch can end as.
    public enum Verdict: Sendable, Equatable {

        /// The provider answered. The response names itself and its model.
        case answered(AIResponse)

        /// The provider threw.
        case failed(cause: String, error: AIKitError?)

        /// The shared deadline arrived before this provider answered.
        case timedOut(budget: Duration)
    }

    /// The ``AIProvider/id`` that was asked.
    public let providerID: String

    /// The model behind the answer, or the model that was asked for when nothing answered.
    public let model: String?

    /// How long this branch took, measured on a `ContinuousClock` — so it is wall time that does not move when the
    /// system clock does.
    public let latency: Duration

    /// What happened.
    public let verdict: Verdict

    public init(providerID: String, model: String?, latency: Duration, verdict: Verdict) {
        self.providerID = providerID
        self.model = model
        self.latency = latency
        self.verdict = verdict
    }

    /// The answer, when this branch produced one.
    public var response: AIResponse? {
        guard case .answered(let response) = verdict else { return nil }
        return response
    }

    /// Whether this branch answered.
    public var isAnswer: Bool { response != nil }

    /// Why this branch produced no answer, in the error's own words, or `nil`
    /// when it did answer.
    public var cause: String? {
        switch verdict {
        case .answered:
            nil
        case .failed(let cause, _):
            cause
        case .timedOut(let budget):
            "did not answer inside the fan-out's \(budget) budget"
        }
    }

    /// The typed error, when the provider threw an ``AIKitError``.
    public var error: AIKitError? {
        guard case .failed(_, let error) = verdict else { return nil }
        return error
    }

    /// This outcome as a fallback ATTEMPT, or `nil` when it answered.
    public var attempt: AIProviderAttempt? {
        guard let cause else { return nil }
        return AIProviderAttempt(providerID: providerID, cause: cause)
    }
}

extension AIProviderOutcome: CustomStringConvertible {

    /// One line per branch, for a log or a CLI table.
    public var description: String {
        let who = model.map { "\(providerID) (\($0))" } ?? providerID
        switch verdict {
        case .answered(let response):
            return "\(who) answered in \(latency): \(response.content.count) characters"
        case .failed(let cause, _):
            return "\(who) failed after \(latency): \(cause)"
        case .timedOut(let budget):
            return "\(who) did not answer inside \(budget)"
        }
    }
}
