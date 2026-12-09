import Foundation
import Testing
@testable import AIKit

/// Spec 4179a346 W4 — *"AIKit and shikki-plugin-api to 6.2"* — and the two
/// tests it declares: **T-62-04** (*no deployment target changed in any
/// migrated `Package.swift`*) and the manifest half of **T-62-03**.
///
/// WHY A TEST AND NOT A REVIEWER'S EYE. T-62-04 is written in the spec as a
/// *diff check*, which is a thing a human does once, at the moment of the
/// migration PR, and never again. The values it protects are the ones most
/// likely to be moved by accident later: a dependency asks for a newer floor,
/// somebody raises `.macOS(.v14)` to silence it, and iOS 17 devices quietly
/// leave the support matrix. Pinning the numbers is strictly stronger than
/// diffing them, because it keeps holding after the PR merges.
///
/// MEASURED AT THE BASE, so these are the spec's "unchanged" and not a number
/// invented here: `Package.swift` at 74b8afa — the commit this wave branched
/// from — declared `platforms: [.macOS(.v14), .iOS(.v17)]` under
/// `swift-tools-version: 6.0`. Only the tools version moved.
///
/// The fleet census (BR-62-06, W7 of the same spec, in `shi-archi`) checks the
/// tools version across all 68 packages. This suite is AIKit's own copy of the
/// rule, so the repo fails *its own* gate rather than only a fleet-wide script
/// that lands last and lives in another repository.
@Suite("Swift 6.2 manifest ratchet")
struct Swift62ManifestRatchetTests {

    // MARK: - Reading the manifest

    private static func repositoryRoot() -> URL {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while dir.pathComponents.count > 1 {
            if FileManager.default.fileExists(atPath: dir.appending(path: "Package.swift").path) {
                return dir
            }
            dir = dir.deletingLastPathComponent()
        }
        fatalError("no Package.swift above \(#filePath)")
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

    // MARK: - BR-62-01

    @Test("the manifest declares swift-tools-version 6.2 (BR-62-01)")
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
            BR-62-01: every fleet package declares 6.2, and the fleet census \
            (BR-62-06) refuses anything below it.
            """
        )
    }

    // MARK: - BR-62-02

    /// Both upcoming features, by the exact spelling the compiler accepts.
    ///
    /// The spelling matters more than it looks: `enableUpcomingFeature` takes a
    /// STRING, so a typo is not a compile error — SwiftPM passes the unknown
    /// name through and the feature is simply never enabled. A manifest can
    /// therefore claim approachable concurrency, build green, and have none of
    /// it. That is why this reads the names rather than trusting them.
    @Test("the shared settings list enables both upcoming features (BR-62-02)")
    func theSharedSettingsListDeclaresBothUpcomingFeatures() throws {
        let manifest = try Self.manifestLines().map(Self.code).joined(separator: "\n")
        for feature in ["NonisolatedNonsendingByDefault", "InferIsolatedConformances"] {
            #expect(
                manifest.contains(".enableUpcomingFeature(\"\(feature)\")"),
                """
                Package.swift does not enable the upcoming feature '\(feature)'.
                BR-62-02: approachable concurrency is on in every target. A \
                misspelt feature name is accepted silently by SwiftPM, so this \
                is checked by text and not by the build going green.
                """
            )
        }
    }

    /// Every target declaration carries the shared settings list.
    ///
    /// BR-62-02 says "in every target", and SwiftPM has no package-wide
    /// `swiftSettings`, so the only way to honour it is one attachment per
    /// target. A target added later without it would inherit 6.0 concurrency
    /// semantics inside a 6.2 package, which is the silent half of this
    /// migration.
    @Test("every target attaches swift62Settings (BR-62-02)")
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

            // The declaration runs to the line that closes it at the same
            // indentation — `),` or `)`. Read the name and the settings out of
            // that span, so one target's settings cannot be credited to the
            // target above it.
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
            declared == 8,
            """
            Found \(declared) target declarations, expected 8 (AIKit, \
            AIKitTestSupport, public-api-render, AIKitLiveTests, AIKitTests, \
            AIKitPublicSurfaceTests, AIKitMLX, AIKitMLXTests). If a target was \
            added or removed deliberately, change this number WITH the \
            measurement — do not delete the check: a scanner that finds \
            nothing passes forever.
            """
        )
        #expect(
            missing.isEmpty,
            """
            Targets declared without `swiftSettings: swift62Settings`: \(missing).
            BR-62-02: approachable concurrency is on in EVERY target, and \
            SwiftPM has no package-wide setting to inherit it from.
            """
        )
    }

    // MARK: - BR-62-04

    /// AIKit is a kit, so it has no `defaultIsolation`.
    ///
    /// BR-62-04 splits the fleet: app UI modules take
    /// `.defaultIsolation(MainActor.self)`, kits and the CLI stay nonisolated
    /// by default. Nonisolated IS the default, so the rule is kept by the
    /// ABSENCE of a setting — which is exactly the kind of thing that gets
    /// "fixed" by someone copying an app's manifest. This states the absence
    /// out loud.
    @Test("a kit declares no default isolation (BR-62-04)")
    func aKitDeclaresNoDefaultIsolation() throws {
        let manifest = try Self.manifestLines().map(Self.code).joined(separator: "\n")
        #expect(
            !manifest.contains("defaultIsolation"),
            """
            Package.swift declares `defaultIsolation`. BR-62-04: AIKit is a KIT \
            and stays nonisolated by default; only app UI modules \
            (WabiSabi, Maya, shikki-client) take .defaultIsolation(MainActor.self).
            """
        )
    }

    // MARK: - T-62-04

    /// The tools version is a COMPILER requirement, not an OS one — §1 of the
    /// spec says so, and this is the test that holds it.
    @Test("no deployment target moved with the tools version (T-62-04)")
    func noDeploymentTargetMoved() throws {
        let manifest = try Self.manifestLines().map(Self.code).joined(separator: "\n")

        // Measured at 74b8afa, this wave's base.
        for platform in [".macOS(.v14)", ".iOS(.v17)"] {
            #expect(
                manifest.contains(platform),
                """
                Package.swift no longer declares \(platform).
                T-62-04: moving to tools-version 6.2 must change NO deployment \
                target. The operator's reason for the migration was "our tools \
                work on our previous iOS versions" — raising a floor here \
                drops the devices that sentence was about.
                """
            )
        }

        // And nothing was ADDED either: two platforms at the base, two now. A
        // test that only checks presence would miss a third platform appearing.
        let declaredPlatforms = manifest
            .components(separatedBy: .newlines)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return trimmed.hasPrefix(".macOS(") || trimmed.hasPrefix(".iOS(")
                    || trimmed.hasPrefix(".tvOS(") || trimmed.hasPrefix(".watchOS(")
                    || trimmed.hasPrefix(".visionOS(")
            }
        #expect(
            declaredPlatforms.count == 2,
            "Package.swift declares \(declaredPlatforms.count) platforms, expected 2: \(declaredPlatforms)"
        )
    }

    // MARK: - BR-62-03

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
    @Test("every heavy async requirement on a boundary protocol is @concurrent (BR-62-03)")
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
            checked == 9,
            """
            Scanned \(checked) heavy async requirements, expected 9 \
            (AIProvider.complete/stream, ModelRegistry x5, \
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
            BR-62-03: network, decoding, file and CPU-heavy work must leave the \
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
