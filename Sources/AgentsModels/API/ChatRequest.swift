import Foundation

/// Raw API payload from agents.json: `ChatRequest`.
public struct ChatRequest: APIModel, Hashable {
    public var text: String?
    public var parts: [ChatMessagePart]?
    public var authorName: String?
    public var agentName: String?
    public var topic: ChatTopic?

    public init(
        text: String? = nil,
        parts: [ChatMessagePart]? = nil,
        authorName: String? = nil,
        agentName: String? = nil,
        topic: ChatTopic? = nil
    ) {
        self.text = text
        self.parts = parts
        self.authorName = authorName
        self.agentName = agentName
        self.topic = topic
    }
}

// extension ChatRequest: ExpressibleByStringLiteral {
//     public init(stringLiteral value: String) {
//         self.init(text: value)
//     }
// }
