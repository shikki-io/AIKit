import CoreKit
import Foundation

/// The provider list as a CoreKit `Repository`: rows in, rows out, keyed by the id the operator wrote.
public actor AIProviderRepository: RepositoryProtocol {

    public typealias ModelType = AIProviderEntry

    /// Rows in file order. An ARRAY and not a dictionary: the order is part of
    /// the configuration, and a dictionary would lose it on the way in.
    private var entries: [AIProviderEntry]
    /// The document these rows came from, for an error that must name it.
    private let source: String

    /// Holds a settings document already loaded and validated.
    public init(settings: AIProviderSettings, source: String = "the provider settings") {
        self.entries = settings.providers
        self.source = source
    }

    /// Loads the document the HOST chose, validating every address once (BR-AIL-18) and refusing the whole file on the
    /// first bad row.
    public static func loading(from url: URL) throws(AIKitError) -> AIProviderRepository {
        AIProviderRepository(settings: try AIProviderSettings.load(from: url), source: url.path)
    }

    /// The row stored under `id`.
    public func get(_ id: AIProviderEntry.EntryID) async throws -> AIProviderEntry {
        guard let entry = entries.first(where: { $0.id == id }) else {
            throw AIKitError.settings(
                file: source,
                entry: id,
                reason: "no [[providers]] row carries this id. Configured: "
                    + (entries.isEmpty ? "none" : entries.map(\.id).joined(separator: ", "))
            )
        }
        return entry
    }

    /// Every row, IN FILE ORDER.
    public func list() async throws -> [AIProviderEntry] { entries }

    /// Inserts or replaces the row under `id`.
    public func save(_ id: AIProviderEntry.EntryID, data: AIProviderEntry) async throws {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index] = data
        } else {
            entries.append(data)
        }
    }

    /// Removes the row under `id`.
    public func delete(_ id: AIProviderEntry.EntryID) async throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            _ = try await get(id)
            return
        }
        entries.remove(at: index)
    }

    /// The document these rows came from.
    public var fileName: String { source }

    /// Rows of one family, in file order.
    public func list(family: AIProviderFamily) -> [AIProviderEntry] {
        entries.filter { $0.family == family }
    }

    /// The rows as a settings document again, so a host can write them back.
    public func settings() -> AIProviderSettings {
        AIProviderSettings(providers: entries)
    }
}
