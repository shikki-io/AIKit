import CoreKit

/// Environment overrides the provider profile store honours.
///
/// WHY typed and declared once: the raw name used to live in shikki's
/// `ShikkiEnvKey`, which AIKit cannot see. A misspelling reads as "unset" and
/// the store silently falls back to the configured base URL, so the override
/// would appear to be ignored with nothing to debug.
public enum ProviderProfileEnv: String, EnvironmentKey {
    case mlxBaseURL = "SHIKKI_MLX_BASE_URL"
}
