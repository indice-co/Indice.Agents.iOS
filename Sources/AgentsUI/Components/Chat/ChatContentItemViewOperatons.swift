//
//  ChatContentItemViewOperatons.swift
//  Indice.Agents
//
//  Created by Nikolas Konstantakopoulos on 27/11/26.
//

import SwiftUI
import AgentsClient

extension ChatItem {
    
    struct OperationView: View {
        
        @Environment(\.chatResponder) private var chatResponder
        @Environment(\.agentsUITheme) private var theme

        
        let requestId: String
        let operation: AgentsClient::Operation
        
        var body: some View {
            switch operation {
            case .operationRequest(let supportedOperations):
                Text(verbatim: "operationRequest")
            case .userInputRequest(let message):
                Text(verbatim: "userInputRequest")
            case .challengeRequestPort(let message):
                Text(verbatim: "challengeRequestPort")
            case .otpRequest(let challengeCode, let expirationDate):
                Text(verbatim: "otpRequest")
            case .paymentRequest(let availableMethods):
                Text(verbatim: "paymentRequest")
                
            }
        }
    }
    
    
}
