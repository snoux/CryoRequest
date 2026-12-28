![CryoRequest · Swift 网络请求库](assets/cover-zh.svg)

**简体中文** · [English](README.en.md) · [正式版文档](https://snoux.github.io/CryoRequest/documentation/cryorequest/) · [开发版文档](https://snoux.github.io/CryoRequest/develop/documentation/cryorequest/)

# CryoRequest

CryoRequest 是基于 Alamofire 的 Swift 网络请求库，支持 async/await 和回调。

- **统一处理响应**　业务码、错误信息和数据层级配置一次，特殊接口可单独覆盖。
- **多次取值**　复用同一份响应，无需重复请求。
- **按接口处理重复请求**　查询可共享结果，提交可拦截重复请求。
- **调试请求**　按需查看请求参数、响应和错误。

[快速开始](#快速开始) · [按模块组织接口](#按模块组织接口) · [传参](#传参) · [取值](#取值) · [响应规则](#响应规则) · [单接口响应规则](#单接口响应规则) · [拦截与登录](#拦截与登录) · [单接口配置](#单接口配置) · [共享与取消](#共享与取消) · [日志](#日志)

## 快速开始

### 第 1 步　添加依赖

1. 在 Xcode 选择 **File → Add Package Dependencies**。
2. 输入 `https://github.com/snoux/CryoRequest.git`。选择 **Exact Version → 2.0.0**。使用本地源码时选 **Add Local**。
3. 将 CryoRequest 加入 App target。SwiftPM 会自动引入 Alamofire 和 SwiftyJSON。

要求 Swift 5.10+ 工具链，支持 iOS 17+、macOS 14+、tvOS 17+、watchOS 10+。

### 第 2 步　根据接口返回值配置客户端

以 `GET /members` 为例。`code` 为 0 时取出 `data`，成员列表在 `data.list`。其他业务码表示失败，从 `message` 读取提示。

```json
{
  "code": 0,
  "message": "成功",
  "data": {
    "total": 2,
    "list": [
      { "id": 1, "name": "小明" },
      { "id": 2, "name": "小林" }
    ]
  }
}
```

在 SwiftUI 工程的 `ContentView.swift` 中依次放入第 2 至 4 步的 Swift 代码。将示例域名和接口路径换成你的服务。

```swift
import SwiftUI
import CryoRequest

// 同一台服务器的接口可以共用一个客户端。
let memberRule: CryoResponseConfiguration = .standard(successCodes: [0])
let API = CryoRequest {
    $0.baseURL = "https://api.example.com"
    $0.responseConfig = memberRule // 校验 code，成功后取出 data
}
```

### 第 3 步　定义接口和成员模型

字段和类型能直接对应时，用 Swift 的 `Decodable`。需要设置默认值时可以自己实现 `init(from:)`。

```swift
// 定义接口时不会发送请求。
let members = CryoEndpoint(path: "/members", method: .get)

// 对应 list 中的一个对象，只声明页面需要的字段。
struct Member: Decodable, Sendable {
    let id: Int
    let name: String
}
```

### 第 4 步　发送请求并展示结果

```swift
struct ContentView: View {
    @State private var text = "加载中…"

    var body: some View {
        Text(text).task {
            do {
                // 第 2 步已经取出 data，路径从 list 开始。
                let rows = try await API.request(members)
                    .models(Member.self, keyPath: "list")
                text = rows.map(\.name).joined(separator: "、") // 小明、小林
            } catch is CancellationError {
                return // 离开页面时无需提示
            } catch {
                text = error.localizedDescription
            }
        }
    }
}
```

**调用 `request()` 后，准备完成就会自动发送。** 下单、删除等操作可以提前定义 `CryoEndpoint`，等用户确认后再调用 `request()`。

## 按模块组织接口

以读书会 App 为例，图书搜索用 `.books.search`，成员列表用 `.club.members`。每个模块的接口和扩展放在同一个 Swift 文件里。

多个接口共用 `/books` 时，在模块内定义一次 `basePath`。客户端的 `baseURL` 末尾不带 `/`，模块的 `basePath` 以 `/` 开头、末尾不带 `/`。

```swift
// BookAPI.swift
import CryoRequest

enum BookAPI {
    /// 图书模块的公共路径
    private static let basePath = "/books"

    /// "/search" 和 "search" 都生成 "/books/search"。
    private static func path(_ route: String) -> String {
        let suffix = route.drop(while: { $0 == "/" })
        return suffix.isEmpty ? basePath : "\(basePath)/\(suffix)"
    }

    /// 按书名搜索图书，GET /books/search
    static let search = CryoEndpoint(path: path("/search"), method: .get)

    /// 新书列表，GET /books/new
    static let newArrivals = CryoEndpoint(path: path("/new"), method: .get)
}

extension CryoEndpoint {
    /// 图书
    static var books: BookAPI.Type { BookAPI.self }
}
```

只有一个接口时，直接写路径即可。

```swift
// ClubAPI.swift
import CryoRequest

enum ClubAPI {
    /// 读书会成员列表
    static let members = CryoEndpoint(path: "/members", method: .get)
}

extension CryoEndpoint {
    /// 读书会
    static var club: ClubAPI.Type { ClubAPI.self }
}
```

`request` 的第一个参数是 `CryoEndpoint`，因此可以省略类型名，直接从 `.` 开始选择模块。下面沿用快速开始里的 `API` 和 `Member`。

```swift
func searchBooks(keyword: String) async throws {
    // 搜索“星空”，假设返回 {"code":0,"data":{"total":3}}。
    let result = try await API.request(.books.search, parameters: ["q": keyword]).json()
    print(result["total"].intValue) // 3
}

func loadClubMembers() async throws -> [Member] {
    // 沿用客户端的响应规则，从 data.list 读取成员。
    try await API.request(.club.members).models(Member.self, keyPath: "list")
}
```

如果习惯直接写 `API.request(ClubAPI.members)`，可以省去 `extension CryoEndpoint`。

## 传参

```swift
func fetchPage() async throws {
    // GET 参数直接写在调用处，拼到 URL 上。
    let page = API.request(members, parameters: ["page": 1, "size": 20])
    print(try await page.model(Int.self, keyPath: "total")) // 2
}

func saveMember() async throws {
    // 默认使用 POST，将模型编码为 JSON，响应的 data 为单个成员。
    struct NewMember: Encodable { let name: String }
    let create = CryoEndpoint(path: "/members")
    let row = try await API.request(create, parameters: NewMember(name: "小明"))
        .model(Member.self)
    print(row.name) // 小明
}
```

GET、HEAD、DELETE 默认使用 URL 参数，其他方法默认使用 JSON。可通过 `encoding` 指定 `.query`、`.form` 或 `.json`。创建订单时可用 `headers: [.idempotencyKey(orderID)]`，重试同一笔订单时复用原标识，服务端需支持幂等。

## 取值

**`keyPath` 从提取后的数据开始。** 上例已经取出 `data`，所以列表写 `"list"`，第一个名字写 `"list.0.name"`。数组下标从 0 开始。如果[响应拦截器直接取出列表](#单接口响应规则)，就能省略 `keyPath`。

```swift
func readMembers() async throws {
    let result = API.request(members) // 同一个结果可多次读取，只发一次请求

    let rows = try await result.models(Member.self, keyPath: "list") // 整个数组
    let first = try await result.model(Member.self, keyPath: "list.0") // 第一位成员
    let total = try await result.model(Int.self, keyPath: "total") // 单个数字
    print(rows.count, first.name, total) // 2 小明 2

    // 不建模型，直接用 SwiftyJSON 取值。
    let name = try await result.json(keyPath: "list.0.name").stringValue
    print(name) // 小明
}
```

| 想读什么 | 调用 | 上例得到的内容 |
| --- | --- | --- |
| 业务数据 | `try await result.json()` | `data` 内的 `total` 和 `list` |
| 指定节点 | `try await result.json(keyPath: "list.1")` | `{"id":2,"name":"小林"}` |
| 完整响应 | `try await result.fullJSON()` | `code`、`message`、`data` |
| 业务失败时的原文 | `try await result.rawJSON()` | 跳过业务判断的完整 JSON |
| 图片等二进制数据 | `try await result.rawData()` | 响应体字节 |

`rawJSON()` 和 `rawData()` 仍会检查 HTTP 状态。

### 回调写法

```swift
@MainActor
func showMembers() {
    // 请求结束后，成功和失败回调都能直接更新界面。
    API.request(members).models(Member.self, keyPath: "list", success: { rows in
        print(rows.count) // 2
    }, failure: { error in
        print(error.kind, error.message) // 错误分类和提示
    })
}
```

## 响应规则

**一种返回格式定义一份规则。** 创建客户端时指定默认规则，普通接口直接用。个别接口格式不同，再用 `responseConfig` 单独指定。

### 定义常用规则

假设个人资料服务返回 `{"status":1,"msg":"成功","result":{"name":"小明"}}`，通讯录服务返回下面的分页数据。

```json
{
  "meta": { "status": 1, "hint": "成功" },
  "payload": {
    "page": {
      "total": 2,
      "list": [
        { "id": 1, "name": "小明" },
        { "id": 2, "name": "小林" }
      ]
    }
  }
}
```

可以把这两份配置放在项目的 `ResponseRules.swift` 中，供不同客户端和接口复用。

```swift
import CryoRequest

// 个人资料服务。status 为 1 时读取 result，失败时读取 msg。
let profileRule: CryoResponseConfiguration = .standard(
    codeKey: "status", successCodes: [1], messageKey: "msg", dataKey: "result"
)

// 通讯录服务。业务码和提示在 meta 中，成功后取出整页。
let pageRule = CryoResponseConfiguration(
    extractData: { json, _ in Result { try json["payload"]["page"].rawData() } },
    isSuccess: { $0["meta"]["status"].int == 1 },
    extractFailureReason: { json, _ in json["meta"]["hint"].string },
    extractBusinessCode: { json, _ in json["meta"]["status"].int }
)
```

`.standard` 只匹配顶层字段名。需要校验业务码并保留整包时用 `dataKey: ""`。直接返回对象或数组时用 `.raw`。

### 给每个客户端指定默认规则

```swift
// 两个服务器各用自己的响应格式。返回格式相同的服务器可以共用一份规则。
let profileAPI = CryoRequest {
    $0.baseURL = "https://profile.example.com"
    $0.responseConfig = profileRule
}

let directoryAPI = CryoRequest {
    $0.baseURL = "https://directory.example.com"
    $0.responseConfig = pageRule
}
```

### 普通接口直接取值

```swift
// 接口只写路径和方法，响应规则由发送请求的客户端提供。
let profile = CryoEndpoint(path: "/profile", method: .get)
let directory = CryoEndpoint(path: "/directory", method: .get)

func loadProfileName() async throws -> String {
    // profileRule 已经取出 result，读取 name 得到“小明”。
    try await profileAPI.request(profile).model(String.self, keyPath: "name")
}

func readDirectoryPage() async throws {
    // pageRule 已经取出 payload.page，列表和总数共用一次请求。
    let result = directoryAPI.request(directory)
    let rows = try await result.models(Member.self, keyPath: "list")
    let total = try await result.model(Int.self, keyPath: "total")
    print(rows.map(\.name), total) // ["小明", "小林"] 2
}
```

## 单接口响应规则

如果通讯录服务的某个接口返回个人资料格式，给它传 `responseConfig: profileRule` 即可。只有像 `responseConfig: .standard(successCodes: [0])` 这样的简单规则才建议直接写在接口里。

### 只取列表，省略 keyPath

沿用[通讯录的分页响应](#定义常用规则)。如果页面只要成员数组，先在 `ResponseRules.swift` 中定义一份列表规则，其他列表接口也可以复用。

```swift
// 只有 status 为 1 且 list 是数组才算成功。空数组也算成功。
let listRule = CryoResponseConfiguration(
    extractData: { json, _ in Result { try json["payload"]["page"]["list"].rawData() } },
    isSuccess: { json in
        json["meta"]["status"].int == 1 && json["payload"]["page"]["list"].type == .array
    },
    extractFailureReason: { json, _ in
        // 业务失败用服务端提示，列表格式错误用本地提示。
        if json["meta"]["status"].int != 1 {
            return json["meta"]["hint"].string ?? "获取列表失败"
        }
        return json["payload"]["page"]["list"].type == .array ? nil : "成员列表缺失或格式错误"
    },
    extractBusinessCode: { json, _ in json["meta"]["status"].int }
)
```

接口定义只引用规则名。

```swift
// 这个接口直接取出 payload.page.list，其他接口仍使用 pageRule。
let directoryList = CryoEndpoint(path: "/directory", method: .get, responseConfig: listRule)

func loadDirectoryList() async throws -> [Member] {
    // 直接得到小明和小林两条成员记录。
    try await directoryAPI.request(directoryList).models(Member.self)
}
```

| 选择的规则 | 提取的数据 | 读取成员列表 |
| --- | --- | --- |
| 默认 `pageRule` | `payload.page` | `.models(Member.self, keyPath: "list")` |
| 单接口 `listRule` | `payload.page.list` | `.models(Member.self)` |

`listRule` 收到 `status = 403`、`hint = "无权查看"` 时，`error.businessCode` 为 403，`error.message` 为“无权查看”。若列表中某一项无法转成 `Member`，则报解码错误。

**单接口规则会整体替换客户端的响应规则。** 自定义规则只写 `extractData` 时默认业务成功，需要校验业务码时请同时配置 `isSuccess`。

## 拦截与登录

固定请求头放在 `defaultHeaders`，动态签名放在 `requestAdapter`，登录失效和公共错误交给 `failureHandler`。

```swift
// 每次发送前写入当前时间戳，重试时重新计算。
struct TimestampAdapter: CryoRequestAdapter {
    func adapt(_ request: URLRequest) async throws -> URLRequest {
        var copy = request
        let seconds = Int(Date().timeIntervalSince1970)
        copy.setValue(String(seconds), forHTTPHeaderField: "Timestamp")
        return copy // 返回修改后的请求，抛错会阻止发送
    }
}

@MainActor
func makeClient(baseURL: String, session: CryoSession, rule: CryoResponseConfiguration) -> CryoRequest {
    CryoRequest {
        $0.baseURL = baseURL
        $0.authSession = session // 登录后自动带上当前 Token
        $0.defaultHeaders.append(.init(name: "Platform", value: "iOS"))
        $0.requestAdapter = TimestampAdapter()
        $0.responseConfig = rule // 共用登录和请求处理逻辑，分别指定响应规则
        $0.failureHandler = .init(
            onSessionExpired: { print("请重新登录", $0.message) },
            onFailure: { print($0.message) }
        )
    }
}

// 只有两个服务都接受同一个 Token 时，才给它们传入同一个 session。
@MainActor let session = CryoSession()
@MainActor let users = makeClient(baseURL: "https://users.example.com", session: session, rule: profileRule)
@MainActor let orders = makeClient(baseURL: "https://orders.example.com", session: session, rule: pageRule)
```

### 登录与多服务器

- **登录**　拿到 Token 后调用 `try session.login(token: token)`，用 `session.isLoggedIn` 读取状态，退出时调用 `try session.logout()`。
- **保存与刷新**　默认只存内存。需要持久化时用 `CryoSession(store: CryoKeychainStore(service: "com.example.app"))`。在 `refresh` 闭包中返回新 Token，凭证失效返回 `nil`，临时网络错误请抛出。
- **多个服务器**　每个地址创建一个客户端。只复用拦截规则时，传入各自的 `CryoSession`。跨源完整地址默认不继承客户端的凭证、公共头和预处理器。
- **更新界面**　`onSessionExpired` 在主执行器执行。`onFailure` 的执行线程不固定，更新界面请切到主执行器。

## 单接口配置

在 `CryoEndpoint` 上只写这个接口需要调整的项。例如，公开报表无需登录，发送前要加时间戳，并且接受两种成功码。

```swift
let signedReport = CryoEndpoint(
    path: "/report", method: .get,
    timeout: 15,                         // 只为报表设置 15 秒超时
    sendToken: false,                    // 不自动携带登录凭证
    requestAdapter: TimestampAdapter(),  // 仍执行上文的时间戳处理
    responseConfig: .standard(successCodes: [0, 200]), // 成功后读取 data
    failureHandler: .init(onFailure: { error in
        print("报表请求失败", error.message) // 替换此接口的公共失败处理
    })
)

func loadReport() async throws -> Int {
    // 仅本次请求带上地区头。响应为 {"code":200,"data":{"total":2}} 时返回 2。
    try await API.request(signedReport, headers: [.init(name: "X-Region", value: "CN")])
        .model(Int.self, keyPath: "total")
}
```

| 配置项 | 单接口写法 | 省略时的行为 |
| --- | --- | --- |
| 地址 | `path: "https://api.example.com/report", useBaseURL: false` | 默认将 `baseURL` 与必填的 `path` 直接拼接 |
| 方法和参数编码 | `method: .post, encoding: .form` | POST，按方法自动选编码 |
| 超时 | `timeout: 15` | 沿用客户端超时，默认 30 秒 |
| 登录凭证 | `sendToken: false` 关闭自动携带，`authSession: otherSession` 指定独立会话 | 同源请求沿用客户端设置 |
| 发送前处理 | `requestAdapter: TimestampAdapter()` 替换，`.disabled` 跳过 | 同源请求沿用客户端预处理器 |
| 重复请求 | `duplicatePolicy: .share`、`.reject` 或 `.allow` | 沿用客户端策略，默认独立发送 |
| 响应判断和取值 | `responseConfig: pageRule` 自定义，`.raw` 读取整包 | 沿用客户端响应规则 |
| 错误通知 | `failureHandler: .init(...)` 自定义，`.silent` 关闭公共通知 | 沿用客户端错误处理 |
| 调试说明 | `description: "公开报表"` | 留空，说明不会发给服务器 |

`responseConfig` 决定何时成功、失败原因和提取哪层数据。`failureHandler` 决定失败后通知谁。只想让当前页面提示时，用 `.silent` 配合 `catch` 或 `failure`，会话失效清理仍会执行。

## 共享与取消

通过 `API.request(...)` 发起的请求默认独立发送。要共享或拦截同时进行的相同请求，可设置 `duplicatePolicy`。上传、下载和流式请求始终独立执行。

```swift
// 两个页面同时查同一份分数，只发送一次。
let scores = CryoEndpoint(path: "/scores", method: .get, duplicatePolicy: .share)
// 订单提交期间，重复提交会收到 .duplicate。
let submit = CryoEndpoint(path: "/orders", duplicatePolicy: .reject)
```

| 策略 | 相同请求还在进行时 |
| --- | --- |
| `.allow` | 每次独立发送 |
| `.share` | 共用一次传输，各自取值和取消 |
| `.reject` | 拦截后来的相同请求，返回重复请求错误（`.duplicate`） |

- **只共享进行中的请求**。完成后再调用会重新请求。不同客户端、策略、登录会话、方法、地址、超时、请求头、Cookie 或请求体会分开处理。共享时建议复用同一接口定义，底层鉴权和 HTTP 错误处理沿用首次请求的配置。
- **独立取消**。对 `let result = API.request(scores)` 的返回值使用 `result.cancel()` 或取消对应的 Swift 任务。其他调用者继续等待，最后一位取消才停止传输。直接操作底层 `result.request.cancel()` 会取消整次传输。
- **动态请求独立发送**。自定义请求预处理器、编码器、Session 拦截器或无法确认凭证版本时，两种去重策略都不生效。比如租户 ID 每次动态读取，SDK 无法事先确认是否属于同一租户。可将已确定的租户 ID 通过单次 `headers` 传入。流式请求、SSE、上传和下载不参与去重。

## 日志

Debug 构建默认使用 `.debug`。Release 构建不输出网络日志，即使手动设置为 `.debug` 也不会打印。

下面沿用快速开始的成员列表。修改 `logging.level` 即可切换输出级别。

```swift
// 将示例域名和成功码换成自己服务的配置。
let logAPI = CryoRequest {
    $0.baseURL = "https://api.example.com"
    $0.responseConfig = memberRule
    $0.logging.level = .debug          // 可换成 .info、.error、.metadata 或 .off
    $0.logging.showHeaders = false    // 隐藏请求头，默认显示
    $0.logging.bodyLimit = 2_000      // 限制每段日志的字符数
    $0.logging.sensitiveKeys = ["address", "realName"] // 按业务补充脱敏字段
}

func loadMemberPage(_ page: Int) async throws -> [Member] {
    // description 方便在日志中识别接口，不会发给服务器。
    let endpoint = CryoEndpoint(path: "/members", method: .get, description: "成员列表")
    return try await logAPI.request(endpoint, parameters: ["page": page])
        .models(Member.self, keyPath: "list")
}
```

`.debug` 显示详情，`.info` 每次请求一行，`.error` 仅记录失败，`.metadata` 隐藏路径和正文，`.off` 关闭日志。避免在日志中暴露个人信息。

[更新记录](CHANGELOG.md)