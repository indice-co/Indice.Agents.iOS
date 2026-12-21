import Foundation
import Testing
import AgentsModels
@testable import AgentsClient

struct ChatPartDecodingTests {
    private let requestId = "request-1:checkpoint-2"

    private func content(_ part: ChatMessagePart) throws -> ChatContentItem.Content {
        try #require(ChatContentMapper.items(for: .init(parts: [part])).first).content
    }

    @Test func streamedAndReloadedPartsPreserveOrderAndTypedContent() throws {
        let session = #"""
        {
            "id": "93ca6771-a22e-42d2-8ea4-b5d42eaa7687", "caseId": "C-1",
            "conversationId": "3fc564b6-e5d7-48d3-83d6-bd48072434dc", "provider": "Stripe",
            "paymentSessionSecret": "test-secret", "paymentAuthorizationStatus": "Created",
            "amount": 123.45, "currency": "EUR"
        }
        """#
        let parts: [ChatMessagePart] = [
            .plainText("Here are the details"),
            .init(value: #"{"city":"Athens","country":"Greece","condition":"Clear","icon":"sun","temperature":26.5,"feelsLike":28.1,"humidity":42,"windSpeed":8.4,"observedAt":"2026-07-01 14:30"}"#,
                  contentType: "application/vnd.indice.client-function+json", name: "showWeather"),
            .init(value: #"{"id":"18f0960a-c467-4cde-be71-0034db1033ca","fileName":"report.pdf","contentType":"application/pdf","length":4294967296,"sha256":"abc"}"#,
                  contentType: "Application/Vnd.Indice.File+Json; version=1"),
            .init(value: #"{"method":"Stripe","caseId":"C-1","publishableKey":"pk_test","paymentMethodOrder":["apple_pay","card"],"session":\#(session)}"#,
                  contentType: "application/vnd.indice.payment.stripe+json"),
            .init(value: #"{"method":"Viva","caseId":"C-2","session":null}"#,
                  contentType: "application/vnd.indice.payment.viva+json"),
            .init(value: #"{"methods":["Card"]}"#, contentType: .functionCallRequest,
                  requestId: requestId, name: "PaymentRequest")
        ]
        let raw = DexChatMessage(messageId: "message", role: .assistant, content: .init(parts: parts))
        var partial = raw
        for index in 1..<parts.count { partial.content?.parts?[index].value = "{" }
        var stream = ChatStreamAssembler()
        _ = try stream.consume(.start(.init(conversationId: UUID())))
        let initial = try APIJSON.decoder().decode(JSONValue.self, from: APIJSON.encoder().encode([partial]))
        _ = try stream.consume(.delta(.init(path: "/messages", op: .add, value: initial)))
        let first = try stream.response()
        var message = ChatSessionService.Message(value: try #require(first.messages?.first), delivery: .streaming)
        let ids = message.items.map(\.id)
        for index in 1..<parts.count {
            #expect(message.items[index].content == .unavailable(mediaType: parts[index].mediaType?.rawValue))
            let json = try #require(parts[index].value)
            let path = "/messages/0/content/parts/\(index)/value"
            _ = try stream.consume(.delta(.init(path: path, op: .append, value: .string(String(json.dropFirst())))))
            let snapshot = try stream.response()
            message.value = try #require(snapshot.messages?.first)
        }
        _ = try stream.consume(.done(.init()))

        let weather = WeatherReport(city: "Athens", country: "Greece", condition: "Clear", icon: "sun",
                                    temperature: 26.5, feelsLike: 28.1, humidity: 42, windSpeed: 8.4, observedAt: "2026-07-01 14:30")
        let file = FileReference(id: try #require(UUID(uuidString: "18f0960a-c467-4cde-be71-0034db1033ca")),
                                 fileName: "report.pdf", contentType: "application/pdf", length: 4_294_967_296, sha256: "abc")
        let payment = PaymentSession(
            id: try #require(UUID(uuidString: "93ca6771-a22e-42d2-8ea4-b5d42eaa7687")), caseId: "C-1",
            conversationId: try #require(UUID(uuidString: "3fc564b6-e5d7-48d3-83d6-bd48072434dc")),
            provider: "Stripe", paymentSessionSecret: "test-secret", paymentAuthorizationStatus: .created,
            amount: Decimal(12345) / 100, currency: "EUR"
        )
        let stripe = StripePayment(method: "Stripe", caseId: "C-1", publishableKey: "pk_test",
                                   session: payment, paymentMethodOrder: ["apple_pay", "card"])
        #expect(ids == Array(parts.indices))
        #expect(message.items.map(\.id) == ids)
        #expect(message.items.map(\.content) == [
            .text("Here are the details"), .clientFunction(.showWeather(weather)), .file(file),
            .stripePayment(stripe), .vivaPayment(.init(method: "Viva", caseId: "C-2")),
            .operation(requestId: requestId, .paymentRequest(methods: ["Card"]))
        ])
        #expect(message.value == raw)
        #expect(message.text == "Here are the details")

        let saved = try APIJSON.encoder().encode(DexConversation(messages: [raw]))
        let reloaded = try APIJSON.decoder().decode(DexConversation.self, from: saved)
        let restored = ChatSessionService.Message(value: try #require(reloaded.messages?.first))
        #expect(restored.items == message.items)
        #expect(restored.value.content?.parts == parts)
        #expect(restored.text == message.text)
    }

    @Test func optionalPaymentFieldsAndSharedSession() throws {
        let stripe = ChatMessagePart(value: #"{"method":"Stripe","caseId":"C-1"}"#, contentType: .stripePayment)
        #expect(try content(stripe) == .stripePayment(.init(method: "Stripe", caseId: "C-1")))
        let viva = ChatMessagePart(value: #"""
        {"method":"Viva","caseId":"C-2","session":{
            "id":"967f76c3-c249-49a0-b36f-6dd64e517ba6","caseId":"C-2",
            "conversationId":"3fc564b6-e5d7-48d3-83d6-bd48072434dc","provider":"Viva",
            "paymentAuthorizationStatus":"Succeeded","amount":42,"currency":"EUR"
        }}
        """#, contentType: .vivaPayment)
        guard case .vivaPayment(let value) = try content(viva) else {
            Issue.record("Missing Viva payment")
            return
        }
        let session = try #require(value.session)
        #expect(session.paymentAuthorizationStatus == .succeeded)
        #expect(session.paymentSessionSecret == nil)
        #expect(session.amount == 42)
    }

    @Test func unknownClientFunctionsKeepTheirJSONArguments() throws {
        let part = ChatMessagePart(value: #"{"data":[true,null,0.125]}"#, contentType: .clientFunction, name: "showChart")
        let arguments = JSONValue.object(["data": .array([.bool(true), .null, .number(0.125)])])
        #expect(try content(part) == .clientFunction(.custom(name: "showChart", arguments: arguments)))
        let weather = ChatMessagePart(value: #"{"city":"Athens","temperature":0}"#, contentType: .clientFunction, name: "showWeather")
        #expect(try content(weather) == .clientFunction(.showWeather(.init(city: "Athens", temperature: 0))))
    }

    @Test func invalidKnownPartsStayUnavailable() throws {
        let parts: [ChatMessagePart] = [
            .init(value: "{}", contentType: .clientFunction),
            .init(value: #"{"city":"Athens"}"#, contentType: .clientFunction, name: "showWeather"),
            .init(value: "{", contentType: .clientFunction, name: "showChart"),
            .init(value: #"{"fileName":"test"}"#, contentType: .file),
            .init(value: #"{"method":"Stripe","caseId":"C-1","session":{}}"#, contentType: .stripePayment),
            .init(value: #"{"method":"Viva"}"#, contentType: .vivaPayment)
        ]
        for part in parts {
            #expect(try content(part) == .unavailable(mediaType: part.contentType))
        }
    }

    @Test func futureMediaAndOperationsRetainTheExactPart() throws {
        let future = ChatMessagePart(value: "opaque", contentType: " Application/Vnd.Indice.Future+Json; version=2 ",
                                     requestId: "abc", name: "Future")
        let request = ChatMessagePart(value: #"{"data":{"field":true}}"#,
                                      contentType: "Application/Vnd.Indice.Function-Call.Request+Json; version=1",
                                      requestId: requestId, name: "SignatureRequest")
        var incomplete = request
        incomplete.value = #"{"data":"#
        var message = ChatSessionService.Message(
            value: .init(messageId: nil, content: .init(parts: [future, incomplete])), delivery: .streaming
        )
        let id = message.items[1].id
        #expect(message.items[0].content == .custom(future))
        #expect(message.items[1].content == .unavailable(mediaType: ChatMessagePart.MediaType.functionCallRequest.rawValue))
        message.value.content?.parts?[1] = request
        #expect(message.items[1].id == id)
        #expect(message.items[1].content == .custom(request))
        #expect(message.text.isEmpty)
        let restored = try APIJSON.decoder().decode(DexChatMessage.self, from: APIJSON.encoder().encode(message.value))
        #expect(ChatSessionService.Message(value: restored).items == message.items)
    }

    @Test func operationPayloadsAcceptBothCasingsAndKeepThePartRequestId() throws {
        let cases: [(String, String, AgentsClient::Operation)] = [
            ("OperationRequest", #"{"Data":{"SupportedOperations":[{"Operation":"P","OperationDescription":"Pickup"}]}}"#,
             .operationRequest([.init(operation: "P", description: "Pickup")])),
            ("UserInputRequest", #"{"data":{"message":"Reference?"}}"#, .userInputRequest(message: "Reference?")),
            ("ChallengeRequestPort", #"{"Message":"Owner?"}"#, .challengeRequestPort(message: "Owner?")),
            ("PaymentRequest", #"{"data":{"value":{"methods":[]}}}"#, .paymentRequest(methods: []))
        ]
        for (name, value, expected) in cases {
            let part = ChatMessagePart(value: value, contentType: .functionCallRequest, requestId: requestId, name: name)
            #expect(try content(part) == .operation(requestId: requestId, expected))
        }
        for value in [
            #"{"RequestId":"other","Data":{"ChallengeCode":"C","ExpirationDate":"2026-07-01T12:00:00Z"}}"#,
            #"{"ChallengeCode":"C","ExpirationDate":"2026-07-01T12:00:00Z"}"#,
            #"{"data":{"value":{"challengeCode":"C","expirationDate":"2026-07-01T12:00:00Z"}}}"#
        ] {
            let part = ChatMessagePart(value: value, contentType: .functionCallRequest, requestId: requestId, name: "OtpRequest")
            #expect(try content(part) == .operation(requestId: requestId, .otpRequest(challengeCode: "C", expirationDate: "2026-07-01T12:00:00Z")))
        }
    }

    @Test func invalidRequestsNeverBecomeCustomOrEmptyOperations() throws {
        let cases: [(String?, String?, String)] = [
            (nil, requestId, "{}"), (" ", requestId, "{}"), ("Future", nil, "{}"),
            ("Future", "  ", "{}"), ("Future", requestId, "[]"), ("Future", requestId, "null"),
            ("OtpRequest", requestId, #"{"challengeCode":"C"}"#),
            ("PaymentRequest", requestId, #"{"methods":["Cash",42]}"#),
            ("OperationRequest", requestId, #"{"supportedOperations":[{}]}"#),
            ("UserInputRequest", requestId, #"{"data":{"value":null}}"#),
            ("ChallengeRequestPort", requestId, "{}")
        ]
        for (name, id, value) in cases {
            let part = ChatMessagePart(value: value, contentType: .functionCallRequest, requestId: id, name: name)
            #expect(try content(part) == .unavailable(mediaType: part.contentType))
        }
    }
}
