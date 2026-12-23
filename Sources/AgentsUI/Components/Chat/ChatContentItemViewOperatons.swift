import SwiftUI
import AgentsClient

extension ChatItem {
    
    struct OperationView: View {
        
        typealias Operation = AgentsClient::Operation

        @Environment(\.chatResponder) private var chatResponder
        @State private var selectedOperation: Operation.Info?
        @State private var selectedMethod: String?

        let requestId: String
        let operation: Operation
        let assistantText: String

        var body: some View {
            switch operation {
            case .operationRequest(let options):
                if !options.isEmpty {
                    ChoiceList(
                        selected: $selectedOperation,
                        options: options,
                        onSubmit: { chatResponder?.response(requestId: requestId, value: .operationRequest(info: $0)) }
                    ) { option in
                        VStack(alignment: .leading) {
                            Text(option.description)
                            if option.description != option.operation {
                                Text(option.operation).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(chatResponder == nil)
                }
            case .paymentRequest(let methods):
                if !methods.isEmpty {
                    ChoiceList(
                        selected: $selectedMethod,
                        options: methods,
                        onSubmit: { chatResponder?.response(requestId: requestId, value: .paymentRequest(method: $0)) },
                        itemView: { Text($0) }
                    )
                    .disabled(chatResponder == nil)
                }
            case .userInputRequest(let prompt), .challengeRequestPort(let prompt):
                if !assistantText.localizedCaseInsensitiveContains(prompt.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    Text(prompt)
                }
            case .otpRequest:
                if assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(.screen(.session(.otpPrompt)))
                }
            }
        }
    }
}
