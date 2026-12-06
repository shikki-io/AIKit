import Foundation
import Testing

@testable import AIKit

@Suite("AIServerAddress.reach — on this machine, on this network, or out there")
struct AIServerAddressReachTests {

    @Test(
        "this machine is loopback",
        arguments: [
            "http://127.0.0.1:1234",
            "http://127.0.0.1",
            "http://127.1.2.3:8080",
            "http://localhost:1234",
            "http://LOCALHOST:1234",
            "http://api.localhost:3000",
            "http://[::1]:1234",
        ])
    func loopbackHosts(root: String) throws {
        #expect(try AIServerAddress(validating: root).reach == .loopback)
    }

    @Test(
        "this network is privateNetwork",
        arguments: [
            "http://10.0.0.7:11434",
            "http://192.168.1.42:1234",
            "http://172.16.0.1:1234",
            "http://172.31.255.254:1234",
            "http://169.254.10.20:1234",
            "http://studio.local:1234",
            "http://jeo.local",
            "http://[fd00::1]:1234",
            "http://[fe80::1]:1234",
        ])
    func privateNetworkHosts(root: String) throws {
        #expect(try AIServerAddress(validating: root).reach == .privateNetwork)
    }

    @Test("the LAN Mac running LM Studio is not a cloud model")
    func theLANMacIsNotCloud() throws {
        let lan = try AIServerAddress(validating: "http://192.168.1.42:1234")
        #expect(lan.reach != .remote)
        #expect(lan.reach != .loopback, "it is not this machine either — that distinction is the point")
    }

    @Test(
        "anything else is remote",
        arguments: [
            "https://api.openai.com",
            "https://api.anthropic.com",
            "https://openrouter.ai",
            "http://172.32.0.1:1234",
            "http://172.15.255.254:1234",
            "http://11.0.0.1:1234",
            "http://192.169.1.1:1234",
            "http://169.255.0.1:1234",
            "http://8.8.8.8",
            "http://localhost.example.com",
            "http://notlocalhost",
            "http://my-local:1234",
            "http://[2001:4860:4860::8888]:443",
        ])
    func remoteHosts(root: String) throws {
        #expect(try AIServerAddress(validating: root).reach == .remote)
    }

    @Test("a host that only looks like an IPv4 literal is read as a name")
    func aNearMissIsAName() throws {
        #expect(try AIServerAddress(validating: "http://10.0.0.300").reach == .remote)
        #expect(try AIServerAddress(validating: "http://10.0.0").reach == .remote)
        #expect(try AIServerAddress(validating: "http://10.0.0.1.2").reach == .remote)
    }

    @Test("reach is read from the host alone, so two schemes agree")
    func reachIgnoresTheScheme() throws {
        #expect(try AIServerAddress(validating: "https://127.0.0.1:8443").reach == .loopback)
        #expect(try AIServerAddress(validating: "http://127.0.0.1:8443").reach == .loopback)
    }

    @Test("an IPv6 zone identifier does not hide a link-local address")
    func anIPv6ZoneIsStripped() throws {
        #expect(AIServerAddress.reach(ofHost: "fe80::1%en0") == .privateNetwork)
    }

    @Test("every case is reachable from some host, so none is dead")
    func everyCaseIsReachable() throws {
        let classified = Set(
            [
                "http://127.0.0.1:1", "http://192.168.0.1:1", "https://api.openai.com",
            ].map { try! AIServerAddress(validating: $0).reach })
        #expect(classified == Set(AIServerAddress.Reach.allCases))
    }

    @Test("a configured port is kept, and an absent one resolves to the scheme's default")
    func theResolvedPort() throws {
        #expect(try AIServerAddress(validating: "http://host:1234").resolvedPort == 1234)
        #expect(try AIServerAddress(validating: "http://host").resolvedPort == 80)
        #expect(try AIServerAddress(validating: "https://host").resolvedPort == 443)
        #expect(try AIServerAddress(validating: "https://host:8443").resolvedPort == 8443)
        #expect(try AIServerAddress(validating: "https://host").description == "https://host")
    }

    @Test("a provider refuses an address that is not a server root")
    func aProviderRefusesANonRoot() throws {
        let error = #expect(throws: AIKitError.self) {
            _ = try LMStudioProvider(
                baseURL: fixtureAddress(fixtureServerRoot, "v1"),
                model: "qwen",
                transport: MockHTTPTransport.factory()
            )
        }
        #expect(error?.errorDescription?.contains("/v1") == true)
    }
}
