#if canImport(CoreGraphics) && canImport(ImageIO)
import AIKitImageCompare
import CoreGraphics
import Foundation
import ImageIO

/// DINOv2 as an `ImageComparing`: cosine similarity of the two images' embeddings.
///
/// This is the perceptual comparator a snapshot or visual-QC consumer adapts to its own seam. It states a
/// similarity and the model that produced it; it does not decide pass or fail.
public struct DINOv2ImageComparator: ImageComparing {

    public let node: DINOv2Node

    public init(node: DINOv2Node) {
        self.node = node
    }

    public func compare(reference: Data, candidate: Data) async throws -> ImageComparison {
        let referenceImage = try Self.decode(reference, side: .reference)
        let candidateImage = try Self.decode(candidate, side: .candidate)
        let referenceEmbedding = try await node.embed(image: referenceImage)
        let candidateEmbedding = try await node.embed(image: candidateImage)
        let cosine = Double(DINOv2VisualQC.cosineSimilarity(referenceEmbedding.data, candidateEmbedding.data))
        return ImageComparison(
            similarity: cosine,
            method: .perceptual(model: "dinov2-vits14"),
            detail: ["cosine": cosine]
        )
    }

    static func decode(_ data: Data, side: ImageComparisonError.Side) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw ImageComparisonError.undecodable(side: side) }
        return image
    }
}
#endif
