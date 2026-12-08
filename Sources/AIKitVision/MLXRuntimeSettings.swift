import CoreKit

/// What decides whether the MLX runtime may be used: read from a typed environment once, or set by the host.
public struct MLXRuntimeSettings: Sendable, Equatable {
    public var isForceDisabled: Bool
    public var isOptedIn: Bool
    public var metallibPath: String?
    public var runsUnderTestHost: Bool

    public init(environment: TypedEnvironment = .current()) {
        isForceDisabled = environment.flag(MLXRuntimeEnvKey.forceDisable)
        isOptedIn = environment.flag(MLXRuntimeEnvKey.optIn)
        metallibPath = environment[MLXRuntimeEnvKey.metallibPath]
        runsUnderTestHost = [MLXRuntimeEnvKey.xcTestConfiguration, .xcTestSession, .swiftPMTestRunner]
            .contains { environment[$0] != nil }
    }
}
