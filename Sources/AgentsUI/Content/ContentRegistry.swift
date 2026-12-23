import SwiftUI
import AgentsClient
import AgentsModels

extension EnvironmentValues {
    @Entry var agentsContentRegistry = ContentRegistry()
}

struct ContentRegistry {
    // The host can register unrelated view types at any ancestor. Erase only
    // the selected custom view so the SDK's row and fallback retain their types.
    typealias Renderer = @MainActor (
        ContentInput,
        AgentsContentContext,
        ContentPayloadCache,
        SessionModel.ActiveRegistration?
    ) -> AnyView?

    private var renderers: [ContentKey: Renderer] = [:]
    private(set) var operations: [String: OperationContract] = [:]
    var builtIns = BuiltInOperationViews()

    var hasPayloadRenderers: Bool { !renderers.isEmpty }

    subscript(key: ContentKey) -> Renderer? {
        renderers[key]
    }

    mutating func register<Payload: Decodable & Sendable, Content: View>(
        _ key: ContentKey,
        content: @escaping @MainActor (Payload, AgentsContentContext) -> Content
    ) {
        renderers[key] = { input, context, cache, _ in
            guard let payload = cache.decode(Payload.self, from: input, delivery: context.delivery) else {
                return nil
            }

            return AnyView(content(payload, context))
        }
    }

    mutating func register<Request, Response, Content: View>(
        _ operation: AgentOperation<Request, Response>,
        contract: OperationContract,
        content: @escaping @MainActor (Request, AgentsOperationContext<Response>) -> Content
    ) {
        let name = operation.rawValue
        guard OperationName(rawValue: name) == nil else { return }

        operations[name] = contract
        renderers[.operation(name)] = { input, message, cache, registration in
            guard let call = cache.decode(operation, from: input.part, delivery: message.delivery) else {
                return nil
            }

            let context = AgentsOperationContext(
                message: message,
                requestID: call.requestID,
                responder: registration?.responder(for: call)
            )
            return AnyView(content(call.request, context).id(call.requestID))
        }
    }
}

public extension View {
    /// Registers a custom workflow port for this chat. The closest registration
    /// wins. Built-in names are reserved for presentation overrides.
    /// The composer accepts ordinary messages by default. A malformed registered
    /// request blocks replies. History and streaming never trigger submission.
    func agentsOperation<Request, Response, Content: View>(
        _ operation: AgentOperation<Request, Response>,
        composer: AgentOperation<Request, Response>.Composer = .ordinaryMessages,
        @ViewBuilder content: @escaping @MainActor (Request, AgentsOperationContext<Response>) -> Content
    ) -> some View {
        let contract = OperationContract(operation, composer: composer)
        return transformEnvironment(\.agentsContentRegistry) { registry in
            registry.register(operation, contract: contract, content: content)
        }
    }

    /// Renders a one-way client function. The closest registration wins.
    /// If decoding fails the SDK handles the part. Rendering never sends a reply.
    func agentsClientFunction<Arguments, Content: View>(
        _ name: ClientFunction.Name<Arguments>,
        @ViewBuilder content: @escaping @MainActor (Arguments, AgentsContentContext) -> Content
    ) -> some View {
        transformEnvironment(\.agentsContentRegistry) { registry in
            registry.register(.clientFunction(name.rawValue), content: content)
        }
    }

    /// Renders a client function without requiring a message context parameter.
    func agentsClientFunction<Arguments, Content: View>(
        _ name: ClientFunction.Name<Arguments>,
        @ViewBuilder content: @escaping @MainActor (Arguments) -> Content
    ) -> some View {
        agentsClientFunction(name) { arguments, _ in content(arguments) }
    }

    /// Replaces the presentation of a display part, including its caption.
    /// The closest registration wins. Invalid payloads use the SDK fallback.
    /// Client functions and workflow messages have separate routing.
    func agentsMediaType<Payload, Content: View>(
        _ type: AgentMediaType<Payload>,
        @ViewBuilder content: @escaping @MainActor (Payload, AgentsContentContext) -> Content
    ) -> some View {
        transformEnvironment(\.agentsContentRegistry) { registry in
            registry.register(.display(type), content: content)
        }
    }

    /// Renders a media type without requiring a message context parameter.
    func agentsMediaType<Payload, Content: View>(
        _ type: AgentMediaType<Payload>,
        @ViewBuilder content: @escaping @MainActor (Payload) -> Content
    ) -> some View {
        agentsMediaType(type) { payload, _ in content(payload) }
    }
}
