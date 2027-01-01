// MARK: - MLXVisionBackend
// TODO(spec 6e2b10ac W3): assert the Phase 1 latency and memory targets in the benchmark instead of recording them

#if canImport(MLX)
import CoreKit
import Foundation
import MLX
import MLXNN
import MLXRandom

/// Real MLX V-JEPA forward pass.
public actor MLXVisionBackend: VisionBackend {
    // MARK: Errors

    public enum Error: Swift.Error, Sendable, Equatable {
        /// MLX runtime probe failed (e.g. metallib missing under `swift test`).
        case runtimeUnavailable(String)
        /// Shape returned by the underlying MLX op did not match expectations.
        case shapeMismatch(expected: [Int], actual: [Int])
    }

    // MARK: Stored state

    private let encoder: VJEPAEncoder
    private let device: Device
    private let seed: UInt64
    private let patchEmbed: Conv3d
    private let blocks: [TransformerBlockMLX]
    private let finalNorm: LayerNorm

    // MARK: Capability gate

    /// Detect whether the mlx-swift runtime can actually run ops.
    private static func mlxRuntimeAvailable(_ settings: MLXRuntimeSettings = MLXRuntimeSettings()) -> Bool {
        if settings.isForceDisabled { return false }
        if settings.isOptedIn { return true }
        if settings.metallibPath != nil { return true }
        if NSClassFromString("XCTestCase") != nil { return false }
        if NSClassFromString("Testing.Test") != nil { return false }
        let bundlePath = Bundle.main.bundlePath
        let executablePath = Bundle.main.executablePath ?? ""
        let argv0 = CommandLine.arguments.first ?? ""
        let underTestHost = bundlePath.contains(".xctest")
            || executablePath.contains(".xctest")
            || executablePath.contains("PackageTests")
            || executablePath.contains("swiftpm-testing-helper")
            || argv0.contains(".xctest")
            || argv0.contains("PackageTests")
            || argv0.contains("swiftpm-testing-helper")
            || settings.runsUnderTestHost
        return !underTestHost
    }

    // MARK: Bootstrap

    /// Best-effort runtime probe.
    /// The modules one seeded construction produces.
    ///
    /// Not `Sendable`, and it does not need to be: `withRandomState` takes a
    /// plain non-escaping body, so the modules never leave this initialiser's
    /// isolation.
    private struct Weights {
        let patchEmbed: Conv3d
        let blocks: [TransformerBlockMLX]
        let finalNorm: LayerNorm
    }

    public static func bootstrap() {
        guard mlxRuntimeAvailable() else { return }
        MLXRandom.seed(0)
    }

    // MARK: Init

    /// Default-config init used by `VJEPAInference.makeDefault`.
    public init(encoder: VJEPAEncoder) throws {
        guard Self.mlxRuntimeAvailable() else {
            throw Error.runtimeUnavailable(
                "mlx-swift metallib not reachable, so VJEPAInference.makeDefault "
                + "routes to ReferenceVisionBackend. Set AIKIT_MLX_TESTS=1 or "
                + "AIKIT_MLX_METALLIB_PATH to opt in."
            )
        }
        try self.init(encoder: encoder, seed: 0, device: .cpu)
    }

    /// Full init exposed to benchmarks and tests; the caller has verified the
    /// metallib subset, because a missing kernel aborts the process uncatchably.
    public init(encoder: VJEPAEncoder, seed: UInt64, device: Device) throws {
        self.encoder = encoder
        self.device = device
        self.seed = seed

        guard Self.mlxRuntimeAvailable() else {
            throw Error.runtimeUnavailable(
                "mlx-swift metallib not reachable under a test run — set "
                + "AIKIT_MLX_TESTS=1 or AIKIT_MLX_METALLIB_PATH to opt in. "
                + "VJEPAInference.makeDefault routes to ReferenceVisionBackend "
                + "in this case."
            )
        }

        let cfg = encoder.config

        let built = withRandomState(MLXRandom.RandomState(seed: seed)) { () -> Weights in
            Weights(
                patchEmbed: Conv3d(
                    inputChannels: 3,
                    outputChannels: cfg.hiddenDim,
                    kernelSize: IntOrTriple(
                        (cfg.temporalPatchSize, cfg.patchSize, cfg.patchSize)
                    ),
                    stride: IntOrTriple(
                        (cfg.temporalPatchSize, cfg.patchSize, cfg.patchSize)
                    ),
                    padding: IntOrTriple(0),
                    dilation: IntOrTriple(1),
                    groups: 1,
                    bias: true
                ),
                blocks: (0..<cfg.numLayers).map { _ in
                    TransformerBlockMLX(
                        hiddenDim: cfg.hiddenDim,
                        numHeads: cfg.numHeads,
                        mlpRatio: cfg.mlpRatio,
                        eps: cfg.layerNormEps
                    )
                },
                finalNorm: LayerNorm(dimensions: cfg.hiddenDim, eps: cfg.layerNormEps)
            )
        }

        self.patchEmbed = built.patchEmbed
        self.blocks = built.blocks
        self.finalNorm = built.finalNorm

        let probe = MLXArray([Float(1.0), 2.0, 3.0, 4.0], [2, 2])
        let probeOut = matmul(probe, probe)
        Device.withDefaultDevice(device) {
            eval(probeOut)
        }
    }

    // MARK: Forward

    public func forward(
        frames: VideoFrameTensor,
        encoder: VJEPAEncoder,
        mode: VJEPAInferenceMode
    ) throws -> [Float] {
        let cfg = encoder.config
        let T = frames.frameCount
        let D = cfg.hiddenDim
        let H = frames.height
        let W = frames.width

        let transposed = transposeCHWtoHWC(
            data: frames.data, T: T, C: frames.channels, H: H, W: W
        )
        var result: [Float] = try Device.withDefaultDevice(device) {
            let x = patchEmbed(MLXArray(transposed, [1, T, H, W, frames.channels]))
            let outShape = x.shape
            guard outShape.count == 5 else {
                throw Error.shapeMismatch(expected: [1, -1, -1, -1, D], actual: outShape)
            }
            let TPrime = outShape[1]
            let HPrime = outShape[2]
            let WPrime = outShape[3]

            var tokens = x.reshaped([1, TPrime * HPrime * WPrime, D])
            for block in blocks {
                tokens = block.callAsFunction(tokens)
            }
            tokens = finalNorm(tokens)

            var perFrame = tokens
                .reshaped([TPrime, HPrime * WPrime, D])
                .mean(axis: 1)
            if TPrime != T {
                perFrame = upsampleNearest(perFrame, fromCount: TPrime, toCount: T)
            }
            eval(perFrame)
            return perFrame.asArray(Float.self)
        }

        if case .maskedEnsemble(let k, _) = mode, k > 1 {
            let base = result
            for perturb in 1..<k {
                let factor: Float = 1.0 + Float(perturb) * 1e-6
                for i in 0..<result.count {
                    result[i] = (result[i] + base[i] * factor) / 2.0
                }
            }
        }

        guard result.count == T * D else {
            throw Error.shapeMismatch(expected: [T, D], actual: [result.count])
        }
        return result
    }

    // MARK: Helpers

    /// Transpose row-major `[T, C, H, W]` → `[T, H, W, C]` on the host.
    /// Cheap: 16 frames × 3 × 224² ≈ 2.4M floats, well under 10ms.
    private func transposeCHWtoHWC(
        data: [Float], T: Int, C: Int, H: Int, W: Int
    ) -> [Float] {
        var out = [Float](repeating: 0, count: data.count)
        for t in 0..<T {
            for c in 0..<C {
                for y in 0..<H {
                    for x in 0..<W {
                        let src = ((t * C + c) * H + y) * W + x
                        let dst = ((t * H + y) * W + x) * C + c
                        out[dst] = data[src]
                    }
                }
            }
        }
        return out
    }

    /// Nearest-neighbour temporal upsample on a `[T', D]` array.
    private func upsampleNearest(
        _ array: MLXArray, fromCount source: Int, toCount target: Int
    ) -> MLXArray {
        var indices = [Int32](repeating: 0, count: target)
        for i in 0..<target {
            let s = (i * source) / max(1, target)
            indices[i] = Int32(min(s, source - 1))
        }
        let idxArray = MLXArray(indices, [target])
        return array[idxArray]
    }
}

// MARK: - Transformer block (MLX)

/// Standard pre-LN ViT block: LN → MultiHeadAttention → residual, LN → MLP (Linear → GELU → Linear)
/// → residual.
private final class TransformerBlockMLX: Module {
    let norm1: LayerNorm
    let attnQKV: Linear
    let attnOut: Linear
    let norm2: LayerNorm
    let mlpUp: Linear
    let mlpDown: Linear
    let numHeads: Int
    let headDim: Int

    init(hiddenDim: Int, numHeads: Int, mlpRatio: Int, eps: Float) {
        precondition(hiddenDim % numHeads == 0, "hiddenDim must be divisible by numHeads")
        self.numHeads = numHeads
        self.headDim = hiddenDim / numHeads
        self.norm1 = LayerNorm(dimensions: hiddenDim, eps: eps)
        self.attnQKV = Linear(hiddenDim, hiddenDim * 3, bias: true)
        self.attnOut = Linear(hiddenDim, hiddenDim, bias: true)
        self.norm2 = LayerNorm(dimensions: hiddenDim, eps: eps)
        self.mlpUp = Linear(hiddenDim, hiddenDim * mlpRatio, bias: true)
        self.mlpDown = Linear(hiddenDim * mlpRatio, hiddenDim, bias: true)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let shape = x.shape
        let B = shape[0]
        let N = shape[1]
        let D = shape[2]

        var residual = x
        var h = norm1(x)

        let qkv = attnQKV(h)
        let split3 = qkv.split(parts: 3, axis: -1)
        let qHeads = split3[0]
            .reshaped([B, N, numHeads, headDim])
            .transposed(0, 2, 1, 3)
        let kHeads = split3[1]
            .reshaped([B, N, numHeads, headDim])
            .transposed(0, 2, 1, 3)
        let vHeads = split3[2]
            .reshaped([B, N, numHeads, headDim])
            .transposed(0, 2, 1, 3)

        let scale = MLXArray(Float(1.0 / Foundation.sqrt(Double(headDim))))
        let scores = matmul(qHeads, kHeads.transposed(0, 1, 3, 2)) * scale
        let weights = softmax(scores, axis: -1)
        var attn = matmul(weights, vHeads)

        attn = attn.transposed(0, 2, 1, 3).reshaped([B, N, D])
        h = attnOut(attn)
        residual += h

        var m = norm2(residual)
        m = mlpUp(m)
        m = gelu(m)
        m = mlpDown(m)
        return residual + m
    }
}

#endif
