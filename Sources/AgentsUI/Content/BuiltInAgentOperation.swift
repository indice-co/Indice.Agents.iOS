import SwiftUI
import AgentsClient

/// A presentation override for a workflow whose answer is managed by the SDK.
/// The request and selection types are inferred from the built-in name.
public struct BuiltInAgentOperation<Request: Sendable, Selection: Sendable>: Sendable {
    fileprivate typealias Renderer = BuiltInOperationViews.Renderer<Request, Selection>
    fileprivate let keyPath: WritableKeyPath<BuiltInOperationViews, Renderer?> & Sendable
}

/// The operations offered by the assistant, in display order.
public struct AgentOperationRequest: Sendable {
    public let options: [AgentsClient::Operation.Info]
}

/// The payment methods offered by the assistant, in display order.
public struct AgentPaymentRequest: Sendable {
    public let methods: [String]
}

/// A question answered through the composer.
public struct AgentInputPrompt: Sendable {
    public let message: String
}

/// The timing information for a one-time code. The SDK retains the challenge
/// identifier and masks the submitted code in the conversation.
public struct AgentOTPPrompt: Sendable {
    /// The expiration date as supplied by the workflow.
    public let expirationDate: String
}

public extension BuiltInAgentOperation
where Request == AgentOperationRequest, Selection == AgentsClient::Operation.Info {
    /// Select an operation by passing one of the original options to the responder.
    static let operationRequest = Self(keyPath: \.operationRequest)
}

public extension BuiltInAgentOperation where Request == AgentPaymentRequest, Selection == String {
    /// Select one of the original payment methods.
    static let paymentRequest = Self(keyPath: \.paymentRequest)
}

public extension BuiltInAgentOperation where Request == AgentInputPrompt, Selection == Never {
    /// Replace the prompt for a free-form answer.
    static let userInputRequest = Self(keyPath: \.userInputRequest)

    /// Replace the prompt for a challenge answer.
    static let challengeRequestPort = Self(keyPath: \.challengeRequestPort)
}

public extension BuiltInAgentOperation where Request == AgentOTPPrompt, Selection == Never {
    /// Replace the prompt while retaining the SDK's one-time code entry behavior.
    static let otpRequest = Self(keyPath: \.otpRequest)
}

public extension View {
    /// Replaces the presentation of a built-in assistant request. The closest
    /// registration wins. The SDK still handles the composer and submission.
    /// Only operation and payment choices support inline selection.
    func agentsOperation<Request, Selection, Content: View>(
        _ operation: BuiltInAgentOperation<Request, Selection>,
        @ViewBuilder content: @escaping @MainActor (Request, AgentsBuiltInOperationContext<Selection>) -> Content
    ) -> some View {
        transformEnvironment(\.agentsContentRegistry) { registry in
            registry.builtIns[keyPath: operation.keyPath] = { request, context in
                // Ancestors can supply unrelated view types for the same request.
                // Erase only the selected app view, keeping the SDK fallback concrete.
                AnyView(content(request, context).id(context.requestID))
            }
        }
    }
}

/// Built-ins already have validated payloads. Keep these views separate from
/// custom decoding and the contracts that configure the session's composer.
struct BuiltInOperationViews {
    typealias Renderer<Request, Selection: Sendable> = @MainActor (
        Request,
        AgentsBuiltInOperationContext<Selection>
    ) -> AnyView

    fileprivate var operationRequest: Renderer<AgentOperationRequest, AgentsClient::Operation.Info>?
    fileprivate var paymentRequest: Renderer<AgentPaymentRequest, String>?
    fileprivate var userInputRequest: Renderer<AgentInputPrompt, Never>?
    fileprivate var challengeRequestPort: Renderer<AgentInputPrompt, Never>?
    fileprivate var otpRequest: Renderer<AgentOTPPrompt, Never>?

    @MainActor
    func render(
        _ item: ChatContentItem,
        in message: ChatSessionService.Message,
        conversationID: @autoclosure () -> UUID?,
        responder: ChatSelectionResponder?
    ) -> AnyView? {
        guard
            message.value.role == .assistant,
            case .operation(let requestID, let operation) = item.content
        else { return nil }

        func context<Selection>(
            _ selection: AgentsBuiltInOperationContext<Selection>.Responder? = nil
        ) -> AgentsBuiltInOperationContext<Selection> {
            AgentsBuiltInOperationContext(
                conversationID: conversationID(),
                messageID: message.id,
                serverMessageID: message.value.messageId,
                role: message.value.role,
                delivery: message.delivery,
                requestID: requestID,
                selection: selection
            )
        }

        func choiceContext<Selection: Equatable>(
            _ options: [Selection],
            response: @escaping (Selection) -> AgentsClient::Operation.Response
        ) -> AgentsBuiltInOperationContext<Selection> {
            let selection = AgentsBuiltInOperationContext<Selection>.Responder(
                message.delivery == .complete ? responder : nil,
                requestID: requestID,
                options: options,
                response: response
            )
            return context(selection)
        }

        switch operation {
        case .operationRequest(let options):
            return operationRequest?(
                .init(options: options),
                choiceContext(options) { .operationRequest(info: $0) }
            )
        case .paymentRequest(let methods):
            return paymentRequest?(
                .init(methods: methods),
                choiceContext(methods) { .paymentRequest(method: $0) }
            )
        case .userInputRequest(let message):
            return userInputRequest?(.init(message: message), context())
        case .challengeRequestPort(let message):
            return challengeRequestPort?(.init(message: message), context())
        case .otpRequest(_, let expirationDate):
            return otpRequest?(.init(expirationDate: expirationDate), context())
        }
    }
}
