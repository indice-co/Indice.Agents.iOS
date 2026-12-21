import Foundation
import AgentsClient
import AgentsModels

/// The row and item identify an inline control. The opaque request ID also
/// identifies the same question after a reload replaces the local row IDs.
struct PendingOperation: Equatable {
    typealias Operation = AgentsClient::Operation

    enum Kind: Equatable {
        case known(Operation)
        case unknown(ChatMessagePart)
        case unavailable

        var isOTP: Bool {
            if case .known(.otpRequest) = self { return true }
            return false
        }
    }

    let messageID: UUID
    let itemID: Int
    let requestId: String?
    let kind: Kind

    static func latest(in messages: [ChatSessionService.Message]) -> Self? {
        guard let message = messages.last(where: { $0.delivery == .complete && $0.value.role == .assistant }),
              let parts = message.value.content?.parts,
              let index = parts.lastIndex(where: { $0.mediaType == .functionCallRequest }) else { return nil }

        // Never skip an incomplete request and accidentally answer an earlier one.
        let kind: Kind = switch message.items[index].content {
        case .operation(_, let operation): .known(operation)
        case .custom(let part): .unknown(part)
        default: .unavailable
        }
        return Self(messageID: message.id, itemID: index, requestId: parts[index].requestId, kind: kind)
    }

    var isOTP: Bool { kind.isOTP }

    var prompt: String {
        switch kind {
        case .known(.userInputRequest(let message)), .known(.challengeRequestPort(let message)): message
        case .known(.otpRequest): String(.screen(.session(.otpPrompt)))
        case .known(.operationRequest): String(.screen(.session(.operationPrompt)))
        case .known(.paymentRequest): String(.screen(.session(.paymentPrompt)))
        case .unknown(let part): part.name ?? ""
        case .unavailable: String(.screen(.session(.requestUnavailable)))
        }
    }

    enum ReplyError: Error { case ambiguousChoice, invalidRequest }

    func request(for text: String, agentName: String?) throws -> ChatRequest {
        let response: Operation.Response
        switch kind {
        case .known(.operationRequest(let options)):
            let matches = options.filter {
                $0.operation.caseInsensitiveCompare(text) == .orderedSame ||
                $0.description.caseInsensitiveCompare(text) == .orderedSame
            }
            let codes = Set(matches.map(\.operation))
            guard codes.count <= 1 else { throw ReplyError.ambiguousChoice }
            response = .operationRequest(.init(selectedOperation: codes.first ?? text))
        case .known(.paymentRequest):
            response = .paymentRequest(method: text)
        case .known(.userInputRequest):
            response = .userInputRequest(inputMessage: text)
        case .known(.challengeRequestPort):
            response = .challengeRequestPort(userInput: text)
        case .known(.otpRequest(let challengeCode, _)):
            response = .otpRequest(challengeCode: challengeCode, otp: text)
        case .unknown:
            return ChatRequest(text: text, agentName: agentName)
        case .unavailable:
            throw ReplyError.invalidRequest
        }
        return try request(response, displayText: text, agentName: agentName)
    }

    func inlineRequest(_ answer: Operation.Response, agentName: String?) throws -> ChatRequest {
        let label: String
        switch (kind, answer) {
        case (.known(.operationRequest(let options)), .operationRequest(let selection)):
            guard let option = options.first(where: { $0.operation == selection.selectedOperation }) else {
                throw ReplyError.invalidRequest
            }
            label = option.description
        case (.known(.paymentRequest(let methods)), .paymentRequest(let selection)) where methods.contains(selection.method):
            label = selection.method
        default:
            throw ReplyError.invalidRequest
        }
        return try request(answer, displayText: label, agentName: agentName)
    }

    private func request(_ response: Operation.Response, displayText: String, agentName: String?) throws -> ChatRequest {
        guard let requestId else { throw ReplyError.invalidRequest }
        return try .operationResponse(
            response, requestId: requestId,
            displayText: isOTP ? String(.screen(.session(.codeSent))) : displayText,
            agentName: agentName
        )
    }
}

/// Owned by the screen. Ordinary edits preserve the original question even if
/// the stream finishes while the user is still typing.
struct SessionDraft {
    struct Context: Equatable {
        let sessionID: UUID
        let requestId: String?
        let kind: PendingOperation.Kind?

        var isOTP: Bool { kind?.isOTP == true }
    }

    private(set) var text = ""
    private(set) var origin: Context?
    private(set) var revision = UUID()

    mutating func edit(_ text: String, in context: Context) {
        if text.isEmpty {
            origin = nil
        } else if origin == nil {
            origin = context
        }
        self.text = text
        revision = UUID()
    }
}
