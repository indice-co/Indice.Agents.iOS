import Foundation
import Combine
import AgentsClient
import AgentsModels
#if DEBUG
import OSLog
#endif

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

    @Published private(set) var pendingOperation: PendingOperation? {
        didSet {
            if oldValue != pendingOperation { validation = nil }
        }
    }
    @Published private var validation: (revision: UUID, message: String)?
    private(set) var activeMessageID: UUID?
    let sendStarted = PassthroughSubject<Void, Never>()

    private var operationContracts: [String: OperationContract] = [:]
    private var activeRegistration: ActiveRegistration?

    var agentName: String { client.configuration.agentName }

    let pendingChoicePolicy: PendingChoicePolicy
    private let client: AgentsClient
    private var chat: ChatSessionService?
    private var sendTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()
    private var historyBeforeRefresh: [Message] = []
    @Published private var previousChat: PreviousChat?

    init(_ client: AgentsClient, chatId: UUID?, pendingChoicePolicy: PendingChoicePolicy = .sendInCurrentChat) {
        self.client = client
        self.pendingChoicePolicy = pendingChoicePolicy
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
        if chatId == previousChat?.id { previousChat = nil }
        if let chatId, chatId == metadata.id { assume(chatId: nil) }
    }

    func assume(chatId: UUID?) {
        // With history hidden, tapping New Chat again can reset the draft
        // before any turn has been accepted. Keep the only way back.
        if chatId != nil || client.supports(.history) { previousChat = nil }
        sessionID = UUID()
        sendTask?.cancel()
        sendTask = nil
        loadTask?.cancel()
        loadTask = nil
        subscriptions.removeAll()
        chat = nil
        messages = []
        historyBeforeRefresh = []
        activeRegistration = nil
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
    var canSubmitDraft: Bool { canSubmit && pendingOperation?.disablesComposer != true }

    var draftContext: SessionDraft.Context {
        .init(sessionID: sessionID, requestId: pendingOperation?.requestId, kind: pendingOperation?.kind)
    }
}

// MARK: - Composer and inline answers

extension SessionModel {
    struct Suggestion: Identifiable, Equatable {
        let choice: PendingOperation.Choice
        let sessionID: UUID
        let operation: PendingOperation
        let revision: UUID
        var id: PendingOperation.Choice { choice }
    }

    func suggestions(for draft: SessionDraft) -> [Suggestion] {
        guard
            canSubmitDraft,
            let operation = pendingOperation,
            let origin = draft.origin,
            origin.sessionID == sessionID,
            !origin.isOTP,
            draft.suggestion(in: draftContext) == nil
        else { return [] }

        let query = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        let choices = activeRegistration?.composer?.choices ?? operation.choices
        var seen = Set<PendingOperation.Choice>()
        return choices.compactMap { choice in
            guard choice.contains(query), seen.insert(choice).inserted else { return nil }
            return Suggestion(choice: choice, sessionID: sessionID, operation: operation, revision: draft.revision)
        }
    }

    func fill(_ suggestion: Suggestion, draft: inout SessionDraft) {
        guard suggestions(for: draft).contains(suggestion) else { return }
        draft.fill(suggestion.choice, in: draftContext)
        validation = nil
        streamError = nil
    }

    func validationMessage(for draft: SessionDraft) -> String? {
        guard validation?.revision == draft.revision else { return nil }
        return validation?.message
    }

    struct Decision: Identifiable, Equatable {
        let id: UUID
        let sessionID: UUID
        let operation: PendingOperation?
        let promptChanged: Bool
        let offersNewChat: Bool
    }

    enum Submission: Equatable {
        case started
        case needsDecision(Decision)
        case unchanged
    }

    private func decision(for draft: SessionDraft) -> Decision? {
        guard let origin = draft.origin, origin.sessionID == sessionID else { return nil }
        // A draft started during a structured turn can contain text the app
        // would mask. Confirm before exposing it as an ordinary message.
        let changed = origin != draftContext && (pendingOperation != nil || origin.requiresConfirmationWhenRequestEnds)
        let offer = pendingChoicePolicy == .offerNewChat && !origin.isOTP &&
            pendingOperation?.isUnmatched(draft.text.trimmingCharacters(in: .whitespacesAndNewlines)) == true
        guard changed || offer else { return nil }
        return Decision(id: draft.revision, sessionID: sessionID, operation: pendingOperation,
                        promptChanged: changed, offersNewChat: offer)
    }

    func submit(draft: SessionDraft, confirming decision: Decision? = nil) -> Submission {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSubmitDraft, !text.isEmpty, let origin = draft.origin, origin.sessionID == sessionID else {
            return .unchanged
        }
        let current = self.decision(for: draft)
        if let decision {
            guard decision == current else { return .unchanged }
        } else if let current {
            return .needsDecision(current)
        }

        let canRecover = !origin.isOTP && pendingOperation?.isOTP != true
        if pendingOperation?.customMode == .response {
            return submitResponse(text, draft: draft, canRecover: canRecover)
        }

        do {
            let agent = selectedAgent?.name
            let request = try pendingOperation?.request(
                for: text, agentName: agent, suggestion: draft.suggestion(in: draftContext)
            ) ?? ChatRequest(text: text, agentName: agent)
            return post(request: request, draft: canRecover ? draft : nil)
        } catch PendingOperation.ReplyError.ambiguousChoice {
            streamError = String(.screen(.session(.ambiguousChoice)))
        } catch {
            streamError = String(.screen(.session(.requestUnavailable)))
        }
        return .unchanged
    }

    private func submitResponse(_ text: String, draft: SessionDraft, canRecover: Bool) -> Submission {
        guard let active = activeRegistration, let validate = active.composer?.validate else { return .unchanged }

        do {
            let reply = try validate(text, selectedAgent?.name)
            guard activeRegistration === active, canSubmitDraft else { return .unchanged }

            switch reply {
            case .valid(let request):
                return post(request: request, draft: canRecover ? draft : nil)
            case .invalid(let message):
                validation = (draft.revision, message)
                return .unchanged
            }
        } catch {
            #if DEBUG
            Logger(subsystem: "Indice.Agents", category: "Operations")
                .debug("Unable to encode a custom composer response.")
            #endif
            return .unchanged
        }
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
        return ChatSelectionResponder(model: self, sessionID: sessionID, messageID: messageID, item: item)
    }

    func contentResponder(
        for item: ChatContentItem,
        in messageID: UUID
    ) -> AgentsContentContext.Responder? {
        guard pendingOperation == nil else { return nil }

        let source = ChatSelectionResponder(model: self, sessionID: sessionID, messageID: messageID, item: item)
        guard isCurrent(source) else { return nil }

        switch item.content {
        case .multipleChoice(let choice):
            guard choice.options.contains(where: { Self.isValidReply($0) }) else { return nil }
        case .confirmation(let prompt):
            guard Self.isValidReply(prompt.confirmText) || Self.isValidReply(prompt.cancelText) else { return nil }
        default: break
        }

        return .init(source: source)
    }

    private static func isValidReply(_ text: String) -> Bool {
        // The server's ChatRequestValidator counts UTF-16 code units.
        text.utf16.count <= 2_000 && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func isCurrent(_ source: ChatSelectionResponder) -> Bool {
        guard canSubmit, source.sessionID == sessionID, source.messageID == activeMessageID,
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

    fileprivate func send(_ text: String, from source: ChatSelectionResponder) {
        guard Self.isValidReply(text) else { return }

        switch source.item.content {
        case .confirmation, .multipleChoice:
            respond(text, from: source)
        default:
            guard pendingOperation == nil, isCurrent(source) else { return }
            _ = post(request: .init(text: text, agentName: selectedAgent?.name))
        }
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
    fileprivate let sessionID: UUID
    fileprivate let messageID: UUID
    fileprivate let item: ChatContentItem

    func send(_ message: String) {
        model?.send(message, from: self)
    }

    func response(withMessage message: String) {
        model?.respond(message, from: self)
    }

    func response(requestId: String, value: AgentsClient::Operation.Response) {
        model?.respond(requestId: requestId, value: value, from: self)
    }
}

// MARK: - Custom operations

extension SessionModel {
    /// A refresh or a change in model types or composer mode retires captured
    /// responders. Updating only the app callbacks keeps the same request active.
    @MainActor
    final class ActiveRegistration {
        let source: PendingOperation
        private(set) var contract: OperationContract
        private(set) var composer: OperationContract.Composer?
        let cache = ContentPayloadCache()

        private weak var session: SessionModel?

        fileprivate init(session: SessionModel, source: PendingOperation, contract: OperationContract) {
            self.session = session
            self.source = source
            self.contract = contract
        }

        fileprivate func configure(_ contract: OperationContract, part: ChatMessagePart) {
            self.contract = contract
            composer = contract.resolve(part, cache)
        }

        private var canRespond: Bool {
            guard let session else { return false }
            return session.activeRegistration === self && session.canSubmit
        }

        func responder<Request, Response>(
            for call: AgentOperation<Request, Response>.Call
        ) -> AgentsOperationContext<Response>.Responder? {
            guard canRespond, source.requestId == call.requestID else { return nil }

            return .init { [weak self] answer, text in
                guard let self, self.canRespond, let session = self.session else { return }

                do {
                    let request = try call.response(answer, displayText: text, agentName: session.selectedAgent?.name)
                    _ = session.post(request: request)
                } catch {
                    #if DEBUG
                    Logger(subsystem: "Indice.Agents", category: "Operations")
                        .debug("Unable to prepare workflow response of type \(String(describing: Response.self), privacy: .public).")
                    #endif
                }
            }
        }
    }

    func configureOperations(_ contracts: [String: OperationContract]) {
        guard contracts != operationContracts else { return }
        operationContracts = contracts
        if let chat { updatePendingOperation(in: chat.messages.value) }
    }

    private func updatePendingOperation(in current: [Message]) {
        let candidate = PendingOperation.latest(in: current)
        if let candidate {
            activeMessageID = candidate.messageID
        } else if let last = current.last, last.value.role == .assistant, last.delivery == .complete {
            activeMessageID = last.id
        } else {
            activeMessageID = nil
        }

        guard
            let candidate,
            case .unknown(let part) = candidate.kind,
            let name = part.name,
            let contract = operationContracts[name]
        else {
            activeRegistration = nil
            if pendingOperation != candidate { pendingOperation = candidate }
            return
        }

        let registration: ActiveRegistration
        if
            let active = activeRegistration,
            active.source == candidate,
            active.contract.signature == contract.signature
        {
            guard active.contract != contract else { return }
            registration = active
        } else {
            registration = ActiveRegistration(session: self, source: candidate, contract: contract)
            activeRegistration = registration
        }

        registration.configure(contract, part: part)
        pendingOperation = PendingOperation(
            messageID: candidate.messageID,
            itemID: candidate.itemID,
            requestId: candidate.requestId,
            kind: registration.composer == nil ? .unavailable : .custom(part, contract.signature)
        )
    }

    func registration(
        for item: ChatContentItem,
        in messageID: UUID,
        contract: OperationContract
    ) -> ActiveRegistration? {
        guard
            let active = activeRegistration,
            active.source.messageID == messageID,
            active.source.itemID == item.id,
            active.contract.signature == contract.signature,
            case .custom(let part) = item.content,
            active.source.kind == .unknown(part)
        else { return nil }
        return active
    }
}

// MARK: - Reviewing an unrelated draft in a new chat

extension SessionModel {
    private struct PreviousChat {
        let id: UUID
        let agent: AgentInfo?
        // History can reopen the conversation by ID. Without it, preserve the
        // exact session and any older rows retained across a previous refresh.
        let session: ChatSessionService?
        let earlier: [Message]
    }

    var canReturnToPreviousChat: Bool { previousChat != nil }

    func openNewChat(draft: SessionDraft, for decision: Decision) -> SessionDraft? {
        guard canSubmitDraft, decision.offersNewChat, self.decision(for: draft) == decision,
              let chat, let id = metadata.id else { return nil }
        let keepSession = !client.supports(.history)
        let previous = PreviousChat(
            id: id, agent: selectedAgent, session: keepSession ? chat : nil,
            earlier: keepSession ? Array(messages.dropLast(chat.messages.value.count)) : []
        )
        assume(chatId: nil)
        previousChat = previous
        var transferred = SessionDraft()
        transferred.edit(draft.text, in: draftContext)
        return transferred
    }

    func returnToPreviousChat() {
        guard let previousChat else { return }
        self.previousChat = nil
        selectedAgent = previousChat.agent
        if let original = previousChat.session {
            assume(chatId: nil)
            setup(chat: original, earlier: previousChat.earlier)
        } else {
            assume(chatId: previousChat.id)
        }
    }

    private func releaseTemporarySession(after response: DexChatResponse) {
        // The server stamps the saved assistant message at the end of a
        // successful turn. A start frame or a bare completion is insufficient.
        guard previousChat?.session != nil,
              let reply = response.messages?.last, reply.role == .assistant,
              let id = reply.messageId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty, id != "00000000-0000-0000-0000-000000000000" else { return }
        previousChat = nil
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
        validation = nil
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
                } else if let result {
                    self.releaseTemporarySession(after: result)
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
        // Creation failed before the stream supplied a conversation ID.
        // A retry starts a fresh chat, so discard the unsaved local echo.
        if previousChat != nil, metadata.id == nil, messages.count == 1, messages.first?.isUserMessage == true {
            subscriptions.removeAll()
            chat = nil
            messages = []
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

    private func setup(chat: ChatSessionService, earlier: [Message]? = nil) {
        subscriptions.removeAll()
        self.chat = chat
        let earlier = earlier ?? Self.olderMessages(in: historyBeforeRefresh, before: chat.messages.value)
        chat.messages
            .sink { [weak self] current in
                // Older local rows are for display only. Routing follows the saved window.
                guard let self else { return }
                self.updatePendingOperation(in: current)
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
