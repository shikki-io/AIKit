import AIKitTestSupport
import Foundation
import NetKit
import Testing

@testable import AIKit

@Suite("LocalHTTPDiscoveryTests — the helpers are already doors here")
struct LocalHTTPDiscoveryDoorTests {
    @Test("a scheme that is not http or https is refused, with the reason the Bool lost")
    func theAddressDoorValidatesTheScheme() throws {
        let refused = "ftp://\(fixtureServerHostPort)"

        #expect(throws: Never.self) { try AIServerAddress(validating: fixtureServerRoot) }
        #expect(throws: Never.self) { try AIServerAddress(validating: "https://example.test") }

        let error = #expect(throws: AIKitError.self) {
            try AIServerAddress(validating: refused)
        }
        guard case .invalidServerAddress(let value, let reason) = try #require(error) else {
            Issue.record("expected .invalidServerAddress, got \(String(describing: error))")
            return
        }
        #expect(value == refused)
        #expect(reason.contains("ftp"))
    }

    @Test("the models route is owned by the EndPoint, never built by string")
    func theEndPointOwnsTheModelsPath() throws {
        let endpoint = try OpenAIEndPoint.models(
            address: try makeFixtureAddress(), credential: nil)

        #expect(endpoint.path == "/v1/models")
        #expect(endpoint.method == .GET)
    }

    @Test("model enumeration goes through the transport seam and comes back typed")
    func theEngineEnumeratesModels() async throws {
        let network = MockHTTPTransport()
        network.body = Data(
            try mintModelsList([(id: "qwen3-8b", ownedBy: "local"), (id: "phi4", ownedBy: nil)])
                .utf8)
        let engine = try OpenAICompatibleEngine(baseURL: fixtureServerRoot, transport: network)

        let discovered = try await engine.discoverModels()

        #expect(discovered.map(\.id.modelId) == ["qwen3-8b", "phi4"])
        #expect(network.sentRequest?.url?.path == "/v1/models")
    }
}
