import CoreKit
import Foundation

/// A request body encoded before its endpoint is built: an encoding failure throws, so no request goes out bare.
struct EncodedBody: Sendable {
    let members: [String: JSONValue]

    /// - Throws: An encoding error when `body` is not a JSON object.
    init(_ body: some Encodable) throws {
        let codec = JSONCodec()
        members = try codec.decode([String: JSONValue].self, from: codec.encode(body))
    }

    /// The shape `NetKit.EndPoint.body` declares.
    var netKitBody: [String: Any] { members.mapValues(\.untyped) } // swiftlint:disable:this untyped_wire_dictionary - NetKit's EndPoint requires this type
}
