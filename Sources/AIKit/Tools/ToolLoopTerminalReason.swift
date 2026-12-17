import Foundation

/// Why a tool loop run stopped, recorded verbatim, so "it produced nothing" and "it never reached the model" are
/// never the same entry.
public enum ToolLoopTerminalReason: String, Sendable, Codable, Equatable, CaseIterable {
    /// The model answered with text and no tool call: it considers itself done.
    case modelStopped
    /// The iteration budget ran out while the model was still calling tools.
    case iterationBudgetSpent
    /// The request never completed: server down, timeout, DNS.
    case transportFailure
    /// The server answered, but not with something this loop can read.
    case protocolFailure
    /// The run could not even form a request: a bad address, no model, no tool.
    case configurationFailure
    /// The wall clock ran out while the model was still calling tools.
    case wallClockSpent

    /// The reason a failed run stopped: the loop's own limits, a reply it cannot read, or a server that never answered.
    public init(classifying error: any Error) {
        switch error {
        case let loop as ToolLoopError:
            switch loop {
            case .iterationLimit: self = .iterationBudgetSpent
            case .deadlineExceeded: self = .wallClockSpent
            default: self = .configurationFailure
            }
        case let provider as AIKitError:
            switch provider {
            case .http, .emptyReply, .replyUndecodable, .emptyAnswer, .reasoningExhaustedOutputBudget:
                self = .protocolFailure
            case .invalidServerAddress:
                self = .configurationFailure
            default:
                self = .transportFailure
            }
        default:
            self = .transportFailure
        }
    }
}
