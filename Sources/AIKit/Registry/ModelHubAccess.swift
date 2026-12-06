import Foundation

/// Listing and fetching a model repository's published files.
extension ModelStore {

    /// Every file the hub publishes for a repository revision, with its size and the digest the hub published for it.
    public static func publishedFiles(
        repository: String,
        revision: String = "main"
    ) async throws -> [ModelFile] {
        try await HuggingFaceClient().files(repoId: repository, revision: revision)
    }

    /// Fetches one published file to a destination this store resolved, reporting `(bytesWritten, totalBytes)`.
    public static func fetchPublishedFile(
        repository: String,
        revision: String = "main",
        path: String,
        to destination: ModelFileDestination,
        onBytes: @Sendable @escaping (Int64, Int64) -> Void
    ) async throws {
        let url = try HuggingFaceClient()
            .downloadURL(repoId: repository, filename: path, revision: revision)
        try await ModelDownloader().download(from: url, to: destination) { progress in
            onBytes(progress.bytesDownloaded, progress.totalBytes ?? 0)
        }
    }
}
