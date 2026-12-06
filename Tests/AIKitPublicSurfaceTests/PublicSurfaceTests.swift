import AIKit
import AIKitTestSupport
import CoreKit
import CoreKitTestSupport
import Foundation
import ShellKit
import Testing

/// Whether this host's package graph is the one `AIKitPublicAPI.txt` was measured from — the host that declares
/// `AIKitMLX`.
private let hostDeclaresTheWholeGraph: Bool = {
    #if canImport(Darwin)
        return true
    #else
        return false
    #endif
}()

/// T-AIL-52 and T-AIL-53, W27 of spec ai-layer-aikit-core-2026-10-31, BR-AIL-21: AIKit's public surface is four doors,
/// and adding a fifth means editing a checked-in file.
@Suite(
    "AIKit's public surface is four doors (W27)",
    .enabled(
        if: hostDeclaresTheWholeGraph,
        "the public-API allowlist is measured on an Apple host: it holds AIKitMLX's symbols, and Package.swift declares that target only where mlx-swift can build"
    )
)
struct PublicSurfaceTests {

    private static let packageRoot = TestPackagePaths.packageRoot()

    /// Every line `scripts/public-api.sh` renders for this build.
    private static let rendered = Task { try await runScript() }

    private static func runScript() async throws -> [String] {
        let script = packageRoot.appending(path: "scripts/public-api.sh")
        let result = try await TimedShellExecutor().run(
            [[PathSeparator.posix.rawValue + "bin", "bash"].joined(separator: PathSeparator.posix.rawValue), script.path], cwd: packageRoot.path, timeout: 600)

        guard result.exitCode == 0 else {
            throw SurfaceFailure.scriptFailed(
                status: result.exitCode, stderr: String(bytes: result.stderr, encoding: .utf8) ?? "<stderr is not UTF-8>")
        }
        let lines = (String(bytes: result.stdout, encoding: .utf8) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        guard !lines.isEmpty else {
            throw SurfaceFailure.scriptRenderedNothing
        }
        return lines
    }

    private enum SurfaceFailure: Error, CustomStringConvertible {
        case scriptFailed(status: Int32, stderr: String)
        case scriptRenderedNothing

        var description: String {
            switch self {
            case .scriptFailed(let status, let stderr):
                "scripts/public-api.sh exited \(status):\n\(stderr)"
            case .scriptRenderedNothing:
                "scripts/public-api.sh rendered no symbol at all, which is never right"
            }
        }
    }

    /// The allowlist's symbol lines. `#` lines are the review notes BR-AIL-21 item 2 requires for a symbol that is
    /// public without being a door; they are not part of the surface.
    private static func allowlist() throws -> [String] {
        let text = try String(contentsOf: packageRoot.appending(path: "AIKitPublicAPI.txt"), encoding: .utf8)
        return text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    @Test("The public symbol graph of AIKit and AIKitMLX equals AIKitPublicAPI.txt")
    func symbolGraphEqualsAllowlist() async throws {
        let built = Set(try await Self.rendered.value)
        let allowed = Set(try Self.allowlist())

        let added = built.subtracting(allowed).sorted()
        let removed = allowed.subtracting(built).sorted()

        #expect(
            added.isEmpty,
            """
            \(added.count) symbol(s) are public in this build and NOT in AIKitPublicAPI.txt.

            \(added.joined(separator: "\n"))

            Each one is a promise for a major version. Either make it internal, \
            or add it with `scripts/public-api.sh --write` and say in a `#` note \
            which of the four doors it belongs to (BR-AIL-21).
            """
        )
        #expect(
            removed.isEmpty,
            """
            \(removed.count) symbol(s) are in AIKitPublicAPI.txt and are NOT public in this build.

            \(removed.joined(separator: "\n"))

            A removal is a source break for every consumer. Intended? Regenerate \
            with `scripts/public-api.sh --write` in the wave that tags the major.
            """
        )
    }

    /// A provider API, by the name it goes by. BR-AIL-21: *"Every provider API (endpoints, codecs, the HTTP provider,
    /// the CLI parsers, the stream parsers, the fallback internals) is `internal`."*
    static let providerAPINames: [(pattern: String, what: String)] = [
        ("EndPoint", "a route enum"),
        ("Codec", "a wire codec"),
        ("HTTPAIProvider", "the HTTP provider"),
        ("AIHTTPTransport", "the transport seam"),
        ("URLSessionHTTPTransport", "the production transport"),
        ("TimeoutNetworkService", "a NetKit service"),
        ("WireCodecCapabilities", "a codec's declaration"),
        ("WireReplyContext", "a codec's reply context"),
        ("Parser", "a CLI or stream parser"),
        ("StreamEvent", "a parsed stream event"),
        ("StreamParsing", "the stream-parser protocol"),
        ("FallbackProviderChain", "the fallback chain"),
        ("AgentProviding", "the prompt-in text-out family"),
        ("AgentProviderAdapter", "the adapter over it"),
        ("HuggingFace", "the Hugging Face client or endpoint"),
        ("ModelDownloader", "the downloader behind the catalogue"),
        ("LMStudioProvider", "LM Studio's own provider"),
        ("OpenAICompatibleEngine", "the OpenAI-compatible engine"),
        ("CoreMLEngine", "the Core ML engine"),
        ("MLXEngine", "the MLX subprocess engine"),
        ("MLXVideoProvider", "the MLX video provider"),
        ("MLXInProcessProvider", "the on-device provider"),
        ("MLXContainerSession", "its MLX session"),
        ("MLXHubDownloader", "its downloader"),
        ("MCPEngine", "the MCP engine"),
        ("MCPProvider", "the MCP provider"),
        ("CLISubprocessProvider", "the CLI subprocess provider"),
        ("WhisperCLIProvider", "the Whisper CLI provider"),
        ("ProviderHealthCheck", "the health check"),
        ("ArgsTemplate", "the CLI args template"),
        ("ShellRunner", "the shell runner"),
        ("Mock", "a test double"),
    ]

    @Test(
        "No provider API is public",
        arguments: PublicSurfaceTests.providerAPINames
    )
    func providerAPIsAreInternal(_ pattern: String, _ what: String) async throws {
        let paths = try await Self.rendered.value.compactMap { line -> String? in
            let columns = line.split(separator: "  ", omittingEmptySubsequences: true)
            return columns.count >= 3 ? String(columns[2]) : nil
        }
        let offenders = paths.filter { $0.contains(pattern) }.sorted()

        #expect(
            offenders.isEmpty,
            """
            \(pattern) — \(what) — is exported:

            \(offenders.joined(separator: "\n"))

            BR-AIL-21: a caller reaches a provider through AIProvider and names \
            it in settings. It never holds the thing that talks a wire.
            """
        )
    }

    @Test("AIKitMLX exports its family registration and nothing else")
    func mlxExportsOnlyItsRegistration() async throws {
        let mlx = try await Self.rendered.value
            .filter { $0.hasPrefix("AIKitMLX  ") }
            .map { $0.replacingOccurrences(of: "AIKitMLX  ", with: "") }
            .sorted()

        #expect(
            mlx == [
                "enum  AIKitMLX",
                "type.method  AIKitMLX.register(into:store:device:downloadPlanner:downloadConsent:)",
                "type.property  AIKitMLX.family",
            ],
            """
            AIKitMLX exports \(mlx.count) symbol(s):

            \(mlx.joined(separator: "\n"))

            BR-AIL-21 item 3: one registration. A host that constructs an \
            MLXInProcessProvider by hand has a provider outside settings — \
            nothing ranks it and nothing records why it was unavailable \
            (BR-AIL-15, BR-AIL-20).
            """
        )
    }

    /// The other half of T-AIL-53. ``MockProductBoundaryTests`` proves the `AIKit` product does NOT carry a mock; this
    /// proves `AIKitTestSupport` does — which is what makes that boundary a move rather than a deletion.
    @Test("AIKitTestSupport exports the three doubles, through a plain import")
    func testSupportExportsTheMocks() async {
        let provider: any AIProvider = MockAIProvider(id: "m", displayName: "m", capabilities: .textGeneration)
        let registry: any ModelRegistry = MockModelRegistry()
        let engine: any RuntimeEngine = MockRuntimeEngine()

        #expect(provider.id == "m")
        #expect(try! await registry.listModels(filter: nil).isEmpty)
        #expect(engine.id == "mock-engine")
    }
}
