import Foundation

/// CryoRequest 统一失败信息。
/// Structured failure information for a request.
///
/// 该类型统一表示 HTTP、业务、网络、数据解析和取消等失败场景。
/// 全局 ``CryoFailureHandling/handleFailure(_:request:)`` 与当前请求的局部失败
/// 回调使用同一个 `CryoFailure` 实例。
/// HTTP, business, network, decoding and cancellation errors share one representation for global and local handlers.
public struct CryoFailure: LocalizedError, Sendable {

    /// 统一失败类别。
    /// Classifies the cause of a failure.
    public enum Kind: String, Sendable {
        /// 登录或会话已失效，通常需要刷新凭证或重新登录。
        /// Credentials expired and may require refresh or a new login.
        case authenticationExpired

        /// HTTP 状态码为非 2xx。
        /// The HTTP status falls outside the 2xx range.
        case http

        /// HTTP 响应成功，但业务成功条件未通过。
        /// The HTTP request succeeded but business validation failed.
        case business

        /// 超时、断网、DNS、TLS 或连接中断等网络层错误。
        /// A transport error such as a timeout, DNS failure or connection loss.
        case network

        /// JSON、`Decodable` 或其他响应数据转换失败。
        /// JSON parsing, decoding or conversion failed.
        case decoding

        /// 请求被主动取消。
        /// The request was explicitly cancelled.
        case cancelled

        /// 相同请求正在执行，本次请求被 .reject 拒绝，未发往服务器。
        /// A matching request was in flight. The rejected call never reached the server.
        case duplicate

        /// 调用 业务解析系列 API 时未配置响应拦截器。
        /// A business reader requires a response interceptor that was not configured.
        case interceptorMissing

        /// 无法归类到其他已知类别的错误。
        /// No more specific category applies.
        case unknown
    }

    /// 失败类别。
    /// The failure category.
    public let kind: Kind

    /// 可用于日志或用户提示的错误文案。
    /// A message for logs or presentation.
    public let message: String

    /// HTTP 状态码；未收到 HTTP 响应时为 `nil`。
    /// HTTP status, or nil if no HTTP response arrived.
    public let statusCode: Int?

    /// 服务端业务错误码；未配置或未提取到时为 `nil`。
    /// The server business code, if extracted.
    public let businessCode: Int?

    /// 请求首次发送时捕获的认证会话 UUID revision。
    /// The session revision captured at the first send.
    ///
    /// 可与认证状态管理器的当前 revision 比较，以忽略旧会话延迟返回的失败响应。
    /// Check the current revision to ignore late failures from earlier sessions.
    public let authenticationRevision: UUID?

    /// 服务端返回的原始响应体；无响应数据时为 `nil`。
    /// The original response body, if available.
    public let responseData: Data?

    /// Alamofire、URLSession 或解析器产生的底层错误。
    /// The originating transport or parser error.
    public let underlyingError: Error?

    /// `LocalizedError` 使用的错误描述。
    /// The description used by LocalizedError.
    public var errorDescription: String? { message }

    /// 创建统一失败信息。
    /// Builds a structured failure with optional response and session context.
    ///
    /// - Parameters:
    ///   - kind: 失败类别。 Failure category.
    ///   - message: 错误文案。 Error message for display or logging.
    ///   - statusCode: HTTP 状态码。 HTTP response status if available.
    ///   - businessCode: 服务端业务错误码。 Business error code from the server.
    ///   - authenticationRevision: 请求首次发送时捕获的认证会话 UUID revision。 Login revision captured by the request.
    ///   - responseData: 原始响应体。 Original response bytes if available.
    ///   - underlyingError: 底层错误。 Original transport or decoding error.
    public init(
        kind: Kind,
        message: String,
        statusCode: Int? = nil,
        businessCode: Int? = nil,
        authenticationRevision: UUID? = nil,
        responseData: Data? = nil,
        underlyingError: Error? = nil
    ) {
        self.kind = kind
        self.message = message
        self.statusCode = statusCode
        self.businessCode = businessCode
        self.authenticationRevision = authenticationRevision
        self.responseData = responseData
        self.underlyingError = underlyingError
    }
}

extension CryoFailure {
    /// 将底层错误封装为统一失败信息。
    /// Wrap an underlying error with the HTTP response, body and original authentication revision.
    /// - Parameters:
    ///   - error: 需要封装的原始错误。 The original error to wrap.
    ///   - response: 当前 HTTP 响应。 The current HTTP response.
    ///   - responseData: 当前原始响应体。 The original response bytes.
    ///   - authenticationRevision: 请求首次发送时捕获的认证会话 UUID revision。
    ///   - preferredKind: 上层已确定的错误类别。 The error category already determined by the caller.
    /// - Returns: 标准化后的 `CryoFailure`。 The normalized CryoFailure.
    static func wrapping(
        _ error: Error,
        response: HTTPURLResponse?,
        responseData: Data?,
        authenticationRevision: UUID? = nil,
        preferredKind: Kind? = nil
    ) -> CryoFailure {
        if let failure = error as? CryoFailure {
            return failure.attachingAuthenticationRevision(authenticationRevision)
        }

        let nsError = error as NSError
        let statusCode = nsError.userInfo["statusCode"] as? Int ?? response?.statusCode
        let businessCode = nsError.userInfo["businessCode"] as? Int
        let storedData = nsError.userInfo["responseData"] as? Data
            ?? nsError.userInfo["originalData"] as? Data
            ?? responseData
        let kind = preferredKind ?? inferKind(
            nsError: nsError,
            statusCode: statusCode,
            businessCode: businessCode
        )

        return CryoFailure(
            kind: kind,
            message: error.localizedDescription,
            statusCode: statusCode,
            businessCode: businessCode,
            authenticationRevision: authenticationRevision,
            responseData: storedData,
            underlyingError: error
        )
    }

    /// 返回附加认证会话 revision 后的失败副本。
    /// Return a copy carrying the revision captured when the request was sent.
    /// - Parameter revision: 请求首次发送时捕获的认证会话 UUID revision。
    /// - Returns: 包含指定 revision 的新失败实例。 A copy with the supplied session revision.
    func attachingAuthenticationRevision(_ revision: UUID?) -> CryoFailure {
        guard authenticationRevision == nil, let revision else { return self }
        return CryoFailure(
            kind: kind,
            message: message,
            statusCode: statusCode,
            businessCode: businessCode,
            authenticationRevision: revision,
            responseData: responseData,
            underlyingError: underlyingError
        )
    }

    /// 从 `NSError` 字段推断统一失败类别。
    /// Infer the failure category from NSError fields.
    private static func inferKind(
        nsError: NSError,
        statusCode: Int?,
        businessCode: Int?
    ) -> Kind {
        if statusCode == 401 {
            return .authenticationExpired
        }
        if let statusCode, !(200..<300).contains(statusCode) {
            return .http
        }
        if businessCode != nil || nsError.domain == "BusinessError" {
            return .business
        }
        switch nsError.domain {
        case "URLError", "NetworkError", NSURLErrorDomain:
            return .network
        case "DataError", "SerializationError":
            return .decoding
        case "CancellationError":
            return .cancelled
        default:
            return .unknown
        }
    }
}
