import CoreKitTestSupport
import Foundation
import Testing
import TOMLKit

/// One `[[scopes]]` entry, reduced to the two fields this rule needs.
private struct RegistryScope: Decodable {
    let name: String
    let prePrDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case name
        case prePrDefault = "pre_pr_default"
    }
}

/// The `.kagami/scopes.override.toml` document.
private struct Registry: Decodable {
    let scopes: [RegistryScope]
}

@Suite("The CI gate runs every scope the registry declares (PR #18 review)")
struct CIScopeCoverageTests {

    /// The package root, from this file's own path — never a CWD, which under
    /// `swift test` is the caller's and not the package's.
    private static let packageRoot = TestPackagePaths.packageRoot()

    /// Scope names the registry declares, split into the ones a gate must run
    /// and the ones that are opt-in by their own declaration.
    private static func declaredScopes() throws -> (gated: Set<String>, optIn: Set<String>) {
        let url = packageRoot.appending(path: ".kagami/scopes.override.toml")
        let text = try String(contentsOf: url, encoding: .utf8)
        let registry = try TOMLDecoder().decode(Registry.self, from: text)
        #expect(registry.scopes.count >= 5, "the registry decoded \(registry.scopes.count) scopes — the file or the decode is wrong, not the gate")
        var gated: Set<String> = []
        var optIn: Set<String> = []
        for scope in registry.scopes {
            if scope.prePrDefault == false { optIn.insert(scope.name) } else { gated.insert(scope.name) }
        }
        return (gated, optIn)
    }

    /// Every scope named in a `kagami test --scope <list>` command in the
    /// macOS pipeline.
    private static func scopesGatedByCI() throws -> Set<String> {
        let url = packageRoot.appending(path: ".woodpecker/macos-build.yml")
        let text = try String(contentsOf: url, encoding: .utf8)
        var found: Set<String> = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), line.contains("kagami test"), line.contains("--scope") else { continue }
            let fields = line.split(separator: " ").map(String.init)
            guard let index = fields.firstIndex(of: "--scope"), index + 1 < fields.count else { continue }
            for name in fields[index + 1].split(separator: ",") {
                found.insert(String(name).trimmingCharacters(in: .whitespaces))
            }
        }
        return found
    }

    @Test("every declared scope without pre_pr_default = false is named in the macOS pipeline")
    func theGateCoversTheRegistry() throws {
        let (gated, optIn) = try Self.declaredScopes()
        let inCI = try Self.scopesGatedByCI()

        #expect(!inCI.isEmpty, "no `kagami test --scope` command found in .woodpecker/macos-build.yml — the scan is reading the wrong file or the wrong command")

        let missing = gated.subtracting(inCI).sorted()
        #expect(
            missing.isEmpty,
            """
            these scopes are declared in .kagami/scopes.override.toml but no \
            `kagami test --scope` line in .woodpecker/macos-build.yml runs them: \
            \(missing.joined(separator: ", ")). Add them to a step's --scope list, \
            or declare `pre_pr_default = false` on the scope with the reason it \
            cannot run on a CI agent.
            """
        )

        let unknown = inCI.subtracting(gated).subtracting(optIn).sorted()
        #expect(
            unknown.isEmpty,
            "the macOS pipeline names scopes the registry does not declare: \(unknown.joined(separator: ", "))"
        )
    }

    @Test("the live scopes and the benchmark scope are the only ones the gate leaves out, and they say why")
    func onlyTheLiveScopesAreOptIn() throws {
        let (_, optIn) = try Self.declaredScopes()
        #expect(
            optIn == ["AIKitLive", "AIKitVoiceLive", "AIKitMLX", "AIKitVision", "AIKitVisionBench"],
            """
            the set of opt-in (`pre_pr_default = false`) scopes changed to \
            \(optIn.sorted().joined(separator: ", ")). AIKitLive needs a running LM \
            Studio server and AIKitVoiceLive needs an audio loopback, so neither can \
            run on a CI agent; AIKitMLX and AIKitVision need the selected Xcode's \
            MetalToolchain, so they are opt-in for a laptop but ARE gated in CI beside \
            AIKitPublicSurface, which builds AIKitMLX too. AIKitVisionBench holds the \
            wall-clock benchmarks, which record a latency and never gate it: a timing \
            threshold on a shared agent fails on load, not on a defect. A new entry \
            here needs the same kind of reason written down.
            """
        )
    }
}
