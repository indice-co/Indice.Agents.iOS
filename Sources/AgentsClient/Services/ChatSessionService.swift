//
//  ChatSessionService.swift
//  Indice.Agents
//
//  Created by Nikolas Konstantakopoulos on 30/9/26.
//

import Foundation
import Combine
import AgentsModels

public actor ChatSessionService {
    
    @MainActor
    public let messages = CurrentValueSubject<[Message], Never>([])
    
    @MainActor
    public let streamState = CurrentValueSubject<StreamState, Never>(.idle)
    
    @MainActor
    private let metadataSubject = CurrentValueSubject<ChatSessionMetadata, Never>(.init())

    /// Replays the latest metadata and publishes updates on MainActor.
    @MainActor public var metadata: AnyPublisher<ChatSessionMetadata, Never> {
        metadataSubject.eraseToAnyPublisher()
    }

    public private(set) var chatID: UUID?
    public private(set) var lastResponse: DexChatResponse?

    private let sessionStore: GuestSessionStore?
    private let repository: ChatRepository
    private var history: [Message]
    private var currentReply = CurrentReply()
    private var isSending = false
    private let streamUpdateTimeInterval: TimeInterval

    private var metadataValue: ChatSessionMetadata
    private var needsInitialTitle: Bool

    init(
        sessionStore: GuestSessionStore?,
        repository: ChatRepository,
        chatID: UUID?,
        conversation: DexConversation? = nil,
        streamUpdateInterval: TimeInterval = 0.033 /* 33 milliseconds */
    ) {
        self.sessionStore = sessionStore
        self.repository = repository
        self.chatID = chatID
        self.needsInitialTitle = chatID == nil
        self.history = (conversation?.messages ?? []).map { Message(value: $0) }
        
        if let conversation, let chatID {
            self.metadataValue = .init(conversation: conversation, chatID: chatID)
        } else {
            self.metadataValue = .init(id: chatID)
        }
        
        self.streamUpdateTimeInterval = streamUpdateInterval
    }

    public func send(message: String) async throws {
        try await send(request: .init(text: message))
    }

    public func send(request: ChatRequest) async throws {
        try await beginTurn(request)
        defer { isSending = false }

        let response: DexChatResponse
        
        if let chatID {
            response = try await repository.send(message: request, onChatId: chatID)
        } else {
            response = try await repository.create(chatRequest: request)
        }
        
        try await identifyConversation(response.conversationId)
        await completeTurn(response)
    }

    public func sendStream(message: String) async throws {
        try await sendStream(request: .init(text: message))
    }

    /// Suspends until `done` or failure. Observe messages/streamState for progress.
    /// Cancel the calling Task to stop both the consumer and its URLSession task.
    public func sendStream(request: ChatRequest) async throws {
        try await beginTurn(request)
        defer { isSending = false }
        await publishState(.receiving(status: nil))

        let accumulator = ChatStreamAccumulator()
        do {
            let response = try await streamReply(to: request, into: accumulator)
            try Task.checkCancellation()
            await completeTurn(response)
            await publishState(.completed)
        } catch {
            if Task.isCancelled || error is CancellationError {
                await keepPartialReply(from: accumulator, delivery: .cancelled)
                await publishState(.cancelled)
                throw CancellationError()
            }

            if case AgentsError.streamFailed = error {
                // A server error abandons the assistant reply for this turn.
                currentReply = CurrentReply()
                await publishHistory()
                await publishState(.failed(error.localizedDescription))
            } else {
                await keepPartialReply(from: accumulator, delivery: .interrupted)
                await publishState(.interrupted(error.localizedDescription))
            }
            throw error
        }
    }

    public func score(_ score: MessageScore, messageID: DexChatMessage.ID) async throws {
        guard let chatID = self.chatID else {
            throw AgentsError.missingConversationID
        }
        
        try await repository.like(
            chatID: chatID,
            messageID: messageID,
            request: .init(like: score.asValue))
        
        if let index = history.firstIndex(where: { $0.value.messageId == messageID }) {
            history[index].value.liked = score.asValue
        } else {
            currentReply.score(score, messageID: messageID)
        }
        
        if let index = lastResponse?.messages?.firstIndex(where: { $0.messageId == messageID }) {
            lastResponse?.messages?[index].liked = score.asValue
        }
        
        await publishHistory()
    }
    
    // MARK: Turn lifecycle

    private func beginTurn(_ request: ChatRequest) async throws {
        guard !isSending else { throw AgentsError.turnInProgress }
        // The server reads ChatRequest.Text from the first text part for structured turns.
        let parts = request.parts ?? []
        let textPart = parts.first(where: \.isText)
        guard
            let text = textPart?.value ?? request.text,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw AgentsError.invalidRequest("A message cannot be empty.") }
        
        isSending = true
        
        // Keep attachment order in the local echo, but never render a structured reply as prose.
        var visibleParts = parts.filter {
            $0.isText
            || $0.mediaType == .png
            || $0.mediaType == .jpeg
        }
        
        if textPart == nil {
            visibleParts.insert(.markdown(text), at: 0)
        }
        
        let userMessage = DexChatMessage(
            messageId: UUID().uuidString,
            authorName: request.authorName,
            role: .user,
            content: .init(parts: visibleParts))
        
        history.append(Message(value: userMessage))
        
        await publishHistory()
    }

    private func completeTurn(_ response: DexChatResponse) async {
        lastResponse = response
        // A refused turn still ends with a normal stream completion. Neither
        // the optimistic user message nor the refusal was saved in history.
        if response.isRefusedTurn {
            if history.last?.isUserMessage == true { history.removeLast() }
            currentReply = CurrentReply()
        } else {
            currentReply.update(with: response.messages ?? [])
        }
        await finishReply(delivery: .complete)

        let previous = metadataValue
        metadataValue.limitReached = response.limitReached == true || response.finishReason == .limit
        if let usage = response.usage { _ = metadataValue.updateQuestionCounts(from: usage) }
        if metadataValue != previous {
            await publishMetadata()
        }

        if needsInitialTitle, let chatID, !response.isRefusedTurn {
            needsInitialTitle = false
            Task { await loadInitialTitle(for: chatID) }
        }
    }

    private func keepPartialReply(from accumulator: ChatStreamAccumulator, delivery: Message.Delivery) async {
        // If the newest snapshot is malformed, keep the last one the user saw.
        if let response = try? await accumulator.snapshot().response {
            currentReply.update(with: response.messages ?? [])
        }
        await finishReply(delivery: delivery)
    }

    private func finishReply(delivery: Message.Delivery) async {
        for var message in currentReply.messages {
            message.delivery = delivery
            history.append(message)
        }
        currentReply = CurrentReply()
        await publishHistory()
    }

    func publishHistory() async {
        let snapshot = history + currentReply.messages
        await MainActor.run { messages.send(snapshot) }
    }

    // MARK: Streaming

    private func streamReply(to request: ChatRequest, into accumulator: ChatStreamAccumulator) async throws -> DexChatResponse {
        let stream: MessageStream
        if let chatID {
            stream = try await repository.streamOnMessage(message: request, onChatId: chatID)
        } else {
            stream = try await repository.createOnStream(chatRequest: request)
        }
        defer { stream.cancel() }

        // Join both tasks before publishing a terminal state. A late progress tick
        // must never overwrite the completed reply.
        return try await withThrowingTaskGroup(of: DexChatResponse.self) { group in
            group.addTask { try await self.receive(stream, into: accumulator) }
            group.addTask { try await self.publishProgress(from: accumulator) }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func receive(_ stream: MessageStream, into accumulator: ChatStreamAccumulator) async throws -> DexChatResponse {
        for try await event in stream {
            try Task.checkCancellation()
            switch try await accumulator.consume(event.data) {
            case .started(let id, let session):
                try await identifyConversation(id)
                
                if let session, let sessionStore {
                    try await sessionStore.save(session)
                }
            case .completed(let response): return response
            default: break
            }
        }
        try Task.checkCancellation()
        throw AgentsError.incompleteStream
    }

    private func publishProgress(from accumulator: ChatStreamAccumulator) async throws -> Never {
        while true {
            // A timer, rather than a check on the next delta, also flushes the
            // last batch when the server pauses. There is only one publisher;
            // if the main actor is busy, newer changes remain in the accumulator.
            try await Task.sleep(nanoseconds: UInt64(streamUpdateTimeInterval * 1_000_000_000))
            
            let snapshot = try await accumulator.snapshot()
            
            try Task.checkCancellation()
            
            if let response = snapshot.response {
                currentReply.update(with: response.messages ?? [])
                await publishHistory()
            }
            
            try Task.checkCancellation()
            
            if let status = snapshot.status {
                await publishState(.receiving(status: status))
            }
            
            await accumulator.didPublish(snapshot)
        }
    }

    private func publishState(_ state: StreamState) async {
        await MainActor.run { streamState.send(state) }
    }

    // MARK: Conversation metadata

    private func loadInitialTitle(for id: UUID) async {
        guard let conversation = try? await repository.session(forChatId: id),
              conversation.id == nil || conversation.id == id,
              let title = conversation.title
        else { return }

        metadataValue.title = title
        await publishMetadata()
    }

    private func identifyConversation(_ id: UUID?) async throws {
        guard let id else {
            throw AgentsError.missingConversationID
        }
        
        if let chatID {
            guard chatID == id else {
                throw AgentsError.invalidStream("Unexpected conversation ID.")
            }
            
            return
        }
        
        chatID = id
        metadataValue = .init(id: id)
        await publishMetadata()
    }

    func publishMetadata() async {
        let snapshot = metadataValue
        await MainActor.run { metadataSubject.send(snapshot) }
    }
}

extension DexChatResponse {
    package var isRefusedTurn: Bool {
        limitReached == true || finishReason == .limit ||
        (finishReason == .contentFilter && messages?.last?.messageId == "00000000-0000-0000-0000-000000000000")
    }
}

/// A stream addresses messages by position, including when a patch replaces the
/// whole array. Keep each position's identity if it disappears and reappears.
private struct CurrentReply {
    typealias Message = ChatSessionService.Message
    private var slots: [Message] = []
    private var visibleCount = 0

    var messages: ArraySlice<Message> { slots.prefix(visibleCount) }

    mutating func update(with values: [DexChatMessage]) {
        visibleCount = values.count
        for (index, value) in values.enumerated() {
            if index < slots.count {
                slots[index].value = value
            } else {
                slots.append(Message(value: value, delivery: .streaming))
            }
        }
    }

    mutating func score(_ score: MessageScore, messageID: DexChatMessage.ID) {
        if let index = messages.firstIndex(where: { $0.value.messageId == messageID }) {
            slots[index].value.liked = score.asValue
        }
    }
}

extension ChatSessionService {
    public struct Message: Sendable, Identifiable, Equatable {

        public enum Delivery: Sendable, Equatable {
            case complete
            case streaming
            case cancelled
            case interrupted
        }

        /// Local display identity stays fixed as streaming metadata arrives. A
        /// server messageId is optional, a string, and absent for limit replies.
        public let id: UUID
        public var value: DexChatMessage {
            didSet {
                items = ChatContentMapper.items(
                    for: value.content,
                    previousParts: oldValue.content?.parts ?? [],
                    previousItems: items)
            }
        }
        public var delivery: Delivery
        public private(set) var items: [ChatContentItem]

        public var isUserMessage: Bool {
            value.role == .user
        }

        /// Prose-only convenience for previews/search. Render `items` in the UI:
        /// joining raw API parts would expose HTML and base64 as ordinary text.
        public var text: String {
            items.compactMap { item -> String? in
                switch item.content {
                case .text(let value),
                     .markdown(let value): value

                default: nil
                }
            }.joined(separator: "\n")
        }

        public init(id: UUID = UUID(), value: DexChatMessage, delivery: Delivery = .complete) {
            self.id = id
            self.value = value
            self.delivery = delivery
            self.items = ChatContentMapper.items(for: value.content)
        }
    }

    public enum StreamState: Sendable, Equatable {
        case idle
        case receiving(status: String?)
        case completed
        case cancelled
        case interrupted(String)
        case failed(String)
    }
}
