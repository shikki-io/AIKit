import AIKit
import Foundation
import MLXLMCommon
import Tokenizers

/// `MLXLMCommon.Downloader` backed by AIKit's one model root and its checksums.
public struct MLXHubDownloader: Downloader {

    /// Everything the hub says a repository contains, with each file's
    /// published checksum.
    public typealias FileIndex =
        @Sendable (_ repository: String, _ revision: String) async throws -> [ModelFile]

    /// Move one file's bytes to `destination`, reporting `(written, total)`.
    public typealias FileTransfer =
        @Sendable (
            _ repository: String,
            _ revision: String,
            _ path: String,
            _ destination: ModelFileDestination,
            _ onBytes: @Sendable @escaping (Int64, Int64) -> Void
        ) async throws -> Void

    /// Told `(file path, bytes hashed, bytes total)` while a file is verified.
    public typealias HashProgress = @Sendable (String, Int64, Int64) -> Void

    private let store: ModelStore
    private let planner: ModelDownloadPlanner
    private let consent: ModelDownloadConsent
    private let index: FileIndex
    private let transfer: FileTransfer
    private let onHashProgress: HashProgress?

    /// - Parameters:
    public init(
        store: ModelStore,
        planner: ModelDownloadPlanner = ModelDownloadPlanner(),
        consent: ModelDownloadConsent = .none,
        index: FileIndex? = nil,
        transfer: FileTransfer? = nil,
        onHashProgress: HashProgress? = nil
    ) {
        self.store = store
        self.planner = planner
        self.consent = consent
        self.index =
            index ?? { repository, revision in
                try await ModelStore.publishedFiles(repository: repository, revision: revision)
            }
        self.transfer =
            transfer ?? { repository, revision, path, destination, onBytes in
                try await ModelStore.fetchPublishedFile(
                    repository: repository,
                    revision: revision,
                    path: path,
                    to: destination,
                    onBytes: onBytes
                )
            }
        self.onHashProgress = onHashProgress
    }

    /// The local directory holding every file of `id` that `patterns` selects.
    public func download(
        id: String,
        revision: String?,
        matching patterns: [String],
        useLatest: Bool,
        progressHandler: @Sendable @escaping (Progress) -> Void
    ) async throws -> URL {
        let revision = revision ?? "main"
        let directory = try store.directory(forRepository: id)

        let files = try await selectedFiles(
            id: id,
            revision: revision,
            patterns: patterns,
            useLatest: useLatest
        )

        if !useLatest, try store.holdsVerified(files, ofRepository: id) {
            report(progressHandler, completed: files.totalBytes, total: files.totalBytes)
            return directory
        }

        let held = try store.heldPaths(among: files, ofRepository: id)
        let pending = files.filter { !held.contains($0.path) }

        let plan = await planner.plan(
            repository: id,
            files: files,
            alreadyHeld: held,
            into: directory
        )
        try plan.authorize(consent: consent)

        let totalBytes = pending.totalBytes
        var movedBytes: Int64 = 0
        report(progressHandler, completed: 0, total: totalBytes)

        for file in pending {
            let destination = try store.destination(for: file, ofRepository: id)

            if let existing = try store.locate(
                file, ofRepository: id, onProgress: hashReporter(file)) {
                try store.adopt(existing, as: destination)
            } else {
                let alreadyMoved = movedBytes
                try await transfer(id, revision, file.path, destination) { written, _ in
                    report(
                        progressHandler,
                        completed: alreadyMoved + written,
                        total: totalBytes
                    )
                }
                try store.acceptDownloaded(file, at: destination, onProgress: hashReporter(file))
            }

            movedBytes += file.sizeBytes
            report(progressHandler, completed: movedBytes, total: totalBytes)
        }

        try store.writeReceipt(files, forRepository: id)
        return directory
    }

    /// The repository's files, filtered by `patterns`.
    private func selectedFiles(
        id: String,
        revision: String,
        patterns: [String],
        useLatest: Bool
    ) async throws -> [ModelFile] {
        do {
            return try await index(id, revision).filter { Self.matches($0.path, patterns) }
        } catch {
            let held = try store.receipt(forRepository: id).heldFiles
            guard !useLatest, !held.isEmpty else { throw error }
            let selected = held.filter { Self.matches($0.path, patterns) }
            guard try store.holdsVerified(selected, ofRepository: id) else { throw error }
            return selected
        }
    }

    /// Whether `path` is selected by any of `patterns`.
    static func matches(_ path: String, _ patterns: [String]) -> Bool {
        guard !patterns.isEmpty else { return true }
        return patterns.contains { fnmatch($0, path, 0) == 0 }
    }

    private func hashReporter(_ file: ModelFile) -> (@Sendable (Int64, Int64) -> Void)? {
        guard let onHashProgress else { return nil }
        let path = file.path
        return { hashed, total in onHashProgress(path, hashed, total) }
    }

    /// Hand the caller a fresh `Progress` carrying bytes.
    private func report(
        _ handler: @Sendable (Progress) -> Void,
        completed: Int64,
        total: Int64
    ) {
        let progress = Progress(totalUnitCount: max(total, 0))
        progress.completedUnitCount = min(completed, max(total, 0))
        handler(progress)
    }
}

extension [ModelFile] {
    /// Bytes every file in this list weighs.
    var totalBytes: Int64 {
        reduce(0) { $0 + $1.sizeBytes }
    }
}

extension ModelStore.Receipt {
    /// The files this receipt vouches for, as `ModelFile` values.
    var heldFiles: [ModelFile] {
        verified.compactMap { path, hex in
            guard let size = sizes[path] else { return nil }
            let digest: ModelFileDigest? =
                switch hex.count {
                case 64: .sha256(hex)
                case 40: .gitBlobSHA1(hex)
                default: nil
                }
            guard let digest else { return nil }
            return ModelFile(path: path, sizeBytes: size, digest: digest)
        }
        .sorted { $0.path < $1.path }
    }
}

/// `MLXLMCommon.TokenizerLoader` over swift-transformers' `AutoTokenizer`.
public struct TransformersTokenizerLoader: TokenizerLoader {

    /// The implicit memberwise initialiser is internal, so without this a public struct is
    /// unconstructible by the consumers this promotion exists for.
    public init() {}

    /// Load the tokenizer from a model directory.
    public func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let upstream = try await Tokenizers.AutoTokenizer.from(modelFolder: directory)
        return TransformersTokenizerBridge(upstream)
    }
}

/// `MLXLMCommon.Tokenizer` over `Tokenizers.Tokenizer`.
struct TransformersTokenizerBridge: MLXLMCommon.Tokenizer {

    private let upstream: any Tokenizers.Tokenizer

    init(_ upstream: any Tokenizers.Tokenizer) {
        self.upstream = upstream
    }

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? {
        upstream.convertTokenToId(token)
    }

    func convertIdToToken(_ id: Int) -> String? {
        upstream.convertIdToToken(id)
    }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    /// Render the chat template.
    func applyChatTemplate(
        messages: [[String: any Sendable]],
        tools: [[String: any Sendable]]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(
                messages: messages,
                tools: tools,
                additionalContext: additionalContext
            )
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}
