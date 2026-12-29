# Changelog

**简体中文** · [English](CHANGELOG.en.md)

## 下一主版本（未发布）

### 连接、进度与任务队列

- SSE 取消后立即重连时，旧连接的预处理错误不会再关闭新连接。重连日志会显示实际等待秒数与重试次数。
- 共享普通请求时，每次调用可独立接收上传进度。取消其中一个结果只移除它自己的进度通知，同一结果重复注册仍以最后一次为准。
- 上传和下载任务在开始、暂停、恢复和取消时主动通知单任务观察者。已完成部分下载、其余全部暂停时，批次状态为暂停。
- 队列按任务 ID 移除等待项，按入队顺序启动。没有观察者时跳过列表快照和进度统计，连续无效的上传任务不会递归启动下一项。
- 普通响应和完整响应共用 HTTP、网络与业务校验流程，保留原有数据提取和自定义错误处理入口。

### 模拟、传参与字段转换

- `CryoSwiftyJSONUtils.normalize` 只展开一层字符串形式的 JSON 对象或数组，保留路径、引号和换行等转义内容。无效 JSON 返回 `nil`。`decodeFromJson` 会保留原文中的分隔符，避免把换行分隔的两个数字误读成一个数字。

- Debug 普通请求可通过 stubEnabled 开启模拟。默认未命中即失败，Release 显式开启时拒绝发送普通请求。
- 普通请求与直接上传新增 query。路径、query、URL 编码的 parameters 按顺序追加，同名键全部保留。
- 仅依赖 CryoUtility 3.x 的 CryoCore。JSON 和原生解码容器共用字段转换规则。
- **不兼容变更**：移除开发版的 `json.fields`，直接写 `json.int("age")`，字符串 "18" 也会得到 18。string、int、double、bool 的默认值参数从 `defaultValue:` 改为 `default:`，可选方法从 `optionalInt` 等改为 `intIfPresent` 等。空字符串保留原值。需要严格匹配类型时可使用 `json["age"].int`。
- 旧 jsonModel、jsonModels 可迁移至 model、models，自定义解析和含点号的字面键用 map。

### 升级前检查

CryoUtility 3.0.0 更新过同名标签。本分支的 `Package.resolved` 已锁定到 `96904dc`。宿主工程使用自己的锁文件，升级时请检查其中 `cryoutility` 对应的提交。只接入 CryoRequest 时仍只链接 CryoCore。

**所有普通请求准备完成后会自动发送。** 2.0.0 配合 Alamofire 5.10.2 默认 Session 时，未订阅读取的 `.allow` 可能停留在初始化状态，另外两种策略会启动。本版统一启动时机。请检查预先创建写请求的代码，避免下单、删除、扣款等操作提前提交。

**开发版最低工具链升级至 Swift 6.2。** SDK 默认启用 Swift 6 语言模式，最低系统仍为 iOS 17、macOS 14、tvOS 17、watchOS 10。App 可以继续使用 Swift 5 语言模式。

- 字典参数从 `[String: Any]` 改为 `CryoParameters`（`[String: any Sendable]` 的别名）。可直接传字典，也可先声明 `let params: CryoParameters = ["name": "小明", "age": 18]`。普通请求也可提交 `Encodable`，同步编码后再异步准备。
- 响应模型、流式模型、转换结果和上传模型须符合 `Sendable`。把旧可变模型拆为用于解码的值类型和主执行器管理的页面状态。直接使用 `try await result.json()` 可取得独立的 JSON，跨任务共享请提取为值类型或 Data。
- 成功、局部失败、进度、队列回调和下载委托明确使用 `@MainActor`。`CryoStreamController` 的创建、控制和回调也在主执行器，分帧与解码仍在后台。登录失效通知在主执行器，普通全局失败处理器和日志输出需自行保证线程安全。
- 新旧上传队列继续严格处理解码错误。旧队列池先移除登记再异步清理，避免同名新队列被旧清理流程移除。传错模型类型不会再删除其他类型的上传队列。

将客户端和类型放在同一文件，示例域名请替换成实际服务。业务响应示例为 `{"code":200,"data":{"user":{"name":"小明"},"list":[{"name":"小明"}]}}`。

```swift
import Foundation
import CryoRequest
import SwiftyJSON

// 同源接口使用标准业务包装。客户端仅初始化一次。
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

### 请求启动、取消与底层访问

1. 创建客户端、接口和调用 `request` 仍是同步的。参数快照完成后 SDK 异步取凭证、预处理并登记。准备失败、取消或拒绝重复时不发送。原非可选 `result.request` 改为 `try await result.underlyingRequest()`，只等待准备完成。直接取消底层对象会终止所有共享者。
2. `.allow` 仍为默认值。`.share` 和 `.reject` 现在比较预处理完成后的实际内容，按登记顺序协调。不同凭证、查询、请求头、Cookie、请求体或超时不会合并。接口覆盖全局策略。无法确认凭证版本、自定义编码、流式请求体和底层 Session 拦截器独立发送。仅共享正在传输的普通请求，后续调用重新访问服务器。服务端幂等仍需要业务方复用幂等标识。

```swift
// 提前定义接口安全，只有确认后才创建请求。无需读取也会发送。
let submitEndpoint = CryoEndpoint(path: "/orders", duplicatePolicy: .reject)
@MainActor func confirmOrder(_ key: String) async throws {
    try await service.request(submitEndpoint, headers: [.idempotencyKey(key)]).success()
}

@MainActor func inspectSharedRequest() async throws {
    let endpoint = CryoEndpoint(path: "/profile", method: .get, duplicatePolicy: .share)
    let first = service.request(endpoint)
    let second = service.request(endpoint)
    print(try await first.underlyingRequest().id) // 诊断用的真实传输 ID
    first.cancel() // 仅放弃第一个调用
    print(try await second.model(String.self, keyPath: "user.name")) // 小明
}
```

### 响应、错误和日志

3. 业务规则、字段选择、原文和完整响应解析、解码及转换在后台执行。自定义响应闭包和旧 parser 需要 `@Sendable`，请将 UI 赋值移到主执行器上的读取回调中。
4. 同一传输的同一公共错误向同一处理器报告一次，局部错误逐个交付。独立处理器、静默和原文读取分别生效。登录失效仍核对当前会话。读取特有的路径、解码或闭包错误不影响其他读取。
5. 同一传输只输出一次完整网络日志，后续解码问题追加带请求 ID、模型和路径的诊断。`.error` 不会因首次成功而漏掉后续错误。Release 仍关闭，上传文件正文和下载文件不进入日志。没有新增解析或历史响应缓存。
6. 新增 `map`，业务校验通过后转换 JSON。返回 nil 是有效结果，抛错为本次解析失败。
7. 新增 `success`，校验 HTTP 和业务结果后返回 Void，不依赖 data。允许空正文的 204 接口可以显式选 `.raw`，需要业务码时仍使用标准规则。
8. `model/models` 同时支持两种模型，双协议优先 Decodable。显式手动初始化覆盖默认桥接。旧 `jsonModel/jsonModels` 保留并标记废弃，旧路径是字面字段名，旧数组会过滤坏项。新路径支持点分字段和数组下标，坏项会报错。旧闭包式单模型返回 nil 仍失败。

```swift
@MainActor func readProfile() async throws {
    let result = service.request(.init(path: "/profile", method: .get))
    // 新入口同时支持原生和手动模型。
    let user = try await result.model(User.self, keyPath: "user")
    let cards = try await result.models(Card.self, keyPath: "list")
    let text = try await result.map { $0["user"]["name"].stringValue }
    print(user.name, cards[0].name, text) // 小明 小明 小明

    // 显式选择手动初始化，或读取名字本身含点的字段。
    let manual = try await result.map { Card(json: $0["user"]) }
    let literal = try await result.map { $0["user.name"].string }
    print(manual?.name as Any, literal as Any) // Optional("小明") nil

    // 旧写法仍可编译，会收到废弃警告。
    _ = try await result.jsonModel(Card.self, keyPath: "user")
    _ = try await result.jsonModels(Card.self, keyPath: "list")
    _ = try await result.jsonModel(parser: { $0["user"]["name"].string })

    // 后端返回 {"code":200} 即可完成。业务失败仍会抛错。
    try await service.request(.init(path: "/mark-read")).success()
}
```

### 文件传输与队列

9. 客户端文件入口复用 Session、凭证、超时、默认头、预处理、刷新和错误规则。跨源地址默认隔离，跨源重定向拒绝。不同服务器请创建不同客户端，需要共享登录时显式指定同一会话。
10. `upload` 的 `file:` 和 `files:` 分别提交单个文件和一个多文件表单。支持 Data、本地文件 URL、文本字段与单次请求头。使用 POST、PUT 或 PATCH 和自动编码，边界由编码器生成。返回 CryoResult，支持进度、取消和普通结果读取，解码失败不重传。
11. `download` 支持 GET 端点或完整 URL，参数按查询编码。默认使用 Caches/CryoRequest，也可指定文件名或目标 URL。同名冲突报错，失败或取消清理临时文件。支持进度和进程内暂停恢复。非 2xx 错误正文限制 64 KiB，默认允许合法 JSON 文件，仅 `validateJSON: true` 按响应规则校验 JSON 类型且限制 64 KiB。
12. `uploadManager` 和 `downloadManager` 在每个客户端独立复用兼容队列，配置冲突抛错。认证队列只接受 CryoSession 或内置 Token 管理器。旧任务不能使用新账号凭证继续。原有独立和全局池接口保留，新旧上传管理器的模型解析失败都标记为失败，可通过 `failure` 查看原因。原独立下载管理器保留覆盖行为。

上传和下载任务取消后会释放内部暂停控制对象。重新排队时清空上一次的失败信息和进度。独立下载队列也能通过任务的 `failure` 查看地址解析、HTTP 和写入错误。

```swift
struct Attachment: Decodable { let url: String }
@MainActor func transfer(_ bytes: Data, local: URL, target: URL) async throws {
    let endpoint = CryoEndpoint(path: "/files")
    let image = CryoUploadFile(data: bytes, fileName: "a.jpg", mimeType: "image/jpeg")
    let disk = CryoUploadFile(fileURL: local)
    // 单文件读取后端返回的 data.url。多个文件也可以一次提交。
    let posted = try await service.upload(endpoint, file: image).model(Attachment.self)
    print(posted.url)
    try await service.upload(endpoint, files: [image, disk], parameters: ["group": "photos"]).success()

    // 直接获取本地 URL。下载时可在按钮事件中调用 pause、resume 或 cancel。
    let task = service.download(.init(path: "/guide", method: .get), destination: target)
    print(try await task.progress { print($0) }.file())

    // 每个任务分别占用并发名额，默认最多三个。
    let uploads = try service.uploadManager(endpoint, identifier: "images", model: Attachment.self)
    let id = await uploads.addTask(files: [image])
    await uploads.startTask(id: id)
    let downloads = try service.downloadManager(identifier: "videos", maxConcurrentDownloads: 2)
    let ids = await downloads.batchDownload(pathsOrURLs: ["/a.mp4", "/b.mp4"])
    print(ids.count) // 2
}
```


## CryoRequest 2.0.0

本次为破坏性更新。最低版本为 iOS 17、macOS 14、tvOS 17 和 watchOS 10，使用 Swift 5.10 或更高版本。

- 普通请求支持 `duplicatePolicy`。默认独立发送，`.reject` 拒绝重复发送，`.share` 共享进行中的请求，支持独立取消。
- 支持 `.idempotencyKey(orderKey)`，Debug 默认隐藏幂等标识。补充请求预处理和多服务器示例。
- Debug 默认打印脱敏网络日志，支持错误详情、单行摘要和关闭选项。区分 HTTP、业务、登录失效与模型解码错误，支持字段路径定位。Release 不输出网络日志。
- SwiftPM 包、产品、模块和客户端统一为 `CryoRequest`，配置类型为 `CryoRequestConfiguration`。
- `CryoParameterEncoding` 支持 automatic、query、json、form 和 custom。GET、HEAD、DELETE 默认追加到 URL，其他方法默认发送 JSON。普通请求、单次流和 SSE 支持字典或 Encodable 模型。
- 提供媒体类型、语言和缓存枚举。按请求体自动设置 Content-Type，显式请求头优先。默认优先接收 JSON，也接受其他格式。
- 公开类型统一采用 Cryo 前缀。使用 `CryoEndpoint` 定义接口，按需覆盖 `authSession`、`requestAdapter`、`responseConfig` 和 `failureHandler`。
- `sendToken` 仅控制自动凭证处理。支持独立会话、钥匙串恢复、401 刷新和失效去重。跨源默认隔离主会话凭证、默认请求头和适配器。
- `CryoResponseConfiguration.standard` 支持自定义业务字段。新增统一的 `data`、`json`、`model`、`models` 回调与异步方法，支持在业务数据中按路径读取节点。
- `CryoSSEClient` 支持事件解析、退避重连和 Last-Event-ID 续传。提供单次流、批量上传及下载。

### 升级迁移

不提供旧 API 别名。此前使用同名预发布标签的工程需核对 Package.resolved 的 revision。[查看入门示例](https://github.com/snoux/CryoRequest/blob/2.0.0/README.md)。

## 2.0.0-beta.1（预发布）

### 请求、传输与实时订阅

- 新增 `SSEClient`、`SSEEvent` 和 `SSEConfiguration`，支持后台解析、主线程回调、游标续传、退避、Retry-After 和缓冲上限。
- 统一注入 Alamofire Session。相同凭证存储与会话合并并发刷新，单个请求的 401 最多重试一次。
- 普通异步请求和流式订阅传播取消，多个消费者独立结束。单次流按 SSE、完整 JSON 或逐行 JSON 分帧。
- 修复上传下载暂停恢复、取消和删除时的并发名额管理，隔离过期回调。下载改用文件 URL 和临时文件，避免错误响应覆盖目标文件。
- 网络日志默认关闭，DEBUG 下支持元数据或脱敏预览及自定义接收器。

### 破坏性变更

- 移除 `intercept***` 的 8 个字符串失败回调重载。使用 `failure` 接收 `CryoFailure`，通过 `failure.message` 获取文案。省略局部回调时仍执行已配置的全局处理。`response***` 的 `failed(CryoError)` 保持不变。
- 移除 `DefaultInterceptor` 的两个废弃初始化器，改用闭包配置业务成功条件、数据提取和错误文案。
- 移除 `TokenManagerProtocol.clearToken()` 的空字符串默认实现。自定义实现需自行清除凭证。

### 接入注意事项

- SwiftPM 试用时指定精确版本 `2.0.0-beta.1`。生产项目可继续使用 `1.0.4`。
- SSE 断线补发依赖服务端支持 `Last-Event-ID`。

## 1.0.4

### 拦截器便捷配置

- `DefaultInterceptor` 初始化器新增 `handleFailure` 闭包，简单应用无需创建子类即可配置全局失败处理。
- `DefaultInterceptor(responseConfig:authenticationSession:handleFailure:)` 同样支持闭包式全局失败处理。
- `TokenManagerProtocol` 与 `DefaultTokenManager` 新增 `clearToken()`；默认拦截器忽略空字符串 Token，避免注入空 `Authorization`。
- `DefaultAuthenticationSessionManager` 新增 `isAuthenticated:` 同步初始化方式，避免全局配置时必须使用 `await restore(using:)`。
- `AuthenticationSessionManaging` 新增 `beginLogoutIfCurrent(for:)` 便捷方法，可直接基于 `CryoFailure.authenticationRevision` 做会话校验。
- 文档补充 `extractFailureReason` 的调用时机：仅在 HTTP 2xx 且业务判定失败时用于提取业务失败原因。

### 统一失败模型

- 新增 `CryoFailure`，统一表示 HTTP、业务、网络、解析、取消和未配置拦截器等失败。
- `CryoFailure.Kind` 新增 `authenticationExpired`、`http`、`business`、`network`、`decoding`、`cancelled`、`interceptorMissing` 和 `unknown`。
- `CryoFailure` 保留错误文案、HTTP 状态码、业务错误码、原始响应体和底层错误。
- HTTP 401 默认归类为 `authenticationExpired`，其他 HTTP 非 `2xx` 归类为 `http`。

### 拦截器的单一全局失败入口

`DefaultInterceptor` 新增可重写方法：

```swift
open func handleFailure(
    _ failure: CryoFailure,
    request: URLRequest?
)
```

- 使用支持 `CryoFailureHandling` 的拦截器处理 `intercept***` 响应时，HTTP、业务、网络和解析错误统一经过该入口。
- 该拦截器的全局处理始终先于当前请求的可选局部失败回调执行。
- 即使调用方未传入局部失败回调，已配置拦截器的 `handleFailure` 仍会执行。
- 同步回调与 async/await 拦截调用都遵循相同规则；直接 `response***` API 不在此入口的触发范围内。
- 普通拦截请求、SwiftyJSON 拦截请求、上传和下载失败均接入统一处理。
- 方法不保证在主线程执行，UI 动作需切换到 `MainActor`。

### 局部结构化失败回调

以下核心 API 新增 `failure: (CryoFailure) -> Void` 重载：

- `interceptModel`
- `interceptModelCompleteData`
- `interceptJSON`
- `interceptModelArray`
- `interceptJSONModel`
- `interceptJSONModelArray`

`interceptJSONModelAsync` 和 `interceptJSONModelArrayAsync` 现在直接抛出 `CryoFailure`，
不再将 HTTP、业务或解析错误降级为只包含文案的 `InterceptorError`。

原有 `failed: (String) -> Void` 保持兼容，无需修改现有调用代码。

### 业务错误码

- `ResponseStructureConfig` 新增 `extractBusinessCode(from:originalData:)`。
- `ResponseConfig` 和 `DefaultInterceptor` 便捷初始化方法新增 `extractBusinessCode` 闭包。
- 默认尝试读取 JSON 中的 `code` 字段。
- 提取结果保存到 `CryoFailure.businessCode`，可与 HTTP 状态码在同一 `handleFailure` 中处理。

### HTTP 响应判断

- 默认响应拦截器优先根据 `HTTPURLResponse.statusCode` 判断 HTTP 成败。
- HTTP `2xx` 继续执行 JSON 解析、`isSuccess` 业务判断和数据提取。
- HTTP 非 `2xx` 保留真实状态码和错误响应体，不再被 `.validate()` 生成的 `ValidationError(-1003)` 遮蔽。
- 保留 `.validate()`、401 Token 刷新和 Alamofire 自动重试机制。

### 验证

- 新增 HTTP 404 分类和错误响应体保留测试。
- 新增业务错误码提取测试。
- 新增全局失败处理先于局部回调执行的测试。
- `swift test` 全部通过。

### 认证状态与会话 revision

- 新增 `AuthenticationSessionManaging`，用户可注入自己的认证状态与持久化实现。
- 新增 Actor 实现 `DefaultAuthenticationSessionManager`，原子维护 `authenticated`、`loggingOut` 和 `unauthenticated` 状态。
- 会话 revision 使用 UUID，只进行相等性比较，不依赖大小顺序。
- 请求首次适配时捕获 revision，并保存到 `CryoFailure.authenticationRevision`。
- 登录、退出或切换账号后生成新的 UUID，可阻止旧会话延迟失败响应退出当前新会话。
- 多个 `CryoRequest` 实例可共享同一个认证状态管理器。
- 框架不强制 Token 持久化方案；用户可使用自己的 Keychain、UserDefaults、数据库或账号系统。
