import Foundation

public extension ChatMessagePart {
    /// Known media types shared by outgoing and incoming message parts.
    /// The original contentType stays on the part, including parameters and unknown types.
    enum MediaType: String, APIModel, Hashable, CaseIterable {
        case plainText = "text/plain"
        case markdown = "text/markdown"
        case html = "text/html"

        case png = "image/png"
        case jpeg = "image/jpeg"
        case svg = "image/svg+xml"
        case gif = "image/gif"
        case webp = "image/webp"

        case json = "application/json"
        case imageReference = "application/vnd.indice.image+json"
        case multipleChoice = "application/vnd.indice.multiple-choice+json"
        case callout = "application/vnd.indice.callout+json"
        case confirmation = "application/vnd.indice.confirm+json"
        case clientFunction = "application/vnd.indice.client-function+json"
        case file = "application/vnd.indice.file+json"
        case stripePayment = "application/vnd.indice.payment.stripe+json"
        case vivaPayment = "application/vnd.indice.payment.viva+json"
        case functionCallRequest = "application/vnd.indice.function-call.request+json"
        case functionCallResponse = "application/vnd.indice.function-call.response+json"
        case confirmationRequest = "application/vnd.indice.confirmation.request+json"
        case confirmationResponse = "application/vnd.indice.confirmation.response+json"
        case indiceHTML = "text/vnd.indice.html+json"
        case indiceSVG = "text/vnd.indice.svg+json"
    }

    var mediaType: MediaType? {
        normalizedContentType.flatMap(MediaType.init(rawValue:))
    }

    package var isText: Bool {
        normalizedContentType?.hasPrefix("text/") == true
    }

    package var normalizedContentType: String? {
        guard let contentType else { return nil }
        let name = Self.normalize(contentType)
        return name.isEmpty ? nil : name
    }

    package static func normalize(_ contentType: String) -> String {
        contentType
            .prefix { $0 != ";" }
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    init(value: String, contentType: MediaType, requestId: String? = nil, name: String? = nil) {
        self.init(value: value, contentType: contentType.rawValue, requestId: requestId, name: name)
    }
}
