import Foundation
import SwiftyJSON

// MARK: - 响应结构配置协议 / Response structure protocol

/// `CryoResponseConfigurable` 响应结构配置协议。
/// Defines business validation and extraction rules.
///
/// 用户可通过闭包或自定义类型，声明响应是否成功、如何提取业务数据、失败时如何提取业务失败原因。
/// Use closures or a custom type to check success, extract data and read error messages.
///
/// - Note:
///   - 在 `CryoDefaultInterceptor` 中，网络层错误（AFError/URLError）与 HTTP 非 2xx 会先返回失败，
///     仅在 HTTP 2xx 且可解析 JSON 时才进入 `isSuccess` 和 `extractData`。 Only valid JSON in a 2xx response reaches the business checks after transport validation.
///   - 非 2xx 的 JSON 正文也会用于提取失败文案和业务码。 Non-2xx JSON bodies can also supply error messages and business codes.
public protocol CryoResponseConfigurable: Sendable {
    /// 判断响应是否成功
    /// Tests whether a response represents business success.
    ///
    /// - Note:
    ///   - 仅用于业务层成功判断，不负责网络层成功判断。 Checks business status after transport validation.
    /// - Parameter json: 待处理的 JSON。 JSON value to inspect.
    /// - Returns: 是否通过业务校验。 True if business validation succeeds.
    func isSuccess(json: JSON) -> Bool

    /// 指定业务模型解析的起点。HTTP 与业务校验成功后调用，先于单次请求的 keyPath。
    /// Selects the data root after validation and before applying a reader's key path.
    ///
    /// 例如完整响应为 `{"code":200,"data":{"list":[]}}`，返回 data 对象编码后的
    /// `.success(bytes)` 时，bytes 表示 `{"list":[]}`，后续路径应写 `list`。
    /// - Parameters:
    ///   - json: 从完整响应体解析出的根 JSON，可访问 code 和 data 等同级字段。 JSON value to inspect.
    ///   - originalData: 完整响应体的原始字节，未经过字段选择或重新编码。 Original response body before extraction.
    /// - Returns: .success 输出供局部选择和解码的字节。默认返回原字节。 Extracted business bytes or a failure.
    ///   .failure 终止解析并进入失败处理。完整响应接口跳过此步骤。
    func extractData(from json: JSON, originalData: Data) -> Result<Data, Error>

    /// 业务失败时从响应中提取错误原因（可选）。
    /// Extracts a business failure message if available.
    ///
    /// - Note:
    ///   - 在业务判定失败时调用。绑定会话时也用于非 2xx 的 JSON 正文。 Called on business failure and, with a session, for non-2xx JSON responses.
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 业务错误提示，缺失时为 nil。 The business error message if available.
    func extractFailureReason(from json: JSON, originalData: Data) -> String?

    /// 失败时从响应中提取业务错误码（可选）。
    /// Extracts a business error code if available.
    ///
    /// - Note:
    ///   - 在业务判定失败时调用。绑定会话时也用于非 2xx 的 JSON 正文。 Called on business failure and, with a session, for non-2xx JSON responses.
    ///   - 该错误码会保存到 ``CryoFailure/businessCode``，便于全局处理登录失效等业务状态。 The code is available in CryoFailure.businessCode for global handling.
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 业务错误码，缺失时为 nil。 The business code if available.
    func extractBusinessCode(from json: JSON, originalData: Data) -> Int?
}

// MARK: - 协议扩展：提供默认实现 / Default implementations
public extension CryoResponseConfigurable {
    /// 默认实现：业务层默认成功（网络层成功由 `CryoDefaultInterceptor` 先行判断）
    /// Accepts business results by default. HTTP validation is separate.
    ///
    /// - Parameter json: 待处理的 JSON。 JSON value to inspect.
    /// - Returns: 是否通过业务校验。 True if business validation succeeds.
    func isSuccess(json: JSON) -> Bool {
        true
    }

    /// 默认实现：直接返回完整原始数据
    /// Preserves the original bytes by default.
    ///
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 业务数据或错误。 Extracted business bytes or a failure.
    func extractData(from json: JSON, originalData: Data) -> Result<Data, Error> {
        .success(originalData)
    }

    /// 默认实现：自动提取常见业务失败字段，提取失败返回 `nil`。
    /// Looks for common error message fields and returns nil if absent.
    ///
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 业务错误提示，缺失时为 nil。 The business error message if available.
    func extractFailureReason(from json: JSON, originalData: Data) -> String? {
        let commonKeys = ["message", "msg", "error", "reason", "detail"]
        for key in commonKeys {
            let value = json[key]
            if let text = value.string, !text.isEmpty {
                return text
            }
        }
        return nil
    }

    /// 默认实现：尝试读取常见的 `code` 字段。
    /// Looks for a top-level `code` by default.
    ///
    /// - Parameters:
    ///   - json: 待处理的 JSON。 JSON value to inspect.
    ///   - originalData: 原始响应体。 Original response body before extraction.
    /// - Returns: 业务错误码，缺失时为 nil。 The business code if available.
    func extractBusinessCode(from json: JSON, originalData: Data) -> Int? {
        json["code"].int
    }
}
