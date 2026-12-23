import Foundation
import AgentsClient
import AgentsModels

/// The row and item identify an inline control. The opaque request ID also
/// identifies the same question after a reload replaces the local row IDs.
struct PendingOperation: Equatable {
    typealias Operation = AgentsClient::Operation

    enum Kind: Equatable {
        case known(Operation)
        case custom(ChatMessagePart, OperationContract.Signature)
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

    var customMode: OperationContract.Mode? {
        guard case .custom(_, let signature) = kind else { return nil }
        return signature.mode
    }

    var disablesComposer: Bool { customMode == .disabled }

    var prompt: String {
        switch kind {
        case .known(.userInputRequest(let message)), .known(.challengeRequestPort(let message)): message
        case .known(.otpRequest): String(.screen(.session(.otpPrompt)))
        case .known(.operationRequest): String(.screen(.session(.operationPrompt)))
        case .known(.paymentRequest): String(.screen(.session(.paymentPrompt)))
        case .unknown(let part): part.name ?? ""
        case .custom(_, let signature):
            String(.screen(.session(signature.mode == .response ? .customResponse : .customOperation)))
        case .unavailable: String(.screen(.session(.requestUnavailable)))
        }
    }

    enum ReplyError: Error { case ambiguousChoice, invalidRequest }

    struct Choice: Hashable {
        let label: String
        let code: String?

        func matches(_ text: String) -> Bool {
            label.caseInsensitiveCompare(text) == .orderedSame
            || code?.caseInsensitiveCompare(text) == .orderedSame
        }

        func contains(_ query: String) -> Bool {
            label.localizedCaseInsensitiveContains(query)
            || code?.localizedCaseInsensitiveContains(query) == true
        }
    }

    var choices: [Choice] {
        switch kind {
        case .known(.operationRequest(let options)):
            options.map { Choice(label: $0.description, code: $0.operation) }
        case .known(.paymentRequest(let methods)):
            methods.map { Choice(label: $0, code: nil) }
        default: []
        }
    }

    func isUnmatched(_ text: String) -> Bool {
        switch kind {
        case .unknown: true
        case .custom: customMode == .ordinaryMessages
        case .known(.operationRequest), .known(.paymentRequest): !choices.contains { $0.matches(text) }
        default: false
        }
    }

    func request(for text: String, agentName: String?, suggestion: Choice? = nil) throws -> ChatRequest {
        let response: Operation.Response
        switch kind {
        case .known(.operationRequest):
            let matches = choices.filter { $0.matches(text) }
            let codes = Set(matches.compactMap(\.code))
            if codes.count > 1 {
                // Only an explicit selection can disambiguate identical labels.
                guard let suggestion, suggestion.label == text, matches.contains(suggestion),
                      let code = suggestion.code else { throw ReplyError.ambiguousChoice }
                response = .operationRequest(.init(selectedOperation: code))
            } else {
                response = .operationRequest(.init(selectedOperation: codes.first ?? text))
            }
        case .known(.paymentRequest):
            response = .paymentRequest(method: text)
        case .known(.userInputRequest):
            response = .userInputRequest(inputMessage: text)
        case .known(.challengeRequestPort):
            response = .challengeRequestPort(userInput: text)
        case .known(.otpRequest(let challengeCode, _)):
            response = .otpRequest(challengeCode: challengeCode, otp: text)
        case .custom where customMode != .ordinaryMessages:
            throw ReplyError.invalidRequest
        case .unknown, .custom:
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

        var requiresConfirmationWhenRequestEnds: Bool {
            if case .custom(_, let signature) = kind { return signature.mode == .response }
            return isOTP
        }
    }

    private(set) var text = ""
    private(set) var origin: Context?
    private(set) var revision = UUID()
    private var selection: (choice: PendingOperation.Choice, context: Context)?

    func suggestion(in context: Context) -> PendingOperation.Choice? {
        guard selection?.context == context else { return nil }
        return selection?.choice
    }

    mutating func edit(_ text: String, in context: Context) {
        selection = nil
        if text.isEmpty {
            origin = nil
        } else if origin == nil {
            origin = context
        }
        self.text = text
        revision = UUID()
    }

    mutating func fill(_ choice: PendingOperation.Choice, in context: Context) {
        edit(choice.label, in: context)
        selection = (choice, context)
    }
}
