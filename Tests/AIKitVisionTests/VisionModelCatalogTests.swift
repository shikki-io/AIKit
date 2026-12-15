import AIKit
import CoreKit
import Foundation
import os
import Testing
@testable import AIKitVision

private let goodHash = String(repeating: "ab", count: 32)

private func document(sha: String = goodHash, size: Int64 = 2048, withSource: Bool = true) -> String {
    var text = """
        [models.download]
        allow_expensive_network = false

        [models."a-chat-model"]
        provider = "lmstudio"
        capabilities = ["completion"]

        [models."a-vision-model"]
        provider = "huggingface"
        capabilities = ["vision-embedding"]

        """
    if withSource {
        text += """
            [models."a-vision-model".source]
            repo = "some-org/some-vision-model"
            file = "model.safetensors"
            sha256 = "\(sha)"
            size_bytes = \(size)

            """
    }
    return text
}

@Suite("VisionModelCatalog")
struct VisionModelCatalogTests {

    @Test("only vision-embedding models are read; chat models and [models.download] are left alone")
    func readsOnlyVisionModels() throws {
        let catalog = try VisionModelCatalog.parse(toml: document())
        #expect(catalog.models.map(\.id) == ["a-vision-model"])
        let model = try catalog.model(named: "a-vision-model")
        #expect(model.source.repo == "some-org/some-vision-model")
        #expect(model.source.revision == "main")
        #expect(model.source.sizeBytes == 2048)
    }

    @Test("a vision model with no source table is refused, naming the entry")
    func missingSourceIsRefused() {
        #expect(throws: VisionModelDeclarationError.missingSource(model: "a-vision-model")) {
            try VisionModelCatalog.parse(toml: document(withSource: false))
        }
    }

    @Test("a checksum that is not 64 hex digits is refused")
    func badChecksumIsRefused() {
        #expect(throws: VisionModelDeclarationError.badChecksum(model: "a-vision-model", value: "0000")) {
            try VisionModelCatalog.parse(toml: document(sha: "0000"))
        }
    }

    @Test("a non-positive size is refused")
    func nonPositiveSizeIsRefused() {
        #expect(throws: VisionModelDeclarationError.nonPositiveSize(model: "a-vision-model", value: 0)) {
            try VisionModelCatalog.parse(toml: document(size: 0))
        }
    }

    @Test("an unknown model is refused with the declared names, never a fallback")
    func unknownModelNamesTheDeclared() throws {
        let catalog = try VisionModelCatalog.parse(toml: document())
        #expect(throws: VisionModelDeclarationError.unknownModel(name: "nope", declared: ["a-vision-model"])) {
            try catalog.model(named: "nope")
        }
    }
}

@Suite("VisionModelResolver")
struct VisionModelResolverTests {

    private static let commit = "0123456789abcdef0123456789abcdef01234567"

    private func model(payload: Data, sha: String? = nil) -> VisionModelDeclaration {
        VisionModelDeclaration(
            id: "a-vision-model", provider: "huggingface", capabilities: ["vision-embedding"],
            source: VisionModelSource(
                repo: "some-org/some-vision-model", file: "model.safetensors",
                sha256: sha ?? ModelWeightLoader.sha256Hex(of: payload), sizeBytes: Int64(payload.count)))
    }

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "aikit-vision-resolver-\(UUID().uuidString)")
    }

    private func repository(_ root: URL) -> URL {
        root.appending(path: "models--some-org--some-vision-model")
    }

    @Test("a download lands in the Hugging Face layout: blob, snapshot symlink, ref")
    func downloadBuildsTheHubLayout() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 9, count: 512)
        let fetcher = RoutedFetcher(commit: Self.commit, file: payload)
        let declaration = model(payload: payload)

        let url = try await VisionModelResolver(fetcher: fetcher, huggingFaceCache: root).resolve(declaration)

        let repo = repository(root)
        #expect(url == repo.appending(path: "snapshots").appending(path: Self.commit).appending(path: "model.safetensors"))
        #expect(try Data(contentsOf: url) == payload)
        let blob = repo.appending(path: "blobs").appending(path: declaration.source.sha256)
        #expect(FileManager.default.fileExists(atPath: blob.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url.path).hasSuffix("blobs/" + declaration.source.sha256))
        #expect(try String(contentsOf: repo.appending(path: "refs").appending(path: "main"), encoding: .utf8) == Self.commit)
        #expect(!FileManager.default.fileExists(atPath: blob.appendingPathExtension("incomplete").path))
    }

    @Test("a verified snapshot is reused: only the revision is asked, no file is fetched")
    func secondResolveFetchesNoFile() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 4, count: 256)
        let fetcher = RoutedFetcher(commit: Self.commit, file: payload)
        let resolver = VisionModelResolver(fetcher: fetcher, huggingFaceCache: root)
        _ = try await resolver.resolve(model(payload: payload))
        _ = try await resolver.resolve(model(payload: payload))
        #expect(fetcher.fileRequests == 1)
        #expect(fetcher.revisionRequests == 2)
    }

    @Test("a snapshot whose bytes differ from the declared checksum is not trusted and is replaced")
    func corruptSnapshotIsReplaced() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = repository(root).appending(path: "snapshots").appending(path: Self.commit)
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: snapshot.appending(path: "model.safetensors"))
        let payload = Data(repeating: 7, count: 300)
        let fetcher = RoutedFetcher(commit: Self.commit, file: payload)

        let url = try await VisionModelResolver(fetcher: fetcher, huggingFaceCache: root).resolve(model(payload: payload))

        #expect(fetcher.fileRequests == 1)
        #expect(try Data(contentsOf: url) == payload)
    }

    @Test("downloaded bytes that do not match the declared checksum are refused and nothing is linked")
    func checksumMismatchLinksNothing() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 3, count: 256)
        let fetcher = RoutedFetcher(commit: Self.commit, file: payload)
        let declaration = model(payload: payload, sha: goodHash)
        await #expect(throws: VisionModelResolver.Error.self) {
            try await VisionModelResolver(fetcher: fetcher, huggingFaceCache: root).resolve(declaration)
        }
        let snapshot = repository(root).appending(path: "snapshots").appending(path: Self.commit)
        #expect(!FileManager.default.fileExists(atPath: snapshot.appending(path: "model.safetensors").path))
        #expect(!FileManager.default.fileExists(atPath: repository(root).appending(path: "blobs").appending(path: goodHash).path))
    }

    @Test("with the Hub unreachable, a verified cached revision is used; with none cached the failure is named")
    func offline() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 5, count: 128)
        let declaration = model(payload: payload)
        let offline = RoutedFetcher(commit: Self.commit, file: payload, reachable: false)
        await #expect(throws: VisionModelResolver.Error.self) {
            try await VisionModelResolver(fetcher: offline, huggingFaceCache: root).resolve(declaration)
        }
        _ = try await VisionModelResolver(fetcher: RoutedFetcher(commit: Self.commit, file: payload), huggingFaceCache: root)
            .resolve(declaration)
        let url = try await VisionModelResolver(fetcher: offline, huggingFaceCache: root).resolve(declaration)
        #expect(try Data(contentsOf: url) == payload)
    }
}

private struct HubUnreachable: Error {}

private final class RoutedFetcher: ModelWeightHTTPFetcher {
    let commit: String
    let file: Data
    let reachable: Bool
    private let requests = OSAllocatedUnfairLock(initialState: [String]())

    init(commit: String, file: Data, reachable: Bool = true) {
        self.commit = commit
        self.file = file
        self.reachable = reachable
    }

    var revisionRequests: Int { requests.withLock { $0.filter { $0.contains("/revision/") }.count } }
    var fileRequests: Int { requests.withLock { $0.filter { $0.contains("/resolve/") }.count } }

    func fetch(url: URL, rangeStart: Int64?) async throws -> AsyncByteStream {
        requests.withLock { $0.append(url.path) }
        guard reachable else { throw HubUnreachable() }
        let body = try url.path.contains("/revision/") ? try JSONCodec().encode(["sha": commit]) : file
        return AsyncByteStream { continuation in
            continuation.yield(body)
            continuation.finish()
        }
    }
}
