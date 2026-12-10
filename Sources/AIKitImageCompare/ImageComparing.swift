import Foundation

/// How two images were compared. A consumer reads this to know what `similarity` means.
public enum ImageComparisonMethod: Sendable, Equatable {
    /// Distance between learned embeddings; `model` names the model that produced them.
    case perceptual(model: String)
    /// Structural similarity of pixel neighbourhoods.
    case structural
    /// Per-pixel difference.
    case pixel
}

/// What a comparison measured, without a verdict: each consumer applies its own threshold and policy.
public struct ImageComparison: Sendable, Equatable {
    /// 1 means the images are the same to this method, 0 means unrelated. Always within 0...1.
    public let similarity: Double
    public let method: ImageComparisonMethod
    /// Method-specific numbers a consumer may surface in a report (for example `"cosine": 0.97`).
    public let detail: [String: Double]

    public init(similarity: Double, method: ImageComparisonMethod, detail: [String: Double] = [:]) {
        self.similarity = min(1, max(0, similarity))
        self.method = method
        self.detail = detail
    }

    /// The share of the image that differs, as a percentage: what a pixel-diff based gate already speaks.
    public var differencePercentage: Double { (1 - similarity) * 100 }
}

public enum ImageComparisonError: Error, Sendable, Equatable {
    /// The bytes are not an image the comparator can decode.
    case undecodable(side: Side)
    /// The comparator's model is not available on this host.
    case unavailable(reason: String)

    public enum Side: String, Sendable, Equatable { case reference, candidate }
}

/// A way to compare two images, owned by AIKit and adapted by each consumer to its own seam.
///
/// Images travel as encoded bytes (PNG, JPEG) so the protocol needs no platform image type and compiles
/// everywhere. A comparator decodes them itself.
public protocol ImageComparing: Sendable {
    func compare(reference: Data, candidate: Data) async throws -> ImageComparison
}
