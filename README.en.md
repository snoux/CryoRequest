![CryoRequest · Swift Networking SDK](assets/cover.svg)

[简体中文](README.md) · **English** · [Stable API](https://snoux.github.io/CryoRequest/documentation/cryorequest/) · [Develop API](https://snoux.github.io/CryoRequest/develop/documentation/cryorequest/)

# CryoRequest

CryoRequest is a Swift networking library built on Alamofire. Define an endpoint, send a request and decode the response with async/await or callbacks. Configure business errors once per client and read multiple values from a single response.

[Quick start](#quick-start) · [Parameters](#parameters) · [Reading values](#reading-values) · [Response rules](#response-rules) · [Endpoint overrides](#endpoint-overrides) · [Sharing and cancellation](#sharing-and-cancellation) · [Logging](#logging)

## Quick start

### 1. Install the package

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/snoux/CryoRequest.git` and select **Exact Version → 2.0.0**. Add the **CryoRequest** product to your app target.

Requires Swift 5.10+ and iOS 17+, macOS 14+, tvOS 17+ or watchOS 10+.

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
    struct NewMember: Encodable { let name: String }
    let create = CryoEndpoint(path: "/members")
    let row = try await API.request(create, parameters: NewMember(name: "Mia"))
        .model(Member.self)
    print(row.name)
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

    let name = try await result.json(keyPath: "list.0.name").stringValue
    print(name)
}
```

Use `json()` for the extracted data and `fullJSON()` for the full response after business validation. To inspect a business failure, `rawJSON()` and `rawData()` skip business checks but still validate HTTP status.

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

## Sharing and cancellation

Ordinary requests default to `.allow` (independent). On the same client, `.share` reuses an identical in-flight transfer and `.reject` fails the later call with `.duplicate`. Neither caches completed results. Uploads, downloads and streams run independently.

```swift
// 共享查询，拒绝重复提交。 Share concurrent reads and reject duplicate submissions.
let scores = CryoEndpoint(path: "/scores", method: .get, duplicatePolicy: .share)
let submit = CryoEndpoint(path: "/orders", duplicatePolicy: .reject)
```

Cancel your own call with `result.cancel()`. The last cancellation stops the shared transfer. Custom encoding, session interceptors and unknown credential revisions disable sharing and duplicate rejection. Custom adapters also disable both policies. Calling `result.request.cancel()` stops the transfer for everyone.

## Logging

Debug builds default to `.debug`. Use `.info` for one line per request, `.error` for failures, `.metadata` to hide paths and bodies, or `.off` to disable logging. Release builds omit SDK network logs.

```swift
// 按需开启调试日志。 Replace the host and hide headers in debug output.
let logAPI = CryoRequest {
    $0.baseURL = "https://api.example.com"
    $0.responseConfig = memberRule
    $0.logging.level = .debug
    $0.logging.showHeaders = false
    $0.logging.bodyLimit = 2_000
    $0.logging.sensitiveKeys = ["address", "realName"]
}

func loadMemberPage(_ page: Int) async throws -> [Member] {
    let endpoint = CryoEndpoint(path: "/members", method: .get, description: "Members")
    return try await logAPI.request(endpoint, parameters: ["page": page])
        .models(Member.self, keyPath: "list")
}
```

[Changelog](CHANGELOG.md)
