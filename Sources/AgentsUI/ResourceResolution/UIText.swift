//
//  UIText.swift
//  Indice.Agents
//
//  Created by Nikolas Konstantakopoulos on 2/10/26.
//

import SwiftUI

public enum UIText {
    public typealias Localized = String.LocalizationValue
    
    case screen(Screen)
    case utility(Utility)
    
    
    
    public var localizationKey: Localized {
        get {
            switch self {
            case .screen (let value): value.value
            case .utility(let value): value.rawValue
            }
        }
    }
    
    
    public enum Utility: Localized {
        case openAgents = "utility.agents.open"
        case closeAgents = "utility.agents.close"

        case dateToday = "utility.date.today"
        case dateYesterday = "utility.date.yesterday"
        
        case mediaTypeUnavailable = "utility.media_type.unavailable"
        case mediaTypeLoading = "utility.media_type.loading"
    }
    
    
    public enum Screen {
        case history(History)
        case session(Session)

        fileprivate var value: Localized {
            switch self {
            case .history(let value): value.rawValue
            case .session(let value): value.rawValue
            }
        }
        
        public enum History: Localized {
            case navTitle = "screen.history.nav.title"
            case unnamed  = "screen.history.session.title.unnamed"
            case newChat  = "screen.history.action.new_chat"
        }
        
        public enum Session: Localized {
            case navTitle = "screen.session.nav.title.unnamed"
            case thinking = "screen.session.thinking"
            case inputPrompt = "screen.session.input.prompt"
            case otpPrompt = "screen.session.otp.prompt"
            case codeSent = "screen.session.otp.sent"
            case operationPrompt = "screen.session.operation.prompt"
            case answerAbove = "screen.session.operation.answer_above"
            case paymentPrompt = "screen.session.payment.prompt"
            case requestUnavailable = "screen.session.operation.unavailable"
            case ambiguousChoice = "screen.session.operation.ambiguous"
            case askInNewChat = "screen.session.choice.new_chat"
            case sendAnyway = "screen.session.choice.answer"
            case cancel = "screen.session.choice.cancel"
            case returnToChat = "screen.session.choice.return"
            case chooseDestination = "screen.session.choice.destination"
            case changedDestination = "screen.session.choice.changed_destination"
            case fillSuggestion = "screen.session.choice.fill"
            case unmatchedChoice = "screen.session.choice.unmatched"
            case unknownOperation = "screen.session.choice.unknown"
            case customOperation = "screen.session.choice.custom"
            case customResponse = "screen.session.operation.custom_response"
            case readOnly = "screen.session.read_only"
            case limitReached = "screen.session.limit_reached"
            case promptChanged = "screen.session.draft.prompt_changed"
            case ordinaryMessage = "screen.session.draft.ordinary"
            case sendDraft = "screen.session.draft.send"
            case keepEditing = "screen.session.draft.edit"
            case restoreDraft = "screen.session.draft.restore"
            case refreshFailed = "screen.session.refresh.failed"
            case refresh = "screen.session.refresh.action"
            case loadingChat = "screen.session.refresh.loading"
            case notAccepted = "screen.session.not_accepted"
            case replyInterrupted = "screen.session.operation.interrupted"
            
            case citationsCollapse = "screen.session.citations.collapse"
            case multipleChoiceCTA = "screen.session.multiple_choice.continue"
            
            case greetingsTitlePrefix = "screen.session.greetings.title_prefix"
            case greetingsDescription = "screen.session.greetings.description"
            
            case messageStatusStoppedPartialReply = "screen.session.message.status.stopped_partial"
            case messageStatusIncompleteReply = "screen.session.message.status.incomplete"
            
            case emptySessionPrefix  = "screen.session.empty_prefix"
            case emptySessionMessage = "screen.session.empty_message"
            
            case erroneousAgentDisclaimer = "screen.session.erroneous_agent.disclaimer"
            
            case accessibilityOpenHistory = "screen.session.open_history.accessibility"
            case accessibilityDismissChat = "screen.session.dismiss_chat.accessibility"
            case accessibilityOpenNewChat = "screen.session.open_new_chat.accessibility"
        }
    }
}


public extension String {
    init(_ uiText: UIText, ) {
        self.init(localized: uiText.localizationKey, bundle: .module)
    }
}
