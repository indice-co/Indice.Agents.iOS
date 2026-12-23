import Foundation
import Testing
import AgentsModels
import AgentsClient
@testable import AgentsUI

struct ContentRoutingTests {
    @Test(arguments: ChatMessagePart.MediaType.allCases)
    func wireTypesHaveExplicitRenderingContracts(_ type: ChatMessagePart.MediaType) {
        let key = type.displayKey(name: "showWeather")

        func check<T>(_ identifier: AgentMediaType<T>, _: T.Type) {
            #expect(identifier.rawValue == type.rawValue)
            #expect(key == .mediaType(type.rawValue))
        }

        switch type {
        case .plainText: check(.plainText, String.self)
        case .markdown: check(.markdown, String.self)
        case .html: check(.html, String.self)
        case .png: check(.png, AgentImage.self)
        case .jpeg: check(.jpeg, AgentImage.self)
        case .svg: check(.svg, AgentImage.self)
        case .gif: check(.gif, AgentImage.self)
        case .webp: check(.webp, AgentImage.self)
        case .imageReference: check(.imageReference, AgentImage.self)
        case .json: check(.json, JSONValue.self)
        case .indiceHTML: check(.indiceHTML, JSONValue.self)
        case .indiceSVG: check(.indiceSVG, JSONValue.self)
        case .multipleChoice: check(.multipleChoice, MultipleChoice.self)
        case .callout: check(.callout, Callout.self)
        case .confirmation: check(.confirmation, Confirmation.self)
        case .file: check(.file, FileReference.self)
        case .stripePayment: check(.stripePayment, StripePayment.self)
        case .vivaPayment: check(.vivaPayment, VivaPayment.self)
        case .clientFunction:
            #expect(key == .clientFunction(ClientFunction.Name<WeatherReport>.showWeather.rawValue))
            #expect(type.displayKey(name: nil) == nil)
        case .functionCallRequest, .functionCallResponse, .confirmationRequest, .confirmationResponse:
            #expect(key == nil)
        }
    }

    @Test func displayOverridesUseTheMappersResolvedValues() throws {
        let message = Prompt.assistant(
            .plainText("data:text/markdown,%2A%2Ahello%2A%2A"),
            .init(value: "data:image/png;base64,AA==", contentType: .png),
            .init(value: #"{"url":"https://example.com/photo"}"#, contentType: .imageReference),
            .init(value: #"{"options":[42,"Yes",""]}"#, contentType: .multipleChoice),
            .init(value: "{}", contentType: .confirmation),
            .init(value: #"{"text":"Notice"}"#, contentType: .callout),
            .init(value: #"{"city":"Athens","temperature":0}"#, contentType: .clientFunction, name: "showWeather"),
            .init(value: #"{"total":10}"#, contentType: .json)
        )
        let parts = try #require(message.content?.parts)
        let inputs = zip(ChatSessionService.Message(value: message).items, parts).map(ContentInput.init)

        #expect(inputs[0].key == .display(.markdown))
        #expect(try inputs[0].decode(String.self) == "**hello**")
        #expect(try inputs[1].decode(AgentImage.self) == .data(Data([0]), mediaType: "image/png"))
        #expect(inputs[2].key == .display(.imageReference))
        let url = try #require(URL(string: "https://example.com/photo"))
        #expect(try inputs[2].decode(AgentImage.self) == .url(url))
        #expect(try inputs[3].decode(MultipleChoice.self).options == ["Yes"])
        #expect(try inputs[4].decode(Confirmation.self).confirmText == "Yes")
        #expect(try inputs[5].decode(Callout.self).severity == .info)
        #expect(try inputs[6].decode(WeatherReport.self).city == "Athens")
        #expect(try inputs[7].decode(JSONValue.self) == .object(["total": .integer(10)]))
    }

    @Test func customMediaAndFunctionsStaySeparateFromOperations() {
        let media = ChatMessagePart(value: "{}", contentType: " Application/Vnd.Sample+Json ; v=1 ", name: "score")
        let function = ChatMessagePart(value: "{}", contentType: .clientFunction, name: "Score")
        let identifier: AgentMediaType<JSONValue> = "application/vnd.sample+json"

        #expect(input(media).key == .display(identifier))
        #expect(input(function).key == .clientFunction("Score"))
        #expect(input(function).key != .clientFunction("score"))

        for request in [Prompt.future, Prompt.payment, Prompt.part("Unknown", "{")] {
            #expect(input(request).key == nil)
        }
    }

    @MainActor
    @Test func cacheFollowsThePartAndPayloadTypeAcrossStreamingUpdates() throws {
        final class Invoice: Decodable, Sendable {
            let total: Int
        }

        let cache = ContentPayloadCache()
        var part = ChatMessagePart(value: "{", contentType: "application/vnd.invoice+json")
        #expect(cache.decode(Invoice.self, from: input(part), delivery: .streaming) == nil)

        part.value = #"{"total":1}"#
        let first = try #require(cache.decode(Invoice.self, from: input(part), delivery: .streaming))
        #expect(cache.decode(Invoice.self, from: input(part), delivery: .complete) === first)

        part.value = #"{"total":2}"#
        #expect(cache.decode(Invoice.self, from: input(part), delivery: .complete)?.total == 2)
        #expect(cache.decode(JSONValue.self, from: input(part), delivery: .complete) == .object(["total": .integer(2)]))
    }

    @MainActor
    @Test func optionalModelsStillRequireValidJSON() throws {
        let cache = ContentPayloadCache()
        var part = ChatMessagePart(value: "{", contentType: "application/vnd.example+json")
        #expect(cache.decode(Int?.self, from: input(part), delivery: .streaming) == nil)

        part.value = "42"
        let number = try #require(cache.decode(Int?.self, from: input(part), delivery: .complete))
        #expect(number == 42)
    }

    @MainActor
    @Test func aFailedOverrideLeavesTheBuiltInContentAvailable() throws {
        struct StricterModel: Decodable, Sendable {
            let requiredField: Int
        }

        let part = ChatMessagePart(value: #"{"text":"Notice"}"#, contentType: .callout)
        let cache = ContentPayloadCache()
        #expect(cache.decode(StricterModel.self, from: input(part), delivery: .complete) == nil)
        #expect(try input(part).decode(Callout.self).text == "Notice")

        let malformed = ChatMessagePart(value: #"{"text":123}"#, contentType: .callout)
        #expect(cache.decode(JSONValue.self, from: input(malformed), delivery: .complete) == nil)

        #if DEBUG
        let failure = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "sensitive value"))
        #expect(ContentPayloadCache.reason(for: failure) == "Invalid data")
        #endif
    }

    private func input(_ part: ChatMessagePart) -> ContentInput {
        let message = ChatSessionService.Message(value: Prompt.assistant(part))
        return ContentInput(item: message.items[0], part: part)
    }
}
