import AIKit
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

    private func model(sha: String, size: Int64) -> VisionModelDeclaration {
        VisionModelDeclaration(
            id: "a-vision-model", provider: "huggingface", capabilities: ["vision-embedding"],
            source: VisionModelSource(repo: "some-org/some-vision-model", file: "model.safetensors", sha256: sha, sizeBytes: size))
    }

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "aikit-vision-resolver-\(UUID().uuidString)")
    }

    @Test("a verified file in the Hugging Face cache is used and nothing is downloaded")
    func huggingFaceCacheHit() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 7, count: 1024)
        let snapshot = root.appending(path: "hf/models--some-org--some-vision-model/snapshots/abc123")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try payload.write(to: snapshot.appending(path: "model.safetensors"))
        let refs = root.appending(path: "hf/models--some-org--some-vision-model/refs")
        try FileManager.default.createDirectory(at: refs, withIntermediateDirectories: true)
        try "abc123\n".write(to: refs.appending(path: "main"), atomically: true, encoding: .utf8)

        let fetcher = CountingFetcher(body: Data())
        let loader = ModelWeightLoader(paths: try AIKitPaths.layer(root: root.appending(path: "models")), httpFetcher: fetcher)
        let resolver = VisionModelResolver(loader: loader, huggingFaceCache: root.appending(path: "hf"))
        let sha = ModelWeightLoader.sha256Hex(of: payload)

        let url = try await resolver.resolve(model(sha: sha, size: 1024))
        #expect(url.path.contains("/snapshots/abc123/"))
        #expect(fetcher.calls == 0)
    }

    @Test("a cached file whose checksum differs is not trusted: the weights are downloaded and verified")
    func corruptCacheIsReplaced() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = root.appending(path: "hf/models--some-org--some-vision-model/snapshots/main")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: snapshot.appending(path: "model.safetensors"))

        let good = Data(repeating: 9, count: 512)
        let fetcher = CountingFetcher(body: good)
        let loader = ModelWeightLoader(paths: try AIKitPaths.layer(root: root.appending(path: "models")), httpFetcher: fetcher)
        let resolver = VisionModelResolver(loader: loader, huggingFaceCache: root.appending(path: "hf"))

        let url = try await resolver.resolve(model(sha: ModelWeightLoader.sha256Hex(of: good), size: 512))
        #expect(fetcher.calls == 1)
        #expect(try Data(contentsOf: url) == good)
    }

    @Test("downloaded bytes that do not match the declared checksum are refused")
    func checksumMismatchIsRefused() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = ModelWeightLoader(
            paths: try AIKitPaths.layer(root: root.appending(path: "models")),
            httpFetcher: CountingFetcher(body: Data(repeating: 3, count: 256)))
        let resolver = VisionModelResolver(loader: loader, huggingFaceCache: root.appending(path: "hf"))
        await #expect(throws: ModelWeightLoader.Error.self) {
            try await resolver.resolve(model(sha: goodHash, size: 256))
        }
    }
}

private final class CountingFetcher: ModelWeightHTTPFetcher {
    let body: Data
    private let count = OSAllocatedUnfairLock(initialState: 0)
    init(body: Data) { self.body = body }
    var calls: Int { count.withLock { $0 } }
    func fetch(url: URL, rangeStart: Int64?) async throws -> AsyncByteStream {
        count.withLock { $0 += 1 }
        let body = self.body
        return AsyncByteStream { continuation in
            continuation.yield(body)
            continuation.finish()
        }
    }
}
