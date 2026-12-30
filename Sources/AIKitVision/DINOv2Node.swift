// MARK: - DINOv2Node

#if canImport(CoreGraphics)
import CoreGraphics
import CoreKit
import Foundation

// MARK: - Embedding value type

/// DINOv2 output: `[1, D]` flat embedding. `D` is fixed at 384 for ViT-S/14.
public struct DINOv2Embedding: Sendable, Equatable {
    public let featureDim: Int
    /// Row-major float32 embedding. For ViT-S/14 this is `[384]`.
    public let data: [Float]

    public init(featureDim: Int, data: [Float]) {
        self.featureDim = featureDim
        self.data = data
    }
}

// MARK: - Errors

public enum DINOv2Error: Error, Sendable, Equatable {
    case preprocessingFailed
    case backendUnavailable(String)
    case invalidInput(String)
}

/// What a DINOv2 forward pass returns: the class token and one token per patch, row-major over the patch grid.
public struct DINOv2PatchTokens: Sendable, Equatable {
    public let featureDim: Int
    public let gridSide: Int
    public let classToken: [Float]
    public let patches: [Float]

    public init(featureDim: Int, gridSide: Int, classToken: [Float], patches: [Float]) {
        self.featureDim = featureDim
        self.gridSide = gridSide
        self.classToken = classToken
        self.patches = patches
    }

    public var patchCount: Int { gridSide * gridSide }

    /// The token of the patch at `row`, `column`.
    public func patch(row: Int, column: Int) -> ArraySlice<Float> {
        let start = (row * gridSide + column) * featureDim
        return patches[start..<(start + featureDim)]
    }
}

/// A DINOv2 backend that also exposes the patch tokens (what `DINOv2LayoutAnalyzer.analyze(tokens:)` reads).
public protocol DINOv2PatchTokenBackend: DINOv2Backend {
    func forwardTokens(normalizedPixels: [Float]) async throws -> DINOv2PatchTokens
}

// MARK: - Backend protocol

/// Pluggable DINOv2 image-embedding backend; implementations are deterministic
/// for identical normalized pixel inputs.
public protocol DINOv2Backend: Sendable {
    /// Forward pass over a normalized 224×224 RGB pixel tensor (`[1, 3, 224, 224]`,
    /// row-major in CHW order, already ImageNet-normalized).
    func forward(normalizedPixels: [Float]) async throws -> [Float]

    /// Declared output feature dimension. ViT-S/14 = 384.
    var featureDim: Int { get }

    /// Declared input spatial size. ViT-S/14 = 224.
    var inputSize: Int { get }
}

// MARK: - Mock backend (deterministic, CoreML-free)

/// Deterministic in-process backend.
public struct MockDINOv2Backend: DINOv2Backend {
    public let featureDim: Int
    public let inputSize: Int

    public init(featureDim: Int = 384, inputSize: Int = 224) {
        self.featureDim = featureDim
        self.inputSize = inputSize
    }

    public func forward(normalizedPixels: [Float]) throws -> [Float] {
        var h = Self.fnv1aOffset
        for value in normalizedPixels {
            let bits = value.bitPattern
            h = (h ^ UInt64(bits)) &* Self.fnv1aPrime
        }
        var output = [Float](repeating: 0, count: featureDim)
        for i in 0..<featureDim {
            let mixed = h &+ UInt64(i) &* 0x9E37_79B9_7F4A_7C15
            let top = Float((mixed >> 40) & 0x00FF_FFFF) / Float(0x00FF_FFFF)
            output[i] = top * 2.0 - 1.0
        }
        var sq: Float = 0
        for v in output { sq += v * v }
        let norm = sqrtf(max(sq, 1e-12))
        for i in 0..<output.count { output[i] /= norm }
        return output
    }

    private static let fnv1aOffset: UInt64 = 0xCBF2_9CE4_8422_2325
    private static let fnv1aPrime: UInt64 = 0x0000_0100_0000_01B3
}

// MARK: - Node metadata (parallel to VJEPANodeMetadata)

/// Model metadata advertised in every DINOv2Node heartbeat (spec BR-16).
public struct DINOv2NodeMetadata: Codable, Sendable, Equatable {
    public let modelName: String
    public let modelVersion: String
    public let inputFrames: Int
    public let embeddingDim: Int
    public let latencyP50Ms: Int
    public let memoryPeakMB: Int

    public init(
        modelName: String,
        modelVersion: String,
        inputFrames: Int,
        embeddingDim: Int,
        latencyP50Ms: Int,
        memoryPeakMB: Int
    ) {
        self.modelName = modelName
        self.modelVersion = modelVersion
        self.inputFrames = inputFrames
        self.embeddingDim = embeddingDim
        self.latencyP50Ms = latencyP50Ms
        self.memoryPeakMB = memoryPeakMB
    }
}

// MARK: - Heartbeat payload

public struct DINOv2ProviderHeartbeat: Codable, Sendable, Equatable {
    public let nodeId: String
    public let hostname: String
    public let nodeKind: String
    public let sentAt: Date
    public let metadata: DINOv2NodeMetadata

    public init(
        nodeId: String,
        hostname: String,
        nodeKind: String,
        sentAt: Date,
        metadata: DINOv2NodeMetadata
    ) {
        self.nodeId = nodeId
        self.hostname = hostname
        self.nodeKind = nodeKind
        self.sentAt = sentAt
        self.metadata = metadata
    }
}

// MARK: - Node

/// DINOv2 provider node.
public actor DINOv2Node {
    // MARK: Identity

    nonisolated public let nodeId: String
    nonisolated public let hostname: String
    nonisolated public let modelVersion: String
    nonisolated public let backend: DINOv2Backend

    // MARK: Latency tracking

    private var latenciesMs: [Int] = []
    private let latencyCapacity: Int = 64

    // MARK: Constants

    public static let nodeKind: String = "provider"

    // MARK: Init

    public init(
        nodeId: String,
        hostname: String,
        backend: DINOv2Backend,
        modelVersion: String
    ) {
        self.nodeId = nodeId
        self.hostname = hostname
        self.backend = backend
        self.modelVersion = modelVersion
    }

    nonisolated public var name: String { "dinov2-vits14" }

    // MARK: Embedding API

    /// Embed a `CGImage` to a `[1, 384]` DINOv2 embedding.
    nonisolated public func embed(image: CGImage) async throws -> DINOv2Embedding {
        let start = Date()
        let pixels = try Self.preprocess(image: image, size: backend.inputSize)
        let flat = try await backend.forward(normalizedPixels: pixels)
        guard flat.count == backend.featureDim else {
            throw DINOv2Error.backendUnavailable(
                "backend returned \(flat.count) floats, expected \(backend.featureDim)"
            )
        }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        Task { await self.recordLatency(ms) }
        return DINOv2Embedding(featureDim: backend.featureDim, data: flat)
    }

    /// The class token and every patch token of `image`, for a backend that exposes them.
    nonisolated public func embedTokens(image: CGImage) async throws -> DINOv2PatchTokens {
        guard let tokenBackend = backend as? any DINOv2PatchTokenBackend else {
            throw DINOv2Error.backendUnavailable("backend does not expose patch tokens")
        }
        let pixels = try Self.preprocess(image: image, size: backend.inputSize)
        return try await tokenBackend.forwardTokens(normalizedPixels: pixels)
    }

    // MARK: Heartbeat

    public func makeHeartbeat(now: Date = Date()) -> DINOv2ProviderHeartbeat {
        DINOv2ProviderHeartbeat(
            nodeId: nodeId,
            hostname: hostname,
            nodeKind: Self.nodeKind,
            sentAt: now,
            metadata: makeMetadata()
        )
    }

    public func publishHeartbeat(via publisher: VisionNATSPublisher, now: Date = Date()) async throws {
        let hb = makeHeartbeat(now: now)
        let data = try JSONCodec().encode(hb)
        try await publisher.publish(data, as: .nodeHeartbeat)
    }

    public func makeMetadata() -> DINOv2NodeMetadata {
        DINOv2NodeMetadata(
            modelName: name,
            modelVersion: modelVersion,
            inputFrames: 1,
            embeddingDim: backend.featureDim,
            latencyP50Ms: computeLatencyP50(),
            memoryPeakMB: VJEPANode.residentMemoryMB()
        )
    }

    // MARK: Internals

    private func recordLatency(_ ms: Int) {
        latenciesMs.append(ms)
        if latenciesMs.count > latencyCapacity {
            latenciesMs.removeFirst(latenciesMs.count - latencyCapacity)
        }
    }

    private func computeLatencyP50() -> Int {
        guard !latenciesMs.isEmpty else { return 0 }
        let sorted = latenciesMs.sorted()
        return sorted[sorted.count / 2]
    }

    // MARK: - Preprocessing (CGImage → normalized [1, 3, H, W] float tensor)

    static func preprocess(image: CGImage, size: Int) throws -> [Float] {
        let bytesPerRow = size * 4
        var buffer = [UInt8](repeating: 0, count: size * bytesPerRow)
        let space = CGColorSpaceCreateDeviceRGB()
        let info: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        try buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress, let ctx = CGContext(
                data: base,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: space,
                bitmapInfo: info
            ) else {
                throw DINOv2Error.preprocessingFailed
            }
            ctx.interpolationQuality = .high
            let rect = CGRect(x: 0, y: 0, width: size, height: size)
            ctx.draw(image, in: rect)
        }

        let meanR: Float = 0.485, meanG: Float = 0.456, meanB: Float = 0.406
        let stdR: Float = 0.229, stdG: Float = 0.224, stdB: Float = 0.225

        var data = [Float](repeating: 0, count: 3 * size * size)
        for y in 0..<size {
            for x in 0..<size {
                let pixel = (y * size + x) * 4
                let r = Float(buffer[pixel + 0]) / 255.0
                let g = Float(buffer[pixel + 1]) / 255.0
                let b = Float(buffer[pixel + 2]) / 255.0
                let rIdx = (0 * size + y) * size + x
                let gIdx = (1 * size + y) * size + x
                let bIdx = (2 * size + y) * size + x
                data[rIdx] = (r - meanR) / stdR
                data[gIdx] = (g - meanG) / stdG
                data[bIdx] = (b - meanB) / stdB
            }
        }
        return data
    }
}

#endif
