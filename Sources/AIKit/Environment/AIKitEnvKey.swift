import CoreKit

/// Every environment variable AIKit reads, live tests included; the one place they are spelled.
public enum AIKitEnvKey: String, EnvironmentKey {
    case mlxServerBaseURL = "MLX_LM_BASE_URL"
    case voiceWAV = "AIKIT_VOICE_WAV"
    case whisperCLI = "AIKIT_WHISPER_CLI"
    case whisperModel = "AIKIT_WHISPER_MODEL"
    case voiceExpected = "AIKIT_VOICE_EXPECTED"
    case mlxForceDisable = "AIKIT_MLX_FORCE_DISABLE"
    case mlxTests = "AIKIT_MLX_TESTS"
    case mlxMetallibPath = "AIKIT_MLX_METALLIB_PATH"
    case xcTestConfiguration = "XCTestConfigurationFilePath"
    case xcTestSession = "XCTestSessionIdentifier"
    case swiftPMTestRunner = "SWIFTPM_TEST_RUNNER"
}
