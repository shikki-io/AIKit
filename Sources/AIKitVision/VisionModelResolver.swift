import AIKit
import CoreKit
import CryptoKit
import Foundation

/// Puts a declared vision model's weights in the Hugging Face cache, where `huggingface_hub`, LM Studio and the MLX tools
/// share them: `blobs/<sha256>`, `snapshots/<commit>/<file>` as a symlink to the blob, and `refs/<revision>`.
/// A file is linked only after its sha256 matches the declaration.
public struct VisionModelResolver: Sendable {

    public enum Error: Swift.Error, Equatable, Sendable {
        case revisionUnresolved(repo: String, revision: String, reason: String)
        case checksumMismatch(expected: String, actual: String)
        case downloadShort(expected: Int64, actual: Int64)
        case urlNotFormed(repo: String)
    }

    static let repoOwnerSeparator = Character("\u{2F}")
    static let cacheDirectorySeparator = "--"
    static let chunkBytes = 1 << 20

    public let huggingFaceCache: URL
    public let fetcher: any ModelWeightHTTPFetcher

    public init(
        fetcher: any ModelWeightHTTPFetcher = URLSessionWeightFetcher(),
        huggingFaceCache: URL = Self.defaultHuggingFaceCache
    ) {
        self.fetcher = fetcher
        self.huggingFaceCache = huggingFaceCache
    }

    public static var defaultHuggingFaceCache: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".cache").appending(path: "huggingface").appending(path: "hub")
    }

    /// The path of `model`'s file in the cache, downloading it first when it is not there with the declared checksum.
    public func resolve(_ model: VisionModelDeclaration) async throws -> URL {
        let source = model.source
        let repository = huggingFaceCache.appending(
            path: "models--" + source.repo.split(separator: Self.repoOwnerSeparator).joined(separator: Self.cacheDirectorySeparator))
        let commit: String
        do {
            commit = try await commitSHA(of: source)
        } catch {
            if let offline = try cachedFile(in: repository, source: source) { return offline }
            throw error
        }
        let snapshot = repository.appending(path: "snapshots").appending(path: commit)
        let link = snapshot.appending(path: source.file)
        if try verified(link, against: source.sha256) {
            try writeReference(source: source, commit: commit, repository: repository)
            return link
        }
        let blob = repository.appending(path: "blobs").appending(path: source.sha256)
        if try !verified(blob, against: source.sha256) {
            try await download(source, to: blob)
        }
        try placeLink(link, blob: blob, source: source)
        try writeReference(source: source, commit: commit, repository: repository)
        return link
    }

    // MARK: Revision

    private struct RevisionInfo: Decodable {
        let sha: String
    }

    private func commitSHA(of source: VisionModelSource) async throws -> String {
        guard let url = DINOv2HubEndPoint.revision(id: source.repo, revision: source.revision).url else {
            throw Error.urlNotFormed(repo: source.repo)
        }
        do {
            var body = Data()
            for await chunk in try await fetcher.fetch(url: url, rangeStart: nil).stream { body.append(chunk) }
            return try JSONCodec().decode(RevisionInfo.self, from: body).sha
        } catch {
            throw Error.revisionUnresolved(repo: source.repo, revision: source.revision, reason: "\(error)")
        }
    }

    /// What the cache already holds for the revision, used when the Hub cannot be asked.
    private func cachedFile(in repository: URL, source: VisionModelSource) throws -> URL? {
        let reference = repository.appending(path: "refs").appending(path: source.revision)
        guard let text = try? String(contentsOf: reference, encoding: .utf8) else { return nil }
        let commit = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = repository.appending(path: "snapshots").appending(path: commit).appending(path: source.file)
        return try verified(link, against: source.sha256) ? link : nil
    }

    private func writeReference(source: VisionModelSource, commit: String, repository: URL) throws {
        guard source.revision != commit else { return }
        let reference = repository.appending(path: "refs").appending(path: source.revision)
        try FileManager.default.createDirectory(at: reference.deletingLastPathComponent(), withIntermediateDirectories: true)
        try commit.write(to: reference, atomically: true, encoding: .utf8)
    }

    // MARK: Files

    private func placeLink(_ link: URL, blob: URL, source: VisionModelSource) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? manager.destinationOfSymbolicLink(atPath: link.path)) != nil || manager.fileExists(atPath: link.path) {
            try manager.removeItem(at: link)
        }
        let depth = source.file.split(separator: Self.repoOwnerSeparator).count
        let climb = String(repeating: "..\(String(Self.repoOwnerSeparator))", count: depth + 1)
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: climb + "blobs" + String(Self.repoOwnerSeparator) + blob.lastPathComponent)
    }

    private func verified(_ file: URL, against sha256: String) throws -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        return try Self.sha256Hex(ofFileAt: file) == sha256
    }

    private func download(_ source: VisionModelSource, to blob: URL) async throws {
        guard
            let remote = DINOv2HubEndPoint.resolveFile(id: source.repo, revision: source.revision, filename: source.file).url
        else { throw Error.urlNotFormed(repo: source.repo) }
        let manager = FileManager.default
        try manager.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = blob.appendingPathExtension("incomplete")
        var resumeAt: Int64?
        if let size = (try? manager.attributesOfItem(atPath: partial.path))?[.size] as? NSNumber, size.int64Value > 0,
            size.int64Value < source.sizeBytes {
            resumeAt = size.int64Value
        } else {
            try? manager.removeItem(at: partial)
        }
        let stream = try await fetcher.fetch(url: remote, rangeStart: resumeAt)
        if !manager.fileExists(atPath: partial.path) { manager.createFile(atPath: partial.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        if let resumeAt { try handle.seek(toOffset: UInt64(resumeAt)) } else { try handle.truncate(atOffset: 0) }
        for await chunk in stream.stream { try handle.write(contentsOf: chunk) }
        try handle.close()

        let written = (try manager.attributesOfItem(atPath: partial.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard written == source.sizeBytes else {
            try? manager.removeItem(at: partial)
            throw Error.downloadShort(expected: source.sizeBytes, actual: written)
        }
        let actual = try Self.sha256Hex(ofFileAt: partial)
        guard actual == source.sha256 else {
            try? manager.removeItem(at: partial)
            throw Error.checksumMismatch(expected: source.sha256, actual: actual)
        }
        if manager.fileExists(atPath: blob.path) { try manager.removeItem(at: blob) }
        try manager.moveItem(at: partial, to: blob)
    }

    static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: chunkBytes), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
