import Foundation
import Alamofire

// MARK: - 定义请求模型

/// `CryoEndpoint` 封装单个网络请求的所有参数，包括路径、方法、超时、编码方式等。
///
/// 该结构体用于描述 HTTP 请求的所有细节，支持灵活定制请求方式、参数编码、超时、以及接口说明。
///
/// ### 使用示例
/// ```swift
/// // 最基础用法
/// let model = CryoEndpoint(path: "/user/info")
/// // 自定义 GET
/// let model = CryoEndpoint(path: "/user/list", method: .get, timeout: 10)
/// // 自定义编码
/// let model = CryoEndpoint(path: "/upload", encoding: .form)
/// ```
///
/// - Note:
///   - `useBaseURL` 为 true 时，path 会自动与配置的 baseURL 拼接。
///   - 支持自定义 CryoParameterEncoding，便于特殊接口适配。
///
/// - SeeAlso: ``CryoParameterEncoding``
public struct CryoEndpoint: Sendable {
    /// 相同端点的副本共享身份，用于识别无法逐值比较的自定义闭包。
    let identity = UUID()
    /// 接口路径，如 `/user/info`。
    var path: String
    /// 仅模拟模式使用，默认未配置。
    let stub: CryoStub?
    
    /// 是否拼接 baseURL（true 时使用配置的基础 URL 拼接 path）
    var useBaseURL: Bool = true

    /// HTTP 请求方式（GET、POST、PUT 等）
    var method: HTTPMethod = .post
    
    /// 参数编码格式（默认按请求方法选择）
    var encoding: CryoParameterEncoding = .automatic
    
    /// 超时时间（秒）
    var timeout: Double
    
    /// 接口说明（用于文档、调试等）
    var description: String = ""
    
    var duplicatePolicy: CryoDuplicatePolicy?
    var credentials: CryoSession?
    var shouldSendToken: Bool?
    var extraAdapter: CryoRequestAdapter?
    var rules: CryoResponseConfigurable?
    var failures = CryoFailureHandler.inherited

    /// 创建单个接口。省略模块即继承全局配置，未登录也会发送请求。
    /// - Parameters:
    ///   - path: 相对路径或完整 URL。
    ///   - useBaseURL: 为 true 时直接拼接 baseURL 和 path。
    ///   - method: HTTP 方法，默认 POST。
    ///   - encoding: 默认按 HTTP 方法选择。GET、HEAD、DELETE 使用查询参数，其他方法使用 JSON。
    ///   - timeout: 秒数，0 表示沿用客户端超时。
    ///   - requestAdapter: 发送前动态修改请求，传入独立预处理器覆盖全局设置，.disabled 跳过预处理。
    ///   - duplicatePolicy: 普通请求去重策略。省略时继承客户端设置，.allow 强制独立发送。
    ///   - responseConfig: 独立业务规则，.raw 不拆包装。
    ///   - failureHandler: 独立错误处理，.silent 保留失效清理但不通知全局。
    ///   - stub: 当前接口的模拟结果，需客户端开启模拟。
    ///   - description: 接口说明，不会发送到服务端。
    public init(path: String, useBaseURL: Bool = true, method: HTTPMethod = .post,
                encoding: CryoParameterEncoding = .automatic, timeout: TimeInterval = 0,
                requestAdapter: CryoRequestAdapter = CryoInheritedConfiguration.shared,
                duplicatePolicy: CryoDuplicatePolicy? = nil,
                responseConfig: CryoResponseConfigurable = CryoInheritedConfiguration.shared,
                failureHandler: CryoFailureHandler = .inherited, description: String = "", stub: CryoStub? = nil) {
        self.duplicatePolicy = duplicatePolicy
        self.path = path
        self.stub = stub
        self.useBaseURL = useBaseURL
        self.method = method
        self.encoding = encoding
        self.timeout = timeout
        self.description = description
        extraAdapter = requestAdapter is CryoInheritedConfiguration ? nil : requestAdapter
        rules = responseConfig is CryoInheritedConfiguration ? nil : responseConfig
        failures = failureHandler
    }

    /// 创建单个接口。省略模块即继承全局配置，未登录也会发送请求。
    /// - Parameters:
    ///   - path: 相对路径或完整 URL。
    ///   - useBaseURL: 为 true 时直接拼接 baseURL 和 path。
    ///   - method: HTTP 方法，默认 POST。
    ///   - encoding: 默认按 HTTP 方法选择。GET、HEAD、DELETE 使用查询参数，其他方法使用 JSON。
    ///   - timeout: 秒数，0 表示沿用客户端超时。
    ///   - authSession: 独立会话。跨源时只允许不同于默认会话的凭证，请使用固定可信地址。
    ///   - requestAdapter: 发送前动态修改请求，传入独立预处理器覆盖全局设置，.disabled 跳过预处理。
    ///   - duplicatePolicy: 普通请求去重策略。省略时继承客户端设置，.allow 强制独立发送。
    ///   - responseConfig: 独立业务规则，.raw 不拆包装。
    ///   - failureHandler: 独立错误处理，.silent 保留失效清理但不通知全局。
    ///   - stub: 当前接口的模拟结果，需客户端开启模拟。
    ///   - description: 接口说明，不会发送到服务端。
    public init(path: String, useBaseURL: Bool = true, method: HTTPMethod = .post,
                encoding: CryoParameterEncoding = .automatic, timeout: TimeInterval = 0,
                authSession: CryoSession,
                requestAdapter: CryoRequestAdapter = CryoInheritedConfiguration.shared,
                duplicatePolicy: CryoDuplicatePolicy? = nil,
                responseConfig: CryoResponseConfigurable = CryoInheritedConfiguration.shared,
                failureHandler: CryoFailureHandler = .inherited, description: String = "", stub: CryoStub? = nil) {
        self.init(path: path, useBaseURL: useBaseURL, method: method, encoding: encoding, timeout: timeout,
                  requestAdapter: requestAdapter, duplicatePolicy: duplicatePolicy, responseConfig: responseConfig,
                  failureHandler: failureHandler, description: description, stub: stub)
        credentials = authSession
    }

    /// 创建单个接口。省略模块即继承全局配置，未登录也会发送请求。
    /// - Parameters:
    ///   - path: 相对路径或完整 URL。
    ///   - useBaseURL: 为 true 时直接拼接 baseURL 和 path。
    ///   - method: HTTP 方法，默认 POST。
    ///   - encoding: 默认按 HTTP 方法选择。GET、HEAD、DELETE 使用查询参数，其他方法使用 JSON。
    ///   - timeout: 秒数，0 表示沿用客户端超时。
    ///   - sendToken: 是否自动发送可用凭证，false 仍执行自定义适配和响应解析。
    ///   - requestAdapter: 发送前动态修改请求，传入独立预处理器覆盖全局设置，.disabled 跳过预处理。
    ///   - duplicatePolicy: 普通请求去重策略。省略时继承客户端设置，.allow 强制独立发送。
    ///   - responseConfig: 独立业务规则，.raw 不拆包装。
    ///   - failureHandler: 独立错误处理，.silent 保留失效清理但不通知全局。
    ///   - stub: 当前接口的模拟结果，需客户端开启模拟。
    ///   - description: 接口说明，不会发送到服务端。
    public init(path: String, useBaseURL: Bool = true, method: HTTPMethod = .post,
                encoding: CryoParameterEncoding = .automatic, timeout: TimeInterval = 0,
                sendToken: Bool,
                requestAdapter: CryoRequestAdapter = CryoInheritedConfiguration.shared,
                duplicatePolicy: CryoDuplicatePolicy? = nil,
                responseConfig: CryoResponseConfigurable = CryoInheritedConfiguration.shared,
                failureHandler: CryoFailureHandler = .inherited, description: String = "", stub: CryoStub? = nil) {
        self.init(path: path, useBaseURL: useBaseURL, method: method, encoding: encoding, timeout: timeout,
                  requestAdapter: requestAdapter, duplicatePolicy: duplicatePolicy, responseConfig: responseConfig,
                  failureHandler: failureHandler, description: description, stub: stub)
        shouldSendToken = sendToken
    }

    /// 创建单个接口。省略模块即继承全局配置，未登录也会发送请求。
    /// - Parameters:
    ///   - path: 相对路径或完整 URL。
    ///   - useBaseURL: 为 true 时直接拼接 baseURL 和 path。
    ///   - method: HTTP 方法，默认 POST。
    ///   - encoding: 默认按 HTTP 方法选择。GET、HEAD、DELETE 使用查询参数，其他方法使用 JSON。
    ///   - timeout: 秒数，0 表示沿用客户端超时。
    ///   - sendToken: 是否自动发送可用凭证，false 仍执行自定义适配和响应解析。
    ///   - authSession: 独立会话。跨源时只允许不同于默认会话的凭证，请使用固定可信地址。
    ///   - requestAdapter: 发送前动态修改请求，传入独立预处理器覆盖全局设置，.disabled 跳过预处理。
    ///   - duplicatePolicy: 普通请求去重策略。省略时继承客户端设置，.allow 强制独立发送。
    ///   - responseConfig: 独立业务规则，.raw 不拆包装。
    ///   - failureHandler: 独立错误处理，.silent 保留失效清理但不通知全局。
    ///   - stub: 当前接口的模拟结果，需客户端开启模拟。
    ///   - description: 接口说明，不会发送到服务端。
    public init(path: String, useBaseURL: Bool = true, method: HTTPMethod = .post,
                encoding: CryoParameterEncoding = .automatic, timeout: TimeInterval = 0,
                sendToken: Bool,
                authSession: CryoSession,
                requestAdapter: CryoRequestAdapter = CryoInheritedConfiguration.shared,
                duplicatePolicy: CryoDuplicatePolicy? = nil,
                responseConfig: CryoResponseConfigurable = CryoInheritedConfiguration.shared,
                failureHandler: CryoFailureHandler = .inherited, description: String = "", stub: CryoStub? = nil) {
        self.init(path: path, useBaseURL: useBaseURL, method: method, encoding: encoding, timeout: timeout,
                  requestAdapter: requestAdapter, duplicatePolicy: duplicatePolicy, responseConfig: responseConfig,
                  failureHandler: failureHandler, description: description, stub: stub)
        shouldSendToken = sendToken
        credentials = authSession
    }

    /// 获取完整 URL（自动拼接 baseURL 或原样返回）
    /// - Parameter baseURL: 基础 URL
    /// - Returns: 拼接后的完整请求 URL
    public func fullURL(with baseURL: String) -> String {
        useBaseURL ? baseURL + path : path
    }
}
