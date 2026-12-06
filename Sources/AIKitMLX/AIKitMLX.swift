import AIKit
import Foundation

/// What this optional target adds to AIKit: the `mlx-in-process` family.
public enum AIKitMLX {

    /// The family this target serves. One value, so a caller never spells the
    /// string.
    public static let family: AIProviderFamily = .mlxInProcess

    /// The same factory, able to build `mlx-in-process` rows.
    public static func register(
        into factory: AIProviderFactory,
        store: ModelStore? = nil,
        device: DeviceCapability = .current(),
        downloadPlanner: ModelDownloadPlanner = ModelDownloadPlanner(),
        downloadConsent: ModelDownloadConsent = .none
    ) -> AIProviderFactory {
        factory.registering(family) { entry, _ in
            let descriptor = descriptor(for: entry)
            guard device.canLoad(descriptor) else {
                throw AIKitError.engineUnavailable(
                    "'\(entry.id)' asks for \(entry.model) on device class "
                        + "\(device.deviceClass.rawValue) with \(device.availableRAMGB) GB free, "
                        + "and this device cannot load it"
                )
            }
            return MLXInProcessProvider(
                model: descriptor,
                device: device,
                id: entry.id,
                downloader: store.map {
                    MLXHubDownloader(
                        store: $0, planner: downloadPlanner, consent: downloadConsent)
                }
            )
        }
    }

    /// The model a settings row names.
    private static func descriptor(for entry: AIProviderEntry) -> ModelDescriptor {
        ModelDescriptor(
            id: ModelIdentifier(provider: "mlx", modelId: entry.model),
            name: entry.model,
            author: entry.model.split(separator: Character(RoutePath.separator)).first.map(String.init) ?? "unknown",
            description: "On-device MLX model \(entry.model), from settings row '\(entry.id)'",
            capabilities: [.textGeneration, .synthesis],
            format: .mlx,
            parameters: "unknown",
            sizeBytes: 0,
            architecture: "unknown",
            domain: .llm,
            huggingFaceId: entry.model
        )
    }
}
