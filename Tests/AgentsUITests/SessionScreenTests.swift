#if os(iOS)
import SwiftUI
import Testing
import AgentsClient
import AgentsModels
@testable import AgentsUI

@MainActor
struct SessionScreenTests {
    private func show(_ api: SessionAPI, policy: PendingChoicePolicy, bus: EventBus) async throws -> UIWindow {
        let screen = SessionScreen(api.client, pendingChoicePolicy: policy,
                                   agentAvatar: { EmptyView() }, emptySessionContent: { EmptyView() })
        return try await show(screen, api: api, bus: bus)
    }

    private func show(_ screen: some View, api: SessionAPI, bus: EventBus) async throws -> UIWindow {
        let host = UIHostingController(rootView: screen.environment(\.eventBus, bus))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
        try await waitForLayout(host.view) { input(in: host.view) != nil }
        bus.sendRequest(.chat(id: api.id))
        try await waitForLayout(host.view) { api.reads > 0 }
        return window
    }

    @Test func aCustomReplyClearsTheDraftAndRetiresTheResponder() async throws {
        let weather = ChatMessagePart(
            value: #"{"city":"Athens","temperature":29}"#,
            contentType: .clientFunction,
            name: "showWeather"
        )
        let api = SessionAPI(
            loads: [.init(messages: [Prompt.assistant(weather)])],
            turns: [.completed(Prompt.assistant(.plainText("Tomorrow"), id: "forecast"))]
        )
        var current: AgentsContentContext?
        let screen = SessionScreen(
            api.client,
            agentAvatar: { EmptyView() },
            emptySessionContent: { EmptyView() }
        )
        .agentsClientFunction(.showWeather) { report, context in
            Text(report.city)
                .onChange(of: context.responder != nil, initial: true) { current = context }
        }

        let window = try await show(screen, api: api, bus: EventBus())
        defer { window.isHidden = true }
        try await waitForLayout(window) { current?.responder != nil }
        #expect(current?.conversationID == api.id)
        let reply = try #require(current?.responder)
        let editor = try #require(input(in: window))
        editor.insertText("Unfinished draft")
        try await waitForLayout(window) { editor.text == "Unfinished draft" }
        #expect(api.sent.isEmpty)

        reply.send("Tomorrow?")
        try await waitForLayout(window) { !api.sent.isEmpty }
        try await waitForLayout(window) { current?.responder == nil }
        try await waitForLayout(window) { input(in: window)?.text.isEmpty == true }
        #expect(api.sent == [ChatRequest(text: "Tomorrow?")])
    }

    @Test func registeredOperationControlsTheComposerAndSendsThroughTheSession() async throws {
        struct Review: Decodable, Sendable {
            let number: Int
        }
        struct Answer: Encodable, Sendable {
            let approved: Bool
        }

        let operation: AgentOperation<Review, Answer> = "ReviewInvoice"
        let part = Prompt.part(operation.rawValue, #"{"data":{"number":42}}"#)
        let api = SessionAPI(
            loads: [.init(messages: [Prompt.assistant(part)])],
            turns: [.completed(Prompt.assistant(.plainText("Done"), id: "finished"))]
        )
        var current: AgentsOperationContext<Answer>?
        let screen = SessionScreen(
            api.client,
            agentAvatar: { EmptyView() },
            emptySessionContent: { EmptyView() }
        )
        .agentsOperation(operation, composer: .disabled) { review, context in
            Text("Review \(review.number)")
                .onChange(of: context.responder != nil, initial: true) { current = context }
        }
        .agentsOperation(operation) { _, _ in Text("Shadowed") }

        let window = try await show(screen, api: api, bus: EventBus())
        defer { window.isHidden = true }
        try await waitForLayout(window) { current?.responder != nil }
        let context = try #require(current)
        #expect(context.conversationID == api.id)
        #expect(context.role == .assistant)
        #expect(context.serverMessageID == "row")
        #expect(context.delivery == .complete)
        #expect(context.requestID == Prompt.id)
        #expect(input(in: window) == nil)
        #expect(api.sent.isEmpty)

        let responder = try #require(context.responder)
        responder.respond(.init(approved: true), displayText: "Approved")
        try await waitForLayout(window) { !api.sent.isEmpty }
        try await waitForLayout(window) { current?.responder == nil && input(in: window) != nil }
        let turn = try #require(api.sent.first)
        #expect(turn.parts?.map(\.requestId) == [Prompt.id, Prompt.id])
        #expect(turn.parts?.first?.value == "Approved")
        #expect(turn.parts?.last?.value == #"{"approved":true}"#)
    }

    @Test func builtInSelectionsKeepTheOriginalRequestAndAdvanceToCodeEntry() async throws {
        let payment = Prompt.part("PaymentRequest", #"""
        {"methods":["Card one","Card two","Card three","Card four","Card five","Card six"]}
        """#, id: "payment-2")
        let api = SessionAPI(
            loads: [.init(messages: [Prompt.assistant(Prompt.operation)])],
            turns: [
                .completed(Prompt.assistant(payment, id: "payment")),
                .completed(Prompt.assistant(Prompt.otp, id: "otp"))
            ]
        )

        var option: AgentsClient::Operation.Info?
        var operationContext: AgentsBuiltInOperationContext<AgentsClient::Operation.Info>?
        var paymentContext: AgentsBuiltInOperationContext<String>?
        var otpID: String?
        let screen = SessionScreen(
            api.client,
            agentAvatar: { EmptyView() },
            emptySessionContent: { EmptyView() }
        )
        .agentsOperation(.operationRequest) { request, context in
            Text("Pick a service")
                .onChange(of: context.responder != nil, initial: true) {
                    option = request.options.first
                    operationContext = context
                }
        }
        .agentsOperation(.paymentRequest) { request, context in
            Text(request.methods.joined(separator: ", "))
                .onChange(of: context.responder != nil, initial: true) { paymentContext = context }
        }
        .agentsOperation(.otpRequest) { request, context in
            Text(request.expirationDate).onAppear { otpID = context.requestID }
        }

        let window = try await show(screen, api: api, bus: EventBus())
        defer { window.isHidden = true }
        try await waitForLayout(window) { operationContext?.responder != nil }
        let operation = try #require(operationContext?.responder)
        let pickup = try #require(option)
        #expect(operationContext?.conversationID == api.id)
        #expect(operationContext?.serverMessageID == "row")
        #expect(operationContext?.role == .assistant)
        #expect(operationContext?.delivery == .complete)
        #expect(api.sent.isEmpty)

        operation.select(pickup)
        operation.select(pickup)
        try await waitForLayout(window) { operationContext?.responder == nil && paymentContext?.responder != nil }
        #expect(api.sent.count == 1)
        let first = try #require(api.sent.first?.parts)
        #expect(first.map(\.requestId) == [Prompt.id, Prompt.id])
        #expect(first.first?.value == "Service pickup")
        #expect(first.last?.value == #"{"selectedOperation":"PICKUP"}"#)

        let method = try #require(paymentContext?.responder)
        let editor = try #require(input(in: window))
        editor.insertText("car")
        try await waitForLayout(window) { hasSuggestions(in: window) }
        operation.select(pickup)
        method.select("Cheque")
        #expect(editor.text == "car")

        method.select("Card two")
        try await waitForLayout(window) {
            paymentContext?.responder == nil && otpID == Prompt.otp.requestId &&
                input(in: window)?.textContentType == .oneTimeCode
        }
        #expect(input(in: window)?.text.isEmpty == true)
        #expect(api.sent.count == 2)
        let second = try #require(api.sent.last?.parts)
        #expect(second.map(\.requestId) == ["payment-2", "payment-2"])
        #expect(second.first?.value == "Card two")
        #expect(second.last?.value == #"{"method":"Card two"}"#)
    }

    @Test func inactiveOrEmptyBuiltInChoicesRenderWithoutAResponder() async throws {
        let empty = Prompt.part("PaymentRequest", #"{"methods":[]}"#)
        let cases: [DexConversation] = [
            .init(messages: [Prompt.assistant(empty)]),
            .init(messages: [Prompt.assistant(Prompt.payment, Prompt.input)]),
            .init(messages: [Prompt.assistant(Prompt.payment), Prompt.assistant(Prompt.input, id: "later")]),
            .init(readOnly: true, messages: [Prompt.assistant(Prompt.payment)]),
            .init(usage: .init(questionsUsedCount: 1, questionsLimitCount: 1), messages: [Prompt.assistant(Prompt.payment)])
        ]

        for conversation in cases {
            let api = SessionAPI(loads: [conversation])
            var current: AgentsBuiltInOperationContext<String>?
            let screen = SessionScreen(
                api.client,
                agentAvatar: { EmptyView() },
                emptySessionContent: { EmptyView() }
            )
            .agentsOperation(.paymentRequest) { _, context in
                Text("Payment").onAppear { current = context }
            }

            let window = try await show(screen, api: api, bus: EventBus())
            defer { window.isHidden = true }
            try await waitForLayout(window) { current != nil }
            #expect(current?.responder == nil)
            #expect(api.sent.isEmpty)
        }
    }

    private func hasSuggestions(in window: UIWindow) -> Bool {
        views(in: window).compactMap { $0 as? UIScrollView }.contains {
            $0.bounds.width > 0 && $0.contentSize.width > $0.bounds.width
        }
    }

    @Test func customSuggestionsUseTheEditableComposerWithoutInvokingValidation() async throws {
        struct AddressRequest: Decodable, Sendable {
            let streets: [String]
        }
        let operation: AgentOperation<AddressRequest, String> = "ChooseAddress"
        let part = Prompt.part(operation.rawValue, #"""
        {"data":{"streets":["Baker Street","Baker Street North","Baker Street South","Baker Street West"]}}
        """#)
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(part)])])
        var validations = 0
        let screen = SessionScreen(
            api.client,
            agentAvatar: { EmptyView() },
            emptySessionContent: { EmptyView() }
        )
        .agentsOperation(
            operation,
            composer: .response(
                suggestions: { $0.streets },
                validate: { _, text in
                    validations += 1
                    return .valid(response: text, displayText: "Address selected")
                }
            )
        ) { _, _ in
            Text("Select an address")
        }

        let window = try await show(screen, api: api, bus: EventBus())
        defer { window.isHidden = true }
        let editor = try #require(input(in: window))
        #expect(!hasSuggestions(in: window))
        editor.insertText("bak")
        try await waitForLayout(window) { hasSuggestions(in: window) }
        editor.insertText("ery")
        try await waitForLayout(window) { !hasSuggestions(in: window) }
        #expect(editor.text == "bakery")
        #expect(validations == 0)
        #expect(api.sent.isEmpty)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func filteringChoicesShowsAndHidesSuggestionsWithoutSending(policy: PendingChoicePolicy) async throws {
        let methods = Prompt.part("PaymentRequest", #"""
        {"methods":["Card one","Card two","Card three","Card four","Card five","Card six"]}
        """#)
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(methods)])])
        let window = try await show(api, policy: policy, bus: EventBus())
        defer { window.isHidden = true }
        try await waitForLayout(window) { input(in: window) != nil }
        let editor = try #require(input(in: window))
        #expect(!hasSuggestions(in: window))
        editor.insertText("car")
        try await waitForLayout(window) { hasSuggestions(in: window) }
        editor.insertText("pet")
        try await waitForLayout(window) { !hasSuggestions(in: window) }
        #expect(editor.text == "carpet")
        #expect(api.sent.isEmpty)
    }

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func scrollingThePromptOffscreenKeepsTheComposerInCodeEntryMode(policy: PendingChoicePolicy) async throws {
        var history = (0..<30).map { Prompt.assistant(.plainText("Message \($0)"), id: "\($0)") }
        history.append(Prompt.assistant(Prompt.otp))
        let api = SessionAPI(loads: [.init(messages: history)])
        let bus = EventBus()
        let window = try await show(api, policy: policy, bus: bus)
        defer { window.isHidden = true }
        try await waitForLayout(window) { input(in: window)?.textContentType == .oneTimeCode }
        let scroll = try #require(views(in: window).compactMap { $0 as? UIScrollView }.first {
            $0.contentSize.height > $0.bounds.height
        })
        let editor = try #require(input(in: window))
        editor.insertText("001234")
        try await waitForLayout(window) { editor.text == "001234" }
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
        window.layoutIfNeeded()
        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        window.layoutIfNeeded()
        #expect(input(in: window)?.textContentType == .oneTimeCode)
        bus.sendRequest(.newChat)
        try await waitForLayout(window) {
            guard let editor = input(in: window) else { return false }
            return editor.textContentType != .oneTimeCode && editor.text.isEmpty
        }
        #expect(api.sent.isEmpty)
    }

    private func waitForLayout(_ view: UIView, sourceLocation: SourceLocation = #_sourceLocation,
                               until condition: () -> Bool) async throws {
        for _ in 0..<100 {
            view.layoutIfNeeded()
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    private func input(in view: UIView) -> UITextView? {
        views(in: view).compactMap { $0 as? UITextView }.first(where: \.isEditable)
    }

    private func views(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }
}
#endif
