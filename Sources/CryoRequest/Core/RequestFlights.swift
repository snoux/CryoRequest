import Alamofire
import Foundation

/// 仅协调同一客户端中正在执行的普通请求，不保存历史响应。
///
/// 需匹配策略、方法、完整地址、超时、请求头、请求体和会话。自定义预处理器、
/// 自定义编码、Session 拦截器或无法识别凭证版本时独立发送，避免误用其他账号的数据。
/// 不影响上传、下载、流式请求及 SSE。
public enum CryoDuplicatePolicy: Sendable, Hashable {
    /// 每次调用独立发送，默认行为。
    case allow
    /// 已有相同请求时，本次读取返回 CryoFailure.Kind.duplicate。不能代替服务端幂等。
    case reject
    /// 多个调用者共用一次网络请求，各自解析响应。建议用于查询接口。
    case share
}

/// 在同步创建请求时读取会话边界，不持有凭证。
final class FlightScope: @unchecked Sendable {
    private let lock = NSLock()
    private var value = UUID()
    var id: UUID { lock.withLock { value } }
    func rotate() { lock.withLock { value = UUID() } }
}

struct FlightKey: Hashable {
    let mode: CryoDuplicatePolicy
    private let url: String
    private let method: String
    private let headers: [String: String]
    private let body: Data?
    private let timeout: TimeInterval
    private let scope: UUID?
    private let authenticated: Bool
    private let cookies: [String: String]

    init?(_ prepared: PreparedRequest, _ endpoint: CryoEndpoint, _ config: CryoRequestConfiguration,
          _ policy: RequestPolicy, _ mode: CryoDuplicatePolicy) {
        // 动态修改请求的代码可能切换租户或凭证，不能按修改前的内容共享。
        guard policy.extra == nil, config.session.interceptor == nil,
              let request = try? prepared.asURLRequest(), let target = request.url,
              request.httpBodyStream == nil else { return nil }
        if case .custom = endpoint.encoding { return nil }
        if let session = endpoint.credentials ?? config.authSession ?? (policy.tokens as? CryoSession) {
            scope = session.flightScope.id
        } else if !policy.sendsToken {
            scope = nil
        } else if type(of: policy.tokens) == CryoDefaultTokenManager.self,
                  let manager = policy.tokens as? CryoDefaultTokenManager {
            scope = manager.flightScope.id
        } else { return nil }
        authenticated = policy.sendsToken
        self.mode = mode
        url = target.absoluteString
        method = request.httpMethod ?? "GET"
        timeout = request.timeoutInterval
        body = request.httpBody
        headers = request.headers.reduce(into: [:]) { $0[$1.name.lowercased()] = $1.value }
        let storage = config.session.session.configuration.httpCookieStorage
        cookies = HTTPCookie.requestHeaderFields(with: storage?.cookies(for: target) ?? [])
    }
}

private struct RejectedRequest: URLRequestConvertible {
    let failure: CryoFailure
    func asURLRequest() throws -> URLRequest { throw failure }
}

/// 一个客户端持有一张在途表。锁内只登记底层任务和订阅，响应解析始终留在锁外。
final class RequestFlights: @unchecked Sendable {
    private final class Entry {
        let request: DataRequest
        let context: RequestAuthenticationContext?
        var subscribers = 0
        init(_ request: DataRequest, _ context: RequestAuthenticationContext?) {
            self.request = request
            self.context = context
        }
    }

    private let lock = NSLock()
    private var entries: [FlightKey: Entry] = [:]

    func join(_ key: FlightKey, policy: RequestPolicy, session: Session,
              logging: CryoLogConfiguration, start: () -> DataRequest) -> CryoResult {
        lock.lock()
        defer { lock.unlock() }
        let entry: Entry
        if let active = entries[key], !active.request.isCancelled, !active.request.isFinished {
            if key.mode == .reject {
                let failure = CryoFailure(kind: .duplicate, message: "相同请求正在处理中")
                let rejected = session.request(RejectedRequest(failure: failure))
                if !session.startRequestsImmediately { rejected.resume() }
                return CryoResult(request: rejected, session: session, logging: logging,
                                  interceptor: policy.response, rejection: failure)
            }
            entry = active
        } else {
            entry = Entry(start(), policy.context)
            entries[key] = entry
            entry.request.response(queue: .global()) { [weak self, weak entry] _ in
                guard let self, let entry else { return }
                self.lock.withLock {
                    if self.entries[key] === entry { self.entries[key] = nil }
                }
            }
        }
        entry.subscribers += 1
        let ticket = FlightTicket { [weak entry] cancelled in
            guard let entry else { return }
            let stop = self.lock.withLock {
                entry.subscribers -= 1
                guard cancelled, entry.subscribers == 0, self.entries[key] === entry else { return false }
                self.entries[key] = nil
                return true
            }
            if stop { entry.request.cancel() }
        }
        return CryoResult(request: entry.request, session: session, logging: logging,
                          interceptor: policy.response, authenticationContext: entry.context, ticket: ticket)
    }
}

/// 每次 request 调用独立持有一张订阅票，多个读取操作共享该票。
final class FlightTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var listeners: [UUID: () -> Void] = [:]
    private var release: ((Bool) -> Void)?
    init(_ release: @escaping (Bool) -> Void) { self.release = release }
    // Alamofire 的响应回调和取消通知都在主队列交付，只有一方能取走订阅。
    func observe(_ callback: @escaping () -> Void) -> UUID {
        let id = UUID()
        let stopped = lock.withLock {
            guard release != nil else { return true }
            listeners[id] = callback
            return false
        }
        if stopped { DispatchQueue.main.async { callback() } }
        return id
    }

    func finish(_ id: UUID) -> Bool {
        lock.withLock { listeners.removeValue(forKey: id) != nil }
    }

    func cancel() {
        lock.lock()
        let action = release
        release = nil
        let callbacks = listeners
        listeners.removeAll()
        lock.unlock()
        action?(true)
        DispatchQueue.main.async { callbacks.values.forEach { $0() } }
    }
    deinit { release?(false) }
}
