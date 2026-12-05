import CoreKit
import Foundation
import NetKit

/// The OpenAI-shaped HTTP API: one case per documented route.
enum OpenAIEndPoint: EndPoint {

    /// `GET /v1/models` — what this server serves.
    case models(address: AIServerAddress, credential: String?)
    /// `POST /v1/chat/completions`.
    case chatCompletions(address: AIServerAddress, credential: String?, body: EncodedBody)
    /// `POST /v1/responses` — the prompt is `input`, the system prompt
    /// `instructions`.
    case responses(address: AIServerAddress, credential: String?, body: EncodedBody)
    /// `POST /v1/completions` — the legacy text surface. No caller in AIKit
    /// today; declared because the API documents it (BR-AIL-16).
    case completions(address: AIServerAddress, credential: String?, body: EncodedBody)
    /// `POST /v1/embeddings`. No caller in AIKit today; declared for the same
    /// reason.
    case embeddings(address: AIServerAddress, credential: String?, body: EncodedBody)

    /// Every route this enum declares, with its method — the table above as data, so a test can compare the enum
    /// against the captured document (T-AIL-39).
    static let routes: [(path: String, method: RequestMethod)] = [
        ("/v1/models", .GET),
        ("/v1/chat/completions", .POST),
        ("/v1/responses", .POST),
        ("/v1/completions", .POST),
        ("/v1/embeddings", .POST),
    ]

    private var address: AIServerAddress {
        switch self {
        case .models(let address, _),
            .chatCompletions(let address, _, _),
            .responses(let address, _, _),
            .completions(let address, _, _),
            .embeddings(let address, _, _):
            address
        }
    }

    private var credential: String? {
        switch self {
        case .models(_, let credential),
            .chatCompletions(_, let credential, _),
            .responses(_, let credential, _),
            .completions(_, let credential, _),
            .embeddings(_, let credential, _):
            credential
        }
    }

    var scheme: String { address.scheme }
    var host: String { address.host }
    var port: Int? { address.port }
    var apiPath: String { "" }
    var apiFilePath: String { "" }

    var path: String {
        switch self {
        case .models: "/v1/models"
        case .chatCompletions: "/v1/chat/completions"
        case .responses: "/v1/responses"
        case .completions: "/v1/completions"
        case .embeddings: "/v1/embeddings"
        }
    }

    var method: RequestMethod {
        switch self {
        case .models: .GET
        case .chatCompletions, .responses, .completions, .embeddings: .POST
        }
    }

    var header: [String: String]? {
        var headers = ["Content-Type": "application/json"]
        if let credential, !credential.isEmpty {
            headers["Authorization"] = "Bearer \(credential)"
        }
        return headers
    }

    var queryParams: [String: Any]? { nil }

    var body: [String: Any]? {
        switch self {
        case .chatCompletions(_, _, let body): body.netKitBody
        case .responses(_, _, let body): body.netKitBody
        case .completions(_, _, let body): body.netKitBody
        case .embeddings(_, _, let body): body.netKitBody
        case .models: nil
        }
    }
}
