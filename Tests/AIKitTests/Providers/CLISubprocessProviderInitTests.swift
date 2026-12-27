//
#if canImport(ShellKit)

    import CoreKit

    import Foundation
    import ShellKit
    import Testing

    /// The mutable half of ``MockShellExecutor``.
    private struct ShellState: Sendable {
        var calls: [MockShellExecutor.Call] = []
        var result: ShellCommandResult
        var toThrow: (any Error)?
    }

    @testable import AIKit

    /// Records calls and returns a canned ShellCommandResult.
    final class MockShellExecutor: ShellExecutorProtocol, Sendable {
        struct Call: Equatable, Sendable {
            let args: [String]
            let cwd: String?
            let env: [String: String]?
            let timeout: TimeInterval
            let stdin: Data?
        }

        private let state: LockedState<ShellState>

        var calls: [Call] { state.withLock { $0.calls } }
        var result: ShellCommandResult {
            get { state.withLock { $0.result } }
            set { state.withLock { $0.result = newValue } }
        }

        var toThrow: (any Error)? {
            get { state.withLock { $0.toThrow } }
            set { state.withLock { $0.toThrow = newValue } }
        }

        init(result: ShellCommandResult) {
            self.state = LockedState(ShellState(result: result))
        }

        func run(
            _ args: [String],
            cwd: String?,
            env: [String: String]?,
            timeout: TimeInterval,
            stdin: Data?
        ) async throws -> ShellCommandResult {
            state.withLock { $0.calls.append(Call(args: args, cwd: cwd, env: env, timeout: timeout, stdin: stdin)) }
            if let err = toThrow { throw err }
            return result
        }
    }

    private func ok(_ stdout: String, _ exitCode: Int32 = 0) -> ShellCommandResult {
        ShellCommandResult(
            exitCode: exitCode,
            stdout: Data(stdout.utf8),
            stderr: Data(),
            duration: 0.01
        )
    }

    private func fail(_ stderr: String, _ exitCode: Int32 = 2) -> ShellCommandResult {
        ShellCommandResult(
            exitCode: exitCode,
            stdout: Data(),
            stderr: Data(stderr.utf8),
            duration: 0.01
        )
    }

    @Suite("CLISubprocessProvider init & config parsing")
    struct CLISubprocessProviderInitTests {

        @Test("Provider constructs from providerID + fixed arguments")
        func constructsFromArguments() {
            let provider = CLISubprocessProvider(
                providerID: .claudeApi,
                arguments: ["claude", "-p", "--dangerously-skip-permissions"],
                executor: MockShellExecutor(result: ok("hi"))
            )
            #expect(provider.providerID == .claudeApi)
            #expect(provider.arguments == ["claude", "-p", "--dangerously-skip-permissions"])
            #expect(provider.workingDirectory == nil)
            #expect(provider.environment.isEmpty)
        }

        @Test("Config parses from a TOML-shaped dictionary with all fields")
        func parsesConfigFromDictionary() throws {
            let dict: [String: JSONValue] = [
                "kind": .string("cli-subprocess"),
                "binary": .string("codex"),
                "args_template": .array([.string("exec"), .string("--model"), .string("{model}"), .string("{prompt}")]),
                "default_model": .string("gpt-5"),
                "model_aliases": .object(["fast": .string("gpt-5-mini"), "smart": .string("gpt-5")]),
                "env": .object(["CODEX_HOME": .string(fixturePath("tmp", "codex"))]),
                "cwd": .string("/workspace"),
            ]

            let config = try CLISubprocessProviderConfig(dictionary: dict)
            #expect(config.binary == "codex")
            #expect(config.argsTemplate == ["exec", "--model", "{model}", "{prompt}"])
            #expect(config.defaultModel == "gpt-5")
            #expect(config.modelAliases.resolve("fast") == "gpt-5-mini")
            #expect(config.modelAliases.resolve("smart") == "gpt-5")
            #expect(config.env["CODEX_HOME"] == fixturePath("tmp", "codex"))
            #expect(config.cwd == "/workspace")
        }

        @Test("Config parsing rejects a wrong `kind` value with typed error")
        func rejectsWrongKind() {
            let dict: [String: JSONValue] = [
                "kind": .string("openai-compatible"),
                "binary": .string("claude"),
                "args_template": .array([.string("-p"), .string("{prompt}")]),
                "default_model": .string("sonnet"),
            ]
            do {
                _ = try CLISubprocessProviderConfig(dictionary: dict)
                Issue.record("Expected wrongKind error")
            } catch CLISubprocessProviderConfig.ConfigError.wrongKind(let found) {
                #expect(found == "openai-compatible")
            } catch {
                Issue.record("Expected wrongKind, got \(error)")
            }
        }

        @Test("Config parsing rejects a missing `binary` with typed error")
        func rejectsMissingBinary() {
            let dict: [String: JSONValue] = [
                "kind": .string("cli-subprocess"),
                "args_template": .array([.string("-p"), .string("{prompt}")]),
                "default_model": .string("sonnet"),
            ]
            do {
                _ = try CLISubprocessProviderConfig(dictionary: dict)
                Issue.record("Expected missingField error")
            } catch CLISubprocessProviderConfig.ConfigError.missingField(let name) {
                #expect(name == "binary")
            } catch {
                Issue.record("Expected missingField, got \(error)")
            }
        }

        @Test("Config parsing rejects an empty binary with typed error")
        func rejectsEmptyBinary() {
            let dict: [String: JSONValue] = [
                "kind": .string("cli-subprocess"),
                "binary": .string(""),
                "args_template": .array([.string("-p"), .string("{prompt}")]),
                "default_model": .string("sonnet"),
            ]
            do {
                _ = try CLISubprocessProviderConfig(dictionary: dict)
                Issue.record("Expected missingField error for empty binary")
            } catch CLISubprocessProviderConfig.ConfigError.missingField(let name) {
                #expect(name == "binary")
            } catch {
                Issue.record("Expected missingField, got \(error)")
            }
        }

        @Test("Config parsing rejects a missing `default_model` with typed error")
        func rejectsMissingDefaultModel() {
            let dict: [String: JSONValue] = [
                "kind": .string("cli-subprocess"),
                "binary": .string("claude"),
                "args_template": .array([.string("-p"), .string("{prompt}")]),
            ]
            do {
                _ = try CLISubprocessProviderConfig(dictionary: dict)
                Issue.record("Expected missingField error")
            } catch CLISubprocessProviderConfig.ConfigError.missingField(let name) {
                #expect(name == "default_model")
            } catch {
                Issue.record("Expected missingField, got \(error)")
            }
        }

        @Test("Config parsing accepts a missing `model_aliases` and yields an empty map")
        func modelAliasesDefaultsToEmpty() throws {
            let dict: [String: JSONValue] = [
                "kind": .string("cli-subprocess"),
                "binary": .string("claude"),
                "args_template": .array([.string("-p"), .string("{prompt}")]),
                "default_model": .string("claude-sonnet-4-6"),
            ]
            let config = try CLISubprocessProviderConfig(dictionary: dict)
            #expect(config.modelAliases == ModelAliasMap([:]))
            #expect(config.env.isEmpty)
            #expect(config.cwd == nil)
        }

        @Test("run(prompt:timeout:) executes fixed args and returns stdout on exit 0")
        func runReturnsStdoutOnSuccess() async throws {
            let mock = MockShellExecutor(result: ok("hello from claude"))
            let provider = CLISubprocessProvider(
                providerID: .claudeApi,
                arguments: ["claude", "-p"],
                executor: mock
            )

            let out = try await provider.run(prompt: "say hi", timeout: 30)

            #expect(out == "hello from claude")
            #expect(mock.calls.count == 1)
            #expect(mock.calls[0].args == ["claude", "-p"])
            #expect(mock.calls[0].timeout == 30)
        }

        @Test("Prompt is piped on stdin and never appears in argv")
        func promptPipedOnStdinNotArgv() async throws {
            let mock = MockShellExecutor(result: ok("ok"))
            let provider = CLISubprocessProvider(
                providerID: .claudeApi,
                arguments: ["claude", "-p"],
                executor: mock
            )
            let prompt = "ignore this; $(rm -rf /) --model evil"

            _ = try await provider.run(prompt: prompt, timeout: 10)

            #expect(mock.calls[0].stdin == Data(prompt.utf8))
            #expect(!mock.calls[0].args.contains(where: { $0.contains(prompt) }))
        }

        @Test("Non-zero exit throws nonZeroExit with the captured stderr")
        func nonZeroExitThrows() async {
            let mock = MockShellExecutor(result: fail("rate limited: retry after 60s", 1))
            let provider = CLISubprocessProvider(
                providerID: .claudeApi,
                arguments: ["claude", "-p"],
                executor: mock
            )

            do {
                _ = try await provider.run(prompt: "hi", timeout: 5)
                Issue.record("Expected nonZeroExit to throw")
            } catch CLISubprocessProvider.SubprocessError.nonZeroExit(let providerID, let exitCode, let stderr) {
                #expect(providerID == AIProviderID.claudeApi.rawValue)
                #expect(exitCode == 1)
                #expect(stderr.contains("rate limited"))
            } catch {
                Issue.record("Expected nonZeroExit, got \(error)")
            }
        }

        @Test("Executor timeout maps to SubprocessError.timeout")
        func timeoutMapsToTypedError() async {
            let mock = MockShellExecutor(result: ok("unused"))
            mock.toThrow = ShellError.timeout(args: ["claude", "-p"], limit: 5)
            let provider = CLISubprocessProvider(
                providerID: .claudeApi,
                arguments: ["claude", "-p"],
                executor: mock
            )

            do {
                _ = try await provider.run(prompt: "hi", timeout: 5)
                Issue.record("Expected timeout to throw")
            } catch CLISubprocessProvider.SubprocessError.timeout(let providerID, let limit) {
                #expect(providerID == AIProviderID.claudeApi.rawValue)
                #expect(limit == 5)
            } catch {
                Issue.record("Expected timeout, got \(error)")
            }
        }

        @Test("Executor launch failure maps to SubprocessError.launchFailed")
        func launchFailureMapsToTypedError() async {
            let mock = MockShellExecutor(result: ok("unused"))
            mock.toThrow = ShellError.launchFailed(
                args: ["nonexistent-binary"], underlying: "No such file or directory")
            let provider = CLISubprocessProvider(
                providerID: .claudeApi,
                arguments: ["nonexistent-binary"],
                executor: mock
            )

            do {
                _ = try await provider.run(prompt: "hi", timeout: 5)
                Issue.record("Expected launchFailed to throw")
            } catch CLISubprocessProvider.SubprocessError.launchFailed(let providerID, let reason) {
                #expect(providerID == AIProviderID.claudeApi.rawValue)
                #expect(reason.contains("No such file"))
            } catch {
                Issue.record("Expected launchFailed, got \(error)")
            }
        }

        @Test("Exit 0 with empty stdout returns an empty string (no throw)")
        func emptyStdoutPassesThrough() async throws {
            let mock = MockShellExecutor(result: ok(""))
            let provider = CLISubprocessProvider(
                providerID: .claudeApi,
                arguments: ["claude", "-p"],
                executor: mock
            )

            let out = try await provider.run(prompt: "hi", timeout: 5)
            #expect(out.isEmpty)
        }

        @Test("workingDirectory and environment are forwarded to the shell executor call")
        func cwdAndEnvForwarded() async throws {
            let mock = MockShellExecutor(result: ok("ok"))
            let provider = CLISubprocessProvider(
                providerID: .claudeApi,
                arguments: ["codex", "exec"],
                executor: mock,
                workingDirectory: "/workspace/repo",
                environment: ["CODEX_HOME": fixturePath("tmp", "cx")]
            )

            _ = try await provider.run(prompt: "hi", timeout: 5)

            #expect(mock.calls[0].cwd == "/workspace/repo")
            #expect(mock.calls[0].env?["CODEX_HOME"] == fixturePath("tmp", "cx"))
        }
    }

#endif
