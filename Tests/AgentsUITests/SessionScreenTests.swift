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

    @Test(arguments: [PendingChoicePolicy.sendInCurrentChat, .offerNewChat])
    func filteringChoicesShowsAndHidesSuggestionsWithoutSending(policy: PendingChoicePolicy) async throws {
        let methods = Prompt.part("PaymentRequest", #"""
        {"methods":["Card one","Card two","Card three","Card four","Card five","Card six"]}
        """#)
        let api = SessionAPI(loads: [.init(messages: [Prompt.assistant(methods)])])
        let window = try await show(api, policy: policy, bus: EventBus())
        defer { window.isHidden = true }
        func hasSuggestions() -> Bool {
            views(in: window).compactMap { $0 as? UIScrollView }.contains {
                $0.bounds.width > 0 && $0.contentSize.width > $0.bounds.width
            }
        }
        try await waitForLayout(window) { input(in: window) != nil }
        let editor = try #require(input(in: window))
        #expect(!hasSuggestions())
        editor.insertText("car")
        try await waitForLayout(window) { hasSuggestions() }
        editor.insertText("pet")
        try await waitForLayout(window) { !hasSuggestions() }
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
