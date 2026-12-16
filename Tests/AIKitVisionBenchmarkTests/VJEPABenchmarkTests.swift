#if canImport(AVFoundation)
import AIKitVisionTestSupport
import AVFoundation
import Foundation
import Testing
@testable import AIKitVision

@Suite("VJEPABenchmark")
struct VJEPABenchmarkTests {

    @Test("the 16-frame reference pipeline embeds every frame, and its latency is recorded")
    func test_sixteenFrameLatencyIsRecorded() async throws {
        let url = try await FixtureVideo.render(frameCount: 32, size: 240)
        let inference = VJEPAInference(
            encoder: VJEPAEncoder(config: .vitB16),
            preprocessor: VideoFramePreprocessor(targetFrameCount: 16, targetSize: 224),
            backend: ReferenceVisionBackend()
        )
        _ = try await inference.embed(videoAt: url)

        let start = DispatchTime.now()
        let embedding = try await inference.embed(videoAt: url)
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0

        #expect(embedding.frameCount == 16)
        #expect(embedding.featureDim == 768)
        FileHandle.standardError.write(Data("[VJEPABenchmark] 16-frame reference: \(elapsedMs) ms\n".utf8))
    }
}
#endif
