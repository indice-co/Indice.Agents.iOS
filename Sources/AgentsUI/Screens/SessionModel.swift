import Foundation
import Combine
import AgentsClient
import AgentsModels

@MainActor
final class SessionModel: ProcessorObject {
    typealias Message = ChatSessionService.Message

    @Published private(set) var messages: [Message] = []
    @Published private(set) var agents: [AgentInfo] = []
    @Published var selectedAgent: AgentInfo?
    @Published private(set) var metadata = ChatSessionMetadata()
    @Published private(set) var isSending = false
    @Published private(set) var isReady = false
    @Published private(set) var progressLabel: String?
    @Published private(set) var streamError: String?
    @Published private(set) var needsRefresh = false
    @Published private(set) var recoverableDraft: SessionDraft?
    @Published private(set) var sessionID = UUID()

    private(set) var pendingOperation: PendingOperation?
    private(set) var activeMessageID: UUID?
    let sendStarted = PassthroughSubject<Void, Never>()

    var agentName: String { client.configuration.agentName }

    private let client: AgentsClient
    private var chat: ChatSessionService?
    private var sendTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()
    private var historyBeforeRefresh: [Message] = []

    init(_ client: AgentsClient, chatId: UUID?) {
        self.client = client
        super.init()
        client.agentsService.infoValue.publisher()
            .replaceNil(with: [])
            .assign(to: &$agents)
        assume(chatId: chatId)
    }

    deinit {
        sendTask?.cancel()
        loadTask?.cancel()
    }

    func deleted(chatId: UUID?) {
        if let chatId, chatId == metadata.id { assume(chatId: nil) }
    }

    func assume(chatId: UUID?) {
        sessionID = UUID()
        sendTask?.cancel()
        sendTask = nil
        loadTask?.cancel()
        loadTask = nil
        subscriptions.removeAll()
        chat = nil
        messages = []
        historyBeforeRefresh = []
        pendingOperation = nil
        activeMessageID = nil
        metadata = .init(id: chatId)
        progressLabel = nil
        streamError = nil
        recoverableDraft = nil
        isSending = false
        needsRefresh = false
        isReady = chatId == nil
        if let chatId { load(chatId) }
    }

    func updateAgentInfo(force: Bool) {
        execute {
            try await $0.client.agentsService.refreshAgentsInfo(force: force)
        } onSuccess: { receiver, list in
            if let current = receiver.selectedAgent, list.contains(current) { return }
            receiver.selectedAgent = list.first
        }
    }

    func score(_ score: MessageScore, messageId: DexChatMessage.ID) {
        Task { [chat] in try? await chat?.score(score, messageID: messageId) }
    }

    var blockedReason: String? {
        if metadata.readOnly { return String(.screen(.session(.readOnly))) }
        if metadata.limitReached || isAtQuestionLimit { return String(.screen(.session(.limitReached))) }
        if pendingOperation?.kind == .unavailable { return String(.screen(.session(.requestUnavailable))) }
        return nil
    }

    private var isAtQuestionLimit: Bool {
        guard let limit = metadata.usage?.questionsLimitCount, let used = metadata.usage?.questionsUsedCount
        else { return false }
        return used >= limit
    }

    var canSubmit: Bool { isReady && !isSending && blockedReason == nil }

    var draftContext: SessionDraft.Context {
        .init(sessionID: sessionID, requestId: pendingOperation?.requestId, kind: pendingOperation?.kind)
    }
}

// MARK: - Composer and inline answers

extension SessionModel {
    struct Decision: Identifiable, Equatable {
        let id: UUID
        let sessionID: UUID
        let operation: PendingOperation?
    }

    enum Submission: Equatable {
        case started
        case needsDecision(Decision)
        case unchanged
    }

    func submit(draft: SessionDraft, confirming decision: Decision? = nil) -> Submission {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSubmit, !text.isEmpty, let origin = draft.origin, origin.sessionID == sessionID else {
            return .unchanged
        }
        let current = Decision(id: draft.revision, sessionID: sessionID, operation: pendingOperation)
        if let decision {
            guard decision == current else { return .unchanged }
        } else if origin != draftContext && (pendingOperation != nil || origin.isOTP) {
            return .needsDecision(current)
        }

        do {
            let agent = selectedAgent?.name
            let request = try pendingOperation?.request(for: text, agentName: agent)
                ?? ChatRequest(text: text, agentName: agent)
            let canRecover = !origin.isOTP && pendingOperation?.isOTP != true
            return post(request: request, draft: canRecover ? draft : nil)
        } catch PendingOperation.ReplyError.ambiguousChoice {
            streamError = String(.screen(.session(.ambiguousChoice)))
        } catch {
            streamError = String(.screen(.session(.requestUnavailable)))
        }
        return .unchanged
    }

    func takeRecoverableDraft() -> SessionDraft? {
        defer { recoverableDraft = nil }
        return recoverableDraft
    }

    func responder(for item: ChatContentItem, in messageID: UUID) -> ChatSelectionResponder? {
        guard canSubmit, messageID == activeMessageID else { return nil }
        if let pendingOperation {
            guard pendingOperation.itemID == item.id else { return nil }
            switch pendingOperation.kind {
            case .known(.operationRequest), .known(.paymentRequest): break
            default: return nil
            }
        } else {
            switch item.content {
            case .confirmation, .multipleChoice: break
            default: return nil
            }
        }
        return ChatSelectionResponder(model: self, messageID: messageID, item: item)
    }

    private func isCurrent(_ source: ChatSelectionResponder) -> Bool {
        guard canSubmit, source.messageID == activeMessageID,
              let message = messages.last(where: { $0.id == source.messageID }),
              message.items.indices.contains(source.item.id) else { return false }
        return message.items[source.item.id] == source.item
    }

    fileprivate func respond(_ text: String, from source: ChatSelectionResponder) {
        guard isCurrent(source), pendingOperation == nil else { return }
        switch source.item.content {
        case .confirmation(let prompt) where [prompt.confirmText, prompt.cancelText].contains(text): break
        case .multipleChoice(let choice) where choice.options.contains(text): break
        default: return
        }
        _ = post(request: .init(text: text, agentName: selectedAgent?.name))
    }

    fileprivate func respond(requestId: String, value: AgentsClient::Operation.Response, from source: ChatSelectionResponder) {
        guard isCurrent(source), let active = pendingOperation, active.itemID == source.item.id,
              active.requestId == requestId,
              let request = try? active.inlineRequest(value, agentName: selectedAgent?.name) else { return }
        _ = post(request: request)
    }
}

/// Each control keeps its own source even if the user taps it during a row update.
@MainActor
struct ChatSelectionResponder {
    fileprivate weak var model: SessionModel?
    fileprivate let messageID: UUID
    fileprivate let item: ChatContentItem

    func response(withMessage message: String) {
        model?.respond(message, from: self)
    }

    func response(requestId: String, value: AgentsClient::Operation.Response) {
        model?.respond(requestId: requestId, value: value, from: self)
    }
}

// MARK: - Send lifecycle

extension SessionModel {
    private func post(request: ChatRequest, draft: SessionDraft? = nil) -> Submission {
        guard canSubmit else { return .unchanged }
        let owner = sessionID
        let answering = pendingOperation != nil
        let previousCount = messages.count
        isSending = true
        streamError = nil
        recoverableDraft = nil
        sendStarted.send()
        sendTask = Task { [weak self, client, chat] in
            let session: ChatSessionService
            if let chat {
                session = chat
            } else {
                session = await client.chatsService.newChat()
                guard let self, self.sessionID == owner else { return }
                self.setup(chat: session)
            }
            do {
                try Task.checkCancellation()
                try await session.sendStream(request: request)
                let result = await session.lastResponse
                guard let self, self.sessionID == owner else { return }
                if result?.isRefusedTurn == true {
                    self.recoverableDraft = draft
                    if self.blockedReason == nil {
                        self.streamError = String(.screen(.session(.notAccepted)))
                    }
                }
            } catch {
                guard let self, self.sessionID == owner else { return }
                self.handleFailure(error, answering: answering, previousCount: previousCount, draft: draft)
            }
            guard let self, self.sessionID == owner else { return }
            self.sendTask = nil
            self.isSending = false
        }
        return .started
    }

    func stop() { sendTask?.cancel() }

    private func handleFailure(_ error: Error, answering: Bool, previousCount: Int, draft: SessionDraft?) {
        let stopped = error is CancellationError
        let failed: Bool
        if case AgentsError.streamFailed = error { failed = true } else { failed = false }
        if !stopped {
            streamError = answering ? String(.screen(.session(.replyInterrupted))) : error.localizedDescription
            recoverableDraft = draft
        }
        // Stop can race persistence just like a lost connection. Start a fresh
        // task for the GET even when the sending task itself was cancelled.
        if (answering || failed), let id = metadata.id {
            historyBeforeRefresh = Array(messages.prefix(previousCount))
            load(id)
        }
    }
}

// MARK: - Session loading and recovery

extension SessionModel {
    func retryRefresh() {
        guard needsRefresh, let id = metadata.id else { return }
        load(id)
    }

    private func load(_ id: UUID) {
        let owner = sessionID
        isReady = false
        needsRefresh = false
        loadTask = Task { [weak self, client] in
            do {
                let fresh = try await client.chatsService.chat(id: id)
                guard let self, self.sessionID == owner, !Task.isCancelled else { return }
                let previousRequest = self.pendingOperation?.requestId
                self.setup(chat: fresh)
                // A reply may have been saved before the connection dropped.
                // Once the workflow advances there is nothing to retry.
                if let previousRequest, previousRequest != self.pendingOperation?.requestId {
                    self.recoverableDraft = nil
                    self.streamError = nil
                }
                self.historyBeforeRefresh = []
                self.isReady = true
            } catch {
                guard let self, self.sessionID == owner, !Task.isCancelled else { return }
                self.needsRefresh = true
            }
            self?.loadTask = nil
        }
    }

    private func setup(chat: ChatSessionService) {
        subscriptions.removeAll()
        self.chat = chat
        let earlier = Self.olderMessages(in: historyBeforeRefresh, before: chat.messages.value)
        chat.messages
            .sink { [weak self] current in
                // Older local rows are for display only. Routing follows the saved window.
                guard let self else { return }
                self.pendingOperation = PendingOperation.latest(in: current)
                if let pending = self.pendingOperation {
                    self.activeMessageID = pending.messageID
                } else if let last = current.last, last.value.role == .assistant, last.delivery == .complete {
                    self.activeMessageID = last.id
                } else {
                    self.activeMessageID = nil
                }
                self.messages = earlier.isEmpty ? current : earlier + current
            }
            .store(in: &subscriptions)
        chat.metadata
            .sink { [weak self] in self?.metadata = $0 }
            .store(in: &subscriptions)
        chat.streamState
            .sink { [weak self] state in
                if case .receiving(let label) = state {
                    self?.progressLabel = label
                } else {
                    self?.progressLabel = nil
                }
            }
            .store(in: &subscriptions)
    }

    /// The server returns a limited history window. Match a persisted assistant
    /// row since optimistic user messages have different IDs after a reload.
    static func olderMessages(in previous: [Message], before fresh: [Message]) -> [Message] {
        guard !previous.isEmpty else { return [] }
        for (index, row) in fresh.enumerated() where row.value.role == .assistant {
            if let id = row.value.messageId, let old = previous.lastIndex(where: { $0.value.messageId == id }) {
                return Array(previous.prefix(max(0, old - index)))
            }
        }
        // A server can omit message IDs. Compare the overlapping suffix in order.
        for count in (1...previous.count).reversed() where count <= fresh.count {
            let overlap = zip(previous.suffix(count), fresh.prefix(count))
            if overlap.allSatisfy({ $0.value.role == $1.value.role && $0.value.content == $1.value.content }) {
                return Array(previous.dropLast(count))
            }
        }
        return previous
    }
}
