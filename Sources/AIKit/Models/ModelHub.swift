import CoreKit

/// The model hubs AIKit can fetch from. The raw value is the ``ModelIdentifier/provider`` key.
public enum ModelHub: String, Sendable, CaseIterable, Codable {
    case huggingFace = "huggingface"

    /// Where this hub's own client caches files, below the home directory.
    var cachePath: VirtualPath {
        switch self {
        case .huggingFace: VirtualPath(".cache", "huggingface", "hub")
        }
    }
}
