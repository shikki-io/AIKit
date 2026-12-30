import CoreKit
import CoreKitTestSupport
import Foundation
import Testing

/// T-AIL-38, W19 of spec ai-layer-aikit-core-2026-10-31: AIKit builds on the packages the fleet ships today, before the
/// AIWire rework (W20-W26) builds on them.
@Suite("Fleet packages in the manifest (W19)")
struct FleetPackagesManifestTests {

    /// One fleet dependency as the manifest must declare it: the canonical URL
    /// and the `from:` floor.
    struct Requirement: Sendable, CustomTestStringConvertible {
        let identity: String
        let url: String
        let floor: String

        var testDescription: String { "\(identity) \(url) from \(floor)" }
    }

    /// RAISED with a measurement, which is the only reason a floor in this table ever moves. `git ls-remote --tags` on
    /// each canonical URL: NetKit `v3.2.0` and CoreKit `0.19.0` (2026-11-14), ShellKit `v0.13.0` (2026-12-11, the first
    /// release on Swift 6.2), SwiftMCP `0.15.0` (2026-12-24, the release that first carries `MCPStdioToolClient`),
    /// ShellKit `0.20.0` (2026-12-27 09:03, the release that first carries
    /// `ShellError.unsupportedPlatform`): MEASURED by reading
    /// `Sources/ShellKit/ShellExecutor.swift` at each tag v0.16.0...v0.20.0 — absent
    /// in 0.16-0.19, present in 0.20.0 — and confirmed latest with
    /// `gh release list --repo shikki-io/ShellKit`. AIKit's ShellRunner switches
    /// exhaustively over `ShellError`, so handling that case REQUIRES the floor:
    /// at 0.15.0 the manifest claimed a compatibility the code no longer has.
    /// NetKit `v3.5.0` (2026-12-25, "one lock primitive for the fleet" — the newest release at the time of the
    /// bump, confirmed with `gh release list --repo obyw-one/NetKit`, not merely the next version number).
    /// RAISED 2026-12-26, each confirmed the NEWEST release with `gh release list --repo <owner>/<repo>`, which is the
    /// fleet rule ("from: the latest release", not merely a higher number): CoreKit `0.25.0` (2026-12-25, tracked-work
    /// facts plane + five deprecations cleared), ShellKit `v0.19.0` (2026-12-26), SwiftMCP `0.19.0` (2026-12-26, one
    /// schema derivation reachable without being a tool).
    /// RAISED 2026-12-30: SwiftMCP `0.20.0` (2026-12-29, confirmed the newest with
    /// `gh release list --repo obyw-one/SwiftMCP`). This one is a REPAIR the package cannot ship without, not a
    /// routine follow-the-latest bump: 0.16.0 through 0.19.0 put an unconditional `import CryptoKit` in
    /// `SwiftMCPCore/ResultPointer.swift`, and CryptoKit does not exist on Linux — so AIKit's Linux pipeline failed
    /// in its dependency, not its own sources, from the 26th (Woodpecker pipelines 227-229, log of 229 step 8258).
    /// MEASURED at the tag before trusting the notes: `ResultPointer.swift` at 0.20.0 imports
    /// `enum CoreKit.ContentHash` in its place, no file under `Sources/` imports CryptoKit any more, and
    /// `ContentHash` is already present in the CoreKit 0.25.0 this table pins, so the repair costs no second bump.
    static let requirements: [Requirement] = [
        Requirement(identity: "netkit", url: "https://github.com/obyw-one/NetKit.git", floor: "3.5.0"),
        Requirement(identity: "corekit", url: "https://github.com/obyw-one/CoreKit.git", floor: "0.25.0"),
        Requirement(identity: "shellkit", url: "https://github.com/shikki-io/ShellKit", floor: "0.20.0"),
        Requirement(identity: "tomlkit", url: "https://github.com/LebJe/TOMLKit.git", floor: "0.6.0"),
        Requirement(identity: "swiftmcp", url: "https://github.com/obyw-one/SwiftMCP.git", floor: "0.20.0"),
    ]

    private static let packageRoot = TestPackagePaths.packageRoot()

    private static func manifest() throws -> String {
        try String(contentsOf: packageRoot.appending(path: "Package.swift"), encoding: .utf8)
    }

    private static func resolved() throws -> String {
        try String(contentsOf: packageRoot.appending(path: "Package.resolved"), encoding: .utf8)
    }

    @Test("Each fleet package is declared at its canonical URL with a from: floor", arguments: requirements)
    func declaresTheFleetPackage(_ requirement: Requirement) throws {
        let manifest = try Self.manifest()
        let declaration = ".package(url: \"\(requirement.url)\", from: \"\(requirement.floor)\")"
        #expect(manifest.contains(declaration), "Package.swift must declare \(declaration)")
    }

    @Test("Package.resolved pins each fleet package at its floor or above", arguments: requirements)
    func resolvesTheFleetPackage(_ requirement: Requirement) throws {
        let data = try Data(contentsOf: Self.packageRoot.appending(path: "Package.resolved"))
        let lock = try JSONCodec().decode(ResolvedFile.self, from: data)
        let pin = try #require(
            lock.pins.first { $0.identity == requirement.identity },
            "Package.resolved has no pin for \(requirement.identity)"
        )
        #expect(pin.location == requirement.url, "\(requirement.identity) resolves from \(pin.location)")
        let version = try #require(pin.state.version, "\(requirement.identity) is not pinned to a version")
        #expect(
            Self.isAtLeast(version, requirement.floor),
            "\(requirement.identity) resolved \(version), below \(requirement.floor)"
        )
    }

    @Test("No FJ-Studios URL is left in the package")
    func noFJStudios() throws {
        #expect(!(try Self.manifest()).contains("FJ-Studios"))
        #expect(!(try Self.resolved()).contains("FJ-Studios"))
    }

    @Test("ShellKit is linked only where Process exists, never on iOS (BR-AIL-02)")
    func shellKitIsPlatformConditioned() throws {
        let manifest = try Self.manifest()
        let uses = manifest.components(separatedBy: "\n")
            .filter { $0.contains(".product(name: \"ShellKit\"") }
        #expect(!uses.isEmpty, "the AIKit target still links ShellKit on macOS")
        for use in uses {
            #expect(use.contains("condition: .when(platforms: [.macOS, .linux])"), "unconditioned: \(use)")
        }
    }

    @Test("The AIKit target links CoreKit and TOMLKit, so the iOS gate proves they build")
    func aiKitTargetLinksTheNewPackages() throws {
        let manifest = try Self.manifest()
        #expect(manifest.contains(".product(name: \"CoreKit\", package: \"CoreKit\")"))
        #expect(manifest.contains(".product(name: \"TOMLKit\", package: \"TOMLKit\")"))
    }

    private struct ResolvedFile: Decodable {
        let pins: [Pin]
    }

    private struct Pin: Decodable {
        let identity: String
        let location: String
        let state: State
    }

    private struct State: Decodable {
        let version: String?
    }

    private static func isAtLeast(_ version: String, _ floor: String) -> Bool {
        let parts = { (value: String) in
            value.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let lhs = parts(version)
        let rhs = parts(floor)
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        return true
    }
}
