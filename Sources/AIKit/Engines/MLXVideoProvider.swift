#if os(macOS)
    import Foundation

    /// Why a video generation did not start, or did not finish.
    enum MLXVideoError: Error, LocalizedError, Equatable {

        /// ``DeviceCapability`` refused the preset.
        case presetRefused(VideoPresetRefusal, preset: MLXVideoPreset)

        /// The request carried no user message to generate from.
        case noPrompt

        /// `mlx-video` exited non-zero.
        case nonZeroExit(exitCode: Int32, stderr: String)

        var errorDescription: String? {
            switch self {
            case .presetRefused(let refusal, let preset):
                switch refusal {
                case .unsupportedPlatform(let platform):
                    "\(preset.displayName) cannot be generated on \(platform.rawValue): "
                        + "there is no MLX video runtime on this host"
                case .throughput(let required, let ceiling, let deviceClass):
                    "\(preset.displayName) needs \(required) pixels/s; "
                        + "\(deviceClass.rawValue) is budgeted \(ceiling) pixels/s"
                }
            case .noPrompt:
                "No user message found for video generation prompt"
            case .nonZeroExit(let exitCode, let stderr):
                "mlx-video failed (exit \(exitCode)): \(stderr)"
            }
        }
    }

    /// Generates video through the mlx-video CLI; the response content is the output file path.
    /// Unproven and not wired: no caller constructs it and it has never run on real weights.
    struct MLXVideoProvider: AIProvider, Sendable {
        let id: String
        let displayName: String
        let capabilities: AICapabilities = [.videoGeneration, .vision, .streamingOutput]

        private let pythonPath: String

        private let scratchDirectory: URL
        private let modelName: String
        private let defaultOptions: VideoGenerationOptions

        /// The hardware this provider refuses against.
        private let device: DeviceCapability

        init(
            id: String,
            displayName: String,
            pythonPath: String,
            modelName: String,
            scratchDirectory: URL,
            defaultOptions: VideoGenerationOptions = .default,
            device: DeviceCapability = .current()
        ) {
            self.id = id
            self.displayName = displayName
            self.pythonPath = pythonPath
            self.modelName = modelName
            self.scratchDirectory = scratchDirectory
            self.defaultOptions = defaultOptions
            self.device = device
        }

        var status: AIProviderStatus {
            get async {
                ShellRunner.commandExists(pythonPath) ? .ready : .unavailable
            }
        }

        /// What both `complete` and `stream` need before launching anything: a prompt, a device verdict, and the
        /// argument list.
        private func prepare() throws -> (arguments: [String], outputPath: String) {
            let options = defaultOptions

            if let preset = options.preset, let refusal = device.refusal(for: preset) {
                throw MLXVideoError.presetRefused(refusal, preset: preset)
            }

            if options.outputPath == nil {
                try FileManager.default.createDirectory(at: scratchDirectory, withIntermediateDirectories: true)
            }
            let outputPath =
                options.outputPath ?? scratchDirectory.appending(path: "aikit_video_\(UUID().uuidString).mp4").path

            var arguments = [
                "-m", "mlx_video",
                "--model", modelName,
                "--width", String(options.width),
                "--height", String(options.height),
                "--num-frames", String(options.numFrames),
                "--fps", String(options.fps),
                "--num-inference-steps", String(options.numInferenceSteps),
                "--guidance-scale", String(options.guidanceScale),
                "--output", outputPath,
            ]

            if let seed = options.seed {
                arguments += ["--seed", String(seed)]
            }

            if let inputImage = options.inputImagePath {
                arguments += ["--input-image", inputImage]
            }

            return (arguments, outputPath)
        }

        /// The prompt, and the argument list carrying it.
        private func prepare(for request: AIRequest) throws -> (arguments: [String], outputPath: String) {
            guard let prompt = request.messages.first(where: { $0.role == .user })?.content else {
                throw MLXVideoError.noPrompt
            }
            var prepared = try prepare()
            prepared.arguments += ["--prompt", prompt]
            return prepared
        }

        /// Generate video from prompt. Returns file path in response content.
        func complete(request: AIRequest) async throws -> AIResponse {
            let startTime = ContinuousClock.now
            let (arguments, outputPath) = try prepare(for: request)

            let result = try await ShellRunner.run(pythonPath, arguments: arguments)

            guard result.exitCode == 0 else {
                throw MLXVideoError.nonZeroExit(exitCode: result.exitCode, stderr: result.stderr)
            }

            let elapsed = startTime.duration(to: .now)
            let latencyMs = elapsed.wholeMilliseconds

            return AIResponse(
                content: outputPath,
                model: modelName,
                tokensUsed: TokenUsage(prompt: nil, completion: nil),
                latencyMs: latencyMs,
                providerID: id,
                outputs: [AIOutput(kind: .video, url: URL(fileURLWithPath: outputPath))]
            )
        }

        /// Stream progress during video generation.
        func stream(request: AIRequest) async throws -> AsyncThrowingStream<AIChunk, Error> {
            let (arguments, outputPath) = try prepare(for: request)
            let pythonCmd = pythonPath

            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        let result = try await ShellRunner.stream(
                            pythonCmd,
                            arguments: arguments
                        ) { line in
                            continuation.yield(AIChunk(delta: line + "\n"))
                        }

                        if result.exitCode == 0 {
                            continuation.yield(AIChunk(delta: outputPath, isComplete: true))
                            continuation.finish()
                        } else {
                            continuation.finish(
                                throwing: MLXVideoError.nonZeroExit(
                                    exitCode: result.exitCode,
                                    stderr: result.stderr
                                )
                            )
                        }
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    /// Video generation specific request options.
    struct VideoGenerationOptions: Sendable, Codable, Equatable {
        var width: Int
        var height: Int
        var numFrames: Int
        var fps: Int
        var numInferenceSteps: Int
        var guidanceScale: Double
        var seed: Int?
        var outputPath: String?
        /// For I2V (image-to-video): input image path.
        var inputImagePath: String?

        /// The grid preset these options came from, when they came from one.
        var preset: MLXVideoPreset?

        init(
            width: Int = 480,
            height: Int = 320,
            numFrames: Int = 49,
            fps: Int = 24,
            numInferenceSteps: Int = 30,
            guidanceScale: Double = 5.0,
            seed: Int? = nil,
            outputPath: String? = nil,
            inputImagePath: String? = nil,
            preset: MLXVideoPreset? = nil
        ) {
            self.width = width
            self.height = height
            self.numFrames = numFrames
            self.fps = fps
            self.numInferenceSteps = numInferenceSteps
            self.guidanceScale = guidanceScale
            self.seed = seed
            self.outputPath = outputPath
            self.inputImagePath = inputImagePath
            self.preset = preset
        }

        /// Options for a grid preset, for `seconds` of video.
        init(
            preset: MLXVideoPreset,
            seconds: Double = 2.0,
            numInferenceSteps: Int = 30,
            guidanceScale: Double = 5.0,
            seed: Int? = nil,
            outputPath: String? = nil,
            inputImagePath: String? = nil
        ) {
            self.init(
                width: preset.resolution.width,
                height: preset.resolution.height,
                numFrames: preset.numFrames(seconds: seconds),
                fps: preset.frameRate.framesPerSecond,
                numInferenceSteps: numInferenceSteps,
                guidanceScale: guidanceScale,
                seed: seed,
                outputPath: outputPath,
                inputImagePath: inputImagePath,
                preset: preset
            )
        }

        /// Default: 480x320, 49 frames (~2s at 24fps), 30 inference steps.
        static let `default` = VideoGenerationOptions()

        /// HD 720p: 1280x720, 97 frames (~4s at 24fps), 50 inference steps.
        static let hd720p = VideoGenerationOptions(
            width: 1280,
            height: 720,
            numFrames: 97,
            fps: 24,
            numInferenceSteps: 50,
            guidanceScale: 5.0,
            preset: MLXVideoPreset(resolution: .hd720, frameRate: .fps24)
        )
    }

#endif
