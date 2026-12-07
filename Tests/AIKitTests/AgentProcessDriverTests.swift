#if canImport(ShellKit)
import CoreKit
import Foundation
import ShellKit
import Testing

@testable import AIKit

private final class RecordingTracker: AgentProcessTracking, Sendable {
    private let events = LockedState<[String]>([])
    var recorded: [String] { events.withLock { $0 } }

    func didSpawn(pid: Int32, label: String) async {
        events.withLock { $0.append("spawn:\(pid):\(label)") }
    }

    func didExit(pid: Int32) async {
        events.withLock { $0.append("exit:\(pid)") }
    }
}

private func launch(
    _ script: String, tracker: RecordingTracker, timeout: TimeInterval = 20
) async throws -> SpawnedAgentProcess {
    try await AgentProcessDriver.launch(
        AgentProcessLaunch(
            argv: [NSString.path(withComponents: [NSOpenStepRootDirectory(), "bin", "sh"]), "-c", script], workingDirectory: NSTemporaryDirectory(),
            environment: nil, timeout: timeout, label: "agent-test"),
        tracker: tracker)
}

@Suite("AgentProcessDriver — launching an agent CLI")
struct AgentProcessDriverTests {

    @Test("the child's stdin is the null device, not the parent's fd 0")
    func childStdinIsTheNullDevice() async throws {
        let tracker = RecordingTracker()
        let spawned = try await launch(
            "if [ /dev/stdin -ef /dev/null ]; then echo null; else echo inherited; fi", tracker: tracker)
        let result = try #require(await spawned.outcome())
        #expect(String(bytes: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "null")
    }

    @Test("the pid is reported once and the completion carries the finished child's output")
    func completionCarriesTheResult() async throws {
        let tracker = RecordingTracker()
        let spawned = try await launch("echo hello; exit 3", tracker: tracker)
        #expect(spawned.pid > 0)
        let result = try #require(await spawned.outcome())
        #expect(result.exitCode == 3)
        #expect(String(bytes: result.stdout, encoding: .utf8)?.contains("hello") == true)
        #expect(spawned.isRunning() == false)
    }

    @Test("the tracker hears one spawn with the pid and label, then one exit")
    func trackerSeesSpawnThenExit() async throws {
        let tracker = RecordingTracker()
        let spawned = try await launch("true", tracker: tracker)
        _ = await spawned.outcome()
        #expect(tracker.recorded == ["spawn:\(spawned.pid):agent-test", "exit:\(spawned.pid)"])
    }

    @Test("a launch that cannot start surfaces the failure and never tracks a pid")
    func launchFailureSurfaces() async throws {
        let tracker = RecordingTracker()
        await #expect(throws: (any Error).self) {
            _ = try await AgentProcessDriver.launch(
                AgentProcessLaunch(
                    argv: ["/nonexistent/agent-cli"], workingDirectory: NSTemporaryDirectory(),
                    environment: nil, timeout: 5, label: "missing"),
                tracker: tracker)
        }
        #expect(tracker.recorded.isEmpty)
    }

    @Test("a child that outlives its deadline is stopped and the outcome says it was lost")
    func deadlineStopsTheChild() async throws {
        let tracker = RecordingTracker()
        let spawned = try await launch("sleep 30", tracker: tracker, timeout: 1)
        let result = await spawned.outcome()
        #expect(result == nil)
        #expect(spawned.isRunning() == false)
    }
}
#endif
