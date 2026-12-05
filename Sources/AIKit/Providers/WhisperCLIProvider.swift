import Foundation

extension AIRequest {

    /// The audio this request carries, resolved against what a provider can do.
    func audioInput(servedBy capabilities: AICapabilities) throws -> AIInput {
        guard capabilities.contains(.voiceToText) else {
            throw AIKitError.noProviderAvailable(.voiceToText)
        }
        guard let audio = inputs.first(where: { $0.kind == .audio }) else {
            let carried = inputs.map(\.kind.rawValue).joined(separator: ", ")
            throw AIKitError.requestFailed(
                "A transcription needs an audio input; this request carries "
                    + (inputs.isEmpty ? "none" : "[\(carried)]")
            )
        }
        return audio
    }

    /// Refuses when this request carries audio the provider cannot serve.
    func rejectUnservableAudio(by capabilities: AICapabilities) throws {
        guard inputs.contains(where: { $0.kind == .audio }) else { return }
        _ = try audioInput(servedBy: capabilities)
    }
}

#if canImport(ShellKit)

    import Logging
    import ShellKit

    /// Transcribes the audio an `AIRequest` carries by running whisper.cpp's `whisper-cli`, and answers as any other
    /// `AIProvider` does.
    struct WhisperCLIProvider: AIProvider, Sendable {

        /// Why a transcription could not be produced.
        enum TranscriptionError: Error, LocalizedError, Equatable {
            /// `binaryPath` is not an executable file.
            case binaryNotFound(String)
            /// `weightsPath` does not exist.
            case weightsNotFound(String)
            /// The request's audio is not a readable local file.
            case audioNotReadable(String)
            /// The working files this call needs could not be created on disk.
            case audioNotStageable(String)
            /// `whisper-cli` exited non-zero.
            case nonZeroExit(exitCode: Int32, stderr: String)
            /// `whisper-cli` outlived `timeout` and was killed.
            case timedOut(limit: TimeInterval)
            /// `whisper-cli` could not be launched at all.
            case launchFailed(String)
            /// The binary succeeded and produced no words.
            case emptyTranscript(String)

            var errorDescription: String? {
                switch self {
                case .binaryNotFound(let path):
                    "whisper-cli not found at \(path). Install: brew install whisper-cpp"
                case .weightsNotFound(let path):
                    "Whisper weights not found at \(path). Download: whisper-cpp --download-model large-v3-turbo"
                case .audioNotReadable(let detail):
                    "The request's audio is not a readable local file: \(detail)"
                case .audioNotStageable(let detail):
                    "Could not create this transcription's working files: \(detail)"
                case .nonZeroExit(let exitCode, let stderr):
                    "whisper-cli exited \(exitCode): \(stderr)"
                case .timedOut(let limit):
                    "whisper-cli exceeded its \(Int(limit))s limit and was killed"
                case .launchFailed(let reason):
                    "whisper-cli could not be launched: \(reason)"
                case .emptyTranscript(let path):
                    "whisper-cli exited 0 but produced no transcript for \(path) — "
                        + "the audio may carry no speech, or the weights may be wrong for its language"
                }
            }
        }

        let id: String
        let displayName: String

        /// Voice, and only voice. A request with no audio is refused by
        /// ``AIRequest/audioInput(servedBy:)``, not served as text.
        let capabilities: AICapabilities = [.voiceToText]

        /// Absolute path to `whisper-cli` (or `whisper-cpp`).
        let binaryPath: String

        /// Absolute path to the GGML weights, e.g. `ggml-large-v3-turbo.bin`.
        let weightsPath: String
        private let scratchDirectory: URL

        /// BCP-47 language code, or `"auto"` to let the model detect it.
        let language: String

        /// Hard wall-clock limit for one transcription.
        let timeout: TimeInterval

        private let executor: any ShellExecutorProtocol
        private let logger: Logger

        /// Creates a provider over an installed whisper.cpp.
        init(
            id: String = "whisper-cli",
            displayName: String = "Whisper (whisper.cpp)",
            binaryPath: String,
            weightsPath: String,
            scratchDirectory: URL,
            language: String = "auto",
            timeout: TimeInterval = 600,
            executor: any ShellExecutorProtocol = TimedShellExecutor(),
            logger: Logger = Logger(label: "aikit.whisper-cli-provider")
        ) {
            self.id = id
            self.displayName = displayName
            self.binaryPath = binaryPath
            self.weightsPath = weightsPath
            self.scratchDirectory = scratchDirectory
            self.language = language
            self.timeout = timeout
            self.executor = executor
            self.logger = logger
        }

        /// `.ready` only when both the binary and the weights are on disk.
        var status: AIProviderStatus {
            get async {
                let fm = FileManager.default
                guard fm.isExecutableFile(atPath: binaryPath), fm.fileExists(atPath: Self.expandingTilde(weightsPath))
                else {
                    return .unavailable
                }
                return .ready
            }
        }

        /// Transcribes the request's audio input.
        func complete(request: AIRequest) async throws -> AIResponse {
            let audio = try request.audioInput(servedBy: capabilities)
            let start = ContinuousClock.now

            let fm = FileManager.default
            guard fm.isExecutableFile(atPath: binaryPath) else {
                throw TranscriptionError.binaryNotFound(binaryPath)
            }
            let weights = Self.expandingTilde(weightsPath)
            guard fm.fileExists(atPath: weights) else {
                throw TranscriptionError.weightsNotFound(weights)
            }

            let staged = try Self.stage(audio, in: scratchDirectory)
            defer { staged.cleanUp() }

            let scratch = scratchDirectory
                .appending(path: "aikit-whisper-\(UUID().uuidString)", directoryHint: .isDirectory)
            do {
                try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            } catch {
                throw TranscriptionError.audioNotStageable(error.localizedDescription)
            }
            defer { fm.discardLeftover(at: scratch) }

            let outputStem = scratch.appending(path: "transcript").path
            let arguments = Self.arguments(
                binaryPath: binaryPath,
                weights: weights,
                language: language,
                audioPath: staged.path,
                outputStem: outputStem
            )

            let result: ShellCommandResult
            do {
                result = try await executor.run(
                    arguments, cwd: nil, env: nil, timeout: timeout, stdin: nil
                )
            } catch ShellError.timeout(_, let limit) {
                throw TranscriptionError.timedOut(limit: limit)
            } catch ShellError.launchFailed(_, let underlying) {
                throw TranscriptionError.launchFailed(underlying)
            } catch {
                throw TranscriptionError.launchFailed(String(describing: error))
            }

            guard result.exitCode == 0 else {
                let stderr = result.stderrString
                logger.error(
                    "whisper-cli non-zero exit",
                    metadata: [
                        "provider": "\(id)",
                        "exit_code": "\(result.exitCode)",
                        "stderr_preview": "\(String(stderr.prefix(200)))",
                    ]
                )
                throw TranscriptionError.nonZeroExit(exitCode: result.exitCode, stderr: stderr)
            }

            guard let transcript = try Self.transcript(at: outputStem + ".txt", orStdout: result.stdoutString) else {
                logger.warning(
                    "whisper-cli produced no transcript",
                    metadata: ["provider": "\(id)", "audio": "\(staged.path)"]
                )
                throw TranscriptionError.emptyTranscript(staged.path)
            }

            let elapsed = start.duration(to: .now)
            let latencyMs = elapsed.wholeMilliseconds

            return AIResponse(
                content: transcript,
                model: URL(fileURLWithPath: weights).lastPathComponent,
                tokensUsed: TokenUsage(prompt: nil, completion: nil),
                latencyMs: latencyMs,
                providerID: id
            )
        }

        /// The argument list for one transcription.
        static func arguments(
            binaryPath: String,
            weights: String,
            language: String,
            audioPath: String,
            outputStem: String
        ) -> [String] {
            [
                binaryPath,
                "--model", weights,
                "--language", language,
                "--output-txt",
                "--output-file", outputStem,
                "--no-prints",
                "--file", audioPath,
            ]
        }

        /// The transcript, preferring the `.txt` the binary wrote and falling back to stdout. `nil` when neither
        /// carries a word, which the caller turns into ``TranscriptionError/emptyTranscript(_:)``; an unreadable file throws.
        static func transcript(at path: String, orStdout stdout: String) throws -> String? {
            do {
                let text = try String(contentsOfFile: path, encoding: .utf8)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            } catch where FileManager.isAbsence(error) {}
            let trimmedStdout = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedStdout.isEmpty ? nil : trimmedStdout
        }

        /// An audio file on disk for the binary to read, plus whatever cleanup
        /// putting it there earned.
        struct StagedAudio {
            let path: String
            private let temporary: Bool

            init(path: String, temporary: Bool) {
                self.path = path
                self.temporary = temporary
            }

            /// Removes the file only when this provider is the one that wrote it.
            func cleanUp() {
                guard temporary else { return }
                FileManager.default.discardLeftover(at: URL(filePath: path))
            }
        }

        /// Resolves an `AIInput` to a readable local path.
        static func stage(_ audio: AIInput, in directory: URL) throws -> StagedAudio {
            switch audio.source {
            case .url(let url):
                guard url.isFileURL else {
                    throw TranscriptionError.audioNotReadable(
                        "\(url.absoluteString) is not a file URL; fetch it before transcribing"
                    )
                }
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw TranscriptionError.audioNotReadable("no file at \(url.path)")
                }
                return StagedAudio(path: url.path, temporary: false)

            case .data(let data):
                guard !data.isEmpty else {
                    throw TranscriptionError.audioNotReadable("the request carries 0 bytes of audio")
                }
                let name = "aikit-whisper-\(UUID().uuidString).\(Self.fileExtension(for: audio.mimeType))"
                let url = directory.appending(path: name)
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try data.write(to: url)
                } catch {
                    throw TranscriptionError.audioNotStageable(error.localizedDescription)
                }
                return StagedAudio(path: url.path, temporary: true)
            }
        }

        /// Container extension for a data-carried input, from its media type. whisper.cpp decodes via miniaudio and
        /// reads the container, so this only has to be honest, not exhaustive.
        static func fileExtension(for mimeType: String?) -> String {
            switch mimeType?.lowercased() {
            case "audio/wav", "audio/x-wav", "audio/wave": "wav"
            case "audio/mpeg", "audio/mp3": "mp3"
            case "audio/mp4", "audio/m4a", "audio/x-m4a": "m4a"
            case "audio/flac", "audio/x-flac": "flac"
            case "audio/ogg", "audio/opus": "ogg"
            default: "wav"
            }
        }

        /// The executables this provider can run, newest name first.
        static let executables: [HostExecutable] = CLIProviderFamily.whisperCLI.executables

        /// Binary names whisper.cpp has shipped under, newest first.
        static var binaryNames: [String] { executables.map(\.fileName) }

        /// Weights in descending preference.
        static let weightsPreference = [
            "ggml-large-v3-turbo.bin",
            "ggml-large-v3.bin",
            "ggml-large.bin",
            "ggml-medium.bin",
            "ggml-small.bin",
            "ggml-base.bin",
            "ggml-base.en.bin",
        ]

        /// Where whisper.cpp keeps its weights once installed.
        static var defaultWeightsDirectories: [URL] {
            let home = FileManager.default.homeDirectoryForCurrentUser
            return [
                home
                    .appending(path: ".local")
                    .appending(path: "share")
                    .appending(path: "whisper-cpp")
                    .appending(path: "models", directoryHint: .isDirectory),
                home
                    .appending(path: ".aikit")
                    .appending(path: "whisper-models", directoryHint: .isDirectory),
            ]
        }

        /// The first `whisper-cli` on `searchPaths`, or `nil` when whisper.cpp is not installed.
        static func resolveBinary(
            searchPaths: [String] = Self.pathEntries()
        ) -> String? {
            HostExecutable.resolve(
                executables,
                in: searchPaths.map { URL(fileURLWithPath: $0) }
            )
        }

        /// The most preferred weights present in `directories`, or `nil`.
        static func resolveWeights(
            in directories: [URL] = Self.defaultWeightsDirectories,
            preferring preference: [String] = Self.weightsPreference
        ) -> String? {
            for directory in directories {
                for name in preference {
                    let candidate = directory.appending(path: name).path
                    if FileManager.default.fileExists(atPath: candidate) { return candidate }
                }
            }
            return nil
        }

        /// `PATH` as directories, read and split by ShellKit's ``PlatformPaths``.
        static func pathEntries(_ path: String? = PlatformPaths.searchPath()) -> [String] {
            (path ?? "")
                .split(separator: PlatformPaths.searchPathSeparator)
                .map { URL(fileURLWithPath: String($0)).path }
        }

        private static func expandingTilde(_ path: String) -> String {
            path == "~" || path.hasPrefix("~/")
                ? URL.homeDirectory.appending(path: String(path.dropFirst(2))).path
                : path
        }
    }

#endif
