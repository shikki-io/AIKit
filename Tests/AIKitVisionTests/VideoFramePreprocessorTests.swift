// MARK: - VideoFramePreprocessorTests
// TDDP step 5 (RED) + step 6 (GREEN): uniform temporal sampling + resize + normalize.
//
// See features/shikki-vjepa-mlx-node.md §5 Phase 1, BR-04 + BR-14.

#if canImport(AVFoundation)
import AIKitVisionTestSupport
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import AIKitVision

@Suite("VideoFramePreprocessor")
struct VideoFramePreprocessorTests {

    // MARK: Helpers

    /// A synthetic video of `frameCount` square frames, rendered by the shared fixture support.
    static func renderFixtureVideo(frameCount: Int = 60, size: Int = 240) async throws -> URL {
        try await FixtureVideo.render(frameCount: frameCount, size: size)
    }

    // MARK: Frame count

    @Test("preprocessor extracts exactly 16 frames from a 60-frame fixture")
    func test_uniformSamplingCountIs16() async throws {
        let url = try await Self.renderFixtureVideo(frameCount: 60)
        let preproc = VideoFramePreprocessor(targetFrameCount: 16, targetSize: 224)
        let tensor = try await preproc.process(videoAt: url)
        #expect(tensor.frameCount == 16)
    }

    @Test("preprocessor extracts exactly 8 frames when configured for 8")
    func test_uniformSamplingCountIs8() async throws {
        let url = try await Self.renderFixtureVideo(frameCount: 30)
        let preproc = VideoFramePreprocessor(targetFrameCount: 8, targetSize: 224)
        let tensor = try await preproc.process(videoAt: url)
        #expect(tensor.frameCount == 8)
    }

    // MARK: Output shape

    @Test("preprocessed tensor has shape [T, 3, 224, 224]")
    func test_outputShapeIs224() async throws {
        let url = try await Self.renderFixtureVideo(frameCount: 16)
        let preproc = VideoFramePreprocessor(targetFrameCount: 8, targetSize: 224)
        let tensor = try await preproc.process(videoAt: url)
        #expect(tensor.frameCount == 8)
        #expect(tensor.channels == 3)
        #expect(tensor.height == 224)
        #expect(tensor.width == 224)
        let expectedElements = 8 * 3 * 224 * 224
        #expect(tensor.data.count == expectedElements)
    }

    // MARK: ImageNet normalisation

    @Test("values are ImageNet-normalised — within plausible range [-3, 3]")
    func test_imageNetNormalization() async throws {
        let url = try await Self.renderFixtureVideo(frameCount: 16)
        let preproc = VideoFramePreprocessor(targetFrameCount: 8, targetSize: 224)
        let tensor = try await preproc.process(videoAt: url)
        let values = tensor.data
        let minVal = values.min() ?? 0
        let maxVal = values.max() ?? 0
        // ImageNet-normalised uint8 inputs land in [-2.12, 2.64]. Add slack.
        #expect(minVal >= -3.0)
        #expect(maxVal <= 3.0)
    }
}
#endif
