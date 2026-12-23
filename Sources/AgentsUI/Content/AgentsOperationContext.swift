import Foundation
import AgentsClient
import AgentsModels

/// Metadata and the typed answer capability for a single workflow request.
public struct AgentsOperationContext<Response: Encodable & Sendable>: Sendable {
    public let conversationID: UUID?
    public let messageID: UUID
    public let serverMessageID: String?
    public let role: DexChatRole?
    public let delivery: ChatSessionService.Message.Delivery
    public let requestID: String

    /// Only available for the active, completed request in a writable session.
    public let responder: Responder?

    public var isStreaming: Bool { delivery == .streaming }

    init(message: AgentsContentContext, requestID: String, responder: Responder?) {
        conversationID = message.conversationID
        messageID = message.messageID
        serverMessageID = message.serverMessageID
        role = message.role
        delivery = message.delivery
        self.requestID = requestID
        self.responder = responder
    }

    /// A capability bound to the original session, message, part and request.
    @MainActor
    public struct Responder {
        let submit: @MainActor (Response, String) -> Void

        /// Starts a chat turn with a visible label and a separate structured answer.
        /// Invalid, stale or unencodable answers are ignored without clearing the draft.
        /// Complete any app-specific asynchronous work before calling this method.
        public func respond(_ response: Response, displayText: String) {
            submit(response, displayText)
        }
    }
}
