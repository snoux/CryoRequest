![CryoRequest · Swift 网络请求库](assets/cover-zh.svg)

**简体中文** · [English](README.en.md) · [正式版文档](https://snoux.github.io/CryoRequest/documentation/cryorequest/) · [开发版文档](https://snoux.github.io/CryoRequest/develop/documentation/cryorequest/)

# CryoRequest

CryoRequest 是基于 Alamofire 的 Swift 网络请求库，支持 async/await 和回调。

- **统一处理响应**　业务码、错误信息和数据层级配置一次，特殊接口可单独覆盖。
- **多次取值**　复用同一份响应，无需重复请求。
- **按接口处理重复请求**　查询可共享结果，提交可拦截重复请求。
- **管理文件传输和实时订阅**　上传下载队列可限制并发数，SSE 订阅支持自动重连。

[快速开始](#快速开始) · [网络请求流程](#网络请求流程) · [按模块组织接口](#按模块组织接口) · [传参](#传参) · [模拟与转换](#模拟普通请求与字段转换) · [取值](#取值) · [响应规则](#响应规则) · [单接口响应规则](#单接口响应规则) · [单接口配置](#单接口配置) · [拦截与登录](#拦截与登录) · [共享与取消](#共享与取消) · [上传下载](#上传下载) · [任务队列](#任务队列) · [流式请求](#流式请求) · [日志](#日志) · [Alamofire 封装框架对比](#alamofire-封装框架对比)

## 快速开始

### 第 1 步　添加依赖

1. 在 Xcode 选择 **File → Add Package Dependencies**。
2. 输入 `https://github.com/snoux/CryoRequest.git`。选择 **Branch → develop**。使用本地源码时选 **Add Local**。
3. 把 `CryoRequest` 添加到 App target。SwiftPM 会自动引入 Alamofire、SwiftyJSON 和 CryoCore。

**还需要添加 CryoUtility 吗？** 只做请求和模型解析时，导入 `CryoRequest` 就够了。

| 需要的功能 | 由谁提供 | 如何接入 |
| --- | --- | --- |
| 请求、响应判断、模型解析、`json.int("age")` 等 SwiftyJSON 取值方法 | CryoRequest | `import CryoRequest` |
| 字段类型转换、Decimal 和日期解析、原生 Decodable 容器取值 | CryoCore | CryoRequest 已包含，无需额外导入 |
| 金额展示、日期运算、单位换算、字符串校验、颜色、坐标和设备工具 | CryoUtility 完整版 | 另选 `CryoUtility` 产品，使用 `import CryoUtility` |

需要完整版时，在 Xcode 添加 `https://github.com/snoux/CryoUtility.git`，选择兼容的 3.x 版本。两个库共用一份 CryoCore。[查看产品功能对照](https://github.com/snoux/CryoUtility)。

要求 Swift 6.2+ 工具链，支持 iOS 17+、macOS 14+、tvOS 17+、watchOS 10+。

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

**先离线跑一次。** 用第 2 至 4 步的 Swift 代码依次替换 SwiftUI 工程的 `ContentView.swift` 内容。用 Debug 运行，页面会显示「小明、小林」，无需服务器。

```swift
import SwiftUI
import CryoRequest

// 同一台服务器的接口可以共用一个客户端。
let memberRule: CryoResponseConfiguration = .standard(successCodes: [0])
let API = CryoRequest {
    $0.baseURL = "https://api.example.com"
    $0.responseConfig = memberRule // 校验 code，成功后取出 data
    $0.stubEnabled = true // 仅用于这次离线演示，接入真实服务时删除
}
```

### 第 3 步　定义接口和成员模型

字段和类型能直接对应时，用 Swift 的 `Decodable`。需要校验字段、设置默认值或组合多个字段时，也可以用 SDK 的 [CryoJSONParseable 自定义模型](#自定义模型)。

```swift
// 定义接口时不会发送请求。
let members = CryoEndpoint(path: "/members", method: .get, stub: .json(
    #"{"code":0,"message":"成功","data":{"total":2,"list":[{"id":1,"name":"小明"},{"id":2,"name":"小林"}]}}"#
))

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

**切换到真实接口。** 删除第 2 步的 `$0.stubEnabled = true` 和第 3 步的 `stub:` 参数，换成自己的域名和路径。后续示例默认已切换。开启模拟时，未配置模拟响应的普通请求默认失败，Release 会拒绝发送普通请求。

## 网络请求流程

下图预览接入 CryoJSON 后的普通 JSON 请求。沿左侧向下看，任一步失败都会直接进入错误处理。

```mermaid
block-beta
    columns 5
    Start("调用方发起请求"):5
    space:5
    Build("01 构建请求<br/>编码参数，按配置加载凭证并签名"):2 space SetupError("请求准备失败"):2
    space:5
    Send("02 异步发送请求<br/>发送新请求或复用进行中的请求"):2 space Duplicate("重复请求被拒绝"):2
    space:5
    Receive("03 接收服务器响应<br/>等待网络传输完成"):2 space NetworkError("连接失败或请求超时"):2
    space:5
    HTTP("04 检查网络与 HTTP 状态<br/>传输成功且最终状态码为 2xx"):2 space HTTPError("响应无效或 HTTP 错误"):2
    space:5
    Validate("05 校验业务结果<br/>CryoJSON 解析响应，拦截器校验业务码"):2 space BusinessError("解析失败或业务未通过"):2
    space:5
    Select("06 提取目标数据<br/>拦截器按配置选取需要的数据"):2 space SelectionError("数据提取失败"):2
    space:5
    Convert("07 按需转换数据<br/>CryoJSON 按读取方式取值或解码模型"):2 space ConversionError("类型转换或模型解码失败"):2
    space:5
    Result("✓ 返回请求结果<br/>交付所需的数据或模型"):2 space Failure("✕ 统一错误处理<br/>报告失败原因"):2
    space:5
    Caller("调用方接收结果<br/>使用 async/await 等待结果，或通过闭包接收成功与失败通知"):5

    Start --> Build
    Build --> Send
    Send --> Receive
    Receive --> HTTP
    HTTP -- "通过" --> Validate
    Validate -- "通过" --> Select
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

调用 `request(endpoint)` 会启动请求并同步返回 `CryoResult`。下单、删除等操作应等用户确认后再调用。通过同一个 `CryoResult` [多次读取](#取值)不会重复发送请求。

- **[重复请求](#共享与取消)**　默认每次都发送新请求。已有相同请求进行中时，`.share` 共享传输，`.reject` 返回 `.duplicate`。
- **HTTP 401**　启用凭证刷新后，刷新成功时最多重试一次。
- **完整响应**　`rawJSON()` 和 `fullJSON()` 都检查 HTTP 状态并返回完整 JSON。前者跳过业务校验，后者要求校验通过。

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
    // 默认方法为 POST。混合类型的字典用 CryoParameters 声明。
    let create = CryoEndpoint(path: "/members")
    let params: CryoParameters = ["name": "小明", "age": 18]
    try await API.request(create, parameters: params).success() // 只确认操作成功
}
```

- 直接传 `parameters: ["name": "小明", "age": 18]` 也可以。`CryoParameters` 是 `[String: any Sendable]` 的别名。
- 复杂请求体可以直接传 `Encodable` 模型。单次请求头用 `headers: [.idempotencyKey(orderID)]`。
- GET、HEAD、DELETE 默认把参数放在 URL，其他方法默认发 JSON。在 `CryoEndpoint` 上用 `encoding: .query`、`.form`、`.json` 或 `.custom` 指定编码。

### 同时发送 Query 和 Body

```swift
// URL 为 /orders?channel=ios&version=2，JSON 请求体为 {"productId":1001,"quantity":2}。
func submitOrder() async throws {
    let order = CryoEndpoint(path: "/orders", method: .post)
    try await API.request(order, query: ["channel": "ios", "version": 2],
                          parameters: ["productId": 1001, "quantity": 2]).success()
}
```

普通请求和直接上传都可省略 `query`。传入原始值即可，中文、空格、加号和 & 会自动转义。路径已有的查询项保留，随后追加 `query`，最后追加按 URL 编码的 `parameters`。同名项不覆盖，数组用重复的 `key[]`。例如路径已有 `?tag=a`，再传 `query: ["tag": "b"]` 会得到 `?tag=a&tag=b`。请求体仍可传字典或 Encodable 模型。签名和重复请求判断会看到完整 URL。

## 模拟普通请求与字段转换

假设资料接口返回以下 JSON。沿用快速开始的成功码规则，模型从 `data` 开始读取，无需再传 `keyPath`。

```json
{"code":0,"data":{"user_id":10086,"age":"18","balance":"128.88","is_vip":1,"created_at":1735689600}}
```

```swift
import Foundation
import CryoRequest

// 单独创建 Debug 客户端。正常客户端沿用快速开始的 API。
let previewAPI = CryoRequest {
    $0.baseURL = "https://api.example.com"
    $0.responseConfig = memberRule
    $0.stubEnabled = true
    $0.logging.level = .off
}

// 模拟原始响应，仍会检查 HTTP 状态、业务码和模型。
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
        // 金额必填，缺失或格式错误时让模型解析失败。
        guard let amount = json.decimalIfPresent("balance") else { return nil }
        balance = amount
        id = json.string("user_id")
        age = json.int("age", default: -1)
        isVIP = json.bool("is_vip")
        createdAt = json.date("created_at", format: .seconds)
    }
}

func showProfile() async throws {
    // 换成 API.request 时会访问真实接口，模型无需改写。
    let profile = try await previewAPI.request(profileEndpoint).model(Profile.self)
    print(profile.id, profile.age, profile.balance, profile.isVIP) // 10086 18 128.88 true
}
```

- 默认关闭模拟。Debug 开启后，未配置 `stub` 的普通请求会失败。设置 `allowUnstubbedRequests = true` 才会放行到真实网络。Release 显式开启时拒绝普通请求。上传、下载和流式请求仍走真实网络。
- 用 `.json("{}", status: 500)` 模拟 HTTP 错误，用 `.error(.timedOut)` 模拟超时。两者都可加 `delay: .seconds(2)`，等待时可调用 `result.cancel()`。模拟请求独立执行，仍运行预处理器，不触发真实网络重试。
- 用 `json.int("age")` 等方法直接转换当前层的字段。键名中的点号按普通字符处理。支持 string、int、int64、float、double、bool、decimal、date。缺失、null、格式错误或溢出时，对应的 `IfPresent` 方法返回 nil，普通方法返回指定默认值，省略时分别使用空字符串、数字 0、false 或日期 nil。合法的空字符串、0 和 false 不会被替换。
- 布尔值接受 true、false、1、0 和对应字符串。日期可选 `.seconds`、`.milliseconds`、`.iso8601`、`.custom("yyyy-MM-dd")`（默认 UTC）。金额建议用最多 38 位有效数字的普通十进制字符串，不接受指数和非法后缀。JSON 数字已损失的精度无法恢复。

已经拿到单个值时，可以直接转换，不需要创建模型或额外导入工具库。

```swift
// 单值转换返回可选值。用 ?? 指定转换失败时的默认值。
let userID = 10086.string          // "10086"
let age = "18".int ?? 0           // 18
let balance = "128.88".decimal     // 128.88
let enabled = "1".bool ?? false   // true
let score = "3.14".double         // 3.14
let invalid = "18岁".int          // nil
```

原生模型也只需导入 CryoRequest 和系统框架。在 `init(from:)` 中主动转换，自动合成的 Decodable 行为不变。

```swift
// 沿用上面的响应，取到字符串 "10086" 和整数 18。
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

## 取值

回到[快速开始](#快速开始)的 `GET /members`。原始响应中的成员列表位于 `data.list`。`memberRule` 检查 `code == 0` 后取出 `data`，得到下面的对象。

```json
{"total":2,"list":[{"id":1,"name":"小明"},{"id":2,"name":"小林"}]}
```

**`keyPath` 从这个对象开始。** 读列表用 `"list"`，读第一位成员的姓名用 `"list.0.name"`，结果是“小明”。数组下标从 0 开始。如果[单接口规则直接取出列表](#单接口响应规则)，读取整个数组时就能省略 `keyPath`。

```swift
func readMembers() async throws {
    let result = API.request(members) // 同一个结果可多次读取，只发一次请求

    let rows = try await result.models(Member.self, keyPath: "list") // 整个数组
    let first = try await result.model(Member.self, keyPath: "list.0") // 第一位成员
    let total = try await result.model(Int.self, keyPath: "total") // 单个数字
    print(rows.count, first.name, total) // 2 小明 2

    // 不建模型，直接用 SwiftyJSON 取值。
    let name = try await result.map { $0["list"][0]["name"].stringValue }
    print(name) // 小明
}
```

| 想读什么 | 调用 | 成员接口的结果 |
| --- | --- | --- |
| 业务数据 | `try await result.json()` | `data` 内的 `total` 和 `list` |
| 指定节点 | `try await result.json(keyPath: "list.1")` | `{"id":2,"name":"小林"}` |
| 完整响应 | `try await result.fullJSON()` | `code`、`message`、`data` |
| 业务失败时的原文 | `try await result.rawJSON()` | 跳过业务判断的完整 JSON |
| 图片等二进制数据 | `try await result.rawData()` | 响应体字节 |

`rawJSON()` 和 `rawData()` 仍会检查 HTTP 状态。

### 自定义模型

沿用第 3 步的成员接口。假设页面要求成员必须有整数 ID，缺少姓名时显示“未命名”。用 `CryoJSONParseable` 实现 `init?(json:)`，就能把这些规则写在模型里。

```swift
import CryoRequest

struct MemberCard: CryoJSONParseable, Sendable {
    let id: Int
    let displayName: String

    // 每次收到 list 中的一个对象，例如 {"id":1,"name":"小明"}。
    init?(json: JSON) {
        guard let id = json["id"].int else { return nil } // 缺少有效 ID，解析失败
        self.id = id
        displayName = json["name"].string ?? "未命名"
    }
}

func readMemberCards() async throws {
    let result = API.request(members)
    // 和 Decodable 一样，model 取单个对象，models 取数组。
    let first = try await result.model(MemberCard.self, keyPath: "list.0")
    let cards = try await result.models(MemberCard.self, keyPath: "list")
    print(first.displayName)               // 小明
    print(cards.map(\.displayName))        // ["小明", "小林"]
}
```

`models` 逐项解析，任一项返回 `nil`，整个数组就会解析失败。模型同时遵循两个协议时，`model` 和 `models` 优先使用 `Decodable`。[模型迁移示例](CHANGELOG.md#响应错误和日志)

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

解析和 `map` 在后台执行。成功、局部失败和进度回调在主执行器执行。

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
| 模拟响应 | `stub: .error(.timedOut)` | 模拟模式下按客户端未命中策略处理，默认模式忽略 |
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

同一客户端按预处理后的实际请求比较，Token、签名或参数不同会分开发送。传输结束后再调用会重新发送。共享请求的同一公共错误只通知一次，各自仍能处理失败。

共享时，每次调用都可以用 `.progress` 监听上传进度。取消一个结果不会影响其他调用。同一结果重复设置回调时，以最后一次为准。

使用自定义编码、Session 拦截器或无法识别凭证版本时，即使设置了 `.share` 或 `.reject`，请求也会独立发送。

用 `result.cancel()` 取消当前调用，准备期间也能用。共享时最后一个订阅者取消才会停止传输。已送达服务器的操作无法通过取消撤回。

只有访问 Alamofire 的 `DataRequest` 才需要 `try await result.underlyingRequest()`。即使是 `.allow`，签名完成前也可能还没有底层请求。这里等到请求确定即可，无需等待响应。直接取消底层请求会影响所有共享者。

## 上传下载

```swift
// 上传成功时服务返回 {"code":0,"data":{"url":"https://cdn.example.com/a.jpg"}}。
struct UploadedFile: Decodable, Sendable { let url: String }

func uploadAvatar(_ bytes: Data) async throws -> String {
    // name 对应服务端接收文件的表单字段，fileName 是文件名。
    let file = CryoUploadFile(data: bytes, name: "file",
                              fileName: "avatar.jpg", mimeType: "image/jpeg")
    let result = API.upload(.init(path: "/avatar"), file: file,
                            query: ["channel": "ios"], // URL 追加 ?channel=ios
                            parameters: ["purpose": "avatar"])
    let uploaded = try await result.progress { print($0) }.model(UploadedFile.self)
    return uploaded.url // https://cdn.example.com/a.jpg
}

func downloadGuide(to target: URL) async throws -> URL {
    // target 是包含文件名的本地 URL，已有同名文件时会报错。
    let guide = CryoEndpoint(path: "/guide.pdf", method: .get)
    let download = API.download(guide, destination: target)
    return try await download.progress { print($0) }.file() // 返回本地文件地址
}
```

- **上传**　磁盘文件用 `CryoUploadFile(fileURL: url, name: "file")`。多文件用 `API.upload(endpoint, files: files)`。表单附加字段用字符串字典。
- **下载**　默认存入 `Caches/CryoRequest`。`fileName` 只指定文件名，`destination` 指定完整路径，二选一。同名时保留原文件并报错。服务用 JSON 返回业务错误时可启用 `validateJSON: true`，最多校验 64 KiB。
- **控制**　进度范围为 0 到 1。下载支持 `pause()`、`resume()` 和 `cancel()`。需要暂停上传时使用队列。

## 任务队列

```swift
func startTransfers(_ files: [CryoUploadFile]) async throws {
    // 同一个客户端用 "images" 找到这条队列，最多同时上传 3 个文件。
    let uploads = try API.uploadManager(.init(path: "/images"), identifier: "images",
                                        model: UploadedFile.self, maxConcurrentUploads: 3)
    for file in files {
        let id = await uploads.addTask(files: [file])
        await uploads.startTask(id: id) // 每个文件独立上传
    }

    // 下载队列单独限制并发数，batchDownload 会直接启动任务。
    let downloads = try API.downloadManager(identifier: "videos", maxConcurrentDownloads: 2)
    let ids = await downloads.batchDownload(pathsOrURLs: ["/a.mp4", "/b.mp4"])
    print(ids) // 保存 ID，供暂停、恢复或取消时使用
}
```

| 操作 | 上传队列 | 下载队列 |
| --- | --- | --- |
| 暂停 | `await uploads.pauseTask(id: id)` | `await downloads.pauseTask(id: id)` |
| 恢复或重试 | `await uploads.resumeTask(id: id)` | `await downloads.resumeTask(id: id)` |
| 取消 | `await uploads.cancelTask(id: id)` | `await downloads.cancelTask(id: id)` |
| 查看状态、进度、错误 | `await uploads.getTask(id: id)` | `await downloads.getTaskInfo(id: id)` |

暂停后恢复会继续原请求。失败或取消后重试会重新发送。任务的 `failure` 保存原因，上传模型解码失败也会标记为 `.failed`。

同一客户端按队列类型和 `identifier` 复用管理器，配置冲突时抛错。带认证的队列使用 `CryoSession` 或内置 Token 管理器，切换账号后旧任务不能用新账号继续。批量下载默认保存到 `Documents/Downloads`。

## 流式请求

```swift
@MainActor
func watchMessages() -> CryoSSEClient {
    // connect 建立订阅，每收到一条完整消息就触发一次 .event。
    let stream = API.sseClient(path: "/events")
    stream.connect { update in
        switch update {
        case .event(let event): print(event.data)
        case .failed(let error): print(error.message) // 订阅终止时的原因
        default: break
        }
    }
    return stream // 页面持有订阅，离开时调用 stream.cancel()
}
```

`sseClient` 支持自动重连。只读取一次连接时用 `API.streamRequest(endpoint).sseStream()`，通过 `for try await` 逐条读取。逐行 JSON 可用 `autoDecodableStream(Member.self)` 解码。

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
}

func loadMemberPage(_ page: Int) async throws -> [Member] {
    // description 方便在日志中识别接口，不会发给服务器。
    let endpoint = CryoEndpoint(path: "/members", method: .get, description: "成员列表")
    return try await logAPI.request(endpoint, parameters: ["page": page])
        .models(Member.self, keyPath: "list")
}
```

以下是本地模拟的控制台输出。先请求第 1 页，返回快速开始中的成员数据。再请求第 0 页，返回 `{"code":4001,"message":"页码无效","data":null}`。两次 HTTP 状态都是 200。请求 ID、完成时间和耗时会随运行变化。

### `.debug` 查看请求和响应详情

成功和失败都会打印。下面展示第 1 页的日志。查询参数单独列出，响应中的姓名按原值显示。

```text
━━━━━━━━ CryoRequest ━━━━━━━━
🟢 请求成功 成员列表 GET https://api.example.com/members HTTP 200 3ms
完成时间 03:15:55.032 · ID B5191716-B199-407F-9DE4-D974B4BFBB89
参数编码 Query
📤 查询参数
{
  "page" : "1"
}
📥 响应数据 application/json
{
  "code" : 0,
  "data" : {
    "list" : [
      {
        "id" : 1,
        "name" : "小明"
      },
      {
        "id" : 2,
        "name" : "小林"
      }
    ],
    "total" : 2
  },
  "message" : "成功"
}
━━━━━━━━━━━━━━━━━━━━━━━━━━
```

### `.info` 每次请求只看一行

不打印请求头、参数和正文。第二行的业务码可以帮助定位 HTTP 成功但业务失败的请求。

```text
[CryoRequest] 🟢 请求成功 成员列表 GET https://api.example.com/members HTTP 200 0ms
[CryoRequest] 🟠 业务失败 成员列表 GET https://api.example.com/members HTTP 200 0ms · 错误类型 business · 业务码 4001
```

### `.error` 只看失败详情

第 1 页成功时没有输出，第 0 页业务失败时打印以下内容。主动取消不会打印。

```text
━━━━━━━━ CryoRequest ━━━━━━━━
🟠 业务失败 成员列表 GET https://api.example.com/members HTTP 200 0ms
完成时间 03:13:09.791 · ID 457D44FF-F5F9-475C-B562-3182955C634A
参数编码 Query
错误类型 business
业务码 4001
错误描述 页码无效
📤 查询参数
{
  "page" : "0"
}
📥 响应数据 application/json
{
  "code" : 4001,
  "data" : null,
  "message" : "页码无效"
}
━━━━━━━━━━━━━━━━━━━━━━━━━━
```

### `.metadata` 隐藏路径和正文

只显示请求 ID、方法、主机、HTTP 状态和耗时。仅凭这两行无法判断哪次业务失败。

```text
[CryoRequest 7AFDBC0C-01D9-4CB8-BA69-6851D12BC624] GET api.example.com HTTP 200 0ms
[CryoRequest 2DE398CA-E9B2-4463-B16B-F8C291D589AC] GET api.example.com HTTP 200 0ms
```

### `.off` 关闭日志

两次请求都没有日志输出。调用方仍可正常读取结果或捕获错误。

## Alamofire 封装框架对比

<table>
  <thead>
    <tr><th>框架</th><th>优点</th><th>局限</th><th>适合场景</th></tr>
  </thead>
  <tbody>
    <tr>
      <th valign="top">CryoRequest</th>
      <td valign="top">
        <ul>
          <li>统一校验业务码和提取数据，单个接口可覆盖默认规则</li>
          <li>同一份响应可多次取值，按需选择解析方式</li>
          <li>按接口共享请求或拦截重复提交</li>
          <li>内置上传下载队列和 SSE 自动重连</li>
        </ul>
      </td>
      <td valign="top">
        <ul>
          <li>接口不绑定返回类型，解码时需指定目标模型</li>
          <li>要求 Swift 6.2 工具链，最低支持 iOS 17</li>
        </ul>
      </td>
      <td valign="top">多个接口共用响应格式，部分接口有自己的规则。</td>
    </tr>
    <tr>
      <th valign="top"><a href="https://github.com/Moya/Moya/blob/master/docs/Examples/Basic.md">Moya</a></th>
      <td valign="top">
        <ul>
          <li>用枚举关联值约束每个接口的入参</li>
          <li>通过插件复用请求和响应处理逻辑</li>
          <li>支持用样例数据模拟响应</li>
        </ul>
      </td>
      <td valign="top">
        <ul>
          <li>新增接口时需维护路径、方法、任务等属性</li>
          <li>业务码和数据提取规则需自行实现</li>
          <li>合并请求后，各调用方仍会收到结果，防止重复跳转需另行处理</li>
        </ul>
      </td>
      <td valign="top">集中管理接口，在后端就绪前用模拟数据开发页面。</td>
    </tr>
    <tr>
      <th valign="top"><a href="https://github.com/MLSDev/TRON">TRON</a></th>
      <td valign="top">
        <ul>
          <li>发送前明确成功模型和错误类型</li>
          <li>支持自定义响应解析</li>
          <li>支持模拟网络响应</li>
        </ul>
      </td>
      <td valign="top">
        <ul>
          <li>同一请求需要返回不同类型时，需调整请求定义或额外转换</li>
          <li>服务端错误格式不统一时，需适配不同的错误模型或解析规则</li>
        </ul>
      </td>
      <td valign="top">接口结构稳定，希望调用方直接拿到约定的模型。</td>
    </tr>
    <tr>
      <th valign="top"><a href="https://github.com/RxSwiftCommunity/RxAlamofire">RxAlamofire</a></th>
      <td valign="top">
        <ul>
          <li>将网络响应转为 RxSwift 可观察序列</li>
          <li>可组合输入事件与网络请求</li>
          <li>可订阅上传下载进度</li>
        </ul>
      </td>
      <td valign="top">
        <ul>
          <li>需要引入 RxSwift 并管理订阅生命周期</li>
          <li>接口组织方式需自行设计</li>
          <li>业务码和错误提示规则需自行实现</li>
        </ul>
      </td>
      <td valign="top">已有 RxSwift 数据流，需要把搜索输入、请求和界面更新串起来。</td>
    </tr>
  </tbody>
</table>

### 同一份响应，Moya 和 CryoRequest 怎么取值？

沿用快速开始的成员列表。即使 HTTP 返回 200，也要先检查 `code == 0`，失败时显示 `message`。

- **Moya** 的 [`Response.map`](https://github.com/Moya/Moya/blob/master/Sources/Moya/Response.swift) 也支持按路径解码。从原始响应读取成员时用 `atKeyPath: "data.list"`。多个接口都要检查 `code` 时，可以把判断放进共用的响应处理逻辑。
- **CryoRequest** 把这一步写进客户端的 `responseConfig`。校验成功后，取值起点已经是 `data`，所以用 `keyPath: "list"` 读成员，用 `keyPath: "total"` 读人数。复用同一个请求结果即可，见[取值](#取值)。

### 两个页面同时请求成员列表，会发几次？

默认都发 **2 次**。如果第一次请求还在进行，两个页面想共用一次查询，可以这样设置：

- **Moya** 在同一个 Provider 上开启 [`trackInflights`](https://github.com/Moya/Moya/blob/master/Sources/Moya/MoyaProvider%2BInternal.swift)。两个请求的 `Endpoint` 相同时只发 **1 次**，两个页面都收到结果。
- **CryoRequest** 给成员列表接口设 `.share`。同一客户端预处理后的请求匹配时只发 **1 次**，两个页面可以各自取值和取消。若签名不同，仍发 **2 次**。

### 连点两次提交，第二次会怎样？

假设第一次提交还在进行，两次请求相同。默认情况下，两个框架都会发送第二次请求。

- **Moya** 开启 `trackInflights` 后，第二次调用也会收到第一次提交的结果。如果需要单独提示“请勿重复提交”，可以在页面或业务层判断提交状态。
- **CryoRequest** 给提交接口设 `.share` 也能让两次调用共用结果。如果只希望一次调用处理提交结果，建议用 `.reject`，避免两个成功回调都触发页面跳转。

**`.duplicate` 表示 SDK 拦截了重复请求。** 使用 `.reject` 时，如果同一客户端已有相同请求正在进行，SDK 不会发送第二次请求。第二次调用读取结果时会得到 `CryoFailure`，其中 `kind == .duplicate`，默认错误描述为“相同请求正在处理中”。SDK 不会弹出 Toast，App 可以根据 `kind` 自定义提示或不显示。第一次请求照常执行，提交是否成功以它的结果为准。

以创建订单为例，建议这样分工：

- **页面** 在提交时禁用按钮并显示“提交中”。收到 `.duplicate` 时继续等待原请求，避免误报“下单失败”或提前恢复按钮。
- **SDK** 用 `.reject` 拦截同时进行的相同请求。签名不同或原请求已经结束时，新请求仍会发出。详见[共享与取消](#共享与取消)。
- **服务端** 和客户端约定每次下单的唯一标识。客户端超时重试时沿用这个标识，服务端据此保证只创建一笔订单，这就是幂等。

[更新记录与迁移说明](CHANGELOG.md)
