#if os(iOS)
import SwiftUI
import Testing
import AgentsModels
@testable import AgentsUI

@MainActor
struct SessionScreenTests {
    @Test func scrollingThePromptOffscreenKeepsTheComposerInCodeEntryMode() async throws {
        var history = (0..<30).map { Prompt.assistant(.plainText("Message \($0)"), id: "\($0)") }
        history.append(Prompt.assistant(Prompt.otp))
        let api = SessionAPI(loads: [.init(messages: history)])
        let bus = EventBus()
        let screen = SessionScreen(api.client, agentAvatar: { EmptyView() }, emptySessionContent: { EmptyView() })
            .environment(\.eventBus, bus)
        let host = UIHostingController(rootView: screen)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        try await waitForLayout(host.view) { input(in: host.view) != nil }
        bus.sendRequest(.chat(id: api.id))
        try await waitForLayout(host.view) { api.reads > 0 }
        try await waitForLayout(host.view) { input(in: host.view)?.textContentType == .oneTimeCode }
        let scroll = try #require(views(in: host.view).compactMap { $0 as? UIScrollView }.first {
            $0.contentSize.height > $0.bounds.height
        })
        let editor = try #require(input(in: host.view))
        editor.insertText("001234")
        try await waitForLayout(host.view) { editor.text == "001234" }
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
        host.view.layoutIfNeeded()
        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        host.view.layoutIfNeeded()
        #expect(input(in: host.view)?.textContentType == .oneTimeCode)
        bus.sendRequest(.newChat)
        try await waitForLayout(host.view) {
            guard let editor = input(in: host.view) else { return false }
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
