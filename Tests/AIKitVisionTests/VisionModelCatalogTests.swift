import AIKit
import CoreKit
import Foundation
import os
import Testing
@testable import AIKitVision

private let goodHash = String(repeating: "ab", count: 32)

private func visionModel(id: String = "a-vision-model", sha: String = goodHash, size: Int64 = 2048) throws -> AIModelDeclaration {
    try AIModelDeclaration(
        id: id, provider: "huggingface", capabilities: [AIModelCapability.visionEmbedding], contextWindow: 257,
        source: AIModelSource(repo: "some-org/some-vision-model", file: "model.safetensors", sha256: sha, sizeBytes: size))
}

private func chatModel() throws -> AIModelDeclaration {
    try AIModelDeclaration(id: "a-chat-model", provider: "lmstudio", capabilities: [AIModelCapability.completion], contextWindow: 8192)
}

@Suite("VisionModelCatalog")
struct VisionModelCatalogTests {

    @Test("the catalog lists only the registry's vision-embedding models")
    func filtersTheRegistry() throws {
        let registry = try AIModelRegistry(models: [try visionModel(), try chatModel()], aliases: ["eyes": "a-vision-model"])
        let catalog = VisionModelCatalog(registry: registry)
        #expect(catalog.models.map(\.id) == ["a-vision-model"])
        #expect(try catalog.model(named: "eyes").source?.repo == "some-org/some-vision-model")
        #expect(try catalog.model(named: "a-vision-model").source?.revision == "main")
    }

    @Test("a chat model is refused as a vision model, naming its capabilities")
    func chatModelIsRefused() throws {
        let catalog = VisionModelCatalog(registry: try AIModelRegistry(models: [try chatModel()]))
        #expect(throws: VisionModelCatalogError.notAVisionModel(name: "a-chat-model", capabilities: ["completion"])) {
            try catalog.model(named: "a-chat-model")
        }
    }

    @Test("an unknown name is the registry's refusal, with the closest declared ids")
    func unknownNameIsTheRegistrysRefusal() throws {
        let catalog = VisionModelCatalog(registry: try AIModelRegistry(models: [try visionModel()]))
        #expect(throws: AIModelRegistryError.unknownModel(name: "a-vision-modle", closest: ["a-vision-model"])) {
            try catalog.model(named: "a-vision-modle")
        }
    }
}

@Suite("VisionModelResolver")
struct VisionModelResolverTests {

    private static let commit = "0123456789abcdef0123456789abcdef01234567"

    private func model(payload: Data, sha: String? = nil) throws -> AIModelDeclaration {
        try visionModel(sha: sha ?? ModelWeightLoader.sha256Hex(of: payload), size: Int64(payload.count))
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
        let declaration = try model(payload: payload)

        let url = try await VisionModelResolver(fetcher: fetcher, huggingFaceCache: root).resolve(declaration)

        let repo = repository(root)
        #expect(url == repo.appending(path: "snapshots").appending(path: Self.commit).appending(path: "model.safetensors"))
        #expect(try Data(contentsOf: url) == payload)
        let blob = repo.appending(path: "blobs").appending(path: (declaration.source?.sha256 ?? ""))
        #expect(FileManager.default.fileExists(atPath: blob.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url.path).hasSuffix("blobs/" + (declaration.source?.sha256 ?? "")))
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
        _ = try await resolver.resolve(try model(payload: payload))
        _ = try await resolver.resolve(try model(payload: payload))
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

        let url = try await VisionModelResolver(fetcher: fetcher, huggingFaceCache: root).resolve(try model(payload: payload))

        #expect(fetcher.fileRequests == 1)
        #expect(try Data(contentsOf: url) == payload)
    }

    @Test("downloaded bytes that do not match the declared checksum are refused and nothing is linked")
    func checksumMismatchLinksNothing() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 3, count: 256)
        let fetcher = RoutedFetcher(commit: Self.commit, file: payload)
        let declaration = try model(payload: payload, sha: goodHash)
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
        let declaration = try model(payload: payload)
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
