import AgentsModels

private extension Operation.Response {
    /// The server expects the response model itself as JSON, without the enum case name.
    var answer: (text: String, payload: any APIModel) {
        switch self {
        case .operationRequest(let response): (response.selectedOperation, response)
        case .userInputRequest(let response): (response.inputMessage, response)
        case .challengeRequestPort(let response): (response.userInput, response)
        case .otpRequest(let response): (response.otp, response)
        case .paymentRequest(let response): (response.method, response)
        }
    }
}

public extension ChatMessagePart {
    static func functionCallResponse(_ response: Operation.Response, requestId: String) throws -> Self {
        try encodedJSON(response.answer.payload, type: .functionCallResponse, requestId: requestId)
    }
}

extension ChatRequest {
    /// The plain text and structured answer must refer to the same pending operation.
    public static func operationResponse(
        _ response: Operation.Response,
        requestId: String,
        agentName: String? = nil
    ) throws -> ChatRequest {
        try operationResponse(response, requestId: requestId, displayText: response.answer.text, agentName: agentName)
    }

    /// Lets the built-in UI supply a label independently of the answer sent to the workflow.
    package static func operationResponse(
        _ response: Operation.Response,
        requestId: String,
        displayText: String,
        agentName: String? = nil
    ) throws -> ChatRequest {
        try operationResponse(
            payload: response.answer.payload,
            requestID: requestId,
            displayText: displayText,
            agentName: agentName
        )
    }

    static func operationResponse(
        payload: some Encodable,
        requestID: String,
        displayText: String,
        agentName: String?
    ) throws -> ChatRequest {
        let parts: [ChatMessagePart] = try [
            .plainText(displayText, requestId: requestID),
            .encodedJSON(payload, type: .functionCallResponse, requestId: requestID)
        ]

        return ChatRequest(parts: parts, agentName: agentName)
    }
}
