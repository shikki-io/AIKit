import Foundation

// MARK: - AIModelSource

/// Where a locally run model's weights come from, and what they must hash to.
/// A `vision-embedding` model must declare one; a hosted model declares none.
public struct AIModelSource: Sendable, Equatable, Hashable, Codable {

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
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            repo: try container.decode(String.self, forKey: .repo),
            file: try container.decode(String.self, forKey: .file),
            revision: try container.decodeIfPresent(String.self, forKey: .revision) ?? "main",
            sha256: try container.decode(String.self, forKey: .sha256),
            sizeBytes: try container.decode(Int64.self, forKey: .sizeBytes)
        )
    }

    func validate(entry: String) throws(AIModelRegistryError) {
        for (field, value) in [(CodingKeys.repo, repo), (.file, file), (.revision, revision)]
        where value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw .blankField(entry: entry, field: "source." + field.rawValue)
        }
        let hex = Set("0123456789abcdef")
        guard sha256.count == 64, sha256.allSatisfy({ hex.contains($0) }) else {
            throw .badChecksum(entry: entry, value: sha256)
        }
        guard sizeBytes > 0 else { throw .nonPositiveSize(entry: entry, value: sizeBytes) }
    }
}
