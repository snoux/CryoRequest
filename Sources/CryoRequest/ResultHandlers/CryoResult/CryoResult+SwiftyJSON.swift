import Foundation
import SwiftyJSON
import Alamofire

// MARK: - SwiftyJSON 模型转换扩展（主队列回调） / SwiftyJSON model callbacks

/// CryoResult + SwiftyJSON模型转换扩展
/// Convert SwiftyJSON values to a model or list on the callback path with optional key selection or custom parsing.
///
/// ### 使用示例 / Example
/// ```swift
/// result.rawJSONModel(User.self) { user in
///     // 成功回调 On success
/// }
/// ```
public extension CryoResult {

    /// 响应为 SwiftyJSON 对象，并直接转换为模型
    /// Parses one model from the raw JSON body without business checks using the model initializer.
    ///
    /// - Parameters:
    ///   - type: 模型类型，需实现 CryoJSONParseable 协议。 Target type for the model or array elements.
    ///   - keyPath: 可选，单个字面字段名（不拆分点号），若为 nil 则用整个 JSON。 A single literal key. Dots are part of the name.
    ///   - success: 成功回调，返回模型。 Receives the successful result on the main actor.
    ///   - failed: 失败回调，返回 CryoError。 Receives an error if the raw response cannot be read.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    func rawJSONModel<T: CryoJSONParseable & Sendable>(
        _ type: T.Type,
        keyPath: String? = nil,
        success: @escaping @MainActor @Sendable (T) -> Void,
        failed: @escaping @MainActor @Sendable (CryoError) -> Void = { _ in }
    ) -> CryoResult {
        readRaw({ bytes in
            let json = try JSON(data: bytes)
            if let model = json.toModel(T.self, keyPath: keyPath) {
                return model
            } else {
                let error = AFError.responseSerializationFailed(
                    reason: .decodingFailed(
                        error: NSError(
                            domain: "JSONModelError",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "SwiftyJSON转换模型失败"]
                        )
                    )
                )
                throw error
            }
        }, success: .callback(success), failed: failed)
        return self
    }

    /// 响应为 SwiftyJSON 对象，并使用自定义闭包解析为模型
    /// Parses one model from the raw JSON body without business checks using the supplied parser.
    ///
    /// - Parameters:
    ///   - parser: 后台执行的线程安全解析闭包。 Converts the selected JSON value into a model.
    ///   - success: 成功回调，返回模型。 Receives the successful result on the main actor.
    ///   - failed: 失败回调，返回 CryoError。 Receives an error if the raw response cannot be read.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    func rawJSONModel<T: Sendable>(
        parser: @escaping @Sendable (JSON) -> T?,
        success: @escaping @MainActor @Sendable (T) -> Void,
        failed: @escaping @MainActor @Sendable (CryoError) -> Void = { _ in }
    ) -> CryoResult {
        readRaw({ bytes in
            let json = try JSON(data: bytes)
            if let model = json.toModel(parser: parser) {
                return model
            } else {
                let error = AFError.responseSerializationFailed(
                    reason: .decodingFailed(
                        error: NSError(
                            domain: "JSONModelError",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "SwiftyJSON自定义解析模型失败"]
                        )
                    )
                )
                throw error
            }
        }, success: .callback(success), failed: failed)
        return self
    }

    /// 响应为 SwiftyJSON 对象，并直接转换为模型数组
    /// Parses a model array from the raw JSON body without business checks using the model initializer.
    ///
    /// - Parameters:
    ///   - type: 模型类型，需实现 CryoJSONParseable 协议。 Target type for the model or array elements.
    ///   - keyPath: 可选，单个字面字段名（不拆分点号）。 A single literal key. Dots are part of the name.
    ///   - success: 成功回调，返回模型数组。 Receives the successful result on the main actor.
    ///   - failed: 失败回调。 Receives an error if the raw response cannot be read.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    func rawJSONModels<T: CryoJSONParseable & Sendable>(
        _ type: T.Type,
        keyPath: String? = nil,
        success: @escaping @MainActor @Sendable ([T]) -> Void,
        failed: @escaping @MainActor @Sendable (CryoError) -> Void = { _ in }
    ) -> CryoResult {
        readRaw({ try JSON(data: $0).toModelArray(T.self, keyPath: keyPath) }, success: .callback(success), failed: failed)
        return self
    }

    /// 响应为 SwiftyJSON 对象，并用自定义闭包解析为模型数组
    /// Parses a model array from the raw JSON body without business checks using the supplied parser.
    ///
    /// - Parameters:
    ///   - keyPath: 可选，单个字面字段名（不拆分点号）。 A single literal key. Dots are part of the name.
    ///   - parser: 后台执行的线程安全解析闭包。 Converts the selected JSON value into a model.
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failed: 失败回调。 Receives an error if the raw response cannot be read.
    /// - Returns: 当前结果，可继续注册读取。 The same result for chaining additional readers.
    @discardableResult
    func rawJSONModels<T: Sendable>(
        keyPath: String? = nil,
        parser: @escaping @Sendable (JSON) -> T?,
        success: @escaping @MainActor @Sendable ([T]) -> Void,
        failed: @escaping @MainActor @Sendable (CryoError) -> Void = { _ in }
    ) -> CryoResult {
        readRaw({ try JSON(data: $0).toModelArray(keyPath: keyPath, parser: parser) }, success: .callback(success), failed: failed)
        return self
    }
}

// MARK: - SwiftyJSON 拦截器模型转换扩展（主队列回调） / Validated SwiftyJSON model callbacks

/// 支持结合拦截器方式下的 SwiftyJSON 转模型（含 keyPath 或自定义闭包）
/// Decode validated models using a key path or a custom closure.
///
/// ### 使用示例 / Example
/// ```swift
/// result.jsonModel(User.self) { user in }
/// ```
public extension CryoResult {

    /// 从拦截器获取 SwiftyJSON 对象并转换为模型，失败时返回统一失败信息。
    /// Parses one model from validated business JSON using the model initializer.
    ///
    /// - Parameters:
    ///   - type: 模型类型，需实现 `CryoJSONParseable` 和 `Sendable`。 Target type for the model or array elements.
    ///   - keyPath: 在 extractData 输出中读取单个字面字段名。nil 使用业务根节点。多层路径请使用 json(keyPath:)。 A single literal key. Dots are part of the name.
    ///   - success: 模型解析成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前请求的统一失败回调。静默模式也会收到。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前 `CryoResult`，可继续链式调用。 The same result for chaining additional readers.
    @discardableResult
    @available(*, deprecated, message: "请改用 model/models 或 map。字面字段名请使用 map 显式读取")
    func jsonModel<T: CryoJSONParseable & Sendable>(
        _ type: T.Type,
        keyPath: String? = nil,
        success: @escaping @MainActor @Sendable (T) -> Void,
        failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }
    ) -> CryoResult {
        interceptJSONValue(
            transform: { json in
                guard let model = json.toModel(T.self, keyPath: keyPath) else {
                    throw NSError(
                        domain: "JSONModelError",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "SwiftyJSON转换模型失败，keyPath: \(keyPath ?? "nil")"]
                    )
                }
                return model
            },
            success: success,
            failure: failure
        )
    }

    /// 从拦截器获取 SwiftyJSON 对象，使用自定义闭包转换为模型并返回统一失败信息。
    /// Parses one model from validated business JSON using the supplied parser.
    ///
    /// - Parameters:
    ///   - parser: 将 JSON 转换为模型的自定义闭包。 Converts the selected JSON value into a model.
    ///   - success: 模型解析成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前请求的统一失败回调。静默模式也会收到。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前 `CryoResult`，可继续链式调用。 The same result for chaining additional readers.
    @discardableResult
    @available(*, deprecated, message: "请改用 model/models 或 map。字面字段名请使用 map 显式读取")
    func jsonModel<T: Sendable>(
        parser: @escaping @Sendable (JSON) -> T?,
        success: @escaping @MainActor @Sendable (T) -> Void,
        failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }
    ) -> CryoResult {
        interceptJSONValue(
            transform: { json in
                guard let model = json.toModel(parser: parser) else {
                    throw NSError(
                        domain: "JSONModelError",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "SwiftyJSON自定义解析模型失败"]
                    )
                }
                return model
            },
            success: success,
            failure: failure
        )
    }

    /// 从拦截器获取 SwiftyJSON 对象并转换为模型数组，失败时返回统一失败信息。
    /// Parses a model array from validated business JSON using the model initializer.
    ///
    /// - Parameters:
    ///   - type: 数组元素类型，需实现 `CryoJSONParseable` 和 `Sendable`。 Target type for the model or array elements.
    ///   - keyPath: 在 extractData 输出中读取单个字面字段名。nil 使用业务根节点。多层路径请使用 json(keyPath:)。 A single literal key. Dots are part of the name.
    ///   - success: 模型数组解析成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前请求的统一失败回调。静默模式也会收到。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前 `CryoResult`，可继续链式调用。 The same result for chaining additional readers.
    @discardableResult
    @available(*, deprecated, message: "请改用 model/models 或 map。字面字段名请使用 map 显式读取")
    func jsonModels<T: CryoJSONParseable & Sendable>(
        _ type: T.Type,
        keyPath: String? = nil,
        success: @escaping @MainActor @Sendable ([T]) -> Void,
        failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }
    ) -> CryoResult {
        interceptJSONValue(
            transform: { $0.toModelArray(T.self, keyPath: keyPath) },
            success: success,
            failure: failure
        )
    }

    /// 从拦截器获取 SwiftyJSON 对象，使用自定义闭包转换为数组并返回统一失败信息。
    /// Parses a model array from validated business JSON using the supplied parser.
    ///
    /// - Parameters:
    ///   - keyPath: 在 extractData 输出中读取单个字面字段名。nil 使用业务根节点。多层路径请使用 json(keyPath:)。 A single literal key. Dots are part of the name.
    ///   - parser: 将单个 JSON 元素转换为模型的自定义闭包。 Converts the selected JSON value into a model.
    ///   - success: 模型数组解析成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前请求的统一失败回调。静默模式也会收到。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前 `CryoResult`，可继续链式调用。 The same result for chaining additional readers.
    @discardableResult
    @available(*, deprecated, message: "请改用 model/models 或 map。字面字段名请使用 map 显式读取")
    func jsonModels<T: Sendable>(
        keyPath: String? = nil,
        parser: @escaping @Sendable (JSON) -> T?,
        success: @escaping @MainActor @Sendable ([T]) -> Void,
        failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }
    ) -> CryoResult {
        interceptJSONValue(
            transform: { $0.toModelArray(keyPath: keyPath, parser: parser) },
            success: success,
            failure: failure
        )
    }

    /// 执行拦截后的 SwiftyJSON 转换，并将所有失败统一为 `CryoFailure`。
    /// Convert validated responses and report failures as CryoFailure.
    private func interceptJSONValue<T: Sendable>(
        transform: @escaping @Sendable (JSON) throws -> T,
        success: @escaping @MainActor @Sendable (T) -> Void,
        failure: @escaping @MainActor @Sendable (CryoFailure) -> Void
    ) -> CryoResult {
        handleInterceptedResponse(completeData: false, transform: {
            try transform(JSON(data: $0))
        }, transformErrorMessage: { $0.localizedDescription }, success: .callback(success), failure: failure)
        return self
    }
}

// MARK: - SwiftyJSON 模型转换扩展（Async） / Async SwiftyJSON conversion

/// 提供 await/async 风格的 SwiftyJSON 转模型（含 keyPath、自定义闭包、拦截器）
/// Decode models asynchronously with optional key paths, custom parsing and response validation.
///
/// ### 使用示例 / Example
/// ```swift
/// let user = try await result.rawJSONModel(User.self)
/// let users = try await result.jsonModels(User.self)
/// ```
public extension CryoResult {

    /// await 方式，SwiftyJSON -> 单模型
    /// Parses one model from the raw JSON body without business checks using the model initializer.
    ///
    /// - Parameters:
    ///   - type: 模型类型。 Target type for the model or array elements.
    ///   - keyPath: 可选，单个字面字段名（不拆分点号）。 A single literal key. Dots are part of the name.
    /// - Throws: 转换失败时抛出异常。 A request or decoding failure, or a cancellation error.
    /// - Returns: 解码后的模型。 The decoded value.
    func rawJSONModel<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> T {
        try await awaitResponse { continuation in
            _ = rawJSONModel(type, keyPath: keyPath, success: { continuation.yield($0) },
                             failed: { continuation.finish(throwing: $0) })
        }
    }

    /// await 方式，SwiftyJSON -> 单模型，支持自定义闭包
    /// Parses one model from the raw JSON body without business checks using the supplied parser.
    ///
    /// - Parameters:
    ///   - parser: 后台执行的线程安全解析闭包。 Converts the selected JSON value into a model.
    /// - Throws: 转换失败时抛出异常。 A request or decoding failure, or a cancellation error.
    /// - Returns: 解码后的模型。 The decoded value.
    func rawJSONModel<T: Sendable>(parser: @escaping @Sendable (JSON) -> T?) async throws -> T {
        try await awaitResponse { continuation in
            _ = rawJSONModel(parser: parser, success: { continuation.yield($0) },
                             failed: { continuation.finish(throwing: $0) })
        }
    }

    /// await 方式，SwiftyJSON -> 模型数组
    /// Parses a model array from the raw JSON body without business checks using the model initializer.
    ///
    /// - Parameters:
    ///   - type: 模型类型。 Target type for the model or array elements.
    ///   - keyPath: 可选，单个字面字段名（不拆分点号）。 A single literal key. Dots are part of the name.
    /// - Returns: 模型数组。 The resulting array of models.
    /// - Throws: 请求或解析失败时抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    func rawJSONModels<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> [T] {
        try await readRawAsync { try JSON(data: $0).toModelArray(T.self, keyPath: keyPath) }
    }

    /// await 方式，SwiftyJSON -> 模型数组，支持自定义闭包
    /// Parses a model array from the raw JSON body without business checks using the supplied parser.
    ///
    /// - Parameters:
    ///   - keyPath: 可选，单个字面字段名（不拆分点号）。 A single literal key. Dots are part of the name.
    ///   - parser: 后台执行的线程安全解析闭包。 Converts the selected JSON value into a model.
    /// - Returns: 模型数组。 The resulting array of models.
    /// - Throws: 请求或解析失败时抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    func rawJSONModels<T: Sendable>(keyPath: String? = nil, parser: @escaping @Sendable (JSON) -> T?) async throws -> [T] {
        try await readRawAsync { try JSON(data: $0).toModelArray(keyPath: keyPath, parser: parser) }
    }

    /// await 方式，拦截器+SwiftyJSON -> 单模型
    /// Parses one model from validated business JSON using the model initializer.
    ///
    /// - Parameters:
    ///   - type: 模型类型。 Target type for the model or array elements.
    ///   - keyPath: 可选，单个字面字段名（不拆分点号）。 A single literal key. Dots are part of the name.
    /// - Throws: `CryoFailure`，包含 HTTP、业务、网络或解析失败的结构化信息。 A request or decoding failure, or a cancellation error.
    /// - Returns: 模型。 The decoded value.
    @available(*, deprecated, message: "请改用 model/models 或 map。字面字段名请使用 map 显式读取")
    func jsonModel<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> T {
        try await awaitResponse { continuation in
            jsonModel(type, keyPath: keyPath) { model in
                continuation.yield(model)
            } failure: { failure in
                continuation.finish(throwing: failure)
            }
        }
    }

    /// await 方式，拦截器+SwiftyJSON+自定义闭包 -> 单模型
    /// Parses one model from validated business JSON using the supplied parser.
    ///
    /// - Parameters:
    ///   - parser: 后台执行的线程安全解析闭包。 Converts the selected JSON value into a model.
    /// - Throws: `CryoFailure`，包含 HTTP、业务、网络或解析失败的结构化信息。 A request or decoding failure, or a cancellation error.
    /// - Returns: 模型。 The decoded value.
    @available(*, deprecated, message: "请改用 model/models 或 map。字面字段名请使用 map 显式读取")
    func jsonModel<T: Sendable>(parser: @escaping @Sendable (JSON) -> T?) async throws -> T {
        try await awaitResponse { continuation in
            jsonModel(parser: parser) { model in
                continuation.yield(model)
            } failure: { failure in
                continuation.finish(throwing: failure)
            }
        }
    }

    /// await 方式，拦截器+SwiftyJSON -> 模型数组
    /// Parses a model array from validated business JSON using the model initializer.
    ///
    /// - Parameters:
    ///   - type: 模型类型。 Target type for the model or array elements.
    ///   - keyPath: 可选，单个字面字段名（不拆分点号）。 A single literal key. Dots are part of the name.
    /// - Throws: `CryoFailure`，包含 HTTP、业务、网络或解析失败的结构化信息。 A request or decoding failure, or a cancellation error.
    /// - Returns: 模型数组。 The resulting array of models.
    @available(*, deprecated, message: "请改用 model/models 或 map。字面字段名请使用 map 显式读取")
    func jsonModels<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> [T] {
        try await awaitResponse { continuation in
            jsonModels(type, keyPath: keyPath) { arr in
                continuation.yield(arr)
            } failure: { failure in
                continuation.finish(throwing: failure)
            }
        }
    }

    /// await 方式，拦截器+SwiftyJSON+自定义闭包 -> 模型数组
    /// Parses a model array from validated business JSON using the supplied parser.
    ///
    /// - Parameters:
    ///   - keyPath: 可选，单个字面字段名（不拆分点号）。 A single literal key. Dots are part of the name.
    ///   - parser: 后台执行的线程安全解析闭包。 Converts the selected JSON value into a model.
    /// - Throws: `CryoFailure`，包含 HTTP、业务、网络或解析失败的结构化信息。 A request or decoding failure, or a cancellation error.
    /// - Returns: 模型数组。 The resulting array of models.
    @available(*, deprecated, message: "请改用 model/models 或 map。字面字段名请使用 map 显式读取")
    func jsonModels<T: Sendable>(keyPath: String? = nil, parser: @escaping @Sendable (JSON) -> T?) async throws -> [T] {
        try await awaitResponse { continuation in
            jsonModels(keyPath: keyPath, parser: parser) { arr in
                continuation.yield(arr)
            } failure: { failure in
                continuation.finish(throwing: failure)
            }
        }
    }
}
