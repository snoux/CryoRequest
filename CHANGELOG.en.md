# Changelog

[简体中文](CHANGELOG.md) · **English** · [Quick start](README.en.md)

## Next major version (unreleased)

### Connections, progress and queues

- Cancelling an SSE connection and immediately starting another no longer lets the first connection’s preparation error close the second. Reconnect logs show the actual delay and attempt count.
- Each caller sharing a request can observe upload progress. Cancelling a caller unregisters only that caller. The last handler registered on a single result wins.
- Upload and download observers receive individual updates on start, pause, resume and cancellation. A batch with completed downloads and only paused downloads remaining reports a paused state.
- Queues start tasks in insertion order and remove waiting tasks by ID. They skip unused snapshots and progress calculations. Invalid uploads no longer cause recursive scheduling.
- Ordinary and complete response readers share transport, HTTP and business validation and preserve custom failure handling.

### Offline testing, parameters and field conversion

- Enable `stubEnabled` on a Debug client to simulate ordinary requests. Unmatched requests fail by default. Release builds reject ordinary requests if stubbing is enabled.
- Ordinary requests and direct uploads accept `query`. The client appends URL fields from the path, explicit query and URL-encoded parameters in order, preserving duplicate keys.
- Only the CryoCore product of CryoUtility 3.x is required. JSON and native decoding containers use the same field conversion rules.
- **Breaking change for develop users.** Replace `json.fields` with direct calls such as `json.int("age")`. Both `"18"` and `18` yield 18. For string, int, double and bool, use `default:` in place of `defaultValue:` and `intIfPresent` in place of `optionalInt`, with the same pattern for the other types. Empty strings are preserved. Use `json["age"].int` for strict type matching.
- `CryoSwiftyJSONUtils.normalize` expands one layer of stringified objects and arrays, preserves escaped text and returns nil for invalid input. `decodeFromJson` preserves whitespace between tokens, so separate numbers on adjacent lines cannot merge.

### Before upgrading

Check the host app’s `Package.resolved`. The CryoUtility 3.0.0 tag changed revision. This branch pins `96904dc`.

**Every ordinary request starts when preparation finishes.** In 2.0.0 with the default Alamofire 5.10.2 session, an unread `.allow` request could remain unstarted. Create an endpoint in advance and call `request` only after the user confirms an order, deletion or charge.

- Use a Swift 6.2+ toolchain. The SDK uses Swift 6 mode. Apps can stay in Swift 5 mode. Minimum platforms remain iOS 17, macOS 14, tvOS 17 and watchOS 10.
- Replace stored `[String: Any]` parameters with `CryoParameters`, an alias for `[String: any Sendable]`. Dictionary literals work directly. Ordinary requests also accept Encodable values, encoded synchronously before asynchronous preparation.
- Response, stream and upload models and custom transformation results must be Sendable. Keep mutable UI state on the main actor. Each async JSON read returns a fresh value. Extract value types or Data before sharing across tasks.
- Success, local failure, progress, queue callbacks, download delegates and session expiry notifications run on the main actor. Stream controls and callbacks do too. Framing and decoding run in the background. Global error handlers and log sinks must be thread-safe.

Put the following snippets in one file and replace the sample host. The examples assume the response `{"code":200,"data":{"user":{"name":"Mia"},"list":[{"name":"Mia"}]}}`.

```swift
import Foundation
import CryoRequest
import SwiftyJSON

// Reuse one client for endpoints with the same response format.
@MainActor let service = CryoRequest {
    $0.baseURL = "https://api.example.com"
    $0.authSession = .shared
    $0.responseConfig = .standard(successCodes: [200])
}
struct User: Decodable, Sendable { let name: String }
struct Card: CryoJSONParseable, Sendable {
    let name: String
    init?(json: JSON) {
        guard let name = json["name"].string else { return nil }
        self.name = name
    }
}
```

### Starting and cancelling requests

The client snapshots parameters before asynchronously loading credentials, adapting the request and applying duplicate rules. Preparation failure, cancellation during preparation and rejection prevent transmission. Replace `result.request` with `try await result.underlyingRequest()` to wait for preparation. Cancelling the underlying request affects everyone sharing it.

The default is `.allow`. Endpoint policies override the client. `.share` and `.reject` compare prepared credentials, URLs, headers, cookies, bodies and timeouts in registration order. Unknown credential revisions, custom encoding, streamed bodies and session interceptors force separate transfers. Sharing ends when the transfer completes. Reuse the same idempotency key for retries of one operation.

```swift
// Define this endpoint now and submit it on confirmation.
let submitEndpoint = CryoEndpoint(path: "/orders", duplicatePolicy: .reject)
@MainActor func confirmOrder(_ key: String) async throws {
    try await service.request(submitEndpoint, headers: [.idempotencyKey(key)]).success()
}

@MainActor func inspectSharedRequest() async throws {
    let endpoint = CryoEndpoint(path: "/profile", method: .get, duplicatePolicy: .share)
    let first = service.request(endpoint)
    let second = service.request(endpoint)
    print(try await first.underlyingRequest().id) // Inspect the underlying transfer ID.
    first.cancel() // Cancel only the first call.
    print(try await second.model(String.self, keyPath: "user.name")) // Mia
}
```

### Responses, failures and logging

- Business rules, field selection, decoding and transformations run in the background. Custom parsers and response closures must be `@Sendable`. Update UI state in main-actor callbacks.
- Each shared handler receives a common failure once per transfer. Local failures are delivered per read. Silent handlers, raw reads and separate handlers retain their own behavior. Session expiry checks the current account.
- A transfer produces one full network log. Later decoding diagnostics include the request ID, model and path, even if the first read succeeded with error-only logging. File contents stay out of logs. Release logging remains off. Reads do not cache parsed results.
- Use `map` for custom parsing after validation. Returning nil is valid. Throwing fails only that read. Use `success()` to validate without extracting data. For an empty HTTP 204, choose `.raw` when no business code is required.
- `model` and `models` accept Decodable and CryoJSONParseable. Decodable takes priority when a model conforms to both. Use `map` for explicit manual parsing or literal keys containing dots. New paths support dotted keys and array indices. An invalid element fails the entire array.
- Deprecated `jsonModel` and `jsonModels` treat paths as literal keys and filter invalid array elements. A legacy single-model parser returning nil still fails.

```swift
@MainActor func readProfile() async throws {
    let result = service.request(.init(path: "/profile", method: .get))
    // Decode both model types.
    let user = try await result.model(User.self, keyPath: "user")
    let cards = try await result.models(Card.self, keyPath: "list")
    let text = try await result.map { $0["user"]["name"].stringValue }
    print(user.name, cards[0].name, text) // Mia Mia Mia

    // Use custom parsing or read a literal key containing a dot.
    let manual = try await result.map { Card(json: $0["user"]) }
    let literal = try await result.map { $0["user.name"].string }
    print(manual?.name as Any, literal as Any) // Optional("Mia") nil

    // These legacy calls still compile with deprecation warnings.
    _ = try await result.jsonModel(Card.self, keyPath: "user")
    _ = try await result.jsonModels(Card.self, keyPath: "list")
    _ = try await result.jsonModel(parser: { $0["user"]["name"].string })

    // A response containing only {"code":200} is sufficient.
    try await service.request(.init(path: "/mark-read")).success()
}
```

### File transfers and queues

- Client transfers reuse the session, credentials, timeouts, headers, adaptation, refresh and error rules. Cross-origin requests are isolated by default and cross-origin redirects are rejected. Use separate clients for different servers and explicitly share a session when necessary.
- Use `file:` for one file or `files:` for a multipart form. POST, PUT and PATCH accept Data, file URLs, text fields and request headers. Automatic encoding generates the boundary. A failed decode does not repeat the upload.
- Download a GET endpoint or absolute URL. Parameters go in the query. The default folder is `Caches/CryoRequest`. Existing files cause an error. Failure or cancellation removes temporary files. Pause and resume work within the process. Non-2xx bodies are limited to 64 KiB. JSON downloads are allowed by default. Set `validateJSON: true` to apply response rules and the 64 KiB validation limit to JSON.
- Client queues reuse compatible configurations and reject conflicts. Authenticated queues require CryoSession or the built-in token manager. Tasks cannot resume with another account’s credentials. Cancellation releases pause controls. Requeueing clears old failures and progress.
- Standalone managers and shared pools remain available. The old upload pool removes registrations before asynchronous cleanup and preserves queues with another model type. Model decoding errors fail uploads in both APIs. Standalone downloads retain their overwrite behavior and expose URL, HTTP and write errors through `failure`.

```swift
struct Attachment: Decodable { let url: String }
@MainActor func transfer(_ bytes: Data, local: URL, target: URL) async throws {
    let endpoint = CryoEndpoint(path: "/files")
    let image = CryoUploadFile(data: bytes, fileName: "a.jpg", mimeType: "image/jpeg")
    let disk = CryoUploadFile(fileURL: local)
    // Read data.url or submit both files in one form.
    let posted = try await service.upload(endpoint, file: image).model(Attachment.self)
    print(posted.url)
    try await service.upload(endpoint, files: [image, disk], parameters: ["group": "photos"]).success()

    // Use pause, resume or cancel while the download is active.
    let task = service.download(.init(path: "/guide", method: .get), destination: target)
    print(try await task.progress { print($0) }.file())

    // Each task takes one slot. The default limit is three.
    let uploads = try service.uploadManager(endpoint, identifier: "images", model: Attachment.self)
    let id = await uploads.addTask(files: [image])
    await uploads.startTask(id: id)
    let downloads = try service.downloadManager(identifier: "videos", maxConcurrentDownloads: 2)
    let ids = await downloads.batchDownload(pathsOrURLs: ["/a.mp4", "/b.mp4"])
    print(ids.count) // 2
}
```

## CryoRequest 2.0.0

Breaking release requiring Swift 5.10+, iOS 17+, macOS 14+, tvOS 17+ or watchOS 10+. The package, product, module and client are named CryoRequest. Use CryoRequestConfiguration and CryoEndpoint. Old API aliases are unavailable. Check the revision in Package.resolved if you used the prerelease tag. [Read the 2.0.0 guide in Chinese](https://github.com/snoux/CryoRequest/blob/2.0.0/README.md).

- Ordinary requests support independent, rejected and shared duplicates, cancellation and idempotency keys. Debug logs redact sensitive values and distinguish HTTP, business, session and decoding failures. Release logs are off.
- Choose automatic, query, JSON, form or custom encoding. Automatic encoding puts GET, HEAD and DELETE fields in the URL and uses JSON otherwise. Ordinary requests, one-shot streams and SSE accept dictionaries or Encodable values. Explicit headers take priority over generated media types.
- Override the session, adapter, response rules or failure handler per endpoint. `sendToken` controls automatic credentials. Independent sessions, Keychain restoration, 401 refresh and cross-origin isolation are supported.
- Configure business fields with `CryoResponseConfiguration.standard`. Use async or callback readers for data, JSON, models and arrays. SSE supports backoff and Last-Event-ID. One-shot streams, batch uploads and downloads are available.

## 2.0.0-beta.1 (prerelease)

- Added SSE parsing, main-thread callbacks, cursor replay, Retry-After and buffer limits. Replay requires server support. One-shot streams support SSE, JSON documents and JSON lines.
- Shared sessions coordinate refresh and retry a 401 at most once. Cancellation propagates independently for each reader. Transfers release queue slots correctly, ignore stale callbacks and use temporary downloads. Debug logging is opt-in.
- Replaced eight string-based interception failure overloads with `failure` and `CryoFailure.message`. Direct response callbacks were unchanged. Removed two deprecated interceptor initializers and the empty-string default for `clearToken()`. Custom stores must clear credentials themselves.

## 1.0.4

- Added closure-based global failure handling, explicit credential clearing and synchronous session initialization. Empty tokens no longer produce an Authorization header.
- Added CryoFailure with the HTTP status, business code, response body, message and underlying error. HTTP 401 indicates expired authentication. Other non-2xx responses preserve the status and body. Business checks run on successful HTTP responses.
- The interceptor handles HTTP, business, network and decoding failures before optional local callbacks, including uploads and downloads. Direct response APIs bypass that hook. UI work requires the main actor.
- Model and JSON interception methods gained structured failure callbacks alongside string callbacks. Async JSON model readers throw CryoFailure. Business codes default to the JSON `code` field.
- The authentication actor tracks login, logout and session changes with UUID revisions. Use `beginLogoutIfCurrent(for:)` to ignore stale failures. Multiple clients can share a manager and provide their own credential storage.
- Added regression tests for HTTP 404 response bodies, business codes and callback ordering.
