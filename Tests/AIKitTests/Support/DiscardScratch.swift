import CoreKit
import CoreKitTestSupport
import Foundation
import Testing

@testable import AIKit

/// Removes a test's scratch directory; a failure is recorded against the test.
func discardScratch(_ scratch: TestScratch, _ directory: URL) {
    do {
        try scratch.removeScratchDir(directory)
    } catch {
        Issue.record("scratch not removed: \(error)")
    }
}
