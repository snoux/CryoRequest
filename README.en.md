![CryoRequest · Swift Networking SDK](assets/cover.svg)

[简体中文](README.md) · **English**

# CryoRequest

CryoRequest is a Swift networking library built on Alamofire. Define an endpoint, send a request and decode the response with async/await or callbacks. Configure business errors once per client and read multiple values from a single response.

[Quick start](#quick-start) · [Parameters](#parameters) · [Reading values](#reading-values) · [Response rules](#response-rules) · [Endpoint overrides](#endpoint-overrides) · [Sharing and cancellation](#sharing-and-cancellation) · [Stubs](#stubs-and-field-conversion) · [Transfers](#uploads-and-downloads) · [SSE](#server-sent-events) · [Logging](#logging)

## Quick start

### 1. Install the package

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/snoux/CryoRequest.git` and select **Branch → develop**. Add the **CryoRequest** product to your app target.

Requires Swift 6.2+ and iOS 17+, macOS 14+, tvOS 17+ or watchOS 10+.

### 2. Configure a client

Paste the Swift blocks from steps 2–4 into ContentView.swift in order. Replace the example host and path with your own. This guide assumes `GET /members` returns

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
}
```

### 3. Define the endpoint and model

Creating an endpoint does not send a request.

```swift
// 定义成员接口和数据模型。 Each element of data.list maps to a Member.
let members = CryoEndpoint(path: "/members", method: .get)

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

Field helpers use literal keys. Use the IfPresent variants to distinguish missing or invalid fields from valid zero or false values. For standalone values and Decodable containers, convert explicitly.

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

Paths start at the extracted value. With the first response, `list.0.name` gives Mia. Array indices start at zero.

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

Cancel your own call with `result.cancel()`. The last cancellation stops the shared transfer. Custom encoding, session interceptors and unknown credential revisions disable sharing and duplicate rejection. Matching uses the prepared request. Different signatures produce separate requests. Access the underlying request with `try await result.underlyingRequest()`.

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

[Changelog](CHANGELOG.md)
