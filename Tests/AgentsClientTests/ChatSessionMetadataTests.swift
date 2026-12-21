import AgentsModels
import Combine
import Foundation
import NetworkUtilities
import Testing
@testable import AgentsClient

@MainActor
struct ChatSessionMetadataTests {
    @Test func multipartRequestPreservesVisibleAttachmentsInOrder() async throws {
        let api = MetadataAPI()
        let service = ChatService(sessionStore: nil, repository: .init(endpoint: api.url, client: api))
        let session = try await service.chat(id: api.id)
        let image = ChatMessagePart.png(Data([0x89, 0x50, 0x4E, 0x47]), name: "Receipt")
        let prompt = ChatMessagePart.plainText("Read this receipt")
        try await session.send(request: .init(parts: [image, prompt]))

        let lastUser = session.messages.value.last(where: \.isUserMessage)
        #expect(lastUser?.value.content?.parts == [image, prompt])
    }

    @Test(arguments: [false, true])
    func operationReplySendsBothPartsAndOnlyDisplaysTheAnswer(streaming: Bool) async throws {
        let api = MetadataAPI()
        let service = ChatService(sessionStore: nil, repository: .init(endpoint: api.url, client: api))
        let session = try await service.chat(id: api.id)
        let request = try ChatRequest.operationResponse(.paymentRequest(method: "Card"), requestId: "call-1")

        if streaming { try await session.sendStream(request: request) }
        else { try await session.send(request: request) }

        let body = try #require(api.lastPostBody)
        #expect(try APIJSON.decoder().decode(ChatRequest.self, from: body) == request)
        let lastUser = session.messages.value.last(where: \.isUserMessage)
        let user = try #require(lastUser)
        #expect(user.items.map(\.content) == [.text("Card")])
    }

    @Test(arguments: [false, true], [false, true])
    func newChatsLoadTheirTitleOnceAndOpenedChatsReuseIt(streaming: Bool, existing: Bool) async throws {
        let api = MetadataAPI()
        let service = ChatService(sessionStore: nil, repository: .init(endpoint: api.url, client: api))
        let session = existing ? try await service.chat(id: api.id) : await service.newChat()
        var snapshots: [ChatSessionMetadata] = []
        let token = session.metadata.sink { snapshots.append($0) }
        defer { token.cancel() }

        let initial = try #require(snapshots.first)
        let history = session.messages.value
        #expect(initial.title == (existing ? "Planning" : nil))
        #expect(initial.usage?.questionsUsedCount == (existing ? 3 : nil))
        #expect(history.map(\.text) == (existing ? ["Saved history"] : []))

        for turn in 1...2 {
            if streaming { try await session.sendStream(message: "Next") }
            else { try await session.send(message: "Next") }
            if turn == 1 && !existing {
                try await waitUntil { snapshots.last?.title == "Planning" }
            }
        }

        let metadata = try #require(snapshots.last)
        #expect(metadata.id == api.id)
        #expect(metadata.usage?.questionsUsedCount == 4)
        #expect(metadata.usage?.questionsLimitCount == 10)
        #expect(metadata.usage?.totalTokenCount == (existing ? 900 : nil))
        #expect(metadata.title == "Planning")
        #expect(metadata.createdAt == initial.createdAt)
        #expect(metadata.lastActivityAt == initial.lastActivityAt)
        #expect(metadata.messageCount == initial.messageCount)
        #expect(await session.lastResponse?.usage?.totalTokenCount == 15)
        #expect(Array(session.messages.value.prefix(history.count)) == history)
        #expect(session.messages.value.suffix(4).map(\.text) == ["Next", "Reply", "Next", "Reply"])
        #expect(api.methods == (existing ? ["GET", "POST", "POST"] : ["POST", "GET", "POST"]))
        #expect(snapshots.count == (existing ? 2 : 4))
        if !existing { #expect(snapshots[1] == .init(id: api.id)) }
    }

    @Test func failedTitleLookupLeavesTheReplyUsableAndIsNotRetried() async throws {
        let api = MetadataAPI(failDetail: true)
        let service = ChatService(sessionStore: nil, repository: .init(endpoint: api.url, client: api))
        let session = await service.newChat()
        var metadata = ChatSessionMetadata()
        let token = session.metadata.sink { metadata = $0 }
        defer { token.cancel() }

        try await session.sendStream(message: "First")
        try await waitUntil { api.methods == ["POST", "GET"] }
        try await session.send(message: "Second")
        #expect(api.methods == ["POST", "GET", "POST"])
        #expect(metadata.title == nil)
        #expect(metadata.usage?.questionsUsedCount == 4)
        #expect(session.messages.value.map(\.text) == ["First", "Reply", "Second", "Reply"])
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try #require(condition())
    }

    @Test func disabledQuestionLimitPreservesLoadedTokenTotals() async throws {
        let api = MetadataAPI(usage: #"{"totalTokenCount":15}"#)
        let service = ChatService(sessionStore: nil, repository: .init(endpoint: api.url, client: api))
        let session = try await service.chat(id: api.id)
        var metadata = ChatSessionMetadata()
        let token = session.metadata.sink { metadata = $0 }
        defer { token.cancel() }
        try await session.send(message: "Next")
        #expect(metadata.usage == DexChatUsage(totalTokenCount: 900))
        #expect(api.methods == ["GET", "POST"])
    }
}

private final class MetadataAPI: AgentsClient.NetworkProcessor, @unchecked Sendable {
    let url = URL(string: "https://agents.test")!
    let id = UUID()
    let usage: String
    let failDetail: Bool
    private let lock = NSLock()
    private var requests: [String] = []
    private var postBody: Data?
    var lastPostBody: Data? { lock.withLock { postBody } }
    var methods: [String] { lock.withLock { requests } }

    init(usage: String = #"{"totalTokenCount":15,"questionsUsedCount":4,"questionsLimitCount":10}"#, failDetail: Bool = false) {
        self.usage = usage
        self.failDetail = failDetail
    }

    private func record(_ request: URLRequest) -> HTTPURLResponse {
        lock.withLock {
            requests.append(request.httpMethod ?? "")
            if request.httpMethod == "POST" { postBody = request.httpBody }
        }
        return HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    }

    func fetch(request: URLRequest) async throws -> Response<()> {
        .init((), httpResponse: record(request))
    }

    func fetch<D: Decodable>(request: URLRequest) async throws -> Response<D> {
        let response = record(request)
        if request.httpMethod == "GET" && failDetail { throw URLError(.notConnectedToInternet) }
        let json = request.httpMethod == "GET" ? #"""
            {"id":"\#(id)","title":"Planning","createdAt":"2026-09-01T12:00:00Z","lastActivityAt":"2026-09-02T12:00:00Z",
             "messageCount":6,"usage":{"totalTokenCount":900,"questionsUsedCount":3,"questionsLimitCount":10},
             "messages":[{"role":"assistant","content":{"parts":[{"value":"Saved history"}]}}]}
            """# : #"{"conversationId":"\#(id)","messages":\#(Self.messages),"usage":\#(usage)}"#
        return .init(try APIJSON.decoder().decode(D.self, from: Data(json.utf8)), httpResponse: response)
    }

    func openSSEStream<P: Decodable & Sendable>(request: URLRequest) async throws -> StreamResponse<P> {
        let frames = MetadataFrames([
            #"{"type":"start","conversationId":"\#(id)"}"#,
            #"{"type":"delta","op":"add","path":"/messages","value":\#(Self.messages)}"#,
            #"{"type":"delta","path":"/usage","value":\#(usage)}"#,
            #"{"type":"done"}"#
        ])
        return .init(.init(next: {
            guard let frame = await frames.next() else { return nil }
            return .init(data: try APIJSON.decoder().decode(P.self, from: Data(frame.utf8)))
        }, onTermination: {}), httpResponse: record(request))
    }

    private static let messages = #"[{"role":"assistant","content":{"parts":[{"value":"Reply"}]}}]"#
}

private actor MetadataFrames {
    private var frames: ArraySlice<String>
    init(_ frames: [String]) { self.frames = frames[...] }
    func next() -> String? { frames.popFirst() }
}
