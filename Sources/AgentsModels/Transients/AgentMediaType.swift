import Foundation

/// A display media type paired with the payload a renderer receives. Matching
/// ignores case, surrounding whitespace and MIME parameters.
public struct AgentMediaType<Payload: Decodable & Sendable>:
    RawRepresentable,
    ExpressibleByStringLiteral,
    Hashable,
    Sendable
{
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = ChatMessagePart.normalize(rawValue)
    }

    public init(stringLiteral value: String) {
        self.init(rawValue: value)
    }

    public init(_ type: ChatMessagePart.MediaType) {
        self.init(rawValue: type.rawValue)
    }
}

public extension AgentMediaType<String> {
    static let plainText = Self(.plainText)
    static let markdown = Self(.markdown)
    static let html = Self(.html)
}

/// The resolved image source. Both image references and individual image
/// media types can carry either inline bytes or a remote URL.
public enum AgentImage: Sendable, Hashable, Codable {
    case data(Data, mediaType: String)
    case url(URL)
}

public extension AgentMediaType<AgentImage> {
    static let png = Self(.png)
    static let jpeg = Self(.jpeg)
    static let svg = Self(.svg)
    static let gif = Self(.gif)
    static let webp = Self(.webp)
    static let imageReference = Self(.imageReference)
}

public extension AgentMediaType<JSONValue> {
    static let json = Self(.json)
    static let indiceHTML = Self(.indiceHTML)
    static let indiceSVG = Self(.indiceSVG)
}

public extension AgentMediaType<MultipleChoice> {
    static let multipleChoice = Self(.multipleChoice)
}

public extension AgentMediaType<Callout> {
    static let callout = Self(.callout)
}

public extension AgentMediaType<Confirmation> {
    static let confirmation = Self(.confirmation)
}

public extension AgentMediaType<FileReference> {
    static let file = Self(.file)
}

public extension AgentMediaType<StripePayment> {
    static let stripePayment = Self(.stripePayment)
}

public extension AgentMediaType<VivaPayment> {
    static let vivaPayment = Self(.vivaPayment)
}
