import Foundation

/// Which of a declared chain's providers can actually answer, in the order they were declared, and
/// why the others were left out.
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
    static func holds(_ installed: [String], model: String) -> Bool {
        func canonical(_ name: String) -> String {
            let lower = name.lowercased()
            return lower.hasSuffix(":latest") ? String(lower.dropLast(7)) : lower
        }
        let wanted = canonical(model)
        return installed.contains { canonical($0) == wanted }
    }
}

/// A provider that can say which models its host holds; `nil` means the question
/// does not apply — a CLI tool, an on-device engine — and a `nil` host is USABLE.
public protocol AIModelInventory: Sendable {
    /// - Parameter timeout: a SHORT bound — this is a liveness question, and a
    ///   generation timeout here turns one unreachable host into a hung caller.
    func installedModels(timeout: TimeInterval) async throws -> [String]?
}

extension ProviderRouter {
    /// The declared chain, filtered to what can answer, preference order kept.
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
                usable.append(provider.id)
                continue
            }
            do {
                guard let installed = try await inventory.installedModels(timeout: probeTimeout) else {
                    usable.append(provider.id)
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
