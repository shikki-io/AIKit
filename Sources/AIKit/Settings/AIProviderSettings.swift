import CoreKit
import Foundation

/// The provider list as the operator wrote it: a `[[providers]]` array, in file order.
public struct AIProviderSettings: Sendable, Equatable, Codable {

    /// Key under which the loader puts the settings file's name on the decoder, so a row that fails three levels down
    /// still names the file the operator has to edit.
    public static let fileNameKey = CodingUserInfoKey(rawValue: "AIKit.settingsFileName")!

    /// Every configured provider, IN FILE ORDER.
    public let providers: [AIProviderEntry]

    public init(providers: [AIProviderEntry]) {
        self.providers = providers
    }

    /// Reads a settings document from disk.
    public static func load(from url: URL) throws(AIKitError) -> AIProviderSettings {
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw .settings(file: url.path, entry: nil, reason: "it could not be read: \(error.localizedDescription)")
        }
        return try parse(toml: text, file: url.path)
    }

    /// Reads a settings document from TOML text.
    public static func parse(
        toml: String, file: String, codec: any TOMLCoding = TOMLCoder.resolved()
    ) throws(AIKitError) -> AIProviderSettings {
        do {
            let settings = try codec.decode(
                AIProviderSettings.self, from: toml, userInfo: [fileNameKey: file]
            )
            try settings.refuseDuplicateIDs(file: file)
            return settings
        } catch let error as AIKitError {
            throw error
        } catch let error as TOMLCodingError {
            throw .settings(file: file, entry: nil, reason: error.settingsReason)
        } catch {
            throw .settings(file: file, entry: nil, reason: "\(error)")
        }
    }

    /// Refuses a document with two rows under one id.
    /// The document these rows are written as; ``parse(toml:file:)`` reads it back.
    public func toml(codec: any TOMLCoding = TOMLCoder.resolved()) throws(AIKitError) -> String {
        do {
            return try codec.encode(self)
        } catch {
            throw .settings(file: "the encoded settings", entry: nil, reason: "\(error)")
        }
    }

    /// Replaces the file at `url` with ``toml()``. Comments a human wrote in that file are not kept.
    public func write(to url: URL) throws(AIKitError) {
        let document = try toml()
        do {
            try document.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            throw .settings(file: url.path, entry: nil, reason: "it could not be written: \(error.localizedDescription)")
        }
    }

    private func refuseDuplicateIDs(file: String) throws(AIKitError) {
        var seen: Set<AIProviderEntry.EntryID> = []
        for entry in providers {
            guard seen.insert(entry.id).inserted else {
                throw .settings(
                    file: file,
                    entry: entry.id,
                    reason: "two [[providers]] rows carry this id; an id names one provider"
                )
            }
        }
    }

    /// The entry with this id, or nil.
    public func entry(id: AIProviderEntry.EntryID) -> AIProviderEntry? {
        providers.first { $0.id == id }
    }

    /// Every entry of one family, in file order.
    public func entries(family: AIProviderFamily) -> [AIProviderEntry] {
        providers.filter { $0.family == family }
    }
}

// MARK: - TOMLCodingError

extension TOMLCodingError {

    /// The operator-facing half of an `AIKitError.settings` reason.
    ///
    /// Only a `syntax` failure means "this is not valid TOML" — a `typeMismatch` or a `keyNotFound` is valid TOML
    /// saying the wrong thing, and calling that a parse error sends the operator looking for a missing bracket.
    /// The previous wording came from TOMLKit's `TOMLParseError` and covered only the first case; the line and
    /// column are new, and are the part an operator can actually act on.
    var settingsReason: String {
        switch self {
        case .syntax(let line, let column, let message):
            "it is not valid TOML: line \(line), column \(column): \(message)"
        default:
            "\(self)"
        }
    }
}
