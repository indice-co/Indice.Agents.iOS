import Foundation
import AgentsModels
import AgentsClient
import NetworkUtilities

/// Drives the real chat service and stream assembler without making network calls.
final class SessionAPI: AgentsClient.NetworkProcessor, @unchecked Sendable {
    enum Turn {
        case completed(DexChatMessage)
        case creationFailed
        case interrupted
        case suspended
        case limit
        case readOnly
    }

    let id = UUID()
    let newID = UUID()
    private let url = URL(string: "https://agents.test")!
    private let lock = NSLock()
    private var loads: [DexConversation?]
    private var turns: [Turn]
    private let beforeRefresh: (@Sendable () async -> Void)?
    private var requests: [ChatRequest] = []
    private var destinations: [UUID?] = []
    private var loadCount = 0

    var sent: [ChatRequest] { lock.withLock { requests } }
    var sentTo: [UUID?] { lock.withLock { destinations } }
    var reads: Int { lock.withLock { loadCount } }

    init(loads: [DexConversation?], turns: [Turn] = [], beforeRefresh: (@Sendable () async -> Void)? = nil) {
        self.loads = loads
        self.turns = turns
        self.beforeRefresh = beforeRefresh
    }

    var client: AgentsClient { client(history: true) }

    func client(history: Bool) -> AgentsClient {
        AgentsClient(configuration: .init(baseURL: url, options: history ? .all : []), processorBuilder: { self })
    }

    private var response: HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    }

    func fetch(request: URLRequest) async throws -> Response<()> {
        throw URLError(.unsupportedURL)
    }

    func fetch<D: Decodable>(request: URLRequest) async throws -> Response<D> {
        if request.url?.lastPathComponent == "agents" {
            return .init(try APIJSON.decoder().decode(D.self, from: Data("[]".utf8)), httpResponse: response)
        }
        if request.url?.lastPathComponent == newID.uuidString {
            let data = try APIJSON.encoder().encode(DexConversation(id: newID, title: "New conversation"))
            return .init(try APIJSON.decoder().decode(D.self, from: data), httpResponse: response)
        }
        let detail = lock.withLock {
            loadCount += 1
            return loads.isEmpty ? nil : loads.removeFirst()
        }
        guard request.url?.lastPathComponent == id.uuidString, let detail else {
            throw URLError(.notConnectedToInternet)
        }
        if reads > 1 { await beforeRefresh?() }
        let data = try APIJSON.encoder().encode(detail)
        return .init(try APIJSON.decoder().decode(D.self, from: data), httpResponse: response)
    }

    func openSSEStream<P: Decodable & Sendable>(request: URLRequest) async throws -> StreamResponse<P> {
        let body = try APIJSON.decoder().decode(ChatRequest.self, from: request.httpBody ?? Data())
        let destination = request.url?.pathComponents.compactMap(UUID.init(uuidString:)).last
        let turn = lock.withLock {
            requests.append(body)
            destinations.append(destination)
            return turns.isEmpty ? nil : turns.removeFirst()
        }
        guard let turn else { throw URLError(.badServerResponse) }
        var events: [DexChatResponseUpdate] = [.start(.init(conversationId: destination ?? newID))]
        var suspend = false
        switch turn {
        case .creationFailed:
            throw URLError(.notConnectedToInternet)
        case .completed(let message):
            let data = try APIJSON.encoder().encode([message])
            let messages = try APIJSON.decoder().decode(JSONValue.self, from: data)
            events.append(.delta(.init(path: "/messages", op: .add, value: messages)))
            events.append(.done(.init()))
        case .limit:
            events.append(.delta(.init(path: "/messages", op: .add, value: .array([.object(["role": .string("assistant")])]))))
            events.append(.delta(.init(path: "/limitReached", op: .add, value: .bool(true))))
            events.append(.done(.init()))
        case .readOnly:
            events.append(.error(.init(reason: "Read-only")))
        case .interrupted:
            events.append(.delta(.init(path: "/messages", op: .add, value: .array([.object(["role": .string("assistant")])]))))
        case .suspended:
            suspend = true
        }
        let frames = Frames(events: events, suspend: suspend)
        return .init(.init(next: {
            guard let frame = try await frames.next() else { return nil }
            let data = try APIJSON.encoder().encode(frame)
            return .init(data: try APIJSON.decoder().decode(P.self, from: data))
        }, onTermination: {}), httpResponse: response)
    }

    private actor Frames {
        var events: ArraySlice<DexChatResponseUpdate>
        let suspend: Bool
        init(events: [DexChatResponseUpdate], suspend: Bool) {
            self.events = events[...]
            self.suspend = suspend
        }

        func next() async throws -> DexChatResponseUpdate? {
            if let event = events.popFirst() { return event }
            if suspend { try await Task.sleep(nanoseconds: 20_000_000_000) }
            return nil
        }
    }
}
