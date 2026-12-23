import AgentsClient
import AgentsModels
#if DEBUG
import OSLog
#endif

/// One entry per mounted part or pending operation. The session can validate
/// an operation offscreen and share its decoded request with the renderer.
@MainActor
final class ContentPayloadCache {
    private var part: ChatMessagePart?
    private var payloadType: ObjectIdentifier?
    private var value: (any Sendable)?

    #if DEBUG
    private var pendingFailure: String?
    #endif

    func decode<Payload: Decodable & Sendable>(
        _ type: Payload.Type,
        from input: ContentInput,
        delivery: ChatSessionService.Message.Delivery
    ) -> Payload? {
        cached(type, part: input.part, key: input.key, delivery: delivery) {
            try input.decode(type)
        }
    }

    func decode<Request, Response>(
        _ operation: AgentOperation<Request, Response>,
        from part: ChatMessagePart,
        delivery: ChatSessionService.Message.Delivery
    ) -> AgentOperation<Request, Response>.Call? {
        cached(
            AgentOperation<Request, Response>.Call.self,
            part: part,
            key: .operation(operation.rawValue),
            delivery: delivery
        ) {
            try operation.decode(part)
        }
    }

    private func cached<Payload: Sendable>(
        _ type: Payload.Type,
        part: ChatMessagePart,
        key: @autoclosure () -> ContentKey?,
        delivery: ChatSessionService.Message.Delivery,
        decode: () throws -> Payload
    ) -> Payload? {
        if self.part != part || payloadType != ObjectIdentifier(type) {
            self.part = part
            payloadType = ObjectIdentifier(type)
            #if DEBUG
            pendingFailure = nil
            #endif

            do {
                value = try decode()
            } catch {
                value = nil
                #if DEBUG
                pendingFailure = Self.reason(for: error)
                #endif
            }
        }

        #if DEBUG
        if delivery == .complete, let pendingFailure, let key = key() {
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
