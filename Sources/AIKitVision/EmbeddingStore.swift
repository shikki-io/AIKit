// kagami-scope: exempt — AIKit (moved from Irori) declares its scope in .kagami/scopes.override.toml (separate spec). File touched only to add resolver-exempt marker for cross-package layering; no behavioral change. See feedback_scope-miss-is-quality-gate-failure-not-caveat for the umbrella rule.
// MARK: - EmbeddingStore
// Local SQLite enclave for V-JEPA embeddings (spec BR-20).
//
// Schema per spec §5 Phase 2 deliverable 3:
//
//   CREATE TABLE video_embeddings (
//       id INTEGER PRIMARY KEY AUTOINCREMENT,
//       video_id TEXT NOT NULL,
//       source_path TEXT NOT NULL,
//       embedding BLOB NOT NULL,
//       frame_count INTEGER NOT NULL,
//       feature_dim INTEGER NOT NULL,
//       model_version TEXT NOT NULL,
//       created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
//   );
//
// Stored through BackendKit's `SQLRepository` (CoreKit `RepositoryProtocol`) on the SQLite
// engine: no hand-rolled SQLite3 calls. BLOB stores little-endian
// float32 row-major embedding data — the same memory layout the MLX /
// Reference backends already produce.
//
// The default path comes from the injected path layer (`VisionDatabaseFile`). Tests pass
// ":memory:" for hermetic runs.

import AIKit
import BackendKitSQLite
import CoreKit
import Foundation

// MARK: - Errors

public enum EmbeddingStoreError: Error, Sendable, CustomStringConvertible {
    case openFailed(String)
    case queryFailed(String)
    case prepareFailed(String)
    case corrupt(String)

    public var description: String {
        switch self {
        case .openFailed(let m):    "EmbeddingStore open failed: \(m)"
        case .queryFailed(let m):   "EmbeddingStore query failed: \(m)"
        case .prepareFailed(let m): "EmbeddingStore prepare failed: \(m)"
        case .corrupt(let m):       "EmbeddingStore corrupt row: \(m)"
        }
    }
}

// MARK: - Record

/// One stored embedding row.
public struct VideoEmbeddingRecord: Sendable, Equatable {
    public let id: Int64
    public let videoId: String
    public let sourcePath: String
    public let embedding: VJEPAEmbedding
    public let modelVersion: String
    public let createdAt: String

    public init(
        id: Int64,
        videoId: String,
        sourcePath: String,
        embedding: VJEPAEmbedding,
        modelVersion: String,
        createdAt: String
    ) {
        self.id = id
        self.videoId = videoId
        self.sourcePath = sourcePath
        self.embedding = embedding
        self.modelVersion = modelVersion
        self.createdAt = createdAt
    }
}

/// The `video_embeddings` table's row, one coding key per column.
struct VideoEmbeddingRow: Codable, Sendable {
    var id: Int64
    var videoId: String
    var sourcePath: String
    var embedding: Data
    var frameCount: Int
    var featureDim: Int
    var modelVersion: String
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case videoId = "video_id"
        case sourcePath = "source_path"
        case embedding
        case frameCount = "frame_count"
        case featureDim = "feature_dim"
        case modelVersion = "model_version"
        case createdAt = "created_at"
    }
}

// MARK: - EmbeddingStore

/// Local SQLite enclave for V-JEPA embeddings, as a `SQLRepository` over `SQLiteSQLHost`.
public actor EmbeddingStore {

    static let table = "video_embeddings"

    private let host: SQLiteSQLHost
    private let repository: SQLRepository<Int64, VideoEmbeddingRow>
    private let lastID: LockedState<Int64>
    nonisolated public let path: String

    // MARK: - Init

    /// Open the enclave at the path the injected layer resolves for the vision database.
    public init(paths: PathLayer) async throws {
        try await self.init(path: paths.url(for: VisionDatabaseFile()).path)
    }

    /// Open the enclave at the default application-support location.
    public init() async throws {
        try await self.init(paths: AIKitPaths.applicationSupportLayer())
    }

    /// Open (and create) the database at `path`. `":memory:"` is a private in-memory database.
    public init(path: String) async throws {
        self.path = path
        let storage: SQLiteSQLHost.Storage
        if path == ":memory:" {
            storage = .memory
        } else {
            let parent = (path as NSString).deletingLastPathComponent
            if !FileManager.default.fileExists(atPath: parent) {
                try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            }
            storage = .file(path: path)
        }
        let opened: SQLiteSQLHost
        do {
            opened = try await SQLiteSQLHost.open(storage: storage, journalMode: path == ":memory:" ? nil : .wal)
        } catch {
            throw EmbeddingStoreError.openFailed("\(error)")
        }
        let rows = SQLRepository<Int64, VideoEmbeddingRow>(database: opened.database, table: Self.table)
        let highest: Int64
        do {
            try await Self.createSchema(on: opened)
            highest = try await rows.list().map(\.id).max() ?? 0
        } catch {
            throw EmbeddingStoreError.queryFailed("\(error)")
        }
        host = opened
        repository = rows
        lastID = LockedState(highest)
    }

    private static func createSchema(on host: SQLiteSQLHost) async throws {
        try await host.database.create(table: table)
            .ifNotExists()
            .column("id", type: .int, .primaryKey(autoIncrement: false))
            .column("video_id", type: .text, .notNull)
            .column("source_path", type: .text, .notNull)
            .column("embedding", type: .blob, .notNull)
            .column("frame_count", type: .int, .notNull)
            .column("feature_dim", type: .int, .notNull)
            .column("model_version", type: .text, .notNull)
            .column("created_at", type: .text, .notNull)
            .run()
        try await host.createIndexIfNotExists("idx_video_embeddings_video_id", on: table, columns: ["video_id"])
        try await host.createIndexIfNotExists("idx_video_embeddings_created_at", on: table, columns: ["created_at"])
    }

    // MARK: - Schema probe

    /// The table's column names, read from SQLite's own catalogue.
    public func dumpSchema() async throws -> [String] {
        struct Column: Decodable { let name: String }
        do {
            return try await host.database
                .raw("SELECT name FROM pragma_table_info(\(literal: Self.table))")
                .all(decoding: Column.self)
                .map(\.name)
        } catch {
            throw EmbeddingStoreError.prepareFailed("\(error)")
        }
    }

    // MARK: - Insert

    /// Insert one embedding. Returns the row id.
    @discardableResult
    public func insert(
        videoId: String,
        sourcePath: String,
        embedding: VJEPAEmbedding,
        modelVersion: String
    ) async throws -> Int64 {
        let id = lastID.withLock { state -> Int64 in
            state += 1
            return state
        }
        let row = VideoEmbeddingRow(
            id: id,
            videoId: videoId,
            sourcePath: sourcePath,
            embedding: Self.encodeEmbedding(embedding),
            frameCount: embedding.frameCount,
            featureDim: embedding.featureDim,
            modelVersion: modelVersion,
            createdAt: Self.timestamp(Date())
        )
        do {
            try await repository.insert(row)
        } catch {
            throw EmbeddingStoreError.queryFailed("\(error)")
        }
        return id
    }

    // MARK: - Fetch

    /// One row by id, or `nil` when there is none.
    public func fetch(id: Int64) async throws -> VideoEmbeddingRecord? {
        let row: VideoEmbeddingRow
        do {
            row = try await repository.get(id)
        } catch SQLRepositoryError.notFound {
            return nil
        } catch {
            throw EmbeddingStoreError.queryFailed("\(error)")
        }
        return try Self.record(from: row)
    }

    /// Every row, oldest first.
    public func all() async throws -> [VideoEmbeddingRecord] {
        let rows: [VideoEmbeddingRow]
        do {
            rows = try await repository.list()
        } catch {
            throw EmbeddingStoreError.queryFailed("\(error)")
        }
        return try rows.sorted { $0.id < $1.id }.map(Self.record(from:))
    }

    /// The number of rows.
    public func count() async throws -> Int {
        struct Total: Decodable { let total: Int }
        do {
            let rows = try await host.database
                .raw("SELECT COUNT(*) AS total FROM \(ident: Self.table)")
                .all(decoding: Total.self)
            return rows.first?.total ?? 0
        } catch {
            throw EmbeddingStoreError.queryFailed("\(error)")
        }
    }

    // MARK: - Encoding

    /// Little-endian float32, row-major: the layout the MLX and reference backends already produce.
    static func encodeEmbedding(_ e: VJEPAEmbedding) -> Data {
        e.data.withUnsafeBufferPointer { buf in
            Data(buffer: buf)
        }
    }

    static func decodeEmbedding(data: Data, frameCount: Int, featureDim: Int) throws -> VJEPAEmbedding {
        let expectedCount = frameCount * featureDim
        let byteCount = expectedCount * MemoryLayout<Float>.size
        guard data.count == byteCount else {
            throw EmbeddingStoreError.corrupt(
                "blob size mismatch: expected \(byteCount) bytes, got \(data.count)"
            )
        }
        let floats = data.withUnsafeBytes { raw -> [Float] in
            let ptr = raw.bindMemory(to: Float.self)
            return Array(ptr.prefix(expectedCount))
        }
        return VJEPAEmbedding(frameCount: frameCount, featureDim: featureDim, data: floats)
    }

    private static func record(from row: VideoEmbeddingRow) throws -> VideoEmbeddingRecord {
        VideoEmbeddingRecord(
            id: row.id,
            videoId: row.videoId,
            sourcePath: row.sourcePath,
            embedding: try decodeEmbedding(data: row.embedding, frameCount: row.frameCount, featureDim: row.featureDim),
            modelVersion: row.modelVersion,
            createdAt: row.createdAt
        )
    }

    private static func timestamp(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false))
    }
}
