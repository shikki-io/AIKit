import Foundation

// MARK: - ModelAliasMap

/// Value-type registry that maps short human names to canonical model ids.
///
/// Used by CLI-subprocess providers so a config can expose the friendly names
/// an operator declared while the concrete `--model` flag receives the full
/// canonical id. The pairs come from data: either a settings row or an
/// ``AIModelRegistry`` built from the operator's declarations.
///
/// Resolution is deliberately **single-hop**: the right-hand side of an
/// entry is treated as the canonical value even if it happens to appear
/// as another alias key. This keeps resolution deterministic (no cycle
/// detection needed) and matches how operators actually reason about
/// their model list.
struct ModelAliasMap: Sendable, Equatable {
    private let aliases: [String: String]

    /// The pairs this map holds, for a caller that has to write them back into
    /// a settings row (``AICLISubprocessOptions``).
    var mapping: [String: String] { aliases }

    /// Create a map from the given `alias → canonical` pairs.
    /// An empty map is a valid passthrough (every input resolves to itself).
    init(_ aliases: [String: String]) {
        self.aliases = aliases
    }

    /// Create a map from every alias a registry declares, resolved to its canonical id.
    ///
    /// The registry has already refused an alias pointing at an undeclared model, so a
    /// failure here means the registry changed under the caller and is raised, not dropped.
    init(registry: AIModelRegistry) throws(AIModelRegistryError) {
        var resolved: [String: String] = [:]
        for alias in registry.aliasNames {
            resolved[alias] = try registry.resolve(alias).id
        }
        self.aliases = resolved
    }

    /// Resolve `name` through the map.
    /// - Returns: the canonical model id when `name` matches an alias key;
    ///            otherwise `name` itself (passthrough).
    func resolve(_ name: String) -> String {
        aliases[name] ?? name
    }
}
