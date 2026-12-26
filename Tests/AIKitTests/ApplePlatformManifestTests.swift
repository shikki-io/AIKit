import CoreKitTestSupport
import Foundation
import Testing

@testable import AIKit

/// T-12 of spec f8a3c2d9 W2: the manifest declares every Apple platform a client embeds AIKit on.
///
/// The manifest is read as TEXT rather than through any SwiftPM API, deliberately. A test that asked the
/// built product which platforms it supports would be asking the thing the manifest produced, so it could
/// only ever agree with itself. The file is the claim; this reads the claim.
@Suite("AIKit's Apple platform floors (spec f8a3c2d9 W2)")
struct ApplePlatformManifestTests {

    private static let packageRoot = TestPackagePaths.packageRoot()

    private static func manifest() throws -> String {
        try String(contentsOf: packageRoot.appending(path: "Package.swift"), encoding: .utf8)
    }

    @Test("T-12: every Apple platform a fleet client ships on is declared, at the floor it ships at")
    func declaresEveryApplePlatform() throws {
        let text = try Self.manifest()

        for declaration in [".macOS(.v14)", ".iOS(.v17)", ".tvOS(.v18)", ".visionOS(.v2)"] {
            #expect(
                text.contains(declaration),
                """
                Package.swift does not declare \(declaration). shikki-chat-mcp and shikki-client already \
                ship these floors, so an AIKit that declares fewer forces a client embedding both to raise \
                its own floor or drop a platform — and the failure appears in the CLIENT's build, naming a \
                file in this repo that looks fine.
                """)
        }
    }

    @Test("T-12b: a consumer target exists, so the declaration is checked rather than asserted")
    func aConsumerLinksTheSurface() throws {
        let text = try Self.manifest()

        #expect(
            text.contains("\"AIKitConsumer\""),
            """
            A target builds its own sources; a consumer resolves and links the public surface. Without one, \
            adding a platform to the manifest is a promise nothing on that platform ever tests.
            """)
    }

    // MARK: - T-13: the pipeline builds what the manifest promises

    private static func applePipeline() throws -> String {
        try String(
            contentsOf: packageRoot.appending(path: ".woodpecker/macos-build.yml"), encoding: .utf8)
    }

    @Test("T-13: the Apple pipeline builds tvOS and visionOS, not only macOS and iOS")
    func pipelineCoversEveryDeclaredPlatform() throws {
        let pipeline = try Self.applePipeline()

        for platform in ["tvOS", "visionOS"] {
            #expect(
                pipeline.localizedCaseInsensitiveContains(platform),
                """
                .woodpecker/macos-build.yml never names \(platform), so the manifest promises a platform no \
                pipeline builds. That is the shape of the musl-cross gap this repo already has: \
                `musl-cross-build` runs only on release/*, so the static-Linux build failed on every \
                release ever cut while develop stayed green.
                """)
        }
    }

    @Test("T-13b: the Apple platform build is not gated to release branches only")
    func pipelineRunsOnOrdinaryBranches() throws {
        let pipeline = try Self.applePipeline()

        #expect(
            !pipeline.contains("branch: [release/"),
            """
            A pipeline restricted to release branches cannot fail until the release, which is how a \
            platform declaration stays green for months without ever being compiled.
            """)
    }
}
