#if os(iOS)
import SwiftUI
import Testing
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
