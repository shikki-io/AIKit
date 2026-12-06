import Foundation
import Logging

/// File reads where "nothing there" is an answer and every other failure is an error.
extension FileManager {
    /// The attributes of the item at `path`; nil when nothing is there.
    func attributesIfPresent(atPath path: String) throws -> [FileAttributeKey: Any]? {
        do {
            return try attributesOfItem(atPath: path)
        } catch where Self.isAbsence(error) {
            return nil
        }
    }

    /// The entries of `directory`; none when the directory is not there.
    func contentsIfPresent(of directory: URL) throws -> [URL] {
        do {
            return try contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch where Self.isAbsence(error) {
            return []
        }
    }

    /// Removes a leftover. A failure is logged and not raised, because the caller already has its own outcome to
    /// report.
    func discardLeftover(at url: URL) {
        do {
            try removeItem(at: url)
        } catch where Self.isAbsence(error) {
            return
        } catch {
            Logger(label: "aikit.files").error("A leftover file could not be removed: \(url.path): \(error)")
        }
    }

    static func isAbsence(_ error: any Error) -> Bool {
        guard let code = (error as? CocoaError)?.code else { return false }
        return code == .fileNoSuchFile || code == .fileReadNoSuchFile
    }
}
