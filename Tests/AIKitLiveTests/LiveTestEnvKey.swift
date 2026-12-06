import CoreKit

/// Every environment variable the opt-in live tests read: what only the machine running them can say.
enum LiveTestEnvKey: String, EnvironmentKey {
    case mlxServerBaseURL = "MLX_LM_BASE_URL"
    case voiceWAV = "AIKIT_VOICE_WAV"
    case whisperCLI = "AIKIT_WHISPER_CLI"
    case whisperModel = "AIKIT_WHISPER_MODEL"
    case voiceExpected = "AIKIT_VOICE_EXPECTED"
}
