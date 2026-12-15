#if canImport(MLX) && canImport(CoreGraphics)
import AIKit
import Foundation
import Testing
@testable import AIKitVision

private let realModelEnabled = MLXRuntimeSettings().isOptedIn

/// The declaration the real-model test resolves through the same path a host uses; the hash is the one Hugging Face
/// publishes for `facebook/dinov2-small` `model.safetensors` (its `X-Linked-ETag`).
private let smallDeclaration = """
    [models."dinov2-small"]
    provider = "huggingface"
    capabilities = ["vision-embedding"]
    [models."dinov2-small".source]
    repo = "facebook/dinov2-small"
    file = "model.safetensors"
    revision = "main"
    sha256 = "ae1e99fcefd534ed978cdeb8326f08030c96e28b7a81ffcbc98a857c84d14be1"
    size_bytes = 88249960
    """

@Suite("MLXDINOv2Backend")
struct MLXDINOv2BackendTests {

    @Test("resampling to the same grid is the identity")
    func resampleIdentity() {
        let flat = (0..<(1 + 4) * 3).map { Float($0) }
        #expect(MLXDINOv2Backend.resamplePositions(flat, dim: 3, from: 2, to: 2) == flat)
    }

    @Test("resampling keeps the class row and a constant grid constant")
    func resampleConstant() {
        let dim = 4, from = 37, to = 16
        var flat = [Float](repeating: 0, count: dim * (1 + from * from))
        for d in 0..<dim { flat[d] = Float(d) + 10 }
        for i in dim..<flat.count { flat[i] = 2.5 }
        let out = MLXDINOv2Backend.resamplePositions(flat, dim: dim, from: from, to: to)
        #expect(out.count == dim * (1 + to * to))
        #expect(Array(out[0..<dim]) == [10, 11, 12, 13])
        #expect(out[dim...].allSatisfy { abs($0 - 2.5) < 1e-4 })
    }

    @Test("a model of the wrong input size is refused before any weights load")
    func inputSizeMustBeAPatchMultiple() {
        #expect(throws: MLXDINOv2Backend.Error.inputSizeNotMultipleOfPatch(inputSize: 225, patchSize: 14)) {
            try MLXDINOv2Backend(weightsURL: URL(fileURLWithPath: "/nonexistent"), inputSize: 225, device: .cpu)
        }
    }

    @Test("the real ViT-S/14: shapes, determinism, and parity with the reference forward pass",
        .enabled(if: realModelEnabled, "set AIKIT_MLX_TESTS=1: downloads 88 MB on first run"))
    func realModel() async throws {
        let catalog = try VisionModelCatalog.parse(toml: smallDeclaration)
        let root = FileManager.default.temporaryDirectory.appending(path: "aikit-dinov2-real-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = VisionModelResolver(loader: ModelWeightLoader(paths: try AIKitPaths.layer(root: root)))
        let weights = try await resolver.resolve(try catalog.model(named: "dinov2-small"))

        let backend = try MLXDINOv2Backend(weightsURL: weights, inputSize: 224, device: .cpu)
        let pixels = (0..<3 * 224 * 224).map { Float(sin(0.001 * Double($0))) }
        let tokens = try backend.forwardTokens(normalizedPixels: pixels)

        #expect(tokens.featureDim == 384)
        #expect(tokens.gridSide == 16)
        #expect(tokens.classToken.count == 384)
        #expect(tokens.patches.count == 256 * 384)
        #expect(try backend.forward(normalizedPixels: pixels) == tokens.classToken)

        // Reference: facebook/dinov2-small run through an independent MLX/numpy implementation with the same resampling.
        let reference: [Float] = [-2.915, 1.4109, 0.0168, -0.2039, 1.0532, -0.6967, 1.4842, -0.0666]
        for (got, want) in zip(tokens.classToken.prefix(8), reference) { #expect(abs(got - want) < 0.05) }
        let norm = tokens.classToken.reduce(0) { $0 + $1 * $1 }.squareRoot()
        #expect(abs(norm - 48.418) < 0.5)

        let flipped = pixels.reversed().map { $0 }
        let other = try backend.forward(normalizedPixels: flipped)
        #expect(cosine(tokens.classToken, other) < 0.999)
    }

    private func cosine(_ a: [Float], _ b: [Float]) -> Float {
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return dot / (na.squareRoot() * nb.squareRoot())
    }
}
#endif
