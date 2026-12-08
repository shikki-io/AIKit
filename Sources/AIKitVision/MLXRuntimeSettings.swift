import Foundation

/// What decides whether the MLX runtime may be used: read from an environment once, or set by the host.
public struct MLXRuntimeSettings: Sendable, Equatable {

    /// The environment variables this value is read from.
    public enum EnvironmentKey: String, CaseIterable, Sendable {
        case forceDisable = "AIKIT_MLX_FORCE_DISABLE"
        case optIn = "AIKIT_MLX_TESTS"
        case metallibPath = "AIKIT_MLX_METALLIB_PATH"
        case xcTestConfiguration = "XCTestConfigurationFilePath"
        case xcTestSession = "XCTestSessionIdentifier"
        case swiftPMTestRunner = "SWIFTPM_TEST_RUNNER"
    }

    public var isForceDisabled: Bool
    public var isOptedIn: Bool
    public var metallibPath: String?
    public var runsUnderTestHost: Bool

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        func value(_ key: EnvironmentKey) -> String? { environment[key.rawValue] }
        isForceDisabled = value(.forceDisable) == "1"
        isOptedIn = value(.optIn) == "1"
        metallibPath = value(.metallibPath)
        runsUnderTestHost = [EnvironmentKey.xcTestConfiguration, .xcTestSession, .swiftPMTestRunner]
            .contains { value($0) != nil }
    }
}
