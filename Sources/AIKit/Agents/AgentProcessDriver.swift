#if canImport(ShellKit)
import CoreKit
import Foundation
import ShellKit

/// What the caller learns about an agent CLI's life: its pid when it starts, its exit when it ends.
public protocol AgentProcessTracking: Sendable {
    func didSpawn(pid: Int32, label: String) async
    func didExit(pid: Int32) async
}

/// One agent CLI launch: the already-planned argv, where it runs and how long it may live.
public struct AgentProcessLaunch: Sendable {
    public let argv: [String]
    public let workingDirectory: String?
    public let environment: [String: String]?
    public let timeout: TimeInterval
    public let label: String

    public init(
        argv: [String], workingDirectory: String?, environment: [String: String]?,
        timeout: TimeInterval, label: String
    ) {
        self.argv = argv
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.timeout = timeout
        self.label = label
    }
}

/// Why an agent CLI never reported a pid.
public enum AgentProcessError: Error, Sendable, Equatable {
    case exitedWithoutPid
}

/// A running agent CLI: its pid, its eventual result, and whether it is still alive.
public struct SpawnedAgentProcess: Sendable {
    public let pid: Int32
    public let completion: Task<ShellCommandResult, Error>
    public let isRunning: @Sendable () -> Bool

    /// The finished child, or nil when launching or waiting failed and the output is lost.
    public func outcome() async -> ShellCommandResult? {
        try? await completion.value
    }
}

/// Launches an agent CLI through ShellKit with a null stdin and reports it to a tracker.
public enum AgentProcessDriver {

    public static func launch(
        _ launch: AgentProcessLaunch, tracker: any AgentProcessTracking
    ) async throws -> SpawnedAgentProcess {
        let gate = PidGate()
        let completion = Task.detached {
            do {
                let result = try await TimedShellExecutor().runStreaming(
                    launch.argv,
                    cwd: launch.workingDirectory,
                    env: launch.environment,
                    timeout: launch.timeout,
                    onSpawn: { pid in
                        gate.resolve(.success(pid))
                        Task.detached { await tracker.didSpawn(pid: pid, label: launch.label) }
                    }
                )
                gate.resolve(.failure(AgentProcessError.exitedWithoutPid))
                await finish(gate, tracker)
                return result
            } catch {
                gate.resolve(.failure(error))
                await finish(gate, tracker)
                throw error
            }
        }
        let pid: Int32 = try await withCheckedThrowingContinuation { gate.arm($0) }
        return SpawnedAgentProcess(pid: pid, completion: completion, isRunning: { !gate.hasExited })
    }

    private static func finish(_ gate: PidGate, _ tracker: any AgentProcessTracking) async {
        gate.markExited()
        if let pid = gate.reportedPid { await tracker.didExit(pid: pid) }
    }
}

/// Delivers the pid (or the launch failure) exactly once and records when the child has exited.
private final class PidGate: Sendable {
    private struct State: Sendable {
        var outcome: Result<Int32, Error>?
        var waiter: CheckedContinuation<Int32, Error>?
        var exited = false
    }

    private let state = LockedState(State())

    var hasExited: Bool { state.withLock { $0.exited } }

    var reportedPid: Int32? {
        state.withLock { current in
            if case .success(let pid)? = current.outcome { return pid }
            return nil
        }
    }

    func markExited() {
        state.withLock { $0.exited = true }
    }

    func arm(_ continuation: CheckedContinuation<Int32, Error>) {
        let ready: Result<Int32, Error>? = state.withLock { current in
            if let outcome = current.outcome { return outcome }
            current.waiter = continuation
            return nil
        }
        if let ready { continuation.resume(with: ready) }
    }

    func resolve(_ result: Result<Int32, Error>) {
        let pending: CheckedContinuation<Int32, Error>? = state.withLock { current in
            guard current.outcome == nil else { return nil }
            current.outcome = result
            let waiter = current.waiter
            current.waiter = nil
            return waiter
        }
        pending?.resume(with: result)
    }
}
#endif
