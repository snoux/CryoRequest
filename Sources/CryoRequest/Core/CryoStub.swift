import Foundation
import Alamofire
import os

/// 普通请求的模拟响应。仅在 Debug 构建显式开启后生效。
/// A simulated ordinary response available only when explicitly enabled in Debug builds.
public struct CryoStub: Sendable {
    /// HTTP 响应体或模拟的网络错误。
    fileprivate let payload: Result<Data, URLError>
    /// 模拟 HTTP 状态码。
    fileprivate let status: Int
    /// 提交给模拟会话前的可取消等待时间。
    let delay: Duration

    /// 返回原始 JSON 文本，默认 HTTP 200，无延迟。无效 JSON 仍走正常解析错误流程。
    /// Simulates raw JSON with HTTP 200 and no delay by default. Invalid JSON follows normal parsing rules.
    ///
    /// - Parameters:
    ///   - text: 模拟响应原文。 Raw simulated response text.
    ///   - status: 模拟 HTTP 状态码。 Simulated HTTP status.
    ///   - delay: 可取消的等待时间。 Cancellable delay before delivery.
    /// - Returns: 模拟响应配置。 A stub to assign to an endpoint.
    public static func json(_ text: String, status: Int = 200, delay: Duration = .zero) -> Self {
        Self(payload: .success(Data(text.utf8)), status: status, delay: delay)
    }

    /// 模拟 URL 加载失败，例如 .timedOut。
    /// Simulates a URL loading failure such as a timeout.
    ///
    /// - Parameters:
    ///   - code: 模拟的网络错误码。 URL loading error to simulate.
    ///   - delay: 可取消的等待时间。 Cancellable delay before delivery.
    /// - Returns: 模拟响应配置。 A stub to assign to an endpoint.
    public static func error(_ code: URLError.Code, delay: Duration = .zero) -> Self {
        Self(payload: .failure(URLError(code)), status: 0, delay: delay)
    }
}

#if DEBUG
/// 仅拦截专用会话。随机标识隔离同一 URL 的不同模拟响应。
final class StubProtocol: URLProtocol, @unchecked Sendable {
    /// 专用会话不使用共享缓存、Cookie 或凭据。
    static let session: Session = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return Session(configuration: config)
    }()

    /// 响应仅保留到请求结束，取消和验证失败也会清理。
    private static let pending = OSAllocatedUnfairLock(initialState: [String: CryoStub]())
    /// 仅模拟会话使用的匹配标识。
    private static let header = "X-Cryo-Stub-ID"

    /// 直接使用预处理后的请求，避免重复签名或触发真实的凭证重试。
    static func start(_ stub: CryoStub, request: URLRequest) -> DataRequest {
        let id = UUID().uuidString
        pending.withLock { $0[id] = stub }
        var input = request
        input.setValue(id, forHTTPHeaderField: header)
        return session.request(input).validate().response(queue: .global()) { _ in
            pending.withLock { $0[id] = nil }
        }.resume()
    }

    /// 所有请求都在本地结束，匹配失败时禁止回退到网络。
    override class func canInit(with request: URLRequest) -> Bool { true }
    /// 保持已编码的 URL 不变。
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    /// 同步发送模拟结果，让 Alamofire 执行原有状态码校验。
    override func startLoading() {
        guard let id = request.value(forHTTPHeaderField: Self.header),
              let stub = Self.pending.withLock({ $0[id] }), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        switch stub.payload {
        case .failure(let error): client?.urlProtocol(self, didFailWithError: error)
        case .success(let data):
            guard let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: nil,
                                                 headerFields: ["Content-Type": "application/json"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    /// 延迟由准备任务负责，此处无异步任务需要停止。
    override func stopLoading() {}
}
#endif
