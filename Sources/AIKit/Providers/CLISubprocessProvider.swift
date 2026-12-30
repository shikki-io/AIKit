import Foundation

//
//
//

/// Host binaries AIKit invokes, named once instead of spelled at a call site.
enum HostExecutable: String, Sendable, CaseIterable, Hashable {

    /// whisper.cpp's current CLI name.
    case whisperCLI = "whisper-cli"

    /// whisper.cpp's former CLI name, still what homebrew's formula installs.
    case whisperCPP = "whisper-cpp"

    /// CPython 3, which `mlx-video` and `mlx-audio` run under.
    case python3

    /// The binary's file name on this host.
    var fileName: String {
        #if os(Windows)
            "\(rawValue).exe"
        #else
            rawValue
        #endif
    }

    /// This binary's path inside `directory`, composed from components.
    func url(in directory: URL) -> URL {
        directory.appending(path: fileName)
    }

    /// The first of `candidates` that is executable in one of `directories`.
    static func resolve(
        _ candidates: [HostExecutable],
        in directories: [URL]
    ) -> String? {
        for directory in directories {
            for candidate in candidates {
                let url = candidate.url(in: directory)
                if FileManager.default.isExecutableFile(atPath: url.path) { return url.path }
            }
        }
        return nil
    }
}

/// Why a CLI-backed provider cannot be built on this host.
enum CLIProviderError: Error, LocalizedError, Equatable {

    /// The host has no subprocess API, so no CLI provider can exist here.
    case unavailable(platform: HostPlatform)

    var errorDescription: String? {
        switch self {
        case .unavailable(let platform):
            "A CLI-backed AI provider cannot run on \(platform.rawValue): "
                + "it has no subprocess API, so ShellKit is not linked. "
                + "Use an on-device or HTTP provider on this platform."
        }
    }
}

/// Whether a CLI-backed provider family can be built here.
enum CLIProviderAvailability: Sendable, Equatable {

    /// The family can be built on this host.
    case available

    /// The family cannot be built, and this is the host that cannot.
    case unavailable(platform: HostPlatform)
}

/// The CLI-backed provider families AIKit ships.
enum CLIProviderFamily: String, Sendable, CaseIterable, Hashable {

    /// ``CLISubprocessProvider`` — any operator-defined CLI runner.
    case subprocess = "cli-subprocess"

    /// ``WhisperCLIProvider`` — whisper.cpp transcription.
    case whisperCLI = "whisper-cli"

    /// The executables this family may run, in preference order.
    var executables: [HostExecutable] {
        switch self {
        case .subprocess: []
        case .whisperCLI: [.whisperCLI, .whisperCPP]
        }
    }

    /// Whether this family can be built on the host running now.
    static var availability: CLIProviderAvailability {
        #if canImport(ShellKit)
            .available
        #else
            .unavailable(platform: .current)
        #endif
    }

    /// Whether this family can be built on the host running now.
    static var isAvailable: Bool { availability == .available }

    /// Throws when this family cannot be built here.
    static func requireAvailable() throws {
        if case .unavailable(let platform) = availability {
            throw CLIProviderError.unavailable(platform: platform)
        }
    }
}

#if canImport(ShellKit)

    import Foundation
    import Logging
    import ShellKit

    struct CLISubprocessProvider: AgentProviding, Sendable {

        enum SubprocessError: Error, Sendable, Equatable {
            /// The CLI process exited with a non-zero status.
            case nonZeroExit(entryID: String, exitCode: Int32, stderr: String)
            /// The CLI process exceeded `timeout` and was killed.
            case timeout(entryID: String, limit: TimeInterval)
            /// `Process.run` failed (binary missing, permissions, etc.).
            case launchFailed(entryID: String, reason: String)

            // WHY THE LABEL IS `entryID` AND NOT `providerID`, and why there is
            // no budget case here (operator review on #79: "it's normal we have
            // still a type AIProviderID … but you replace the type by a String
            // here?"). Two different answers, because they were two different
            // mistakes:
            //
            //   * These three name the CLI THE OPERATOR DEFINED, whose id is
            //     the spelling in its settings row — see ``entryID``. It is not
            //     a routing id and ``AIProviderID`` is a closed enum that
            //     cannot hold one, so typing it is impossible; calling a String
            //     `providerID` beside a real ``AIProviderID`` is what made it
            //     read as a type that had been thrown away. The value passed
            //     was always `entryID`; only the label lied.
            //
            //   * A `budgetExhausted(providerID: String, spent:cap:)` case used
            //     to sit here and was never thrown — ``BudgetLedger`` raises
            //     its own `LedgerError.budgetExhausted(provider: AIProviderID,
            //     spent:cap:)`, typed, from inside `withSlot`. A second,
            //     stringly-typed copy of an error this package already raises
            //     properly is how the typed id gets lost at a call site. It is
            //     deleted, not retyped.
        }

        /// The routing id this run is ACCOUNTED against, when there is one.
        ///
        /// `nil` for an operator-defined CLI whose id is not a routing id. Such
        /// a provider still runs; it is simply not metered, and `run` says so
        /// rather than charging the wrong budget.
        let providerID: AIProviderID?

        /// The provider's own id, exactly as the settings row spells it.
        let entryID: String

        /// ``AgentProviding/id`` — the routing id's own spelling, so a failed attempt in a `FallbackProviderChain`
        /// names this CLI rather than the type that ran it.
        var id: String { entryID }

        /// Binary + fixed arguments.
        ///
        /// With `.stdin` delivery these carry no prompt: it is piped. With
        /// `.argv` the prompt is ALREADY rendered into this array by the
        /// factory, the only place that knows the template.
        let arguments: [String]

        /// How the prompt reaches the child: piped, or already in `arguments`.
        ///
        /// Most CLIs read a piped prompt. Some — `claude -p <prompt>` among
        /// them — take it as an argument, and ignore a piped one, which shows
        /// up as an empty answer rather than as a misuse.
        let promptDelivery: AICLIPromptDelivery

        /// Working directory for the child process (nil = inherit).
        let workingDirectory: String?

        /// Extra environment variables merged into the child process env.
        let environment: [String: String]

        private let ledger: BudgetLedger?
        private let executor: any ShellExecutorProtocol
        private let tokenEstimator: @Sendable (_ prompt: String, _ output: String) -> (in: Int, out: Int)
        private let logger: Logger

        /// Create a provider.
        init(
            providerID: AIProviderID?,
            /// Defaults to the routing id's spelling, so a metered provider
            /// needs no second name for the same thing.
            entryID: String? = nil,
            arguments: [String],
            promptDelivery: AICLIPromptDelivery = .stdin,
            executor: any ShellExecutorProtocol = TimedShellExecutor(),
            ledger: BudgetLedger? = nil,
            workingDirectory: String? = nil,
            environment: [String: String] = [:],
            tokenEstimator: @escaping @Sendable (_ prompt: String, _ output: String) -> (in: Int, out: Int) = Self
                .defaultTokenEstimator,
            logger: Logger = Logger(label: "aikit.cli-subprocess-provider")
        ) {
            precondition(!arguments.isEmpty, "CLISubprocessProvider requires at least the binary name in `arguments`")
            self.providerID = providerID
            precondition(
                entryID != nil || providerID != nil,
                "CLISubprocessProvider needs an id: a routing id, an entry id, or both")
            self.entryID = entryID ?? providerID!.rawValue
            self.arguments = arguments
            self.promptDelivery = promptDelivery
            self.executor = executor
            self.ledger = ledger
            self.workingDirectory = workingDirectory
            self.environment = environment
            self.tokenEstimator = tokenEstimator
            self.logger = logger
        }

        func run(prompt: String, timeout: TimeInterval) async throws -> String {
            if let ledger, let providerID {
                return try await ledger.withSlot(for: providerID) { _ in
                    try await runSubprocess(prompt: prompt, timeout: timeout, ledger: ledger)
                }
            }
            return try await runSubprocess(prompt: prompt, timeout: timeout, ledger: nil)
        }

        private func runSubprocess(
            prompt: String,
            timeout: TimeInterval,
            ledger: BudgetLedger?
        ) async throws -> String {
            let result: ShellCommandResult
            do {
                result = try await executor.run(
                    promptDelivery == .argv
                        ? arguments.map {
                            $0.replacingOccurrences(
                                of: AICLIPromptDelivery.promptToken, with: prompt)
                        }
                        : arguments,
                    cwd: workingDirectory,
                    env: environment.isEmpty ? nil : environment,
                    timeout: timeout,
                    stdin: promptDelivery == .stdin ? Data(prompt.utf8) : nil
                )
            } catch ShellError.timeout(_, let limit) {
                throw SubprocessError.timeout(entryID: entryID, limit: limit)
            } catch ShellError.launchFailed(_, let underlying) {
                throw SubprocessError.launchFailed(entryID: entryID, reason: underlying)
            } catch {
                throw SubprocessError.launchFailed(entryID: entryID, reason: String(describing: error))
            }

            guard result.exitCode == 0 else {
                let stderr = result.stderrString
                logger.error(
                    "CLI subprocess non-zero exit",
                    metadata: [
                        "provider": "\(entryID)",
                        "exit_code": "\(result.exitCode)",
                        "stderr_preview": "\(String(stderr.prefix(200)))",
                    ]
                )
                throw SubprocessError.nonZeroExit(
                    entryID: entryID,
                    exitCode: result.exitCode,
                    stderr: stderr
                )
            }

            let output = result.stdoutString
            if let ledger, let providerID {
                let (tokensIn, tokensOut) = tokenEstimator(prompt, output)
                await ledger.deduct(providerID: providerID, totalTokens: tokensIn + tokensOut)
            }
            return output
        }

        /// Default estimator: `ceil(count / 4)` for prompt and output.
        /// Matches Anthropic's public "roughly 4 characters per token" heuristic.
        static let defaultTokenEstimator: @Sendable (_ prompt: String, _ output: String) -> (in: Int, out: Int) = { prompt, output in
                (
                    in: max(1, (prompt.count + 3) / 4),
                    out: max(0, (output.count + 3) / 4)
                )
            }
    }

#endif
