import AIKit
import Foundation

/// The HuggingFace Hub routes AIKitVision reaches.
public enum DINOv2HubEndPoint: Sendable {
    /// `GET /{id}/resolve/{revision}/{filename}` — the bytes of one file.
    case resolveFile(id: String, revision: String, filename: String)

    /// `GET /api/models/{id}/revision/{revision}`: the repository at a revision, whose `sha` is the commit.
    case revision(id: String, revision: String)

    private static let scheme = "https"
    private static let host = "huggingface.co"

    /// The route's path; a repo id (`owner/name`) carries its own separator and joins whole.
    private var path: String {
        switch self {
        case .resolveFile(let id, let revision, let filename):
            RoutePath.absolute(id, "resolve", revision, filename)
        case .revision(let id, let revision):
            RoutePath.absolute("api", "models", id, "revision", revision)
        }
    }

    /// The absolute URL for this route.
    public var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        components.path = path
        return components.url
    }
}
