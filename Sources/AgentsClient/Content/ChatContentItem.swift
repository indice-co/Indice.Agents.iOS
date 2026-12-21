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
        /// Retained as a distinct item so a consumer can provide another renderer.
        case unsupported(mediaType: String?)
        /// A known content kind whose payload cannot currently be decoded. During
        /// streaming this may be temporary; encoded payloads never become prose.
        case unavailable(mediaType: String?)
        
        
        case operation(requestId: String, _ operation: Operation)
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
        let type = part.contentType?
            .split(separator: ";", maxSplits: 1)
            .first.map(String.init)
        
        let mediaType = nonempty(type)?.lowercased()
        let caption = nonempty(part.name)
        let unavailable = ChatContentItem.Content.unavailable(mediaType: mediaType)
        
        guard let value = part.value else {
            return (unavailable, caption)
        }

        switch PartMediaType(mediaType) {
        case .text(let format):
            switch PartValue(value) {
            case .literal(let text): return (format.content(text), caption)
            case .dataURI(let uri):  return (uri.content, caption)
            case nil:                return (unavailable, caption)
            }

        case .image:
            return (imageContent(value, declaredType: mediaType), caption)

        case .imageReference:
            guard let image = try? JSONDecoder().decode(ImageReference.self, from: Data(value.utf8)),
                  let uri = image.uri ?? image.url else { return (unavailable, caption) }
            return (imageContent(uri, declaredType: nil), nonempty(image.caption) ?? nonempty(image.alt) ?? caption)

        case .multipleChoice:
            guard let fields = jsonObject(value) else { return (unavailable, caption) }
            let options = fields["options"]?.arrayValue?.compactMap(payloadString) ?? []
            return (.multipleChoice(.init(options: options)), caption)

        case .callout:
            guard let fields = jsonObject(value), let text = payloadString(fields["text"]) else {
                return (unavailable, caption)
            }
            let severity = payloadString(fields["severity"]).flatMap(Callout.Severity.init(rawValue:)) ?? .info
            return (.callout(.init(severity: severity, title: payloadString(fields["title"]), text: text)), caption)

        case .confirmation:
            guard let fields = jsonObject(value) else { return (unavailable, caption) }
            let confirmation = Confirmation(
                prompt: payloadString(fields["prompt"]),
                confirmText: payloadString(fields["confirmText"]) ?? "Yes",
                cancelText: payloadString(fields["cancelText"]) ?? "No")
            return (.confirmation(confirmation), caption)

        case .operation:
            guard
                let type = part.name.flatMap(OperationName.init(rawValue:)),
                let requestId = part.requestId,
                let fields = jsonObject(value)
            else { return (.unavailable(mediaType: mediaType), caption) }
            
            let data = fields["data"]?.objectValue
            let payload = data?["value"]?.objectValue ?? data

            switch type {
            case .operationRequest:
                let availableOperations = payload?["supportedOperations"]?
                    .arrayValue?.compactMap { (object) -> Operation.Info? in
                        guard
                            let description = object.objectValue?["operationDescription"]?.stringValue,
                            let operation   = object.objectValue?["operation"]?.stringValue
                        else { return nil }
                                
                        return Operation.Info(operation: operation, description: description)
                    } ?? []
                
                return (.operation(requestId: requestId, .operationRequest(availableOperations)), caption)
                
            case .userInputRequest:
                let message = payload?["message"]?.stringValue ?? ""
                return (.operation(requestId: requestId, .userInputRequest(message: message)), caption)
                
            case .challengeRequestPort:
                let message = payload?["message"]?.stringValue ?? ""
                return (.operation(requestId: requestId, .challengeRequestPort(message: message)), caption)

            case .otpRequest:
                guard
                    let challengeCode  = payload?["challengeCode"]?.stringValue,
                    let expirationDate = payload?["expirationDate"]?.stringValue
                else { return (unavailable, caption) }

                return (.operation(requestId: requestId, .otpRequest(challengeCode: challengeCode, expirationDate: expirationDate)), caption)

            case .paymentRequest:
                let methods = payload?["methods"]?
                    .arrayValue?.compactMap(\.stringValue) ?? []

                return (.operation(requestId: requestId, .paymentRequest(methods: methods)), caption)
            }
        case .unknown:
            return (.unsupported(mediaType: mediaType), caption)
        }
    }

    private static func jsonObject(_ value: String) -> [String: JSONValue]? {
        try? JSONDecoder().decode([String: JSONValue].self, from: Data(value.utf8))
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
            guard case .image = PartMediaType(uri.mediaType) else { return .unavailable(mediaType: declaredType) }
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

private enum PartMediaType {
    case text(TextFormat)
    case image
    case imageReference
    case multipleChoice
    case callout
    case confirmation
    case unknown
    case operation

    init(_ name: String?) {
        switch name {
        case nil, "text/plain": self = .text(.plain)
        case "text", "text/markdown": self = .text(.markdown)
        case "text/html": self = .text(.html)
        case "application/vnd.indice.image+json": self = .imageReference
        case "application/vnd.indice.multiple-choice+json": self = .multipleChoice
        case "application/vnd.indice.callout+json": self = .callout
        case "application/vnd.indice.confirm+json": self = .confirmation
        case "application/vnd.indice.function-call.request+json": self = .operation
        case let name?:
            guard let slash = name.firstIndex(of: "/") else {
                self = .unknown
                return
            }
            switch name[..<slash] {
            case "image": self = .image
            case "text": self = .text(.unsupported(name))
            default: self = .unknown
            }
        }
    }

    enum TextFormat {
        case plain, markdown, html
        case unsupported(String)

        func content(_ text: String) -> ChatContentItem.Content {
            switch self {
            case .plain: .text(text)
            case .markdown: .markdown(text)
            case .html: .html(text)
            case .unsupported(let type): .unsupported(mediaType: type)
            }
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
        
        mediaType = declared.isEmpty ? "text/plain" : declared
        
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
        switch PartMediaType(mediaType) {
        case .text(.unsupported) : .unsupported(mediaType: mediaType)
        case .text(let format)   :
            text.map { format.content($0) }
            ?? .unavailable(mediaType: mediaType)
        case .image              : .imageData(data, mediaType: mediaType)
        default                  : .unsupported(mediaType: mediaType)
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
