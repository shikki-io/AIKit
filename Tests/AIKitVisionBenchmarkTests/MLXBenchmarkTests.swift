#if canImport(AVFoundation) && canImport(MLX)
import AIKitVisionTestSupport
import AVFoundation
import Foundation
import MLX
import Testing
@testable import AIKitVision

private let mlxBenchEnabled: Bool =
    MLXRuntimeSettings().isOptedIn

@Suite("MLXBenchmark")
struct MLXBenchmarkTests {

    @Test(
        "the 16-frame MLX forward pass returns every feature, and its latency is recorded",
        .enabled(if: mlxBenchEnabled, "gated behind AIKIT_MLX_TESTS=1")
    )
    func test_mlxSixteenFrameLatency() async throws {
        MLXVisionBackend.bootstrap()
        let url = try await FixtureVideo.render(
            frameCount: 32,
            size: 240
        )
        let preproc = VideoFramePreprocessor(targetFrameCount: 16, targetSize: 224)
        let frames = try await preproc.process(videoAt: url)
        let encoder = VJEPAEncoder(config: .vitB16)
        let backend = try MLXVisionBackend(encoder: encoder, seed: 7, device: .cpu)

        _ = try await backend.forward(frames: frames, encoder: encoder, mode: .dense)

        let start = DispatchTime.now()
        let out = try await backend.forward(frames: frames, encoder: encoder, mode: .dense)
        let elapsedMs = Double(
            DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        ) / 1_000_000.0

        #expect(out.count == 16 * 768)
        FileHandle.standardError.write(
            Data("[MLXBenchmark] 16-frame CPU fp32: \(elapsedMs) ms\n".utf8)
        )
    }
}
#endif
