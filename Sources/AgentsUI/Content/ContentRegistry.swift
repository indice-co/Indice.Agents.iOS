import SwiftUI
import AgentsModels

extension EnvironmentValues {
    @Entry var agentsContentRegistry = ContentRegistry()
}

struct ContentRegistry {
    // The host can register unrelated view types at any ancestor. Erase only
    // the selected custom view so the SDK's row and fallback retain their types.
    typealias Renderer = @MainActor (ContentInput, AgentsContentContext, ContentPayloadCache) -> AnyView?

    private var renderers: [ContentKey: Renderer] = [:]

    var isEmpty: Bool { renderers.isEmpty }

    subscript(key: ContentKey) -> Renderer? {
        renderers[key]
    }

    mutating func register<Payload: Decodable & Sendable, Content: View>(
        _ key: ContentKey,
        content: @escaping @MainActor (Payload, AgentsContentContext) -> Content
    ) {
        renderers[key] = { input, context, cache in
            guard let payload = cache.decode(Payload.self, from: input, delivery: context.delivery) else {
                return nil
            }

            return AnyView(content(payload, context))
        }
    }
}

public extension View {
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
