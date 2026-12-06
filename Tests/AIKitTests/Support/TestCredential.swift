/// Placeholder credentials for tests. None of them is, or looks like, a real key.
enum TestCredential: String {
    /// The credential a test hands an OpenAI-shaped provider.
    case openAI = "test-credential-openai"
    /// The credential a test hands an Anthropic-shaped provider.
    case anthropic = "test-credential-anthropic"
    /// A second, distinct credential, for tests that compare two.
    case other = "test-credential-other"
}
