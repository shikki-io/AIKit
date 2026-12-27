import CoreKitTestSupport
import Foundation
import Testing
@testable import AIKit

/// Pins the Swift 6.2 manifest: the tools version, both approachable-concurrency features on every target, no
/// default isolation for a kit, no deployment target moved, and `@concurrent` on every heavy async boundary.
///
/// The values it protects are the ones most likely to be moved by accident later: a dependency asks for a newer
/// floor, somebody raises `.macOS(.v14)` to silence it, and iOS 17 devices quietly leave the support matrix.
/// Pinning the numbers keeps holding after the migration merges, which a one-time diff check does not.
@Suite("Swift 6.2 manifest ratchet")
struct Swift62ManifestRatchetTests {

    // MARK: - Reading the manifest

    private static func repositoryRoot() -> URL {
        TestPackagePaths.packageRoot()
    }

    private static func manifestLines() throws -> [String] {
        let url = Self.repositoryRoot().appending(path: "Package.swift")
        return try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines)
    }

    /// A line with its `//` comment removed, so a rule quoted in prose does not
    /// read as a declaration. Every scan below goes through this.
    private static func code(_ line: String) -> String {
        guard let marker = line.range(of: "//") else { return line }
        return String(line[line.startIndex..<marker.lowerBound])
    }

    /// Whether `text` has an unclosed `(` — the test for "this declaration
    /// continues on the next line".
    private static func hasOpenParenthesis(_ text: String) -> Bool {
        text.filter { $0 == "(" }.count > text.filter { $0 == ")" }.count
    }

    // MARK: - Tools version

    @Test("the manifest declares swift-tools-version 6.2")
    func theManifestDeclaresToolsVersion62() throws {
        let first = try Self.manifestLines().first ?? ""
        let declared = first
            .replacingOccurrences(of: "//", with: "")
            .replacingOccurrences(of: "swift-tools-version:", with: "")
            .trimmingCharacters(in: .whitespaces)
        #expect(
            declared == "6.2",
            """
            Package.swift line 1 declares tools-version '\(declared)', not 6.2.
            Every fleet package declares 6.2.
            """
        )
    }

    // MARK: - Approachable concurrency

    /// Both upcoming features, by the exact spelling the compiler accepts.
    ///
    /// The spelling matters more than it looks: `enableUpcomingFeature` takes a
    /// STRING, so a typo is not a compile error — SwiftPM passes the unknown
    /// name through and the feature is simply never enabled. A manifest can
    /// therefore claim approachable concurrency, build green, and have none of
    /// it. That is why this reads the names rather than trusting them.
    @Test("the shared settings list enables both upcoming features")
    func theSharedSettingsListDeclaresBothUpcomingFeatures() throws {
        let manifest = try Self.manifestLines().map(Self.code).joined(separator: "\n")
        for feature in ["NonisolatedNonsendingByDefault", "InferIsolatedConformances"] {
            #expect(
                manifest.contains(".enableUpcomingFeature(\"\(feature)\")"),
                """
                Package.swift does not enable the upcoming feature '\(feature)'.
                approachable concurrency is on in every target. A \
                misspelt feature name is accepted silently by SwiftPM, so this \
                is checked by text and not by the build going green.
                """
            )
        }
    }

    /// Every target declaration carries the shared settings list.
    ///
    /// The rule says "in every target", and SwiftPM has no package-wide
    /// `swiftSettings`, so the only way to honour it is one attachment per
    /// target. A target added later without it would inherit 6.0 concurrency
    /// semantics inside a 6.2 package, which is the silent half of this
    /// migration.
    @Test("every target attaches swift62Settings")
    func everyTargetCarriesTheApproachableConcurrencySettings() throws {
        let lines = try Self.manifestLines().map(Self.code)
        var declared = 0
        var missing: [String] = []

        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(".target(")
                || trimmed.hasPrefix(".testTarget(")
                || trimmed.hasPrefix(".executableTarget(")
            else { continue }
            declared += 1

            let indent = line.prefix(while: { $0 == " " }).count
            var body: [String] = []
            var cursor = index + 1
            while cursor < lines.count {
                let next = lines[cursor]
                let nextIndent = next.prefix(while: { $0 == " " }).count
                let closes = next.trimmingCharacters(in: .whitespaces).hasPrefix(")")
                if closes, nextIndent == indent { break }
                body.append(next)
                cursor += 1
            }

            let span = body.joined(separator: "\n")
            let name = span
                .components(separatedBy: .newlines)
                .first { $0.contains("name:") }?
                .components(separatedBy: "\"")
                .dropFirst().first
                ?? "target at line \(index + 1)"
            if !span.contains("swiftSettings: swift62Settings") {
                missing.append(String(name))
            }
        }

        #expect(
            declared == 17,
            """
            Found \(declared) target declarations, expected 17 (AIKit, \
            AIKitTestSupport, public-api-render, AIKitLiveTests, AIKitTests, \
            AIKitPublicSurfaceTests, AIKitMLX, AIKitMLXTests, AIKitImageCompare, \
            AIKitImageCompareTests, AIKitVision, AIKitVisionTestSupport, \
            AIKitVisionTests, AIKitVisionBenchmarkTests, AIKitAgentRunner, \
            AIKitAgentRunnerTests, AIKitConsumer). If a target was \
            added or removed deliberately, change this number WITH the \
            measurement — do not delete the check: a scanner that finds \
            nothing passes forever.
            """
        )
        #expect(
            missing.isEmpty,
            """
            Targets declared without `swiftSettings: swift62Settings`: \(missing).
            approachable concurrency is on in EVERY target, and \
            SwiftPM has no package-wide setting to inherit it from.
            """
        )
    }

    // MARK: - Default isolation

    /// AIKit is a kit, so it has no `defaultIsolation`.
    ///
    /// The rule splits the fleet: app UI modules take
    /// `.defaultIsolation(MainActor.self)`, kits and the CLI stay nonisolated
    /// by default. Nonisolated IS the default, so the rule is kept by the
    /// ABSENCE of a setting — which is exactly the kind of thing that gets
    /// "fixed" by someone copying an app's manifest. This states the absence
    /// out loud.
    @Test("a kit declares no default isolation")
    func aKitDeclaresNoDefaultIsolation() throws {
        let manifest = try Self.manifestLines().map(Self.code).joined(separator: "\n")
        #expect(
            !manifest.contains("defaultIsolation"),
            """
            Package.swift declares `defaultIsolation`. AIKit is a KIT \
            and stays nonisolated by default; only app UI modules \
            (WabiSabi, Maya, shikki-client) take .defaultIsolation(MainActor.self).
            """
        )
    }

    // MARK: - Deployment floors

    /// The tools version is a compiler requirement, not an OS one: moving it must not move a deployment floor.
    @Test("no deployment target moved with the tools version")
    func noDeploymentTargetMoved() throws {
        let manifest = try Self.manifestLines().map(Self.code).joined(separator: "\n")

        for platform in [".macOS(.v14)", ".iOS(.v17)"] {
            #expect(
                manifest.contains(platform),
                """
                Package.swift no longer declares \(platform).
                Moving to tools-version 6.2 must change no deployment target: \
                raising a floor here drops the devices the package supports today.
                """
            )
        }

        let declaredPlatforms = manifest
            .components(separatedBy: .newlines)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return trimmed.hasPrefix(".macOS(") || trimmed.hasPrefix(".iOS(")
                    || trimmed.hasPrefix(".tvOS(") || trimmed.hasPrefix(".watchOS(")
                    || trimmed.hasPrefix(".visionOS(")
            }
        #expect(
            declaredPlatforms.count == 4,
            """
            Package.swift declares \(declaredPlatforms.count) platforms, expected 4: \(declaredPlatforms).
            Raised from 2 by spec f8a3c2d9 W2, which ADDS tvOS 18 and visionOS 2. The loop above is the \
            half that still ratchets: it fails if macOS 14 or iOS 17 ever stops being declared, so a \
            floor cannot be raised to silence a dependency. Adding a platform widens support; raising \
            one drops devices, and only the second is what this suite was written to stop.
            """
        )
    }

    // MARK: - Concurrent boundaries

/// One async requirement, as the scanner read it off the page.
    private struct AsyncRequirement {
        let name: String
        /// 1-indexed, so a failure message can be pasted into an editor.
        let line: Int
        let isMarkedConcurrent: Bool
    }

    /// A declaration may wrap over several lines, so `async` on a later line
    /// still counts. It ends when its PARENTHESES balance — not when `async`
    /// turns up, which was the first version of this scanner and was wrong: a
    /// declaration with neither `->` nor `async` (`var id: String { get }`)
    /// swallowed the lines beneath it and borrowed the next one's `async`. That
    /// counted 14 requirements where there are 9, and credited `@concurrent` to
    /// the wrong declaration.
    private static func declaration(startingAt index: Int, in lines: [String]) -> String {
        var text = Self.code(lines[index]).trimmingCharacters(in: .whitespaces)
        var cursor = index + 1
        while Self.hasOpenParenthesis(text), cursor < lines.count, cursor < index + 12 {
            text += " " + Self.code(lines[cursor]).trimmingCharacters(in: .whitespaces)
            cursor += 1
        }
        return text
    }

    /// Split on the space, open paren AND colon, so `var status:` yields
    /// `status` and matches an exemption spelled without one.
    private static func requirementName(of declaration: String) -> String {
        String(
            declaration
                .components(separatedBy: CharacterSet(charactersIn: " (:"))
                .dropFirst()
                .first ?? ""
        )
    }

    /// `@concurrent` sits directly above the declaration, with only doc
    /// comments and blank lines allowed between.
    private static func isMarkedConcurrent(above index: Int, in lines: [String]) -> Bool {
        var back = index - 1
        while back >= 0 {
            let above = lines[back].trimmingCharacters(in: .whitespaces)
            guard above.hasPrefix("///") || above.isEmpty else { return above == "@concurrent" }
            back -= 1
        }
        return false
    }

    /// Every async REQUIREMENT in the file's protocol bodies. An extension's
    /// default implementation has a body and is not a requirement, so the walk
    /// tracks whether it is inside a protocol declaration.
    private static func asyncRequirements(in lines: [String]) -> [AsyncRequirement] {
        var found: [AsyncRequirement] = []
        var insideProtocol = false

        for (index, raw) in lines.enumerated() {
            let trimmed = Self.code(raw).trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("protocol ") || trimmed.hasPrefix("public protocol ") {
                insideProtocol = true
                continue
            }
            if insideProtocol, trimmed == "}" {
                insideProtocol = false
                continue
            }
            guard insideProtocol, trimmed.hasPrefix("func ") || trimmed.hasPrefix("var ") else { continue }

            let declaration = Self.declaration(startingAt: index, in: lines)
            guard declaration.contains("async") else { continue }
            found.append(
                AsyncRequirement(
                    name: Self.requirementName(of: declaration),
                    line: index + 1,
                    isMarkedConcurrent: Self.isMarkedConcurrent(above: index, in: lines)
                )
            )
        }
        return found
    }

    /// Async requirements that deliberately inherit the caller. Each one is
    /// here because it is CHEAP, not because it was awkward to mark.
    ///
    ///  * `AIProvider.status` returns a stored or constant value (the HTTP
    ///    provider answers `.ready`); it is async only so an actor-backed
    ///    provider can conform. Hopping to the global executor to read a flag
    ///    costs more than reading it.
    private static let callerInheritingByDesign: Set<String> = ["status"]

    /// The boundary protocols: the whole heavy surface an app reaches AIKit
    /// through.
    private static let boundaryProtocols = [
        "Sources/AIKit/Protocols/AIProvider.swift",
        "Sources/AIKit/Protocols/ModelRegistry.swift",
        "Sources/AIKit/Protocols/RuntimeEngine.swift",
    ]

    /// The heavy async boundaries of this package say `@concurrent`.
    ///
    /// This is the rule the migration exists for. Under
    /// `NonisolatedNonsendingByDefault` (SE-0461) a plain `nonisolated async`
    /// function runs on its CALLER's actor instead of hopping away, so a
    /// `@MainActor` ViewModel awaiting `AIProvider.complete(request:)` would
    /// run the reply's decode on the main actor — and `WireCodec` is
    /// synchronous, so there is no second suspension to save it. Under 6.0
    /// semantics the hop was free and nobody had to think about it; from 6.2 a
    /// function that must leave the caller has to say so.
    ///
    /// Scanned rather than asserted on types, because the failure mode is a
    /// requirement ADDED later without the attribute. The exemptions are
    /// listed, with reasons, in `callerInheritingByDesign`.
    @Test("every heavy async requirement on a boundary protocol is @concurrent")
    func heavyAsyncBoundariesAreMarkedConcurrent() throws {
        var checked = 0
        var unmarked: [String] = []

        for relative in Self.boundaryProtocols {
            let url = Self.repositoryRoot().appending(path: relative)
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines)
            let file = (relative as NSString).lastPathComponent

            for requirement in Self.asyncRequirements(in: lines)
                where !Self.callerInheritingByDesign.contains(requirement.name) {
                checked += 1
                if !requirement.isMarkedConcurrent {
                    unmarked.append("\(file):\(requirement.line) \(requirement.name)")
                }
            }
        }

        #expect(
            checked == 10,
            """
            Scanned \(checked) heavy async requirements, expected 10 \
            (AIProvider.complete/stream/warmUp, ModelRegistry x5, \
            RuntimeEngine.loadModel/unloadModel). A requirement was added or \
            removed: re-measure and change this number, and do NOT lower it to \
            make the suite pass — the count is what stops the scanner from \
            silently matching nothing.
            """
        )
        #expect(
            unmarked.isEmpty,
            """
            Async requirements on a boundary protocol with no `@concurrent`: \(unmarked).
            network, decoding, file and CPU-heavy work must leave the \
            caller's actor. If one of these is genuinely cheap, add it to \
            `callerInheritingByDesign` WITH the reason — do not delete this test.
            """
        )
    }

    // MARK: - Self-check

    /// The scanner read a real manifest and not an empty string.
    ///
    /// Every scan above is a text search, and a text search over nothing
    /// reports no offenders — the `0|0|0|0` silent pass. This is the check that
    /// the file was found, is the one we mean, and is not truncated.
    @Test("the scan read this repository's own manifest")
    func theScanReadTheManifest() throws {
        let lines = try Self.manifestLines()
        #expect(lines.count > 100, "Package.swift read as only \(lines.count) lines — wrong file, or truncated")
        let manifest = lines.joined(separator: "\n")
        #expect(manifest.contains("name: \"AIKit\""), "the manifest found is not AIKit's")
        #expect(manifest.contains("let swift62Settings: [SwiftSetting]"), "the shared settings list is gone")
    }
}
