import Foundation
import Testing

@testable import AIKitImageCompare

@Suite("ImageComparison")
struct ImageComparisonTests {

    private struct FixedComparator: ImageComparing {
        let similarity: Double
        func compare(reference: Data, candidate: Data) async throws -> ImageComparison {
            ImageComparison(similarity: similarity, method: .perceptual(model: "fixed"))
        }
    }

    @Test("similarity is clamped into 0...1")
    func similarityIsClamped() {
        #expect(ImageComparison(similarity: 1.7, method: .pixel).similarity == 1)
        #expect(ImageComparison(similarity: -0.2, method: .pixel).similarity == 0)
        #expect(ImageComparison(similarity: 0.25, method: .pixel).similarity == 0.25)
    }

    @Test("the difference percentage is what a pixel-diff gate already speaks")
    func differencePercentage() {
        #expect(ImageComparison(similarity: 1, method: .structural).differencePercentage == 0)
        #expect(abs(ImageComparison(similarity: 0.9, method: .structural).differencePercentage - 10) < 1e-9)
        #expect(ImageComparison(similarity: 0, method: .structural).differencePercentage == 100)
    }

    @Test("a conformance carries its method and detail to the consumer")
    func conformanceCarriesMethod() async throws {
        let comparison = try await FixedComparator(similarity: 0.97)
            .compare(reference: Data(), candidate: Data())
        #expect(comparison.method == .perceptual(model: "fixed"))
        #expect(comparison.similarity == 0.97)
        #expect(comparison.detail.isEmpty)
    }

    @Test("an undecodable side names which side")
    func undecodableNamesTheSide() {
        #expect(ImageComparisonError.undecodable(side: .candidate) != ImageComparisonError.undecodable(side: .reference))
    }
}
