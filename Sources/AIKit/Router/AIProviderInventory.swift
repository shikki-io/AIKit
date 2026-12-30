import Foundation

/// Which of a declared chain's providers can actually answer, in the order they
/// were declared, and why the others were left out.
///
/// A caller asks the facade this ONE question instead of keeping its own notion
/// of what is installed: AIKit is the entry point to every provider, so it is
/// also the thing that knows which of them are real right now.
public struct AIProviderInventory: Sendable, Equatable {

    /// A provider that was declared and cannot serve, with the reason in the
    /// words an operator can act on.
    public struct Skipped: Sendable, Equatable {
        public let providerID: String
        public let model: String
        public let reason: String

        public init(providerID: String, model: String, reason: String) {
            self.providerID = providerID
            self.model = model
            self.reason = reason
        }

        /// One line naming the provider, the model and why it was skipped.
        public var line: String { "\(providerID) model '\(model)' skipped: \(reason)" }
    }

    /// Provider ids that can serve, in the preference order they were given.
    public let usable: [String]
    public let skipped: [Skipped]

    public init(usable: [String], skipped: [Skipped]) {
        self.usable = usable
        self.skipped = skipped
    }
}

extension ProviderRouter {

    /// Whether `installed` holds `model`, with Ollama's implicit `:latest`.
    ///
    /// Ollama lists `llama3:latest` for a model pulled as `llama3`, and accepts
    /// either spelling, so an exact string compare skips a provider that can in
    /// fact serve. The tag is implicit ON EITHER SIDE and nowhere else: a
    /// different tag is a different model, and `llama3:70b-q4` is another
    /// quantisation rather than a near-enough match. The compare ignores case
    /// because hosts disagree about it; it never ignores a tag.
    static func holds(_ installed: [String], model: String) -> Bool {
        func canonical(_ name: String) -> String {
            let lower = name.lowercased()
            return lower.hasSuffix(":latest") ? String(lower.dropLast(7)) : lower
        }
        let wanted = canonical(model)
        return installed.contains { canonical($0) == wanted }
    }
}

/// A provider that can say which models its host holds.
///
/// `installedModels()` returns `nil` when the question does not apply — a CLI
/// tool, an on-device engine — and **`nil` means USABLE**. Treating "I cannot
/// enumerate" as "I have nothing" would skip every provider that has no model
/// list, which is the opposite of what the caller asked.
public protocol AIModelInventory: Sendable {
    /// - Parameter timeout: a SHORT bound. This is a liveness question, not a
    ///   generation call: inheriting a provider's request timeout (minutes, on a
    ///   budgeted path) turns one unreachable host into a hung caller.
    func installedModels(timeout: TimeInterval) async throws -> [String]?
}

extension ProviderRouter {

    /// The declared chain, filtered to what can answer, preference order kept.
    ///
    /// NOT built on `AIProvider.status`: `HTTPAIProvider` answers `.ready`
    /// unconditionally, without touching the network, so a filter over `status`
    /// would call every declared provider available — including one whose model
    /// is absent, which is the failure this call exists to prevent.
    ///
    /// A provider that cannot be reached AT ALL is skipped with the transport's
    /// own words. A provider that answers but lacks the declared model is
    /// skipped naming the model. A provider with no model list is kept.
    public func availableProviders(
        _ providers: [any AIProvider],
        models declaredModel: [String: String] = [:],
        probeTimeout: TimeInterval = 3,
        onSkip: @Sendable (String) -> Void = { _ in }
    ) async -> AIProviderInventory {
        var usable: [String] = []
        var skipped: [AIProviderInventory.Skipped] = []

        for provider in providers {
            let model = declaredModel[provider.id] ?? ""
            guard let inventory = provider as? any AIModelInventory else {
                usable.append(provider.id)          // cannot be asked ⇒ kept
                continue
            }
            do {
                guard let installed = try await inventory.installedModels(timeout: probeTimeout) else {
                    usable.append(provider.id)      // nil ⇒ not applicable ⇒ kept
                    continue
                }
                if model.isEmpty || Self.holds(installed, model: model) {
                    usable.append(provider.id)
                } else {
                    let reason = installed.isEmpty
                        ? "the host has no model installed"
                        : "the host has \(installed.count) model(s), not this one"
                    let entry = AIProviderInventory.Skipped(
                        providerID: provider.id, model: model, reason: reason)
                    skipped.append(entry)
                    onSkip(entry.line)
                }
            } catch {
                let entry = AIProviderInventory.Skipped(
                    providerID: provider.id, model: model,
                    reason: "not reachable: \(error.localizedDescription)")
                skipped.append(entry)
                onSkip(entry.line)
            }
        }

        return AIProviderInventory(usable: usable, skipped: skipped)
    }
}
