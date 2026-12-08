import CoreKit
import Foundation
import Logging

#if canImport(CryptoKit)
    import CryptoKit
#else
    import Crypto
#endif

/// The nodes AIKit owns in the host's virtual tree (CoreKit ``VirtualNodeNaming``).
public enum AIKitNode: String, VirtualNodeNaming {
    /// Model weights, manifests and verification receipts.
    case models
    /// Short-lived files: staged audio and generated output.
    case scratch
    /// What AIKit measured about the models it ran.
    case history
}

/// The manifest ``LocalModelStore`` keeps: every model this device downloaded.
public struct LocalModelManifest: VirtualDocumentOwning {
    public typealias Document = [LocalModel]

    public static let placement = VirtualPlacement(node: AIKitNode.models, name: "manifest.json")

    public init() {}
}

/// One model's directory as ``LocalModelStore`` lays it out: the provider, then
/// the model id as a single folded name.
public struct LocalModelDirectory: VirtualPathOwning {
    public static let placement = VirtualPlacement(node: AIKitNode.models, name: "local-model")

    public let id: ModelIdentifier

    public init(id: ModelIdentifier) {
        self.id = id
    }

    public func location() throws(VirtualPathError) -> VirtualPath {
        VirtualPath(try PathSegment(id.provider), try ModelStore.folded(id.modelId))
    }
}

/// One file inside a model's ``LocalModelDirectory``, e.g. the single GGUF
/// `DefaultModelRegistry` downloads.
public struct LocalModelFile: VirtualPathOwning {
    public static let placement = VirtualPlacement(
        node: AIKitNode.models, name: "local-model-file")

    public let id: ModelIdentifier
    /// The file's name, relative to the model's own directory.
    public let filename: String

    public init(id: ModelIdentifier, filename: String) {
        self.id = id
        self.filename = filename
    }

    public func location() throws(VirtualPathError) -> VirtualPath {
        let relative = try VirtualPath(parsing: filename)
        guard !relative.isEmpty else { throw .emptySegment }
        return VirtualPath(try PathSegment(id.provider), try ModelStore.folded(id.modelId))
            .appending(relative)
    }
}

/// One model repository's own directory, e.g. `mlx-community/Mistral-7B` as
/// `mlx-community_Mistral-7B`.
public struct ModelRepositoryDirectory: VirtualPathOwning {
    public static let placement = VirtualPlacement(node: AIKitNode.models, name: "model-repository")

    public let repositoryID: String

    public init(repositoryID: String) {
        self.repositoryID = repositoryID
    }

    public func location() throws(VirtualPathError) -> VirtualPath {
        VirtualPath(try ModelStore.folded(repositoryID))
    }
}

/// One file inside a repository's directory, at the repository-relative path the hub published.
public struct ModelRepositoryFile: VirtualPathOwning {
    public static let placement = VirtualPlacement(
        node: AIKitNode.models, name: "model-repository-file")

    public let repositoryID: String
    /// Repository-relative, POSIX, as the hub published it.
    public let path: String

    public init(repositoryID: String, path: String) {
        self.repositoryID = repositoryID
        self.path = path
    }

    public func location() throws(VirtualPathError) -> VirtualPath {
        let relative = try VirtualPath(parsing: path)
        guard !relative.isEmpty else { throw .emptySegment }
        return VirtualPath(try ModelStore.folded(repositoryID)).appending(relative)
    }
}

/// What ``ModelStore`` verified for one repository, so a second load does not
/// re-read gigabytes.
public struct ModelVerificationReceipt: VirtualDocumentOwning {
    public typealias Document = ModelStore.Receipt

    public static let placement = VirtualPlacement(
        node: AIKitNode.models, name: ".aikit-verified.json")

    public let repositoryID: String

    public init(repositoryID: String) {
        self.repositoryID = repositoryID
    }

    public func location() throws(VirtualPathError) -> VirtualPath {
        VirtualPath(try ModelStore.folded(repositoryID), Self.placement.name)
    }
}

/// The directory AIKit stages short-lived files in; the host mounts ``AIKitNode/scratch`` where it wants them.
public struct AIKitScratchDirectory: VirtualPathOwning {
    public static let placement = VirtualPlacement(node: AIKitNode.scratch, name: "staging")

    public init() {}

    public func location() throws(VirtualPathError) -> VirtualPath { .empty }
}

/// The history ``PerformanceStore`` keeps; the host mounts ``AIKitNode/history`` where it wants it.
public struct PerformanceHistoryDocument: VirtualDocumentOwning {
    public typealias Document = [String: PerformanceStat]

    public static let placement = VirtualPlacement(node: AIKitNode.history, name: "performance.json")

    public init() {}
}

/// The database the vision module keeps embeddings and battle records in.
public struct VisionDatabaseFile: VirtualPathOwning {
    public static let placement = VirtualPlacement(node: AIKitNode.history, name: "vision.sqlite")

    public init() {}

    public func location() throws(VirtualPathError) -> VirtualPath { .empty }
}

/// What a host registers to let AIKit resolve its own locations.
public enum AIKitPaths {

    /// Every owner kind AIKit resolves.
    public static let owners: [any VirtualPathOwning.Type] = [
        LocalModelManifest.self,
        LocalModelDirectory.self,
        LocalModelFile.self,
        ModelRepositoryDirectory.self,
        ModelRepositoryFile.self,
        ModelVerificationReceipt.self,
        AIKitScratchDirectory.self,
        PerformanceHistoryDocument.self,
        VisionDatabaseFile.self,
    ]

    /// The node vocabulary AIKit declares, for a host composing the whole tree through `VirtualNodeRegistry`.
    public static var nodes: [any VirtualNodeNaming.Type] { [AIKitNode.self] }

    /// A layer in the platform's Application Support directory for this app, for a host that mounts nothing itself.
    public static func applicationSupportLayer(
        application: String = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    ) throws -> PathLayer {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        return try layer(root: support.appending(path: application))
    }

    /// A `PathLayer` over `root` with AIKit's owners registered.
    public static func layer(
        root: URL,
        nodeRoots: [AIKitNode: URL] = [:]
    ) throws(VirtualPathError) -> PathLayer {
        try PathLayer(root: root, nodeRoots: nodeRoots, registry: VirtualPathRegistry(owners))
    }
}

/// A directory some OTHER application fills with model weights, which AIKit may READ and never writes to.
public struct ExternalModelLibrary: Sendable, Equatable {

    /// The application that owns the directory, for a message a human reads.
    public let application: String
    /// Where it sits below the user's home directory, as components.
    public let path: VirtualPath

    public init(application: String, path: VirtualPath) {
        self.application = application
        self.path = path
    }

    /// This library's directory below `home`.
    public func url(under home: URL) -> URL {
        path.fileURL(under: home)
    }

    /// The libraries worth probing on the platform this binary was built for.
    public static var knownForHost: [ExternalModelLibrary] {
        #if os(macOS)
            return [
                ExternalModelLibrary(application: "LM Studio", path: VirtualPath(".lmstudio", "models")),
                ExternalModelLibrary(
                    application: "HuggingFace hub cache",
                    path: ModelHub.huggingFace.cachePath),
                ExternalModelLibrary(
                    application: "AIKit (legacy cache)",
                    path: VirtualPath("Library", "Caches", "models")),
            ]
        #elseif os(Linux) || os(Windows)
            return [
                ExternalModelLibrary(application: "LM Studio", path: VirtualPath(".lmstudio", "models")),
                ExternalModelLibrary(
                    application: "HuggingFace hub cache",
                    path: ModelHub.huggingFace.cachePath),
            ]
        #else
            return []
        #endif
    }

    /// ``knownForHost`` resolved below `home`, in order.
    public static func knownURLs(under home: URL) -> [URL] {
        knownForHost.map { $0.url(under: home) }
    }
}

/// A place inside the store where one model file may be written.
public struct ModelFileDestination: Sendable, Equatable {

    /// The resolved file location.
    public let url: URL

    /// Internal, and deliberately NOT the memberwise signature: the argument label says where the URL came from, and a
    /// caller outside AIKit has no way to make one at all.
    init(resolved url: URL) {
        self.url = url
    }
}

/// The checksum a hub published for one file, and the algorithm that produced it.
public enum ModelFileDigest: Sendable, Equatable, Hashable {
    /// SHA-256, as published in a tree entry's `lfs.oid`.
    case sha256(String)
    /// Git blob SHA-1, as published in a non-LFS tree entry's `oid`.
    case gitBlobSHA1(String)

    /// The hex digest itself, lowercased.
    public var hex: String {
        switch self {
        case .sha256(let value), .gitBlobSHA1(let value):
            value.lowercased()
        }
    }

    /// The algorithm's name, for an error a human reads.
    public var algorithm: String {
        switch self {
        case .sha256: "sha256"
        case .gitBlobSHA1: "git-blob-sha1"
        }
    }
}

/// One file of a model repository, as the hub describes it.
public struct ModelFile: Sendable, Equatable {
    /// Path relative to the repository root, e.g. `model.safetensors`.
    public let path: String
    /// Size in bytes, as published.
    public let sizeBytes: Int64
    /// The published checksum, or `nil` when the hub published none.
    public let digest: ModelFileDigest?

    public init(path: String, sizeBytes: Int64, digest: ModelFileDigest?) {
        self.path = path
        self.sizeBytes = sizeBytes
        self.digest = digest
    }
}

/// Why a model file was refused.
public enum ModelStoreError: Error, LocalizedError, Equatable {
    /// The bytes on disk do not hash to what the hub published.
    case digestMismatch(file: String, algorithm: String, expected: String, actual: String)

    /// The hub published no checksum for this file, so it cannot be verified.
    case unverifiableFile(String)

    /// The file the hub listed never arrived.
    case fileMissing(String)

    /// The path the hub listed is not a path inside the model's own directory.
    case pathEscapesStore(String)

    /// The path layer refused to resolve a location, and why.
    case unresolvableLocation(resource: String, reason: VirtualPathError)

    /// Something is on disk and could not be read, so nothing can be said about it.
    case unreadable(resource: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .digestMismatch(let file, let algorithm, let expected, let actual):
            """
            \(file) failed its \(algorithm) check: \
            expected \(expected), got \(actual). The file was deleted.
            """
        case .unverifiableFile(let file):
            """
            \(file) has no published checksum, so it cannot be verified. \
            An unverified file is not a verified one; refusing rather than \
            storing bytes AIKit cannot vouch for.
            """
        case .fileMissing(let file):
            "\(file) was listed by the hub but is not on disk."
        case .pathEscapesStore(let file):
            """
            \(file) is not a path inside the model's own directory and was \
            refused. A listing decides what to download, never where to write.
            """
        case .unresolvableLocation(let resource, let reason):
            "The path layer could not place \(resource): \(reason.description)"
        case .unreadable(let resource, let reason):
            "\(resource) is on disk and could not be read: \(reason)"
        }
    }
}

/// The one place that answers "do we have this model".
public struct ModelStore: Sendable {

    /// The injected resolver. Prod and tests differ by its root and by nothing
    /// else (CoreKit BR-RP-03).
    public let paths: any PathResolving

    /// Directories AIKit may reuse a file FROM but never writes to, in probe order.
    public let externalLibraries: [URL]

    /// `FileManager.default`, read rather than stored: `FileManager` is not `Sendable`, and a stored one would cost
    /// this struct its `Sendable` conformance — which `MLXHubDownloader` needs, because `Downloader` is `Sendable`.
    private var fileManager: FileManager { .default }

    /// - Parameters:
    public init(paths: any PathResolving, externalLibraries: [URL] = []) {
        self.paths = paths
        self.externalLibraries = externalLibraries
    }

    /// The directory the `models` node is served from.
    public var modelsDirectory: URL {
        paths.base(of: AIKitNode.models)
    }

    /// A repository id as ONE directory name.
    static func folded(_ repositoryID: String) throws(VirtualPathError) -> PathSegment {
        try PathSegment(
            repositoryID.replacingOccurrences(
                of: PathSeparator.posix.rawValue, with: foldedSeparator))
    }

    /// What a repository id's separator becomes in a directory name.
    private static let foldedSeparator = "_"

    /// This store's directory for one repository id, e.g. `mlx-community/X`.
    public func directory(forRepository id: String) throws(ModelStoreError) -> URL {
        try resolve(ModelRepositoryDirectory(repositoryID: id), named: id)
    }

    /// Where `file` belongs inside this store.
    public func destination(
        for file: ModelFile, ofRepository id: String
    ) throws(ModelStoreError) -> ModelFileDestination {
        do {
            let url = try paths.url(for: ModelRepositoryFile(repositoryID: id, path: file.path))
            return ModelFileDestination(resolved: url)
        } catch {
            switch error {
            case .emptySegment, .traversalSegment, .separatorInSegment, .malformedWireForm,
                .escapesRoot:
                throw ModelStoreError.pathEscapesStore(file.path)
            default:
                throw ModelStoreError.unresolvableLocation(resource: file.path, reason: error)
            }
        }
    }

    /// Resolve one owner, naming what could not be placed.
    private func resolve<Owner: VirtualPathOwning>(
        _ owner: Owner, named resource: String
    ) throws(ModelStoreError) -> URL {
        do {
            return try paths.url(for: owner)
        } catch {
            throw ModelStoreError.unresolvableLocation(resource: resource, reason: error)
        }
    }

    /// The digest of the file at `url`, computed the way `expected` was.
    public func digest(
        ofFileAt url: URL,
        matching expected: ModelFileDigest,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) throws -> String {
        guard let totalBytes = try Self.sizeOfFile(at: url, using: fileManager) else {
            throw ModelStoreError.fileMissing(url.lastPathComponent)
        }

        switch expected {
        case .sha256:
            var hasher = ContentHash.Incremental()
            try Self.stream(url, totalBytes: totalBytes, onProgress: onProgress) {
                hasher.update($0)
            }
            return hasher.finalizeHex()

        case .gitBlobSHA1:
            var hasher = Insecure.SHA1()
            hasher.update(data: Data("blob \(totalBytes)\u{0}".utf8))
            try Self.stream(url, totalBytes: totalBytes, onProgress: onProgress) {
                hasher.update(data: $0)
            }
            return Self.hex(hasher.finalize())
        }
    }

    /// Whether the file at `url` is the one `file` describes.
    public func isVerified(
        fileAt url: URL,
        as file: ModelFile,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) throws(ModelStoreError) -> Bool {
        guard let digest = file.digest else { return false }
        do {
            guard let size = try Self.sizeOfFile(at: url, using: fileManager), size == file.sizeBytes else {
                return false
            }
            return try self.digest(ofFileAt: url, matching: digest, onProgress: onProgress) == digest.hex
        } catch {
            throw ModelStoreError.unreadable(resource: file.path, reason: error.localizedDescription)
        }
    }

    /// A file AIKit already holds that IS `file`, or `nil`.
    public func locate(
        _ file: ModelFile,
        ofRepository id: String,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) throws(ModelStoreError) -> URL? {
        guard file.digest != nil else { return nil }

        for candidate in try candidates(for: file, ofRepository: id)
        where try isVerified(fileAt: candidate, as: file, onProgress: onProgress) {
            return candidate
        }
        return nil
    }

    /// Bring `source` into this store at `destination` without spending the bytes twice.
    @discardableResult
    public func adopt(_ source: URL, as destination: ModelFileDestination) throws -> Bool {
        let target = destination.url
        try fileManager.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: target.path) {
            try fileManager.removeItem(at: target)
        }

        let file = source.resolvingSymlinksInPath()
        do {
            try fileManager.linkItem(at: file, to: target)
            return true
        } catch let error as NSError where error.isCrossDevice {
            try fileManager.copyItem(at: file, to: target)
            return false
        }
    }

    /// Accept a file that just arrived, or delete it and say why.
    public func acceptDownloaded(
        _ file: ModelFile,
        at destination: ModelFileDestination,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) throws {
        let url = destination.url
        guard let expected = file.digest else {
            fileManager.discardLeftover(at: url)
            throw ModelStoreError.unverifiableFile(file.path)
        }
        guard fileManager.fileExists(atPath: url.path) else {
            throw ModelStoreError.fileMissing(file.path)
        }

        let actual = try digest(ofFileAt: url, matching: expected, onProgress: onProgress)
        guard actual == expected.hex else {
            fileManager.discardLeftover(at: url)
            throw ModelStoreError.digestMismatch(
                file: file.path,
                algorithm: expected.algorithm,
                expected: expected.hex,
                actual: actual
            )
        }
    }

    /// What this store verified for one repository, so a second load does not
    /// re-read gigabytes.
    public struct Receipt: Sendable, Equatable, Codable {
        /// Repository-relative path to the digest that was checked.
        public var verified: [String: String]
        /// Repository-relative path to the size that was checked.
        public var sizes: [String: Int64]

        public init(verified: [String: String] = [:], sizes: [String: Int64] = [:]) {
            self.verified = verified
            self.sizes = sizes
        }

        /// Whether `file` was verified here, and still has the size it had.
        func covers(_ file: ModelFile) -> Bool {
            guard let digest = file.digest else { return false }
            return verified[file.path] == digest.hex && sizes[file.path] == file.sizeBytes
        }
    }

    /// The receipt store for one repository: CoreKit's own typed document store at the location the owner declares, not
    /// a hand-rolled `JSONEncoder`-to-file pair (AIKit#18 r4500373871).
    private func receiptStore(
        forRepository id: String
    ) throws(ModelStoreError) -> OwnedResourceStore<Receipt> {
        do {
            return try OwnedResourceStore(
                ModelVerificationReceipt(repositoryID: id), paths: paths)
        } catch {
            throw ModelStoreError.unresolvableLocation(resource: id, reason: error)
        }
    }

    /// The receipt stored for a repository, or an empty one.
    public func receipt(forRepository id: String) throws(ModelStoreError) -> Receipt {
        let store = try receiptStore(forRepository: id)
        do {
            return try store.load() ?? Receipt()
        } catch {
            return Receipt()
        }
    }

    /// Record that every file in `files` is present and verified.
    public func writeReceipt(_ files: [ModelFile], forRepository id: String) throws {
        var receipt = try receipt(forRepository: id)
        for file in files {
            guard let digest = file.digest else { continue }
            receipt.verified[file.path] = digest.hex
            receipt.sizes[file.path] = file.sizeBytes
        }
        try receiptStore(forRepository: id).save(receipt)
    }

    /// Which of `files` are already on disk, the size they should be, and covered by this store's receipt.
    public func heldPaths(
        among files: [ModelFile], ofRepository id: String
    ) throws(ModelStoreError) -> Set<String> {
        let receipt = try receipt(forRepository: id)
        var held: Set<String> = []
        for file in files {
            let url = try destination(for: file, ofRepository: id).url
            let size: Int64?
            do {
                size = try Self.sizeOfFile(at: url, using: fileManager)
            } catch {
                throw ModelStoreError.unreadable(resource: file.path, reason: error.localizedDescription)
            }
            guard size == file.sizeBytes, receipt.covers(file) else { continue }
            held.insert(file.path)
        }
        return held
    }

    /// Whether EVERY file is already on disk, the size it should be, and covered by this store's receipt.
    public func holdsVerified(
        _ files: [ModelFile], ofRepository id: String
    ) throws(ModelStoreError) -> Bool {
        guard !files.isEmpty else { return false }
        return try heldPaths(among: files, ofRepository: id).count == files.count
    }

    /// Probe paths that could already hold `file`, cheapest first.
    private func candidates(
        for file: ModelFile, ofRepository id: String
    ) throws(ModelStoreError) -> [URL] {
        var urls: [URL] = [try destination(for: file, ofRepository: id).url]

        let relative: VirtualPath
        let folded: PathSegment
        let wire: VirtualPath
        let hubName: PathSegment
        let blob: PathSegment?
        do {
            relative = try VirtualPath(parsing: file.path)
            folded = try Self.folded(id)
            wire = try VirtualPath(parsing: id)
            hubName = try PathSegment(
                Self.hubPrefix
                    + id.replacingOccurrences(of: PathSeparator.posix.rawValue, with: Self.hubSeparator))
            if case .sha256(let digest) = file.digest {
                blob = try PathSegment(digest.lowercased())
            } else {
                blob = nil
            }
        } catch {
            throw ModelStoreError.unresolvableLocation(resource: file.path, reason: error)
        }

        for library in externalLibraries {
            if let blob {
                urls.append(VirtualPath(Self.blobs, blob).fileURL(under: library))
            }
            urls.append(wire.appending(relative).fileURL(under: library))
            urls.append(VirtualPath(folded).appending(relative).fileURL(under: library))

            let hubRepo = VirtualPath(hubName).fileURL(under: library)
            if let blob {
                urls.append(VirtualPath(Self.blobs, blob).fileURL(under: hubRepo))
            }
            let snapshots = VirtualPath(Self.snapshots).fileURL(under: hubRepo)
            let revisions: [URL]
            do {
                revisions = try fileManager.contentsIfPresent(of: snapshots)
            } catch {
                throw ModelStoreError.unreadable(resource: snapshots.path, reason: error.localizedDescription)
            }
            for revision in revisions {
                urls.append(relative.fileURL(under: revision))
            }
        }

        return urls
    }

    /// How the HuggingFace cache names a repository's directory:
    /// `models--<org>--<name>`.
    private static let hubPrefix = "models--"
    private static let hubSeparator = "--"
    private static let blobs: PathSegment = "blobs"
    private static let snapshots: PathSegment = "snapshots"

    /// Byte count of a regular file, following a symlink.
    static func sizeOfFile(at url: URL, using fileManager: FileManager) throws -> Int64? {
        let resolved = url.resolvingSymlinksInPath()
        guard let attributes = try fileManager.attributesIfPresent(atPath: resolved.path),
            attributes[.type] as? FileAttributeType == .typeRegular
        else {
            return nil
        }
        return attributes[.size] as? Int64
    }

    private static func close(_ handle: FileHandle) {
        do {
            try handle.close()
        } catch {
            Logger(label: "aikit.model-store").warning("A read handle did not close: \(error)")
        }
    }

    private static let chunkBytes = 4 * 1024 * 1024

    /// Read `url` in chunks, reporting bytes as they are consumed.
    private static func stream(
        _ url: URL,
        totalBytes: Int64,
        onProgress: (@Sendable (Int64, Int64) -> Void)?,
        consume: (Data) -> Void
    ) throws {
        let handle = try FileHandle(forReadingFrom: url.resolvingSymlinksInPath())
        defer { Self.close(handle) }

        var hashed: Int64 = 0
        onProgress?(0, totalBytes)
        while let chunk = try handle.read(upToCount: chunkBytes), !chunk.isEmpty {
            consume(chunk)
            hashed += Int64(chunk.count)
            onProgress?(hashed, totalBytes)
        }
    }

    private static func hex(_ digest: some Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

extension NSError {
    /// Whether this error is `EXDEV`, "cross-device link".
    fileprivate var isCrossDevice: Bool {
        if domain == NSPOSIXErrorDomain, code == Int(EXDEV) { return true }
        guard let underlying = userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(EXDEV)
    }
}
