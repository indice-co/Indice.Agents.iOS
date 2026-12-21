import Foundation
import Testing
import AgentsModels
import AgentsClient
@testable import AgentsUI

enum Prompt {
    static let id = "call-1:checkpoint-2"
    static let operation = part("OperationRequest", #"{"supportedOperations":[{"operation":"PICKUP","operationDescription":"Service pickup"}]}"#)
    static let payment = part("PaymentRequest", #"{"methods":["Card","Cash"]}"#)
    static let otp = part("OtpRequest", #"{"challengeCode":"CH","expirationDate":"2020-01-01T00:00:00Z"}"#, id: "otp:checkpoint-3")
    static let input = part("UserInputRequest", #"{"message":"Case number?"}"#)
    static let challenge = part("ChallengeRequestPort", #"{"message":"Owner?"}"#)
    static let future = part("SignatureRequest", "{}", id: "sig:checkpoint-4")

    static func part(_ name: String, _ value: String, id: String = id) -> ChatMessagePart {
        .init(value: value, contentType: .functionCallRequest, requestId: id, name: name)
    }

    static func assistant(_ parts: ChatMessagePart..., id: String = "row") -> DexChatMessage {
        .init(messageId: id, role: .assistant, content: .init(parts: parts))
    }

    static func user(_ text: String) -> DexChatMessage {
        .init(messageId: UUID().uuidString, role: .user, content: .init(parts: [.plainText(text)]))
    }
}

struct PendingOperationTests {
    typealias Message = ChatSessionService.Message

    @Test func onlyLastRequestOfLatestCompletedAssistantControlsTheComposer() throws {
        let custom = ChatMessagePart(value: "raw", contentType: "application/vnd.example.future")
        let initial = Message(value: Prompt.assistant(Prompt.payment, custom, Prompt.otp, custom))
        let trailingUser = Message(value: Prompt.user("Code sent"))
        let partial = Message(value: Prompt.assistant(Prompt.input), delivery: .streaming)
        let active = try #require(PendingOperation.latest(in: [initial, trailingUser, partial]))
        #expect(active.messageID == initial.id)
        #expect(active.itemID == 2)
        #expect(active.isOTP)
        #expect(active.requestId == Prompt.otp.requestId)
        #expect(PendingOperation.latest(in: [partial]) == nil)
        let completed = Message(value: Prompt.assistant(.plainText("Done")))
        #expect(PendingOperation.latest(in: [initial, completed]) == nil)
    }

    @Test func customAndIncompleteRequestsSupersedeEarlierKnownRequests() throws {
        let row = Message(value: Prompt.assistant(Prompt.payment, Prompt.future))
        let future = try #require(PendingOperation.latest(in: [row]))
        #expect(future.kind == .unknown(Prompt.future))
        #expect(try future.request(for: "Hello", agentName: "agent") == ChatRequest(text: "Hello", agentName: "agent"))
        let invalid = Message(value: Prompt.assistant(Prompt.payment, Prompt.part("PaymentRequest", "{}")))
        let incomplete = try #require(PendingOperation.latest(in: [invalid]))
        #expect(incomplete.kind == .unavailable)
        #expect(throws: PendingOperation.ReplyError.self) { try incomplete.request(for: "Card", agentName: nil) }
    }

    @Test func typedRepliesKeepDisplayAndStructuredValuesSeparate() throws {
        let cases: [(ChatMessagePart, String, String, [String: String])] = [
            (Prompt.operation, "service PICKUP", "service PICKUP", ["selectedOperation": "PICKUP"]),
            (Prompt.operation, "pickup", "pickup", ["selectedOperation": "PICKUP"]),
            (Prompt.operation, "pick", "pick", ["selectedOperation": "pick"]),
            (Prompt.payment, "another method", "another method", ["method": "another method"]),
            (Prompt.input, "001", "001", ["inputMessage": "001"]),
            (Prompt.challenge, "Me", "Me", ["userInput": "Me"]),
            (Prompt.otp, "001234", "Code sent", ["challengeCode": "CH", "otp": "001234"])
        ]
        for (part, text, label, expected) in cases {
            let item = Message(value: Prompt.assistant(part))
            let pending = try #require(PendingOperation.latest(in: [item]))
            let request = try pending.request(for: text, agentName: "agent")
            let parts = try #require(request.parts)
            #expect(request.agentName == "agent")
            #expect(request.text == nil)
            #expect(parts.map(\.requestId) == [part.requestId, part.requestId])
            #expect(parts.map(\.mediaType) == [.plainText, .functionCallResponse])
            #expect(parts.first?.value == label)
            let json = try #require(parts.last?.value)
            #expect(try APIJSON.decoder().decode([String: String].self, from: Data(json.utf8)) == expected)
        }
    }

    @Test func emptyAndAmbiguousListsNeverGuessAnAnswer() throws {
        let part = Prompt.part("OperationRequest", #"""
        {"supportedOperations":[
            {"operation":"A","operationDescription":"Service"},
            {"operation":"B","operationDescription":"Service"},
            {"operation":"C","operationDescription":"A"}
        ]}
        """#)
        let active = try #require(PendingOperation.latest(in: [Message(value: Prompt.assistant(part))]))
        for ambiguous in ["Service", "a"] {
            #expect(throws: PendingOperation.ReplyError.ambiguousChoice) {
                try active.request(for: ambiguous, agentName: nil)
            }
        }
        let typed = try active.request(for: "b", agentName: nil)
        let inline = try active.inlineRequest(.operationRequest(.init(selectedOperation: "B")), agentName: nil)
        #expect(inline.parts?.last == typed.parts?.last)
        #expect(inline.parts?.first?.value == "Service")
        #expect(throws: PendingOperation.ReplyError.invalidRequest) {
            try active.inlineRequest(.paymentRequest(method: "Service"), agentName: nil)
        }
        let empty = Prompt.part("PaymentRequest", #"{"methods":[]}"#)
        let payment = try #require(PendingOperation.latest(in: [Message(value: Prompt.assistant(empty))]))
        #expect(try payment.request(for: "Cash", agentName: nil).parts?.last?.value == #"{"method":"Cash"}"#)
        #expect(throws: PendingOperation.ReplyError.invalidRequest) {
            try payment.inlineRequest(.paymentRequest(method: "Cash"), agentName: nil)
        }
    }
}
