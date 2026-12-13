import CoreKit
import Foundation

/// Production model registry combining local storage, HuggingFace search, and download.
public final class DefaultModelRegistry: ModelRegistry, Sendable {
    private let localStore: LocalModelStore
    private let modelStore: ModelStore
    private let planner: ModelDownloadPlanner
    private let consent: ModelDownloadConsent
    private let hfClient: HuggingFaceClient
    private let downloader: ModelDownloader

    /// - Parameters:
    public convenience init(
        localStore: LocalModelStore,
        modelStore: ModelStore,
        planner: ModelDownloadPlanner = ModelDownloadPlanner(),
        consent: ModelDownloadConsent = .none
    ) {
        self.init(
            localStore: localStore,
            modelStore: modelStore,
            planner: planner,
            consent: consent,
            hfClient: HuggingFaceClient(),
            downloader: ModelDownloader()
        )
    }

    /// The full init. Internal because `HuggingFaceClient` and
    /// `ModelDownloader` are.
    init(
        localStore: LocalModelStore,
        modelStore: ModelStore,
        planner: ModelDownloadPlanner = ModelDownloadPlanner(),
        consent: ModelDownloadConsent = .none,
        hfClient: HuggingFaceClient = HuggingFaceClient(),
        downloader: ModelDownloader = ModelDownloader()
    ) {
        self.localStore = localStore
        self.modelStore = modelStore
        self.planner = planner
        self.consent = consent
        self.hfClient = hfClient
        self.downloader = downloader
    }

    @concurrent
    public func listModels(filter: ModelFilter?) async throws -> [ModelDescriptor] {
        let localModels = try localStore.listLocal().map { $0.descriptor }

        guard let filter else { return localModels }
        return localModels.filter { filter.matches($0) }
    }

    @concurrent
    public func getModel(id: ModelIdentifier) async throws -> ModelDescriptor {
        // Check local first
        if let local = try localStore.listLocal().first(where: { $0.descriptor.id == id }) {
            return local.descriptor
        }

        // Try HuggingFace
        if id.provider == ModelHub.huggingFace.rawValue {
            let info = try await hfClient.getModel(id: id.modelId)
            return info.toDescriptor(format: .gguf)
        }

        throw AIKitError.modelNotFound(id)
    }

    /// Download a model, after planning the transfer (BR-AIL-23).
    @concurrent
    public func download(
        id: ModelIdentifier,
        onProgress: @Sendable @escaping (Double) -> Void
    ) async throws {
        guard id.provider == ModelHub.huggingFace.rawValue else {
            throw AIKitError.downloadFailed("Download only supported for HuggingFace models")
        }

        let info = try await hfClient.getModel(id: id.modelId)
        let published = try await hfClient.files(repoId: info.modelId)
        let file = try Self.weightsFile(among: published, repository: info.modelId)

        let destination = try localStore.fileURL(for: id, named: file.path)

        let alreadyHeld: Set<String> =
            try modelStore.isVerified(fileAt: destination.url, as: file) ? [file.path] : []

        let plan = await planner.plan(
            repository: info.modelId,
            files: [file],
            alreadyHeld: alreadyHeld,
            into: destination.url.deletingLastPathComponent()
        )
        try plan.authorize(consent: consent)

        if alreadyHeld.isEmpty {
            let downloadURL = try hfClient.downloadURL(repoId: info.modelId, filename: file.path)
            try await downloader.download(from: downloadURL, to: destination) { progress in
                onProgress(progress.fraction)
            }
            try modelStore.acceptDownloaded(file, at: destination)
        }

        var localDescriptor = info.toDescriptor(format: .gguf)
        localDescriptor.isLocal = true
        localDescriptor.localPath = destination.url
        localDescriptor.sizeBytes = file.sizeBytes
        try localStore.register(localDescriptor, at: destination.url)
        onProgress(1.0)
    }

    @concurrent
    public func deleteLocal(id: ModelIdentifier) async throws {
        try localStore.delete(id)
    }

    @concurrent
    public func search(query: String, format: ModelFormat?) async throws -> [ModelDescriptor] {
        let filter: HFSearchFilter?
        if let format {
            filter = HFSearchFilter(tags: [format.rawValue], sort: "downloads", direction: "-1")
        } else {
            filter = HFSearchFilter(sort: "downloads", direction: "-1")
        }

        let results = try await hfClient.search(query: query, filter: filter)
        return results.map { $0.toDescriptor(format: format ?? .gguf) }
    }

    /// The extension this registry downloads. It serves the GGUF convention;
    /// a multi-file MLX snapshot is `AIKitMLX`'s downloader, not this one.
    static let weightsExtension = "gguf"

    /// The one weights file in a repository's listing.
    static func weightsFile(
        among files: [ModelFile], repository: String
    ) throws(AIKitError) -> ModelFile {
        let candidates = files.filter {
            $0.path.lowercased().hasSuffix(".\(weightsExtension)")
        }

        let name: VirtualPath
        do {
            name = try VirtualPath(parsing: repository)
        } catch {
            throw .downloadFailed("\(repository) is not a repository id: \(error.description)")
        }

        if let stem = name.last?.rawValue,
            let exact = candidates.first(where: { $0.path == "\(stem).\(weightsExtension)" }) {
            return exact
        }

        switch candidates.count {
        case 0:
            throw .downloadFailed(
                "\(repository) publishes no .\(weightsExtension) file to download")
        case 1:
            return candidates[0]
        default:
            let names = candidates.map(\.path).sorted().joined(separator: ", ")
            throw .downloadFailed(
                """
                \(repository) publishes \(candidates.count) .\(weightsExtension) files and \
                none is named after the repository, so which one to download is the \
                caller's choice, not this registry's: \(names)
                """)
        }
    }
}
