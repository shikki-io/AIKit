import CoreKitTestSupport
import Foundation
import Testing

@Suite("The package's environment keys are cases of one type (PR #18 review)")
struct LiveEnvKeyRatchetTests {

    @Test("No AIKIT_ key is spelled outside its key enum")
    func keysHaveOneHome() throws {
        let root = TestPackagePaths.packageRoot()
        let literal = try Regex(#""AIKIT_[A-Z0-9_]+""#)
        var offenders: [String] = []
        var scanned = 0
        for tree in ["Sources", "Tests"] {
            let directory = root.appending(path: tree, directoryHint: .isDirectory)
            let enumerator = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                scanned += 1
                guard !["LiveTestEnvKey.swift", "MLXRuntimeEnvKey.swift"].contains(url.lastPathComponent) else { continue }
                if try String(contentsOf: url, encoding: .utf8).contains(literal) {
                    offenders.append(url.lastPathComponent)
                }
            }
        }
        #expect(scanned > 0)
        #expect(offenders.isEmpty, "AIKIT_ keys spelled outside their key enum: \(offenders.sorted())")
    }
}
