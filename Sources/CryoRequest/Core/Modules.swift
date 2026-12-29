import Foundation
import SwiftyJSON

/// 请求预处理器。适合每次发送前动态添加时间戳或按实际请求内容计算签名。
/// Prepares a request before sending, for example by adding a timestamp or signature.
///
/// SDK 先编码参数并按配置添加 Token，再调用 adapt。重试时会重新执行。
/// 固定的公共请求头直接配置 defaultHeaders 即可。
/// Adaptation runs after encoding and token injection on each attempt. Put fixed headers in `defaultHeaders`.
public protocol CryoRequestAdapter: Sendable {
    /// 发送前检查或修改请求。返回原请求即可直接放行，不得更换协议、主机或端口。
    /// Returns the original or modified request. Changing the scheme, host or port is forbidden.
    ///
    /// - Parameter request: 已编码的请求。关闭自动鉴权时仍会调用。 Request to prepare before sending.
    /// - Returns: 最终要发送的请求。 The request ready for transmission.
    /// - Throws: 抛错会阻止发送。 An adaptation error prevents transmission.
    func adapt(_ request: URLRequest) async throws -> URLRequest
}

/// 不修改请求的适配器。用 .disabled 覆盖全局适配器。
/// Overrides client adaptation with a pass-through adapter.
public struct CryoDisabledAdapter: CryoRequestAdapter {
    /// 原样返回传入请求。
    /// Returns the input request unchanged.
    ///
    /// - Parameter request: 待处理的请求。 Request to prepare before sending.
    /// - Returns: 发送前的请求。 The request ready for transmission.
    /// - Throws: 此实现不会抛错。 This implementation never throws.
    public func adapt(_ request: URLRequest) async throws -> URLRequest { request }
}

public extension CryoRequestAdapter where Self == CryoDisabledAdapter {
    /// 跳过额外适配，保留凭证管理。
    /// Skips extra adaptation while keeping credential management active.
    static var disabled: Self { Self() }
}

/// 选择普通失败与登录失效的分发方式。局部回调和异步抛错始终保留。
/// Routes failures and session expiration without suppressing local callbacks or thrown errors.
public struct CryoFailureHandler: Sendable {
    /// 接口未设置错误处理器时沿用全局配置。
    /// Uses the client failure policy when the endpoint omits its own.
    public static let inherited = Self(inherit: true)
    private(set) var inherits = false
    private init(inherit: Bool) { self.init(); inherits = inherit }
    /// 处理器随配置复制时保留身份，用于同一传输内的公共错误去重。
    /// Copies retain the handler identity so a shared transfer can suppress duplicate notices.
    let identity = UUID()
    let statuses: Set<Int>
    let codes: Set<Int>
    let expired: (@MainActor @Sendable (CryoFailure) -> Void)?
    let ordinary: (@Sendable (CryoFailure, URLRequest?) -> Void)?
    private(set) var silent = false

    /// 设置当前客户端或接口的错误处理策略。
    /// Defines how a client or endpoint handles failures.
    ///
    /// - Parameters:
    ///   - expiredHTTPStatusCodes: 可使本次使用的会话失效的 HTTP 状态，默认仅 401。 HTTP statuses that indicate session expiration.
    ///   - expiredBusinessCodes: 额外失效业务码。默认空集合。 Business codes that indicate session expiration.
    ///   - onSessionExpired: 当前凭证确认失效且清理成功后在主执行器通知一次。 Main-actor handler for the expired session.
    ///   - onFailure: 普通失败回调。未提供专属回调时也接收会话失效，线程不固定。 Shared failure handler. Switch to the main actor before updating UI.
    public init(expiredHTTPStatusCodes: Set<Int> = [401], expiredBusinessCodes: Set<Int> = [],
                onSessionExpired: (@MainActor @Sendable (CryoFailure) -> Void)? = nil,
                onFailure: (@Sendable (CryoFailure) -> Void)? = nil) {
        statuses = expiredHTTPStatusCodes
        codes = expiredBusinessCodes
        expired = onSessionExpired
        if let onFailure { ordinary = { failure, _ in onFailure(failure) } } else { ordinary = nil }
    }

    /// 关闭两种全局通知，沿用已有失效规则及会话维护。
    /// Suppresses shared notifications while retaining expiration checks and session cleanup.
    public static var silent: Self {
        var handler = Self()
        handler.silent = true
        return handler
    }
}

public extension CryoResponseConfigurable where Self == CryoResponseConfiguration {
    /// 直接解析整个响应，不检查业务码。data() 可取二进制，json() 仍要求合法 JSON。
    /// Uses the entire body without business checks. JSON readers still require valid JSON.
    static var raw: Self { Self.passthrough }

    /// 按顶层字段描述业务包装。例：{"code":200,"data":{"list":[]}} 的业务根为 {"list":[]}。
    /// Checks a top-level business code and extracts the configured message and data fields.
    ///
    /// - Parameters:
    ///   - codeKey: 整数业务码或整数字符串的字段名，缺失或格式不符判为业务失败。 Top-level integer or integer string. A missing or invalid code fails validation.
    ///   - successCodes: 服务端约定的成功码，必须显式指定。 Business codes accepted as successful.
    ///   - messageKey: 业务失败时读取的提示字段。 Top-level error message field.
    ///   - dataKey: 业务根字段名。缺失时报错，null 保留为 JSON null。传空字符串保留整包。 Top-level data field. A missing field fails extraction, null is preserved and an empty key keeps the entire response.
    /// - Returns: 可直接赋给客户端或接口的响应规则。 A response policy for a client or endpoint.
    static func standard(codeKey: String = "code", successCodes: Set<Int>,
                         messageKey: String = "message", dataKey: String = "data") -> Self {
        let code: @Sendable (JSON) -> Int? = { json in
            let value = json[codeKey]
            if let text = value.string { return Int(text) }
            guard value.type == .number, let number = value.number else { return nil }
            return Int(number.stringValue)
        }
        return Self(extractData: { json, original in
            if dataKey.isEmpty { return .success(original) }
            guard let value = json.dictionary?[dataKey] else {
                return .failure(NSError(domain: "DataError", code: -1,
                                         userInfo: [NSLocalizedDescriptionKey: "响应缺少字段 \(dataKey)"]))
            }
            return Result { try JSONSerialization.data(withJSONObject: value.object, options: .fragmentsAllowed) }
        }, isSuccess: { code($0).map(successCodes.contains) ?? false },
           extractFailureReason: { json, _ in json[messageKey].string },
           extractBusinessCode: { json, _ in code(json) })
    }
}

/// 接口默认占位配置。省略参数时自动采用客户端设置。
/// A placeholder for omitted endpoint settings that inherit client defaults.
public struct CryoInheritedConfiguration: CryoRequestAdapter, CryoResponseConfigurable {
    /// 表示继承客户端配置，通常直接省略参数。
    /// Inherits client settings. Usually omitted at the call site.
    public static let shared = Self()
    /// 占位配置自身不修改请求。
    /// Passes the request through unchanged.
    ///
    /// - Parameter request: 待处理的请求。 Request to prepare before sending.
    /// - Returns: 发送前的请求。 The request ready for transmission.
    /// - Throws: 此实现不会抛错。 This implementation never throws.
    public func adapt(_ request: URLRequest) async throws -> URLRequest { request }
}
