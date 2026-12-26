import Foundation
import Alamofire

// MARK: - 配置对象

/// 客户端默认配置。单个接口可分别覆盖凭证、请求适配、响应规则和错误处理。
public struct CryoRequestConfiguration: Sendable {
    /// 普通请求、单次流与 SSE 共用的会话。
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
    /// 自定义请求预处理器、编码器、凭证管理器或 Session 拦截器可能动态改变请求，详见 CryoDuplicatePolicy。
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
public class CryoRequest {
    private let flights = RequestFlights()
    private let configurationActor: CryoRequestConfiguration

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
        self.configurationActor = configuration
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
    /// - Returns: 当前 ``CryoRequestConfiguration`` 实例。
    ///
    /// ### 使用示例
    /// ```swift
    /// let currentConfig = cryoRequest.getConfiguration()
    /// print("当前基础URL: \(currentConfig.baseURL)")
    /// ```
    public func getConfiguration() -> CryoRequestConfiguration {
        self.configurationActor
    }

}

public extension CryoRequest {
    /// 发起普通请求。
    /// - Parameters:
    ///   - endpoint: 接口定义。默认 GET、HEAD、DELETE 参数放在 URL，其余方法写入 JSON 请求体。
    ///   - parameters: 未编码的参数字典。省略时不添加请求体。
    ///   - headers: 单次请求头。同名字段覆盖默认值，显式 Content-Type 优先于编码器。
    /// - Returns: 已启动的请求。参数编码失败通过结果对象报告。
    func request(_ endpoint: CryoEndpoint, parameters: [String: Any]? = nil,
                 headers: [HTTPHeader] = []) -> CryoResult {
        request(endpoint, payload: .dictionary(parameters), headers: headers)
    }

    /// 发起普通请求。
    /// - Parameters:
    ///   - endpoint: 接口定义。默认 GET、HEAD、DELETE 参数放在 URL，其余方法写入 JSON 请求体。
    ///   - parameters: 可编码模型。查询、表单、自定义编码要求模型的顶层为对象。
    ///   - headers: 单次请求头。同名字段覆盖默认值，显式 Content-Type 优先于编码器。
    /// - Returns: 已启动的请求。参数编码失败通过结果对象报告。
    func request<T: Encodable>(_ endpoint: CryoEndpoint, parameters: T,
                 headers: [HTTPHeader] = []) -> CryoResult {
        let sorted = (endpoint.duplicatePolicy ?? getConfiguration().duplicatePolicy) != .allow
        return request(endpoint, payload: RequestParameters(parameters, sorted: sorted), headers: headers)
    }

    private func request(_ endpoint: CryoEndpoint, payload: RequestParameters, headers: [HTTPHeader]) -> CryoResult {
        let config = getConfiguration()
        let policy = RequestPolicy(endpoint, config: config, headers: headers)
        let mode = endpoint.duplicatePolicy ?? config.duplicatePolicy
        let prepared = PreparedRequest(endpoint, config: config, headers: policy.headers,
                                       parameters: payload, sorted: mode != .allow)
        let logging = config.logging.scoped(to: endpoint)
        if mode != .allow, let key = FlightKey(prepared, endpoint, config, policy, mode) {
            return flights.join(key, policy: policy, session: config.session, logging: logging) {
                self.start(prepared, config, policy)
            }
        }
        return CryoResult(request: start(prepared, config, policy), session: config.session, logging: logging,
                          interceptor: policy.response, authenticationContext: policy.context)
    }

    private func start(_ prepared: PreparedRequest, _ config: CryoRequestConfiguration,
                       _ policy: RequestPolicy) -> DataRequest {
        let request = config.session.request(prepared, interceptor: policy.adapter)
            .redirect(using: OriginRedirect(upstream: config.session.redirectHandler))
            .validate()
        if !config.session.startRequestsImmediately { request.resume() }
        return request
    }

    /// 发起单次流式请求，返回后可通过 dataStream() 消费数据。
    /// - Parameters:
    ///   - endpoint: 接口定义。默认 GET、HEAD、DELETE 参数放在 URL，其余方法写入 JSON 请求体。
    ///   - parameters: 未编码的参数字典。省略时不添加请求体。
    ///   - headers: 单次请求头。同名字段覆盖默认值，显式 Content-Type 优先于编码器。
    /// - Returns: 已启动的请求。参数编码失败通过结果对象报告。
    func streamRequest(_ endpoint: CryoEndpoint, parameters: [String: Any]? = nil,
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
        let request = config.session.streamRequest(prepared, interceptor: policy.adapter)
            .redirect(using: OriginRedirect(upstream: config.session.redirectHandler))
            .validate(statusCode: 200..<300)
        if !config.session.startRequestsImmediately { request.resume() }
        return CryoStreamResult(request: request, session: config.session, logging: config.logging.scoped(to: endpoint))
    }
}
