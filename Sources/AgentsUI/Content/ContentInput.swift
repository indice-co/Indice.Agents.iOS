import Foundation
import AgentsClient
import AgentsModels

enum ContentKey: Hashable, Sendable {
    case mediaType(String)
    case clientFunction(String)
    case operation(String)

    static func display<Payload>(_ type: AgentMediaType<Payload>) -> Self {
        .mediaType(type.rawValue)
    }
}

extension ChatMessagePart.MediaType {
    /// Keep this exhaustive so each new wire type gets an explicit display contract.
    func displayKey(name: String?) -> ContentKey? {
        switch self {
        case .plainText: .display(.plainText)
        case .markdown: .display(.markdown)
        case .html: .display(.html)
        case .png: .display(.png)
        case .jpeg: .display(.jpeg)
        case .svg: .display(.svg)
        case .gif: .display(.gif)
        case .webp: .display(.webp)
        case .json: .display(.json)
        case .imageReference: .display(.imageReference)
        case .multipleChoice: .display(.multipleChoice)
        case .callout: .display(.callout)
        case .confirmation: .display(.confirmation)
        case .file: .display(.file)
        case .stripePayment: .display(.stripePayment)
        case .vivaPayment: .display(.vivaPayment)
        case .indiceHTML: .display(.indiceHTML)
        case .indiceSVG: .display(.indiceSVG)

        case .clientFunction: name.map(ContentKey.clientFunction)
        case .functionCallRequest, .functionCallResponse, .confirmationRequest, .confirmationResponse: nil
        }
    }
}

/// Keep the mapper's validated value alongside its wire representation for app-specific schemas.
struct ContentInput {
    let item: ChatContentItem
    let part: ChatMessagePart

    func rendererKey(for role: DexChatRole?) -> ContentKey? {
        guard part.mediaType == .functionCallRequest else { return key }
        guard role == .assistant, case .custom = item.content, let name = part.name else { return nil }
        return .operation(name)
    }

    var key: ContentKey? {
        // A text part may contain a data URI. Route the decoded format, while
        // keeping image references addressable by their envelope's media type.
        switch item.content {
        case .text: return .display(.plainText)
        case .markdown: return .display(.markdown)
        case .html: return .display(.html)
        case .imageData(_, let type) where part.mediaType != .imageReference:
            return .mediaType(type)
        default: break
        }

        if let type = part.mediaType {
            return type.displayKey(name: part.name)
        }

        return part.normalizedContentType.map(ContentKey.mediaType)
    }

    private var mappedValue: (any Decodable & Sendable)? {
        switch item.content {
        case .text(let text), .markdown(let text), .html(let text): text
        case .imageData(let data, let type): AgentImage.data(data, mediaType: type)
        case .imageURL(let url): AgentImage.url(url)
        case .multipleChoice(let choice): choice
        case .callout(let callout): callout
        case .confirmation(let confirmation): confirmation
        case .clientFunction(.showWeather(let report)): report
        case .clientFunction(.custom(_, let arguments)): arguments
        case .file(let file): file
        case .stripePayment(let payment): payment
        case .vivaPayment(let payment): payment
        case .custom, .unsupported, .unavailable, .operation: nil
        }
    }

    func decode<Payload: Decodable & Sendable>(_ type: Payload.Type) throws -> Payload {
        if let mappedValue, let payload = mappedValue as? Payload { return payload }

        // Never reinterpret a malformed known part as a different, more permissive model.
        if case .unavailable = item.content { throw PayloadError.unavailable }
        guard let value = part.value else { throw PayloadError.unavailable }
        return try APIJSON.decoder().decode(type, from: Data(value.utf8))
    }

    private enum PayloadError: Error {
        case unavailable
    }
}
