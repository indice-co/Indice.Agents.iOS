#if os(iOS)
import SwiftUI
import Testing
import AgentsModels
import AgentsClient
import AgentsUI

private struct Invoice: Decodable, Sendable {
    let number: Int
}

private extension AgentMediaType<Invoice> {
    static let invoice: Self = "application/vnd.example.invoice+json"
}

private extension ClientFunction.Name<Invoice> {
    static let showInvoice: Self = "showInvoice"
}

private extension AgentOperation<Invoice, Bool> {
    static let reviewInvoice: Self = "ReviewInvoice"
}

/// Exercise the modifiers as a consumer, without access to the internal registry.
@MainActor
struct ContentRenderingTests {
    private let invoice = ChatMessagePart(
        value: #"{"number":42}"#,
        contentType: "Application/Vnd.Example.Invoice+Json; version=1",
        name: "Receipt"
    )

    @Test func closestRendererWinsAndSiblingRegistrationsStayIsolated() async throws {
        let message = ChatSessionService.Message(value: Prompt.assistant(invoice))
        let row = MessageItemView(message: message, canUseResponderForChoices: true)
        let screen = VStack {
            row
                .agentsMediaType(.invoice) { invoice, context in
                    Marker("closest \(invoice.number)", context)
                }
                .agentsMediaType(.invoice) { _ in Marker("shadowed") }
            row
        }
        .agentsMediaType(.invoice) { invoice in Marker("outer \(invoice.number)") }

        let window = show(screen)
        defer { window.isHidden = true }
        try await wait(in: window) { markers(in: window).count == 2 }

        let labels = markers(in: window)
        #expect(Set(labels.map(\.name)) == ["closest 42", "outer 42"])
        let context = try #require(labels.first(where: { $0.name == "closest 42" })?.messageContext)
        #expect(context.caption == "Receipt")
        #expect(context.messageID == message.id)
        #expect(context.serverMessageID == message.value.messageId)
        #expect(context.role == .assistant)
        #expect(context.delivery == .complete)
        #expect(context.responder == nil)
    }

    @Test func aBrokenPartDoesNotPreventIndependentOverridesOrInterceptWorkflows() async throws {
        let message = ChatSessionService.Message(value: Prompt.assistant(
            .init(value: "{}", contentType: invoice.contentType),
            .init(value: #"{"number":9}"#, contentType: .clientFunction, name: "showInvoice"),
            .init(value: #"{"city":"Athens","temperature":29}"#, contentType: .clientFunction, name: "showWeather"),
            .markdown("Notes"),
            Prompt.future
        ))
        let screen = MessageItemView(message: message, canUseResponderForChoices: false)
            .agentsMediaType(.invoice) { _ in Marker("invalid") }
            .agentsClientFunction(.showInvoice) { invoice, context in
                Marker("number \(invoice.number)", context)
            }
            .agentsClientFunction(.showWeather) { report in Marker(report.city) }
            .agentsMediaType(.markdown) { text in Marker(text) }
            .agentsMediaType(AgentMediaType<JSONValue>(.functionCallRequest)) { _ in Marker("workflow") }

        let window = show(screen)
        defer { window.isHidden = true }
        try await wait(in: window) { markers(in: window).count >= 3 }

        let labels = markers(in: window)
        #expect(Set(labels.map(\.name)) == ["number 9", "Athens", "Notes"])
        #expect(labels.first(where: { $0.name == "number 9" })?.messageContext?.caption == nil)
    }

    @Test func incompleteStreamingPayloadCanRecoverInTheSameRow() async throws {
        var partial = invoice
        partial.value = "{"
        let message = ChatSessionService.Message(value: Prompt.assistant(partial), delivery: .streaming)
        let state = RowState(message)
        let window = show(StreamingRow(state: state))
        defer { window.isHidden = true }
        #expect(markers(in: window).isEmpty)

        state.message.value.content?.parts = [invoice]
        try await wait(in: window) { markers(in: window).first?.messageContext?.isStreaming == true }
        #expect(markers(in: window).first?.name == "42")

        state.message.delivery = .complete
        try await wait(in: window) { markers(in: window).first?.messageContext?.delivery == .complete }
        #expect(markers(in: window).first?.messageContext?.messageID == message.id)
    }

    @Test func streamingOperationsRenderOnlyTypedRequestsAndNeverAnswerFromStandaloneRows() async throws {
        let partial = Prompt.part("ReviewInvoice", "{")
        let message = ChatSessionService.Message(value: Prompt.assistant(partial), delivery: .streaming)
        let state = RowState(message)
        let screen = StreamingRow(state: state)
            .agentsOperation(.reviewInvoice, composer: .disabled) { invoice, context in
                if context.responder != nil {
                    Marker("unexpected action")
                } else {
                    Marker(context.isStreaming ? "loading" : "\(invoice.number) \(context.requestID)")
                }
            }
            .agentsOperation(.reviewInvoice) { _, _ in Marker("shadowed") }
            .agentsOperation(AgentOperation<JSONValue, Bool>(rawValue: "PaymentRequest")) { _, _ in
                Marker("built-in")
            }

        let window = show(screen)
        defer { window.isHidden = true }
        #expect(markers(in: window).isEmpty)

        let complete = Prompt.part("ReviewInvoice", #"{"data":{"number":42}}"#)
        state.message.value.content?.parts = [
            Prompt.part("ReviewInvoice", "{}"),
            Prompt.part("ReviewInvoice", #"{"number":0}"#, id: " "),
            Prompt.payment,
            complete
        ]
        try await wait(in: window) { markers(in: window).map(\.name) == ["loading"] }

        state.message.delivery = .complete
        try await wait(in: window) { markers(in: window).map(\.name) == ["42 \(Prompt.id)"] }
        state.message.value.role = .user
        try await wait(in: window) { markers(in: window).isEmpty }
    }

    @Test func builtInOverridesReceiveTypedRequestsWithoutEnablingStandaloneSelections() async throws {
        let payment = Prompt.part("PaymentRequest", #"{"Data":{"Value":{"Methods":["Card","Cash"]}}}"#)
        let message = ChatSessionService.Message(value: Prompt.assistant(
            Prompt.operation, payment, Prompt.input, Prompt.challenge, Prompt.otp
        ))
        let screen = MessageItemView(message: message, canUseResponderForChoices: true)
            .agentsOperation(.operationRequest) { request, context in
                if context.responder != nil {
                    Marker("unexpected operation action")
                } else {
                    ForEach(request.options, id: \.self) { option in
                        Marker("\(option.operation) \(option.description)")
                    }
                }
            }
            .agentsOperation(.paymentRequest) { request, context in
                Marker(context.responder == nil ? request.methods.joined(separator: ",") : "unexpected payment action")
            }
            .agentsOperation(.paymentRequest) { _, _ in Marker("shadowed") }
            .agentsOperation(.userInputRequest) { request, context in
                Marker("input \(request.message) \(context.requestID)")
            }
            .agentsOperation(.challengeRequestPort) { request, context in
                Marker("challenge \(request.message) \(context.messageID)")
            }
            .agentsOperation(.otpRequest) { request, context in
                Marker("\(request.expirationDate) \(context.requestID)")
            }

        let window = show(screen)
        defer { window.isHidden = true }
        try await wait(in: window) { markers(in: window).count == 5 }

        #expect(Set(markers(in: window).map(\.name)) == [
            "PICKUP Service pickup",
            "Card,Cash",
            "input Case number? \(Prompt.id)",
            "challenge Owner? \(message.id)",
            "2020-01-01T00:00:00Z otp:checkpoint-3"
        ])
    }

    @Test func builtInOverridesOnlyRenderValidatedAssistantRequests() async throws {
        let invalid = Prompt.part("PaymentRequest", #"{"methods":[null]}"#)
        let missingID = Prompt.part("PaymentRequest", #"{"methods":["Card"]}"#, id: " ")
        let state = RowState(.init(value: Prompt.assistant(invalid, missingID), delivery: .streaming))
        let screen = StreamingRow(state: state)
            .agentsOperation(.paymentRequest) { _, context in
                if context.responder != nil {
                    Marker("unexpected action")
                } else {
                    Marker(context.isStreaming ? "streaming" : context.requestID)
                }
            }
            .agentsOperation(AgentOperation<JSONValue, Bool>(rawValue: "PaymentRequest")) { _, _ in
                Marker("reserved name")
            }
            .agentsMediaType(AgentMediaType<JSONValue>(.functionCallRequest)) { _ in Marker("workflow") }

        let window = show(screen)
        defer { window.isHidden = true }
        #expect(markers(in: window).isEmpty)

        state.message.value.content?.parts = [Prompt.payment, missingID]
        try await wait(in: window) { markers(in: window).map(\.name) == ["streaming"] }
        state.message.delivery = .complete
        try await wait(in: window) { markers(in: window).map(\.name) == [Prompt.id] }
        state.message.value.role = .user
        try await wait(in: window) { markers(in: window).isEmpty }
    }

    private final class RowState: ObservableObject {
        @Published var message: ChatSessionService.Message

        init(_ message: ChatSessionService.Message) {
            self.message = message
        }
    }

    private struct StreamingRow: View {
        @ObservedObject var state: RowState

        var body: some View {
            MessageItemView(message: state.message, canUseResponderForChoices: true)
                .agentsMediaType(.invoice) { invoice, context in
                    Marker(String(invoice.number), context)
                }
        }
    }

    private struct Marker: UIViewRepresentable {
        final class Tag: UIView {
            var name = ""
            var messageContext: AgentsContentContext?
        }

        let name: String
        let messageContext: AgentsContentContext?

        init(_ name: String, _ context: AgentsContentContext? = nil) {
            self.name = name
            messageContext = context
        }

        func makeUIView(context: Context) -> Tag { Tag() }

        func updateUIView(_ view: Tag, context: Context) {
            view.name = name
            view.messageContext = messageContext
        }
    }

    private func show(_ view: some View) -> UIWindow {
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
        return window
    }

    private func markers(in view: UIView) -> [Marker.Tag] {
        if let tag = view as? Marker.Tag { return [tag] }
        return view.subviews.flatMap { markers(in: $0) }
    }

    private func wait(
        in window: UIWindow,
        sourceLocation: SourceLocation = #_sourceLocation,
        until condition: () -> Bool
    ) async throws {
        for _ in 0..<100 {
            window.layoutIfNeeded()
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }
}
#endif
