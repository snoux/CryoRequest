import Foundation
import SwiftyJSON

/// 从业务数据的根节点开始逐段访问对象或数组。不存在的字段和显式 null 分开处理。
enum BusinessPath {
    /// 返回选中节点的 JSON 编码，字符串保留引号。nil 路径直接返回提取后的原字节。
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
    /// - Parameters:
    ///   - keyPath: 相对提取结果的点分路径，如 list.0.name。nil 原样返回业务数据。
    ///   - success: 收到 Data。选中字符串时包含 JSON 引号。
    ///   - failure: HTTP、业务、路径或编码失败，缺失路径为 decoding。
    /// - Returns: 当前请求，可继续注册其他回调。
    @discardableResult
    func data(keyPath: String? = nil, success: @escaping @MainActor @Sendable (Data) -> Void,
                       failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { $0 }, success: .callback(success), failure: failure)
    }

    /// 返回提取后的业务字节，指定路径时返回选中节点的 JSON 编码。
    /// - Parameter keyPath: 从 extractData 输出开始的点分路径，nil 保留原字节。
    /// - Throws: 请求、业务或路径失败抛出 CryoFailure，取消时抛出 CancellationError。
    func data(keyPath: String? = nil) async throws -> Data {
        try await selectedAsync(keyPath) { $0 }
    }

    /// 从 extractData 的结果读取一个 JSON 节点。完整响应使用 fullJSON()。
    /// - Parameters:
    ///   - keyPath: 业务路径，如 list.0，显式 nil 表示整个提取结果。
    ///   - success: 选中的 JSON，支持对象、数组和标量。
    ///   - failure: 请求或解析失败时收到的统一错误。
    /// - Returns: 当前请求。
    @discardableResult
    func json(keyPath: String? = nil, success: @escaping @MainActor @Sendable (JSON) -> Void,
                       failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try JSON(data: $0, options: .fragmentsAllowed) }, success: .callback(success), failure: failure)
    }

    /// 读取业务 JSON。完整响应使用 fullJSON()。
    /// - Parameter keyPath: 从 extractData 输出开始的路径，显式 nil 表示整个业务结果。
    /// - Throws: 请求或解析失败抛出 CryoFailure，取消时抛出 CancellationError。
    func json(keyPath: String? = nil) async throws -> sending JSON {
        try await selectedAsync(keyPath) { try JSON(data: $0, options: .fragmentsAllowed) }
    }

    /// 校验业务成功后，从 extractData 输出中选取节点并解码为单个值。
    /// - Parameters:
    ///   - type: 目标类型，需与选中节点的结构一致。
    ///   - keyPath: 点分路径，数组下标从 0 开始。nil 表示提取结果本身。
    ///   - success: 解码成功后收到的单个值。
    ///   - failure: 请求、路径缺失或类型不匹配时收到的统一错误。
    /// - Returns: 当前请求。
    @discardableResult
    func model<T: Decodable & Sendable>(_ type: T.Type, keyPath: String? = nil, success: @escaping @MainActor @Sendable (T) -> Void,
                       failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try JSONDecoder().decode(T.self, from: $0) }, success: .callback(success), failure: failure)
    }

    /// 从业务数据中的指定节点解码单个值。路径缺失不会被当作空结果。
    /// - Parameters:
    ///   - type: 目标类型。
    ///   - keyPath: 相对 extractData 结果的点分路径，nil 使用整个业务结果。
    /// - Returns: 解码后的单个值。
    /// - Throws: 请求或解析失败抛出 CryoFailure，取消时抛出 CancellationError。
    func model<T: Decodable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> T {
        try await selectedAsync(keyPath) { try JSONDecoder().decode(T.self, from: $0) }
    }

    /// 校验业务成功后，从 extractData 输出中选取节点并解码为数组。
    /// - Parameters:
    ///   - type: 数组元素类型，需与选中节点的元素结构一致。
    ///   - keyPath: 点分路径，数组下标从 0 开始。nil 表示提取结果本身。
    ///   - success: 解码成功后收到的数组。
    ///   - failure: 请求、路径缺失或类型不匹配时收到的统一错误。
    /// - Returns: 当前请求。
    @discardableResult
    func models<T: Decodable & Sendable>(_ type: T.Type, keyPath: String? = nil, success: @escaping @MainActor @Sendable ([T]) -> Void,
                       failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try JSONDecoder().decode([T].self, from: $0) }, success: .callback(success), failure: failure)
    }

    /// 从业务数据中的指定节点解码数组。路径缺失不会被当作空结果。
    /// - Parameters:
    ///   - type: 数组元素类型。
    ///   - keyPath: 相对 extractData 结果的点分路径，nil 使用整个业务结果。
    /// - Returns: 解码后的数组。
    /// - Throws: 请求或解析失败抛出 CryoFailure，取消时抛出 CancellationError。
    func models<T: Decodable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> [T] {
        try await selectedAsync(keyPath) { try JSONDecoder().decode([T].self, from: $0) }
    }

    /// 先选择业务节点，再在同一后台队列转换模型，主队列交付结果。
    private func selected<T>(_ path: String?, transform: @escaping @Sendable (Data) throws -> sending T,
                             success: Delivery<T>, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void) -> Self {
        handleInterceptedResponse(completeData: false, path: path, transform: {
            try transform(BusinessPath.select($0, path: path))
        }, transformErrorMessage: { $0.localizedDescription }, success: success, failure: failure)
        return self
    }

    /// 复用回调路径，在等待者取消时只释放自己的读取。
    private func selectedAsync<T>(_ path: String?, transform: @escaping @Sendable (Data) throws -> sending T) async throws -> sending T {
        try await awaitResponse { continuation in
            _ = selected(path, transform: transform, success: .waiter(continuation),
                         failure: { continuation.finish(throwing: $0) })
        }
    }
}

/// 新模型入口严格检查数组形状和每个元素，旧接口仍保留过滤行为。
enum BusinessModel {
    /// 解析单个手动模型，拒绝初始化失败的值。
    static func decode<T: CryoJSONParseable & Sendable>(_ type: T.Type, json: JSON) throws -> T {
        guard let model = T(json: json) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "无法构造 \(T.self)"))
        }
        return model
    }

    /// 只有实际空数组才返回空集合，坏元素不会被静默跳过。
    static func array<T: CryoJSONParseable & Sendable>(_ type: T.Type, data: Data) throws -> [T] {
        guard let list = try JSON(data: data, options: .fragmentsAllowed).array else {
            throw DecodingError.typeMismatch([T].self, .init(codingPath: [], debugDescription: "需要数组"))
        }
        return try list.map { try decode(type, json: $0) }
    }
}

public extension CryoResult {
    /// 校验 HTTP 和业务码后在后台转换业务 JSON。可选结果 nil 是成功值。
    /// - Throws: 请求失败或转换抛错时抛出 CryoFailure，取消时抛出 CancellationError。
    func map<T: Sendable>(_ transform: @escaping @Sendable (JSON) throws -> T) async throws -> T {
        try await selectedAsync(nil) { try transform(JSON(data: $0, options: .fragmentsAllowed)) }
    }

    /// 在后台转换业务 JSON，在主队列交付结果。转换抛错只影响本次读取。
    /// - Returns: 当前结果，可继续注册其他读取。
    @discardableResult
    func map<T: Sendable>(_ transform: @escaping @Sendable (JSON) throws -> T, success: @escaping @MainActor @Sendable (T) -> Void,
                failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(nil, transform: { try transform(JSON(data: $0, options: .fragmentsAllowed)) },
                 success: .callback(success), failure: failure)
    }

    /// 仅校验 HTTP 和业务成功条件，不提取 data。无正文 204 可使用 .raw 规则。
    /// - Throws: 非成功 HTTP、业务失败或要求业务校验却缺少正文时抛错。
    func success() async throws {
        try await awaitResponse { continuation in
            success({ continuation.yield(()) }, failure: { continuation.finish(throwing: $0) })
        }
    }

    /// 仅确认操作结果，在主队列通知。业务数据缺失或为 null 不影响已通过的校验。
    /// - Returns: 当前结果。
    @discardableResult
    func success(_ completed: @escaping @MainActor @Sendable () -> Void, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        handleInterceptedResponse(completeData: true, transform: { _ in () },
                                  transformErrorMessage: { $0.localizedDescription },
                                  success: .callback { _ in completed() }, failure: failure)
        return self
    }

    /// 通过 init(json:) 严格读取单个值。路径相对于业务数据，支持点分字段与数组下标。
    /// - Throws: 请求、路径或模型转换失败时抛出 CryoFailure。
    func model<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> T {
        try await selectedAsync(keyPath) { try BusinessModel.decode(T.self, json: JSON(data: $0, options: .fragmentsAllowed)) }
    }

    /// 通过 init(json:) 严格读取单个值。在后台解析，主队列交付成功或失败。
    /// - Returns: 当前结果。
    @discardableResult
    func model<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil,
                success: @escaping @MainActor @Sendable (T) -> Void, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try BusinessModel.decode(T.self, json: JSON(data: $0, options: .fragmentsAllowed)) },
                 success: .callback(success), failure: failure)
    }

    /// 通过 init(json:) 严格读取数组，任一元素失败即报错。路径相对于业务数据，支持点分字段与数组下标。
    /// - Throws: 请求、路径或模型转换失败时抛出 CryoFailure。
    func models<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> [T] {
        try await selectedAsync(keyPath) { try BusinessModel.array(T.self, data: $0) }
    }

    /// 通过 init(json:) 严格读取数组，任一元素失败即报错。在后台解析，主队列交付成功或失败。
    /// - Returns: 当前结果。
    @discardableResult
    func models<T: CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil,
                success: @escaping @MainActor @Sendable ([T]) -> Void, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try BusinessModel.array(T.self, data: $0) },
                 success: .callback(success), failure: failure)
    }

    /// 双协议模型优先使用 Decodable 解码单个值。路径相对于业务数据，支持点分字段与数组下标。
    /// - Throws: 请求、路径或模型转换失败时抛出 CryoFailure。
    func model<T: Decodable & CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> T {
        try await selectedAsync(keyPath) { try JSONDecoder().decode(T.self, from: $0) }
    }

    /// 双协议模型优先使用 Decodable 解码单个值。在后台解析，主队列交付成功或失败。
    /// - Returns: 当前结果。
    @discardableResult
    func model<T: Decodable & CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil,
                success: @escaping @MainActor @Sendable (T) -> Void, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try JSONDecoder().decode(T.self, from: $0) },
                 success: .callback(success), failure: failure)
    }

    /// 双协议模型优先使用 Decodable 解码数组，任一元素失败即报错。路径相对于业务数据，支持点分字段与数组下标。
    /// - Throws: 请求、路径或模型转换失败时抛出 CryoFailure。
    func models<T: Decodable & CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil) async throws -> [T] {
        try await selectedAsync(keyPath) { try JSONDecoder().decode([T].self, from: $0) }
    }

    /// 双协议模型优先使用 Decodable 解码数组，任一元素失败即报错。在后台解析，主队列交付成功或失败。
    /// - Returns: 当前结果。
    @discardableResult
    func models<T: Decodable & CryoJSONParseable & Sendable>(_ type: T.Type, keyPath: String? = nil,
                success: @escaping @MainActor @Sendable ([T]) -> Void, failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        selected(keyPath, transform: { try JSONDecoder().decode([T].self, from: $0) },
                 success: .callback(success), failure: failure)
    }
}
