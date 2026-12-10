#if canImport(CoreGraphics) && canImport(ImageIO)
import AIKitImageCompare
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import AIKitVision

@Suite("DINOv2ImageComparator")
struct DINOv2ImageComparatorTests {

    private static func png(buttonX: Int, buttonY: Int) throws -> Data {
        let size = 64
        var buffer = [UInt8](repeating: 220, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let pixel = (y * size + x) * 4
                let inButton = x >= buttonX && x < buttonX + 16 && y >= buttonY && y < buttonY + 16
                let gray: UInt8 = inButton ? 40 : 220
                buffer[pixel] = gray
                buffer[pixel + 1] = gray
                buffer[pixel + 2] = gray
                buffer[pixel + 3] = 255
            }
        }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let provider = try #require(CGDataProvider(data: Data(buffer) as CFData))
        let made = CGImage(
            width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        let image = try #require(made)
        let output = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private static func comparator() -> DINOv2ImageComparator {
        DINOv2ImageComparator(node: DINOv2NodeTestsCompanion.makeDINOv2Node())
    }

    @Test("identical PNGs read as the same image, by a perceptual method naming its model")
    func identicalImages() async throws {
        let png = try Self.png(buttonX: 10, buttonY: 10)
        let comparison = try await Self.comparator().compare(reference: png, candidate: png)
        #expect(comparison.similarity > 0.999)
        #expect(comparison.method == .perceptual(model: "dinov2-vits14"))
        #expect(comparison.detail["cosine"] != nil)
    }

    @Test("a moved element scores lower than an identical image")
    func movedElementScoresLower() async throws {
        let reference = try Self.png(buttonX: 10, buttonY: 10)
        let moved = try Self.png(buttonX: 40, buttonY: 40)
        let same = try await Self.comparator().compare(reference: reference, candidate: reference)
        let changed = try await Self.comparator().compare(reference: reference, candidate: moved)
        #expect(changed.similarity < same.similarity)
        #expect(changed.differencePercentage > same.differencePercentage)
    }

    @Test("the comparison is symmetric")
    func symmetric() async throws {
        let a = try Self.png(buttonX: 10, buttonY: 10)
        let b = try Self.png(buttonX: 40, buttonY: 40)
        let forward = try await Self.comparator().compare(reference: a, candidate: b)
        let backward = try await Self.comparator().compare(reference: b, candidate: a)
        #expect(abs(forward.similarity - backward.similarity) < 1e-9)
    }

    @Test("bytes that are not an image name the side that failed")
    func undecodableNamesTheSide() async throws {
        let good = try Self.png(buttonX: 10, buttonY: 10)
        await #expect(throws: ImageComparisonError.undecodable(side: .candidate)) {
            _ = try await Self.comparator().compare(reference: good, candidate: Data("not an image".utf8))
        }
        await #expect(throws: ImageComparisonError.undecodable(side: .reference)) {
            _ = try await Self.comparator().compare(reference: Data(), candidate: good)
        }
    }
}
#endif
