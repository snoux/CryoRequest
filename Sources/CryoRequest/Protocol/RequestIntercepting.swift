import Foundation
import Alamofire

// MARK: - 拦截器协议 / Interceptor protocols

/// `CryoRequestIntercepting` 请求/响应拦截器协议，支持请求前后处理。
/// Intercepts outgoing requests and validates incoming responses.
///
/// 可自定义实现用于自动注入 Token、处理业务错误、结构转换等。
/// Customize token injection, business error handling or data extraction.
///
/// - Note:
///   - 上传或下载管理器可直接接收本协议的实现。普通请求使用 CryoRequestConfiguration 的独立模块。 Transfer managers can use this protocol directly. Ordinary requests use the modules in CryoRequestConfiguration.
///   - 建议在 `interceptResponse` 中保持“有 HTTP 响应时先判断非 2xx，否则再处理网络错误”的顺序。 In interceptResponse, check a non-2xx HTTP status before handling transport errors.
///
/// ### 使用示例 / Example
/// ```swift
/// class MyInterceptor: CryoRequestIntercepting {
///     func interceptRequest(_ urlRequest: URLRequest, tokenManager: CryoTokenManaging) async -> URLRequest { ... }
///     func interceptResponse(_ response: AFDataResponse<Data?>) -> Result<Data, Error> { ... }
///     func interceptResponseWithCompleteData(_ response: AFDataResponse<Data?>) -> Result<Data, Error> { ... }
/// }
/// ```
public protocol CryoRequestIntercepting: Sendable {
    /// 请求拦截（如注入 token）
    /// Prepares the outgoing request, for example by adding credentials.
    ///
    /// - Parameters:
    ///   - urlRequest: 待适配的请求。 Outgoing request before adaptation.
    ///   - tokenManager: 凭证管理器。 Credential source used to access tokens.
    /// - Returns: 发送前的请求。 The request ready for transmission.
    func interceptRequest(_ urlRequest: URLRequest, tokenManager: CryoTokenManaging) async -> URLRequest
    /// 响应拦截（只返回业务数据）
    /// Validates the response and returns extracted business data.
    ///
    /// - Parameter response: 待校验的响应。 Response to validate.
    /// - Returns: 业务数据或错误。 Extracted business bytes or a failure.
    func interceptResponse(_ response: AFDataResponse<Data?>) -> Result<Data, Error>
    /// 响应拦截（返回完整响应数据）
    /// Validates the response and preserves the entire body.
    ///
    /// - Parameter response: 待校验的响应。 Response to validate.
    /// - Returns: 完整响应或错误。 The entire response body or a failure.
    func interceptResponseWithCompleteData(_ response: AFDataResponse<Data?>) -> Result<Data, Error>
}

/// 拦截器配置查询协议，便于调试和业务错误处理。
/// Exposes interceptor settings for diagnostics and business error handling.
public protocol CryoInterceptorConfigProvider {
    /// 获取拦截器配置信息
    /// Returns the interceptor settings.
    ///
    /// - Returns: 拦截器配置。 A dictionary of interceptor settings.
    func getInterceptorConfig() -> [String: Any]
}

// MARK: - 统一失败处理 / Shared failure handling

/// 拦截器的全局失败处理协议。
/// Handles failures shared by requests using an interceptor.
///
/// 使用该拦截器的业务解析请求发生最终失败时，CryoRequest 会先调用
/// `handleFailure`，然后再调用当前请求的可选局部失败回调。因此，即使调用方
/// 未传入局部失败回调，全局处理仍会执行。已通过 `onSessionExpired` 通知的失效只保留局部失败。
/// The global handler runs before any local callback, even when the local callback is absent. Expiry already reported through `onSessionExpired` goes only to the local callback.
public protocol CryoFailureHandling: Sendable {
    /// 处理使用当前拦截器的请求失败。
    /// Handles a failure from a request using this interceptor.
    ///
    /// - Parameters:
    ///   - failure: 已标准化的统一失败信息。 The structured request failure.
    ///   - request: 发生失败的 URL 请求；无法获取时为 `nil`。 The failed request, when available.
    func handleFailure(_ failure: CryoFailure, request: URLRequest?)
}
