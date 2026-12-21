//
//  ChatSessionMetadata.swift
//  Indice.Agents
//
//  Created by Nikolas Konstantakopoulos on 30/9/26.
//

import Foundation

/// Server metadata for the active conversation, separate from its live messages.
/// Title, dates, message count and cumulative token totals come from the most recent
/// conversation load. Completed turns update the question counters.
public struct ChatSessionMetadata: Sendable, Equatable {
    public let id: UUID?
    public package(set) var title: String?
    public let createdAt: Date?
    public let lastActivityAt: Date?
    public let messageCount: Int?
    public let readOnly: Bool
    public package(set) var limitReached: Bool
    public private(set) var usage: DexChatUsage?

    public init(
        id: UUID? = nil,
        title: String? = nil,
        createdAt: Date? = nil,
        lastActivityAt: Date? = nil,
        messageCount: Int? = nil,
        readOnly: Bool = false,
        limitReached: Bool = false,
        usage: DexChatUsage? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.messageCount = messageCount
        self.readOnly = readOnly
        self.limitReached = limitReached
        self.usage = usage
    }

    /// Returns whether the published session metadata changed.
    package mutating func updateQuestionCounts(from turn: DexChatUsage) -> Bool {
        guard turn.questionsUsedCount  != usage?.questionsUsedCount
           || turn.questionsLimitCount != usage?.questionsLimitCount
        else { return false }
        
        var updated = usage ?? DexChatUsage()
        updated.questionsUsedCount  = turn.questionsUsedCount
        updated.questionsLimitCount = turn.questionsLimitCount
        usage = updated
        return true
    }

    public init(conversation: DexConversation, chatID: UUID) {
        self.init(
            id: chatID,
            title: conversation.title,
            createdAt: conversation.createdAt,
            lastActivityAt: conversation.lastActivityAt,
            messageCount: conversation.messageCount,
            readOnly: conversation.readOnly == true,
            usage: conversation.usage
        )
    }
}
