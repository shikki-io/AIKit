import AIKitTestSupport
import Foundation
import NetKit
import Testing

@testable import AIKit

/// W40 of spec 8badc87f, measured 2026-12-30. shikki's `LocalHTTPDiscovery`
/// was slated to MOVE into AIKit. Three of its five members are duplicates of
/// doors AIKit already ships, so they are deleted against these doors in W41
/// rather than imported. This suite is the evidence that each door answers the
/// question its shikki twin answered, so the deletion is a measurement and not
/// a hope.
@Suite("LocalHTTPDiscoveryTests — the helpers are already doors here")
struct LocalHTTPDiscoveryDoorTests {

    @Test("a scheme that is not http or https is refused, with the reason the Bool lost")
    func theAddressDoorValidatesTheScheme() throws {
        // shikki's isValidScheme(_:) -> Bool. This door throws and says why, which
        // is what a caller needs to tell an operator what to edit.
        // The address is `fixtureServerRoot`, never retyped (W24's ratchet).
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
        // shikki's discoveryURL(baseURL:entry:) appends "/models" to a configured
        // base. BR-AIL-09 puts the whole path in the route enum, so a trailing
        // slash or a versionless base cannot produce a different URL.
        let endpoint = try OpenAIEndPoint.models(
            address: try makeFixtureAddress(), credential: nil)

        #expect(endpoint.path == "/v1/models")
        #expect(endpoint.method == .GET)
    }

    @Test("model enumeration goes through the transport seam and comes back typed")
    func theEngineEnumeratesModels() async throws {
        // shikki has this twice — LocalHTTPDiscovery.fetchModels and
        // LocalModelInventory.live — each opening its own URLSession, and
        // fetchModels decoding through JSONSerialization into [String: Any].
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
