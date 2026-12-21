//
//  ChoiceList.swift
//  Indice.Agents
//
//  Created by Nikolas Konstantakopoulos on 21/12/26.
//

import SwiftUI

struct ChoiceList<Item: Hashable, ItemView: View>: View {
    
    @Environment(\.agentsUITheme) private var theme
    
    @Binding var selected: Item?
    
    let options : [Item]
    let onSubmit: (Item) -> Void
    let itemView: (Item) -> ItemView
    
    private var canSubmit: Bool {
        guard let selected else {
            return false
        }
        
        return options.contains(selected)
    }
    
    func selectResponse(_ option: Item) {
        if selected == option {
            selected = nil
        } else {
            selected = option
        }
    }
        
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(options, id: \.self) { option in
                Button(action: { selectResponse(option) }) {
                    HStack(alignment: .firstTextBaseline) {
                        let isSelected = option == selected
                        
                        SwiftUI
                            .Image(systemName: isSelected ? "record.circle" : "circle")
                            .foregroundStyle(isSelected ? theme.primaryColor : .primary)
                        
                        itemView(option)
                        // Text(option)
                    }
                    .padding(.vertical, 4)
                }
            }
            .buttonStyle(.plain)

            Button(action: submit) {
                Text(.screen(.session(.multipleChoiceCTA)))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyleGlassOrFallback()
            .padding(.top, 6)
            .disabled(!canSubmit)
        }
        .padding()
        .background(.background.quinaryOrSelf(), in: .rect(cornerRadius: 12))
    }
    
    func submit() {
        guard let selected else {
            return
        }
        
        onSubmit(selected)
    }
}

// #Preview {
//     SwiftUIView()
// }
