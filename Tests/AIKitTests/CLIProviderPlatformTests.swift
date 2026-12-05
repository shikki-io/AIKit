import CoreKit
import Foundation
import Testing

@testable import AIKit

#if canImport(ShellKit)
    import ShellKit
#endif

@Suite("The CLI provider family, on every platform")
struct CLIProviderPlatformTests {

    @Test("The family resolves to available or unavailable(platform:), and nothing else")
    func availabilityIsTyped() {
        switch CLIProviderFamily.availability {
        case .available:
            #expect(CLIProviderFamily.isAvailable)
            #expect([HostPlatform.macOS, .linux].contains(HostPlatform.current))
        case .unavailable(let platform):
            #expect(CLIProviderFamily.isAvailable == false)
            #expect(platform == HostPlatform.current)
            #expect([HostPlatform.iOS, .windows, .other].contains(platform))
        }
    }

    @Test("requireAvailable either returns or throws the typed case")
    func requireAvailableMatchesAvailability() {
        do {
            try CLIProviderFamily.requireAvailable()
            #expect(CLIProviderFamily.isAvailable, "requireAvailable returned on a host with no ShellKit")
        } catch let error as CLIProviderError {
            #expect(error == .unavailable(platform: HostPlatform.current))
            #expect(CLIProviderFamily.isAvailable == false)
        } catch {
            Issue.record("requireAvailable threw an untyped error: \(error)")
        }
    }

    @Test("The error names the platform and says what to do instead")
    func errorDescriptionNamesThePlatform() throws {
        let error = CLIProviderError.unavailable(platform: .iOS)
        let description = try #require(error.errorDescription)
        #expect(description.contains("iOS"))
        #expect(description.contains("on-device"))
    }

    @Test("Every family names the executables it may run")
    func familiesNameTheirExecutables() {
        #expect(CLIProviderFamily.allCases.count == 2)
        #expect(CLIProviderFamily.whisperCLI.executables == [.whisperCLI, .whisperCPP])
        #expect(CLIProviderFamily.subprocess.executables.isEmpty)
    }

    @Test("An executable is a name, and its file name follows the host")
    func executableFileName() {
        #if os(Windows)
            #expect(HostExecutable.whisperCLI.fileName == "whisper-cli.exe")
            #expect(HostExecutable.python3.fileName == "python3.exe")
        #else
            #expect(HostExecutable.whisperCLI.fileName == "whisper-cli")
            #expect(HostExecutable.python3.fileName == "python3")
        #endif
        #expect(HostExecutable.whisperCLI.rawValue == "whisper-cli")
        #expect(HostExecutable.whisperCPP.rawValue == "whisper-cpp")
    }

    @Test("A path is composed from components, never interpolated")
    func urlIsComposed() {
        let directory = URL(fileURLWithPath: HostBinary.homebrewDirectory)
        let url = HostExecutable.whisperCLI.url(in: directory)

        #expect(url.lastPathComponent == HostExecutable.whisperCLI.fileName)
        #expect(url.deletingLastPathComponent().path == directory.path)
        #expect(url.isFileURL)
        #expect(url.pathComponents.contains("homebrew"))
        #expect(url.pathComponents.last == HostExecutable.whisperCLI.fileName)
    }

    #if canImport(ShellKit)
        @Test("PATH splits on the host separator and drops empty entries")
        func searchPathsSplits() {
            let raw = [HostBinary.systemDirectory, "", HostBinary.homebrewDirectory]
                .joined(separator: String(PlatformPaths.searchPathSeparator))

            #expect(WhisperCLIProvider.pathEntries(raw) == [HostBinary.systemDirectory, HostBinary.homebrewDirectory])
            #expect(WhisperCLIProvider.pathEntries("").isEmpty)
        }
    #endif

    @Test("resolve finds an executable, prefers the first name, and skips a plain file")
    func resolvePrefersAndSkips() throws {
        let directory = try TempDirectory()

        #expect(HostExecutable.resolve([.whisperCLI, .whisperCPP], in: [directory.url]) == nil)

        let legacy = try directory.executable(named: HostExecutable.whisperCPP.fileName)
        #expect(HostExecutable.resolve([.whisperCLI, .whisperCPP], in: [directory.url]) == legacy.path)

        let current = try directory.executable(named: HostExecutable.whisperCLI.fileName)
        #expect(HostExecutable.resolve([.whisperCLI, .whisperCPP], in: [directory.url]) == current.path)
    }

    @Test("A non-executable file of the right name is not the binary")
    func resolveSkipsNonExecutable() throws {
        let directory = try TempDirectory()
        _ = try directory.file(named: HostExecutable.whisperCLI.fileName, contents: "just text")
        #expect(HostExecutable.resolve([.whisperCLI], in: [directory.url]) == nil)
    }

    @Test("An earlier directory wins over a better name in a later one")
    func earlierDirectoryWins() throws {
        let first = try TempDirectory()
        let second = try TempDirectory()
        let legacyFirst = try first.executable(named: HostExecutable.whisperCPP.fileName)
        _ = try second.executable(named: HostExecutable.whisperCLI.fileName)

        #expect(
            HostExecutable.resolve([.whisperCLI, .whisperCPP], in: [first.url, second.url])
                == legacyFirst.path
        )
    }

    @Test("resolve tolerates a directory that does not exist")
    func resolveToleratesMissingDirectory() {
        let absent = URL(fileURLWithPath: "/nonexistent-aikit-w25-\(UUID().uuidString)")
        #expect(HostExecutable.resolve([.whisperCLI], in: [absent]) == nil)
    }

    #if canImport(ShellKit)

        @Test("WhisperCLIProvider's binary names come from HostExecutable")
        func whisperNamesComeFromTheTable() {
            #expect(WhisperCLIProvider.executables == CLIProviderFamily.whisperCLI.executables)
            #expect(WhisperCLIProvider.binaryNames == CLIProviderFamily.whisperCLI.executables.map(\.fileName))
        }

        @Test("The default weights directories are composed, not spelled")
        func weightsDirectoriesAreComposed() throws {
            let directories = WhisperCLIProvider.defaultWeightsDirectories
            #expect(directories.count == 2)

            let components = try #require(directories.first).pathComponents
            #expect(components.contains(".local"))
            #expect(components.contains("share"))
            #expect(components.contains("whisper-cpp"))
            #expect(components.last == "models")
            #expect(components.first == PathSeparator.posix.rawValue)
            #expect(components.dropFirst().contains(where: { $0.contains(PathSeparator.posix.rawValue) }) == false)

            let fallback = try #require(directories.last).pathComponents
            #expect(fallback.contains(".aikit"))
            #expect(fallback.last == "whisper-models")
        }

    #endif

    /// A directory that lives for one test and takes its files with it.
    final class TempDirectory {
        let url: URL

        init() throws {
            url = testScratchRoot
                .appending(path: "aikit-w25-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit { FileManager.default.discardLeftover(at: url) }

        @discardableResult
        func file(named name: String, contents: String) throws -> URL {
            let fileURL = url.appending(path: name)
            try Data(contents.utf8).write(to: fileURL)
            return fileURL
        }

        @discardableResult
        func executable(named name: String) throws -> URL {
            let fileURL = try file(named: name, contents: "#!/bin/sh\nexit 0\n")
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: fileURL.path
            )
            return fileURL
        }
    }
}
