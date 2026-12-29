import Alamofire
import Foundation

/// 源由协议、主机和有效端口共同确定。无可信基础地址时拒绝继承凭证。
/// Match scheme, host and effective port before inheriting credentials.
struct HTTPOrigin: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ url: URL?) {
        guard let url, let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        self.scheme = scheme
        self.host = host
        port = url.port ?? (scheme == "https" ? 443 : 80)
    }

    static func matches(_ base: String, _ target: String) -> Bool {
        guard let origin = HTTPOrigin(URL(string: base)) else { return false }
        return origin == HTTPOrigin(URL(string: target))
    }
}

/// 跨源不跟随，防止 307/308 重放凭证或请求体。同源仍尊重 Session 自定义重定向策略。
/// Reject cross-origin redirects to prevent replay of credentials or bodies. Respect same-origin session rules.
struct OriginRedirect: RedirectHandler {
    let upstream: RedirectHandler?

    func task(_ task: URLSessionTask, willBeRedirectedTo request: URLRequest, for response: HTTPURLResponse,
              completion: @escaping (URLRequest?) -> Void) {
        guard let origin = HTTPOrigin(response.url), origin == HTTPOrigin(request.url) else {
            completion(nil)
            return
        }
        guard let upstream else { completion(request); return }
        upstream.task(task, willBeRedirectedTo: request, for: response) { result in
            completion(HTTPOrigin(result?.url) == origin ? result : nil)
        }
    }
}

/// 请求适配和响应解析分开选择。匿名请求不会安装登录会话的重试器。
/// Resolve origin, credentials, adaptation and response rules per call. Anonymous requests omit login retries.
/// 固定一次调用使用的源、凭证、失败处理和预处理规则。
struct RequestPolicy: Sendable {
    /// 静默读取不登记通知，其他读取按处理器实例区分。
    /// Skip silent readers and identify other readers by handler instance.
    let handlerID: UUID?
    /// 创建时的账号边界，供异步准备和排队任务复核。
    /// Capture the account boundary for later preparation and queue checks.
    let scope: FlightScope?
    /// 同一账号刷新不会改变此标识。
    /// Refreshing the current account preserves this ID.
    let generation: UUID?
    /// 合并同源默认头与单次覆盖后的集合。
    /// Same-origin defaults merged with per-call overrides.
    let headers: HTTPHeaders
    /// 仅当前读取者使用的响应规则和通知策略。
    /// Response and notification rules for this reader.
    let response: CryoRequestIntercepting
    /// 预处理和重试均不可变更目标源。
    /// Keep the original origin through adaptation and retries.
    private let target: HTTPOrigin?
    /// 用选中的登录会话校验重试前后的账号版本。
    /// Check the selected session revision across retries.
    private let authenticationSession: CryoAuthenticationSessionManaging?
    /// 认证请求用于绑定初始登录版本和刷新决定。
    /// Bind authenticated requests to their initial revision and refresh decision.
    let context: RequestAuthenticationContext?
    /// 综合目标源与端点覆盖后是否允许携带凭证。
    /// Whether the destination and endpoint policy permit credentials.
    let sendsToken: Bool
    /// 关闭认证时使用隔离的空凭证存储。
    /// Use an isolated empty store for anonymous requests.
    let tokens: CryoTokenManaging
    /// 单次覆盖优先，仅同源继承全局预处理器。
    /// Per-call overrides take priority. Only same-origin calls inherit the client adapter.
    let extra: CryoRequestAdapter?

    /// 在创建时解析客户端和端点配置，供普通请求及文件任务共用。
    /// Resolve client and endpoint settings once for requests and file transfers.
    init(_ model: CryoEndpoint, config: CryoRequestConfiguration, headers explicit: [HTTPHeader]) {
        let url = model.fullURL(with: config.baseURL)
        let same = HTTPOrigin.matches(config.baseURL, url)
        target = HTTPOrigin(URL(string: url))
        let independent = model.credentials
        let trusted = same || (!model.useBaseURL && independent != nil
            && independent !== config.authSession && independent !== (config.tokenManager as? CryoSession))
        let authenticated = trusted && target != nil && (model.shouldSendToken ?? config.sendToken)
        sendsToken = authenticated
        let selectedSession = independent ?? config.authSession
        tokens = authenticated ? (selectedSession ?? config.tokenManager) : CryoDefaultTokenManager()
        let additional = model.extraAdapter ?? (same ? config.requestAdapter : nil)
        extra = additional is CryoDisabledAdapter ? nil : additional
        var headers = HTTPHeaders()
        if same {
            for header in config.defaultHeaders { headers.update(header) }
        }
        if !authenticated || selectedSession != nil { headers.remove(name: "Authorization") }
        for header in explicit { headers.update(header) }
        self.headers = headers

        let handler = model.failures.inherits || model.failures.silent ? config.failureHandler : model.failures
        let quiet = model.failures.silent || handler.silent
        handlerID = quiet ? nil : handler.identity
        scope = selectedSession?.flightScope ?? (config.tokenManager as? CryoSession)?.flightScope
            ?? (type(of: config.tokenManager) == CryoDefaultTokenManager.self
                ? (config.tokenManager as? CryoDefaultTokenManager)?.flightScope : nil)
        generation = scope?.id
        let rules = model.rules ?? config.responseConfig
        let bound: CryoDefaultInterceptor
        if authenticated, let selectedSession {
            bound = SessionInterceptor(session: selectedSession, responseConfig: rules,
                                       businessCodes: handler.codes, statusCodes: handler.statuses,
                                       onExpired: quiet ? nil : handler.expired,
                                       handleFailure: quiet ? nil : handler.ordinary)
        } else {
            bound = CryoDefaultInterceptor(responseConfig: rules, handleFailure: quiet ? nil : handler.ordinary)
        }
        response = bound
        authenticationSession = bound.authenticationSession
        context = authenticationSession == nil ? nil : RequestAuthenticationContext()
    }

    /// 每次传输使用一个适配器，首次准备和后续重试共享其隔离状态。
    /// Use one isolated adapter per transfer across preparation and retries.
    func makeAdapter(multipartType: String? = nil) -> InterceptorAdapter {
        InterceptorAdapter(interceptor: response, tokenManager: tokens,
                           authenticationSession: authenticationSession,
                           authenticationContext: context, expectedOrigin: target, additionalAdapter: extra,
                           accountScope: sendsToken ? scope : nil, generation: sendsToken ? generation : nil,
                           multipartType: multipartType)
    }
}
