//
//  MessageItemView.swift
//  IndiceChat
//
//  Created by Nikolas Konstantakopoulos on 24/9/26.
//

import SwiftUI
import AgentsClient
import AgentsModels

public struct MessageItemView: View {
    
    @Environment(\.chatSession) private var session
    @Environment(\.agentsContentRegistry) private var registry
    
    let message: ChatSessionService.Message
    let canUseResponderForChoices: Bool
    
    public init(message: ChatSessionService.Message, canUseResponderForChoices: Bool) {
        self.message = message
        self.canUseResponderForChoices = canUseResponderForChoices
    }
    
    private var isUser: Bool {
        message.value.role == .user
    }
    
    public var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 6) {
            ForEach(message.items) { item in
                let responder = canUseResponderForChoices ? session?.responder(for: item, in: message.id) : nil

                ContentItem(item, responder: responder)
                    .modifier(BackgroundApplier(isUser: isUser))
                    .withChatResponder(responder)
                    .transition(.opacity)
                    .animation(.default, value: item)
            }
            
            if !isUser {
                CitationView(message: message)
                    .frame(maxWidth: .infinity, alignment: .leading)
                
                if let session, message.delivery == .complete {
                    MessageActionsView(
                        onScore: { session.score($0, messageId: message.value.messageId) },
                        currentScore: message.value.liked.map { $0 ? .positive : .negative })
                    .padding(.top)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
                }
            }
            
            if message.delivery == .cancelled {
                Text(.screen(.session(.messageStatusStoppedPartialReply)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                
            } else if message.delivery == .interrupted {
                Text(.screen(.session(.messageStatusIncompleteReply)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
    
    private func contentInput(for item: ChatContentItem) -> ContentInput? {
        guard registry.hasPayloadRenderers, let part = message.value.content?.parts?[item.id] else { return nil }
        return ContentInput(item: item, part: part)
    }

    private func activeRegistration(for item: ChatContentItem, key: ContentKey) -> SessionModel.ActiveRegistration? {
        guard
            message.delivery == .complete,
            case .operation(let name) = key,
            let contract = registry.operations[name]
        else { return nil }

        return session?.registration(for: item, in: message.id, contract: contract)
    }

    @ViewBuilder
    private func ContentItem(_ item: ChatContentItem, responder: ChatSelectionResponder?) -> some View {
        if let view = registry.builtIns.render(
            item,
            in: message,
            conversationID: session?.metadata.id,
            responder: responder
        ) {
            view
        } else {
            PayloadItem(item)
        }
    }

    @ViewBuilder
    private func PayloadItem(_ item: ChatContentItem) -> some View {
        let fallback = ChatContentItemView(
            item: item,
            isStreaming: message.delivery == .streaming,
            assistantText: message.text
        )

        if
            let input = contentInput(for: item),
            let key = input.rendererKey(for: message.value.role),
            let renderer = registry[key]
        {
            let context = AgentsContentContext(
                conversationID: session?.metadata.id,
                messageID: message.id,
                serverMessageID: message.value.messageId,
                role: message.value.role,
                delivery: message.delivery,
                caption: input.part.mediaType == .clientFunction ? nil : item.caption,
                responder: canUseResponderForChoices ? session?.contentResponder(for: item, in: message.id) : nil
            )

            CustomContent(
                input: input,
                renderer: renderer,
                context: context,
                registration: activeRegistration(for: item, key: key),
                canRespond: canUseResponderForChoices,
                fallback: fallback
            )
            .id(key)
        } else {
            fallback.equatable()
        }
    }

    private struct CustomContent: View {
        @State private var cache = ContentPayloadCache()

        let input: ContentInput
        let renderer: ContentRegistry.Renderer
        let context: AgentsContentContext
        let registration: SessionModel.ActiveRegistration?
        let canRespond: Bool
        let fallback: ChatContentItemView

        var body: some View {
            let payloads = registration?.cache ?? cache
            if let view = renderer(input, context, payloads, canRespond ? registration : nil) {
                view
            } else if context.isStreaming {
                ChatItem.UnavailableType(isLoading: true)
            } else {
                fallback.equatable()
            }
        }
    }

    private struct BackgroundApplier: ViewModifier {
        
        @Environment(\.useGlassStyleIfAvailable) var useGlass
        @Environment(\.agentsUITheme) private var theme
        
        let isUser: Bool
        
        private var userColor: Color { theme.primaryColor }
        private var userTextColor: Color { theme.onPrimaryColor }
        
        private let agentColor: Color = .clear
        
        private let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        
        private var color: Color {
            isUser ? userColor : agentColor
        }
        
        func body(content: Content) -> some View {
            if isUser {
                if useGlass, #available(iOS 26, macOS 26, *) {
                    content
                        .padding(.vertical, 8)
                        .padding(.horizontal)
                        .foregroundStyle(userTextColor)
                        .glassEffect(.regular.tint(color), in: shape)
                } else {
                    content
                        .padding(.vertical, 8)
                        .padding(.horizontal)
                        .foregroundStyle(userTextColor)
                        .background(color, in: shape)
                }
            } else {
                content
                    .padding(.vertical)
            }
        }
    }
}
