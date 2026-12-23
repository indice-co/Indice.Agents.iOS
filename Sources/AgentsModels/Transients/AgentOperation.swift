/// A case-sensitive workflow port name paired with the payload it requests
/// and the answer it accepts. The name is independent of any particular call.
public struct AgentOperation<
    Request: Decodable & Sendable,
    Response: Encodable & Sendable
>: RawRepresentable, ExpressibleByStringLiteral, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.init(rawValue: value)
    }
}
