import SwiftUI
import AgentsClient
import AgentsModels

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

#if os(iOS)
typealias NativeImage = UIImage

extension Image {
    init(nativeImage: NativeImage) {
        self.init(uiImage: nativeImage)
    }
}

#elseif os(macOS)
typealias NativeImage = NSImage

extension Image {
    init(nativeImage: NativeImage) {
        self.init(nsImage: nativeImage)
    }
}

#endif


/// The showcase's dispatch point. A host app can switch over the same enum and
/// provide different native components without changing the API/network layers.
public struct ChatContentItemView: View, Equatable {
    
    let item: ChatContentItem
    let isStreaming: Bool
    private let assistantText: String?

    init(item: ChatContentItem, isStreaming: Bool, assistantText: @autoclosure () -> String = "") {
        self.item = item
        self.isStreaming = isStreaming
        // Avoid rebuilding unrelated rows for every new streaming text token.
        if case .operation = item.content {
            self.assistantText = assistantText()
        } else {
            self.assistantText = nil
        }
    }
    
    #if DEBUG
    @ViewBuilder
    private func ItemTypeDescription(_ type: ChatContentItem.Content) -> some View {
        let text = switch type {
        case .text: "text"
        case .markdown: "markdown"
        case .html: "html"
        case .imageData: "imageData"
        case .imageURL: "imageURL"
        case .multipleChoice: "multipleChoice"
        case .callout: "callout"
        case .confirmation: "confirmation"
        case .clientFunction: "clientFunction"
        case .file: "file"
        case .stripePayment: "stripePayment"
        case .vivaPayment: "vivaPayment"
        case .custom: "custom"
        case .operation: "operation"
        case .unsupported(let type): "unsupported - \(type, default: "no type provided")"
        case .unavailable(let type): "unavailable - \(type, default: "no type provided")"
        }

        Text(text)
            .font(.footnote)
            .padding(4)
            .background(Color.gray, in: .capsule)
    }
    
    #endif
    
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            #if DEBUG && false
            ItemTypeDescription(item.content)
            #endif
            
            switch item.content {
            case .text(let text):
                ChatItem.RawText(value: text)
                
            case .markdown(let markdown):
                ChatItem.Markdown(value: markdown)
                
            case .html(let html):
                ChatHTMLView(html: html)
                
            case .imageData(let data, let mediaType):
                ChatItem.Image(
                    data: data,
                    mediaType: mediaType,
                    caption: item.caption,
                    isStreaming: isStreaming)
                
            case .imageURL(let url):
                ChatItem.AsyncImage(
                    url: url,
                    caption: item.caption,
                    isStreaming: isStreaming)
                
            case .multipleChoice(let data):
                ChatItem.MultipleChoices(
                    options: data.options)
                
            case .callout(let data):
                ChatItem.Callout(
                    data.severity,
                    title: data.title,
                    content: data.text)
                
            case .confirmation(let data):
                ChatItem.Confirmation(
                    prompt: data.prompt,
                    positive: data.confirmText,
                    negative: data.cancelText)
                
            case .operation(let requestId, let operation):
                ChatItem.OperationView(
                    requestId: requestId,
                    operation: operation,
                    assistantText: assistantText ?? "")
                .id(requestId)
                
            case .clientFunction:
                placeholder(.clientFunction)
                
            case .file:
                placeholder(.file)
                
            case .stripePayment:
                placeholder(.stripePayment)
                
            case .vivaPayment:
                placeholder(.vivaPayment)
                
            case .custom(let part):
                ChatItem.UnavailableType(isLoading: false, mediaType: part.normalizedContentType)
                
            case .unsupported(let mediaType), .unavailable(let mediaType):
                ChatItem.UnavailableType(isLoading: false, mediaType: mediaType)
            }
            
            if let caption = item.caption, assistantText == nil {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func placeholder(_ type: ChatMessagePart.MediaType) -> some View {
        ChatItem.UnavailableType(isLoading: false, mediaType: type.rawValue)
    }
}


// MARK: Components

enum ChatItem {
    
    struct UnavailableType: View {
        let isLoading: Bool
        let mediaType: String?
        
        private var unavailableMessage: String {
            String(.utility(.mediaTypeUnavailable)) + "\(mediaType, default: "-")"
        }
        
        private var loadingMessage: String {
            String(.utility(.mediaTypeLoading))
        }
        
        var body: some View {
            if isLoading {
                ProgressView(loadingMessage).font(.caption)
            } else {
                Label(unavailableMessage, systemImage: "photo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .background(.red.secondaryOrSelf(), in: .capsule)
            }
        }
    }
    
    struct RawText: View {
        let value: String
        var body: some View {
            Text(value)
                .textSelection(.enabled)
        }
    }
    
    struct Markdown: View {
        private let value: AttributedString
        
        init(value: String) {
            self.value = AttributedString(markdown: value, fallback: .plainText)
        }
        
        var body: some View {
            Text(value)
                .textSelection(.enabled)
        }
    }
    
    /// Keep the image's natural size when it fits; shrink wider images to fit.
    struct IntrinsicImage: View {
        let image: SwiftUI.Image
        let caption: String?

        var body: some View {
            Group {
                if #available(iOS 17, macOS 13, *) {
                    ViewThatFits(in: .horizontal) {
                        image.fixedSize()
                        
                        image
                            .resizable()
                            .scaledToFit()
                    }
                } else {
                    image.scaledToFit()
                }
            }
            .accessibilityLabel(caption ?? "Image")
        }
    }

    struct Image: View {
        let data: Data
        let mediaType: String
        let caption: String?
        let isStreaming: Bool
        
        var body: some View {
            if ChatMessagePart.MediaType(rawValue: mediaType) == .svg {
                // UIKit does not decode SVG. In an <img>, WebKit renders SVG
                // as an image; the embedded document's scripts stay disabled.
                ChatHTMLView(html: "<img alt=\"\" src=\"data:\(mediaType);base64,\(data.base64EncodedString())\">")
            } else if let image = NativeImage(data: data) {
                IntrinsicImage(
                    image: SwiftUI.Image(nativeImage: image),
                    caption: caption)
            } else {
                UnavailableType(
                    isLoading: isStreaming,
                    mediaType: mediaType)
            }
        }
    }
    
    struct AsyncImage: View {
        let url: URL
        let caption: String?
        let isStreaming: Bool
        
        var body: some View {
            SwiftUI.AsyncImage(url: url) { phase in
                switch phase {
                case .empty:
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 60)
                    
                case .success(let image):
                    IntrinsicImage(image: image, caption: caption)
                    
                case .failure: UnavailableType(isLoading: isStreaming, mediaType: nil)
                @unknown default: UnavailableType(isLoading: isStreaming, mediaType: nil)
                }
            }
        }
    }
    
    struct Callout: View {
        
        typealias Severity = AgentsModels::Callout.Severity
        
        let severity: Severity
        let title: String?
        let content: String
        
        init(_ severity: Severity = .info, title: String?, content: String) {
            self.severity = severity
            self.title = title
            self.content = content
        }
        
        private var shape: RoundedRectangle {
            .init(cornerRadius: 8)
        }
        
        private var foreground: Color {
            switch severity {
            case .info:
                Color.primary
            case .success:
                Color.green
            case .warning:
                Color.orange
            case .error:
                Color.red
            }
        }
        
        private var background: AnyShapeStyle {
            severity == .info
            ? AnyShapeStyle(.gray.opacity(0.1))
            : foreground.quaternaryOrSelf()
        }
        
        private var imageName: String {
            switch severity {
            case .info:
                "info.circle"
            case .success:
                "checkmark.circle.fill"
            case .warning:
                "exclamationmark.triangle.fill"
            case .error:
                "exclamationmark.triangle.fill"
            }
        }
        
        var body: some View {
            
            HStack(alignment: .top, spacing: 16) {
                SwiftUI
                    .Image(systemName: imageName)
                    .resizable()
                    .frame(width: 24, height: 24)
                
                VStack(alignment: .leading, spacing: 12) {
                    if let title {
                        Text(title)
                            .font(.callout.bold())
                    }
                    
                    Text(content)
                        .font(.callout)
                }
            }
            .foregroundStyle(foreground)
            .padding(12)
            .background(background, in: shape)
        }
    }
    
    struct Confirmation: View {
        enum Choice {
            case positive
            case negative
        }
        
        @Environment(\.chatResponder) private var chatResponder
        @Environment(\.agentsUITheme) private var theme
        
        let prompt: String?
        let positive: String
        let negative: String
        
        private func onChoice(_ choice: Choice) {
            switch choice {
            case .positive:
                chatResponder?.response(withMessage: positive)
            case .negative:
                chatResponder?.response(withMessage: negative)
            }
        }
        
        var body: some View {
            
            VStack(alignment: .leading) {
             
                if let prompt {
                    Text(prompt)
                        .font(.headline)
                        .padding(.bottom)
                }
                
                VStack(spacing: 16) {
                    Button(action: { onChoice(.positive) }) {
                        Text(positive).frame(maxWidth: .infinity)
                    }
                    .buttonStyleGlassOrFallback()
                    
                    Button(action: { onChoice(.negative) }) {
                        Text(negative)
                            .frame(maxWidth: .infinity)
                            
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .disabled(chatResponder == nil)
            }
            .padding()
            .background(.background.quinaryOrSelf(), in: .rect(cornerRadius: 12))
        }
    }
    
    struct MultipleChoices: View {
        
        @Environment(\.chatResponder) private var chatResponder
        
        @State private var selected: String?
        
        let options: [String]
        
        var body: some View {
            ChoiceList(
                selected: $selected,
                options: options,
                onSubmit: { chatResponder?.response(withMessage: $0) },
                itemView: { Text($0) })
            .disabled(chatResponder == nil)
        }
    }
}



import Combine
import AgentsModels

struct Showcase: View {
    private final class VM: ObservableObject {
        let items: [ChatSessionService.Message]
        
        init() {
            self.items = (Mocks.response().messages ?? [])
                .map { .init(value: $0) }
        }
        
    }
    
    @StateObject private var model = VM()
    
    var body: some View {
        ScrollView {
            LazyVStack {
                ForEach(model.items) { item in
                    MessageItemView(message: item, canUseResponderForChoices: true)
                }
            }
            .padding()
        }
    }
}

#Preview { Showcase() }
