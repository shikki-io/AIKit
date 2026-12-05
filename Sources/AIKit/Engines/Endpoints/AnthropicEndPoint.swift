import CoreKit
import Foundation
import NetKit

/// The Anthropic Messages API: one case per documented route.
enum AnthropicEndPoint: EndPoint {

    /// `POST /v1/messages`.
    case messages(address: AIServerAddress, credential: String?, body: EncodedBody)
    /// `POST /v1/messages/count_tokens`. No caller in AIKit today; declared
    /// because the API documents it (BR-AIL-16).
    case countTokens(address: AIServerAddress, credential: String?, body: EncodedBody)
    /// `GET /v1/models`.
    case models(address: AIServerAddress, credential: String?)
    /// `GET /v1/models/{model_id}`.
    case model(address: AIServerAddress, credential: String?, id: String)

    /// Every route this enum declares, with its method (T-AIL-39). The
    /// templated segment is written as the reference writes it.
    static let routes: [(path: String, method: RequestMethod)] = [
        ("/v1/messages", .POST),
        ("/v1/messages/count_tokens", .POST),
        ("/v1/models", .GET),
        ("/v1/models/{model_id}", .GET),
    ]

    private var address: AIServerAddress {
        switch self {
        case .messages(let address, _, _),
            .countTokens(let address, _, _),
            .models(let address, _),
            .model(let address, _, _):
            address
        }
    }

    private var credential: String? {
        switch self {
        case .messages(_, let credential, _),
            .countTokens(_, let credential, _),
            .models(_, let credential),
            .model(_, let credential, _):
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
        case .messages: "/v1/messages"
        case .countTokens: "/v1/messages/count_tokens"
        case .models: "/v1/models"
        case .model(_, _, let id): RoutePath.absolute("v1", "models", id)
        }
    }

    var method: RequestMethod {
        switch self {
        case .messages, .countTokens: .POST
        case .models, .model: .GET
        }
    }

    var header: [String: String]? {
        var headers = ["Content-Type": "application/json", "anthropic-version": Self.apiVersion]
        if let credential, !credential.isEmpty {
            headers["x-api-key"] = credential
        }
        return headers
    }

    var queryParams: [String: Any]? { nil }

    var body: [String: Any]? {
        switch self {
        case .messages(_, _, let body): body.netKitBody
        case .countTokens(_, _, let body): body.netKitBody
        case .models, .model: nil
        }
    }

    /// The `anthropic-version` this client declares.
    static let apiVersion = "2023-06-01"
}
