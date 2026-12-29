import Foundation
import Alamofire


// MARK: - 自定义 ParameterEncoding / Custom parameter encoding

/// `CryoCustomParameterEncoding` 允许您定义和使用自定义的参数编码逻辑。
/// Bridges a custom parameter encoder to Alamofire.
///
/// 一般请求请直接使用 ``CryoParameterEncoding``。
/// Use `CryoParameterEncoding` for standard requests.
public struct CryoCustomParameterEncoding: ParameterEncoding {
    /// 编码闭包，定义了如何将 `URLRequestConvertible` 和 `Parameters` 转换为 `URLRequest`。
    /// Build a URLRequest from a convertible request and its parameters.
    private let encodingClosure: @Sendable (any URLRequestConvertible, Parameters?) throws -> URLRequest

    /// 初始化 `CryoCustomParameterEncoding` 实例。
    /// Stores the supplied encoding closure.
    ///
    /// - Parameter encoding: 接收原始请求和可选参数字典，返回编码后的请求，抛错时停止发送。 Receives a request and optional fields. Return the encoded request or throw to stop sending.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let myCustomEncoding = CryoCustomParameterEncoding { urlRequest, parameters in
    ///     var request = try urlRequest.asURLRequest()
    ///     // 将文本写入请求体。 Send the text as a plain body.
    ///     request.httpBody = (parameters?["text"] as? String).map { Data($0.utf8) }
    ///     request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
    ///     return request
    /// }
    /// ```
    public init(encoding: @escaping @Sendable (any URLRequestConvertible, Parameters?) throws -> URLRequest) {
        self.encodingClosure = encoding
    }

    /// 执行参数编码。
    /// Applies the custom encoder to the outgoing request.
    ///
    /// - Parameters:
    ///   - urlRequest: 待编码的 `URLRequestConvertible` 实例。 Request to encode.
    ///   - parameters: 可选的参数字典，包含要编码到请求中的数据。 Values encoded according to the endpoint policy.
    ///
    /// - Returns: 经过编码后的 `URLRequest` 实例。 The encoded URL request.
    ///
    /// - Throws: 如果编码过程中发生错误，则抛出相应的 `Error`。 The error raised by the custom encoder.
    public func encode(_ urlRequest: any URLRequestConvertible, with parameters: Parameters?) throws -> URLRequest {
        return try encodingClosure(urlRequest, parameters)
    }
}
