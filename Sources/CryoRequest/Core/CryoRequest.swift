import Foundation
import Alamofire

/// 请求参数字典。混合类型的参数可写成 `let params: CryoParameters = ["name": "小明", "age": 18]`。
/// 值需要符合所选编码器的格式要求。
public typealias CryoParameters = [String: any Sendable]

// MARK: - 配置对象

/// 客户端默认配置。单个接口可分别覆盖凭证、请求适配、响应规则和错误处理。
public struct CryoRequestConfiguration: Sendable {
    /// 打开普通请求模拟。默认关闭，Release 显式开启会拒绝发送。
    public var stubEnabled = false
    /// Debug 模拟时未配置 stub 的普通请求默认失败，设为 true 允许访问真实服务器。
    public var allowUnstubbedRequests = false

    /// 普通请求、上传下载、单次流与 SSE 共用的会话。
    public var session: Session
    /// DEBUG 默认显示详细日志，Release 不输出网络日志。
    public var logging = CryoLogConfiguration()
    /// 基础 URL
    public var baseURL: String
    /// 默认优先接收 JSON。请求体格式由参数编码器自动填写。赋值会替换整组默认头，追加单项可用 append。
    /// 仅同源请求继承。会话接管鉴权或关闭 sendToken 时忽略其中的 Authorization。
    public var defaultHeaders: [HTTPHeader]
    /// 登录会话。仅存在可用凭证时才会携带 Token。
    public var authSession: CryoSession?
    /// 自动携带凭证的全局默认值，关闭时仍会执行请求适配。
    public var sendToken = true
    /// 全局请求预处理器。发送前动态添加时间戳、租户标识或签名，重试时重新执行。
    /// 固定请求头使用 defaultHeaders，单次请求头使用 headers。默认关闭，仅同源接口继承。
    public var requestAdapter: CryoRequestAdapter = .disabled
    /// 客户端业务规则。默认读取完整响应。
    public var responseConfig: CryoResponseConfigurable = .raw
    /// 普通错误和登录失效分发规则。
    public var failureHandler: CryoFailureHandler = .init()
    /// 相同的普通请求尚未完成时，选择独立发送、拒绝或共享。默认独立发送。
    /// 按预处理后的内容比较。无法确认最终请求内容或凭证版本时独立发送。
    public var duplicatePolicy: CryoDuplicatePolicy = .allow
    /// 默认超时时间（秒）
    public var defaultTimeout: TimeInterval
    /// 未配置 authSession 时的备用凭证来源。仅管理 Token，不处理登录状态。
    public var tokenManager: CryoTokenManaging

    /// 创建配置，默认超时 30 秒，未设置业务包装时直接读取原文。
    public init(
        baseURL: String = "",
        defaultHeaders: [HTTPHeader] = [.cryoDefaultAccept],
        defaultTimeout: TimeInterval = 30,
        tokenManager: CryoTokenManaging = CryoDefaultTokenManager(),
        session: Session = .default
    ) {
        self.session = session
        self.baseURL = baseURL
        self.defaultHeaders = defaultHeaders
        self.defaultTimeout = defaultTimeout
        self.tokenManager = tokenManager
    }
}


/// HTTP 和事件流客户端。初始化后配置固定，登录状态由会话实时维护。
public final class CryoRequest: Sendable {
    /// 队列由当前客户端独立持有，仅在调用管理器工厂时登记任务。
    let managers = ClientManagers()
    /// 不同客户端使用独立的在途请求表，即便复用了同一登录会话。
    private let flights = RequestFlights()
    /// 初始化时复制配置，内部的登录会话仍按引用共享。
    private let configuration: CryoRequestConfiguration

    /// 使用指定的配置初始化 `CryoRequest` 实例。
    ///
    /// - Parameter configuration: 用于初始化 `CryoRequest` 的配置对象。默认为 ``CryoRequestConfiguration``() 的默认实例。
    ///
    /// ### 使用示例
    /// ```swift
    /// let customConfig = CryoRequestConfiguration(baseURL: "https://api.example.com")
    /// let cryoRequest = CryoRequest(configuration: customConfig)
    /// ```
    ///
    /// - SeeAlso: ``CryoRequestConfiguration``
    public init(configuration: CryoRequestConfiguration = CryoRequestConfiguration()) {
        self.configuration = configuration
    }

    /// 使用闭包进行便捷初始化和配置 `CryoRequest` 实例。
    ///
    /// 此初始化器允许您在创建 `CryoRequest` 实例时，通过一个闭包直接修改默认的 ``CryoRequestConfiguration``。
    ///
    /// - Parameter configurator: 一个闭包，接收一个 `inout CryoRequestConfiguration` 参数，允许您在其中修改配置。
    ///
    /// ### 使用示例
    /// ```swift
    /// let cryoRequest = CryoRequest { config in
    ///     config.baseURL = "https://api.my-app.com"
    ///     config.defaultTimeout = 45
    /// }
    /// ```
    ///
    /// - SeeAlso: ``CryoRequestConfiguration``
    public convenience init(
        configurator: (inout CryoRequestConfiguration) -> Void
    ) {
        var configuration = CryoRequestConfiguration()
        configurator(&configuration)
        self.init(configuration: configuration)
    }

    // MARK: - 配置管理 API
    /// 获取当前 `CryoRequest` 实例所使用的配置。
    ///
    /// - Returns: 配置的值副本。更改副本的 baseURL 不会改变已有客户端。登录会话、Token 管理器等引用对象可能仍被共享。
    ///
    /// ### 使用示例
    /// ```swift
    /// let currentConfig = cryoRequest.getConfiguration()
    /// print("当前基础URL: \(currentConfig.baseURL)")
    /// ```
    public func getConfiguration() -> CryoRequestConfiguration {
        self.configuration
    }

}

public extension CryoRequest {
    /// 立即开始准备并自动发送普通请求，无需订阅读取。
    /// - Important: 下单、删除等写操作请等用户确认后再调用。仅声明接口时使用 CryoEndpoint。
    /// - Parameters:
    ///   - endpoint: 接口定义。默认 GET、HEAD、DELETE 参数放在 URL，其余方法写入 JSON 请求体。
    ///   - query: 追加到 URL 的查询字段，保留同名项。
    ///   - parameters: 字典中的值须满足 Sendable 和所选编码器的要求。省略时不添加请求体。
    ///   - headers: 单次请求头。同名字段覆盖默认值，显式 Content-Type 优先于编码器。
    /// - Returns: 已启动的请求。参数编码失败通过结果对象报告。
    func request(_ endpoint: CryoEndpoint, query: CryoParameters? = nil, parameters: CryoParameters? = nil,
                 headers: [HTTPHeader] = []) -> CryoResult {
        request(endpoint, query: query, payload: .dictionary(parameters), headers: headers)
    }

    /// 立即开始准备并自动发送普通请求，无需订阅读取。
    /// - Important: 下单、删除等写操作请等用户确认后再调用。仅声明接口时使用 CryoEndpoint。
    /// - Parameters:
    ///   - endpoint: 接口定义。默认 GET、HEAD、DELETE 参数放在 URL，其余方法写入 JSON 请求体。
    ///   - query: 追加到 URL 的查询字段，保留同名项。
    ///   - parameters: 可编码模型。查询、表单、自定义编码要求模型的顶层为对象。
    ///   - headers: 单次请求头。同名字段覆盖默认值，显式 Content-Type 优先于编码器。
    /// - Returns: 已启动的请求。参数编码失败通过结果对象报告。
    func request<T: Encodable>(_ endpoint: CryoEndpoint, query: CryoParameters? = nil, parameters: T,
                 headers: [HTTPHeader] = []) -> CryoResult {
        let sorted = (endpoint.duplicatePolicy ?? getConfiguration().duplicatePolicy) != .allow
        return request(endpoint, query: query, payload: RequestParameters(parameters, sorted: sorted), headers: headers)
    }

    /// 同步编码参数，凭证获取、预处理和传输登记异步完成。
    private func request(_ endpoint: CryoEndpoint, query: CryoParameters?, payload: RequestParameters, headers: [HTTPHeader]) -> CryoResult {
        let config = getConfiguration()
        let policy = RequestPolicy(endpoint, config: config, headers: headers)
        let mode = endpoint.duplicatePolicy ?? config.duplicatePolicy
        let prepared = PreparedRequest(endpoint, config: config, headers: policy.headers,
                                       query: query, parameters: payload, sorted: mode != .allow)
        let logging = config.logging.scoped(to: endpoint)
        let handle = RequestHandle()
        let adapter = policy.makeAdapter()
        handle.start { [flights] in
            let original = try prepared.asURLRequest()
            let final = try await adapter.prepare(original)
            if config.stubEnabled {
                #if DEBUG
                if let stub = endpoint.stub {
                    try await Task.sleep(for: stub.delay)
                    return { RequestBinding(StubProtocol.start(stub, request: final), policy.context) }
                }
                guard config.allowUnstubbedRequests else { throw URLError(.resourceUnavailable) }
                #else
                throw URLError(.unsupportedURL)
                #endif
            }
            let key = FlightKey(final, endpoint, config, policy, mode)
            return {
                try flights.join(key, policy: policy) {
                    let request = config.session.request(original, interceptor: adapter)
                        .redirect(using: OriginRedirect(upstream: config.session.redirectHandler))
                        .validate()
                    // 默认 Session 也要显式启动，避免无订阅的 .allow 请求停在 initialized。
                    request.resume()
                    return request
                }
            }
        }
        return CryoResult(handle: handle, session: config.session, logging: logging,
                          interceptor: policy.response, authenticationContext: policy.context, handlerID: policy.handlerID)
    }

    /// 发起单次流式请求，返回后可通过 dataStream() 消费数据。
    /// - Parameters:
    ///   - endpoint: 接口定义。默认 GET、HEAD、DELETE 参数放在 URL，其余方法写入 JSON 请求体。
    ///   - parameters: 字典中的值须满足 Sendable 和所选编码器的要求。省略时不添加请求体。
    ///   - headers: 单次请求头。同名字段覆盖默认值，显式 Content-Type 优先于编码器。
    /// - Returns: 已启动的请求。参数编码失败通过结果对象报告。
    func streamRequest(_ endpoint: CryoEndpoint, parameters: CryoParameters? = nil,
                 headers: [HTTPHeader] = []) -> CryoStreamResult {
        streamRequest(endpoint, payload: .dictionary(parameters), headers: headers)
    }

    /// 发起单次流式请求，返回后可通过 dataStream() 消费数据。
    /// - Parameters:
    ///   - endpoint: 接口定义。默认 GET、HEAD、DELETE 参数放在 URL，其余方法写入 JSON 请求体。
    ///   - parameters: 可编码模型。查询、表单、自定义编码要求模型的顶层为对象。
    ///   - headers: 单次请求头。同名字段覆盖默认值，显式 Content-Type 优先于编码器。
    /// - Returns: 已启动的请求。参数编码失败通过结果对象报告。
    func streamRequest<T: Encodable>(_ endpoint: CryoEndpoint, parameters: T,
                 headers: [HTTPHeader] = []) -> CryoStreamResult {
        streamRequest(endpoint, payload: RequestParameters(parameters), headers: headers)
    }

    private func streamRequest(_ endpoint: CryoEndpoint, payload: RequestParameters, headers: [HTTPHeader]) -> CryoStreamResult {
        let config = getConfiguration()
        let policy = RequestPolicy(endpoint, config: config, headers: headers)
        let prepared = PreparedRequest(endpoint, config: config, headers: policy.headers, parameters: payload)
        let request = config.session.streamRequest(prepared, interceptor: policy.makeAdapter())
            .redirect(using: OriginRedirect(upstream: config.session.redirectHandler))
            .validate(statusCode: 200..<300)
        if !config.session.startRequestsImmediately { request.resume() }
        return CryoStreamResult(request: request, session: config.session, logging: config.logging.scoped(to: endpoint))
    }
}
