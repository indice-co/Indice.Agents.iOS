//
//  SessionScreen.swift
//  Indice.Agents
//
//  Created by Nikolas Konstantakopoulos on 21/10/26.
//

import SwiftUI
import AgentsClient
import AgentsModels


public struct SessionScreen<
    AgentAvatar: View,
    EmptySessionContent: View
>: View {
    
    @Environment(\.eventBus) private var eventBus
    @Environment(\.agentsUITheme) private var theme
    
    @StateObject private var model: SessionModel
    
    @State private var draft = SessionDraft()
    @State private var decision: SessionModel.Decision?
     
    private let contentDisclaimer: String?
    private let agentAvatar: () -> AgentAvatar
    private let emptySessionContent: () -> EmptySessionContent
    
    private var canSendMessage: Bool {
        let hasMessage = !draft.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        
        return hasMessage && model.canSubmit
    }
    
    private var message: Binding<String> {
        Binding(get: { draft.text }, set: {
            draft.edit($0, in: model.draftContext)
            decision = nil
        })
    }
    
    public init(
        _ client: AgentsClient,
        contentDisclaimer: String? = nil,
        agentAvatar: @escaping () -> AgentAvatar = { Dex.ImageAndName(size: .small) },
        emptySessionContent: @escaping () -> EmptySessionContent = { EmptySessionPrompt() }
    ) {
        self._model = StateObject(wrappedValue: .init(client, chatId: nil))
        
        self.contentDisclaimer = contentDisclaimer
        self.agentAvatar = agentAvatar
        self.emptySessionContent = emptySessionContent
    }
    
    public var body: some View {
        ScrollView {
            LazyVStack(spacing: 24) {
                ForEach(model.messages) { message in
                    let isUserMessage = message.isUserMessage
                    VStack(alignment: isUserMessage ? .trailing : .leading, spacing: 0) {
                        
                        if !isUserMessage {
                            agentAvatar()
                                .padding(.top, 12)
                        }
                        
                        MessageItemView(
                            message: message,
                            canUseResponderForChoices: model.canSubmit && message.id == model.activeMessageID)
                        .id(message.id)
                    }
                    .padding(isUserMessage ? .leading : .trailing)
                    .frame(maxWidth: .infinity, alignment: isUserMessage ? .trailing : .leading)
                }
            }
            .padding()
        }
        .onReceive(eventBus.requests, perform: handle(request:))
        .onReceive(eventBus.events,   perform: handle(event:))
        .scrollToBottom(trigger: model.messages.last?.id)
        .environment(\.chatSession, model)
        .onReceive(model.sendStarted) { clearDraft() }
        .onChange(of: model.sessionID) { _ in clearDraft() }
        .onChange(of: model.pendingOperation) { _ in decision = nil }
        .alert(item: $decision) { current in
            Alert(
                title: Text(.screen(.session(.promptChanged))),
                message: Text(current.operation?.prompt ?? String(.screen(.session(.ordinaryMessage)))),
                primaryButton: .default(Text(.screen(.session(.sendDraft)))) {
                    _ = model.submit(draft: draft, confirming: current)
                },
                secondaryButton: .cancel(Text(.screen(.session(.keepEditing))))
            )
        }
        .background(content: EmptyBackgroundPrompt)
        .safeAreaOrInset(content: InputBoxAndState)
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.stop() }
        .task { model.updateAgentInfo(force: false) }
    }
    
    private var navigationTitle: String {
        model.metadata.title ?? String(.screen(.session(.navTitle)))
    }
    
}

// MARK: Actions

private extension SessionScreen {

    func clearDraft() {
        decision = nil
        draft = SessionDraft()
    }

    func submit() {
        if case .needsDecision(let current) = model.submit(draft: draft) {
            decision = current
        }
    }
    
    func handle(request: EventBus.Request) {
        switch request {
        case .chat(let id):
            model.assume(chatId: id)
            
        case .newChat:
            model.assume(chatId: nil)
        }
    }
    
    func handle(event: EventBus.Event) {
        switch event {
        case .deleted(let chatId):
            model.deleted(chatId: chatId)
        }
    }
    
}



// MARK: Components

private extension SessionScreen {
    
    private var thinkingMessage: String {
        model.progressLabel ?? String(.screen(.session(.thinking)))
    }
    
    @ViewBuilder
    func InputBoxAndState() -> some View {
        VStack(spacing: 8) {
            if model.isSending {
                ThinkingBubble(message: thinkingMessage)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id("bubble_indicator")
            } else if model.needsRefresh {
                Text(.screen(.session(.refreshFailed))).font(.callout)
                Button(action: model.retryRefresh) {
                    Text(.screen(.session(.refresh)))
                }
            } else if !model.isReady {
                ProgressView(String(.screen(.session(.loadingChat))))
            } else if let reason = model.blockedReason ?? model.streamError {
                Text(reason).foregroundStyle(.secondary).font(.callout)
            }

            if draft.text.isEmpty, model.recoverableDraft != nil, model.isReady {
                Button {
                    if let previous = model.takeRecoverableDraft() { draft = previous }
                } label: {
                    Text(.screen(.session(.restoreDraft)))
                }
            }
            
            MessageInputBox(
                message: message,
                selectedAgent: $model.selectedAgent,
                agentsList: model.agents,
                usage: model.metadata.usage,
                isOTP: model.pendingOperation?.isOTP == true,
                isSending: model.isSending,
                canSend: canSendMessage,
                send: submit,
                stop: { model.stop() })
            
            
            Text((contentDisclaimer ?? String(.screen(.session(.erroneousAgentDisclaimer))))
                .replacingOccurrences(
                    of: "{AGENT}",
                    with: model.agentName))
            .font(.caption2)
            .opacity(0.5)
        }
        .padding()
    }
    
    @ViewBuilder
    func EmptyBackgroundPrompt() -> some View {
        if model.messages.isEmpty, model.isReady {
            emptySessionContent()
        }
    }
    
}

public struct EmptySessionPrompt: View {
    
    public init() { }
    
    public var body: some View {
        VStack {
            HStack(alignment: .lastTextBaseline) {
                Text(.screen(.session(.emptySessionPrefix)))
                Dex.Name()
            }
            
            Text(.screen(.session(.emptySessionMessage)))
        }
    }
}
