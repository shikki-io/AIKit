import CoreKitTestSupport
import Foundation
import Testing

@Suite("Process launch ratchet")
struct ProcessLaunchRatchetTests {

    /// Bare `Process()` sites allowed in `Sources/` per path under it. Shrink-only, and empty: every launch goes
    /// through a ShellKit wrapper.
    static let allowance: [String: Int] = [:]

    /// Counts bare `Process()` constructions per `.swift` path below `directory`, relative to it.
    static func bareProcessCounts(in directory: URL) throws -> [String: Int] {
        let pattern = try NSRegularExpression(pattern: #"(?<![A-Za-z0-9_.])Process\(\)"#)
        var counts: [String: Int] = [:]
        let subpaths = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
        for subpath in subpaths where subpath.hasSuffix(".swift") {
            let text = try String(contentsOf: directory.appending(path: subpath), encoding: .utf8)
            let hits = pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
            if hits > 0 { counts[subpath] = hits }
        }
        return counts
    }

    @Test("No bare Process() in Sources/ outside the shrink-only allowance")
    func noBareProcessOutsideAllowance() throws {
        let found = try Self.bareProcessCounts(in: TestPackagePaths.packageRoot().appending(path: "Sources"))
        #expect(found == Self.allowance, "bare Process() sites: \(found.sorted { $0.key < $1.key })")
    }
}
