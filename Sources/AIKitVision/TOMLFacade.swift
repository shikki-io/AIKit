import TOML

/// The one place AIKitVision touches a TOML package: a caller decodes a document through this seam and never imports the library.
enum TOMLFacade {

    /// The document decoded as `Value`; any library failure becomes one message.
    static func decode<Value: Decodable>(_ type: Value.Type, from text: String) throws(TOMLFacadeError) -> Value {
        do {
            return try TOMLDecoder().decode(type, from: text)
        } catch {
            throw TOMLFacadeError(reason: "\(error)")
        }
    }
}

struct TOMLFacadeError: Error, Equatable {
    let reason: String
}
