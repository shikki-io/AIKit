import Foundation
import NetKit

/// The HuggingFace Hub API: one case per route AIKit calls.
enum HuggingFaceEndPoint: EndPoint {
    case searchModels(query: String, filter: HFSearchFilter?)
    case getModel(id: String)
    /// The repository's file tree, which is where the published checksums are.
    case listTree(id: String, revision: String)
    /// `GET /{id}/resolve/{revision}/{filename}` — the bytes of one file.
    case resolveFile(id: String, revision: String, filename: String)

    var host: String { "huggingface.co" }

    var apiPath: String {
        switch self {
        case .searchModels, .getModel, .listTree: "/api"
        case .resolveFile: ""
        }
    }

    var method: RequestMethod { .GET }
    var header: [String: String]? { nil }
    // swiftlint:disable:next untyped_wire_dictionary - NetKit's EndPoint requires this type
    var body: [String: Any]? { nil }

    var path: String {
        switch self {
        case .searchModels:
            "/models"
        case .getModel(let id):
            RoutePath.absolute("models", id)
        case .listTree(let id, let revision):
            RoutePath.absolute("models", id, "tree", revision)
        case .resolveFile(let id, let revision, let filename):
            RoutePath.absolute(id, "resolve", revision, filename)
        }
    }

    // swiftlint:disable:next untyped_wire_dictionary - NetKit's EndPoint requires this type
    var queryParams: [String: Any]? {
        switch self {
        case .searchModels(let query, let filter):
            // swiftlint:disable:next untyped_wire_dictionary - NetKit's EndPoint requires this type
            var params: [String: Any] = ["search": query]
            if let tags = filter?.tags {
                for tag in tags {
                    // HuggingFace uses repeated filter params; for simplicity use comma-separated
                    params["filter"] = tag
                }
            }
            if let pipelineTag = filter?.pipelineTag {
                params["pipeline_tag"] = pipelineTag
            }
            if let sort = filter?.sort {
                params["sort"] = sort
            }
            if let direction = filter?.direction {
                params["direction"] = direction
            }
            if let limit = filter?.limit {
                params["limit"] = String(limit)
            }
            return params
        case .getModel, .listTree, .resolveFile:
            return nil
        }
    }
}
