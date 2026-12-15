#if canImport(MLX) && canImport(CoreGraphics)
import CoreKit
import Foundation
import MLX
import MLXNN

/// The real DINOv2 forward pass on MLX, loading Hugging Face `Dinov2Model` safetensors (the ViT-S/14 is 22M parameters).
///
/// The position embeddings are stored for a 37 x 37 patch grid and resampled once, at init, to the grid of `inputSize`
/// (bicubic, `A = -0.75`, half-pixel centres: what `torch.nn.functional.interpolate` does for Hugging Face).
public final class MLXDINOv2Backend: DINOv2PatchTokenBackend {

    public enum Error: Swift.Error, Equatable, Sendable {
        case missingTensor(String)
        case unexpectedShape(name: String, expected: [Int], actual: [Int])
        case inputSizeNotMultipleOfPatch(inputSize: Int, patchSize: Int)
        case badInput(expected: Int, actual: Int)
    }

    public let featureDim: Int
    public let inputSize: Int
    public static let patchSize = 14
    static let heads = 6
    static let layers = 12
    static let storedGrid = 37
    static let epsilon: Float = 1e-6

    private struct Model {
        let weights: [String: MLXArray]
        let positions: MLXArray
    }

    /// MLXArray is not `Sendable`. The tensors are written once, in `init`, and only read afterwards; every forward pass
    /// holds `serial`, so two passes never build graphs over them at the same time.
    nonisolated(unsafe) private let model: Model
    private let serial = LockedState(())
    private let device: Device

    /// Loads the weights at `weightsURL` (a `model.safetensors` of `facebook/dinov2-small` or a compatible export).
    public init(weightsURL: URL, inputSize: Int = 224, device: Device) throws {
        guard inputSize % Self.patchSize == 0 else {
            throw Error.inputSizeNotMultipleOfPatch(inputSize: inputSize, patchSize: Self.patchSize)
        }
        let loaded = try Device.withDefaultDevice(device) { try loadArrays(url: weightsURL) }
        let positionKey = "embeddings.position_embeddings"
        guard let stored = loaded[positionKey] else { throw Error.missingTensor(positionKey) }
        let dim = stored.shape[2]
        guard stored.shape == [1, 1 + Self.storedGrid * Self.storedGrid, dim] else {
            throw Error.unexpectedShape(
                name: positionKey, expected: [1, 1 + Self.storedGrid * Self.storedGrid, dim], actual: stored.shape)
        }
        let target = inputSize / Self.patchSize
        let flat = stored.asArray(Float.self)
        let resampled = Self.resamplePositions(flat, dim: dim, from: Self.storedGrid, to: target)
        let positions = Device.withDefaultDevice(device) { MLXArray(resampled, [1, 1 + target * target, dim]) }
        self.model = Model(weights: loaded, positions: positions)
        self.featureDim = dim
        self.inputSize = inputSize
        self.device = device
    }

    public func forward(normalizedPixels: [Float]) throws -> [Float] {
        try forwardTokens(normalizedPixels: normalizedPixels).classToken
    }

    public func forwardTokens(normalizedPixels: [Float]) throws -> DINOv2PatchTokens {
        let expected = 3 * inputSize * inputSize
        guard normalizedPixels.count == expected else {
            throw Error.badInput(expected: expected, actual: normalizedPixels.count)
        }
        return try Device.withDefaultDevice(device) {
            let flat = try serial.withLock { _ in
                let tokens = try run(normalizedPixels, in: model)
                eval(tokens)
                return tokens.asArray(Float.self)
            }
            let grid = inputSize / Self.patchSize
            return DINOv2PatchTokens(
                featureDim: featureDim, gridSide: grid,
                classToken: Array(flat[0..<featureDim]), patches: Array(flat[featureDim...]))
        }
    }

    // MARK: Forward

    private func tensor(_ name: String, in model: Model) throws -> MLXArray {
        guard let value = model.weights[name] else { throw Error.missingTensor(name) }
        return value
    }

    private func linear(_ x: MLXArray, _ prefix: String, in model: Model) throws -> MLXArray {
        matmul(x, try tensor(prefix + ".weight", in: model).T) + (try tensor(prefix + ".bias", in: model))
    }

    private func norm(_ x: MLXArray, _ prefix: String, in model: Model) throws -> MLXArray {
        MLXFast.layerNorm(
            x, weight: try tensor(prefix + ".weight", in: model), bias: try tensor(prefix + ".bias", in: model),
            eps: Self.epsilon)
    }

    private func run(_ pixels: [Float], in model: Model) throws -> MLXArray {
        let image = MLXArray(pixels, [1, 3, inputSize, inputSize]).transposed(0, 2, 3, 1)
        let kernel = try tensor("embeddings.patch_embeddings.projection.weight", in: model).transposed(0, 2, 3, 1)
        var x = conv2d(image, kernel, stride: IntOrPair(Self.patchSize))
            + (try tensor("embeddings.patch_embeddings.projection.bias", in: model))
        x = x.reshaped(1, -1, featureDim)
        x = concatenated([try tensor("embeddings.cls_token", in: model), x], axis: 1) + model.positions
        for layer in 0..<Self.layers { x = try block(x, prefix: "encoder.layer.\(layer).", in: model) }
        return try norm(x, "layernorm", in: model)[0]
    }

    private func block(_ input: MLXArray, prefix: String, in model: Model) throws -> MLXArray {
        let headDim = featureDim / Self.heads
        let h = try norm(input, prefix + "norm1", in: model)
        func split(_ name: String) throws -> MLXArray {
            try linear(h, prefix + "attention.attention." + name, in: model)
                .reshaped(1, -1, Self.heads, headDim).transposed(0, 2, 1, 3)
        }
        let q = try split("query"), k = try split("key"), v = try split("value")
        let scores = softmax(matmul(q, k.transposed(0, 1, 3, 2)) * (1 / Float(headDim).squareRoot()), axis: -1)
        let attended = matmul(scores, v).transposed(0, 2, 1, 3).reshaped(1, -1, featureDim)
        var x = input + (try linear(attended, prefix + "attention.output.dense", in: model)) * (try tensor(prefix + "layer_scale1.lambda1", in: model))
        let m = try norm(x, prefix + "norm2", in: model)
        let mlp = try linear(gelu(try linear(m, prefix + "mlp.fc1", in: model)), prefix + "mlp.fc2", in: model)
        x += mlp * (try tensor(prefix + "layer_scale2.lambda1", in: model))
        return x
    }

    // MARK: Position-embedding resampling

    /// Bicubic resampling of a `from x from` grid of `dim`-vectors to `to x to`, the class-token row passed through.
    static func resamplePositions(_ flat: [Float], dim: Int, from: Int, to: Int) -> [Float] {
        let classToken = Array(flat[0..<dim])
        guard from != to else { return flat }
        let scale = Float(from) / Float(to)
        func cubic(_ t: Float) -> Float {
            let a: Float = -0.75
            let x = abs(t)
            if x <= 1 { return ((a + 2) * x - (a + 3)) * x * x + 1 }
            if x < 2 { return (((x - 5) * x + 8) * x - 4) * a }
            return 0
        }
        func taps(_ out: Int) -> [(index: Int, weight: Float)] {
            let source = (Float(out) + 0.5) * scale - 0.5
            let base = Int(source.rounded(.down))
            let frac = source - Float(base)
            return (-1...2).map { offset in
                (min(max(base + offset, 0), from - 1), cubic(Float(offset) - frac))
            }
        }
        var result = classToken
        result.reserveCapacity(dim * (1 + to * to))
        for row in 0..<to {
            let rowTaps = taps(row)
            for column in 0..<to {
                let columnTaps = taps(column)
                var vector = [Float](repeating: 0, count: dim)
                for r in rowTaps {
                    for c in columnTaps {
                        let weight = r.weight * c.weight
                        let start = dim * (1 + r.index * from + c.index)
                        for d in 0..<dim { vector[d] += weight * flat[start + d] }
                    }
                }
                result.append(contentsOf: vector)
            }
        }
        return result
    }
}
#endif
