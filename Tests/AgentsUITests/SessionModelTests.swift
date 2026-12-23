import Combine
import Foundation
import Testing
import AgentsModels
import AgentsClient
@testable import AgentsUI

@MainActor
struct SessionModelTests {
    private let payment = Prompt.assistant(Prompt.payment)
    private let otp = Prompt.assistant(Prompt.otp, id: "otp-row")
    private let done = Prompt.assistant(.plainText("Done"), id: "finished")

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<2_000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        try #require(condition())
    }

    private func open(_ api: SessionAPI, policy: PendingChoicePolicy) async throws -> SessionModel {
        let model = SessionModel(api.client, chatId: api.id, pendingChoicePolicy: policy)
        try await wait { model.isReady }
        return model
    }

    private func draft(_ text: String, for model: SessionModel) -> SessionDraft {
        var draft = SessionDraft()
        draft.edit(text, in: model.draftContext)
        return draft
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func inlineSubmissionClearsOnceAndRejectsLateOrUnrelatedTaps(policy: PendingChoicePolicy) async throws {
        let row = Prompt.assistant(try .confirmation(.init()), Prompt.operation, Prompt.payment, try .multipleChoice(.init(options: ["X"])))
        let api = SessionAPI(loads: [.init(messages: [row, Prompt.user("Failed")])], turns: [.completed(otp)])
        let model = try await open(api, policy: policy)
        let message = try #require(model.messages.first)
        var text = draft("I need a receipt", for: model)
        var starts = 0
        let observation = model.sendStarted.sink {
            starts += 1
            text = SessionDraft()
        }
        defer { observation.cancel() }
        for index in [0, 1, 3] {
            #expect(model.responder(for: message.items[index], in: message.id) == nil)
        }
        let responder = try #require(model.responder(for: message.items[2], in: message.id))
        responder.response(withMessage: "X")
        responder.response(requestId: "old", value: .paymentRequest(method: "Card"))
        responder.response(requestId: Prompt.id, value: .paymentRequest(method: "Cheque"))
        #expect(text.text == "I need a receipt")
        #expect(starts == 0)
        responder.response(requestId: Prompt.id, value: .paymentRequest(method: "Card"))
        #expect(text.text.isEmpty)
        responder.response(requestId: Prompt.id, value: .paymentRequest(method: "Card"))
        text.edit("My next question", in: model.draftContext)
        try await wait { !model.isSending }
        responder.response(requestId: Prompt.id, value: .paymentRequest(method: "Card"))
        #expect(starts == 1)
        #expect(api.sent.count == 1)
        #expect(api.sent.first?.parts?.first?.value == "Card")
        #expect(text.text == "My next question")
        #expect(model.pendingOperation?.isOTP == true)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func draftChangesRequireFreshConfirmationAndOTPIsMaskedOnSendAndReload(policy: PendingChoicePolicy) async throws {
        let api = SessionAPI(loads: [.init(messages: [payment]), .init(messages: [otp, Prompt.user("Code sent"), done])],
                             turns: [.completed(otp), .completed(done)])
        let model = try await open(api, policy: policy)
        model.selectedAgent = AgentInfo(name: "operator")
        #expect(model.submit(draft: draft(" Card ", for: model)) == .started)
        var prepared = draft("I need a receipt", for: model)
        #expect(model.submit(draft: prepared) == .unchanged)
        try await wait { !model.isSending }
        guard case .needsDecision(let old) = model.submit(draft: prepared) else {
            Issue.record("Expected confirmation for the changed request")
            return
        }
        #expect(old.operation?.isOTP == true)
        #expect(prepared.text == "I need a receipt")
        #expect(api.sent.count == 1)
        prepared.edit(" 001234 ", in: model.draftContext)
        #expect(model.submit(draft: prepared, confirming: old) == .unchanged)
        guard case .needsDecision(let confirmed) = model.submit(draft: prepared) else {
            Issue.record("Expected a new decision after editing")
            return
        }
        #expect(model.submit(draft: prepared, confirming: confirmed) == .started)
        try await wait { !model.isSending }
        #expect(api.sent.count == 2)
        let request = try #require(api.sent.last)
        #expect(request.agentName == "operator")
        #expect(request.text == nil)
        let parts = try #require(request.parts)
        #expect(parts.map(\.requestId) == [Prompt.otp.requestId, Prompt.otp.requestId])
        #expect(parts.first?.value == "Code sent")
        let json = try #require(parts.last?.value)
        #expect(try APIJSON.decoder().decode(OtpResponse.self, from: Data(json.utf8)) == OtpResponse(challengeCode: "CH", otp: "001234"))
        #expect(model.messages.last(where: \.isUserMessage)?.text == "Code sent")
        #expect(model.submit(draft: prepared, confirming: confirmed) == .unchanged)
        model.assume(chatId: api.id)
        try await wait { model.isReady }
        #expect(model.messages.last(where: \.isUserMessage)?.text == "Code sent")
        #expect(model.pendingOperation == nil)
        #expect(model.submit(draft: prepared) == .unchanged)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func interruptionRefreshesOnceAndMergesOnlyOlderHistory(policy: PendingChoicePolicy) async throws {
        let earlier = Prompt.assistant(.plainText("Earlier"), id: "early")
        let initial = DexConversation(messages: [earlier, Prompt.user("Pay"), payment])
        let persisted = DexConversation(messages: [payment, Prompt.user("Card"), otp])
        let api = SessionAPI(loads: [initial, persisted], turns: [.interrupted])
        let model = try await open(api, policy: policy)
        #expect(model.submit(draft: draft("Card", for: model)) == .started)
        let next = draft("Fresh draft", for: model)
        try await wait { !model.isSending && model.isReady }
        #expect(api.reads == 2)
        #expect(api.sent.count == 1)
        #expect(model.pendingOperation?.isOTP == true)
        #expect(model.messages.map(\.text) == ["Earlier", "Pay", "", "Card", ""])
        #expect(model.messages.allSatisfy { $0.delivery == .complete })
        #expect(model.recoverableDraft == nil)
        guard case .needsDecision = model.submit(draft: next) else {
            Issue.record("A new OTP prompt must not consume the draft")
            return
        }
        #expect(api.sent.count == 1)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func failedRefreshKeepsDraftAndAnUnchangedRequestDoesNotPromptAgain(policy: PendingChoicePolicy) async throws {
        let detail = DexConversation(messages: [payment])
        let api = SessionAPI(loads: [detail, nil, detail], turns: [.interrupted, .completed(done)])
        let model = try await open(api, policy: policy)
        let row = try #require(model.messages.first)
        let responder = try #require(model.responder(for: row.items[0], in: row.id))
        responder.response(requestId: Prompt.id, value: .paymentRequest(method: "Card"))
        let next = draft("Cash", for: model)
        try await wait { model.needsRefresh }
        #expect(!model.canSubmit)
        #expect(model.submit(draft: next) == .unchanged)
        #expect(model.messages.first?.id == row.id)
        #expect(api.reads == 2)
        #expect(api.sent.count == 1)
        model.retryRefresh()
        model.retryRefresh()
        try await wait { model.isReady }
        responder.response(requestId: Prompt.id, value: .paymentRequest(method: "Card"))
        #expect(!model.isSending)
        #expect(model.submit(draft: next) == .started)
        try await wait { !model.isSending }
        #expect(api.sent.count == 2)
        #expect(api.sent.last?.parts?.first?.value == "Cash")
        #expect(api.reads == 3)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func stopReconcilesPendingOperationWithoutReplayingTheAnswer(policy: PendingChoicePolicy) async throws {
        let api = SessionAPI(loads: [.init(messages: [payment]), .init(messages: [done])], turns: [.suspended])
        let model = try await open(api, policy: policy)
        #expect(model.submit(draft: draft("Card", for: model)) == .started)
        try await wait { !api.sent.isEmpty }
        model.stop()
        try await wait { !model.isSending && model.isReady }
        #expect(api.reads == 2)
        #expect(api.sent.count == 1)
        #expect(model.pendingOperation == nil)
        #expect(model.streamError == nil)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func switchingChatsIgnoresOldSendsAndNeverTransfersDraft(policy: PendingChoicePolicy) async throws {
        let api = SessionAPI(loads: [.init(messages: [otp])], turns: [.suspended])
        let model = try await open(api, policy: policy)
        let code = draft("001234", for: model)
        #expect(model.submit(draft: code) == .started)
        try await wait { api.sent.count == 1 }
        model.assume(chatId: nil)
        #expect(model.isReady && !model.isSending)
        #expect(model.submit(draft: code) == .unchanged)
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(model.pendingOperation == nil)
        #expect(model.messages.isEmpty)
        #expect(model.metadata.id == nil)
        #expect(api.reads == 1)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func aLateRefreshCannotReplaceTheNewConversation(policy: PendingChoicePolicy) async throws {
        let api = SessionAPI(loads: [.init(messages: [payment]), .init(messages: [otp])], turns: [.interrupted]) {
            // Return a valid response even after cancellation to model an in-flight GET.
            try? await Task.sleep(nanoseconds: 20_000_000_000)
        }
        let model = try await open(api, policy: policy)
        #expect(model.submit(draft: draft("Cash", for: model)) == .started)
        try await wait { api.reads == 2 }
        #expect(!model.canSubmit)
        model.assume(chatId: nil)
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(model.messages.isEmpty)
        #expect(model.metadata.id == nil)
        #expect(model.pendingOperation == nil)
        #expect(model.canSubmit)
        #expect(!model.needsRefresh)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func aFirstPromptArrivingMidDraftRequiresConfirmation(policy: PendingChoicePolicy) async throws {
        let api = SessionAPI(loads: [.init(messages: [])], turns: [.completed(payment), .completed(done)])
        let model = try await open(api, policy: policy)
        #expect(model.submit(draft: draft("Start", for: model)) == .started)
        let prepared = draft("Card", for: model)
        try await wait { !model.isSending }
        guard case .needsDecision(let confirm) = model.submit(draft: prepared) else {
            Issue.record("Expected to confirm a draft started before the first operation")
            return
        }
        #expect(api.sent.count == 1)
        #expect(model.submit(draft: prepared, confirming: confirm) == .started)
        try await wait { !model.isSending }
        #expect(api.sent.last?.parts?.first?.requestId == Prompt.payment.requestId)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func readOnlyInvalidAndExhaustedSessionsBlockBothSubmissionPaths(policy: PendingChoicePolicy) async throws {
        let cases: [DexConversation] = [
            .init(readOnly: true, messages: [payment]),
            .init(usage: .init(questionsUsedCount: 5, questionsLimitCount: 5), messages: [payment]),
            .init(messages: [Prompt.assistant(Prompt.payment, Prompt.part("OtpRequest", "{}"))])
        ]
        for detail in cases {
            let api = SessionAPI(loads: [detail])
            let model = try await open(api, policy: policy)
            #expect(model.blockedReason != nil)
            #expect(model.submit(draft: draft("Card", for: model)) == .unchanged)
            let row = try #require(model.messages.last)
            #expect(model.responder(for: row.items[0], in: row.id) == nil)
            #expect(api.sent.isEmpty)
        }
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func limitRejectionRemovesLocalEchoAndNeverRestoresAnOTP(policy: PendingChoicePolicy) async throws {
        for row in [payment, otp] {
            let api = SessionAPI(loads: [.init(messages: [row])], turns: [.limit])
            let model = try await open(api, policy: policy)
            let isOTP = model.pendingOperation?.isOTP == true
            #expect(model.submit(draft: draft(isOTP ? "001234" : "Card", for: model)) == .started)
            try await wait { !model.isSending }
            #expect(model.metadata.limitReached)
            #expect(!model.canSubmit)
            #expect(model.messages.map(\.value) == [row])
            #expect(model.takeRecoverableDraft()?.text == (isOTP ? nil : "Card"))
            #expect(api.reads == 1)
        }
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func sessionBecomingReadOnlyRefreshesAndBlocksRetry(policy: PendingChoicePolicy) async throws {
        let api = SessionAPI(loads: [.init(messages: [payment]), .init(readOnly: true, messages: [payment])], turns: [.readOnly])
        let model = try await open(api, policy: policy)
        #expect(model.submit(draft: draft("Card", for: model)) == .started)
        try await wait { model.isReady && !model.isSending }
        #expect(model.metadata.readOnly)
        #expect(!model.canSubmit)
        #expect(api.reads == 2)
        #expect(model.messages.map(\.value) == [payment])
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func noRequestAndUnknownRequestsUsePlainTextAndOrdinaryControlsStillWork(policy: PendingChoicePolicy) async throws {
        let initial = Prompt.assistant(try .confirmation(.init()))
        let api = SessionAPI(loads: [.init(messages: [initial])],
                             turns: [.completed(Prompt.assistant(Prompt.future)), .completed(done), .completed(done)])
        let model = try await open(api, policy: policy)
        let row = try #require(model.messages.first)
        let responder = try #require(model.responder(for: row.items[0], in: row.id))
        responder.response(withMessage: "Yes")
        try await wait { !model.isSending }
        responder.response(withMessage: "Yes")
        let unknown = draft(" Unknown ", for: model)
        if policy == .offerNewChat {
            guard case .needsDecision(let decision) = model.submit(draft: unknown) else {
                Issue.record("An unfamiliar request must offer a new chat")
                return
            }
            #expect(decision.offersNewChat)
            #expect(api.sent.count == 1)
            #expect(model.submit(draft: unknown, confirming: decision) == .started)
        } else {
            #expect(model.submit(draft: unknown) == .started)
        }
        try await wait { !model.isSending }
        #expect(model.submit(draft: draft(" Hi ", for: model)) == .started)
        try await wait { !model.isSending }
        #expect(api.sent == [ChatRequest(text: "Yes"), ChatRequest(text: "Unknown"), ChatRequest(text: "Hi")])
    }

    @Test func customRepliesRequireAnActiveUnblockedAssistantMessage() async throws {
        let part = ChatMessagePart(value: "{}", contentType: "application/vnd.example.invoice+json")
        let card = Prompt.assistant(part)
        let conversations: [DexConversation] = [
            .init(readOnly: true, messages: [card]),
            .init(usage: .init(questionsUsedCount: 1, questionsLimitCount: 1), messages: [card]),
            .init(messages: [card, done]),
            .init(messages: [card, Prompt.user("Answer")]),
            .init(messages: [Prompt.assistant(.init(value: #"{"options":[]}"#, contentType: .multipleChoice))]),
            .init(messages: [Prompt.assistant(part, Prompt.otp)]),
            .init(messages: [Prompt.assistant(part, Prompt.future)])
        ]

        for conversation in conversations {
            let api = SessionAPI(loads: [conversation])
            let model = try await open(api, policy: .sendInCurrentChat)
            let row = try #require(model.messages.first)
            #expect(model.contentResponder(for: row.items[0], in: row.id) == nil)
            #expect(api.sent.isEmpty)
        }
    }

    @Test func customReplySendsOrdinaryTextOnceAndRejectsStaleControls() async throws {
        let card = Prompt.assistant(.init(value: "{}", contentType: .clientFunction, name: "showScore"))
        let api = SessionAPI(loads: [.init(messages: [card])], turns: [.completed(done)])
        let model = try await open(api, policy: .offerNewChat)
        model.selectedAgent = AgentInfo(name: "operator")

        let row = try #require(model.messages.first)
        let reply = try #require(model.contentResponder(for: row.items[0], in: row.id))
        var started = 0
        let token = model.sendStarted.sink { started += 1 }
        defer { token.cancel() }

        reply.send("   ")
        reply.send(String(repeating: "a", count: 2_001))
        reply.send(String(repeating: "🌦", count: 1_001))
        #expect(started == 0)

        reply.send("Show details")
        #expect(model.contentResponder(for: row.items[0], in: row.id) == nil)
        reply.send("Duplicate")
        try await wait { !model.isSending }
        reply.send("Too late")
        #expect(started == 1)
        #expect(api.sent == [ChatRequest(text: "Show details", agentName: "operator")])
        #expect(api.sentTo == [api.id])

        let latest = try #require(model.messages.last)
        let stale = try #require(model.contentResponder(for: latest.items[0], in: latest.id))
        model.assume(chatId: nil)
        stale.send("Wrong session")
        #expect(!model.isSending)
        #expect(api.sent.count == 1)
    }

    @Test(arguments: [
        ChatMessagePart(value: #"{"options":["Yes","No"]}"#, contentType: .multipleChoice),
        ChatMessagePart(value: "{}", contentType: .confirmation)
    ])
    func overriddenChoicesStillValidateTheOriginalOptions(_ part: ChatMessagePart) async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])], turns: [.completed(done)])
        let model = try await open(api, policy: .sendInCurrentChat)
        let row = try #require(model.messages.first)
        let reply = try #require(model.contentResponder(for: row.items[0], in: row.id))

        reply.send("Other")
        #expect(!model.isSending)
        reply.send("Yes")
        try await wait { !model.isSending }
        #expect(api.sent == [ChatRequest(text: "Yes")])
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func fullWorkflowWithAnOTPRetryUsesEachNewCheckpoint(policy: PendingChoicePolicy) async throws {
        var retry = Prompt.otp
        retry.requestId = "otp:retry"
        retry.value = #"{"challengeCode":"second","expirationDate":"2020-01-01T00:00:00Z"}"#
        let sequence = [Prompt.operation, Prompt.input, Prompt.challenge, Prompt.otp, retry, Prompt.payment]
        let replies: [SessionAPI.Turn] = sequence.enumerated().map { index, part in
            .completed(Prompt.assistant(part, id: "row-\(index)"))
        }
        let api = SessionAPI(loads: [.init(messages: [])], turns: replies + [.completed(done)])
        let model = try await open(api, policy: policy)
        for answer in ["Start", "Service pickup", "C-1", "Yes", "0000", "0123", "Card"] {
            #expect(model.submit(draft: draft(answer, for: model)) == .started)
            try await wait { !model.isSending }
        }
        let sent = api.sent
        #expect(sent.dropFirst().map { $0.parts?.last?.requestId } == sequence.map(\.requestId))
        #expect(model.messages.filter(\.isUserMessage).map(\.text) == [
            "Start", "Service pickup", "C-1", "Yes", "Code sent", "Code sent", "Card"
        ])
        let json = try #require(sent.dropLast().last?.parts?.last?.value)
        let answer = try APIJSON.decoder().decode(OtpResponse.self, from: Data(json.utf8))
        #expect(answer == OtpResponse(challengeCode: "second", otp: "0123"))
        #expect(model.pendingOperation == nil)
    }
}
