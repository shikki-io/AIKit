import Foundation
import Testing

@testable import AIKit

@Suite("ToolLoopTerminalReason names why a run stopped")
struct ToolLoopTerminalReasonTests {
    private func target() throws -> AIRequestTarget {
        AIRequestTarget(
            entryID: "local", address: try AIServerAddress(validating: "http://127.0.0.1:1234"),
            route: "/v1/chat/completions")
    }

    @Test("the loop's two limits are two different reasons")
    func theLoopsLimits() {
        #expect(ToolLoopTerminalReason(classifying: ToolLoopError.iterationLimit(12)) == .iterationBudgetSpent)
        #expect(ToolLoopTerminalReason(classifying: ToolLoopError.deadlineExceeded(.seconds(30))) == .wallClockSpent)
    }

    @Test("a loop that could not be built is a configuration failure, whichever way it could not")
    func aLoopThatCouldNotBeBuilt() {
        #expect(ToolLoopTerminalReason(classifying: ToolLoopError.noTools(clients: [])) == .configurationFailure)
        #expect(ToolLoopTerminalReason(classifying: ToolLoopError.duplicateClientID("a")) == .configurationFailure)
        #expect(
            ToolLoopTerminalReason(classifying: ToolLoopError.unknownTool(name: "x", available: [])) == .configurationFailure)
    }

    @Test("a server that answered something this loop cannot read is a protocol failure")
    func aReplyItCannotRead() throws {
        let target = try target()
        let readable: [AIKitError] = [
            .http(status: 500, body: "boom", target: target),
            .emptyReply(target: target),
            .emptyAnswer(target: target, finishReason: "stop"),
            .reasoningExhaustedOutputBudget(target: target, completionTokens: 10, maxTokens: 10),
        ]
        for error in readable {
            #expect(ToolLoopTerminalReason(classifying: error) == .protocolFailure, "\(error)")
        }
    }

    @Test("an address that is not one is a configuration failure, and an error nobody names is a transport failure")
    func addressAndTheRest() {
        #expect(
            ToolLoopTerminalReason(classifying: AIKitError.invalidServerAddress(value: "x", reason: "no host"))
                == .configurationFailure)
        #expect(ToolLoopTerminalReason(classifying: URLError(.cannotConnectToHost)) == .transportFailure)
    }

    @Test("the six reasons keep their wire spelling, because transcripts record them")
    func wireSpelling() {
        #expect(
            ToolLoopTerminalReason.allCases.map(\.rawValue)
                == [
                    "modelStopped", "iterationBudgetSpent", "transportFailure", "protocolFailure",
                    "configurationFailure", "wallClockSpent",
                ])
    }
}
