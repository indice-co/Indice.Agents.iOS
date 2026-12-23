import Foundation
import Testing
import AgentsClient
import AgentsModels
@testable import AgentsUI

@MainActor
struct CustomOperationTests {
    private struct AmountRequest: Decodable, Sendable {
        let amount: Double
    }

    private struct AmountResponse: Encodable, Sendable {
        let confirmed: Double
    }

    private typealias Operation = AgentOperation<AmountRequest, AmountResponse>
    private typealias Responder = AgentsOperationContext<AmountResponse>.Responder

    private let operation: Operation = "ConfirmAmount"
    private let part = Prompt.part("ConfirmAmount", #"{"data":{"amount":99}}"#)
    private let done = Prompt.assistant(.plainText("Done"), id: "finished")

    private func contracts(_ composer: Operation.Composer) -> [String: OperationContract] {
        [operation.rawValue: OperationContract(operation, composer: composer)]
    }

    private func open(
        _ api: SessionAPI,
        composer: Operation.Composer = .disabled,
        policy: PendingChoicePolicy = .sendInCurrentChat
    ) async throws -> SessionModel {
        let model = SessionModel(api.client, chatId: api.id, pendingChoicePolicy: policy)
        model.configureOperations(contracts(composer))
        try await waitForSession(model)
        return model
    }

    private func waitForSession(_ model: SessionModel) async throws {
        for _ in 0..<2_000 {
            if model.isReady && !model.isSending { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        try #require(model.isReady && !model.isSending)
    }

    private func responder(
        _ model: SessionModel,
        row: Int = 0,
        item: Int = 0,
        composer: Operation.Composer = .disabled
    ) throws -> Responder? {
        let message = model.messages[row]
        let source = message.items[item]
        guard case .custom(let part) = source.content else { return nil }
        let registration = model.registration(
            for: source,
            in: message.id,
            contract: OperationContract(operation, composer: composer)
        )
        return try registration?.responder(for: operation.decode(part))
    }

    @Test func disabledComposerAllowsOnlyTheCurrentStructuredReply() async throws {
        let row = Prompt.assistant(part, part, .plainText("Confirm the amount"))
        let api = SessionAPI(
            loads: [.init(messages: [Prompt.assistant(part, id: "earlier"), row])],
            turns: [.completed(done)]
        )
        let model = try await open(api, policy: .offerNewChat)
        model.selectedAgent = AgentInfo(name: "operator")

        #expect(model.canSubmit)
        #expect(!model.canSubmitDraft)
        #expect(try responder(model) == nil)
        #expect(try responder(model, row: 1) == nil)
        #expect(model.contentResponder(for: model.messages[1].items[2], in: model.messages[1].id) == nil)
        let reply = try #require(try responder(model, row: 1, item: 1))

        var starts = 0
        let token = model.sendStarted.sink { starts += 1 }
        defer { token.cancel() }
        var draft = SessionDraft()
        draft.edit("Unrelated question", in: model.draftContext)
        #expect(model.submit(draft: draft) == .unchanged)
        reply.respond(.init(confirmed: .infinity), displayText: "Invalid answer")
        reply.respond(.init(confirmed: 99), displayText: "  ")
        #expect(starts == 0)
        #expect(api.sent.isEmpty)

        reply.respond(.init(confirmed: 99), displayText: "Confirmed")
        reply.respond(.init(confirmed: 99), displayText: "Duplicate")
        #expect(try responder(model, row: 1, item: 1) == nil)
        try await waitForSession(model)
        reply.respond(.init(confirmed: 99), displayText: "Late")

        #expect(starts == 1)
        #expect(api.sentTo == [api.id])
        let expected = try operation.decode(part).response(
            .init(confirmed: 99),
            displayText: "Confirmed",
            agentName: "operator"
        )
        #expect(api.sent == [expected])
        #expect(model.messages.last(where: \.isUserMessage)?.text == "Confirmed")
        #expect(model.canSubmitDraft)
        #expect(model.pendingOperation == nil)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func ordinaryMessagesRetainThePendingChoicePolicy(policy: PendingChoicePolicy) async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])], turns: [.completed(done)])
        let model = try await open(api, composer: .ordinaryMessages, policy: policy)
        #expect(model.canSubmitDraft)
        #expect(try responder(model, composer: .ordinaryMessages) != nil)

        var draft = SessionDraft()
        draft.edit("Question", in: model.draftContext)
        let result = model.submit(draft: draft)
        if policy == .offerNewChat {
            guard case .needsDecision(let decision) = result else {
                Issue.record("Ordinary messages should respect the new chat policy")
                return
            }
            #expect(decision.offersNewChat)
            #expect(model.submit(draft: draft, confirming: decision) == .started)
        } else {
            #expect(result == .started)
        }
        try await waitForSession(model)
        #expect(api.sent == [ChatRequest(text: "Question")])
    }

    @Test func malformedRegisteredRequestBlocksBothKindsOfSubmissionWithoutMountingAView() async throws {
        let malformed = Prompt.part("ConfirmAmount", #"{"data":{"amount":"wrong"}}"#)
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(Prompt.payment, malformed)])])
        let model = try await open(api, composer: .ordinaryMessages)
        #expect(model.pendingOperation?.kind == .unavailable)
        #expect(!model.canSubmit)
        var draft = SessionDraft()
        draft.edit("Card", in: model.draftContext)
        #expect(model.submit(draft: draft) == .unchanged)
        #expect(model.responder(for: model.messages[0].items[0], in: model.messages[0].id) == nil)

        model.configureOperations([:])
        #expect(model.pendingOperation?.kind == .unknown(malformed))
        #expect(model.canSubmitDraft)
        #expect(api.sent.isEmpty)
    }

    @Test func changingTheRegistrationOrSessionRetiresCapturedResponders() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])])
        let model = try await open(api)
        let old = try #require(try responder(model))
        model.configureOperations(contracts(.ordinaryMessages))
        #expect(model.canSubmitDraft)
        model.configureOperations(contracts(.disabled))
        old.respond(.init(confirmed: 99), displayText: "Old")
        #expect(!model.isSending)

        let current = try #require(try responder(model))
        model.assume(chatId: nil)
        current.respond(.init(confirmed: 99), displayText: "Stale")
        #expect(!model.isSending)
        #expect(api.sent.isEmpty)
    }

    @Test func readOnlyAndLimitedSessionsHaveNoResponder() async throws {
        let row = Prompt.assistant(part)
        let conversations: [DexConversation] = [
            .init(readOnly: true, messages: [row]),
            .init(usage: .init(questionsUsedCount: 1, questionsLimitCount: 1), messages: [row])
        ]
        for conversation in conversations {
            let api = SessionAPI(loads: [conversation])
            let model = try await open(api)
            #expect(try responder(model) == nil)
            #expect(!model.canSubmitDraft)
        }
    }

    @Test func interruptionReloadsThePendingRequestWithoutReplayingTheAnswer() async throws {
        let detail = DexConversation(messages: [Prompt.assistant(part)])
        let api = SessionAPI(loads: [detail, detail], turns: [.interrupted, .completed(done)])
        let model = try await open(api)
        let original = try #require(try responder(model))
        original.respond(.init(confirmed: 99), displayText: "First")
        try await waitForSession(model)
        #expect(api.reads == 2)
        #expect(api.sent.count == 1)
        original.respond(.init(confirmed: 99), displayText: "Stale")
        #expect(!model.isSending)

        let fresh = try #require(try responder(model))
        fresh.respond(.init(confirmed: 99), displayText: "Retry")
        try await waitForSession(model)
        #expect(api.sent.map { $0.parts?.first?.value } == ["First", "Retry"])
        #expect(model.pendingOperation == nil)
    }
}
