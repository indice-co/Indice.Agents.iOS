# Indice.Agents

`AgentsModels` contains raw Codable/Sendable API values. Every API payload adopts
`APIModel`. `AgentsClient` contains internal repositories, the service actors, and
`AgentsClient`, the consumer entry point. Ordinary requests keep using Indice
NetworkClient 1.5.2 and its URLRequest builder.

## Using the services

```swift
import AgentsClient
import AgentsModels

let agents = AgentsClient()
// Complete the existing login flow before making API calls.
let available = try await agents.agentsService.agents()
let page = try await agents.chatsService.chats(
    paging: .init(page: 1, size: 20, sort: "lastActivityAt-"),
    filter: .init(search: "support")
)
let profile = try await agents.profileService.profile()
```

The existing showcase identity configuration and service URLs remain the default.
Document ingestion/clearing additionally requires the `ingest` OAuth scope. Opt in
before login with `AgentsClient(requestIngestionScope: true)` when the identity
client registration and user have that permission. Default chat login scopes do
not change. Guest response payloads are modeled; guest authentication is not
implemented in this version.

For source files use `sourcesService.source(path:download:)`. The result contains
raw bytes, content type, suggested filename, and final URL. Favicon methods return
the same result and use NetworkClient's normal redirect handling.

Document ingestion takes `DocumentIngestRequest`. `FileParam` describes a **local
file**, filename, and MIME type; the repository sends its bytes in multipart form.
Its Codable representation is for local storage, not a JSON upload body. The API
requires `markdownSourceFile`; `actualSourceFile` and `actualSourceUrl` are mutually
exclusive. An ingestion convenience method accepts a local markdown URL.

## Floating Agent UI (iOS)

Create a configuration handle using your configured client, and attach it to a
stable root view:

```swift
import AgentsUI

// Keep this alongside the client in your app's state or dependency container.
let agentsUI = AgentsUIHandle(client: agents, theme: .default)

// In your scene's view hierarchy:
EntryView()
    .presentingAgentsUI(agentsUI)
```

The modifier owns a separate window in the root view's scene. Its bubble stays
above the app's content and sheets, can be dragged within the safe area, and lets
touches outside its bounds reach the app. Tapping it opens the Agent UI as a
sheet; closing returns to the bubble and retains the conversation and draft.
On iOS 18 and later, the sheet zooms from and back to the bubble's current
position. Earlier versions use the standard sheet transition. Reduce Motion
disables the presentation and dismissal animations.
Keyboard ownership and touch pass-through are restored after either the close
button or an interactive dismissal completes.
Removing the modified root view removes the overlay too.

Apply the modifier once per scene. `AgentsUIHandle` currently carries the client
and theme; window and presentation state belong to the modifier. Supply a new
handle to change configuration. Changing the client starts a new Agent UI session.

## Streaming a conversation

```swift
let conversation = await agents.chatsService.newChat()
// On MainActor, subscribe to conversation.messages, .metadata and .streamState.
// Subscribe before starting the task to see the first reply grow.
let task = Task {
    try await conversation.sendStream(
        request: .init(text: "Hello", agentName: available.first?.name)
    )
}
// task.cancel() stops the current reply and closes its connection.
```

Both new chats and follow-ups use the same session service. `send(request:)`
provides the non-streaming alternative. `chat(id:)` loads existing history.
It also seeds `metadata`, a read-only publisher of `ChatSessionMetadata` containing
the conversation ID, title, dates, saved message count, and conversation usage.
New chats publish empty metadata first and their ID as soon as it arrives.
Completed REST and streaming turns update the question counters from the reply.
After a new chat's first completed, non-limit reply, the session fetches its detail
once in the background and publishes the server-generated title when available.
Follow-up sends can proceed while the title loads. Opening a chat from history
supplies its timestamps, saved message count, and cumulative token totals.
Per-turn token counts are available on `lastResponse.usage`.
Messages have a stable local UUID for display and a separate optional server
`messageId` string. The feedback endpoint requires a persisted UUID message ID;
pass a UUID only when the server's message ID can be converted to one. `like: true`
likes, `false` dislikes, and `nil` clears feedback.

Service observation uses MainActor Combine subjects. `messages` publishes content
parts as they grow; `streamState` publishes transient progress labels and terminal
states. A completed response is also available as `lastResponse`. Only `done`
commits a streamed response. Cancellation/disconnection preserves visible partial
text with an incomplete delivery state; a server `error` frame discards the failed
answer. One send at a time is allowed per session. Cancel the task before starting
another turn. The showcase demonstrates first-turn streaming, progress, stopping,
and incomplete reply labels.

Incoming patches are applied in order on a separate actor, independently of UI
rendering. The service materializes and publishes the accumulated response at
75 ms intervals while it changes, coalescing progress labels too. A slow UI has
only one publication in flight; newer patches remain in the accumulator. `done`
flushes immediately. Cancellation and disconnection also preserve changes that
have not reached a presentation tick. Timer tasks finish before terminal state
is published, so they cannot overwrite completion or a later turn.

## Building chat parts

Use the `ChatMessagePart` factories to pair each payload with its media type.
For a multipart request, put the prompt in one text part. The session reads it
from there when `ChatRequest.text` is omitted.

```swift
let request = ChatRequest(parts: [
    .plainText("What is on this receipt?"),
    .jpeg(receiptData, name: "Receipt")
])
try await conversation.sendStream(request: request)
```

For an operation, pass the original request ID and a typed response.
`operationResponse` creates both the visible text and the JSON result with
the same request ID.

```swift
let reply = try ChatRequest.operationResponse(.paymentRequest(method: "Card"), requestId: requestId)
try await conversation.sendStream(request: reply)
```

On both requests and responses, `part.mediaType` resolves known
`ChatMessagePart.MediaType` values. `part.contentType` retains the exact string,
including parameters and types introduced by newer servers.

## Answering operations in AgentsUI

The composer follows the last operation request on the latest completed assistant
message, even when that row scrolls offscreen. You can submit an inline choice
or type an answer. The composer filters operation labels, codes and payment
methods locally as you type. Tapping a suggestion fills the field for editing.
Send uses the final text. An exact operation label or code selects the
corresponding code, ignoring case. For duplicate labels, pick a suggestion
with the intended code or use the inline choice.

Both `AgentsHostConfiguration` and `SessionScreen` default to
`.sendInCurrentChat`. Unmatched text goes to the current operation after
trimming. An unknown operation receives ordinary text without a request ID.
To let users decide where to send these messages, enable `.offerNewChat`.

```swift
AgentsHostScreen(
    client: client,
    configuration: .init(pendingChoicePolicy: .offerNewChat)
)
```

For a standalone screen, use `SessionScreen(client, pendingChoicePolicy: .offerNewChat)`.
Users can send the answer anyway, cancel to keep editing, or move the draft to
a new chat for review. Moving a draft sends nothing and carries no request ID.
One-time codes stay in the original chat. With history hidden, users can return
to the pending operation until the service confirms the first saved reply in
the new chat. A failed, blocked or interrupted send keeps that option available.

If a new prompt arrives while you type, Send asks for confirmation. Submitting
an inline choice clears the draft when the send starts. For one-time codes, the
built-in composer displays “Code sent” and sends the code and challenge in JSON.
The public `ChatRequest.operationResponse` factory still uses the code as its text.

After an interrupted operation reply, the screen reloads the conversation once
and lets you refresh manually if that fails. It never resends an answer on its
own. Read-only conversations and exhausted session limits disable both ways of
submitting. A refused turn can end with `done` and `limitReached` set to true.
The session removes the local echo and keeps the response in `lastResponse`.

### Custom workflow operations

Use `.agentsOperation` for a workflow that expects a structured answer. The
case-sensitive name must match the server's port. The request model only needs
to decode and the response model only needs to encode.

```swift
import SwiftUI
import AgentsClient
import AgentsModels
import AgentsUI

struct ReviewRequest: Decodable, Sendable {
    let number: Int
}

struct ReviewResponse: Encodable, Sendable {
    let approved: Bool
}

extension AgentOperation<ReviewRequest, ReviewResponse> {
    static let reviewInvoice: Self = "ReviewInvoice"
}

struct InvoiceChat: View {
    let client: AgentsClient

    var body: some View {
        AgentsHostScreen(client: client)
            .agentsOperation(.reviewInvoice, composer: .disabled) { request, context in
                VStack {
                    Text("Invoice #\(request.number)")

                    if let responder = context.responder {
                        Button("Approve") {
                            responder.respond(.init(approved: true), displayText: "Approved")
                        }
                        Button("Decline") {
                            responder.respond(.init(approved: false), displayText: "Declined")
                        }
                    }
                }
            }
    }
}
```

Attach the modifier to the host, a standalone `SessionScreen` or their ancestor.
The closest registration wins. The SDK reserves the five built-in names for
[presentation overrides](#customizing-built-in-operations). An unregistered
custom operation keeps the ordinary unknown-operation behavior.

- The default `.ordinaryMessages` allows text under `PendingChoicePolicy`.
  The composer sends ordinary messages without a structured answer.
- `.disabled` locks the editor while the request is pending. The custom view
  provides the action. An accepted answer clears the draft.
- `.response` converts submitted text into a typed answer. The operation can
  also provide local suggestions and inline controls.
- Only the active completed request in a writable session has a responder.
  Earlier requests still render. A malformed registered request shows a generic
  placeholder and blocks replies. Streaming and history loading never submit answers.
- Start app-specific work from user actions. The app owns asynchronous work and
  cancellation. Call `respond` on the main actor when the result is ready.
  Stale, blocked and unencodable replies are silently ignored. Keep secrets
  out of `displayText`, which is shown in chat and saved in history.

With `AgentsClient` alone, decode the original `ChatMessagePart` and use the
resulting call to build a turn. The SDK accepts the request object directly,
under `data` or under `data.value`. Envelope keys also accept PascalCase.
The part's original request ID accompanies both the text and the JSON answer.

```swift
let operation = AgentOperation<ReviewRequest, ReviewResponse>.reviewInvoice
let call = try operation.decode(part)
// After the user approves call.request.number
let turn = try call.response(.init(approved: true), displayText: "Approved")
try await conversation.sendStream(request: turn)
```

### Answering custom operations from the composer

To let users type an answer, use `.response` with the same operation and models.
Here the suggestions are editable shortcuts. The user can also type “yes” or “no”.

```swift
struct InvoiceReplyChat: View {
    let client: AgentsClient

    var body: some View {
        AgentsHostScreen(client: client)
            .agentsOperation(
                .reviewInvoice,
                composer: .response(
                    suggestions: { _ in ["Approve", "Decline"] },
                    validate: { request, text in
                        let approved: Bool
                        switch text.lowercased() {
                        case "approve", "yes": approved = true
                        case "decline", "no": approved = false
                        default: return .invalid("Enter yes or no for invoice #\(request.number).")
                        }

                        return .valid(
                            response: .init(approved: approved),
                            displayText: approved ? "Approved" : "Declined"
                        )
                    }
                )
            ) { request, _ in
                Text("Approve invoice #\(request.number)?")
            }
    }
}
```

For free-form input, use `.response { request, text in … }` without suggestions.
Both closures run on the main actor. Derive suggestions locally from the request.
The SDK filters them while typing. A tap fills the draft without submitting it.

Only Send invokes the validator, after any confirmation for a changed prompt.
It receives the final text with surrounding whitespace and newlines removed.
`.invalid` keeps the draft and displays the supplied message until the next edit
or request change. `.valid` uses the same correlated response as an inline answer.
Neither result falls back to plain text or triggers the new-chat choice dialog.
If the request ends while the user is typing, the SDK asks before sending the
draft as a regular chat message.

### Customizing built-in operations

Use the built-in name with `.agentsOperation` to replace a single request's
view. Swift infers the request and available actions. The SDK keeps control of
the composer, suggestions, request ID and response encoding.

```swift
struct PaymentChat: View {
    let client: AgentsClient

    var body: some View {
        AgentsHostScreen(client: client)
            .agentsOperation(.paymentRequest) { request, context in
                VStack(alignment: .leading) {
                    ForEach(request.methods, id: \.self) { method in
                        Button(method) {
                            context.responder?.select(method)
                        }
                        .disabled(context.responder == nil)
                    }
                }
            }
            .agentsOperation(.userInputRequest) { request, _ in
                Text(request.message).font(.headline)
            }
    }
}
```

| Built-in name | Request data | How the user answers |
|---|---|---|
| `.operationRequest` | `request.options` with `operation` and `description` | `context.responder?.select(option)` or the composer |
| `.paymentRequest` | `request.methods` | `context.responder?.select(method)` or the composer |
| `.userInputRequest` | `request.message` | Composer |
| `.challengeRequestPort` | `request.message` | Composer |
| `.otpRequest` | `request.expirationDate` | One-time code entry with “Code sent” in the transcript |

Only the two choice views expose `context.responder`. It is available for the
active, completed request with at least one choice in a writable session.
Pass an original choice from the request on a user action. The SDK ignores
stale or unlisted selections and clears the draft when a send starts.

The closest override wins. Each unregistered built-in keeps its default view.
Incomplete or malformed requests keep the SDK's loading or unavailable state.

## Rendering message content

Use each service message's `items` array to render the ordered `content.parts`.
A single message can contain text, an HTML card, an image, and more text. Each
`ChatContentItem` has an ID (its part index), optional caption, and a `content` enum:

```swift
for item in message.items {
    switch item.content {
    case .text(let text): /* plain text component */ break
    case .markdown(let markdown): /* Markdown component */ break
    case .html(let html): /* HTML component */ break
    case .imageData(let data, let mediaType): /* decoded image bytes */ break
    case .imageURL(let url): /* remote image component */ break
    case .multipleChoice(let choice): /* choice.options */ break
    case .callout(let callout): /* callout.severity, title, text */ break
    case .confirmation(let confirmation): /* prompt, confirmText, cancelText */ break
    case .operation(let requestId, let operation): /* present the operation and correlate its reply */ break
    case .clientFunction(let function): /* .showWeather(report) or .custom(name:arguments:) */ break
    case .file(let file): /* file.fileName, file.contentType, file.length */ break
    case .stripePayment(let payment): /* StripePayment with an optional PaymentSession */ break
    case .vivaPayment(let payment): /* VivaPayment with an optional PaymentSession */ break
    case .custom(let part): /* original part for a future media type or operation name */ break
    case .unsupported(let mediaType): /* recognized format without a renderer */ break
    case .unavailable(let mediaType): /* loading/error placeholder */ break
    }
}
```

The mapper decodes whole data URIs: `data:text/html;base64,...` becomes `.html`,
whereas `data:image/png;base64,...` becomes `.imageData`. It also handles literal
HTML, percent-encoded data URIs, and the web client's image JSON envelope. It uses
the API's part boundaries rather than scanning or splitting ordinary prose.
`ChatContentMapper.items(for:)` is also available when working with raw models.

The raw API payload remains in `message.value`. `message.text` is a prose-only
convenience for previews; rendering it alone intentionally omits HTML and images.
Part IDs stay stable during appended text, and unchanged decoded parts are reused
between streaming updates. Malformed or incomplete encoded content gets an
unavailable item instead of exposing the encoded bytes as chat text. Data URI
payloads are limited to 8 MiB after decoding.

The showcase provides native text, inline Markdown, local/remote images, and an
automatically sized HTML view. HTML uses isolated, nonpersistent WebKit storage,
disabled content scripts, and restricted resource loading. Links open externally
only on a tap. Confirmations and multiple-choice prompts send the selected label
verbatim when the latest message has no pending operation.
The mapper matches the web defaults: unknown callout severity becomes `info`,
confirmation labels default to Yes/No, and blank/non-string options are ignored.

Client functions, file references, and Stripe and Viva payments decode into models.
The built-in view shows a placeholder for these parts. It does not execute functions,
download files, or initiate checkout. For previews use `message.text`. Raw payloads
in `message.value` and `DexChatResponse.text` can include payment session secrets.

An unfamiliar media type or a complete function call request with an unfamiliar
operation name produces `.custom(ChatMessagePart)`. The part retains the original
content type and parameters, name, request ID, and value. Incomplete requests stay
`.unavailable` until the stream supplies the missing data. Unknown display functions
stay within `.clientFunction` and carry their arguments as `JSONValue`.

## Custom chat views

Pair each identifier with the model that decodes its JSON. Swift infers the
closure's argument type from the identifier. Include the second argument when
you need message metadata or a way to send a reply.

```swift
import SwiftUI
import AgentsClient
import AgentsModels
import AgentsUI

struct Invoice: Decodable, Sendable {
    let number: Int
}

extension AgentMediaType<Invoice> {
    static let invoice: Self = "application/vnd.example.invoice+json"
}

extension ClientFunction.Name<Invoice> {
    static let showInvoice: Self = "showInvoice"
}

struct Chat: View {
    let client: AgentsClient

    var body: some View {
        AgentsHostScreen(client: client)
            .agentsClientFunction(.showInvoice) { invoice in
                Text("Invoice #\(invoice.number)")
            }
            .agentsMediaType(.invoice) { invoice, context in
                VStack {
                    Text("Invoice #\(invoice.number)")

                    if let responder = context.responder {
                        Button("Show details") {
                            responder.send("Show details for invoice #\(invoice.number)")
                        }
                    }
                }
            }
    }
}
```

Attach modifiers to `AgentsHostScreen`, `SessionScreen` or an ancestor. The
closest registration for each identifier wins. Function names are case-sensitive.
Media types ignore case and parameters. Built-in identifiers include
`.showWeather` (`WeatherReport`), `.markdown` (`String`), `.multipleChoice`
(`MultipleChoice`) and `.png` (`AgentImage`, either bytes or a URL).

The view replaces the entire part, including its caption. If decoding fails,
the SDK waits for streaming to finish, then uses its built-in view or a generic
unavailable message. Keep view builders free of side effects. Streaming and
history loading can rebuild them.

`context.responder` is available on the latest completed assistant message
when the session can accept an ordinary reply and no operation is pending.
Sending clears the draft and stale controls are ignored. For multiple choices
and confirmations, send an original label. Workflow requests and responses
remain under the session's control.

## Moving SSE support into NetworkClient later

The implementation contains detailed comments at the transport boundaries:

1. **`Streaming/NetworkClient+SSE.swift`** opens a fully prepared request through
   `URLSession.shared.bytes(for:)`, validates HTTP headers, and starts a byte-reading
   task. It does not access NetworkClient internals, interceptors, task storage,
   logging, decoders, or error mapping. Initial HTTP errors throw before returning
   the sequence; later errors arrive through iteration. The caller supplies a
   fresh JSON decoder factory.
2. **`Streaming/SSEParser.swift`** turns arbitrary byte fragments into SSE frames.
   It handles CR/LF/CRLF, UTF-8/BOM, comments, multiline data, `event`, `id`, and
   `retry`. Only a blank line commits an event. Incomplete data at EOF is discarded.
   SSE `event:` metadata and the JSON payload's `type` are distinct.
3. **`Streaming/ServerSentEvent.swift`** carries the typed payload and metadata and
   owns cancellation. The iterator retains the connection lifetime, including when
   iterating a temporary sequence. Cancel explicitly on an early exit; dropping all
   owners also cancels. `SSEEventChannel` buffers up to 32 events and targets a
   512 KiB payload budget, suspending the producer when full. It never drops
   patches because a consumer is slow. One larger frame may occupy the queue by
   itself; individual frames are limited to 8 MiB, and a suspended producer may
   retain one additional frame. Payload bytes are a queue budget, not a bound on
   decoded object memory, the assembled response, or URLSession's own buffers.
4. **`Streaming/StreamAuthorization.swift`** stays in Agents: it attaches the current
   IdentityClient credential and coalesces stream token refreshes. ChatRepository
   retries one rejected HTTP handshake after refreshing. It never replays an
   established stream. `retry` and `id` metadata do not enable automatic reconnects
   because these POSTs create chat turns.
5. **`Streaming/ChatStreamAssembler.swift`** also stays in Agents. It interprets
   start/status/delta/error/done and applies JSON Pointer patches. Missing/null
   path and op inherit their previous effective values; an empty path denotes the
   document root. Value never inherits. Unknown frame types are ignored. The bare
   done event commits the response already assembled from patches. The backend
   omits computed `text` from patches, so the assembler derives it from the parts.

The transport uses a single-consumer async sequence. Do not iterate a stream twice.
Normal HTTP errors retain status and a bounded response body in `SSEError.http`;
401 bodies are not read before the credential retry. The transport intentionally
has no automatic reconnection, login, or chat-specific termination policy.

## Contract source and compatibility

The supplied September 23 `agents.json` defines endpoint/model scope. Its five-way
stream discriminator agrees with the backend and web patch implementation. The
older streaming prose in endpoint descriptions is stale. Patch values are modeled
as arbitrary JSON even though OpenAPI describes the .NET `object` value narrowly.
Backend-only additions such as `ChatRequest.topic` are intentionally not included.

Raw names now follow the current contract (`DexConversation`, `DexChatResponse`,
`DexChatMessage`, `ConversationListItem`); obsolete Session/ChatResponse models are
removed. `ConversationListItemResultSet` aliases the shared `ResultSet` in
AgentsModels. `DexChatStreamStart` and the other concrete frame types also have
aliases matching OpenAPI's longer generated names. Use `APIJSON.decoder()` and
`APIJSON.encoder()` when decoding/encoding raw models outside the client to get the
same ISO date handling. Quoted numeric values are accepted by model decoding.

## Verification

Run `swift test` from this package. Tests cover raw contracts, SSE framing and
fragmentation, JSON Pointer compaction, streamed/REST response parity, errors,
cancellation, token refresh, request construction, multipart upload names, binary
resources, typed content ordering, data URI decoding, and partial content updates.
Streaming tests also cover queue capacity/byte budgets, slow consumers, large
bursts, pending publication acknowledgements, and timer/terminal flushing.
Transport tests use a local URLProtocol fixture while exercising
`URLSession.shared`; they do not call or mutate the live Agents backend.
