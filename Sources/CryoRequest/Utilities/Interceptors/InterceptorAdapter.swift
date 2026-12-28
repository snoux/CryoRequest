import Foundation
import Alamofire
import SwiftyJSON

// MARK: - 默认响应结构配置

/// 可继承的默认响应规则。基类不保存解析状态，各次调用只处理当前响应。
/// A subclassable, stateless response policy. Subclasses must synchronize mutable state.
///
/// - Important: 多个响应可能同时解析。优先用 CryoResponseConfiguration 配置闭包，子类需同步自己的可变状态。
open class CryoDefaultResponseConfiguration: CryoResponseConfigurable, @unchecked Sendable {
    /// 使用默认响应规则初始化。
    /// Creates a response policy with default behavior.
    public init() {}

    /// 判断响应是否成功
    /// Checks business success. Override to interpret service-specific codes.
    ///
    /// - Parameter json: 待处理的 JSON。 JSON value to inspect.
    /// - Returns: 是否业务成功。 True if business validation succeeds.
    open func isSuccess(json: JSON) -> Bool {
        true
    }

    /// 从 JSON 提取数据（可重写）
    /// Selects the bytes passed to business readers.
    ///
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 提取的数据或错误。 Extracted business bytes or a failure.
    open func extractData(from json: JSON, originalData: Data) -> Result<Data, Error> {
        .success(originalData)
    }

    /// 业务失败原因提取，可重写。
    /// Extracts a business failure message when available.
    ///
    /// - Note: 也用于非 2xx 的 JSON 错误正文。 This also applies to JSON error bodies outside the 2xx range.
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 业务错误提示，缺失时为 nil。 The business error message if available.
    open func extractFailureReason(from json: JSON, originalData: Data) -> String? {
        let commonKeys = ["message", "msg", "error", "reason", "detail"]
        for key in commonKeys {
            let value = json[key]
            if let text = value.string, !text.isEmpty {
                return text
            }
        }
        return nil
    }

    /// 业务错误码提取，默认读取 `code` 字段。
    /// Reads the business code from `code` by default.
    ///
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 业务错误码，无法提取时返回 `nil`。 The business code if available.
    open func extractBusinessCode(from json: JSON, originalData: Data) -> Int? {
        json["code"].int
    }
}

// MARK: - 便捷配置结构体

/// `CryoResponseConfiguration` 响应结构配置结构体，支持闭包式快速配置，无需创建类。
/// A response policy defined by independent validation and extraction closures.
///
/// 通过闭包方式自定义数据提取和成功判断逻辑，简化配置过程。
///
/// ### 使用示例
/// ```swift
/// let responseConfig = CryoResponseConfiguration(
///     extractData: { json, originalData in
///         JSON.extractDataFromJSON(json["result"], originalData: originalData)
///     },
///     isSuccess: { json in
///         json["status"] == "ok"
///     },
///     extractFailureReason: { json, _ in
///         json["message"].string
///     }
/// )
/// ```
public struct CryoResponseConfiguration: CryoResponseConfigurable, Sendable {
    private(set) var isRaw = false
    static var passthrough: Self {
        var value = Self()
        value.isRaw = true
        return value
    }

    /// 自定义数据提取闭包
    private let extractDataHandler: @Sendable (JSON, Data) -> Result<Data, Error>
    /// 自定义成功判断闭包
    private let isSuccessHandler: @Sendable (JSON) -> Bool
    /// 自定义业务失败原因提取闭包
    private let extractFailureReasonHandler: @Sendable (JSON, Data) -> String?
    /// 自定义业务错误码提取闭包
    private let extractBusinessCodeHandler: @Sendable (JSON, Data) -> Int?
    
    /// 配置可并发执行的后台响应规则。请在最终成功或失败回调中更新界面。
    /// Configures concurrent background response rules. Update UI in the final callbacks.
    ///
    /// - Parameters:
    ///   - extractData: 仅在 HTTP 和业务成功后选择业务数据。json 是完整 JSON，originalData 是同一响应的原始字节。 Selects the root before key-path lookup. Omit to preserve the full body.
    ///     输入 `{"code":200,"data":{"list":[]}}` 时，`Result { try json["data"].rawData() }` 成功输出
    ///     表示 `{"list":[]}` 的 Data。随后按 keyPath 选节点，最后才解码模型。
    ///     省略闭包等于返回 .success(originalData)，.failure(error) 会终止解析。完整响应方法不调用此闭包。
    ///   - isSuccess: 可选的自定义成功判断闭包，返回是否成功。如果为 nil 则使用默认逻辑。 Checks the business result after HTTP validation. Omit to accept it by default.
    ///   - extractFailureReason: 可选的业务错误信息提取闭包，也用于非 2xx 的 JSON 错误正文。 This also applies to JSON error bodies outside the 2xx range. Reads a failure message from the response.
    ///   - extractBusinessCode: 可选的业务错误码提取闭包，默认读取 `code` 字段。 Reads the business error code from the response.
    public init(
        extractData: (@Sendable (JSON, Data) -> Result<Data, Error>)? = nil,
        isSuccess: (@Sendable (JSON) -> Bool)? = nil,
        extractFailureReason: (@Sendable (JSON, Data) -> String?)? = nil,
        extractBusinessCode: (@Sendable (JSON, Data) -> Int?)? = nil
    ) {
        extractDataHandler = extractData ?? { _, original in .success(original) }
        isSuccessHandler = isSuccess ?? { _ in true }
        extractFailureReasonHandler = extractFailureReason ?? { json, _ in
            for key in ["message", "msg", "error", "reason", "detail"] {
                if let text = json[key].string, !text.isEmpty { return text }
            }
            return nil
        }
        extractBusinessCodeHandler = extractBusinessCode ?? { json, _ in json["code"].int }
    }

    /// 根据配置判断完整响应是否表示业务成功。
    /// Checks the entire response against the configured business rule.
    ///
    /// - Parameter json: 待处理的 JSON。 JSON value to inspect.
    /// - Returns: 是否通过业务校验。 True if business validation succeeds.
    public func isSuccess(json: JSON) -> Bool {
        isSuccessHandler(json)
    }
    
    /// 执行初始化时配置的业务提取闭包，未配置时返回完整响应字节。
    /// Runs the extractor or returns the original bytes if omitted.
    ///
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 业务数据或错误。 Extracted business bytes or a failure.
    public func extractData(from json: JSON, originalData: Data) -> Result<Data, Error> {
        extractDataHandler(json, originalData)
    }

    /// 从 JSON 提取业务失败原因。
    /// Extracts the business failure message from JSON.
    ///
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 业务错误提示，缺失时为 nil。 The business error message if available.
    public func extractFailureReason(from json: JSON, originalData: Data) -> String? {
        extractFailureReasonHandler(json, originalData)
    }

    /// 从响应中提取业务错误码。
    /// Extracts the business error code from the response.
    ///
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 业务错误码，缺失时为 nil。 The business code if available.
    public func extractBusinessCode(from json: JSON, originalData: Data) -> Int? {
        extractBusinessCodeHandler(json, originalData)
    }
}

// MARK: - 可继承、线程安全的默认实现

/// 默认 Token 管理器，线程安全，支持手动和自动刷新。
/// A thread-safe token manager with overridable refresh behavior. Subclasses must synchronize mutable state.
///
/// TokenStorageActor 串行管理凭证，账号版本由独立的锁保护。
/// - Important: 需要自定义刷新时可直接使用 CryoSession 的刷新闭包。子类新增的存储也需要并发保护。
open class CryoDefaultTokenManager: CryoTokenManaging, @unchecked Sendable {
    var flightScope: FlightScope { storage.flightScope }
    private let storage: TokenStorageActor

    /// 初始化，可指定初始 token
    /// Creates a manager with an optional initial token.
    ///
    /// - Parameter token: 初始 token。 Credential for the current login.
    public init(token: String? = nil) {
        self.storage = TokenStorageActor(token: token)
    }

    /// 获取当前 Token
    /// Returns the current token if present.
    ///
    /// - Returns: 当前 Token，若无则为 nil。 The current token or nil if absent.
    open func getToken() async -> String? {
        await storage.get()
    }

    /// 设置新的 Token
    /// Replaces the current token.
    ///
    /// - Parameter newToken: 新 Token。 Replacement credential.
    open func setToken(_ newToken: String) async {
        await storage.set(newToken)
    }

    /// 清除当前 Token。
    /// Removes the current token.
    open func clearToken() async {
        await storage.set(nil)
    }

    /// 刷新 Token（需子类实现）
    /// Override to refresh credentials. The default returns nil.
    ///
    /// - Returns: 新 Token，默认 nil。 The new token or nil if unavailable.
    open func refreshToken() async -> String? {
        nil
    }
}

// MARK: - 默认拦截器(允许继承)

/// 默认实现，支持 token 注入、业务异常处理、结构化错误输出，支持响应结构配置定制。
/// Adds credentials, validates responses and reports structured failures. Subclasses must synchronize mutable state.
///
/// 可用于自定义拦截链路、业务状态码识别、自动注入 token、错误封装等。
/// - Important: 基类的配置、会话和失败回调均为不可变的 Sendable 引用或值。
///   同一拦截器可能处理多个请求，子类应使用局部变量保存单次请求信息。
open class CryoDefaultInterceptor: CryoRequestIntercepting, CryoInterceptorConfigProvider, CryoFailureHandling, CryoAuthenticationSessionProviding, @unchecked Sendable {

    /// 响应结构配置
    /// The active response policy.
    public let responseConfig: CryoResponseConfigurable

    /// 当前拦截器使用的可选认证会话状态管理器。
    /// The optional authentication state manager for this interceptor.
    ///
    /// 配置后，框架会在请求首次适配时捕获会话 UUID revision，并保存到最终 ``CryoFailure``。
    public let authenticationSession: CryoAuthenticationSessionManaging?

    /// 便捷初始化时配置的全局失败处理闭包。
    let failureHandler: (@Sendable (CryoFailure, URLRequest?) -> Void)?

    /// 初始化，支持自定义响应结构
    /// Creates an interceptor with custom response rules.
    ///
    /// - Parameters:
    ///   - responseConfig: 指定响应结构配置。 Response validation and extraction policy.
    ///   - authenticationSession: 可选认证会话状态管理器。 Optional manager coordinating authentication state.
    ///   - handleFailure: 可选的当前拦截器全局失败处理闭包。 Receives structured failures from this interceptor.
    public nonisolated init(
        responseConfig: CryoResponseConfigurable,
        authenticationSession: CryoAuthenticationSessionManaging? = nil,
        handleFailure: (@Sendable (CryoFailure, URLRequest?) -> Void)? = nil
    ) {
        self.responseConfig = responseConfig
        self.authenticationSession = authenticationSession
        self.failureHandler = handleFailure
    }

    /// 使用默认响应结构且不配置认证状态管理器创建拦截器。
    /// Uses default response handling without an authentication state manager.
    public nonisolated convenience init() {
        self.init(responseConfig: CryoDefaultResponseConfiguration())
    }

    /// 便捷初始化方法，支持闭包式快速配置（推荐使用）。
    /// Configures an interceptor with response closures.
    ///
    /// - Parameters:
    ///   - extractData: 从完整 JSON 中提取最终业务数据的闭包。 Selects the root before key-path lookup. Omit to preserve the full body.
    ///   - isSuccess: 判断 HTTP 2xx 响应是否业务成功的闭包。 Checks the business result after HTTP validation. Omit to accept it by default.
    ///   - extractFailureReason: 从业务失败响应中提取错误文案的闭包。 Reads a failure message from the response.
    ///   - extractBusinessCode: 从业务失败响应中提取业务错误码的闭包。 Reads the business error code from the response.
    ///   - authenticationSession: 可选认证会话状态管理器。 Optional manager coordinating authentication state.
    ///   - handleFailure: 可选的当前拦截器全局失败处理闭包，执行时机早于当前请求的局部失败回调。 Receives structured failures from this interceptor.
    public nonisolated convenience init(
        extractData: (@Sendable (JSON, Data) -> Result<Data, Error>)? = nil,
        isSuccess: (@Sendable (JSON) -> Bool)? = nil,
        extractFailureReason: (@Sendable (JSON, Data) -> String?)? = nil,
        extractBusinessCode: (@Sendable (JSON, Data) -> Int?)? = nil,
        authenticationSession: CryoAuthenticationSessionManaging? = nil,
        handleFailure: (@Sendable (CryoFailure, URLRequest?) -> Void)? = nil
    ) {
        let config = CryoResponseConfiguration(
            extractData: extractData,
            isSuccess: isSuccess,
            extractFailureReason: extractFailureReason,
            extractBusinessCode: extractBusinessCode
        )
        self.init(
            responseConfig: config,
            authenticationSession: authenticationSession,
            handleFailure: handleFailure
        )
    }

    /// 请求拦截，自动注入 Bearer Token
    /// Adds an available bearer token to the outgoing request.
    ///
    /// - Parameters:
    ///   - urlRequest: 待适配的请求。 Outgoing request before adaptation.
    ///   - tokenManager: 凭证管理器。 Credential source used to access tokens.
    /// - Returns: 注入 token 后的新请求。 The request ready for transmission.
    open func interceptRequest(_ urlRequest: URLRequest, tokenManager: CryoTokenManaging) async -> URLRequest {
        guard let token = await tokenManager.getToken(), !token.isEmpty else {
            return urlRequest
        }
        var modifiedRequest = urlRequest
        let authValue = "Bearer \(token)"
        if var headers = modifiedRequest.allHTTPHeaderFields {
            headers["Authorization"] = authValue
            modifiedRequest.allHTTPHeaderFields = headers
        } else {
            modifiedRequest.setValue(authValue, forHTTPHeaderField: "Authorization")
        }
        return modifiedRequest
    }

    /// 响应拦截，只返回业务数据 data
    /// Validates the response and extracts business data.
    ///
    /// 处理顺序：
    /// 1) 已收到 HTTP 响应且为非 2xx 时，返回对应 HTTP 错误；
    /// 2) HTTP 2xx 或未收到 HTTP 响应时，再处理底层网络错误；
    /// 3) HTTP 2xx 后进入业务判断（`isSuccess`）；
    /// 4) 业务成功返回 `extractData`，业务失败返回 `extractFailureReason`。
    /// - Parameter response: 待校验的响应。 Response to validate.
    /// - Returns: 业务数据或错误。 Extracted business bytes or a failure.
    open func interceptResponse(_ response: AFDataResponse<Data?>) -> Result<Data, Error> {
        if let httpResponse = response.response,
           let httpError = handleHTTPStatusCode(
               httpResponse.statusCode,
               data: response.data,
               underlyingError: response.error
           ) {
            return .failure(httpError)
        }
        if let error = response.error {
            return .failure(handleAFError(error))
        }
        guard let httpResponse = response.response else {
            return .failure(makeError(domain: "NetworkError", code: -1, message: "无效的服务器响应"))
        }
        if (responseConfig as? CryoResponseConfiguration)?.isRaw == true { return .success(response.data ?? Data()) }
        guard let data = response.data else {
            return .failure(makeError(
                domain: "DataError",
                code: httpResponse.statusCode,
                message: "响应数据为空"
            ))
        }
        return processSpecificResponseData(data: data, response: httpResponse)
    }

    /// 响应拦截，返回完整响应体
    /// Validates the response and preserves the complete body.
    ///
    /// 网络层与 HTTP 层判断规则与 `interceptResponse` 一致。
    /// - Parameter response: 待校验的响应。 Response to validate.
    /// - Returns: 完整响应体或错误。 The entire response body or a failure.
    open func interceptResponseWithCompleteData(_ response: AFDataResponse<Data?>) -> Result<Data, Error> {
        if let httpResponse = response.response,
           let httpError = handleHTTPStatusCode(
               httpResponse.statusCode,
               data: response.data,
               underlyingError: response.error
           ) {
            return .failure(httpError)
        }
        if let error = response.error {
            return .failure(handleAFError(error))
        }
        guard let httpResponse = response.response else {
            return .failure(makeError(domain: "NetworkError", code: -1, message: "无效的服务器响应"))
        }
        if (responseConfig as? CryoResponseConfiguration)?.isRaw == true { return .success(response.data ?? Data()) }
        guard let data = response.data else {
            return .failure(makeError(
                domain: "DataError",
                code: httpResponse.statusCode,
                message: "响应数据为空"
            ))
        }
        return processCompleteResponseData(data: data, response: httpResponse)
    }

    /// 判断响应是否成功，可重写
    /// Override to customize business validation.
    ///
    /// - Note: 仅用于业务层判断，网络层与 HTTP 层由上游先行处理。 Transport and HTTP checks run first.
    /// - Parameter json: 待处理的 JSON。 JSON value to inspect.
    /// - Returns: 响应是否业务成功。 True if business validation succeeds.
    open func isResponseSuccess(json: JSON) -> Bool {
        responseConfig.isSuccess(json: json)
    }

    /// 从 JSON 中提取业务数据，可重写
    /// Override to select the business data in a successful response.
    ///
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - data: 响应数据。 Input bytes.
    /// - Returns: 提取的数据或错误。 Extracted business bytes or a failure.
    open func extractSuccessData(from json: JSON, data: Data) -> Result<Data, Error> {
        // 直接调用协议方法，支持所有实现 CryoResponseConfigurable 的类型
        // 如果用户重写了 extractData，会自动调用重写的方法
        return responseConfig.extractData(from: json, originalData: data)
    }

    /// 处理自定义业务错误，可重写
    /// Override to handle a custom business failure.
    ///
    /// - Note: 失败原因默认来自 `responseConfig.extractFailureReason`，获取不到时使用兜底文案。
    /// - Parameters:
    ///   - jsonData: 响应数据。 Response payload.
    ///   - httpResponse: HTTP 响应。 HTTP response metadata.
    ///   - isCompleteResponse: 是否保留完整响应。 Whether to preserve the entire body.
    /// - Returns: 错误结果。 A failure describing the business error.
    open func handleCustomError(
        jsonData: Data,
        httpResponse: HTTPURLResponse,
        isCompleteResponse: Bool
    ) -> Result<Data, Error> {
        processErrorResponseData(
            jsonData: jsonData,
            httpResponse: httpResponse,
            isCompleteResponse: isCompleteResponse
        )
    }

    /// 使用当前拦截器处理响应时的全局失败入口，默认不执行任何操作。
    /// Receives shared failures for this interceptor. The default does nothing.
    ///
    /// 业务解析系列的 HTTP、业务、网络和数据解析错误都会经过本方法。业务方可通过
    /// 继承 ``CryoDefaultInterceptor`` 并重写本方法，统一处理登录失效、公共提示、
    /// 错误日志或监控上报。执行后仍会继续调用当前请求的可选局部失败回调。
    ///
    /// - Important: 回调线程不固定，更新界面前请切换到 `MainActor`。 Switch to the main actor before updating UI.
    /// - Parameters:
    ///   - failure: 已标准化的统一失败信息。 The structured request failure.
    ///   - request: 发生失败的 URL 请求；无法获取时为 `nil`。 The failed request, when available.
    open func handleFailure(_ failure: CryoFailure, request: URLRequest?) {
        failureHandler?(failure, request)
    }

    /// 获取拦截器配置信息
    /// Returns the interceptor's configuration.
    ///
    /// - Returns: 配置信息字典。 A dictionary of interceptor settings.
    public func getInterceptorConfig() -> [String: Any] {
        [
            "interceptorType": String(describing: type(of: self))
        ]
    }

    // MARK: - 私有实现方法

    /// 完整响应场景处理
    /// - Returns: 处理结果
    private func processCompleteResponseData(
        data: Data,
        response: HTTPURLResponse
    ) -> Result<Data, Error> {
        let statusCode = response.statusCode
        if let httpError = handleHTTPStatusCode(statusCode) {
            return .failure(httpError)
        }
        do {
            let json = try JSON(data: data)
            if !isResponseSuccess(json: json) {
                return handleCustomError(
                    jsonData: data,
                    httpResponse: response,
                    isCompleteResponse: true
                )
            } else {
                return .success(data)
            }
        } catch {
            return .failure(handleJSONError(error, statusCode: statusCode, originalData: data))
        }
    }

    /// 指定业务数据响应处理
    /// - Returns: 处理结果
    private func processSpecificResponseData(
        data: Data,
        response: HTTPURLResponse
    ) -> Result<Data, Error> {
        let statusCode = response.statusCode
        if let httpError = handleHTTPStatusCode(statusCode) {
            return .failure(httpError)
        }
        do {
            let json = try JSON(data: data)
            if !isResponseSuccess(json: json) {
                return handleCustomError(
                    jsonData: data,
                    httpResponse: response,
                    isCompleteResponse: false
                )
            } else {
                return extractSuccessData(from: json, data: data)
            }
        } catch {
            return .failure(handleJSONError(error, statusCode: statusCode, originalData: data))
        }
    }

    /// 业务错误组装
    /// - Returns: 错误结果
    private func processErrorResponseData(
        jsonData: Data,
        httpResponse: HTTPURLResponse,
        isCompleteResponse: Bool
    ) -> Result<Data, Error> {
        let json = try? JSON(data: jsonData)
        let reason = json.flatMap {
            responseConfig.extractFailureReason(from: $0, originalData: jsonData)
        }
        let message: String
        if self is SessionInterceptor {
            let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
            message = trimmed.flatMap { $0.isEmpty ? nil : $0 } ?? "请求失败，请稍后重试"
        } else {
            message = reason ?? "拦截器未获取到失败原因"
        }
        let businessCode = json.flatMap {
            responseConfig.extractBusinessCode(from: $0, originalData: jsonData)
        }
        var userInfo: [String: Any] = [
            NSLocalizedDescriptionKey: message,
            "statusCode": httpResponse.statusCode,
            "interceptorConfig": getInterceptorConfig(),
            "originalData": jsonData
        ]
        if let businessCode = businessCode {
            userInfo["businessCode"] = businessCode
            userInfo["responseCode"] = businessCode
        }
        if isCompleteResponse {
            userInfo["responseData"] = jsonData
        }
        return .failure(NSError(
            domain: "BusinessError",
            code: businessCode ?? httpResponse.statusCode,
            userInfo: userInfo
        ))
    }

    // MARK: - Error Handling

    /// AFError 统一封装
    /// - Returns: NSError
    private func handleAFError(_ error: AFError) -> Error {
        var userInfo: [String: Any] = [
            "interceptorConfig": getInterceptorConfig()
        ]
        switch error {
        case .sessionTaskFailed(let underlyingError as URLError):
            return handleURLError(underlyingError)
        case .responseSerializationFailed:
            userInfo[NSLocalizedDescriptionKey] = "数据解析失败"
            userInfo[NSUnderlyingErrorKey] = error
            return NSError(domain: "SerializationError", code: -1002, userInfo: userInfo)
        case .responseValidationFailed:
            userInfo[NSLocalizedDescriptionKey] = "响应验证失败"
            userInfo[NSUnderlyingErrorKey] = error
            return NSError(domain: "ValidationError", code: -1003, userInfo: userInfo)
        case .requestAdaptationFailed(let error):
            userInfo[NSLocalizedDescriptionKey] = "请求适配失败"
            userInfo[NSUnderlyingErrorKey] = error
            return NSError(domain: "RequestError", code: -1005, userInfo: userInfo)
        case .explicitlyCancelled:
            userInfo[NSLocalizedDescriptionKey] = "请求已取消"
            return NSError(domain: "CancellationError", code: -1006, userInfo: userInfo)
        default:
            userInfo[NSLocalizedDescriptionKey] = error.localizedDescription
            userInfo[NSUnderlyingErrorKey] = error
            return NSError(domain: "NetworkError", code: -1000, userInfo: userInfo)
        }
    }

    /// URLError 单独处理
    /// - Returns: NSError
    private func handleURLError(_ error: URLError) -> Error {
        let (message, code): (String, Int) = {
            switch error.code {
            case .timedOut: return ("请求超时", -1007)
            case .notConnectedToInternet: return ("网络连接已断开", -1008)
            case .cannotConnectToHost: return ("无法连接到服务器", -1009)
            case .networkConnectionLost: return ("网络连接丢失", -1010)
            case .secureConnectionFailed: return ("安全连接失败", -1011)
            default: return (error.localizedDescription, error.errorCode)
            }
        }()
        let userInfo: [String: Any] = [
            NSLocalizedDescriptionKey: message,
            NSUnderlyingErrorKey: error,
            "interceptorConfig": getInterceptorConfig()
        ]
        return NSError(domain: "URLError", code: code, userInfo: userInfo)
    }

    /// HTTP 状态码错误处理。
    ///
    /// 非 2xx 时构造标准化错误，并返回给统一失败分发链路。
    /// - Parameters:
    ///   - statusCode: HTTP 状态码。
    ///   - data: 原始响应体。
    ///   - underlyingError: Alamofire 或 URLSession 产生的底层错误。
    /// - Returns: 非 2xx 时返回标准化错误，2xx 时返回 `nil`。
    /// 只提取错误字段，不对非成功 HTTP 响应执行成功判定或数据转换。
    func handleHTTPStatusCode(_ statusCode: Int, data: Data? = nil,
                                       underlyingError: Error? = nil) -> Error? {
        guard let base = makeHTTPError(statusCode, data: data, underlyingError: underlyingError)
        else { return nil }
        let error = base as NSError
        var info = error.userInfo
        if error.domain == "HTTPError" { info[NSLocalizedDescriptionKey] = "请求失败，请稍后重试" }
        guard let data, let json = try? JSON(data: data) else {
            return NSError(domain: error.domain, code: error.code, userInfo: info)
        }
        if let text = responseConfig.extractFailureReason(from: json, originalData: data)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            info[NSLocalizedDescriptionKey] = text
        }
        if let code = responseConfig.extractBusinessCode(from: json, originalData: data) {
            info["businessCode"] = code
        }
        return NSError(domain: error.domain, code: error.code, userInfo: info)
    }

    private func makeHTTPError(
        _ statusCode: Int,
        data: Data? = nil,
        underlyingError: Error? = nil
    ) -> Error? {
        guard statusCode < 200 || statusCode >= 300 else { return nil }
        let (message, domain): (String, String) = {
            switch statusCode {
            case 400: return ("请求参数错误", "ClientError")
            case 401: return ("身份验证失败", "AuthError")
            case 403: return ("访问被拒绝", "AuthError")
            case 404: return ("资源未找到", "ClientError")
            case 405: return ("方法不被允许", "ClientError")
            case 500..<600: return ("服务器错误", "ServerError")
            default: return ("未知HTTP错误", "HTTPError")
            }
        }()
        var userInfo: [String: Any] = [
            NSLocalizedDescriptionKey: message,
            "statusCode": statusCode,
            "responseCode": statusCode,
            "interceptorConfig": getInterceptorConfig()
        ]
        if let data = data {
            userInfo["originalData"] = data
            userInfo["responseData"] = data
        }
        if let underlyingError = underlyingError {
            userInfo[NSUnderlyingErrorKey] = underlyingError
        }
        return NSError(domain: domain, code: statusCode, userInfo: userInfo)
    }

    // MARK: - Utilities

    /// 构造 NSError
    /// - Returns: NSError
    private func makeError(
        domain: String,
        code: Int,
        message: String,
        underlyingError: Error? = nil
    ) -> NSError {
        var userInfo: [String: Any] = [
            NSLocalizedDescriptionKey: message,
            "interceptorConfig": getInterceptorConfig()
        ]
        if let underlyingError = underlyingError {
            userInfo[NSUnderlyingErrorKey] = underlyingError
        }
        if let afError = underlyingError as? AFError {
            userInfo["AFErrorDescription"] = afError.errorDescription
        }
        return NSError(domain: domain, code: code, userInfo: userInfo)
    }

    /// JSON 解析错误加强
    /// - Returns: NSError
    private func handleJSONError(_ error: Error, statusCode: Int, originalData: Data? = nil) -> Error {
        var userInfo: [String: Any] = [
            NSLocalizedDescriptionKey: "JSON解析失败: \(error.localizedDescription)",
            NSUnderlyingErrorKey: error,
            "interceptorConfig": getInterceptorConfig()
        ]
        if let originalData = originalData {
            userInfo["originalData"] = originalData
            if let dataString = String(data: originalData, encoding: .utf8) {
                userInfo["originalDataString"] = dataString
            }
        }
        return NSError(domain: "DataError", code: statusCode, userInfo: userInfo)
    }
}

// MARK: - Alamofire 适配器实现

/// InterceptorAdapter
///
/// Alamofire RequestInterceptor 适配器，自动注入 token 并处理 401 自动刷新。
actor InterceptorAdapter: RequestInterceptor {
    private let interceptor: CryoRequestIntercepting?
    private let tokenManager: CryoTokenManaging
    private let authenticationSession: CryoAuthenticationSessionManaging?
    private let authenticationContext: RequestAuthenticationContext?
    private let additionalAdapter: CryoRequestAdapter?
    private let expectedOrigin: HTTPOrigin?
    private let isRefreshRequest = TokenRefreshCoordinator.isRefreshing

    /// 初始化适配器
    /// - Parameters:
    ///   - interceptor: 拦截器
    ///   - tokenManager: tokenManager
    ///   - authenticationSession: 可选认证会话状态管理器。
    ///   - authenticationContext: 用于保存请求首次适配时会话 revision 的上下文。
    ///   - expectedOrigin: 限定适配后的目标源，拒绝编码器或适配器意外改写至其他服务。
    init(
        interceptor: CryoRequestIntercepting? = nil,
        tokenManager: CryoTokenManaging? = nil,
        authenticationSession: CryoAuthenticationSessionManaging? = nil,
        authenticationContext: RequestAuthenticationContext? = nil,
        expectedOrigin: HTTPOrigin? = nil,
        additionalAdapter: CryoRequestAdapter? = nil,
        accountScope: FlightScope? = nil,
        generation: UUID? = nil,
        multipartType: String? = nil
    ) {
        self.additionalAdapter = additionalAdapter
        self.accountScope = accountScope
        self.generation = generation
        self.multipartType = multipartType
        self.expectedOrigin = expectedOrigin
        self.interceptor = interceptor
        self.tokenManager = tokenManager ?? CryoDefaultTokenManager()
        self.authenticationSession = authenticationSession
        self.authenticationContext = authenticationContext ?? (authenticationSession == nil ? nil : RequestAuthenticationContext())
    }

    /// 绑定请求创建时的账号，禁止旧任务借用新凭证。
    private let accountScope: FlightScope?
    private let generation: UUID?
    /// 仅普通请求提前执行适配。Alamofire 首次适配直接消费它，重试从原始请求重新生成。
    private var firstAttempt: URLRequest?

    /// 预处理不得破坏已编码表单的边界。
    private let multipartType: String?

    /// 完成首次预处理并保存实际待发送的内容。只在交给 Alamofire 前调用。
    func prepare(_ original: URLRequest) async throws -> URLRequest {
        let request = try await adapted(original)
        firstAttempt = request
        return request
    }

    /// 在首次准备和刷新后的每次重试重新获取凭证与签名。
    private func adapted(_ original: URLRequest) async throws -> URLRequest {
        try checkAccount()
        if let authenticationSession, let authenticationContext {
            let snapshot = await authenticationSession.snapshot()
            authenticationContext.captureIfNeeded(snapshot.revision)
            guard snapshot.revision == authenticationContext.revision else { throw URLError(.cancelled) }
        }
        var request = await interceptor?.interceptRequest(original, tokenManager: tokenManager) ?? original
        try checkAccount()
        if let additionalAdapter { request = try await additionalAdapter.adapt(request) }
        if let authenticationSession, let revision = authenticationContext?.revision {
            let current = await authenticationSession.snapshot()
            guard current.revision == revision, current.state != .loggingOut else { throw URLError(.cancelled) }
        }
        try checkAccount()
        if let expectedOrigin, HTTPOrigin(request.url) != expectedOrigin { throw URLError(.badURL) }
        if let multipartType, request.value(forHTTPHeaderField: "Content-Type") != multipartType {
            throw CryoTransferError.invalidConfiguration
        }
        return request
    }

    /// 取消准备或切换账号时禁止发送。
    private func checkAccount() throws {
        try Task.checkCancellation()
        guard accountScope?.id == generation else { throw URLError(.cancelled) }
    }

    /// 同一次尝试只适配一次，不复用上次重试的请求头。
    private func nextAttempt(_ original: URLRequest) async throws -> URLRequest {
        guard let first = firstAttempt else { return try await adapted(original) }
        firstAttempt = nil
        try checkAccount()
        return first
    }

    nonisolated func adapt(_ urlRequest: URLRequest, for session: Session,
                           completion: @escaping @Sendable (Result<URLRequest, Error>) -> Void) {
        Task {
            do { completion(.success(try await nextAttempt(urlRequest))) }
            catch { completion(.failure(error)) }
        }
    }

    nonisolated func retry(_ request: Request, for session: Session, dueTo error: Error,
                           completion: @escaping @Sendable (RetryResult) -> Void) {
        guard !isRefreshRequest, !request.isCancelled,
              let status = (error as? AFError)?.responseCode, !(200..<300).contains(status),
              status == 401 || interceptor is SessionInterceptor else {
            completion(.doNotRetry)
            return
        }
        Task {
            let authorization = request.request?.value(forHTTPHeaderField: "Authorization")
            let revision = authenticationContext?.revision
            var refreshed = false
            if status == 401, request.retryCount == 0 {
                refreshed = await TokenRefreshCoordinator.shared.refresh(
                    tokenManager, authorization: authorization, session: authenticationSession, revision: revision)
            }
            if refreshed { authenticationContext?.markRefreshed() }
            if !refreshed, !request.isCancelled,
               let bound = interceptor as? SessionInterceptor {
                var body = (request as? DataRequest)?.data
                if let file = (request as? DownloadRequest)?.fileURL,
                   let handle = try? FileHandle(forReadingFrom: file) {
                    defer { try? handle.close() }
                    body = try? handle.read(upToCount: 65536)
                }
                if let failure = bound.httpFailure(status: status, data: body, revision: revision, error: error) {
                    let consumed = await bound.expire(failure, authorization: authorization)
                    authenticationContext?.record(failure, consumed: consumed)
                }
            }
            completion(refreshed && !request.isCancelled ? .retry : .doNotRetry)
        }
    }
}
