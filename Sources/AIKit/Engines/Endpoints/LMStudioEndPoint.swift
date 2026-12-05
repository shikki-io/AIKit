import CoreKit
import Foundation
import NetKit

/// LM Studio's own REST API: one case per documented route.
enum LMStudioEndPoint: EndPoint {

    /// `POST /api/v1/chat`.
    case chat(address: AIServerAddress, credential: String?, body: EncodedBody)
    /// `GET /api/v1/models` — every model on the host, loaded or not.
    case models(address: AIServerAddress, credential: String?)
    /// `POST /api/v1/models/load`.
    case loadModel(address: AIServerAddress, credential: String?, body: EncodedBody)
    /// `POST /api/v1/models/unload`.
    case unloadModel(address: AIServerAddress, credential: String?, body: EncodedBody)
    /// `POST /api/v1/models/download`.
    case downloadModel(address: AIServerAddress, credential: String?, body: EncodedBody)
    /// `GET /api/v1/models/download/status`.
    case downloadStatus(address: AIServerAddress, credential: String?)

    /// Every route this enum declares, with its method (T-AIL-39).
    static let routes: [(path: String, method: RequestMethod)] = [
        ("/api/v1/chat", .POST),
        ("/api/v1/models", .GET),
        ("/api/v1/models/load", .POST),
        ("/api/v1/models/unload", .POST),
        ("/api/v1/models/download", .POST),
        ("/api/v1/models/download/status", .GET),
    ]

    private var address: AIServerAddress {
        switch self {
        case .chat(let address, _, _),
            .models(let address, _),
            .loadModel(let address, _, _),
            .unloadModel(let address, _, _),
            .downloadModel(let address, _, _),
            .downloadStatus(let address, _):
            address
        }
    }

    private var credential: String? {
        switch self {
        case .chat(_, let credential, _),
            .models(_, let credential),
            .loadModel(_, let credential, _),
            .unloadModel(_, let credential, _),
            .downloadModel(_, let credential, _),
            .downloadStatus(_, let credential):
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
        case .chat: "/api/v1/chat"
        case .models: "/api/v1/models"
        case .loadModel: "/api/v1/models/load"
        case .unloadModel: "/api/v1/models/unload"
        case .downloadModel: "/api/v1/models/download"
        case .downloadStatus: "/api/v1/models/download/status"
        }
    }

    var method: RequestMethod {
        switch self {
        case .chat, .loadModel, .unloadModel, .downloadModel: .POST
        case .models, .downloadStatus: .GET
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
        case .chat(_, _, let body): body.netKitBody
        case .loadModel(_, _, let body): body.netKitBody
        case .unloadModel(_, _, let body): body.netKitBody
        case .downloadModel(_, _, let body): body.netKitBody
        case .models, .downloadStatus: nil
        }
    }
}
