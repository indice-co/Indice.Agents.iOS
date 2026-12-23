import Foundation
import Testing
import AgentsModels
import AgentsClient

private struct SignatureRequest: Decodable, Sendable {
    let documentID: Int
}

private struct SignatureResponse: Encodable, Sendable {
    let signature: String
}

private extension AgentOperation<SignatureRequest, SignatureResponse> {
    static let signDocument: Self = "SignDocument"
}

struct ChatOperationTests {
    private let operation = AgentOperation<SignatureRequest, SignatureResponse>.signDocument
    private let id = "call:checkpoint"

    @Test(arguments: [
        #"{"documentID":42}"#,
        #"{"data":{"documentID":42}}"#,
        #"{"Data":{"documentID":42}}"#,
        #"{"data":{"value":{"documentID":42}}}"#,
        #"{"Data":{"Value":{"documentID":42}},"requestId":"other"}"#
    ])
    func typedCallsPreservePartIdentityAndSendOnlyTheAnswer(json: String) throws {
        let part = ChatMessagePart(
            value: json,
            contentType: "Application/Vnd.Indice.Function-Call.Request+Json; version=1",
            requestId: id,
            name: "SignDocument"
        )
        let call = try operation.decode(part)
        #expect(call.requestID == id)
        #expect(call.request.documentID == 42)

        let turn = try call.response(.init(signature: "abc"), displayText: "Signed", agentName: "operator")
        #expect(turn.agentName == "operator")
        #expect(turn.text == nil)
        #expect(turn.parts == [
            .plainText("Signed", requestId: id),
            .init(value: #"{"signature":"abc"}"#, contentType: .functionCallResponse, requestId: id)
        ])
    }

    @Test func envelopeDecodingPreservesScalarValueFieldsAndAPIDates() throws {
        struct Payload: Decodable {
            let value: String
            let date: Date
        }
        let operation: AgentOperation<Payload, String> = "Note"
        let part = ChatMessagePart(
            value: #"{"data":{"value":"Memo","date":"1970-01-01T00:00:00.000Z"}}"#,
            contentType: .functionCallRequest,
            requestId: id,
            name: "Note"
        )
        let call = try operation.decode(part)
        #expect(call.request.value == "Memo")
        #expect(call.request.date == Date(timeIntervalSince1970: 0))
    }

    @Test func invalidPartsCannotCreateCalls() {
        let json = #"{"documentID":42}"#
        let name = operation.rawValue
        let parts: [ChatMessagePart] = [
            .init(value: json, contentType: .clientFunction, requestId: id, name: name),
            .init(value: json, contentType: .functionCallResponse, requestId: id, name: name),
            .init(value: json, contentType: .functionCallRequest, requestId: id, name: name.lowercased()),
            .init(value: json, contentType: .functionCallRequest, name: name),
            .init(value: json, contentType: .functionCallRequest, requestId: "  ", name: name),
            .init(value: json, contentType: .functionCallRequest, requestId: String(repeating: "x", count: 251), name: name),
            .init(value: #"{"data":null,"documentID":42}"#, contentType: .functionCallRequest, requestId: id, name: name),
            .init(value: #"{"data":{"value":{}}}"#, contentType: .functionCallRequest, requestId: id, name: name),
            .init(value: "{", contentType: .functionCallRequest, requestId: id, name: name)
        ]

        for part in parts {
            #expect(throws: (any Error).self) { try operation.decode(part) }
        }
    }

    @Test func customOperationsCannotClaimBuiltInNames() {
        let reserved: AgentOperation<JSONValue, String> = "OtpRequest"
        let part = ChatMessagePart(value: "{}", contentType: .functionCallRequest, requestId: id, name: reserved.rawValue)
        #expect(throws: AgentsError.self) { try reserved.decode(part) }
    }

    @Test func invalidAnswersNeverProducePartialTurns() throws {
        let operation: AgentOperation<JSONValue, Double> = "Rate"
        let part = ChatMessagePart(value: "{}", contentType: .functionCallRequest, requestId: id, name: operation.rawValue)
        let call = try operation.decode(part)
        #expect(throws: EncodingError.self) { try call.response(.nan, displayText: "Rated") }
        #expect(throws: AgentsError.self) { try call.response(1, displayText: "  ") }
        #expect(throws: AgentsError.self) {
            try call.response(1, displayText: String(repeating: "🌦", count: 1_001))
        }
    }
}
