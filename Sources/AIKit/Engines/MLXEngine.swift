#if os(macOS)
    import CoreKit
    import Foundation
    import NetKit

    /// Runtime engine for Apple MLX models. Supports LLM (GGUF/MLX), video generation (mlx-video), and audio
    /// (mlx-audio). Uses shell-out to Python mlx packages initially, with path to Swift-native via MLX Swift bindings.
    final class MLXEngine: RuntimeEngine, Sendable {
        let id = "mlx"
        let displayName = "Apple MLX"
        let supportedFormats: [ModelFormat] = [.mlx, .gguf]

        /// Path to Python binary. Auto-detected or user-configured.
        private let pythonPath: String
        private let scratchDirectory: URL
        /// Where `mlx_lm.server` listens, as settings say.
        private let serverAddress: AIServerAddress
        /// Python module for video generation.
        private let mlxVideoModule: String
        /// Currently loaded model identifiers.
        private let loaded = LockedState<[ModelIdentifier]>([])

        /// - Parameters:
        init(serverAddress: AIServerAddress, scratchDirectory: URL, pythonPath: String? = nil) {
            self.serverAddress = serverAddress
            self.scratchDirectory = scratchDirectory
            if let path = pythonPath {
                self.pythonPath = path
            } else if ShellRunner.commandExists("python3") {
                self.pythonPath = MLXHostPath.env
            } else {
                self.pythonPath = MLXHostPath.python3
            }
            self.mlxVideoModule = "mlx_video"
        }

        var isAvailable: Bool {
            #if arch(arm64)
                return true
            #else
                return false
            #endif
        }

        /// Detect installed MLX models/capabilities.
        func detectCapabilities() -> AICapabilities {
            var caps: AICapabilities = []

            if ShellRunner.commandExists("python3") {
                caps.insert(.videoGeneration)
            }

            #if arch(arm64)
                if ShellRunner.commandExists("python3") {
                    caps.insert(.synthesis)
                    caps.insert(.textGeneration)
                }
            #endif

            return caps
        }

        func loadModel(_ descriptor: ModelDescriptor) async throws -> any AIProvider {
            guard isAvailable else {
                throw AIKitError.engineUnavailable("MLX requires macOS on Apple Silicon")
            }

            let provider: any AIProvider

            if descriptor.capabilities.contains(.videoGeneration) || descriptor.domain == .video {
                provider = MLXVideoProvider(
                    id: "\(id)/\(descriptor.id.modelId)",
                    displayName: "\(displayName) — \(descriptor.name)",
                    pythonPath: pythonPath,
                    modelName: descriptor.id.modelId,
                    scratchDirectory: scratchDirectory
                )
            } else if descriptor.domain == .llm
                || descriptor.capabilities.contains(.textGeneration)
                || descriptor.capabilities.contains(.synthesis) {
                let llmCaps: AICapabilities = [.textGeneration, .synthesis]
                provider = try HTTPAIProvider(
                    entry: AIProviderEntry(
                        id: "\(id)/\(descriptor.id.modelId)",
                        family: .openAIChat,
                        address: serverAddress,
                        model: descriptor.huggingFaceId ?? descriptor.id.modelId
                    ),
                    displayName: "\(displayName) — \(descriptor.name)",
                    capabilities: llmCaps
                )
            } else {
                throw AIKitError.engineUnavailable(
                    "MLXEngine: unsupported domain '\(descriptor.domain)'. Supported: video, llm."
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
    }

#else

    import CoreKit

    import Foundation

    /// Linux stub — MLX is not available outside Apple platforms.
    final class MLXEngine: RuntimeEngine, Sendable {
        let id = "mlx"
        let displayName = "Apple MLX"
        let supportedFormats: [ModelFormat] = [.mlx, .gguf]

        init(serverAddress: AIServerAddress, scratchDirectory: URL, pythonPath: String? = nil) {}

        var isAvailable: Bool { false }

        func loadModel(_ descriptor: ModelDescriptor) async throws -> any AIProvider {
            throw AIKitError.engineUnavailable("MLX is only available on macOS with Apple Silicon")
        }

        func unloadModel(_ id: ModelIdentifier) async throws {
            throw AIKitError.engineUnavailable("MLX is only available on macOS with Apple Silicon")
        }

        func loadedModels() -> [ModelIdentifier] { [] }
    }

#endif

/// The host executables this engine starts.
private enum MLXHostPath {
    static let env = RoutePath.absolute("usr", "bin", "env")
    static let python3 = RoutePath.absolute("usr", "bin", "python3")
}
