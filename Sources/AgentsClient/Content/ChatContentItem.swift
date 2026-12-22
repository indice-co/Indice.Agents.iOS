import Foundation
import AgentsModels

/// A presentation value, separate from the raw API's ChatMessagePart. One message
/// can contain many of these, in exactly the order of `content.parts`.
public struct ChatContentItem: Sendable, Equatable, Identifiable {
    /// The part's position in its message. It remains stable while text is appended
    /// to that part and while subsequent parts arrive during streaming.
    public let id: Int
    public let content: Content
    public let caption: String?

    public enum Content: Sendable, Equatable {
        case text(String)
        case markdown(String)
        /// Decoded markup, whether the API sent literal HTML or an HTML data URI.
        case html(String)
        /// Already decoded bytes. Base64 is a wire encoding, not an image format;
        /// the media type distinguishes PNG/JPEG/SVG/etc. for the chosen renderer.
        case imageData(Data, mediaType: String)
        case imageURL(URL)
        case multipleChoice(MultipleChoice)
        case callout(Callout)
        case confirmation(Confirmation)
        case clientFunction(ClientFunction)
        case file(FileReference)
        case stripePayment(StripePayment)
        case vivaPayment(VivaPayment)
        case operation(requestId: String, _ operation: Operation)
        /// The original part for an unknown media type or a complete request with an unknown operation name.
        case custom(ChatMessagePart)
        /// A recognized format without a renderer.
        case unsupported(mediaType: String?)
        /// A known content kind whose payload cannot currently be decoded. During
        /// streaming this may be temporary; encoded payloads never become prose.
        case unavailable(mediaType: String?)
    }
}

public enum OperationName: String, Sendable, Equatable {
    case operationRequest     = "OperationRequest"
    case userInputRequest     = "UserInputRequest"
    case challengeRequestPort = "ChallengeRequestPort"
    case otpRequest           = "OtpRequest"
    case paymentRequest       = "PaymentRequest"
}

public enum Operation: Sendable, Equatable, Hashable {
    
    public struct Info: Sendable, Equatable, Hashable {
        public let operation: String
        public let description: String
    }
    
    case operationRequest([Info])
    case userInputRequest(message: String)
    case challengeRequestPort(message: String)
    case otpRequest(challengeCode: String, expirationDate: String /* FIXME: this should be a date property */)
    case paymentRequest(methods: [String])
    
    
    public enum Response: Sendable, Equatable, Hashable {
        case operationRequest(OperationResponse)
        case userInputRequest(UserResponse)
        case challengeRequestPort(ChallengeResponse)
        case otpRequest(OtpResponse)
        case paymentRequest(PaymentResponse)
        
        public static func operationRequest(info: Info) -> Self {
            .operationRequest(.init(selectedOperation: info.operation))
        }
        
        public static func userInputRequest(inputMessage: String) -> Self {
            .userInputRequest(.init(inputMessage: inputMessage))
        }
        
        public static func challengeRequestPort(userInput: String) -> Self {
            .challengeRequestPort(.init(userInput: userInput))
        }
        
        public static func otpRequest(challengeCode: String, otp: String) -> Self {
            .otpRequest(.init(challengeCode: challengeCode, otp: otp))
        }
        
        public static func paymentRequest(method: String) -> Self {
            .paymentRequest(.init(method: method))
        }
    }
}

/// Maps API parts to view-independent content. It performs no networking and does
/// not depend on UIKit, SwiftUI or WebKit; each host chooses its own components.
public enum ChatContentMapper {
    public static func items(for content: ChatMessageContent?) -> [ChatContentItem] {
        items(for: content, previousParts: [], previousItems: [])
    }

    // Reuse unchanged parts when a later text delta arrives. Decoding a large
    // image again for every following token would waste CPU and allocation work.
    static func items(for content: ChatMessageContent?, previousParts: [ChatMessagePart], previousItems: [ChatContentItem]) -> [ChatContentItem] {
        (content?.parts ?? []).enumerated().map { index, part in
            if previousParts.indices.contains(index), previousItems.indices.contains(index), previousParts[index] == part {
                return previousItems[index]
            }
            
            let parsed = classify(part)
            
            return ChatContentItem(id: index, content: parsed.content, caption: parsed.caption)
        }
    }

    private static func classify(_ part: ChatMessagePart) -> (content: ChatContentItem.Content, caption: String?) {
        let type = part.mediaType
        let mediaType = type?.rawValue ?? part.normalizedContentType
        let caption = nonempty(part.name)
        let unavailable = ChatContentItem.Content.unavailable(mediaType: mediaType)
        
        guard let value = part.value else {
            return (unavailable, caption)
        }

        func decode<T: Decodable>(_ type: T.Type) -> T? {
            try? APIJSON.decoder().decode(type, from: Data(value.utf8))
        }

        switch type {
        case .imageReference:
            guard let image = decode(ImageReference.self),
                  let uri = image.uri ?? image.url else { return (unavailable, caption) }
            return (imageContent(uri, declaredType: nil), nonempty(image.caption) ?? nonempty(image.alt) ?? caption)

        case .multipleChoice:
            guard let fields = decode([String: JSONValue].self) else { return (unavailable, caption) }
            let options = fields["options"]?.arrayValue?.compactMap(payloadString) ?? []
            return (.multipleChoice(.init(options: options)), caption)

        case .callout:
            guard let fields = decode([String: JSONValue].self), let text = payloadString(fields["text"]) else {
                return (unavailable, caption)
            }
            let severity = payloadString(fields["severity"]).flatMap(Callout.Severity.init(rawValue:)) ?? .info
            return (.callout(.init(severity: severity, title: payloadString(fields["title"]), text: text)), caption)

        case .confirmation:
            guard let fields = decode([String: JSONValue].self) else { return (unavailable, caption) }
            let confirmation = Confirmation(
                prompt: payloadString(fields["prompt"]),
                confirmText: payloadString(fields["confirmText"]) ?? "Yes",
                cancelText: payloadString(fields["cancelText"]) ?? "No")
            return (.confirmation(confirmation), caption)

        case .clientFunction:
            guard let name = part.name, nonempty(name) != nil else { return (unavailable, caption) }
            
            if name == ClientFunction.showWeatherName {
                guard let report = decode(WeatherReport.self), nonempty(report.city) != nil else {
                    return (unavailable, caption)
                }
                return (.clientFunction(.showWeather(report)), caption)
            }
            
            guard let arguments = decode(JSONValue.self) else { return (unavailable, caption) }
            
            return (.clientFunction(.custom(name: name, arguments: arguments)), caption)

        case .file:
            guard let file = decode(FileReference.self), nonempty(file.fileName) != nil, file.length >= 0 else {
                return (unavailable, caption)
            }
            return (.file(file), caption)

        case .stripePayment:
            guard let payment = decode(StripePayment.self), nonempty(payment.caseId) != nil else {
                return (unavailable, caption)
            }
            return (.stripePayment(payment), caption)

        case .vivaPayment:
            guard let payment = decode(VivaPayment.self), nonempty(payment.caseId) != nil else {
                return (unavailable, caption)
            }
            return (.vivaPayment(payment), caption)

        case .functionCallRequest:
            guard let name = part.name, nonempty(name) != nil,
                  let requestId = part.requestId, nonempty(requestId) != nil,
                  let fields = decode([String: JSONValue].self) else { return (unavailable, caption) }
            guard let knownName = OperationName(rawValue: name) else { return (.custom(part), caption) }
            guard let operation = operation(knownName, fields: fields) else { return (unavailable, caption) }
            
            return (.operation(requestId: requestId, operation), caption)

        default:
            if mediaType?.hasPrefix("image/") == true {
                return (imageContent(value, declaredType: mediaType), caption)
            }
            if type == nil, let mediaType, mediaType != "text" {
                return (.custom(part), caption)
            }
            guard let format = TextFormat(type, name: mediaType) else {
                return (.unsupported(mediaType: mediaType), caption)
            }
            switch PartValue(value) {
            case .literal(let text): return (format.content(text), caption)
            case .dataURI(let uri):  return (uri.content, caption)
            case nil:                return (unavailable, caption)
            }
        }
    }

    private static func operation(_ name: OperationName, fields: [String: JSONValue]) -> Operation? {
        // History can contain the payload directly, under data, or under data.value.
        let payload: [String: JSONValue]
        if let data = fields[field: "data"] {
            guard let object = data.objectValue else { return nil }
            if let value = object[field: "value"] {
                guard let nested = value.objectValue else { return nil }
                payload = nested
            } else {
                payload = object
            }
        } else {
            payload = fields
        }

        switch name {
        case .operationRequest:
            guard let choices = payload[field: "supportedOperations"]?.arrayValue else { return nil }
            var options: [Operation.Info] = []
            for choice in choices {
                guard let fields = choice.objectValue,
                      let code = payloadString(fields[field: "operation"]),
                      let label = payloadString(fields[field: "operationDescription"]) else { return nil }
                options.append(.init(operation: code, description: label))
            }
            return .operationRequest(options)

        case .userInputRequest:
            guard let message = payloadString(payload[field: "message"]) else { return nil }
            return .userInputRequest(message: message)

        case .challengeRequestPort:
            guard let message = payloadString(payload[field: "message"]) else { return nil }
            return .challengeRequestPort(message: message)

        case .otpRequest:
            guard let code = payloadString(payload[field: "challengeCode"]),
                  let expiration = payloadString(payload[field: "expirationDate"]) else { return nil }
            return .otpRequest(challengeCode: code, expirationDate: expiration)

        case .paymentRequest:
            guard let choices = payload[field: "methods"]?.arrayValue else { return nil }
            let methods = choices.compactMap(payloadString)
            guard methods.count == choices.count else { return nil }
            return .paymentRequest(methods: methods)
        }
    }

    private static func payloadString(_ value: JSONValue?) -> String? {
        guard
            let text = value?.stringValue,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        
        return text
    }

    private static func imageContent(_ value: String, declaredType: String?) -> ChatContentItem.Content {
        switch PartValue(value) {
        case .literal(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
                  ["https", "http"].contains(scheme), let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil else { return .unavailable(mediaType: declaredType) }
            return .imageURL(url)
        case .dataURI(let uri):
            guard uri.mediaType.hasPrefix("image/") else { return .unavailable(mediaType: declaredType) }
            return .imageData(uri.data, mediaType: uri.mediaType)
        case nil:
            return .unavailable(mediaType: declaredType)
        }
    }

    private static func nonempty(_ value: String?) -> String? {
        guard
            let text = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }
        
        return text
    }

    private struct ImageReference: APIModel {
        let uri: String?
        let url: String?
        let caption: String?
        let alt: String?
    }
}

private extension Dictionary where Key == String, Value == JSONValue {
    /// Workflow requests use both camelCase and PascalCase field names.
    subscript(field key: String) -> JSONValue? {
        self[key] ?? self[key.prefix(1).uppercased() + key.dropFirst()]
    }
}

/// Applies the same text rendering rules to message parts and embedded data URIs.
private enum TextFormat {
    case plain, markdown, html
    case unsupported(String)

    init?(_ type: ChatMessagePart.MediaType?, name: String?) {
        switch type {
        case .plainText: self = .plain
        case .markdown: self = .markdown
        case .html: self = .html
        default:
            guard let name else { self = .plain; return }
            if name == "text" { self = .markdown }
            else if name.hasPrefix("text/") { self = .unsupported(name) }
            else { return nil }
        }
    }

    func content(_ text: String) -> ChatContentItem.Content {
        switch self {
        case .plain: .text(text)
        case .markdown: .markdown(text)
        case .html: .html(text)
        case .unsupported(let type): .unsupported(mediaType: type)
        }
    }
}

/// Preserve literal prose verbatim. Only a whole data URI is decoded, and a
/// malformed URI stays unavailable while subsequent stream updates arrive.
private enum PartValue {
    case literal(String)
    case dataURI(DataURI)

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = "data:"
        guard trimmed.prefix(scheme.count).lowercased() == scheme else {
            self = .literal(raw)
            return
        }
        guard let uri = DataURI(trimmed.dropFirst(scheme.count)) else { return nil }
        self = .dataURI(uri)
    }
}

/// Data URI decoding is independent of the UI and of the part's declared type.
/// `data:text/html;base64,...` is HTML, not an image. `image/*` is image content.
/// Percent-encoded payloads are decoded as bytes, so non-text images also work.
private struct DataURI {
    let mediaType: String
    let data: Data
    private let charset: String?
    private static let maximumDecodedBytes = 8 * 1024 * 1024
    private static let maximumEncodedBytes = 4 * maximumDecodedBytes

    init?(_ body: Substring) {
        guard let comma = body.firstIndex(of: ",") else { return nil }

        let header = body[..<comma]
            .split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        
        let declared = (header.first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        
        mediaType = declared.isEmpty ? ChatMessagePart.MediaType.plainText.rawValue : declared
        
        let parameters = header
            .dropFirst()
            .map { $0
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            }
        
        let charsetPrefix = "charset="
        charset = parameters
            .first { $0.hasPrefix(charsetPrefix) }
            .map { String($0.dropFirst(charsetPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        
        let payload = body[body.index(after: comma)...]
        
        // Bound allocation before percent/base64 decoding as well as afterwards.
        guard payload.utf8.count <= Self.maximumEncodedBytes,
              let bytes = Self.percentDecodedBytes(payload)
        else { return nil }
        
        if parameters.contains("base64") {
            // Do not use ignoreUnknownCharacters: it can silently turn truncated
            // or malformed data into unrelated bytes. Only transport whitespace
            // is removable. '+' stays '+', unlike form-url-encoded decoding.
            let transportWhitespace = " \t\r\n".utf8
            let base64 = bytes.filter { !transportWhitespace.contains($0) }
            guard let decoded = Data(base64Encoded: Data(base64)), decoded.count <= Self.maximumDecodedBytes else { return nil }
            data = decoded
        } else {
            guard bytes.count <= Self.maximumDecodedBytes else { return nil }
            data = bytes
        }
    }

    var content: ChatContentItem.Content {
        if mediaType.hasPrefix("image/") {
            return .imageData(data, mediaType: mediaType)
        }
        switch TextFormat(.init(rawValue: mediaType), name: mediaType) {
        case nil, .unsupported: return .unsupported(mediaType: mediaType)
        case let format?: return text.map(format.content) ?? .unavailable(mediaType: mediaType)
        }
    }

    private var text: String? {
        let encoding: String.Encoding? = {
            switch charset {
            case nil, "utf-8", "utf8"   : .utf8
            case "us-ascii", "ascii"    : .ascii
            case "iso-8859-1", "latin1" : .isoLatin1
            case "windows-1252"         : .windowsCP1252
            default: nil
            }
        }()
        
        return encoding.flatMap { String(data: data, encoding: $0) }
    }

    private static func percentDecodedBytes(_ value: Substring) -> Data? {
        var result = Data()
        var iterator = value.utf8.makeIterator()
        while let byte = iterator.next() {
            if byte == UInt8(ascii: "%") {
                guard
                    let first  = iterator.next(),
                    let second = iterator.next(),
                    let high   = hexDigitValue(first),
                    let low    = hexDigitValue(second)
                else { return nil }
                
                result.append((high << 4) | low)
            } else { result.append(byte) }
        }
        return result
    }

    private static func hexDigitValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 0xA
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 0xA
        default: nil
        }
    }
}
