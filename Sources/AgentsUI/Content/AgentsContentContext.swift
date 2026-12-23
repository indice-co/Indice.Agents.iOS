import Foundation
import AgentsClient
import AgentsModels

/// Message metadata available to a custom display view. A completed message
/// may have been loaded from history. Use `responder` to determine interactivity.
public struct AgentsContentContext: Sendable {
    public let conversationID: UUID?
    /// Local row identity, stable across streaming updates.
    public let messageID: UUID
    public let serverMessageID: String?
    public let role: DexChatRole?
    public let delivery: ChatSessionService.Message.Delivery
    public let caption: String?

    /// Available only on the active assistant message when an ordinary reply is allowed.
    public let responder: Responder?

    public var isStreaming: Bool { delivery == .streaming }

    /// A reply bound to the conversation, message and part that supplied it.
    @MainActor
    public struct Responder {
        let source: ChatSelectionResponder

        /// Sends a user message and clears the draft when the send starts.
        /// Stale replies, blank text and messages over 2,000 UTF-16 code units
        /// are ignored. Choice and confirmation overrides must send an original label.
        public func send(_ message: String) {
            source.send(message)
        }
    }
}
