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
    @Environment(\.agentsContentRegistry) private var registry
    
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
        
        return hasMessage && model.canSubmitDraft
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
        pendingChoicePolicy: PendingChoicePolicy = .sendInCurrentChat,
        agentAvatar: @escaping () -> AgentAvatar = { Dex.ImageAndName(size: .small) },
        emptySessionContent: @escaping () -> EmptySessionContent = { EmptySessionPrompt() }
    ) {
        self._model = StateObject(wrappedValue: .init(client, chatId: nil, pendingChoicePolicy: pendingChoicePolicy))
        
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
        .onAppear { model.configureOperations(registry.operations) }
        .onChange(of: registry.operations) { model.configureOperations($0) }
        .onReceive(model.sendStarted) { clearDraft() }
        .onChange(of: model.sessionID) { id in
            decision = nil
            // An explicit transfer already belongs to the new composer.
            if draft.origin?.sessionID != id { draft = SessionDraft() }
        }
        .onChange(of: model.pendingOperation) { _ in decision = nil }
        .alert(decisionTitle, isPresented: isDeciding, presenting: decision) { current in
            if current.offersNewChat {
                Button(String(.screen(.session(.askInNewChat)))) {
                    if let moved = model.openNewChat(draft: draft, for: current) { draft = moved }
                }
            }
            Button(current.sendTitle) {
                _ = model.submit(draft: draft, confirming: current)
            }
            Button(String(.screen(.session(current.offersNewChat ? .cancel : .keepEditing))), role: .cancel) {}
        } message: { current in
            Text(current.explanation)
        }
        .background(content: EmptyBackgroundPrompt)
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.canReturnToPreviousChat {
                Button(action: model.returnToPreviousChat) {
                    Label(String(.screen(.session(.returnToChat))), systemImage: "arrow.uturn.backward")
                        .font(.callout)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                }
                .background(.bar)
            }
        }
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

    private var isDeciding: Binding<Bool> {
        Binding(get: { decision != nil }, set: { if !$0 { decision = nil } })
    }

    private var decisionTitle: Text {
        if let decision, decision.offersNewChat {
            return Text(.screen(.session(decision.promptChanged ? .changedDestination : .chooseDestination)))
        }
        return Text(.screen(.session(.promptChanged)))
    }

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
            } else if let reason = model.blockedReason ?? model.validationMessage(for: draft) ?? model.streamError {
                Text(verbatim: reason)
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }

            if draft.text.isEmpty, model.recoverableDraft != nil, model.isReady {
                Button {
                    if let previous = model.takeRecoverableDraft() { draft = previous }
                } label: {
                    Text(.screen(.session(.restoreDraft)))
                }
            }

            let suggestions = model.suggestions(for: draft)
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions) { suggestion in
                            Button {
                                model.fill(suggestion, draft: &draft)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(suggestion.choice.label)
                                    if let code = suggestion.choice.code, code != suggestion.choice.label {
                                        Text(code).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .lineLimit(1)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .accessibilityHint(String(.screen(.session(.fillSuggestion))))
                        }
                    }
                }
            }
            
            MessageInputBox(
                message: message,
                selectedAgent: $model.selectedAgent,
                agentsList: model.agents,
                usage: model.metadata.usage,
                isOTP: model.pendingOperation?.isOTP == true,
                isComposerDisabled: model.pendingOperation?.disablesComposer == true,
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

private extension SessionModel.Decision {
    var sendTitle: String {
        if case .custom = operation?.kind { return String(.screen(.session(.sendDraft))) }
        return String(.screen(.session(offersNewChat ? .sendAnyway : .sendDraft)))
    }

    var explanation: String {
        if let operation, case .custom = operation.kind { return operation.prompt }
        guard offersNewChat else {
            return operation?.prompt ?? String(.screen(.session(.ordinaryMessage)))
        }
        let detail = switch operation?.kind {
        case .unknown: String(.screen(.session(.unknownOperation)))
        default: String(.screen(.session(.unmatchedChoice)))
        }
        guard promptChanged, let operation else { return detail }
        return "\(operation.prompt)\n\n\(detail)"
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
