import Foundation
import Testing

@testable import AIKit

@Suite("AIServerAddress — a root, validated once, with nothing defaulted")
struct AIServerAddressTests {

    @Test("a server root parses into scheme, host and port")
    func aRootParses() throws {
        let address = try AIServerAddress(validating: "http://127.0.0.1:1234")
        #expect(address.scheme == "http")
        #expect(address.host == "127.0.0.1")
        #expect(address.port == 1234)
        #expect(address.description == "http://127.0.0.1:1234")
    }

    @Test("a root with no port keeps none, so the scheme's default applies")
    func aRootWithNoPortKeepsNone() throws {
        let address = try AIServerAddress(validating: "https://api.openai.com")
        #expect(address.port == nil)
        #expect(address.description == "https://api.openai.com")
    }

    @Test("a trailing slash is a root written with a slash, not a path")
    func aTrailingSlashIsNotAPath() throws {
        #expect(try AIServerAddress(validating: "http://127.0.0.1:1234/").description == "http://127.0.0.1:1234")
    }

    @Test("surrounding whitespace is trimmed, not refused")
    func whitespaceIsTrimmed() throws {
        #expect(try AIServerAddress(validating: "  http://host:8080\n").description == "http://host:8080")
    }

    @Test("a scheme is read case-insensitively")
    func aSchemeIsCaseInsensitive() throws {
        #expect(try AIServerAddress(validating: "HTTPS://api.openai.com").scheme == "https")
    }

    @Test(
        "a private-network host is a perfectly good address",
        arguments: [
            "http://192.168.1.42:1234", "http://studio.local:1234", "http://10.0.0.7:11434",
        ])
    func aLANHostIsFine(root: String) throws {
        #expect(try AIServerAddress(validating: root).description == root)
    }

    @Test("a root carrying a path is refused, and the path is named")
    func aPathIsRefused() throws {
        let error = #expect(throws: AIKitError.self) {
            _ = try AIServerAddress(validating: "http://127.0.0.1:1234/v1")
        }
        guard case .invalidServerAddress(let value, let reason) = try #require(error) else {
            Issue.record("expected .invalidServerAddress, got \(String(describing: error))")
            return
        }
        #expect(value == "http://127.0.0.1:1234/v1")
        #expect(reason.contains("/v1"))
    }

    @Test("a proxy path is refused too, rather than silently stripped")
    func aProxyPathIsRefused() throws {
        let error = #expect(throws: AIKitError.self) {
            _ = try AIServerAddress(validating: "https://proxy.corp/openai/v1")
        }
        #expect(error?.errorDescription?.contains("openai/v1") == true)
    }

    @Test(
        "something that is not an address is refused by name",
        arguments: [
            "", "   ", "not a url at all", "127.0.0.1:1234", "http:///v1", "://host", "ftp://host",
            "http://:1234", "localhost",
        ])
    func aNonAddressIsRefused(input: String) throws {
        let error = #expect(throws: AIKitError.self) {
            _ = try AIServerAddress(validating: input)
        }
        guard case .invalidServerAddress(let value, let reason) = try #require(error) else {
            Issue.record("expected .invalidServerAddress for '\(input)'")
            return
        }
        #expect(value == input.trimmingCharacters(in: .whitespacesAndNewlines) || value == input)
        #expect(!reason.isEmpty)
    }

    @Test("a bare host:port is refused rather than assumed to be http")
    func aBareHostPortIsRefused() throws {
        let error = #expect(throws: AIKitError.self) {
            _ = try AIServerAddress(validating: "127.0.0.1:1234")
        }
        #expect(error?.errorDescription?.contains("127.0.0.1:1234") == true)
    }

    @Test("a query or a fragment is refused")
    func aQueryOrFragmentIsRefused() throws {
        #expect(throws: AIKitError.self) { _ = try AIServerAddress(validating: "http://host:1234?key=abc") }
        #expect(throws: AIKitError.self) { _ = try AIServerAddress(validating: "http://host:1234#frag") }
    }

    @Test("credentials embedded in the address are refused")
    func embeddedCredentialsAreRefused() throws {
        let error = #expect(throws: AIKitError.self) {
            _ = try AIServerAddress(validating: "https://user:secret@api.openai.com")
        }
        #expect(error?.errorDescription?.contains("credentials") == true)
    }

    @Test("an invalid address never reaches a provider, and never falls back")
    func anInvalidAddressNeverFallsBack() throws {
        let error = AIKitError.invalidServerAddress(value: "127.0.0.1:1234", reason: "it names no scheme")
        #expect(!FallbackEligibility.allows(error))
    }

    @Test("an entry built from a bad address refuses the entry, naming the value")
    func anEntryRefusesABadAddress() throws {
        let error = #expect(throws: AIKitError.self) {
            _ = try AIProviderEntry(id: "broken", family: .openAIChat, address: "http:///v1", model: "m")
        }
        #expect(error?.errorDescription?.contains("http:///v1") == true)
    }

    @Test("two addresses written the same way are the same address")
    func equatableByValue() throws {
        let plain = try AIServerAddress(validating: "http://host:1234")
        let withSlash = try AIServerAddress(validating: "http://host:1234/")
        let otherPort = try AIServerAddress(validating: "http://host:1235")
        #expect(plain == withSlash)
        #expect(plain != otherPort)
    }

    @Test("a target names the entry, the address, the route and the host it ran on")
    func aTargetNamesAllThree() throws {
        let target = AIRequestTarget(
            entryID: "devstral-local",
            address: try AIServerAddress(validating: "http://127.0.0.1:1234"),
            route: "/v1/chat/completions"
        )
        #expect(
            target.description
                == "devstral-local at http://127.0.0.1:1234/v1/chat/completions, from "
                + HostPlatform.current.rawValue
        )
        #expect(target.hostPlatform == .current)
    }

    @Test("the host platform is a fact about the client, not about the target's identity")
    func theHostPlatformIsNotPartOfIdentity() throws {
        let address = try AIServerAddress(validating: fixtureServerRoot)
        let one = AIRequestTarget(entryID: "e", address: address, route: "/v1/chat/completions")
        let two = AIRequestTarget(entryID: "e", address: address, route: "/v1/chat/completions")
        #expect(one == two)
        #expect(one.hashValue == two.hashValue)
    }
}
