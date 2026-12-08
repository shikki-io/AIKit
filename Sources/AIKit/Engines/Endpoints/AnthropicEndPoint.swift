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

    // swiftlint:disable:next untyped_wire_dictionary - NetKit's EndPoint requires this type
    var queryParams: [String: Any]? { nil }

    // swiftlint:disable:next untyped_wire_dictionary - NetKit's EndPoint requires this type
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
