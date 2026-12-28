import Foundation

#if os(macOS)
import ShellKit

/// Runs a command with a hard timeout and stdin on `/dev/null`, through ShellKit's ``ShellExecutorProtocol``.
/// Used by the local engine wrappers (MLX, whisper) to shell out to Python and CLI tools.
enum ShellRunner {

    /// Result of a shell command execution.
    struct Result: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String

    }

    /// Hard wall-clock limit for one command. Engines that generate media run
    /// well inside it; a child that exceeds it is SIGKILLed and reported as an error.
    static let defaultTimeout: TimeInterval = 3600

    /// Runs a command and returns its result; throws `AIKitError.requestFailed` when it cannot launch or exceeds
    /// `timeout`.
    static func run(
        _ command: String,
        arguments: [String] = [],
        timeout: TimeInterval = defaultTimeout,
        executor: any ShellExecutorProtocol = TimedShellExecutor()
    ) async throws -> Result {
        let raw = try await launching(command) {
            try await executor.run(
                [command] + arguments, cwd: nil, env: nil, timeout: timeout, stdin: nil
            )
        }
        return Result(
            exitCode: raw.exitCode,
            stdout: String(data: raw.stdout, encoding: .utf8) ?? "",
            stderr: String(data: raw.stderr, encoding: .utf8) ?? ""
        )
    }

    /// Runs a command and passes stdout lines to `onLine`; the returned `Result` carries stderr only.
    /// The executor is concrete: through `ShellExecutorProtocol`, ShellKit 0.11.0 drops the sinks.
    static func stream(
        _ command: String,
        arguments: [String] = [],
        timeout: TimeInterval = defaultTimeout,
        executor: TimedShellExecutor = TimedShellExecutor(),
        onLine: @Sendable @escaping (String) -> Void
    ) async throws -> Result {
        let raw = try await launching(command) {
            try await executor.runStreaming(
                [command] + arguments,
                cwd: nil,
                env: nil,
                timeout: timeout,
                stdin: nil,
                onStdout: { data in
                    guard let text = String(data: data, encoding: .utf8) else { return }
                    for line in text.components(separatedBy: "\n") where !line.isEmpty {
                        onLine(line)
                    }
                },
                onStderr: nil
            )
        }
        return Result(
            exitCode: raw.exitCode,
            stdout: "",
            stderr: String(data: raw.stderr, encoding: .utf8) ?? ""
        )
    }

    /// Check if a command exists on `PATH`. Resolves without spawning a process.
    static func commandExists(_ name: String) -> Bool {
        ExecutableResolver.resolve(name) != nil
    }

    /// Maps ShellKit's launch and timeout failures onto the AIKit error the callers already handle.
    private static func launching<T>(
        _ command: String,
        _ body: () async throws -> T
    ) async throws -> T {
        do {
            return try await body()
        } catch let error as ShellError {
            throw AIKitError.requestFailed(describe(error, command: command))
        }
    }

    private static func describe(_ error: ShellError, command: String) -> String {
        switch error {
        case .timeout(_, let limit):
            return "\(command) exceeded \(Int(limit))s and was killed"
        case .launchFailed(_, let underlying):
            return "Failed to launch \(command): \(underlying)"
        case .unsupportedPlatform(_, let platform):
            return "\(command) cannot run on \(platform)"
        }
    }
}

#endif // os(macOS)
