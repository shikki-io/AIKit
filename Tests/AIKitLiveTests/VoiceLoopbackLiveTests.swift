import CoreKit
import CoreKitTestSupport
import Foundation
import Testing

@testable import AIKit

#if canImport(ShellKit)
    @Suite("Voice loopback — live")
    struct VoiceLoopbackLiveTests {
        private static let environment = TypedEnvironment.current()

        @Test("A spoken phrase comes back through WhisperCLIProvider")
        func spokenPhraseIsTranscribed() async throws {
            let wav = try Self.environment.require(LiveTestEnvKey.voiceWAV)
            let binary = try Self.environment.require(LiveTestEnvKey.whisperCLI)
            let weights = try Self.environment.require(LiveTestEnvKey.whisperModel)
            let expected = try Self.environment.require(LiveTestEnvKey.voiceExpected)
                .lowercased().split(separator: " ").map(String.init)

            let provider = WhisperCLIProvider(binaryPath: binary, weightsPath: weights, scratchDirectory: TestScratch.forPackage().scratchRoot(scope: "aikit-live"))
            let request = AIRequest(
                messages: [],
                inputs: [AIInput(kind: .audio, source: .url(URL(fileURLWithPath: wav)))]
            )
            let response = try await provider.complete(request: request)

            let heard = response.content.lowercased()
            let matched = expected.filter(heard.contains)
            #expect(response.providerID == provider.id)
            #expect(matched.count * 2 >= expected.count, "heard: \(heard)")
        }
    }
#endif
