import AgentsClient
import AgentsModels

/// The session only needs the decoding contract and composer behavior.
/// Keep SwiftUI builders and their captures in the view hierarchy.
struct OperationContract: Equatable, Sendable {
    let disablesComposer: Bool
    let canDecode: @MainActor @Sendable (ChatMessagePart, ContentPayloadCache) -> Bool

    private let type: ObjectIdentifier

    init<Request, Response>(
        _ operation: AgentOperation<Request, Response>,
        composer: AgentOperation<Request, Response>.Composer
    ) {
        type = ObjectIdentifier(AgentOperation<Request, Response>.self)
        disablesComposer = composer == .disabled
        canDecode = { part, cache in
            cache.decode(operation, from: part, delivery: .complete) != nil
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.type == rhs.type && lhs.disablesComposer == rhs.disablesComposer
    }
}
