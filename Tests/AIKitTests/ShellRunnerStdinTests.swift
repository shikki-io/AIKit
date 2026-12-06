import CoreKit
import Foundation
import Testing
@testable import AIKit

#if os(macOS)
    /// Covers the descriptor ``ShellRunner`` hands a child as stdin.
    @Suite("ShellRunner stdin", .timeLimit(.minutes(1)))
    struct ShellRunnerStdinTests {

        /// Reports whether the child's stdin is a character device, and whether
        /// it accepts a write — `/dev/null` answers `chardev` and `writable`.
        private static let probe = """
            test -c /dev/stdin && echo chardev || echo notchardev
            (echo probe > /dev/stdin) 2>/dev/null && echo writable || echo notwritable
            """

        @Test("run gives the child the null device as stdin")
        func runUsesNullDevice() async throws {
            let result = try await ShellRunner.run(HostBinary.sh, arguments: ["-c", Self.probe])

            #expect(result.exitCode == 0)
            #expect(result.stdout.contains("chardev"), "child stdin: \(result.stdout)")
            #expect(!result.stdout.contains("notchardev"), "child stdin: \(result.stdout)")
            #expect(result.stdout.contains("writable"), "child stdin: \(result.stdout)")
            #expect(!result.stdout.contains("notwritable"), "child stdin: \(result.stdout)")
        }

        @Test("stream gives the child the null device as stdin")
        func streamUsesNullDevice() async throws {
            let lines = LockedState<[String]>([])

            let result = try await ShellRunner.stream(HostBinary.sh, arguments: ["-c", Self.probe]) { line in
                lines.withLock { $0.append(line) }
            }

            #expect(result.exitCode == 0)
            let collected = lines.withLock { $0 }.joined(separator: "\n")
            #expect(collected.contains("chardev"), "child stdin: \(collected)")
            #expect(!collected.contains("notchardev"), "child stdin: \(collected)")
        }

        @Test("run leaves the child's stdin at EOF")
        func runStdinReadsEmpty() async throws {
            let result = try await ShellRunner.run(HostBinary.sh, arguments: ["-c", "wc -c"])

            #expect(result.exitCode == 0)
            #expect(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "0")
        }

        @Test("commandExists still answers with stdin closed")
        func commandExistsUnaffected() {
            #expect(ShellRunner.commandExists("sh"))
            #expect(!ShellRunner.commandExists("aikit-no-such-binary-\(UUID().uuidString)"))
        }
    }
#endif
