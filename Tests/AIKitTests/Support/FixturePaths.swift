import CoreKit
import Foundation

/// An absolute POSIX path for a fixture that nothing reads from or writes to.
func fixturePath(_ components: String...) -> String {
    PathSeparator.posix.rawValue + fixtureRelativePath(components)
}

/// `components` joined as a relative path or a provider id.
func fixtureRelativePath(_ components: [String]) -> String {
    components.joined(separator: PathSeparator.posix.rawValue)
}

/// A server address followed by a route.
func fixtureAddress(_ root: String, _ components: String...) -> String {
    fixtureRelativePath([root] + components)
}

/// The host binaries the tests name.
enum HostBinary {
    static let sh = fixturePath("bin", "sh")
    static let echo = fixturePath("bin", "echo")
    static let python3 = fixturePath("usr", "bin", "python3")
    static let homebrewDirectory = fixturePath("opt", "homebrew", "bin")
    static let systemDirectory = fixturePath("usr", "bin")
    static let whisper = fixturePath("opt", "homebrew", "bin", "whisper-cli")
}
