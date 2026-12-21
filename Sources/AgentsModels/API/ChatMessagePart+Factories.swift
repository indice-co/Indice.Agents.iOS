import Foundation

public extension ChatMessagePart {
    static func plainText(_ text: String, requestId: String? = nil, name: String? = nil) -> Self {
        .init(value: text, contentType: .plainText, requestId: requestId, name: name)
    }

    static func markdown(_ text: String, name: String? = nil) -> Self {
        .init(value: text, contentType: .markdown, name: name)
    }

    static func html(_ html: String, name: String? = nil) -> Self {
        .init(value: html, contentType: .html, name: name)
    }

    // The request validator accepts only PNG and JPEG, both as complete data URIs.
    static func png(_ data: Data, name: String? = nil) -> Self {
        image(data, type: .png, name: name)
    }

    static func jpeg(_ data: Data, name: String? = nil) -> Self {
        image(data, type: .jpeg, name: name)
    }

    private static func image(_ data: Data, type: MediaType, name: String?) -> Self {
        .init(value: "data:\(type.rawValue);base64,\(data.base64EncodedString())", contentType: type, name: name)
    }

    static func json(_ payload: some Encodable, name: String? = nil) throws -> Self {
        try encodedJSON(payload, type: .json, name: name)
    }

    static func multipleChoice(_ choice: MultipleChoice) throws -> Self {
        try encodedJSON(choice, type: .multipleChoice)
    }

    static func callout(_ callout: Callout) throws -> Self {
        try encodedJSON(callout, type: .callout)
    }

    static func confirmation(_ confirmation: Confirmation) throws -> Self {
        try encodedJSON(confirmation, type: .confirmation)
    }

    static func confirmationResponse(_ answer: String, requestId: String) throws -> Self {
        try encodedJSON(answer, type: .confirmationResponse, requestId: requestId)
    }

    package static func encodedJSON(
        _ payload: some Encodable, type: MediaType, requestId: String? = nil, name: String? = nil
    ) throws -> Self {
        let data = try APIJSON.encoder().encode(payload)
        return .init(value: String(decoding: data, as: UTF8.self), contentType: type, requestId: requestId, name: name)
    }
}
