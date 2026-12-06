import CoreKit
import Foundation

extension JSONValue {
    init(wire data: Data) throws {
        self = try JSONCodec().decode(JSONValue.self, from: data)
    }
}
