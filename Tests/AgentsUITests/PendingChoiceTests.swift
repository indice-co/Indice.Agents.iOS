import Foundation
import Testing
import AgentsModels
import AgentsClient
@testable import AgentsUI

@MainActor
struct PendingChoiceTests {
    private let done = Prompt.assistant(.plainText("Done"), id: "saved-response")

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<2_000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        try #require(condition())
    }

    private func open(
        _ api: SessionAPI, history: Bool = false, policy: PendingChoicePolicy = .offerNewChat
    ) async throws -> SessionModel {
        let model = SessionModel(api.client(history: history), chatId: api.id, pendingChoicePolicy: policy)
        try await wait { model.isReady }
        return model
    }

    private func draft(_ text: String, for model: SessionModel) -> SessionDraft {
        var draft = SessionDraft()
        draft.edit(text, in: model.draftContext)
        return draft
    }

    private func offer(_ draft: SessionDraft, in model: SessionModel) throws -> SessionModel.Decision {
        let offer: SessionModel.Decision? = switch model.submit(draft: draft) {
        case .needsDecision(let decision) where decision.offersNewChat: decision
        default: nil
        }
        return try #require(offer)
    }

    @Test func currentChatIsTheDefaultAndPartialMatchesAreNotCompletedOnSend() async throws {
        #expect(AgentsHostConfiguration().pendingChoicePolicy == .sendInCurrentChat)
        #expect(AgentsHostConfiguration(pendingChoicePolicy: .offerNewChat).pendingChoicePolicy == .offerNewChat)
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(Prompt.operation)])], turns: [.completed(done)])
        let model = SessionModel(api.client, chatId: api.id)
        try await wait { model.isReady }
        let partial = draft(" pick ", for: model)
        #expect(model.suggestions(for: partial).count == 1)
        #expect(model.submit(draft: partial) == .started)
        try await wait { !model.isSending }
        #expect(api.sentTo == [api.id])
        #expect(api.sent.first?.parts?.last?.value == #"{"selectedOperation":"pick"}"#)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func tappingFillsButOnlyTheFinalEditedTextIsSent(policy: PendingChoicePolicy) async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(Prompt.payment)])], turns: [.completed(done)])
        let model = try await open(api, policy: policy)
        var input = draft("ca", for: model)
        let choices = model.suggestions(for: input)
        #expect(choices.map(\.choice.label) == ["Card", "Cash"])
        let first = try #require(choices.first)
        model.fill(first, draft: &input)
        #expect(input.text == "Card")
        #expect(model.suggestions(for: input).isEmpty)
        #expect(api.sent.isEmpty)
        input.edit(" Cash ", in: model.draftContext)
        model.fill(first, draft: &input)
        #expect(input.text == " Cash ")
        #expect(model.submit(draft: input) == .started)
        try await wait { !model.isSending }
        #expect(api.sent.count == 1)
        #expect(api.sent.first?.parts?.first?.value == "Cash")
        #expect(api.sent.first?.parts?.last?.value == #"{"method":"Cash"}"#)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func operationSuggestionsMatchLabelsAndCodesWithoutGuessing(policy: PendingChoicePolicy) async throws {
        let part = Prompt.part("OperationRequest", #"""
        {"supportedOperations":[
            {"operation":"OP1","operationDescription":"Delivery"},
            {"operation":"OP2","operationDescription":"Delivery"}
        ]}
        """#)
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])], turns: [.completed(done)])
        let model = try await open(api, policy: policy)
        var input = draft("Delivery", for: model)
        #expect(model.submit(draft: input) == .unchanged)
        #expect(model.streamError != nil)
        #expect(model.suggestions(for: input).map(\.choice.code) == ["OP1", "OP2"])
        input.edit(" p2 ", in: model.draftContext)
        let second = try #require(model.suggestions(for: input).first)
        model.fill(second, draft: &input)
        #expect(input.text == "Delivery")
        #expect(model.streamError == nil)
        #expect(api.sent.isEmpty)
        let nextPrompt = SessionDraft.Context(sessionID: model.sessionID, requestId: "next", kind: model.pendingOperation?.kind)
        #expect(input.suggestion(in: nextPrompt) == nil)
        #expect(model.submit(draft: input) == .started)
        try await wait { !model.isSending }
        #expect(api.sent.first?.parts?.first?.value == "Delivery")
        #expect(api.sent.first?.parts?.last?.value == #"{"selectedOperation":"OP2"}"#)
    }

    @Test func offerWaitsForExplicitActionAndRechecksTheDraftAndSession() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(Prompt.operation)])], turns: [.completed(done)])
        let model = try await open(api)
        var input = draft("pick", for: model)
        let previous = try offer(input, in: model)
        #expect(!previous.promptChanged)
        // Dismissing the dialog leaves the editable text and original question intact.
        #expect(input.text == "pick")
        #expect(model.pendingOperation?.requestId == Prompt.id)
        #expect(api.sent.isEmpty)
        input.edit("New question", in: model.draftContext)
        #expect(model.openNewChat(draft: input, for: previous) == nil)
        #expect(model.submit(draft: input, confirming: previous) == .unchanged)
        let current = try offer(input, in: model)
        #expect(model.submit(draft: input, confirming: current) == .started)
        try await wait { !model.isSending }
        #expect(api.sentTo == [api.id])
        #expect(api.sent.first?.parts?.last?.value == #"{"selectedOperation":"New question"}"#)
        #expect(model.openNewChat(draft: input, for: current) == nil)
        #expect(model.submit(draft: input, confirming: current) == .unchanged)
    }

    @Test func aChangedPromptAndUnmatchedTextUseOneDecision() async throws {
        let empty = Prompt.part("PaymentRequest", #"{"methods":[]}"#)
        let api = SessionAPI(loads: [.init(messages: [])], turns: [.completed(Prompt.assistant(empty)), .completed(done)])
        let model = try await open(api)
        #expect(model.submit(draft: draft("Hi", for: model)) == .started)
        let input = draft("Unlisted", for: model)
        try await wait { !model.isSending }
        #expect(model.suggestions(for: input).isEmpty)
        let combined = try offer(input, in: model)
        #expect(combined.promptChanged)
        #expect(model.submit(draft: input, confirming: combined) == .started)
        try await wait { !model.isSending }
        #expect(api.sentTo == [api.id, api.id])
        #expect(api.sent.last?.parts?.last?.value == #"{"method":"Unlisted"}"#)
    }

    @Test func onlyTheExplicitActionTransfersTheDraftAndReturningRestoresThePendingSession() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(Prompt.payment)])])
        let model = try await open(api)
        let original = model.pendingOperation
        let oldSession = model.sessionID
        let input = draft("  ca  ", for: model)
        let suggestion = try #require(model.suggestions(for: input).first)
        let decision = try offer(input, in: model)
        var moved = try #require(model.openNewChat(draft: input, for: decision))
        #expect(model.sessionID != oldSession)
        #expect(model.canReturnToPreviousChat)
        #expect(model.pendingOperation == nil)
        #expect(model.messages.isEmpty)
        #expect(moved.text == input.text)
        #expect(moved.origin == model.draftContext)
        #expect(moved.origin?.requestId == nil)
        #expect(model.submit(draft: input, confirming: decision) == .unchanged)
        model.fill(suggestion, draft: &moved)
        #expect(moved.text == input.text)
        model.returnToPreviousChat()
        #expect(!model.canReturnToPreviousChat)
        #expect(model.metadata.id == api.id)
        #expect(model.pendingOperation == original)
        #expect(model.submit(draft: moved) == .unchanged)
        #expect(model.openNewChat(draft: input, for: decision) == nil)
        #expect(api.reads == 1)
        #expect(api.sent.isEmpty)
    }

    @Test(arguments: [false, true])
    func confirmedFirstSendUsesFreshChatAndHistoryControlsReturn(history: Bool) async throws {
        let detail = DexConversation(messages: [Prompt.assistant(Prompt.future)])
        let api = SessionAPI(loads: [detail, detail], turns: [.completed(done)])
        let model = try await open(api, history: history)
        let input = draft("Question", for: model)
        let decision = try offer(input, in: model)
        var moved = try #require(model.openNewChat(draft: input, for: decision))
        #expect(api.sent.isEmpty)
        moved.edit("Edited question", in: model.draftContext)
        #expect(model.submit(draft: moved) == .started)
        try await wait { !model.isSending }
        #expect(api.sentTo == [nil])
        #expect(api.sent == [ChatRequest(text: "Edited question")])
        #expect(model.metadata.id == api.newID)
        #expect(model.canReturnToPreviousChat == history)
        model.returnToPreviousChat()
        try await wait { model.isReady }
        #expect(model.metadata.id == (history ? api.id : api.newID))
        #expect(model.pendingOperation?.requestId == (history ? Prompt.future.requestId : nil))
    }

    @Test func failedBlockedAndUncertainTurnsKeepTheOriginalSessionAvailable() async throws {
        let turns: [SessionAPI.Turn] = [
            .creationFailed, .limit, .interrupted, .completed(.init(messageId: nil, role: .assistant)),
            .completed(.init(messageId: "00000000-0000-0000-0000-000000000000", role: .assistant))
        ]
        for turn in turns {
            let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(Prompt.payment)])], turns: [turn])
            let model = try await open(api)
            let input = draft("Unrelated question", for: model)
            let decision = try offer(input, in: model)
            let moved = try #require(model.openNewChat(draft: input, for: decision))
            #expect(model.submit(draft: moved) == .started)
            try await wait { !model.isSending }
            #expect(model.canReturnToPreviousChat)
            model.returnToPreviousChat()
            #expect(model.canSubmit)
            #expect(model.pendingOperation?.requestId == Prompt.id)
            #expect(model.metadata.id == api.id)
            #expect(api.sentTo == [nil])
        }
    }

    @Test func resettingAnUnsentChatPreservesTheHiddenSessionButDropsTheDraft() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(Prompt.payment)])])
        let model = try await open(api)
        let input = draft("Question", for: model)
        let decision = try offer(input, in: model)
        let moved = try #require(model.openNewChat(draft: input, for: decision))
        model.assume(chatId: nil)
        #expect(model.submit(draft: moved) == .unchanged)
        #expect(model.canReturnToPreviousChat)
        model.returnToPreviousChat()
        #expect(!model.canReturnToPreviousChat)
        #expect(model.pendingOperation?.requestId == Prompt.id)
        #expect(api.sent.isEmpty)
    }

    @Test func retryingAfterCreationFailsDoesNotDuplicateTheLocalMessage() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(Prompt.payment)])],
                             turns: [.creationFailed, .completed(done)])
        let model = try await open(api)
        let input = draft("Question", for: model)
        let decision = try offer(input, in: model)
        let moved = try #require(model.openNewChat(draft: input, for: decision))
        #expect(model.submit(draft: moved) == .started)
        try await wait { !model.isSending }
        #expect(model.messages.isEmpty)
        #expect(model.canReturnToPreviousChat)
        let retry = try #require(model.takeRecoverableDraft())
        #expect(retry.text == "Question")
        #expect(model.submit(draft: retry) == .started)
        try await wait { !model.isSending }
        #expect(api.sentTo == [nil, nil])
        #expect(model.messages.filter(\.isUserMessage).count == 1)
        #expect(!model.canReturnToPreviousChat)
    }

    @Test func returningDuringTheFirstSendIgnoresTheCancelledSessionsCallbacks() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(Prompt.operation)])], turns: [.suspended])
        let model = try await open(api)
        let input = draft("Question", for: model)
        let decision = try offer(input, in: model)
        let moved = try #require(model.openNewChat(draft: input, for: decision))
        #expect(model.submit(draft: moved) == .started)
        try await wait { model.metadata.id == api.newID }
        #expect(model.isSending && model.canReturnToPreviousChat)
        model.returnToPreviousChat()
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(model.metadata.id == api.id)
        #expect(model.pendingOperation?.requestId == Prompt.id)
        #expect(model.canSubmit && model.streamError == nil)
        #expect(api.sent.count == 1)
    }

    @Test func aDraftStartedAtAnOTPRequestCannotMoveToAnotherChat() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(Prompt.otp)])],
                             turns: [.completed(Prompt.assistant(Prompt.payment))])
        let model = try await open(api)
        #expect(model.submit(draft: draft("1234", for: model)) == .started)
        let typedWhileSending = draft("001234", for: model)
        try await wait { !model.isSending }
        guard case .needsDecision(let decision) = model.submit(draft: typedWhileSending) else {
            Issue.record("Expected the changed prompt confirmation")
            return
        }
        #expect(!decision.offersNewChat)
        #expect(model.openNewChat(draft: typedWhileSending, for: decision) == nil)
        #expect(api.sent.count == 1)
    }
}
