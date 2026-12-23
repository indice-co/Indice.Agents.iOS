import AgentsClient
import AgentsModels
#if DEBUG
import OSLog
#endif

/// One entry per mounted custom part. An unrelated streaming delta or a change
/// in reply eligibility can rebuild a view without invalidating its payload.
@MainActor
final class ContentPayloadCache {
    private var part: ChatMessagePart?
    private var payloadType: ObjectIdentifier?
    private var value: (any Decodable & Sendable)?

    #if DEBUG
    private var pendingFailure: String?
    #endif

    func decode<Payload: Decodable & Sendable>(
        _ type: Payload.Type,
        from input: ContentInput,
        delivery: ChatSessionService.Message.Delivery
    ) -> Payload? {
        if part != input.part || payloadType != ObjectIdentifier(type) {
            part = input.part
            payloadType = ObjectIdentifier(type)
            #if DEBUG
            pendingFailure = nil
            #endif

            do {
                value = try input.decode(type)
            } catch {
                value = nil
                #if DEBUG
                pendingFailure = Self.reason(for: error)
                #endif
            }
        }

        #if DEBUG
        if delivery == .complete, let pendingFailure, let key = input.key {
            // Identifier and coding path may originate on the server. Never
            // interpolate the payload or an arbitrary decoder's error text.
            let logger = Logger(subsystem: "Indice.Agents", category: "Content")
            logger.debug("Cannot decode \(String(describing: key), privacy: .private) as \(String(describing: type), privacy: .public). \(pendingFailure, privacy: .private)")
            self.pendingFailure = nil
        }
        #endif

        guard let value else { return nil }
        return value as? Payload
    }

    #if DEBUG
    static func reason(for error: Error) -> String {
        let category: String
        let path: [any CodingKey]

        switch error {
        case DecodingError.keyNotFound(let key, let context):
            category = "Missing key"
            path = context.codingPath + [key]
        case DecodingError.valueNotFound(_, let context):
            category = "Missing value"
            path = context.codingPath
        case DecodingError.typeMismatch(_, let context):
            category = "Type mismatch"
            path = context.codingPath
        case DecodingError.dataCorrupted(let context):
            category = "Invalid data"
            path = context.codingPath
        default:
            return "Unavailable payload"
        }

        return path.isEmpty ? category : category + " at " + path.map(\.stringValue).joined(separator: ".")
    }
    #endif
}
