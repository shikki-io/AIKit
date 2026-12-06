import CoreKitTestSupport
import Foundation

/// Where AIKit's tests write: the package's own CoreKit `TestScratch` sandbox, never the OS temp directory.
let testScratchRoot: URL = {
    let root = TestScratch.forPackage().scratchRoot(scope: "aikit-tests")
    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    } catch {
        fatalError("the test scratch root could not be created: \(error)")
    }
    return root
}()
