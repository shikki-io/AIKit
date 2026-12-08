import CoreKit

/// The environment variables the vision MLX runtime reads; the one place they are spelled.
public enum MLXRuntimeEnvKey: String, EnvironmentKey {
    case forceDisable = "AIKIT_MLX_FORCE_DISABLE"
    case optIn = "AIKIT_MLX_TESTS"
    case metallibPath = "AIKIT_MLX_METALLIB_PATH"
    case xcTestConfiguration = "XCTestConfigurationFilePath"
    case xcTestSession = "XCTestSessionIdentifier"
    case swiftPMTestRunner = "SWIFTPM_TEST_RUNNER"
}
