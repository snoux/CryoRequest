![CryoRequest · Swift Networking SDK](assets/cover.svg)

[简体中文](README.md) · **English** · [Stable API](https://snoux.github.io/CryoRequest/documentation/cryorequest/) · [Develop API](https://snoux.github.io/CryoRequest/develop/documentation/cryorequest/)

# CryoRequest

CryoRequest is a Swift networking library built on Alamofire. Define an endpoint, send a request and decode the response with async/await or callbacks. Configure business errors once per client and read multiple values from a single response.

[Quick start](#quick-start) · [Request lifecycle](#request-lifecycle) · [Parameters](#parameters) · [Reading values](#reading-values) · [Response rules](#response-rules) · [Endpoint overrides](#endpoint-overrides) · [Sharing and cancellation](#sharing-and-cancellation) · [Stubs](#stubs-and-field-conversion) · [Transfers](#uploads-and-downloads) · [SSE](#server-sent-events) · [Logging](#logging) · [Framework comparison](#framework-comparison)

## Quick start

### 1. Install the package

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/snoux/CryoRequest.git` and select **Branch → develop**. Add the **CryoRequest** product to your app target.

Requires Swift 6.2+ and iOS 17+, macOS 14+, tvOS 17+ or watchOS 10+.

**Which product do I need?** For all examples in this guide, add only the CryoRequest product. SwiftPM resolves Alamofire, SwiftyJSON and CryoCore automatically.

| Task | Product | Import |
| --- | --- | --- |
| Send requests, validate responses and read JSON fields | CryoRequest | `import CryoRequest` |
| Convert scalar values, parse decimals and dates, or read keyed decoding containers | CryoCore, included with CryoRequest | `import CryoRequest` |
| Format amounts, calculate dates, convert units or work with colors and coordinates | CryoUtility | `import CryoUtility` |

For the last row, add [CryoUtility](https://github.com/snoux/CryoUtility) using `https://github.com/snoux/CryoUtility.git`, select a compatible 3.x version and link the CryoUtility product. Both products share CryoCore.

### 2. Configure a client

**Run it offline first.** Replace the contents of your SwiftUI app’s `ContentView.swift` with the Swift blocks from steps 2–4 in order. Run in Debug to see **Mia, Leo** without a server. The sample uses this response for `GET /members`.

```json
{
  "code": 0,
  "message": "OK",
  "data": {
    "total": 2,
    "list": [
      { "id": 1, "name": "Mia" },
      { "id": 2, "name": "Leo" }
    ]
  }
}
```

When `code` is 0, the client extracts `data`. For other codes it reads the error from `message`.

```swift
// 替换服务地址和成功码。 Replace the host and success code. Read data on success.
import SwiftUI
import CryoRequest

let memberRule: CryoResponseConfiguration = .standard(successCodes: [0])
let API = CryoRequest {
    $0.baseURL = "https://api.example.com"
    $0.responseConfig = memberRule
    $0.stubEnabled = true // 仅供离线演示。 Remove this line for live requests.
}
```

### 3. Define the endpoint and model

Creating an endpoint does not send a request.

```swift
// 定义成员接口和数据模型。 Each element of data.list maps to a Member.
let members = CryoEndpoint(path: "/members", method: .get, stub: .json(
    #"{"code":0,"message":"OK","data":{"total":2,"list":[{"id":1,"name":"Mia"},{"id":2,"name":"Leo"}]}}"#
))

struct Member: Decodable, Sendable {
    let id: Int
    let name: String
}
```

### 4. Fetch and display the names

Calling `request` starts the operation. The view displays **Mia, Leo** for the response above.

```swift
// 从 data 读取列表并展示姓名。 Start at data and display Mia, Leo.
struct ContentView: View {
    @State private var text = "Loading…"

    var body: some View {
        Text(text).task {
            do {
                let rows = try await API.request(members)
                    .models(Member.self, keyPath: "list")
                text = rows.map(\.name).joined(separator: ", ")
            } catch is CancellationError {
                return
            } catch {
                text = error.localizedDescription
            }
        }
    }
}
```

**Switch to live requests.** Remove `$0.stubEnabled = true` in step 2 and the `stub:` argument in step 3. Replace the host and path with your own. The remaining examples assume this setup. With stubbing enabled, unmatched requests fail by default and Release builds reject ordinary requests.

## Request lifecycle

This preview shows a standard JSON request with CryoJSON. Follow the steps on the left. A failure at any step goes straight to error handling.

```mermaid
block-beta
    columns 5
    Start("Caller starts the request"):5
    space:5
    Build("01 Build the request<br/>Encode parameters and apply configured auth"):2 space SetupError("Request setup failed"):2
    space:5
    Send("02 Send asynchronously<br/>Send or reuse an in-flight request"):2 space Duplicate("Duplicate rejected"):2
    space:5
    Receive("03 Receive the response<br/>Wait for the transfer to complete"):2 space NetworkError("Connection failed or timed out"):2
    space:5
    HTTP("04 Check transport and HTTP status<br/>Transfer succeeded with a final 2xx"):2 space HTTPError("Invalid response or HTTP error"):2
    space:5
    Validate("05 Check business rules<br/>The interceptor checks the parsed JSON"):2 space BusinessError("Invalid JSON or business error"):2
    space:5
    Select("06 Select the payload<br/>The interceptor extracts the requested data"):2 space SelectionError("Extraction failed"):2
    space:5
    Convert("07 Convert as needed<br/>CryoJSON reads values or decodes models"):2 space ConversionError("Conversion or decoding failed"):2
    space:5
    Result("✓ Return the result<br/>Deliver the requested data or model"):2 space Failure("✕ Handle errors<br/>Report the cause"):2
    space:5
    Caller("Caller receives the result<br/>Use async/await or a completion handler to receive the value or error"):5

    Start --> Build
    Build --> Send
    Send --> Receive
    Receive --> HTTP
    HTTP -- "Pass" --> Validate
    Validate -- "Pass" --> Select
    Select --> Convert
    Convert --> Result
    Build --> SetupError
    Send --> Duplicate
    Receive --> NetworkError
    HTTP --> HTTPError
    Validate --> BusinessError
    Select --> SelectionError
    Convert --> ConversionError
    SetupError --- Duplicate
    Duplicate --- NetworkError
    NetworkError --- HTTPError
    HTTPError --- BusinessError
    BusinessError --- SelectionError
    SelectionError --- ConversionError
    ConversionError --> Failure
    Result --> Caller
    Failure --> Caller

    classDef entry fill:#12364A,stroke:#38A9C4,color:#EAF9FF
    classDef step fill:#142940,stroke:#477DA3,color:#EAF4FF
    classDef select fill:#242D4C,stroke:#9786DD,color:#F3EEFF
    classDef success fill:#103632,stroke:#28B788,color:#79F1C7
    classDef error fill:#392636,stroke:#DF7080,color:#FFB9BE
    classDef reason fill:#342434,stroke:#A95867,color:#FFB3BA
    class Start,Caller entry
    class Build,Send,Receive,HTTP step
    class Validate,Select,Convert select
    class Result success
    class Failure error
    class SetupError,Duplicate,NetworkError,HTTPError,BusinessError,SelectionError,ConversionError reason
```

Calling `request(endpoint)` starts the request and returns a `CryoResult` synchronously. For orders or deletions, wait for confirmation before calling it. You can [read the same result multiple times](#reading-values) without resending the request.

- **[Duplicate requests](#sharing-and-cancellation)** are sent separately by default. If an identical request is in flight, `.share` joins it and `.reject` returns `.duplicate`.
- **HTTP 401** can trigger one retry if credential refresh is enabled and succeeds.
- **Full responses** from `rawJSON()` and `fullJSON()` both require a successful HTTP status. Only `fullJSON()` requires business validation.

## Organizing endpoints

A book club app can keep books and members in separate files. Omit the extensions if you prefer `ClubAPI.members` to `.club.members`.

```swift
// 按模块复用路径。 Keep the shared /books prefix in one place.
import CryoRequest

enum BookAPI {
    private static let basePath = "/books"

    private static func path(_ route: String) -> String {
        let suffix = route.drop(while: { $0 == "/" })
        return suffix.isEmpty ? basePath : "\(basePath)/\(suffix)"
    }

    static let search = CryoEndpoint(path: path("/search"), method: .get)

    static let newArrivals = CryoEndpoint(path: path("/new"), method: .get)
}

extension CryoEndpoint {
    static var books: BookAPI.Type { BookAPI.self }
}
```

```swift
// 定义读书会接口。 Expose club endpoints through CryoEndpoint.
import CryoRequest

enum ClubAPI {
    static let members = CryoEndpoint(path: "/members", method: .get)
}

extension CryoEndpoint {
    static var club: ClubAPI.Type { ClubAPI.self }
}
```

```swift
// 从提取后的数据取值。 Search returns data.total. The club returns data.list.
func searchBooks(keyword: String) async throws {
    let result = try await API.request(.books.search, parameters: ["q": keyword]).json()
    print(result["total"].intValue)
}

func loadClubMembers() async throws -> [Member] {
    try await API.request(.club.members).models(Member.self, keyPath: "list")
}
```

## Parameters

GET, HEAD and DELETE use the URL by default. Other methods use JSON. Override this with `.query`, `.form`, `.json` or a custom encoder. Use `headers` for per-request headers. For order retries, reuse the same `.idempotencyKey(orderID)` when your server supports it.

```swift
// 查询列表并提交成员。 GET uses query items. POST sends a JSON body.
func fetchPage() async throws {
    let page = API.request(members, parameters: ["page": 1, "size": 20])
    print(try await page.model(Int.self, keyPath: "total"))
}

func saveMember() async throws {
    let create = CryoEndpoint(path: "/members")
    let params: CryoParameters = ["name": "Mia", "age": 18]
    try await API.request(create, parameters: params).success()
}
```

Use `query` alongside `parameters` to send both URL items and a body. Existing items stay in the URL. Repeated keys are appended.

```swift
// 分开发送查询参数和请求体。 Put channel and version in the URL and product details in the body.
func submitOrder() async throws {
    let order = CryoEndpoint(path: "/orders", method: .post)
    try await API.request(order, query: ["channel": "ios", "version": 2],
                          parameters: ["productId": 1001, "quantity": 2]).success()
}
```

## Stubs and field conversion

CryoCore is included. Importing CryoRequest is enough for these conversions. This example uses the following raw response.

```json
{"code":0,"data":{"user_id":10086,"age":"18","balance":"128.88","is_vip":1,"created_at":1735689600}}
```

```swift
// 模拟原始响应并转换字段。 Use a separate Debug client. Reject profiles with an invalid balance.
import Foundation
import CryoRequest

let previewAPI = CryoRequest {
    $0.baseURL = "https://api.example.com"
    $0.responseConfig = memberRule
    $0.stubEnabled = true
    $0.logging.level = .off
}

let profileEndpoint = CryoEndpoint(path: "/profile", method: .get, stub: .json(
    #"{"code":0,"data":{"user_id":10086,"age":"18","balance":"128.88","is_vip":1,"created_at":1735689600}}"#
))

struct Profile: CryoJSONParseable, Sendable {
    let id: String
    let age: Int
    let balance: Decimal
    let isVIP: Bool
    let createdAt: Date?

    init?(json: JSON) {
        guard let amount = json.decimalIfPresent("balance") else { return nil }
        balance = amount
        id = json.string("user_id")
        age = json.int("age", default: -1)
        isVIP = json.bool("is_vip")
        createdAt = json.date("created_at", format: .seconds)
    }
}

func showProfile() async throws {
    let profile = try await previewAPI.request(profileEndpoint).model(Profile.self)
    print(profile.id, profile.age, profile.balance, profile.isVIP)
}
```

In Debug, enabling stubs rejects unmatched ordinary requests unless `allowUnstubbedRequests` is true. In Release, enabling stubs blocks ordinary requests. Transfers and streams still use the network. Use `.error(.timedOut)` to test a timeout.

### Handling invalid fields

Call `try await showProfile()` in a Debug build. The example prints `10086 18 128.88 true`. The preview client uses `memberRule` to extract `data`, so each helper reads a field of that object. A dot in a field name is literal.

| Field | Valid input and result | Missing, null or invalid input |
| --- | --- | --- |
| `user_id` | `10086` becomes `"10086"` | `string` returns `""` |
| `age` | `"18"` becomes `18` | The explicit fallback is `-1`. A valid zero stays zero. |
| `balance` | `"128.88"` becomes a Decimal | `decimalIfPresent` returns nil. The guard rejects the profile and decoding fails. |
| `is_vip` | Accepts true, false, 1, 0 and their string forms | `bool` returns false. Use `boolIfPresent` to distinguish failure from false. |
| `created_at` | `1735689600` with `.seconds` represents midnight UTC on January 1, 2025 | `date` returns nil by default |

Use the `IfPresent` variants for required fields. They return nil on conversion failure, including numeric overflow. Without an explicit fallback, numeric helpers (`int`, `int64`, `float`, `double`, `decimal`) return zero. A valid empty string, zero or false keeps its value.

For money, send plain decimal strings with up to 38 significant digits. Exponents and trailing text are rejected. Conversion cannot recover precision already lost in a JSON number. For dates, select `.seconds`, `.milliseconds`, `.iso8601` or a custom format such as `.custom("yyyy-MM-dd")` (UTC by default).

For standalone values, use `??` to choose a fallback. Here `invalid` is nil because the input includes a unit.

```swift
// 转换失败时使用默认值。 Use a fallback when conversion fails.
let userID = 10086.string
let age = "18".int ?? 0
let balance = "128.88".decimal
let enabled = "1".bool ?? false
let score = "3.14".double
let invalid = "18 years".int
```

```swift
// 在解码时转换类型。 Decode the ID as a string and age as an integer.
struct ProfileSummary: Decodable, Sendable {
    let id: String
    let age: Int
    enum CodingKeys: String, CodingKey { case user_id, age }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = fields.string(.user_id)
        age = fields.int(.age, default: -1)
    }
}
```

## Reading values

Return to the [quick start](#quick-start) response for `GET /members`. The original list is at `data.list`. After checking that `code` is 0, `memberRule` extracts `data`, leaving this object.

```json
{"total":2,"list":[{"id":1,"name":"Mia"},{"id":2,"name":"Leo"}]}
```

Paths start at this object. Use `list` for both members and `list.0.name` for Mia. Array indices start at zero. If an endpoint [extracts the array directly](#extract-just-the-array), omit the path when reading the entire array.

```swift
// 复用一次请求的结果。 Read the same response several times. Expect 2, Mia, 2.
func readMembers() async throws {
    let result = API.request(members)

    let rows = try await result.models(Member.self, keyPath: "list")
    let first = try await result.model(Member.self, keyPath: "list.0")
    let total = try await result.model(Int.self, keyPath: "total")
    print(rows.count, first.name, total)

    let name = try await result.map { $0["list"][0]["name"].stringValue }
    print(name)
}
```

Use `json()` for the extracted data and `fullJSON()` for the full response after business validation. To inspect a business failure, `rawJSON()` and `rawData()` skip business checks but still validate HTTP status.

### Custom models

Implement `CryoJSONParseable` for field validation. Returning nil for one item fails the array.

```swift
// 缺少有效编号时解析失败。 Reject missing IDs and supply a fallback name.
import CryoRequest

struct MemberCard: CryoJSONParseable, Sendable {
    let id: Int
    let displayName: String

    init?(json: JSON) {
        guard let id = json["id"].int else { return nil }
        self.id = id
        displayName = json["name"].string ?? "Unnamed"
    }
}

func readMemberCards() async throws {
    let result = API.request(members)
    let first = try await result.model(MemberCard.self, keyPath: "list.0")
    let cards = try await result.models(MemberCard.self, keyPath: "list")
    print(first.displayName)
    print(cards.map(\.displayName))
}
```

### Callbacks

```swift
// 回调中更新界面。 Handle the list or the error on the main actor.
@MainActor
func showMembers() {
    API.request(members).models(Member.self, keyPath: "list", success: { rows in
        print(rows.count)
    }, failure: { error in
        print(error.kind, error.message)
    })
}
```

## Response rules

Suppose the profile service returns `{"status":1,"msg":"OK","result":{"name":"Mia"}}`. The directory service nests its status and message under `meta`.

```json
{
  "meta": { "status": 1, "hint": "OK" },
  "payload": {
    "page": {
      "total": 2,
      "list": [
        { "id": 1, "name": "Mia" },
        { "id": 2, "name": "Leo" }
      ]
    }
  }
}
```

Use `.standard` for top-level keys. Set `dataKey: ""` to validate the code and retain the full response. Use `.raw` for a bare object or array. For nested keys, define a reusable rule. Both examples require status 1. Failures read `msg` or `meta.hint` respectively.

```swift
// 分别处理顶层和嵌套字段。 Read result for profiles and payload.page for the directory.
import CryoRequest

let profileRule: CryoResponseConfiguration = .standard(
    codeKey: "status", successCodes: [1], messageKey: "msg", dataKey: "result"
)

let pageRule = CryoResponseConfiguration(
    extractData: { json, _ in Result { try json["payload"]["page"].rawData() } },
    isSuccess: { $0["meta"]["status"].int == 1 },
    extractFailureReason: { json, _ in json["meta"]["hint"].string },
    extractBusinessCode: { json, _ in json["meta"]["status"].int }
)
```

```swift
// 按服务选择默认规则。 Each service selects a default response rule.
let profileAPI = CryoRequest {
    $0.baseURL = "https://profile.example.com"
    $0.responseConfig = profileRule
}

let directoryAPI = CryoRequest {
    $0.baseURL = "https://directory.example.com"
    $0.responseConfig = pageRule
}
```

Ordinary endpoints inherit the client rule.

```swift
// 列表和总数共用一次请求。 Read Mia from result.name and two members from payload.page.list.
let profile = CryoEndpoint(path: "/profile", method: .get)
let directory = CryoEndpoint(path: "/directory", method: .get)

func loadProfileName() async throws -> String {
    try await profileAPI.request(profile).model(String.self, keyPath: "name")
}

func readDirectoryPage() async throws {
    let result = directoryAPI.request(directory)
    let rows = try await result.models(Member.self, keyPath: "list")
    let total = try await result.model(Int.self, keyPath: "total")
    print(rows.map(\.name), total)
}
```

### Extract just the array

For the same directory response, override the rule on one endpoint. A status of 403 with hint “Access denied” yields business code 403 and that message. Status 1 with a missing list also fails.

```swift
// 仅在业务成功且列表为数组时通过。 Accept an empty array. Report a missing or malformed list.
let listRule = CryoResponseConfiguration(
    extractData: { json, _ in Result { try json["payload"]["page"]["list"].rawData() } },
    isSuccess: { json in
        json["meta"]["status"].int == 1 && json["payload"]["page"]["list"].type == .array
    },
    extractFailureReason: { json, _ in
        if json["meta"]["status"].int != 1 {
            return json["meta"]["hint"].string ?? "Cannot load members"
        }
        return json["payload"]["page"]["list"].type == .array ? nil : "Missing or invalid list"
    },
    extractBusinessCode: { json, _ in json["meta"]["status"].int }
)
```

```swift
// 仅此接口直接提取数组。 Decode both members without a key path.
let directoryList = CryoEndpoint(path: "/directory", method: .get, responseConfig: listRule)

func loadDirectoryList() async throws -> [Member] {
    try await directoryAPI.request(directoryList).models(Member.self)
}
```

| Rule | Extracted root | Read both members |
| --- | --- | --- |
| Client `pageRule` | `payload.page` | `.models(Member.self, keyPath: "list")` |
| Endpoint `listRule` | `payload.page.list` | `.models(Member.self)` |

## Authentication and request preparation

Use default headers for fixed values. An adapter can update the prepared request or throw to stop it. The response rule checks business success and extracts data. The failure handler decides who receives error notifications.

```swift
// 发送前添加时间戳。 Refresh the timestamp before sending. Share a session only across trusted services.
struct TimestampAdapter: CryoRequestAdapter {
    func adapt(_ request: URLRequest) async throws -> URLRequest {
        var copy = request
        let seconds = Int(Date().timeIntervalSince1970)
        copy.setValue(String(seconds), forHTTPHeaderField: "Timestamp")
        return copy
    }
}

@MainActor
func makeClient(baseURL: String, session: CryoSession, rule: CryoResponseConfiguration) -> CryoRequest {
    CryoRequest {
        $0.baseURL = baseURL
        $0.authSession = session
        $0.defaultHeaders.append(.init(name: "Platform", value: "iOS"))
        $0.requestAdapter = TimestampAdapter()
        $0.responseConfig = rule
        $0.failureHandler = .init(
            onSessionExpired: { print("Sign in again", $0.message) },
            onFailure: { print($0.message) }
        )
    }
}

@MainActor let session = CryoSession()
@MainActor let users = makeClient(baseURL: "https://users.example.com", session: session, rule: profileRule)
@MainActor let orders = makeClient(baseURL: "https://orders.example.com", session: session, rule: pageRule)
```

Call `try session.login(token: token)` after signing in and `try session.logout()` to sign out. Cross-origin URLs do not automatically inherit credentials, common headers or adapters.

## Endpoint overrides

This report accepts either success code and reads 2 from `{"code":200,"data":{"total":2}}`.

```swift
// 报表无需登录，超时为 15 秒。 Skip credentials, keep the timestamp and accept code 0 or 200.
let signedReport = CryoEndpoint(
    path: "/report", method: .get,
    timeout: 15,
    sendToken: false,
    requestAdapter: TimestampAdapter(),
    responseConfig: .standard(successCodes: [0, 200]),
    failureHandler: .init(onFailure: { error in
        print("Report failed", error.message)
    })
)

func loadReport() async throws -> Int {
    try await API.request(signedReport, headers: [.init(name: "X-Region", value: "CN")])
        .model(Int.self, keyPath: "total")
}
```

| Option | Default and override |
| --- | --- |
| `path`, `useBaseURL` | The client prepends its base URL. Use false for an absolute URL. |
| `method`, `encoding` | POST with automatic encoding. Set either independently. |
| `timeout` | Inherits the client timeout. Set seconds per endpoint. |
| `authSession`, `sendToken` | Inherit same-origin credentials. Select a session or disable automatic credentials. |
| `requestAdapter` | Inherit, replace or skip with `.disabled`. |
| `responseConfig` | Inherit or replace the entire rule. Include `isSuccess` to check business status. |
| `failureHandler` | Inherit or replace. `.silent` suppresses shared notifications while preserving local errors and session cleanup. |
| `duplicatePolicy` | Inherit the client policy or select a policy below. |
| `description` | Optional local log label. Never sent. |
| `stub` | Ignored unless stubbing is enabled. Unmatched requests follow the client policy. |

## Sharing and cancellation

Ordinary requests default to `.allow` (independent). On the same client, `.share` reuses an identical in-flight transfer and `.reject` fails the later call with `.duplicate`. Neither caches completed results. Uploads, downloads and streams run independently.

```swift
// 共享查询，拒绝重复提交。 Share concurrent reads and reject duplicate submissions.
let scores = CryoEndpoint(path: "/scores", method: .get, duplicatePolicy: .share)
let submit = CryoEndpoint(path: "/orders", duplicatePolicy: .reject)
```

Each caller can observe upload progress with `.progress`. Registering twice on the same result replaces its previous handler. Use `result.cancel()` to cancel one call and remove its handler. The last cancellation stops the shared transfer.

Custom encoding, session interceptors and unknown credential revisions disable sharing and duplicate rejection. Matching uses the prepared request. Different signatures produce separate requests. Access the underlying request with `try await result.underlyingRequest()`.

## Uploads and downloads

The upload expects `{"code":0,"data":{"url":"https://cdn.example.com/a.jpg"}}`. Progress ranges from 0 to 1. An existing destination file causes an error.

```swift
// 上传头像并下载文件。 Replace the form field and provide a destination URL including the filename.
struct UploadedFile: Decodable, Sendable { let url: String }

func uploadAvatar(_ bytes: Data) async throws -> String {
    let file = CryoUploadFile(data: bytes, name: "file",
                              fileName: "avatar.jpg", mimeType: "image/jpeg")
    let result = API.upload(.init(path: "/avatar"), file: file,
                            query: ["channel": "ios"],
                            parameters: ["purpose": "avatar"])
    let uploaded = try await result.progress { print($0) }.model(UploadedFile.self)
    return uploaded.url
}

func downloadGuide(to target: URL) async throws -> URL {
    let guide = CryoEndpoint(path: "/guide.pdf", method: .get)
    let download = API.download(guide, destination: target)
    return try await download.progress { print($0) }.file()
}
```

### Transfer queues

Reuse an identifier with the same configuration on a client. Save task IDs for `pauseTask(id:)`, `resumeTask(id:)` and `cancelTask(id:)`. Resuming a failed or cancelled task starts a new request.

```swift
// 分别限制上传和下载并发数。 Upload up to three files and download up to two at a time.
func startTransfers(_ files: [CryoUploadFile]) async throws {
    let uploads = try API.uploadManager(.init(path: "/images"), identifier: "images",
                                        model: UploadedFile.self, maxConcurrentUploads: 3)
    for file in files {
        let id = await uploads.addTask(files: [file])
        await uploads.startTask(id: id)
    }

    let downloads = try API.downloadManager(identifier: "videos", maxConcurrentDownloads: 2)
    let ids = await downloads.batchDownload(pathsOrURLs: ["/a.mp4", "/b.mp4"])
    print(ids)
}
```

## Server-sent events

The SSE client reconnects automatically. For a single connection, iterate over `API.streamRequest(endpoint).sseStream()` with `for try await`.

```swift
// 持有订阅，离开页面时取消。 Retain the client and call cancel() when leaving the screen.
@MainActor
func watchMessages() -> CryoSSEClient {
    let stream = API.sseClient(path: "/events")
    stream.connect { update in
        switch update {
        case .event(let event): print(event.data)
        case .failed(let error): print(error.message)
        default: break
        }
    }
    return stream
}
```

## Logging

Debug builds default to `.debug`. Use `.info` for one line per request, `.error` for failures, `.metadata` to hide paths and bodies, or `.off` to disable logging. Release builds omit SDK network logs.

```swift
// 按需开启调试日志。 Replace the host and hide headers in debug output.
let logAPI = CryoRequest {
    $0.baseURL = "https://api.example.com"
    $0.responseConfig = memberRule
    $0.logging.level = .debug
    $0.logging.showHeaders = false
}

func loadMemberPage(_ page: Int) async throws -> [Member] {
    let endpoint = CryoEndpoint(path: "/members", method: .get, description: "Members")
    return try await logAPI.request(endpoint, parameters: ["page": page])
        .models(Member.self, keyPath: "list")
}
```

### Console examples

Call `try await loadMemberPage(1)` for the successful response in [Quick start](#quick-start). For the failure case, suppose page 0 returns `{"code":4001,"message":"Invalid page","data":null}` with HTTP 200. The SDK prints Chinese labels. These excerpts use sample timings and IDs.

**`.debug`** shows the query and raw response. Names can appear in logs even with headers hidden.

```text
🟢 请求成功 Members GET https://api.example.com/members HTTP 200 3ms
参数编码 Query
📤 查询参数
{ "page" : "1" }
📥 响应数据 application/json
{
  "code" : 0,
  "data" : {
    "list" : [{"id":1,"name":"Mia"},{"id":2,"name":"Leo"}],
    "total" : 2
  },
  "message" : "OK"
}
```

**`.info`** prints one line per request. Both responses have HTTP status 200. Only page 1 passes the business check.

```text
[CryoRequest] 🟢 请求成功 Members GET https://api.example.com/members HTTP 200 3ms
[CryoRequest] 🟠 业务失败 Members GET https://api.example.com/members HTTP 200 1ms · 错误类型 business · 业务码 4001
```

**`.error`** skips successful requests and user cancellations. For page 0, look for the business code and the server message.

```text
🟠 业务失败 Members GET https://api.example.com/members HTTP 200 1ms
参数编码 Query
错误类型 business
业务码 4001
错误描述 Invalid page
```

**`.metadata`** hides the path, parameters, body and business result. The HTTP status alone cannot tell you which page failed.

```text
[CryoRequest 7AFDBC0C-01D9-4CB8-BA69-6851D12BC624] GET api.example.com HTTP 200 3ms
[CryoRequest 2DE398CA-E9B2-4463-B16B-F8C291D589AC] GET api.example.com HTTP 200 1ms
```

**`.off`** disables SDK logging. The caller can still decode the result or catch the error.

## Framework comparison

| Alamofire wrapper | When it fits | What you configure |
| --- | --- | --- |
| CryoRequest | Several endpoints share a response format. Screens need different values from one response, transfer queues or reconnecting SSE. | Choose the model when reading a result. Requires Swift 6.2+ and iOS 17+ on iPhone. |
| [Moya](https://github.com/Moya/Moya/blob/master/docs/Examples/Basic.md) | A team wants enum-based targets, plugins and sample responses for UI development. | Define the path, method and task for each target. Add shared business validation and handle repeated callbacks. |
| [TRON](https://github.com/MLSDev/TRON) | Each request has predictable success and error models. Custom parsing and stubs are available. | Choose model types when defining the request. Adapt parsing for services with different error formats. |
| [RxAlamofire](https://github.com/RxSwiftCommunity/RxAlamofire) | An RxSwift app combines search input, responses and transfer progress as observable sequences. | Manage subscription lifetimes and define endpoint organization and business checks. |

### Where does the path start?

For the members response, check `code == 0` even when HTTP returns 200. With Moya's [Response.map](https://github.com/Moya/Moya/blob/master/Sources/Moya/Response.swift), decoding from the full response uses `atKeyPath: "data.list"`. With CryoRequest, `memberRule` extracts `data` first. Read `list` and `total` from the [same result](#reading-values).

### What if two screens load the same page?

Both libraries send two requests by default. In Moya, enabling [trackInflights](https://github.com/Moya/Moya/blob/master/Sources/Moya/MoyaProvider%2BInternal.swift) on one provider coalesces matching endpoints while the first request is in flight. Both callers receive the result. In CryoRequest, set `.share` on the endpoint. One client can share matching prepared requests. Different signatures cause separate transfers. Each caller can cancel independently.

### What if someone taps Submit twice?

Moya's `trackInflights` and CryoRequest's `.share` can deliver the same result to both callers. To avoid triggering navigation twice, use `.reject` in CryoRequest. A matching second call fails with `kind == .duplicate` while the first continues.

Keep the button disabled until the original submission finishes. For retries after a timeout, reuse the same order identifier and have the server enforce idempotency. See [Sharing and cancellation](#sharing-and-cancellation) for cases where requests run independently.

[Changelog](CHANGELOG.en.md)
