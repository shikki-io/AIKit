// MARK: - BattleStore
// SQLite persistence for battle results (spec §5 Phase 3 deliverable 7 +
// BR-18 + BR-20).
//
// Lives in the SAME SQLite enclave as the embeddings (`the vision enclave file (the injected path layer's `VisionDatabaseFile`)/
// embeddings.sqlite`) — new table, same file. This matches BR-20 (local
// enclave, no ShikkiDB) and the Phase 3 dispatch brief.
//
// BR-18 schema:
//
//   CREATE TABLE vision_battles (
//       battle_id TEXT PRIMARY KEY,
//       task_id TEXT NOT NULL,
//       task_category TEXT NOT NULL,
//       provider_a TEXT NOT NULL,
//       provider_b TEXT NOT NULL,
//       winner TEXT NOT NULL,
//       metrics_json TEXT NOT NULL,
//       timestamp DATETIME NOT NULL
//   );
//
// `metrics_json` is a `BattleMetrics` value encoded as JSON — keeping the
// schema stable across v1 while letting new fields (e.g. VJEPAInferenceMode
// per BR-19) ride along without migrations.

import AIKit
import BackendKitSQLite
import CoreKit
import Foundation

// MARK: - Errors

public enum BattleStoreError: Error, Sendable, CustomStringConvertible {
    case openFailed(String)
    case queryFailed(String)
    case prepareFailed(String)
    case encodeFailed(String)
    case decodeFailed(String)

    public var description: String {
        switch self {
        case .openFailed(let m):     "BattleStore open failed: \(m)"
        case .queryFailed(let m):    "BattleStore query failed: \(m)"
        case .prepareFailed(let m):  "BattleStore prepare failed: \(m)"
        case .encodeFailed(let m):   "BattleStore encode failed: \(m)"
        case .decodeFailed(let m):   "BattleStore decode failed: \(m)"
        }
    }
}

/// The `vision_battles` table's row, one coding key per column.
struct VisionBattleRow: Codable, Sendable {
    var battleId: String
    var taskId: String
    var taskCategory: String
    var providerA: String
    var providerB: String
    var winner: String
    var metricsJson: String
    var timestamp: String

    enum CodingKeys: String, CodingKey {
        case battleId = "battle_id"
        case taskId = "task_id"
        case taskCategory = "task_category"
        case providerA = "provider_a"
        case providerB = "provider_b"
        case winner
        case metricsJson = "metrics_json"
        case timestamp
    }
}

// MARK: - BattleStore

/// Persistent log of vision battles, as a `SQLRepository` over `SQLiteSQLHost`, in the same enclave file as the embeddings.
public actor BattleStore {

    static let table = "vision_battles"

    private let host: SQLiteSQLHost
    private let repository: SQLRepository<String, VisionBattleRow>
    nonisolated public let path: String

    // MARK: - Init

    public init(paths: PathLayer) async throws {
        try await self.init(path: paths.url(for: VisionDatabaseFile()).path)
    }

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
            throw BattleStoreError.openFailed("\(error)")
        }
        do {
            try await Self.createSchema(on: opened)
        } catch {
            throw BattleStoreError.queryFailed("\(error)")
        }
        host = opened
        repository = SQLRepository(database: opened.database, table: Self.table, idColumn: "battle_id")
    }

    private static func createSchema(on host: SQLiteSQLHost) async throws {
        try await host.database.create(table: table)
            .ifNotExists()
            .column("battle_id", type: .text, .primaryKey(autoIncrement: false))
            .column("task_id", type: .text, .notNull)
            .column("task_category", type: .text, .notNull)
            .column("provider_a", type: .text, .notNull)
            .column("provider_b", type: .text, .notNull)
            .column("winner", type: .text, .notNull)
            .column("metrics_json", type: .text, .notNull)
            .column("timestamp", type: .text, .notNull)
            .run()
        try await host.createIndexIfNotExists("idx_vision_battles_category", on: table, columns: ["task_category"])
        try await host.createIndexIfNotExists("idx_vision_battles_timestamp", on: table, columns: ["timestamp"])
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
            throw BattleStoreError.prepareFailed("\(error)")
        }
    }

    // MARK: - Insert

    /// Insert or replace one battle by its id.
    public func insert(_ metrics: BattleMetrics) async throws {
        let json: String
        do {
            let data = try JSONCodec().encode(metrics)
            guard let text = String(data: data, encoding: .utf8) else {
                throw BattleStoreError.encodeFailed("non-utf8 metrics_json")
            }
            json = text
        } catch let error as BattleStoreError {
            throw error
        } catch {
            throw BattleStoreError.encodeFailed(String(describing: error))
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let row = VisionBattleRow(
            battleId: metrics.battleId,
            taskId: metrics.taskId,
            taskCategory: metrics.taskCategory,
            providerA: metrics.providerA.providerName,
            providerB: metrics.providerB.providerName,
            winner: metrics.winner.rawValue,
            metricsJson: json,
            timestamp: iso.string(from: metrics.timestamp)
        )
        do {
            try await repository.save(metrics.battleId, data: row)
        } catch {
            throw BattleStoreError.queryFailed("\(error)")
        }
    }

    public func insertAll(_ records: [BattleMetrics]) async throws {
        for r in records { try await insert(r) }
    }

    // MARK: - Fetch

    /// One battle by id, or `nil` when there is none.
    public func fetch(battleId: String) async throws -> BattleMetrics? {
        let row: VisionBattleRow
        do {
            row = try await repository.get(battleId)
        } catch SQLRepositoryError.notFound {
            return nil
        } catch {
            throw BattleStoreError.queryFailed("\(error)")
        }
        return try Self.metrics(from: row)
    }

    /// Every battle, oldest first.
    public func all() async throws -> [BattleMetrics] {
        let rows: [VisionBattleRow]
        do {
            rows = try await repository.list()
        } catch {
            throw BattleStoreError.queryFailed("\(error)")
        }
        return try rows.sorted { $0.timestamp < $1.timestamp }.map(Self.metrics(from:))
    }

    /// The number of battles.
    public func count() async throws -> Int {
        struct Total: Decodable { let total: Int }
        do {
            let rows = try await host.database
                .raw("SELECT COUNT(*) AS total FROM \(ident: Self.table)")
                .all(decoding: Total.self)
            return rows.first?.total ?? 0
        } catch {
            throw BattleStoreError.queryFailed("\(error)")
        }
    }

    private static func metrics(from row: VisionBattleRow) throws -> BattleMetrics {
        guard let data = row.metricsJson.data(using: .utf8) else {
            throw BattleStoreError.decodeFailed("non-utf8 metrics_json")
        }
        do {
            return try JSONCodec().decode(BattleMetrics.self, from: data)
        } catch {
            throw BattleStoreError.decodeFailed(String(describing: error))
        }
    }
}
