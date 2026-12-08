#if canImport(CoreML)
    import AVFoundation
    import CoreKit
    import CoreML
    import Foundation

    /// Owns one loaded `MLModel` and runs every prediction on its own queue, off the cooperative pool.
    actor CoreMLModelRunner {
        private let model: MLModel
        private let queue = DispatchSerialQueue(label: "aikit.coreml.model")

        nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

        init(model: sending MLModel) {
            self.model = model
        }

        func withModel<Output: Sendable>(_ body: @Sendable (MLModel) throws -> Output) rethrows -> Output {
            try body(model)
        }
    }

    /// Runtime engine for CoreML compiled models (.mlmodel/.mlpackage). Best for vision tasks on Neural Engine (ANE):
    /// OCR, layout detection, inpainting.
    final class CoreMLEngine: RuntimeEngine, Sendable {
        let id = "coreml"
        let displayName = "Apple CoreML"
        let supportedFormats: [ModelFormat] = [.coreml]

        /// Directory containing .mlmodelc files.
        let modelsDirectory: URL
        private let scratchDirectory: URL

        /// Currently loaded model identifiers.
        private let loaded = LockedState<[ModelIdentifier]>([])

        /// - Parameter modelsDirectory: Where compiled models live. Injected, never
        init(modelsDirectory: URL, scratchDirectory: URL) {
            self.scratchDirectory = scratchDirectory
            self.modelsDirectory = modelsDirectory
        }

        var isAvailable: Bool {
            true
        }

        func loadModel(_ descriptor: ModelDescriptor) async throws -> any AIProvider {
            let model = try await compiledModel(for: descriptor)

            let provider: any AIProvider
            if Self.isVoice(descriptor) {
                provider = CoreMLWhisperProvider(
                    id: "\(id)/\(descriptor.id.modelId)",
                    displayName: "\(displayName) — \(descriptor.name)",
                    capabilities: descriptor.capabilities.union(.voiceToText),
                    modelName: descriptor.id.modelId,
                    model: model,
                    scratchDirectory: scratchDirectory
                )
            } else {
                provider = CoreMLProvider(
                    id: "\(id)/\(descriptor.id.modelId)",
                    displayName: "\(displayName) — \(descriptor.name)",
                    capabilities: descriptor.capabilities,
                    model: model
                )
            }

            loaded.withLock { if !$0.contains(descriptor.id) { $0.append(descriptor.id) } }

            return provider
        }

        func unloadModel(_ id: ModelIdentifier) async throws {
            loaded.withLock { $0.removeAll { $0 == id } }
        }

        func loadedModels() -> [ModelIdentifier] {
            loaded.withLock { $0 }
        }

        /// Whether a descriptor asks for transcription.
        static func isVoice(_ descriptor: ModelDescriptor) -> Bool {
            descriptor.domain == .voice || descriptor.capabilities.contains(.voiceToText)
        }

        /// Resolves the descriptor to a compiled model on disk and loads it.
        private func compiledModel(for descriptor: ModelDescriptor) async throws -> MLModel {
            let modelURL: URL
            if let localPath = descriptor.localPath {
                modelURL = localPath
            } else {
                modelURL = modelsDirectory.appending(path: "\(descriptor.id.modelId).mlmodelc")
            }

            guard FileManager.default.fileExists(atPath: modelURL.path) else {
                throw AIKitError.modelNotFound(descriptor.id)
            }

            let compiledURL: URL
            if modelURL.pathExtension == "mlmodelc" {
                compiledURL = modelURL
            } else {
                compiledURL = try await MLModel.compileModel(at: modelURL)
            }

            let config = MLModelConfiguration()
            config.computeUnits = .all
            return try MLModel(contentsOf: compiledURL, configuration: config)
        }

        /// Core ML Whisper packages in descending preference.
        static let voiceWeightsPreference = [
            "whisper-small.mlmodelc",
            "whisper-small.mlpackage",
            "whisper-base.mlmodelc",
            "whisper-base.mlpackage",
        ]

        /// Ids of the compiled models installed in ``modelsDirectory``: each `<id>.mlmodelc` bundle's name minus the
        /// extension, sorted. Empty when the directory is missing; throws when it is there and cannot be read.
        func availableModelIDs() throws -> [String] {
            try FileManager.default.contentsIfPresent(of: modelsDirectory)
                .filter { $0.pathExtension == "mlmodelc" }
                .map { $0.deletingPathExtension().lastPathComponent }
                .sorted()
        }

        /// The most preferred voice weights present in ``modelsDirectory``, or `nil` when none are installed.
        func resolveVoiceWeights(
            preferring preference: [String] = CoreMLEngine.voiceWeightsPreference
        ) -> URL? {
            for name in preference {
                let candidate = modelsDirectory.appending(path: name)
                if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            }
            return nil
        }
    }

    /// AIProvider that wraps a loaded CoreML model for inference.
    struct CoreMLProvider: AIProvider, Sendable {
        let id: String
        let displayName: String
        let capabilities: AICapabilities

        private let runner: CoreMLModelRunner

        init(id: String, displayName: String, capabilities: AICapabilities, model: sending MLModel) {
            self.id = id
            self.displayName = displayName
            self.capabilities = capabilities
            self.runner = CoreMLModelRunner(model: model)
        }

        var status: AIProviderStatus {
            get async { .ready }
        }

        func complete(request: AIRequest) async throws -> AIResponse {
            try request.rejectUnservableAudio(by: capabilities)

            let startTime = ContinuousClock.now

            guard let prompt = request.messages.first(where: { $0.role == .user })?.content else {
                throw AIKitError.requestFailed("No user message found for CoreML inference")
            }

            let resultText = try await runner.withModel { model in
                let input = try MLDictionaryFeatureProvider(dictionary: ["text": prompt])
                let output = try model.prediction(from: input)
                return output.featureNames.lazy.compactMap { output.featureValue(for: $0)?.stringValue }.first ?? ""
            }

            let elapsed = startTime.duration(to: .now)
            let latencyMs = elapsed.wholeMilliseconds

            return AIResponse(
                content: resultText,
                model: id,
                tokensUsed: TokenUsage(prompt: nil, completion: nil),
                latencyMs: latencyMs,
                providerID: id
            )
        }
    }

    /// Transcribes the audio an `AIRequest` carries through a Core ML model.
    struct CoreMLWhisperProvider: AIProvider, Sendable {
        let id: String
        let displayName: String
        let capabilities: AICapabilities

        /// Sample rate every Whisper variant is trained on.
        static let sampleRate: Double = 16_000

        private let modelName: String
        private let runner: CoreMLModelRunner
        private let scratchDirectory: URL

        init(
            id: String,
            displayName: String,
            capabilities: AICapabilities,
            modelName: String,
            model: sending MLModel,
            scratchDirectory: URL
        ) {
            self.id = id
            self.displayName = displayName
            self.capabilities = capabilities
            self.modelName = modelName
            self.runner = CoreMLModelRunner(model: model)
            self.scratchDirectory = scratchDirectory
        }

        var status: AIProviderStatus {
            get async { .ready }
        }

        func complete(request: AIRequest) async throws -> AIResponse {
            let audio = try request.audioInput(servedBy: capabilities)
            let startTime = ContinuousClock.now

            let url = try Self.fileURL(for: audio, stagingIn: scratchDirectory)
            let (found, outputNames) = try await runner.withModel { model in
                let input = try Self.featureProvider(
                    for: model.modelDescription.inputDescriptionsByName,
                    audioURL: url
                )
                let output = try model.prediction(from: input)
                return (Self.transcript(in: output), output.featureNames.sorted())
            }

            guard let transcript = found else {
                throw AIKitError.requestFailed(
                    "\(modelName) produced no transcript for \(url.lastPathComponent). "
                        + "Outputs: [\(outputNames.joined(separator: ", "))]"
                )
            }

            let elapsed = startTime.duration(to: .now)
            let latencyMs = elapsed.wholeMilliseconds

            return AIResponse(
                content: transcript,
                model: modelName,
                tokensUsed: TokenUsage(prompt: nil, completion: nil),
                latencyMs: latencyMs,
                providerID: id
            )
        }

        /// The audio input as a readable local file.
        static func fileURL(for audio: AIInput, stagingIn directory: URL) throws -> URL {
            switch audio.source {
            case .url(let url):
                guard url.isFileURL else {
                    throw AIKitError.requestFailed(
                        "\(url.absoluteString) is not a file URL; fetch it before transcribing"
                    )
                }
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw AIKitError.requestFailed("No audio file at \(url.path)")
                }
                return url

            case .data(let data):
                guard !data.isEmpty else {
                    throw AIKitError.requestFailed("The request carries 0 bytes of audio")
                }
                let url = directory.appending(path: "aikit-coreml-voice-\(UUID().uuidString).wav")
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try data.write(to: url)
                } catch {
                    throw AIKitError.requestFailed(
                        "Could not stage the request's audio: \(error.localizedDescription)"
                    )
                }
                return url
            }
        }

        /// Decodes an audio file to mono `Float` samples at 16 kHz.
        static func samples(at url: URL) throws -> [Float] {
            let buffer = try decode(url)

            if buffer.format.sampleRate == sampleRate,
                buffer.format.channelCount == 1,
                buffer.format.commonFormat == .pcmFormatFloat32,
                let channel = buffer.floatChannelData {
                return Array(UnsafeBufferPointer(start: channel[0], count: Int(buffer.frameLength)))
            }

            return try resample(buffer, named: url.lastPathComponent)
        }

        /// Reads the whole file into a buffer in its own format.
        private static func decode(_ url: URL) throws -> AVAudioPCMBuffer {
            let file: AVAudioFile
            do {
                file = try AVAudioFile(forReading: url)
            } catch {
                throw AIKitError.requestFailed(
                    "Could not read \(url.lastPathComponent) as audio: \(error.localizedDescription)"
                )
            }

            let frameCount = AVAudioFrameCount(file.length)
            guard frameCount > 0 else {
                throw AIKitError.requestFailed("\(url.lastPathComponent) carries no audio frames")
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount)
            else {
                throw AIKitError.requestFailed("Could not allocate a read buffer for \(url.lastPathComponent)")
            }
            do {
                try file.read(into: buffer)
            } catch {
                throw AIKitError.requestFailed(
                    "Could not decode \(url.lastPathComponent): \(error.localizedDescription)"
                )
            }
            return buffer
        }

        /// Converts a buffer of any rate or channel count to 16 kHz mono.
        private static func resample(_ buffer: AVAudioPCMBuffer, named name: String) throws -> [Float] {
            guard
                let target = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: sampleRate,
                    channels: 1,
                    interleaved: false
                )
            else {
                throw AIKitError.requestFailed("Could not build the 16 kHz mono format Whisper needs")
            }

            let source = buffer.format
            guard let converter = AVAudioConverter(from: source, to: target) else {
                throw AIKitError.requestFailed(
                    "No conversion from \(Int(source.sampleRate)) Hz / "
                        + "\(source.channelCount)ch to 16 kHz mono"
                )
            }

            let ratio = sampleRate / source.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
                throw AIKitError.requestFailed("Could not allocate a 16 kHz buffer for \(name)")
            }

            var supplied = false
            var conversionError: NSError?
            converter.convert(to: converted, error: &conversionError) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            if let conversionError {
                throw AIKitError.requestFailed(
                    "Could not resample \(name): \(conversionError.localizedDescription)"
                )
            }
            guard let channel = converted.floatChannelData else {
                throw AIKitError.requestFailed("Resampling \(name) produced no samples")
            }
            return Array(UnsafeBufferPointer(start: channel[0], count: Int(converted.frameLength)))
        }

        /// Builds the feature provider for whatever the loaded package declares.
        static func featureProvider(
            for inputs: [String: MLFeatureDescription],
            audioURL: URL
        ) throws -> MLDictionaryFeatureProvider {
            guard !inputs.isEmpty else {
                throw AIKitError.requestFailed("The loaded Core ML model declares no inputs")
            }

            var features: [String: MLFeatureValue] = [:]
            var decoded: [Float]?

            for (name, description) in inputs {
                switch description.type {
                case .string:
                    features[name] = MLFeatureValue(string: audioURL.path)

                case .multiArray:
                    guard let constraint = description.multiArrayConstraint,
                        let window = Self.sampleWindow(in: constraint.shape)
                    else {
                        throw Self.cannotFill(name, description)
                    }
                    let audio = try decoded ?? samples(at: audioURL)
                    decoded = audio
                    let array = try Self.multiArray(
                        from: audio,
                        window: window,
                        shape: constraint.shape,
                        dataType: constraint.dataType,
                        feature: name
                    )
                    features[name] = MLFeatureValue(multiArray: array)

                default:
                    throw Self.cannotFill(name, description)
                }
            }

            return try MLDictionaryFeatureProvider(dictionary: features)
        }

        /// The refusal for a feature an audio file cannot fill.
        private static func cannotFill(_ name: String, _ description: MLFeatureDescription) -> AIKitError {
            let wanted: String
            if let shape = description.multiArrayConstraint?.shape {
                wanted = "a \(shape.map(\.stringValue).joined(separator: "×")) multi-array"
            } else {
                wanted = "type \(description.type.rawValue)"
            }
            return AIKitError.requestFailed(
                "Core ML input '\(name)' wants \(wanted), which an audio file cannot fill. "
                    + "A mel-spectrogram stage has to run first, and chaining a multi-stage "
                    + "Whisper pipeline is outside this provider."
            )
        }

        /// The sample count a shape asks for, or `nil` when the shape is not a plain window of samples.
        static func sampleWindow(in shape: [NSNumber]) -> Int? {
            let squeezed = Array(shape.map(\.intValue).drop(while: { $0 == 1 }))
            guard squeezed.count == 1, let window = squeezed.first, window > 1 else { return nil }
            return window
        }

        /// Fits the decoded samples to the declared window: zero-padded when the audio is shorter, truncated when it is
        /// longer, which is how a fixed Whisper window is fed.
        static func multiArray(
            from samples: [Float],
            window: Int,
            shape: [NSNumber],
            dataType: MLMultiArrayDataType,
            feature: String
        ) throws -> MLMultiArray {
            switch dataType {
            case .float32, .float16, .double:
                break
            default:
                throw AIKitError.requestFailed(
                    "Core ML input '\(feature)' wants data type \(dataType.rawValue), "
                        + "which is not a float format audio samples can fill"
                )
            }

            let array = try MLMultiArray(shape: shape, dataType: dataType)
            let count = min(window, samples.count)
            for index in 0..<count {
                array[index] = NSNumber(value: samples[index])
            }
            if count < window {
                let silence = NSNumber(value: Float.zero)
                for index in count..<window { array[index] = silence }
            }
            return array
        }

        /// The first non-empty string output, or `nil` when the model said nothing — which the caller turns into a
        /// typed error rather than an empty transcript.
        static func transcript(in output: MLFeatureProvider) -> String? {
            for name in output.featureNames.sorted() {
                guard let value = output.featureValue(for: name), value.type == .string else { continue }
                let text = value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return text }
            }
            return nil
        }
    }

#else

    import CoreKit

    import Foundation

    /// Linux stub — CoreML is not available outside Apple platforms.
    final class CoreMLEngine: RuntimeEngine, Sendable {
        let id = "coreml"
        let displayName = "Apple CoreML"
        let supportedFormats: [ModelFormat] = [.coreml]

        init(modelsDirectory: URL, scratchDirectory: URL) {}

        var isAvailable: Bool { false }

        func loadModel(_ descriptor: ModelDescriptor) async throws -> any AIProvider {
            throw AIKitError.engineUnavailable("CoreML is only available on Apple platforms")
        }

        func unloadModel(_ id: ModelIdentifier) async throws {
            throw AIKitError.engineUnavailable("CoreML is only available on Apple platforms")
        }

        func loadedModels() -> [ModelIdentifier] { [] }

        func availableModelIDs() throws -> [String] { [] }
    }

#endif
