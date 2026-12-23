import Foundation
import Testing
import AgentsClient
import AgentsModels
@testable import AgentsUI

@MainActor
struct OperationComposerTests {
    private struct Request: Decodable, Sendable {
        let cities: [String]
    }

    private struct Response: Encodable, Sendable {
        let index: Int
    }

    private typealias Operation = AgentOperation<Request, Response>
    private let operation: Operation = "ChooseCity"
    private let part = Prompt.part(
        "ChooseCity",
        #"{"data":{"cities":["Athens","Patras","Thessaloniki","Athens","  "]}}"#,
        id: "city:checkpoint"
    )
    private let done = Prompt.assistant(.plainText("Saved"), id: "finished")

    private func configure(_ model: SessionModel, _ composer: Operation.Composer) {
        model.configureOperations([operation.rawValue: OperationContract(operation, composer: composer)])
    }

    private func open(
        _ api: SessionAPI,
        policy: PendingChoicePolicy = .offerNewChat,
        composer: Operation.Composer
    ) async throws -> SessionModel {
        let model = SessionModel(api.client, chatId: api.id, pendingChoicePolicy: policy)
        configure(model, composer)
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

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func onlySendValidatesTheFinalEditedText(policy: PendingChoicePolicy) async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])], turns: [.completed(done)])
        var inputs: [String] = []
        var suggestionCalls = 0
        let model = try await open(api, policy: policy, composer: .response(
            suggestions: { request in
                suggestionCalls += 1
                return request.cities
            },
            validate: { request, text in
                inputs.append(text)
                guard let index = request.cities.firstIndex(of: text) else {
                    return .invalid("Choose a city.")
                }
                return .valid(response: .init(index: index), displayText: "City selected")
            }
        ))
        model.selectedAgent = AgentInfo(name: "operator")

        var draft = SessionDraft()
        draft.edit("  aT ", in: model.draftContext)
        let choices = model.suggestions(for: draft)
        #expect(choices.map(\.choice.label) == ["Athens", "Patras"])
        let first = try #require(choices.first)
        model.fill(first, draft: &draft)
        #expect(draft.text == "Athens")
        #expect(model.suggestions(for: draft).isEmpty)

        draft.edit(" Patras ", in: model.draftContext)
        model.fill(first, draft: &draft)
        #expect(draft.text == " Patras ")
        #expect(inputs.isEmpty)
        #expect(suggestionCalls == 1)
        #expect(api.sent.isEmpty)

        #expect(model.submit(draft: draft) == .started)
        #expect(model.submit(draft: draft) == .unchanged)
        try await waitForSession(model)
        #expect(inputs == ["Patras"])
        #expect(api.sent.count == 1)
        let turn = try #require(api.sent.first)
        #expect(turn.agentName == "operator")
        #expect(turn.text == nil)
        #expect(turn.parts == [
            .plainText("City selected", requestId: part.requestId),
            .init(value: #"{"index":1}"#, contentType: .functionCallResponse, requestId: part.requestId)
        ])
        #expect(model.messages.last(where: \.isUserMessage)?.text == "City selected")
        #expect(model.pendingOperation == nil)
    }

    @Test func invalidInputKeepsTheDraftAndEditingClearsFeedbackWithoutValidation() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])], turns: [.completed(done)])
        var inputs: [String] = []
        let model = try await open(api, composer: .response { request, text in
            inputs.append(text)
            guard let index = request.cities.firstIndex(of: text) else {
                return .invalid("Unknown city")
            }
            return .valid(response: .init(index: index), displayText: text)
        })

        var draft = SessionDraft()
        draft.edit("   ", in: model.draftContext)
        #expect(model.submit(draft: draft) == .unchanged)
        draft.edit("Ath", in: model.draftContext)
        #expect(model.suggestions(for: draft).isEmpty)
        #expect(inputs.isEmpty)

        #expect(model.submit(draft: draft) == .unchanged)
        #expect(model.validationMessage(for: draft) == "Unknown city")
        #expect(draft.text == "Ath")
        #expect(api.sent.isEmpty)
        #expect(!model.isSending)
        #expect(model.streamError == nil)

        draft.edit("Athens", in: model.draftContext)
        #expect(model.validationMessage(for: draft) == nil)
        #expect(inputs == ["Ath"])
        #expect(model.submit(draft: draft) == .started)
        try await waitForSession(model)
        #expect(inputs == ["Ath", "Athens"])
        #expect(api.sent.first?.parts?.first?.value == "Athens")
    }

    @Test func fillingASuggestionAndChangingRequestsRetireValidationErrors() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])])
        let model = try await open(api, composer: .response(
            suggestions: { $0.cities },
            validate: { _, _ in .invalid("Try again") }
        ))
        var draft = SessionDraft()
        draft.edit("Pat", in: model.draftContext)
        #expect(model.submit(draft: draft) == .unchanged)
        let suggestion = try #require(model.suggestions(for: draft).first)
        model.fill(suggestion, draft: &draft)
        #expect(model.validationMessage(for: draft) == nil)
        #expect(draft.text == "Patras")
        #expect(model.submit(draft: draft) == .unchanged)
        #expect(model.validationMessage(for: draft) == "Try again")

        configure(model, .ordinaryMessages)
        #expect(model.validationMessage(for: draft) == nil)
        #expect(model.suggestions(for: draft).isEmpty)
        configure(model, .response { _, _ in .invalid("New validation") })
        #expect(model.submit(draft: draft) == .unchanged)
        #expect(model.validationMessage(for: draft) == "New validation")
        model.assume(chatId: nil)
        #expect(model.validationMessage(for: draft) == nil)
        #expect(model.submit(draft: draft) == .unchanged)
        #expect(api.sent.isEmpty)
    }

    @Test func aChangedPromptRequiresConfirmationBeforeValidation() async throws {
        let api = SessionAPI(
            loads: [.init(messages: [])],
            turns: [.completed(Prompt.assistant(part)), .completed(done)]
        )
        var inputs: [String] = []
        let model = try await open(api, composer: .response { _, text in
            inputs.append(text)
            return .valid(response: .init(index: 0), displayText: text)
        })
        var initial = SessionDraft()
        initial.edit("Start", in: model.draftContext)
        #expect(model.submit(draft: initial) == .started)

        var draft = SessionDraft()
        draft.edit("Athens", in: model.draftContext)
        try await waitForSession(model)
        guard case .needsDecision(let decision) = model.submit(draft: draft) else {
            Issue.record("The existing draft needs confirmation")
            return
        }
        #expect(decision.promptChanged)
        #expect(!decision.offersNewChat)
        #expect(inputs.isEmpty)
        #expect(model.submit(draft: draft, confirming: decision) == .started)
        try await waitForSession(model)
        #expect(inputs == ["Athens"])
        #expect(api.sent.last?.parts?.last?.requestId == part.requestId)
    }

    @Test func refreshedCallbacksUseCurrentDataWithoutChangingTheDraftDestination() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])], turns: [.completed(done)])
        let model = try await open(api, composer: .response(
            suggestions: { _ in ["Athens"] },
            validate: { _, _ in .invalid("Previous rule") }
        ))
        var draft = SessionDraft()
        draft.edit("a", in: model.draftContext)
        let original = try #require(model.suggestions(for: draft).first)

        configure(model, .response(
            suggestions: { _ in ["Patras"] },
            validate: { _, text in .valid(response: .init(index: 1), displayText: text) }
        ))
        model.fill(original, draft: &draft)
        #expect(draft.text == "a")
        let current = try #require(model.suggestions(for: draft).first)
        model.fill(current, draft: &draft)
        #expect(draft.text == "Patras")
        #expect(model.submit(draft: draft) == .started)
        try await waitForSession(model)
        #expect(api.sent.first?.parts?.last?.value == #"{"index":1}"#)
    }

    @Test func aDraftStartedDuringAStructuredTurnCannotSilentlyBecomePlainText() async throws {
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])], turns: [.completed(done)])
        let model = try await open(api, composer: .response { _, _ in
            .valid(response: .init(index: 0), displayText: "City selected")
        })
        var original = SessionDraft()
        original.edit("Athens", in: model.draftContext)
        #expect(model.submit(draft: original) == .started)
        var next = SessionDraft()
        next.edit("Private", in: model.draftContext)
        try await waitForSession(model)

        guard case .needsDecision(let decision) = model.submit(draft: next) else {
            Issue.record("A structured answer must not become visible text without confirmation")
            return
        }
        #expect(decision.promptChanged)
        #expect(!decision.offersNewChat)
        #expect(api.sent.count == 1)
    }

    @Test func unavailableAndBlockedRequestsNeverValidateOrSend() async throws {
        let row = Prompt.assistant(part)
        let malformed = Prompt.assistant(Prompt.part(operation.rawValue, #"{"data":{}}"#))
        let conversations: [DexConversation] = [
            .init(messages: [malformed]),
            .init(readOnly: true, messages: [row]),
            .init(usage: .init(questionsUsedCount: 1, questionsLimitCount: 1), messages: [row])
        ]
        for conversation in conversations {
            let api = SessionAPI(loads: [conversation])
            let model = try await open(api, composer: .response(
                suggestions: { $0.cities },
                validate: { _, _ in
                    Issue.record("A blocked operation must never validate")
                    return .invalid("Blocked")
                }
            ))
            var draft = SessionDraft()
            draft.edit("Ath", in: model.draftContext)
            #expect(model.suggestions(for: draft).isEmpty)
            #expect(model.submit(draft: draft) == .unchanged)
            #expect(model.validationMessage(for: draft) == nil)
            #expect(api.sent.isEmpty)
        }
    }

    @Test func interruptedSubmissionRefreshesWithoutRevalidatingOrResending() async throws {
        let original = DexConversation(messages: [Prompt.assistant(part)])
        let api = SessionAPI(loads: [original, original], turns: [.interrupted])
        var validations = 0
        let model = try await open(api, composer: .response { _, text in
            validations += 1
            return .valid(response: .init(index: 0), displayText: text)
        })
        var draft = SessionDraft()
        draft.edit("Athens", in: model.draftContext)
        #expect(model.submit(draft: draft) == .started)
        try await waitForSession(model)
        #expect(api.reads == 2)
        #expect(api.sent.count == 1)
        #expect(validations == 1)
        #expect(model.takeRecoverableDraft()?.text == "Athens")
    }

    @Test func anUnencodableAnswerCannotFallBackToAnOrdinaryMessage() async throws {
        let operation: AgentOperation<Request, Double> = "ChooseCity"
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])])
        let model = SessionModel(api.client, chatId: api.id)
        model.configureOperations([
            operation.rawValue: OperationContract(operation, composer: .response { _, _ in
                .valid(response: .nan, displayText: "City selected")
            })
        ])
        try await waitForSession(model)
        var draft = SessionDraft()
        draft.edit("Private", in: model.draftContext)
        #expect(model.submit(draft: draft) == .unchanged)
        #expect(!model.isSending)
        #expect(model.streamError == nil)
        #expect(model.validationMessage(for: draft) == nil)
        #expect(api.sent.isEmpty)
    }
}
