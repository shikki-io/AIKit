import AIKit
import Foundation

/// Finds a declared vision model's weights on disk, downloading and verifying them on first use.
///
/// Lookup order: the Hugging Face cache (`~/.cache/huggingface/hub`, the layout `huggingface_hub` and the
/// MLX tooling share), then AIKit's models node (`vision/<id>/`). A file that is found is only used if its sha256
/// matches the declaration. A miss downloads into the models node through ``ModelWeightLoader``, which resumes and verifies.
public struct VisionModelResolver: Sendable {

    /// A Hub repository id is `owner<separator>name`.
    static let repoOwnerSeparator = Character("\u{2F}")

    /// The Hugging Face cache writes that separator as this in a directory name.
    static let cacheDirectorySeparator = "--"

    public let huggingFaceCache: URL
    public let loader: ModelWeightLoader

    public init(loader: ModelWeightLoader, huggingFaceCache: URL = Self.defaultHuggingFaceCache) {
        self.loader = loader
        self.huggingFaceCache = huggingFaceCache
    }

    public static var defaultHuggingFaceCache: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".cache").appending(path: "huggingface").appending(path: "hub")
    }

    /// The path the Hugging Face cache would hold this file at, when the revision resolves to a snapshot.
    func cachedPath(for model: VisionModelDeclaration) -> URL? {
        let repoDirectory = huggingFaceCache.appending(path: "models--" + model.source.repo.split(separator: Self.repoOwnerSeparator).joined(separator: Self.cacheDirectorySeparator))
        let reference = repoDirectory.appending(path: "refs").appending(path: model.source.revision)
        let commit = (try? String(contentsOf: reference, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let snapshot = repoDirectory.appending(path: "snapshots").appending(path: commit ?? model.source.revision)
        let file = snapshot.appending(path: model.source.file)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    public func resolve(_ model: VisionModelDeclaration) async throws -> URL {
        if let cached = cachedPath(for: model),
            let data = try? Data(contentsOf: cached, options: .mappedIfSafe),
            ModelWeightLoader.sha256Hex(of: data) == model.source.sha256 {
            return cached
        }
        guard
            let remote = DINOv2HubEndPoint.resolveFile(
                id: model.source.repo, revision: model.source.revision, filename: model.source.file
            ).url
        else { throw ModelWeightLoader.Error.cacheIOFailed("no download URL forms from \(model.source.repo)") }
        return try await loader.resolve(
            ModelWeightLoader.ModelDescriptor(
                modelId: model.id, fileName: model.source.file, remoteURL: remote,
                expectedSHA256: model.source.sha256, expectedBytes: model.source.sizeBytes))
    }
}
