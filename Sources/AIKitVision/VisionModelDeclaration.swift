import Foundation
import TOMLKit

/// A vision model declared as data in `providers.toml`, the way an LLM is (spec c6411128, `[models.<id>]`).
///
/// ```toml
/// [models."dinov2-small"]
/// provider = "huggingface"
/// capabilities = ["vision-embedding"]
/// [models."dinov2-small".source]
/// repo = "facebook/dinov2-small"
/// file = "model.safetensors"
/// revision = "main"
/// sha256 = "..."
/// size_bytes = 88249960
/// ```
///
/// AIKit names no vision model id: a new model is a `providers.toml` edit.
/// Where the weights come from and what they must hash to.
public struct VisionModelSource: Sendable, Equatable, Codable {
    public let repo: String
    public let file: String
    public let revision: String
    public let sha256: String
    public let sizeBytes: Int64

    public init(repo: String, file: String, revision: String = "main", sha256: String, sizeBytes: Int64) {
        self.repo = repo
        self.file = file
        self.revision = revision
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
    }

    enum CodingKeys: String, CodingKey {
        case repo, file, revision, sha256
        case sizeBytes = "size_bytes"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repo = try c.decode(String.self, forKey: .repo)
        file = try c.decode(String.self, forKey: .file)
        revision = try c.decodeIfPresent(String.self, forKey: .revision) ?? "main"
        sha256 = try c.decode(String.self, forKey: .sha256)
        sizeBytes = try c.decode(Int64.self, forKey: .sizeBytes)
    }
}

public struct VisionModelDeclaration: Sendable, Equatable, Codable {

    /// The capability a vision-embedding model declares.
    public static let embeddingCapability = "vision-embedding"

    public let id: String
    public let provider: String
    public let capabilities: [String]
    public let source: VisionModelSource

    public init(id: String, provider: String, capabilities: [String], source: VisionModelSource) {
        self.id = id
        self.provider = provider
        self.capabilities = capabilities
        self.source = source
    }
}

/// Why a declaration was refused; every case names the entry and the remedy.
public enum VisionModelDeclarationError: Error, Equatable, Sendable {
    case notValidTOML(file: String, reason: String)
    case missingSource(model: String)
    case badChecksum(model: String, value: String)
    case nonPositiveSize(model: String, value: Int64)
    case unknownModel(name: String, declared: [String])

    public var description: String {
        switch self {
        case .notValidTOML(let file, let reason):
            "\(file) is not valid TOML: \(reason)"
        case .missingSource(let model):
            "[models.\"\(model)\"] declares vision-embedding but has no [models.\"\(model)\".source] table: add repo, file, sha256 and size_bytes"
        case .badChecksum(let model, let value):
            "[models.\"\(model)\".source] sha256 \"\(value)\" is not 64 hex digits: copy it from the repository's file page"
        case .nonPositiveSize(let model, let value):
            "[models.\"\(model)\".source] size_bytes is \(value): it must be the file's size in bytes"
        case .unknownModel(let name, let declared):
            "no vision-embedding model named \"\(name)\" is declared; declared: \(declared.sorted().joined(separator: ", "))"
        }
    }
}

/// The vision-embedding models a `providers.toml` declares.
public struct VisionModelCatalog: Sendable, Equatable {
    public let models: [VisionModelDeclaration]

    public init(models: [VisionModelDeclaration]) {
        self.models = models
    }

    /// Every `[models.<id>]` whose capabilities include `vision-embedding`; other models and `[models.download]` are left alone.
    public static func parse(toml: String, file: String = "providers.toml") throws(VisionModelDeclarationError) -> Self {
        let document: VisionModelDocument
        do {
            document = try TOMLDecoder().decode(VisionModelDocument.self, from: toml)
        } catch {
            throw .notValidTOML(file: file, reason: "\(error)")
        }
        var found: [VisionModelDeclaration] = []
        for (id, entry) in (document.models ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let capabilities = entry.capabilities,
                capabilities.contains(VisionModelDeclaration.embeddingCapability)
            else { continue }
            guard let source = entry.source else { throw .missingSource(model: id) }
            let hex = Set("0123456789abcdef")
            guard source.sha256.count == 64, source.sha256.allSatisfy({ hex.contains($0) }) else {
                throw .badChecksum(model: id, value: source.sha256)
            }
            guard source.sizeBytes > 0 else { throw .nonPositiveSize(model: id, value: source.sizeBytes) }
            found.append(
                VisionModelDeclaration(
                    id: id, provider: entry.provider ?? "huggingface", capabilities: capabilities, source: source))
        }
        return Self(models: found)
    }

    public func model(named name: String) throws(VisionModelDeclarationError) -> VisionModelDeclaration {
        guard let found = models.first(where: { $0.id == name }) else {
            throw .unknownModel(name: name, declared: models.map(\.id))
        }
        return found
    }
}

private struct VisionModelDocument: Decodable {
    struct Entry: Decodable {
        let provider: String?
        let capabilities: [String]?
        let source: VisionModelSource?
    }

    let models: [String: Entry]?
}
