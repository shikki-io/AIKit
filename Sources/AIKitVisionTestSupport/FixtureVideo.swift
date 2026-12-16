#if canImport(AVFoundation)
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

public enum FixtureVideo {

    /// A synthetic 30 fps video of `frameCount` square frames in a temporary file, each frame a deterministic gradient.
    public static func render(frameCount: Int = 60, size: Int = 240) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "vjepa-fixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "fixture.mov")

        let width = size
        let height = size
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // swiftlint:disable:next untyped_wire_dictionary - AVFoundation takes this dictionary
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        // swiftlint:disable:next untyped_wire_dictionary - AVFoundation takes this dictionary
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: attrs
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for i in 0..<frameCount {
            // Poll the input until it is ready — simpler and deterministic than a callback queue.
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixelBuffer)
            guard let buf = pixelBuffer else { continue }
            CVPixelBufferLockBaseAddress(buf, [])
            let ptr = CVPixelBufferGetBaseAddress(buf)!
            let bpr = CVPixelBufferGetBytesPerRow(buf)
            let luminance = UInt8((i * 4) % 255)
            for y in 0..<height {
                let rowPtr = ptr.advanced(by: y * bpr).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    rowPtr[4 * x + 0] = UInt8((x &* 3) & 0xFF)   // B
                    rowPtr[4 * x + 1] = luminance                 // G
                    rowPtr[4 * x + 2] = UInt8((y &* 5) & 0xFF)   // R
                    rowPtr[4 * x + 3] = 255                       // A
                }
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            let pts = CMTime(value: CMTimeValue(i), timescale: 30)
            adaptor.append(buf, withPresentationTime: pts)
        }
        input.markAsFinished()
        // Awaited, not blocked on: a DispatchSemaphore here parks a cooperative
        // thread, and with the suite's parallel tests the pool runs out of
        // threads and the run hangs at 0% CPU.
        await writer.finishWriting()
        return url
    }
}
#endif
