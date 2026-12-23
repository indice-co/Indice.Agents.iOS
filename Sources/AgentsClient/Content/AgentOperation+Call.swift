import Foundation
import AgentsModels

public extension AgentOperation {
    /// A decoded request and its opaque workflow correlation ID.
    struct Call: Sendable {
        public let requestID: String
        public let request: Request

        /// Builds a multipart turn without sending it. The chat shows `displayText`
        /// and the workflow receives the encoded answer. Keep secrets out of the label.
        /// Throws for invalid text, an oversized answer or an encoding failure.
        public func response(
            _ answer: Response,
            displayText: String,
            agentName: String? = nil
        ) throws -> ChatRequest {
            guard
                !displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                displayText.utf16.count <= 2_000
            else { throw AgentsError.invalidRequest("An operation reply needs a valid display label.") }

            let turn = try ChatRequest.operationResponse(
                payload: answer,
                requestID: requestID,
                displayText: displayText,
                agentName: agentName
            )

            // The server limits non-text part values in UTF-16 code units.
            guard let json = turn.parts?.last?.value, json.utf16.count <= 2 * 1024 * 1024 else {
                throw AgentsError.invalidRequest("The operation response is too large.")
            }
            return turn
        }
    }

    /// Decodes a matching custom function-call request. Built-in names are reserved.
    /// A request can be at the root, under data or under data.value. Envelope keys
    /// also accept PascalCase. The payload's keys are decoded by the request model.
    /// Throws for a mismatched part, invalid request ID or malformed payload.
    func decode(_ part: ChatMessagePart) throws -> Call {
        guard
            part.mediaType == .functionCallRequest,
            part.name == rawValue,
            !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            OperationName(rawValue: rawValue) == nil,
            let requestID = part.requestId,
            !requestID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            requestID.utf16.count <= 250,
            let value = part.value
        else { throw AgentsError.invalidRequest("Expected a matching custom workflow request with an ID.") }

        let payload = try APIJSON.decoder().decode(OperationPayload<Request>.self, from: Data(value.utf8))
        return Call(requestID: requestID, request: payload.request)
    }
}

private struct OperationPayload<Request: Decodable>: Decodable {
    private enum Key: String, CodingKey {
        case data
        case legacyData = "Data"
        case value
        case legacyValue = "Value"
    }

    let request: Request

    init(from decoder: any Decoder) throws {
        let root = try decoder.container(keyedBy: Key.self)
        let data = root.contains(.data) ? Key.data : .legacyData
        guard root.contains(data) else {
            request = try decoder.singleValueContainer().decode(Request.self)
            return
        }

        let payload = try root.superDecoder(forKey: data)
        let fields = try payload.container(keyedBy: Key.self)
        let value = fields.contains(.value) ? Key.value : .legacyValue

        // A scalar "value" can be a field of the app's model. Only another
        // object denotes the additional portable-value envelope.
        if fields.contains(value), (try? fields.nestedContainer(keyedBy: Key.self, forKey: value)) != nil {
            request = try fields.decode(Request.self, forKey: value)
        } else {
            request = try payload.singleValueContainer().decode(Request.self)
        }
    }
}
