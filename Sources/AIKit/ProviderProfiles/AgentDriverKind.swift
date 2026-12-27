/// `[providers.<name>] driver = "claude" | "opencode"`: the CLI that runs this provider's agents.
public enum AgentDriverKind: Codable, Sendable, Equatable {
    case claude
    case opencode
    /// A value shikki cannot drive; dispatch fails and names it.
    case unrecognised(String)

    private static let claudeName = "claude"
    /// The opencode driver's setting value, provider name and binary name.
    public static let openCodeName = "opencode"

    public var settingValue: String {
        switch self {
        case .claude: Self.claudeName
        case .opencode: Self.openCodeName
        case .unrecognised(let raw): raw
        }
    }

    public init(settingValue: String) {
        switch settingValue {
        case Self.claudeName: self = .claude
        case Self.openCodeName: self = .opencode
        default: self = .unrecognised(settingValue)
        }
    }

    public init(from decoder: Decoder) throws {
        self.init(settingValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(settingValue)
    }
}
