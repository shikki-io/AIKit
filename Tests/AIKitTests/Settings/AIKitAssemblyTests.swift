import AIKitTestSupport
import CoreKit
import CoreKitTestSupport
import Foundation
import Testing

@testable import AIKit

@Suite("AIKitAssembly — settings to registrations")
struct AIKitAssemblyTests {

    private static let threeProviders = """
        [[providers]]
        id      = "lmstudio-local"
        family  = "openai-chat"
        address = "\(fixtureServerRoot)"
        model   = "devstral-small-2507"

        [[providers]]
        id          = "claude-api"
        family      = "anthropic-messages"
        address     = "https://api.anthropic.com"
        model       = "fixture-anthropic-model"
        api_key_ref = "broker://anthropic/api-key"

        [[providers]]
        id      = "lmstudio-desk"
        family  = "lmstudio-native"
        address = "http://192.168.1.20:1234"
        model   = "qwen3-coder-30b"
        """

    private static let fixtureFile = "/operator/settings/providers.toml"

    private static func settings(_ toml: String = threeProviders) throws -> AIProviderSettings {
        try AIProviderSettings.parse(toml: toml, file: fixtureFile)
    }

    /// A factory whose transport is a stub, so nothing it builds can reach a server, and whose credential resolver is a
    /// dictionary rather than a broker.
    private static func stubFactory(
        credentials: [String: String] = ["broker://anthropic/api-key": TestCredential.anthropic.rawValue]
    ) -> AIProviderFactory {
        AIProviderFactory(
            credentials: { credentials[$0] },
            transport: { _ in MockHTTPTransport() }
        )
    }

    private static func assembled(
        _ environment: DIEnvironment,
        toml: String = threeProviders,
        factory: AIProviderFactory? = nil
    ) throws -> Container {
        let container = Container(name: "aikit-w22-\(UUID().uuidString)")
        AIKitAssembly(
            settings: try settings(toml),
            factory: factory ?? stubFactory(),
            source: fixtureFile,
            mockProvider: AIKitAssembly.mockProvider
        ).assemble(container: container, environment: environment)
        return container
    }

    @Test(
        "both environments register one provider per row, in settings order",
        arguments: [DIEnvironment.production, .mock]
    )
    func oneProviderPerEntry(_ environment: DIEnvironment) throws {
        let container = try Self.assembled(environment)
        let providers = try container.resolve([any AIProvider].self)

        #expect(providers.count == 3)
        #expect(providers.map(\.id) == ["lmstudio-local", "claude-api", "lmstudio-desk"])
    }

    @Test(
        "both environments register each provider under the row's own id",
        arguments: [DIEnvironment.production, .mock]
    )
    func eachProviderIsNamed(_ environment: DIEnvironment) throws {
        let container = try Self.assembled(environment)
        for id in ["lmstudio-local", "claude-api", "lmstudio-desk"] {
            let provider = try container.resolve((any AIProvider).self, name: id)
            #expect(provider.id == id)
        }
    }

    @Test("production builds the real provider for each family, from settings alone")
    func productionRegistersRealProviders() throws {
        let container = try Self.assembled(.production)
        let providers = try container.resolve([any AIProvider].self)

        let http = providers.compactMap { $0 as? HTTPAIProvider }
        #expect(http.count == 3)
        #expect(http.map(\.entry.family) == [.openAIChat, .anthropicMessages, .lmStudioNative])
        #expect(http.map(\.codec.family) == [.openAIChat, .anthropicMessages, .lmStudioNative])
        #expect(!providers.contains { $0 is MockAIProvider })
    }

    @Test("mock registers a MockAIProvider for each row, carrying the row's id")
    func mockRegistersMocks() throws {
        let container = try Self.assembled(.mock)
        let providers = try container.resolve([any AIProvider].self)

        #expect(providers.allSatisfy { $0 is MockAIProvider })
        #expect(providers.map(\.id) == ["lmstudio-local", "claude-api", "lmstudio-desk"])
        #expect(!providers.contains { $0 is HTTPAIProvider })
    }

    @Test("a .mock container with no injected mock provider serves nothing and says what to add")
    func mockWithoutTestSupportRefuses() throws {
        let container = Container(name: "aikit-w22-nomock-\(UUID().uuidString)")
        AIKitAssembly(
            settings: try Self.settings(Self.threeProviders), factory: Self.stubFactory(), source: Self.fixtureFile
        )
        .assemble(container: container, environment: .mock)
        let set = try container.resolve(AIProviderSet.self)
        #expect(set.providers.isEmpty)
        #expect(set.unavailable.map(\.providerID) == ["lmstudio-local", "claude-api", "lmstudio-desk"])
        #expect(set.unavailable.allSatisfy { $0.cause.contains("AIKitTestSupport") })
    }

    @Test("a mock answer still names who answered")
    func aMockAnswerNamesItself() async throws {
        let container = try Self.assembled(.mock)
        let provider = try container.resolve((any AIProvider).self, name: "claude-api")
        let response = try await provider.complete(
            request: AIRequest(messages: [AIMessage(role: .user, content: "hello")])
        )
        #expect(response.providerID == "claude-api")
    }

    @Test("the credential arrives from the injected resolver, and the row holds only a reference")
    func theCredentialIsResolved() throws {
        let container = try Self.assembled(.production)
        let cloud = try #require(
            try container.resolve((any AIProvider).self, name: "claude-api") as? HTTPAIProvider
        )
        #expect(cloud.credential == TestCredential.anthropic.rawValue)
        #expect(cloud.entry.apiKeyRef == "broker://anthropic/api-key")

        let local = try #require(
            try container.resolve((any AIProvider).self, name: "lmstudio-local") as? HTTPAIProvider
        )
        #expect(local.credential == nil, "a row with no api_key_ref gets no credential")
    }

    @Test("a host with no broker gets providers with no credential, not an invented one")
    func noBrokerNoCredential() throws {
        let container = try Self.assembled(
            .production,
            factory: AIProviderFactory(transport: { _ in
                MockHTTPTransport()
            }))
        let cloud = try #require(
            try container.resolve((any AIProvider).self, name: "claude-api") as? HTTPAIProvider
        )
        #expect(cloud.credential == nil)
    }

    @Test("the settings document and its repository are registered")
    func theDocumentIsRegistered() async throws {
        let container = try Self.assembled(.production)
        #expect(try container.resolve(AIProviderSettings.self).providers.count == 3)

        let repository = try container.resolve(AIProviderRepository.self)
        #expect(try await repository.list().map(\.id) == ["lmstudio-local", "claude-api", "lmstudio-desk"])
        #expect(await repository.fileName == Self.fixtureFile)
    }

    @Test("the router is the ordered chain over those providers")
    func theRouterIsOrdered() throws {
        let container = try Self.assembled(.production)
        let router = try container.resolve(ProviderRouter.self)
        #expect(router.orderedProviders.map(\.id) == ["lmstudio-local", "claude-api", "lmstudio-desk"])
    }

    @Test("the registered providers are the SAME instances the list holds")
    func oneInstancePerRow() throws {
        let container = try Self.assembled(.mock)
        let listed = try container.resolve([any AIProvider].self)
        let named = try container.resolve((any AIProvider).self, name: "lmstudio-local")
        #expect((listed.first as? MockAIProvider) === (named as? MockAIProvider))
    }

    @Test("a row this host cannot serve is recorded, and the others still work")
    func anUnservableRowDoesNotTakeTheOthersDown() throws {
        let container = try Self.assembled(
            .production,
            toml: """
                [[providers]]
                id      = "lmstudio-local"
                family  = "openai-chat"
                address = "\(fixtureServerRoot)"
                model   = "devstral-small-2507"

                [[providers]]
                id     = "on-device"
                family = "mlx-in-process"
                model  = "qwen2.5-0.5b-instruct-4bit"
                """
        )

        let set = try container.resolve(AIProviderSet.self)
        #expect(set.providers.map(\.id) == ["lmstudio-local"])
        #expect(set.unavailable.map(\.providerID) == ["on-device"])
        #expect(set.unavailable[0].cause.contains("AIKitMLX"))

        do {
            _ = try container.resolve((any AIProvider).self, name: "on-device")
            Issue.record("Expected the row's own refusal")
        } catch {
            #expect("\(error)".contains("on-device"))
        }
    }

    @Test("a registered family builder serves a row AIKit cannot serve alone")
    func aRegisteredBuilderServesItsFamily() throws {
        let factory = Self.stubFactory().registering(.mlxInProcess) { entry, _ in
            MockAIProvider(id: entry.id, displayName: "stub on-device")
        }
        let container = try Self.assembled(
            .production,
            toml: """
                [[providers]]
                id     = "on-device"
                family = "mlx-in-process"
                model  = "qwen2.5-0.5b-instruct-4bit"
                """,
            factory: factory
        )
        #expect(try container.resolve(AIProviderSet.self).unavailable.isEmpty)
        #expect(try container.resolve([any AIProvider].self).map(\.id) == ["on-device"])
    }

    @Test("a document where nothing can be built is an error carrying every cause")
    func nothingBuildableIsAnError() throws {
        let document = """
            [[providers]]
            id     = "on-device"
            family = "mlx-in-process"
            model  = "m"

            [[providers]]
            id     = "also-on-device"
            family = "coreml"
            model  = "m"
            """
        do {
            _ = try Self.stubFactory().makeAll(try Self.settings(document))
            Issue.record("Expected allProvidersFailed")
        } catch let error as AIKitError {
            guard case .allProvidersFailed(let attempts) = error else {
                Issue.record("Expected allProvidersFailed, got \(error)")
                return
            }
            #expect(attempts.map(\.providerID) == ["on-device", "also-on-device"])
        }
    }

    /// Every `Sources` file, as text, keyed by its repo-relative path.
    private static func sourceFiles() throws -> [(path: String, text: String)] {
        let root = TestPackagePaths.packageRoot()
            .appending(path: "Sources")

        let enumerator = try #require(FileManager.default.enumerator(atPath: root.path))
        var files: [(String, String)] = []
        for case let relative as String in enumerator where relative.hasSuffix(".swift") {
            let url = root.appending(path: relative)
            files.append(("Sources/" + relative, try String(contentsOf: url, encoding: .utf8)))
        }
        #expect(files.count > 50, "the source scan found almost nothing, so it is not scanning Sources")
        return files
    }

    @Test("the three environment variables that used to configure providers are gone from Sources")
    func theProviderEnvironmentVariablesAreGone() throws {
        for variable in ["LMSTUDIO_URL", "LMSTUDIO_MODEL", "MLX_LM_BASE_URL"] {
            for file in try Self.sourceFiles() {
                #expect(
                    !file.text.contains("environment[\"\(variable)\"]"),
                    "\(file.path) reads \(variable); it is settings, through AIProviderEntry"
                )
            }
        }
    }

    /// The environment reads `Sources` may contain: none, since `PATH` is read by ShellKit.
    static let allowedEnvironmentReads: [(path: String, variable: String)] = []

    @Test("Sources reads no environment variable of its own")
    func sourcesReadNoOtherEnvironment() throws {
        var found: [(path: String, variable: String)] = []
        for file in try Self.sourceFiles() {
            for line in file.text.split(separator: "\n", omittingEmptySubsequences: false) {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"), !code.hasPrefix("///"), let after = code.range(of: "environment[\"") else {
                    continue
                }
                let rest = code[after.upperBound...]
                guard let close = rest.range(of: "\"") else { continue }
                found.append((file.path, String(rest[rest.startIndex..<close.lowerBound])))
            }
        }

        let sorted = found.sorted { ($0.path, $0.variable) < ($1.path, $1.variable) }
        let allowed = Self.allowedEnvironmentReads.sorted { ($0.path, $0.variable) < ($1.path, $1.variable) }
        #expect(
            sorted.map { "\($0.path): \($0.variable)" } == allowed.map { "\($0.path): \($0.variable)" },
            "Sources reads an environment variable that is not on the allowlist"
        )
    }

    @Test("no provider type reads the environment in its initializer")
    func noProviderInitializerReadsTheEnvironment() throws {
        let providerFiles = [
            "Sources/AIKit/Providers/LMStudioProvider.swift",
            "Sources/AIKit/Engines/MLXEngine.swift",
            "Sources/AIKit/Engines/HTTPAIProvider.swift",
            "Sources/AIKit/Engines/OpenAICompatibleEngine.swift",
            "Sources/AIKit/Settings/AIProviderFactory.swift",
            "Sources/AIKit/Settings/AIProviderRepository.swift",
            "Sources/AIKit/Settings/AIProviderSettings.swift",
            "Sources/AIKit/DI/AIKitAssembly.swift",
        ]
        let scanned = try Self.sourceFiles().filter { providerFiles.contains($0.path) }
        #expect(scanned.count == providerFiles.count, "a file in the list was renamed or removed")

        for file in scanned {
            for line in file.text.split(separator: "\n", omittingEmptySubsequences: false) {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"), !code.hasPrefix("///") else { continue }
                #expect(
                    !code.contains("ProcessInfo.processInfo.environment"),
                    "\(file.path) reads the environment: \(code)"
                )
            }
        }
    }
}
