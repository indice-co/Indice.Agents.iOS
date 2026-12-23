import Foundation
import AgentsClient
import AgentsModels

/// Metadata for a built-in request. Composer-only prompts have no inline actions.
public struct AgentsBuiltInOperationContext<Selection: Sendable>: Sendable {
    public let conversationID: UUID?
    public let messageID: UUID
    public let serverMessageID: String?
    public let role: DexChatRole?
    public let delivery: ChatSessionService.Message.Delivery
    public let requestID: String

    let selection: Responder?

    public var isStreaming: Bool { delivery == .streaming }

    /// An inline selection bound to this session, message, part and request.
    @MainActor
    public struct Responder {
        private let submit: @MainActor (Selection) -> Void

        init?(
            _ source: ChatSelectionResponder?,
            requestID: String,
            options: [Selection],
            response: @escaping (Selection) -> AgentsClient::Operation.Response
        ) where Selection: Equatable {
            guard let source, !options.isEmpty else { return nil }

            submit = { option in
                guard options.contains(option) else { return }
                source.response(requestId: requestID, value: response(option))
            }
        }

        /// Sends an offered choice using the SDK's display label and structured
        /// answer. Stale or unlisted choices are ignored without clearing the draft.
        public func select(_ option: Selection) {
            submit(option)
        }
    }
}

public extension AgentsBuiltInOperationContext where Selection == AgentsClient::Operation.Info {
    /// Available only while this request has selectable operations in a writable session.
    var responder: Responder? { selection }
}

public extension AgentsBuiltInOperationContext where Selection == String {
    /// Available only while this request has selectable payment methods in a writable session.
    var responder: Responder? { selection }
}
