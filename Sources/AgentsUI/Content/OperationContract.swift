import Foundation
import AgentsClient
import AgentsModels

/// The session only needs the decoding contract and composer behavior.
/// Keep SwiftUI builders and their captures in the view hierarchy.
struct OperationContract: Equatable, Sendable {
    enum Mode: Sendable {
        case ordinaryMessages
        case disabled
        case response
    }

    /// Drafts compare the contract without retaining any app callbacks.
    struct Signature: Equatable, Sendable {
        let type: ObjectIdentifier
        let mode: Mode
    }

    enum Reply {
        case valid(ChatRequest)
        case invalid(String)
    }

    /// Bound to one decoded request. Typing only filters the prepared choices.
    struct Composer {
        var choices: [PendingOperation.Choice] = []
        var validate: (@MainActor (String, String?) throws -> Reply)?
    }

    let signature: Signature
    let resolve: @MainActor @Sendable (ChatMessagePart, ContentPayloadCache) -> Composer?

    // A rebuilt modifier can change captured values without changing its types.
    private let callbackID: UUID?

    init<Request, Response>(
        _ operation: AgentOperation<Request, Response>,
        composer: AgentOperation<Request, Response>.Composer
    ) {
        let mode: Mode = switch composer {
        case .ordinaryMessages: .ordinaryMessages
        case .disabled: .disabled
        case .response: .response
        }
        signature = Signature(type: ObjectIdentifier(AgentOperation<Request, Response>.self), mode: mode)
        callbackID = mode == .response ? UUID() : nil

        resolve = { part, cache in
            guard let call = cache.decode(operation, from: part, delivery: .complete) else { return nil }
            guard case .response(let suggestions, let validate) = composer else { return Composer() }

            let choices = suggestions(call.request)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { PendingOperation.Choice(label: $0, code: nil) }

            return Composer(choices: choices) { text, agentName in
                switch validate(call.request, text) {
                case .valid(let response, let displayText):
                    .valid(try call.response(response, displayText: displayText, agentName: agentName))
                case .invalid(let message):
                    .invalid(message)
                }
            }
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.signature == rhs.signature && lhs.callbackID == rhs.callbackID
    }
}
