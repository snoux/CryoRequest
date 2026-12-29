import Foundation
import SwiftyJSON
import Alamofire

// MARK: - CryoResult 核心功能 / Core result handling

/// `CryoResult` 封装了 Alamofire 的数据请求处理功能，支持同步与异步响应回调、模型解码、拦截器集成等能力。
/// A reusable request result with callback and async readers.
///
/// 后台独立解析每次读取，模型和自定义转换结果须遵循 Sendable。
/// 成功、失败和进度回调在主执行器上执行。异步读取将新解析的 JSON 所有权交给调用方。
/// Each read parses independently in the background. Models and transformed values must be Sendable. Callbacks run on the main actor. The caller owns each JSON value returned by an async read.
///
/// ### 使用示例 / Example
/// ```swift
/// cryoRequest.request(model)
///     .rawJSON { json in ... }
///     .rawModel(User.self) { user in ... }
///     .model(User.self) { user in ... }
/// ```
public struct CryoResult: Sendable {
    /// 当前调用的异步准备和取消状态。
    /// Preparation and cancellation state for this call.
    let handle: RequestHandle
    /// 同一结果的并发读取者共享取消计数。
    /// Share cancellation accounting across concurrent readers.
    let consumers = RequestConsumers()
    /// 保持自定义 Session 存活到结果交付。
    /// Keep the custom session alive through delivery.
    private let session: Session
    /// 端点已覆盖的日志配置。
    /// Logging policy after applying endpoint overrides.
    private let logging: CryoLogConfiguration
    /// 包含异步准备耗时的起点。
    /// Start time including asynchronous preparation.
    private let started = ProcessInfo.processInfo.systemUptime
    /// 当前读取采用的响应规则。
    /// Response policy for this reader.
    let interceptor: CryoRequestIntercepting?
    /// 当前调用的处理器标识，静默时为空。
    /// Handler identity for this call, or nil for silent requests.
    private let handlerID: UUID?
    /// 尚未加入传输前的认证上下文。
    /// Authentication context before joining a transfer.
    private let initialContext: RequestAuthenticationContext?
    /// 共享时从实际发送的传输获取刷新结果。
    /// Use the shared transfer’s actual refresh outcome.
    var authenticationContext: RequestAuthenticationContext? { handle.transfer?.context ?? initialContext }

    /// 取得准备完成后的真实 Alamofire 请求。共享时直接操作它会影响其他订阅者。
    /// Waits for the prepared Alamofire request. Operating on a shared request affects all subscribers.
    ///
    /// - Returns: 实际发送的请求，包括上传请求。 The actual Alamofire request, including uploads.
    /// - Throws: 准备失败、重复拒绝或取消时没有可用请求。 An error if preparation fails, the request is rejected as a duplicate or the call is cancelled.
    public func underlyingRequest() async throws -> DataRequest {
        try await awaitResponse { continuation in
            handle.ready { result in
                switch result {
                case .success(let binding): continuation.yield(binding.transfer.request)
                case .failure(let error): continuation.finish(throwing: error)
                }
            }
        }
    }

    /// 取消本次调用的读取。共享时仅最后一位取消会停止底层请求。
    /// Cancels this caller's reads. Only the final cancellation stops a shared transfer.
    public func cancel() { handle.cancel() }

    /// 包装已经创建的底层请求，用于文件上传和独立传输。
    /// Wrap an existing request for uploads or independent transfers.
    init(request: DataRequest, session: Session = .default, logging: CryoLogConfiguration = .init(),
         interceptor: CryoRequestIntercepting? = nil, authenticationContext: RequestAuthenticationContext? = nil,
         handlerID: UUID? = UUID()) {
        self.init(handle: RequestHandle(RequestBinding(request, authenticationContext)), session: session,
                  logging: logging, interceptor: interceptor, authenticationContext: authenticationContext,
                  handlerID: handlerID)
    }

    /// 同步创建结果，允许在分配真实请求前立即订阅和取消。
    /// Return synchronously to allow subscription or cancellation before creating the request.
    init(handle: RequestHandle, session: Session, logging: CryoLogConfiguration,
         interceptor: CryoRequestIntercepting?, authenticationContext: RequestAuthenticationContext?, handlerID: UUID?) {
        self.handle = handle
        self.session = session
        self.logging = logging
        self.interceptor = interceptor
        initialContext = authenticationContext
        self.handlerID = handlerID
    }

    /// 同一传输仅记录一份完整日志。展示原始响应，避免丢失包装层中的字段名。
    /// Log the original response once per transfer so envelope fields remain visible.
    func logResult(_ failure: CryoFailure? = nil, model: Any.Type? = nil, path: String? = nil) {
        #if DEBUG
        guard logging.level != .off, let transfer = handle.transfer else { return }
        let request = transfer.request
        let bound = interceptor as? SessionInterceptor
        logging.write(request, started: started, data: request.data, failure: failure,
                      model: model.map { String(describing: $0) }, path: path,
                      expired: bound?.didInvalidate == true && failure.map { bound?.matches($0) == true } == true,
                      refreshed: authenticationContext?.didRefresh == true, transfer: transfer)
        #endif
    }
}

// MARK: - 上传进度 / Upload progress

extension CryoResult {
    /// 上传进度回调
    /// Registers an upload progress handler.
    ///
    /// - Parameter progress: 进度闭包（0~1）。 Receives upload progress from zero to one.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    public func progress(_ progress: @escaping @MainActor @Sendable (Double) -> Void) -> Self {
        handle.ready { result in
            guard case .success(let binding) = result else { return }
            binding.observeProgress(progress)
        }
        return self
    }
}

// MARK: - 错误统一处理协议 / Common error protocol

/// `CryoError` 统一错误协议，所有网络相关错误均实现该协议，便于统一处理
/// A common interface for localized networking errors.
public protocol CryoError: Error {
    /// 适合展示的本地化错误说明。
    /// A localized explanation of the error.
    var localizedDescription: String { get }
}

extension CryoFailure: CryoError {}
/// 通过统一错误接口读取 Alamofire 错误。 Read Alamofire failures through the common error interface.
extension AFError: CryoError {}
/// 通过统一错误接口读取模型解码错误。 Read decoding failures through the common error interface.
extension DecodingError: CryoError {}

/// 通用错误包装器，适配任意 Error
/// Wrap any error for the common error interface.
struct GenericCryoError: CryoError {
    let underlyingError: Error
    var localizedDescription: String { underlyingError.localizedDescription }
    init(_ error: Error) { self.underlyingError = error }
}

// MARK: - 直接获取处理(完整数据,不走拦截器) / Raw response access

extension CryoResult {
    /// 响应为原始 Data
    /// Delivers body bytes from the entire response without business validation. HTTP checks still apply.
    ///
    /// - Parameters:
    ///   - success: 成功回调（Data）。 Receives the successful result on the main actor.
    ///   - failed: 失败回调（CryoError）。 Receives an error if the raw response cannot be read.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    public func rawData(
        success: @escaping @MainActor @Sendable (Data) -> Void,
        failed: @escaping @MainActor @Sendable (CryoError) -> Void = { _ in }
    ) -> Self {
        readRaw({ $0 }, success: .callback(success), failed: failed)
        return self
    }

    /// 响应为 SwiftyJSON
    /// Delivers JSON from the entire response without business validation. HTTP checks still apply.
    ///
    /// - Parameters:
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failed: 失败回调。 Receives an error if the raw response cannot be read.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    public func rawJSON(
        success: @escaping @MainActor @Sendable (JSON) -> Void,
        failed: @escaping @MainActor @Sendable (CryoError) -> Void = { _ in }
    ) -> Self {
        readRaw({ try JSON(data: $0) }, success: .callback(success), failed: failed)
        return self
    }

    /// 响应为单模型解码
    /// Delivers a single model from the entire response without business validation. HTTP checks still apply.
    ///
    /// - Parameters:
    ///   - type: 模型类型。 Target type for the model or array elements.
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failed: 失败回调。 Receives an error if the raw response cannot be read.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    public func rawModel<T: Decodable & Sendable>(
        _ type: T.Type,
        success: @escaping @MainActor @Sendable (T) -> Void,
        failed: @escaping @MainActor @Sendable (CryoError) -> Void = { _ in }
    ) -> Self {
        readRaw({ try JSONDecoder().decode(T.self, from: $0) }, success: .callback(success), failed: failed)
        return self
    }

    /// 响应为模型数组解码
    /// Delivers a model array from the entire response without business validation. HTTP checks still apply.
    ///
    /// - Parameters:
    ///   - type: 模型类型。 Target type for the model or array elements.
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failed: 失败回调。 Receives an error if the raw response cannot be read.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    public func rawModels<T: Decodable & Sendable>(
        _ type: T.Type,
        success: @escaping @MainActor @Sendable ([T]) -> Void,
        failed: @escaping @MainActor @Sendable (CryoError) -> Void = { _ in }
    ) -> Self {
        readRaw({ try JSONDecoder().decode([T].self, from: $0) }, success: .callback(success), failed: failed)
        return self
    }
}

// MARK: - 从拦截器获取数据 / Validated response access

extension CryoResult {
    var interceptorRequiredMessage: String {
        "未配置响应处理器，请使用 rawData() 读取原始数据"
    }

    /// 统一分发最终失败。
    /// Notify the shared handler before the local callback. Main actor expiry notifications may arrive later.
    ///
    /// 先分发给错误处理器，再调用局部回调。主执行器上的会话失效通知可能稍后到达。
    /// - Parameters:
    ///   - failure: 已标准化的统一失败信息。 The normalized failure.
    ///   - request: 发生失败的 URL 请求。 The URL request that failed.
    ///   - model: 解码目标类型。 The target model type.
    ///   - path: 从业务数据选择节点的路径。 A path relative to the extracted business data.
    ///   - consumed: 登录失效已经专门通知时跳过普通公共错误。 Skip the global failure callback if session expiry was already reported.
    ///   - localFailure: 每次读取都单独交付，公共通知按传输和处理器去重。 Called for each read. Global notifications are deduplicated by transfer and handler.
    @MainActor
    func emitFailure(_ failure: CryoFailure, request: URLRequest?, model: Any.Type? = nil,
                             path: String? = nil, consumed: Bool = false,
                             localFailure: @escaping @MainActor @Sendable (CryoFailure) -> Void) {
        let error = failure.attachingAuthenticationRevision(authenticationContext?.revision)
        let notify = !consumed && (handle.transfer?.shouldNotify(handlerID, error) ?? handle.claimPreparationFailure())
        if (notify || handlerID == nil), let bound = interceptor as? SessionInterceptor, error.kind == .business {
            bound.handleFailure(error, request: request) { self.logResult(error) }
        } else {
            if notify { (interceptor as? CryoFailureHandling)?.handleFailure(error, request: request) }
            logResult(error, model: model, path: path)
        }
        localFailure(error)
    }

    /// 在准备完成后注册读取，取消和正常响应只能有一方交付。
    /// Subscribe after preparation and deliver exactly one result or cancellation.
    private func subscribe(raw: Bool = false, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void,
                           receive: @escaping @Sendable (DataRequest, UUID) -> Void) {
        consumers.retainCallback()
        let id = handle.observe {
            if !raw, let transfer = self.handle.transfer, !transfer.coordinated {
                self.emitFailure(RequestHandle.cancelled, request: transfer.request.request, localFailure: failure)
            } else {
                failure(RequestHandle.cancelled)
            }
        }
        handle.ready { result in
            switch result {
            case .success(let binding): receive(binding.transfer.request, id)
            case .failure(let error):
                DispatchQueue.main.async {
                    guard self.handle.finish(id) else { return }
                    if raw { failure(error) }
                    else { self.emitFailure(error, request: nil, localFailure: failure) }
                }
            }
        }
    }

    /// 每个订阅独立解析，成功值只能交给一个接收方。
    /// Decode separately for each subscriber and transfer each value to one recipient.
    enum Delivery<T>: Sendable {
        /// 在主执行器调用页面提供的闭包。
        /// Call the UI closure on the main actor.
        case callback(@MainActor @Sendable (T) -> Void)
        /// 将新解析的值直接转移到等待中的任务。
        /// Send the freshly decoded value directly to the waiting task.
        case waiter(ResponseWaiter<T>)
    }

    /// 回调在主执行器交付前仍可取消。异步读取不需要等待主队列。
    /// Allow cancellation until main actor delivery. Async readers can resume directly.
    private func deliver<T>(_ value: sending T, id: UUID, to delivery: Delivery<T>) {
        switch delivery {
        case .callback(let callback):
            DispatchQueue.main.async {
                guard self.handle.finish(id) else { return }
                self.logResult()
                callback(value)
            }
        case .waiter(let waiter):
            guard handle.finish(id) else { return }
            logResult()
            waiter.yield(value)
        }
    }

    /// 后台校验并转换响应，将 UI 回调和失败通知交给主队列。
    /// Validate and transform in the background. Deliver UI callbacks and failure notices on the main queue.
    func handleInterceptedResponse<T>(
        completeData: Bool, path: String? = nil,
        transform: @escaping @Sendable (Data) throws -> sending T,
        transformErrorMessage: @escaping @Sendable (Error) -> String,
        success: Delivery<T>, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void
    ) {
        subscribe(failure: failure) { request, id in
            request.response(queue: .global(qos: .userInitiated)) { response in
                let recorded = self.authenticationContext?.recordedHTTPFailure(status: response.response?.statusCode)
                let error: CryoFailure
                if let recorded, response.error?.isExplicitlyCancelledError != true,
                   self.initialContext === self.authenticationContext {
                    error = recorded.failure
                } else if let interceptor = self.interceptor {
                    let validated = completeData ? interceptor.interceptResponseWithCompleteData(response)
                                                 : interceptor.interceptResponse(response)
                    switch validated {
                    case .failure(let cause):
                        error = .wrapping(cause, response: response.response, responseData: response.data)
                    case .success(let data):
                        do {
                            let value = try transform(data)
                            self.deliver(value, id: id, to: success)
                            return
                        } catch let cause {
                            error = CryoFailure(kind: .decoding, message: transformErrorMessage(cause),
                                                statusCode: response.response?.statusCode, responseData: data,
                                                underlyingError: cause)
                        }
                    }
                } else {
                    error = CryoFailure(kind: .interceptorMissing, message: self.interceptorRequiredMessage,
                                        statusCode: response.response?.statusCode, responseData: response.data)
                }
                DispatchQueue.main.async {
                    guard self.handle.finish(id) else { return }
                    var consumed = recorded?.consumed == true
                    // 共享者可能有独立的 HTTP 失效判断，不能照搬首个订阅者的通知决定。 Each reader may apply a different HTTP expiry rule.
                    if recorded != nil, self.initialContext !== self.authenticationContext,
                       let bound = self.interceptor as? SessionInterceptor {
                        let failure = error.attachingAuthenticationRevision(self.authenticationContext?.revision)
                        consumed = bound.expire(failure, authorization: response.request?.value(forHTTPHeaderField: "Authorization"))
                    }
                    self.emitFailure(error, request: response.request, model: T.self, path: path,
                                     consumed: consumed, localFailure: failure)
                }
            }
        }
    }

    /// 业务校验通过后解码完整响应，结果回调在主执行器执行。
    /// Delivers a model from the entire response after business validation.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前调用的失败回调。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    public func fullModel<T: Decodable & Sendable>(
        _ type: T.Type,
        success: @escaping @MainActor @Sendable (T) -> Void,
        failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }
    ) -> Self {
        handleInterceptedResponse(
            completeData: true,
            transform: { try JSONDecoder().decode(T.self, from: $0) },
            transformErrorMessage: { "DataToModel失败: \($0.localizedDescription)" },
            success: .callback(success),
            failure: failure
        )
        return self
    }

    /// 拦截器响应完整数据并解析 SwiftyJSON，失败时返回统一失败信息。
    /// Delivers JSON from the entire response after business validation.
    ///
    /// - Parameters:
    ///   - success: JSON 解析成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前请求的可选统一失败回调。静默模式也会收到。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    public func fullJSON(
        success: @escaping @MainActor @Sendable (JSON) -> Void,
        failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }
    ) -> Self {
        handleInterceptedResponse(
            completeData: true,
            transform: { try JSON(data: $0) },
            transformErrorMessage: { "JSON解析失败: \($0.localizedDescription)" },
            success: .callback(success),
            failure: failure
        )
        return self
    }

}

// MARK: - 辅助功能 / Helper methods

extension CryoResult {
    /// HTTP 校验完成后执行原文转换。转换失败只走原文错误回调。
    /// Transform the raw body after HTTP validation. Failures reach only the raw error callback.
    /// 原始响应只做指定转换，不触发业务失败通知。
    func readRaw<T>(_ transform: @escaping @Sendable (Data) throws -> sending T, success: Delivery<T>,
                    failed: @escaping @MainActor @Sendable (CryoError) -> Void) {
        subscribe(raw: true, failure: failed) { request, id in
            request.responseData(queue: .global(qos: .userInitiated)) { response in
                do {
                    let value = try transform(response.result.get())
                    self.deliver(value, id: id, to: success)
                } catch {
                    DispatchQueue.main.async {
                        guard self.handle.finish(id) else { return }
                        let failure = CryoFailure.wrapping(error, response: response.response, responseData: response.data,
                                                          preferredKind: response.error == nil ? .decoding : nil)
                        self.logResult(failure, model: T.self)
                        failed((error as? CryoError) ?? GenericCryoError(error))
                    }
                }
            }
        }
    }

    /// 使用与回调一致的后台原文解析路径，取消只影响当前读取。
    /// Share background parsing with callbacks and cancel only the current reader.
    func readRawAsync<T>(_ transform: @escaping @Sendable (Data) throws -> sending T) async throws -> sending T {
        try await awaitResponse { continuation in
            readRaw(transform, success: .waiter(continuation), failed: { continuation.finish(throwing: $0) })
        }
    }
}

extension CryoResult {
    /// 读取完整响应体，跳过业务判断和提取。HTTP 或解码失败时抛错。
    /// Reads body bytes from the entire response without business validation. HTTP checks still apply.
    ///
    /// - Returns: 完整响应字节。 The original response body.
    /// - Throws: 请求或解析失败时抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    public func rawData() async throws -> Data {
        try await readRawAsync { $0 }
    }

    /// 读取完整响应体，跳过业务判断和提取。HTTP 或解码失败时抛错。
    /// Reads JSON from the entire response without business validation. HTTP checks still apply.
    ///
    /// - Returns: 完整 JSON。 The entire JSON response.
    /// - Throws: 请求或解析失败时抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    public func rawJSON() async throws -> sending JSON {
        try await readRawAsync { try JSON(data: $0) }
    }

    /// 读取完整响应体，跳过业务判断和提取。HTTP 或解码失败时抛错。
    /// Reads a single model from the entire response without business validation. HTTP checks still apply.
    ///
    /// - Parameter type: 目标类型。 Target type for the model or array elements.
    /// - Returns: 解析后的值。 The decoded value.
    /// - Throws: 请求或解析失败时抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    public func rawModel<T: Decodable & Sendable>(_ type: T.Type) async throws -> T {
        try await readRawAsync { try JSONDecoder().decode(T.self, from: $0) }
    }

    /// 读取完整响应体，跳过业务判断和提取。HTTP 或解码失败时抛错。
    /// Reads a model array from the entire response without business validation. HTTP checks still apply.
    ///
    /// - Parameter type: 目标类型。 Target type for the model or array elements.
    /// - Returns: 解析后的数组。 The resulting array of models.
    /// - Throws: 请求或解析失败时抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    public func rawModels<T: Decodable & Sendable>(_ type: T.Type) async throws -> [T] {
        try await readRawAsync { try JSONDecoder().decode([T].self, from: $0) }
    }
}

// MARK: - 拦截器处理 Async 扩展 / Async validated responses

extension CryoResult {
    /// 异步拦截器获取完整数据模型
    /// Reads a model from the entire response after business validation.
    ///
    /// - Parameter type: 模型类型(Decodable)。 Target type for the model or array elements.
    /// - Returns: 解码后的模型。 The decoded value.
    /// - Throws: 请求或解析失败时抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    public func fullModel<T: Decodable & Sendable>(_ type: T.Type) async throws -> T {
        return try await awaitResponse { continuation in
            fullModel(type, success: { model in
                continuation.yield(model)
            }, failure: { failure in
                continuation.finish(throwing: failure)
            })
        }
    }

    /// 异步拦截器获取完整 SwiftyJSON
    /// Reads JSON from the entire response after business validation.
    ///
    /// - Returns: 完整 JSON。 The entire JSON response.
    /// - Throws: 请求或解析失败时抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    public func fullJSON() async throws -> sending JSON {
        return try await awaitResponse { continuation in
            handleInterceptedResponse(completeData: true, transform: { try JSON(data: $0) },
                transformErrorMessage: { "JSON解析失败: \($0.localizedDescription)" },
                success: .waiter(continuation), failure: { continuation.finish(throwing: $0) })
        }
    }

}
