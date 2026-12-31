import CoreKitTestSupport
import Foundation
import Testing
@testable import AIKit

/// Pins the Swift 6.2 manifest: tools version, both approachable-concurrency features on every
/// target, no default isolation, no moved deployment target, `@concurrent` on heavy async boundaries.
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

    /// A declaration may wrap over several lines, so `async` on a later line still counts.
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

    /// Every async REQUIREMENT in the file's protocol bodies.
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

    /// Async requirements that deliberately inherit the caller. Each one is here because it is
    /// CHEAP, not because it was awkward to mark.
    private static let callerInheritingByDesign: Set<String> = ["status"]

    /// The boundary protocols: the whole heavy surface an app reaches AIKit
    /// through.
    private static let boundaryProtocols = [
        "Sources/AIKit/Protocols/AIProvider.swift",
        "Sources/AIKit/Protocols/ModelRegistry.swift",
        "Sources/AIKit/Protocols/RuntimeEngine.swift",
    ]

    /// The heavy async boundaries of this package say `@concurrent`.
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
    @Test("the scan read this repository's own manifest")
    func theScanReadTheManifest() throws {
        let lines = try Self.manifestLines()
        #expect(lines.count > 100, "Package.swift read as only \(lines.count) lines — wrong file, or truncated")
        let manifest = lines.joined(separator: "\n")
        #expect(manifest.contains("name: \"AIKit\""), "the manifest found is not AIKit's")
        #expect(manifest.contains("let swift62Settings: [SwiftSetting]"), "the shared settings list is gone")
    }
}
