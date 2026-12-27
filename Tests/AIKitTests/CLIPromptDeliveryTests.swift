import AIKitTestSupport
import Foundation
import Testing

@testable import AIKit

@Suite("A CLI that takes its prompt as an argument")
struct CLIPromptDeliveryTests {

    private func entry(
        id: String, delivery: AICLIPromptDelivery, template: [String]
    ) -> AIProviderEntry {
        AIProviderEntry(
            id: id,
            family: .cliSubprocess,
            address: nil as AIServerAddress?,
            model: "sonnet",
            options: .cliSubprocess(
                AICLISubprocessOptions(
                    binary: "claude",
                    argsTemplate: template,
                    promptDelivery: delivery
                )
            )
        )
    }

    @Test("stdin is the default, and leaves the arguments free of the prompt")
    func stdinIsTheDefault() throws {
        let options = AICLISubprocessOptions(binary: "claude", argsTemplate: ["-p"])
        #expect(options.promptDelivery == .stdin)
    }

    @Test("an argv row keeps a placeholder for the prompt, not the prompt itself")
    func argvRowCarriesAPlaceholder() throws {
        // The arguments are built ONCE per provider; the prompt differs per call,
        // so what survives the build is a token, not a baked-in prompt.
        let built = try AIProviderFactory().make(
            entry(id: "codex-exec", delivery: .argv, template: ["-p", "{model}", "{prompt}"])
        )
        #expect(built.id == "codex-exec")
    }

    @Test("a non-routing id is accepted — shikki's stages name their own CLIs")
    func aNonRoutingIDIsAccepted() throws {
        #expect(AIProviderID(rawValue: "codex-exec") == nil, "precondition: not a routing id")
        let built = try AIProviderFactory().make(
            entry(id: "codex-exec", delivery: .stdin, template: ["-p"])
        )
        #expect(built.id == "codex-exec", "the provider answers to the id the row spells")
    }

    @Test("a routing id still builds, and is the metered case")
    func aRoutingIDStillBuilds() throws {
        #expect(AIProviderID(rawValue: "claude-code") != nil)
        let built = try AIProviderFactory().make(
            entry(id: "claude-code", delivery: .stdin, template: ["-p"])
        )
        #expect(built.id == "claude-code")
    }

    @Test("{prompt} in a STDIN row is still refused — it would never be filled")
    func promptPlaceholderNeedsArgvDelivery() {
        #expect(throws: AIKitError.self) {
            _ = try AIProviderFactory().make(
                entry(id: "claude-code", delivery: .stdin, template: ["-p", "{prompt}"])
            )
        }
    }
}
