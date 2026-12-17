import CoreKit
import Foundation
import Testing
@testable import AIKit

private let hash = String(repeating: "cd", count: 32)

@Suite("AIModelSource")
struct AIModelSourceTests {

    private func source(sha: String = hash, size: Int64 = 10) -> AIModelSource {
        AIModelSource(repo: "some-org/some-repo", file: "weights.bin", sha256: sha, sizeBytes: size)
    }

    @Test("a vision-embedding model without a source is refused, naming the entry")
    func visionModelNeedsASource() {
        #expect(throws: AIModelRegistryError.missingSource(entry: "eyes")) {
            try AIModelDeclaration(id: "eyes", provider: "huggingface", capabilities: [AIModelCapability.visionEmbedding], contextWindow: 257)
        }
    }

    @Test("a checksum that is not 64 hex digits is refused")
    func badChecksum() {
        #expect(throws: AIModelRegistryError.badChecksum(entry: "eyes", value: "00")) {
            try AIModelDeclaration(
                id: "eyes", provider: "huggingface", capabilities: [AIModelCapability.visionEmbedding], contextWindow: 257,
                source: source(sha: "00"))
        }
    }

    @Test("a non-positive size is refused")
    func nonPositiveSize() {
        #expect(throws: AIModelRegistryError.nonPositiveSize(entry: "eyes", value: 0)) {
            try AIModelDeclaration(
                id: "eyes", provider: "huggingface", capabilities: [AIModelCapability.visionEmbedding], contextWindow: 257,
                source: source(size: 0))
        }
    }

    @Test("a declaration with a source survives an encode and decode round trip")
    func roundTrip() throws {
        let declaration = try AIModelDeclaration(
            id: "eyes", provider: "huggingface", capabilities: [AIModelCapability.visionEmbedding], contextWindow: 257,
            source: source())
        let decoded = try JSONCodec().decode(AIModelDeclaration.self, from: JSONCodec().encode(declaration))
        #expect(decoded == declaration)
        #expect(decoded.source?.revision == "main")
    }

    @Test("a hosted model needs no source")
    func hostedModelHasNone() throws {
        let declaration = try AIModelDeclaration(
            id: "chat", provider: "p", capabilities: [AIModelCapability.completion], contextWindow: 1000)
        #expect(declaration.source == nil)
    }
}
