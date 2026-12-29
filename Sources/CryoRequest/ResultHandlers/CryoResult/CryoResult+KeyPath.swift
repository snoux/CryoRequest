import Foundation
import SwiftyJSON

/// 从业务数据的根节点开始逐段访问对象或数组。不存在的字段和显式 null 分开处理。
/// Traverse keys and indices from the extracted root. Distinguish missing fields from explicit null.
enum BusinessPath {
    /// 返回选中节点的 JSON 编码，字符串保留引号。nil 路径直接返回提取后的原字节。
    /// Encode the selected node as JSON, retaining string quotes. A nil path returns the extracted bytes unchanged.
    static func select(_ data: Data, path: String?) throws -> Data {
        guard let path else { return data }
        var node = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        for part in path.components(separatedBy: ".") {
            if !part.isEmpty, let object = node as? [String: Any], let next = object[part] {
                node = next
            } else if let array = node as? [Any], let i = Int(part), String(i) == part, array.indices.contains(i) {
                node = array[i]
            } else {
                throw NSError(domain: "CryoRequest.KeyPath", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "业务数据中找不到路径 \(path)"])
            }
        }
        return try JSONSerialization.data(withJSONObject: node, options: .fragmentsAllowed)
    }
}

public extension CryoResult {
    /// 校验业务成功后返回 extractData 的结果，或其中一个节点的 JSON 字节。
    /// Delivers extracted bytes or the JSON encoding of a selected node after validation.
    ///
    /// - Parameters:
    ///   - keyPath: 相对提取结果的点分路径，如 list.0.name。nil 原样返回业务数据。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    ///   - success: 收到 Data。选中字符串时包含 JSON 引号。 Receives the successful result on the main actor.
    ///   - failure: HTTP、业务、路径或编码失败，缺失路径为 decoding。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前请求，可继续注册其他回调。 The same result for chaining additional readers.
    @discardableResult
    func data(keyPath: String? = nil, success: @escaping @MainActor @Sendable (Data) -> Void,
                       failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { $0 }, success: .callback(success), failure: failure)
    }

    /// 返回提取后的业务字节，指定路径时返回选中节点的 JSON 编码。
    /// Returns extracted bytes or a selected node encoded as JSON.
    ///
    /// - Parameter keyPath: 从 extractData 输出开始的点分路径，nil 保留原字节。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    /// - Throws: 请求、业务或路径失败抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    /// - Returns: 业务数据或选中节点的字节。 Extracted data or the selected node encoded as JSON.
    func data(keyPath: String? = nil) async throws -> Data {
        try await selectedAsync(keyPath) { $0 }
    }

    /// 从 extractData 的结果读取一个 JSON 节点。完整响应使用 fullJSON()。
    /// Delivers JSON relative to the extracted root. Use `fullJSON()` for the envelope.
    ///
    /// - Parameters:
    ///   - keyPath: 业务路径，如 list.0，显式 nil 表示整个提取结果。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    ///   - success: 选中的 JSON，支持对象、数组和标量。 Receives the successful result on the main actor.
    ///   - failure: 请求或解析失败时收到的统一错误。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前请求。 The same result for chaining additional readers.
    @discardableResult
    func json(keyPath: String? = nil, success: @escaping @MainActor @Sendable (JSON) -> Void,
                       failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try JSON(data: $0, options: .fragmentsAllowed) }, success: .callback(success), failure: failure)
    }

    /// 读取业务 JSON。完整响应使用 fullJSON()。
    /// Reads business JSON. Use `fullJSON()` for the envelope.
    ///
    /// - Parameter keyPath: 从 extractData 输出开始的路径，显式 nil 表示整个业务结果。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    /// - Throws: 请求或解析失败抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    /// - Returns: 选中的业务 JSON。 The selected business JSON value.
    func json(keyPath: String? = nil) async throws -> sending JSON {
        try await selectedAsync(keyPath) { try JSON(data: $0, options: .fragmentsAllowed) }
    }

    /// 校验业务成功后，从 extractData 输出中选取节点并解码为单个值。
    /// Decodes one value from a selected node after business validation.
    ///
    /// - Parameters:
    ///   - type: 目标类型，需与选中节点的结构一致。 Target type for the model or array elements.
    ///   - keyPath: 点分路径，数组下标从 0 开始。nil 表示提取结果本身。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    ///   - success: 解码成功后收到的单个值。 Receives the successful result on the main actor.
    ///   - failure: 请求、路径缺失或类型不匹配时收到的统一错误。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前请求。 The same result for chaining additional readers.
    @discardableResult
    func model<T: Decodable & Sendable>(_ type: T.Type, keyPath: String? = nil, success: @escaping @MainActor @Sendable (T) -> Void,
                       failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try JSONDecoder().decode(T.self, from: $0) }, success: .callback(success), failure: failure)
    }

    /// 从业务数据中的指定节点解码单个值。路径缺失不会被当作空结果。
    /// Decodes one value from business data. A missing path fails the read.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - keyPath: 相对 extractData 结果的点分路径，nil 使用整个业务结果。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    /// - Returns: 解码后的单个值。 The decoded value.
    /// - Throws: 请求或解析失败抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    func model<T: Decodable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> T {
        try await selectedAsync(keyPath) { try JSONDecoder().decode(T.self, from: $0) }
    }

    /// 校验业务成功后，从 extractData 输出中选取节点并解码为数组。
    /// Decodes an array from the selected node after business validation.
    ///
    /// - Parameters:
    ///   - type: 数组元素类型，需与选中节点的元素结构一致。 Target type for the model or array elements.
    ///   - keyPath: 点分路径，数组下标从 0 开始。nil 表示提取结果本身。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    ///   - success: 解码成功后收到的数组。 Receives the successful result on the main actor.
    ///   - failure: 请求、路径缺失或类型不匹配时收到的统一错误。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前请求。 The same result for chaining additional readers.
    @discardableResult
    func models<T: Decodable & Sendable>(_ type: T.Type, keyPath: String? = nil, success: @escaping @MainActor @Sendable ([T]) -> Void,
                       failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try JSONDecoder().decode([T].self, from: $0) }, success: .callback(success), failure: failure)
    }

    /// 从业务数据中的指定节点解码数组。路径缺失不会被当作空结果。
    /// Decodes an array from business data. A missing path fails the read.
    ///
    /// - Parameters:
    ///   - type: 数组元素类型。 Target type for the model or array elements.
    ///   - keyPath: 相对 extractData 结果的点分路径，nil 使用整个业务结果。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    /// - Returns: 解码后的数组。 The resulting array of models.
    /// - Throws: 请求或解析失败抛出 CryoFailure，取消时抛出 CancellationError。 A request or decoding failure, or a cancellation error.
    func models<T: Decodable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> [T] {
        try await selectedAsync(keyPath) { try JSONDecoder().decode([T].self, from: $0) }
    }

    /// 先选择业务节点，再在同一后台队列转换模型，主队列交付结果。
    /// Select and transform the node on a background queue, then deliver callbacks on the main queue.
    private func selected<T>(_ path: String?, transform: @escaping @Sendable (Data) throws -> sending T,
                             success: Delivery<T>, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void) -> Self {
        handleInterceptedResponse(completeData: false, path: path, transform: {
            try transform(BusinessPath.select($0, path: path))
        }, transformErrorMessage: { $0.localizedDescription }, success: success, failure: failure)
        return self
    }

    /// 复用回调路径，在等待者取消时只释放自己的读取。
    /// Reuse the callback path and release only this reader on cancellation.
    private func selectedAsync<T>(_ path: String?, transform: @escaping @Sendable (Data) throws -> sending T) async throws -> sending T {
        try await awaitResponse { continuation in
            _ = selected(path, transform: transform, success: .waiter(continuation),
                         failure: { continuation.finish(throwing: $0) })
        }
    }
}

/// 新模型入口严格检查数组形状和每个元素，旧接口仍保留过滤行为。
/// Validate every array element in the new model API. Legacy readers retain filtering behavior.
enum BusinessModel {
    /// 解析单个手动模型，拒绝初始化失败的值。
    /// Reject a model whose custom initializer fails.
    static func decode<T: CryoJSONParseable & Sendable>(_ type: T.Type, json: JSON) throws -> T {
        guard let model = T(json: json) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "无法构造 \(T.self)"))
        }
        return model
    }

    /// 只有实际空数组才返回空集合，坏元素不会被静默跳过。
    /// Only an empty array returns an empty result. Invalid elements fail decoding.
    static func array<T: CryoJSONParseable & Sendable>(_ type: T.Type, data: Data) throws -> [T] {
        guard let list = try JSON(data: data, options: .fragmentsAllowed).array else {
            throw DecodingError.typeMismatch([T].self, .init(codingPath: [], debugDescription: "需要数组"))
        }
        return try list.map { try decode(type, json: $0) }
    }
}

public extension CryoResult {
    /// 校验 HTTP 和业务码后在后台转换业务 JSON。可选结果 nil 是成功值。
    /// Transforms validated JSON in the background. An optional nil result is a success.
    ///
    /// - Parameter transform: 后台转换业务 JSON 的闭包。 Background transformation of business JSON.
    /// - Throws: 请求失败或转换抛错时抛出 CryoFailure，取消时抛出 CancellationError。 A request, transformation or cancellation error.
    /// - Returns: 转换结果，允许为可选值。 The transformed value, including a successful optional nil.
    func map<T: Sendable>(_ transform: @escaping @Sendable (JSON) throws -> T) async throws -> T {
        try await selectedAsync(nil) { try transform(JSON(data: $0, options: .fragmentsAllowed)) }
    }

    /// 在后台转换业务 JSON，在主队列交付结果。转换抛错只影响本次读取。
    /// Transforms business JSON in the background and delivers on the main queue. Errors affect only this read.
    ///
    /// - Parameters:
    ///   - transform: 后台转换业务 JSON 的闭包。 Background transformation of business JSON.
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前调用的失败回调。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前结果，可继续注册其他读取。 The same result for chaining additional readers.
    @discardableResult
    func map<T: Sendable>(_ transform: @escaping @Sendable (JSON) throws -> T, success: @escaping @MainActor @Sendable (T) -> Void,
                failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(nil, transform: { try transform(JSON(data: $0, options: .fragmentsAllowed)) },
                 success: .callback(success), failure: failure)
    }

    /// 仅校验 HTTP 和业务成功条件，不提取 data。无正文 204 可使用 .raw 规则。
    /// Checks HTTP and business success without extracting data. Use `.raw` for an empty 204 response.
    ///
    /// - Throws: 非成功 HTTP、业务失败或要求业务校验却缺少正文时抛错。 An HTTP or business failure, including a missing body required for validation.
    func success() async throws {
        try await awaitResponse { continuation in
            success({ continuation.yield(()) }, failure: { continuation.finish(throwing: $0) })
        }
    }

    /// 仅确认操作结果，在主队列通知。业务数据缺失或为 null 不影响已通过的校验。
    /// Reports validation on the main queue without requiring a data field.
    ///
    /// - Parameters:
    ///   - completed: 校验成功时的回调。 Called after successful validation.
    ///   - failure: 当前调用的失败回调。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前结果。 The same result for chaining additional readers.
    @discardableResult
    func success(_ completed: @escaping @MainActor @Sendable () -> Void, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        handleInterceptedResponse(completeData: true, transform: { _ in () },
                                  transformErrorMessage: { $0.localizedDescription },
                                  success: .callback { _ in completed() }, failure: failure)
        return self
    }

    /// 通过 init(json:) 严格读取单个值。路径相对于业务数据，支持点分字段与数组下标。
    /// Parses one model with `init(json:)` relative to the extracted root.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - keyPath: 相对于业务根节点的点分路径，数组从 0 开始，nil 选择根节点。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    /// - Throws: 请求、路径或模型转换失败时抛出 CryoFailure。 A request or decoding failure, or a cancellation error.
    /// - Returns: 解析后的值。 The decoded value.
    func model<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> T {
        try await selectedAsync(keyPath) { try BusinessModel.decode(T.self, json: JSON(data: $0, options: .fragmentsAllowed)) }
    }

    /// 通过 init(json:) 严格读取单个值。在后台解析，主队列交付成功或失败。
    /// Parses one model in the background and delivers success or failure on the main queue.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - keyPath: 相对于业务根节点的点分路径，数组从 0 开始，nil 选择根节点。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前调用的失败回调。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前结果。 The same result for chaining additional readers.
    @discardableResult
    func model<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil,
                success: @escaping @MainActor @Sendable (T) -> Void, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try BusinessModel.decode(T.self, json: JSON(data: $0, options: .fragmentsAllowed)) },
                 success: .callback(success), failure: failure)
    }

    /// 通过 init(json:) 严格读取数组，任一元素失败即报错。路径相对于业务数据，支持点分字段与数组下标。
    /// Parses every selected element with `init(json:)`. Any invalid element fails the array.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - keyPath: 相对于业务根节点的点分路径，数组从 0 开始，nil 选择根节点。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    /// - Throws: 请求、路径或模型转换失败时抛出 CryoFailure。 A request or decoding failure, or a cancellation error.
    /// - Returns: 解析后的数组。 The resulting array of models.
    func models<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> [T] {
        try await selectedAsync(keyPath) { try BusinessModel.array(T.self, data: $0) }
    }

    /// 通过 init(json:) 严格读取数组，任一元素失败即报错。在后台解析，主队列交付成功或失败。
    /// Parses the entire array in the background and reports any invalid element on the main queue.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - keyPath: 相对于业务根节点的点分路径，数组从 0 开始，nil 选择根节点。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前调用的失败回调。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前结果。 The same result for chaining additional readers.
    @discardableResult
    func models<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil,
                success: @escaping @MainActor @Sendable ([T]) -> Void, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try BusinessModel.array(T.self, data: $0) },
                 success: .callback(success), failure: failure)
    }

    /// 双协议模型优先使用 Decodable 解码单个值。路径相对于业务数据，支持点分字段与数组下标。
    /// Prefers Decodable for a model conforming to both protocols. Paths start at the extracted root.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - keyPath: 相对于业务根节点的点分路径，数组从 0 开始，nil 选择根节点。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    /// - Throws: 请求、路径或模型转换失败时抛出 CryoFailure。 A request or decoding failure, or a cancellation error.
    /// - Returns: 解析后的值。 The decoded value.
    func model<T: Decodable & CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> T {
        try await selectedAsync(keyPath) { try JSONDecoder().decode(T.self, from: $0) }
    }

    /// 双协议模型优先使用 Decodable 解码单个值。在后台解析，主队列交付成功或失败。
    /// Prefers Decodable for dual conformance and delivers the result on the main queue.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - keyPath: 相对于业务根节点的点分路径，数组从 0 开始，nil 选择根节点。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前调用的失败回调。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前结果。 The same result for chaining additional readers.
    @discardableResult
    func model<T: Decodable & CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil,
                success: @escaping @MainActor @Sendable (T) -> Void, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try JSONDecoder().decode(T.self, from: $0) },
                 success: .callback(success), failure: failure)
    }

    /// 双协议模型优先使用 Decodable 解码数组，任一元素失败即报错。路径相对于业务数据，支持点分字段与数组下标。
    /// Prefers Decodable for dual conformance. Any invalid element fails the entire array.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - keyPath: 相对于业务根节点的点分路径，数组从 0 开始，nil 选择根节点。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    /// - Throws: 请求、路径或模型转换失败时抛出 CryoFailure。 A request or decoding failure, or a cancellation error.
    /// - Returns: 解析后的数组。 The resulting array of models.
    func models<T: Decodable & CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> [T] {
        try await selectedAsync(keyPath) { try JSONDecoder().decode([T].self, from: $0) }
    }

    /// 双协议模型优先使用 Decodable 解码数组，任一元素失败即报错。在后台解析，主队列交付成功或失败。
    /// Decodes the entire array with Decodable and delivers success or failure on the main queue.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - keyPath: 相对于业务根节点的点分路径，数组从 0 开始，nil 选择根节点。 Dot-separated path relative to extracted data. Nil selects the root. Arrays start at zero.
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前调用的失败回调。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前结果。 The same result for chaining additional readers.
    @discardableResult
    func models<T: Decodable & CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil,
                success: @escaping @MainActor @Sendable ([T]) -> Void, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try JSONDecoder().decode([T].self, from: $0) },
                 success: .callback(success), failure: failure)
    }
}
