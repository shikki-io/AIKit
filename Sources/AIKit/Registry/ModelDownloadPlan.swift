import CoreKit
import Foundation
import Logging

#if canImport(Network)
import Dispatch
import Network
#endif

/// What the device's current network path costs, as far as it can be observed.
public enum ModelDownloadNetwork: String, Sendable, Equatable, CaseIterable, Codable {

    /// Wired, or Wi-Fi with Low Data Mode off.
    case unrestricted

    /// Cellular or a hotspot: bytes here are metered.
    case expensive

    /// Low Data Mode: the system has asked clients to limit traffic.
    case constrained

    /// Not observable on this platform.
    case unknown

    /// The case the two `NWPath` flags describe.
    public static func observed(isExpensive: Bool, isConstrained: Bool) -> Self {
        if isExpensive { return .expensive }
        if isConstrained { return .constrained }
        return .unrestricted
    }

    /// Whether this path needs the operator's explicit allow before bytes move.
    public var needsConsent: Bool {
        switch self {
        case .expensive, .constrained: true
        case .unrestricted, .unknown: false
        }
    }

    /// Why consent is needed, or `nil` when it is not.
    public var consentReason: ModelDownloadConsentReason? {
        switch self {
        case .expensive: .expensiveNetwork
        case .constrained: .constrainedNetwork
        case .unrestricted, .unknown: nil
        }
    }
}

/// The `[models.download]` table of the host's settings document (BR-AIL-23).
public struct ModelDownloadSettings: Sendable, Equatable, Codable {

    /// Bytes kept free beyond what a download needs, when the operator has not said otherwise.
    public static let defaultFreeSpaceMarginBytes: Int64 = 512 * 1024 * 1024

    /// Whether a download may start on an expensive or constrained path with no per-download consent.
    public var allowExpensiveNetwork: Bool

    /// Bytes to keep free beyond the download itself.
    public var freeSpaceMarginBytes: Int64

    public init(
        allowExpensiveNetwork: Bool = false,
        freeSpaceMarginBytes: Int64 = Self.defaultFreeSpaceMarginBytes
    ) {
        self.allowExpensiveNetwork = allowExpensiveNetwork
        self.freeSpaceMarginBytes = freeSpaceMarginBytes
    }

    enum CodingKeys: String, CodingKey {
        case allowExpensiveNetwork = "allow_expensive_network"
        case freeSpaceMarginBytes = "free_space_margin_bytes"
    }

    /// Decodes the table, each key independently optional.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        allowExpensiveNetwork =
            try container.decodeIfPresent(Bool.self, forKey: .allowExpensiveNetwork) ?? false
        let margin =
            try container.decodeIfPresent(Int64.self, forKey: .freeSpaceMarginBytes)
            ?? Self.defaultFreeSpaceMarginBytes
        guard margin >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .freeSpaceMarginBytes,
                in: container,
                debugDescription: "a free-space margin cannot be negative; got \(margin)"
            )
        }
        freeSpaceMarginBytes = margin
    }

    /// The settings document, as the host chose to place it.
    public static func load(from url: URL) throws(AIKitError) -> ModelDownloadSettings {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ModelDownloadSettings()
        }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw .settings(
                file: url.path,
                entry: Self.tableName,
                reason: "it could not be read: \(error.localizedDescription)"
            )
        }
        return try parse(toml: text, file: url.path)
    }

    /// Reads the `[models.download]` table out of a TOML document.
    public static func parse(
        toml: String, file: String, codec: any TOMLCoding = TOMLCoder.resolved()
    ) throws(AIKitError) -> ModelDownloadSettings {
        do {
            let document = try codec.decode(ModelDownloadDocument.self, from: toml)
            return document.models?.download ?? ModelDownloadSettings()
        } catch let error as TOMLCodingError {
            // Only `.syntax` is what TOMLKit's `TOMLParseError` used to be — the document is not TOML at all,
            // so no table can be named. Every other case is valid TOML saying the wrong thing INSIDE the
            // table, which under TOMLKit surfaced as a `DecodingError` and reached the generic catch below,
            // naming the table. CoreKit's facade maps DecodingError onto TOMLCodingError, so catching the
            // whole type here would silently move those errors off the table and into "no entry".
            if case .syntax = error {
                throw .settings(file: file, entry: nil, reason: error.settingsReason)
            }
            throw .settings(file: file, entry: Self.tableName, reason: error.settingsReason)
        } catch {
            throw .settings(file: file, entry: Self.tableName, reason: "\(error)")
        }
    }

    /// The table's name, for an error a human reads.
    static let tableName = "models.download"
}

/// Just enough of the settings document to reach `[models.download]`.
private struct ModelDownloadDocument: Decodable {

    /// The `[models]` table.
    struct Models: Decodable {
        let download: ModelDownloadSettings?
    }

    let models: Models?
}

/// A per-download override of ``ModelDownloadSettings/allowExpensiveNetwork`` (BR-AIL-23: *"a per-download consent that
/// overrides it once"*).
public enum ModelDownloadConsent: String, Sendable, Equatable, CaseIterable, Codable {

    /// Nothing was granted; the setting decides. The default everywhere.
    case none

    /// The operator allowed THIS download on an expensive or constrained path.
    case allowExpensiveNetwork
}

/// Why a download is waiting for the operator.
public enum ModelDownloadConsentReason: String, Sendable, Equatable, CaseIterable, Codable {

    /// The path is metered (cellular, hotspot).
    case expensiveNetwork

    /// The path is in Low Data Mode.
    case constrainedNetwork

    /// One line an interface can show as it asks.
    public var question: String {
        switch self {
        case .expensiveNetwork:
            "This network is metered. Download anyway?"
        case .constrainedNetwork:
            "Low Data Mode is on for this network. Download anyway?"
        }
    }
}

/// Why a download will not be started at all.
public enum ModelDownloadRefusal: Sendable, Equatable {

    /// The volume cannot hold the download and still keep the margin.
    case insufficientSpace(needed: Int64, free: Int64)
}

/// What to do with a planned download, before a byte is fetched (BR-AIL-23).
public enum ModelDownloadDecision: Sendable, Equatable {

    /// Start it.
    case proceed

    /// Do not start it, and say why.
    case refuse(ModelDownloadRefusal)

    /// Ask the operator first.
    case needsConsent(ModelDownloadConsentReason)
}

/// Everything known about a download BEFORE it starts: what is left to fetch, what the volume has, and what the network
/// costs.
public struct ModelDownloadPlan: Sendable, Equatable {

    /// The repository this plan is for, named in every error it throws.
    public let repositoryID: String

    /// The files that still have to be fetched, in the order they were given.
    public let pending: [ModelFile]

    /// The files that are already held and verified, so they are not counted.
    public let held: Set<String>

    /// Bytes to fetch: the sum of ``pending``, verified files subtracted.
    public let bytesToFetch: Int64

    /// Bytes the destination volume reports available for important usage, or
    /// `nil` when the volume could not be asked.
    public let bytesFree: Int64?

    /// Bytes to keep free beyond the download itself.
    public let marginBytes: Int64

    /// What the network path costs, as far as this platform can observe.
    public let network: ModelDownloadNetwork

    /// Whether settings already allow an expensive or constrained path.
    public let expensiveNetworkAllowed: Bool

    public init(
        repositoryID: String,
        pending: [ModelFile],
        held: Set<String>,
        bytesToFetch: Int64,
        bytesFree: Int64?,
        marginBytes: Int64,
        network: ModelDownloadNetwork,
        expensiveNetworkAllowed: Bool
    ) {
        self.repositoryID = repositoryID
        self.pending = pending
        self.held = held
        self.bytesToFetch = bytesToFetch
        self.bytesFree = bytesFree
        self.marginBytes = marginBytes
        self.network = network
        self.expensiveNetworkAllowed = expensiveNetworkAllowed
    }

    /// What must be free for this download to be safe: the bytes to fetch plus the margin.
    public var bytesNeeded: Int64 {
        bytesToFetch > 0 ? bytesToFetch + marginBytes : 0
    }

    /// Whether the volume can hold it, or `nil` when the volume did not answer.
    public var fits: Bool? {
        bytesFree.map { $0 >= bytesNeeded }
    }

    /// Whether anything has to be fetched at all.
    public var isEmpty: Bool { bytesToFetch <= 0 }

    /// Whether this download may start, must be refused, or needs an answer.
    public var decision: ModelDownloadDecision {
        guard !isEmpty else { return .proceed }

        if let free = bytesFree, free < bytesNeeded {
            return .refuse(.insufficientSpace(needed: bytesNeeded, free: free))
        }

        guard !expensiveNetworkAllowed, let reason = network.consentReason else {
            return .proceed
        }
        return .needsConsent(reason)
    }

    /// Throws unless this download may start now.
    public func authorize(consent: ModelDownloadConsent = .none) throws(AIKitError) {
        switch decision {
        case .proceed:
            return

        case .refuse(.insufficientSpace(let needed, let free)):
            throw .insufficientSpace(
                model: repositoryID, neededBytes: needed, freeBytes: free)

        case .needsConsent(let reason):
            guard consent == .allowExpensiveNetwork else {
                throw .downloadNeedsConsent(
                    model: repositoryID, reason: reason, network: network)
            }
        }
    }

    /// One line for a log or a CLI, with the figures a human needs.
    public var summary: String {
        let fetch = DownloadProgress.formatBytes(bytesToFetch)
        let free = bytesFree.map(DownloadProgress.formatBytes) ?? "unknown"
        let heldNote = held.isEmpty ? "" : ", \(held.count) file(s) already verified"
        return
            "\(repositoryID): \(fetch) to fetch\(heldNote), \(free) free, network \(network.rawValue)"
    }
}

/// Builds a ``ModelDownloadPlan`` by asking the volume and the network path.
public struct ModelDownloadPlanner: Sendable {

    /// Bytes available for important usage on the volume holding a directory,
    /// or `nil` when it could not be asked.
    public typealias FreeSpaceProbe = @Sendable (URL) -> Int64?

    /// What the current network path costs.
    public typealias NetworkProbe = @Sendable () async -> ModelDownloadNetwork

    /// The policy this planner applies.
    public let settings: ModelDownloadSettings

    private let freeSpace: FreeSpaceProbe
    private let networkPath: NetworkProbe

    /// - Parameters:
    public init(
        settings: ModelDownloadSettings = ModelDownloadSettings(),
        freeSpace: FreeSpaceProbe? = nil,
        networkPath: NetworkProbe? = nil
    ) {
        self.settings = settings
        self.freeSpace = freeSpace ?? { Self.availableCapacity(at: $0) }
        self.networkPath = networkPath ?? { await Self.observedNetwork() }
    }

    /// Plan a fetch of `files` into `directory`.
    public func plan(
        repository: String,
        files: [ModelFile],
        alreadyHeld: Set<String> = [],
        into directory: URL
    ) async -> ModelDownloadPlan {
        let pending = files.filter { !alreadyHeld.contains($0.path) }
        return ModelDownloadPlan(
            repositoryID: repository,
            pending: pending,
            held: alreadyHeld.intersection(files.map(\.path)),
            bytesToFetch: pending.reduce(0) { $0 + max($1.sizeBytes, 0) },
            bytesFree: freeSpace(directory),
            marginBytes: settings.freeSpaceMarginBytes,
            network: await networkPath(),
            expensiveNetworkAllowed: settings.allowExpensiveNetwork
        )
    }

    /// Bytes the volume holding `url` reports available for important usage.
    /// nil is "unknown" (logged when the read fails), never counted as enough or as too little.
    ///
    /// tvOS is Darwin but has no `volumeAvailableCapacityForImportantUsageKey`, so a plain
    /// `canImport(Darwin)` test compiles everywhere except there — which is why the platform went
    /// undeclared rather than declared-and-broken. It takes the portable key, which answers a slightly
    /// more pessimistic number: capacity without the purgeable space the OS would reclaim under pressure.
    public static func availableCapacity(at url: URL) -> Int64? {
        let probe = nearestExistingAncestor(of: url)
        do {
            #if canImport(Darwin) && !os(tvOS)
            let values = try probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return values.volumeAvailableCapacityForImportantUsage
            #else
            let values = try probe.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            return values.volumeAvailableCapacity.map(Int64.init)
            #endif
        } catch {
            Logger(label: "aikit.model-download").warning("Free space at \(probe.path) could not be read: \(error)")
            return nil
        }
    }

    /// The deepest existing directory at or above `url`.
    static func nearestExistingAncestor(of url: URL) -> URL {
        var candidate = url.standardizedFileURL
        for _ in 0...candidate.pathComponents.count {
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            let parent = candidate.deletingLastPathComponent().standardizedFileURL
            if parent == candidate { break }
            candidate = parent
        }
        return candidate
    }

    /// The current network path, classified.
    public static func observedNetwork(
        timeout: Duration = .seconds(2)
    ) async -> ModelDownloadNetwork {
        #if canImport(Network)
        let monitor = NWPathMonitor()
        let reports = AsyncStream<ModelDownloadNetwork> { continuation in
            monitor.pathUpdateHandler = { path in
                continuation.yield(
                    .observed(isExpensive: path.isExpensive, isConstrained: path.isConstrained))
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "aikit.model-download.network-path"))
        }

        return await withTaskGroup(of: ModelDownloadNetwork?.self) { group in
            group.addTask {
                for await report in reports { return report }
                return nil
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return nil
                }
                return nil
            }
            var answer: ModelDownloadNetwork?
            if let reported = await group.next() {
                answer = reported
            }
            group.cancelAll()
            return answer ?? .unknown
        }
        #else
        return .unknown
        #endif
    }
}
