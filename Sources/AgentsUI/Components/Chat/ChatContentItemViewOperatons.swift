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
        
        @Environment(\.chatResponder) var chatResponder
        
        typealias Operation = AgentsClient::Operation
        
        let requestId: String
        let operation: Operation
        
        var body: some View {
            Group {
                switch operation {
                case .operationRequest(let supportedOperations):
                    OperationRequestView(list: supportedOperations) { selection in
                        chatResponder?.response(
                            requestId: requestId,
                            value: .operationRequest(info: selection))
                    }
                case .userInputRequest(let message):
                    EmptyView()
                    //Text(verbatim: "userInputRequest")
                case .challengeRequestPort(let message):
                    Text(verbatim: "challengeRequestPort")
                case .otpRequest(let challengeCode, let expirationDate):
                    Text(verbatim: "otpRequest")
                case .paymentRequest(let availableMethods):
                    Text(verbatim: "paymentRequest")
                    
                }
            }
            .disabled(chatResponder == nil)
        }
    }
    
}


private extension ChatItem.OperationView {
    
    struct OperationRequestView: View {
        
        typealias Item = Operation.Info
        
        @State private var selection: Item?

        let list: [Item]
        let onSubmit: (Item) -> Void
        
        var body: some View {
            ChoiceList(
                selected: $selection,
                options: list,
                onSubmit: onSubmit,
                itemView: ItemView)
            .padding()
            .background(.background.quinaryOrSelf(), in: .rect(cornerRadius: 12))
        }
        
        private func ItemView(_ item: Item) -> some View {
            VStack(alignment: .leading) {
                Text(item.description)
                Text(item.operation)
                    .font(.caption)
                    .foregroundStyle(.secondary.quinaryOrSelf())
            }
        }
    }
    
    
}
