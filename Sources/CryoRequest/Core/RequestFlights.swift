import os
import Alamofire
import Foundation

/// 仅协调同一客户端中正在执行的普通请求，不保存历史响应。
/// Coordinates matching in-flight requests on one client. Completed responses are never cached.
///
/// 需匹配策略、方法、完整地址、超时、请求头、请求体和会话。预处理后比较，
/// 自定义编码、Session 拦截器或无法识别凭证版本时独立发送，避免误用其他账号的数据。
/// 不影响上传、下载、流式请求及 SSE。
public enum CryoDuplicatePolicy: Sendable, Hashable {
    /// 每次调用独立发送，默认行为。
    /// Sends each call independently. This is the default.
    case allow
    /// 已有相同请求时，本次读取返回 CryoFailure.Kind.duplicate。不能代替服务端幂等。
    /// Fails the later matching call with a duplicate error. Server-side idempotency is still required.
    case reject
    /// 多个调用者共用一次网络请求，各自解析响应。建议用于查询接口。
    /// Shares one transfer and lets each caller decode independently.
    case share
}

/// 在同步创建请求时读取会话边界，不持有凭证。
final class FlightScope: Sendable {
    /// 同步读取的账号版本，切换账号时一次替换。
    private let value = OSAllocatedUnfairLock(initialState: UUID())
    /// 当前账号的进程内标识。
    var id: UUID { value.withLock { $0 } }
    /// 使旧队列和在途登记与新会话隔离。
    func rotate() { value.withLock { $0 = UUID() } }
}

/// 只在传输期间持有最终请求的比较值，不写入日志。
struct FlightKey: Hashable {
    /// 不合并不同的重复策略。
    let mode: CryoDuplicatePolicy
    /// 含完整查询参数及顺序的地址。
    private let url: String
    /// 适配后的 HTTP 方法。
    private let method: String
    /// 仅名称不区分大小写，值保持原样。
    private let headers: [String: String]
    /// 比较编码后的实际字节。
    private let body: Data?
    /// 不同超时分别发送。
    private let timeout: TimeInterval
    /// 登录版本，防止账号切换后复用。
    private let scope: UUID?
    /// 即使版本未知也不跨认证上下文共享。
    private let revision: UUID?
    /// 即使当前无凭证也区分是否允许携带。
    private let authenticated: Bool
    /// 比较目标地址可用的 Cookie。
    private let cookies: [String: String]
    /// 区分手动与自动携带 Cookie 的请求。
    private let handlesCookies: Bool
    /// 避免不同缓存策略共用一次传输。
    private let cachePolicy: URLRequest.CachePolicy
    /// 动态适配器可能改变网络条件，避免共享给禁止蜂窝或受限网络的调用者。
    private let cellular: Bool
    /// 是否允许高成本网络。
    private let expensive: Bool
    /// 是否允许低数据模式。
    private let constrained: Bool

    /// 底层仍能改变内容或无法识别凭证来源时返回 nil，独立发送。
    init?(_ request: URLRequest, _ endpoint: CryoEndpoint, _ config: CryoRequestConfiguration,
          _ policy: RequestPolicy, _ mode: CryoDuplicatePolicy) {
        guard mode != .allow, config.session.interceptor == nil, let target = request.url,
              request.httpBodyStream == nil, !policy.sendsToken || policy.generation != nil else { return nil }
        if case .custom = endpoint.encoding { return nil }
        scope = policy.generation
        revision = policy.context?.revision
        authenticated = policy.sendsToken
        self.mode = mode
        url = target.absoluteString
        method = request.httpMethod ?? "GET"
        timeout = request.timeoutInterval
        body = request.httpBody
        headers = request.headers.reduce(into: [:]) { $0[$1.name.lowercased()] = $1.value }
        handlesCookies = request.httpShouldHandleCookies
        cachePolicy = request.cachePolicy
        cellular = request.allowsCellularAccess
        expensive = request.allowsExpensiveNetworkAccess
        constrained = request.allowsConstrainedNetworkAccess
        let storage = config.session.session.configuration.httpCookieStorage
        cookies = HTTPCookie.requestHeaderFields(with: storage?.cookies(for: target) ?? [])
    }
}

/// 传输级状态。多个读取共享通知记录，不保存解析结果。
final class RequestTransfer: Sendable {
    /// Alamofire 实际执行的请求。
    let request: DataRequest
    /// 由首个请求负责刷新和凭证版本检查。
    let context: RequestAuthenticationContext?
    /// 同一次传输的日志与失败通知记录。
    private struct Notifications: Sendable {
        /// 已经通知的处理器与错误组合。
        var notified = Set<String>()
        /// 是否已经输出完整响应日志。
        var logged = false
    }
    /// 多个读取者共用一次通知判断。
    private let notifications = OSAllocatedUnfairLock(initialState: Notifications())
    /// 是否由在途表管理。独立请求保留原有的取消通知规则。
    let coordinated: Bool

    /// 绑定传输与实际使用的认证上下文。
    init(_ request: DataRequest, _ context: RequestAuthenticationContext?, coordinated: Bool = false) {
        self.request = request
        self.context = context
        self.coordinated = coordinated
    }

    /// 每种公共错误向同一个处理器报告一次。局部解码失败沿用逐次提示。
    func shouldNotify(_ handler: UUID?, _ failure: CryoFailure) -> Bool {
        guard let handler else { return false }
        guard failure.kind != .decoding else { return true }
        let key = "\(handler)/\(failure.kind.rawValue)/\(failure.statusCode ?? 0)/\(failure.businessCode ?? 0)"
        return notifications.withLock { $0.notified.insert(key).inserted }
    }

    /// 日志等级过滤后再争用完整输出资格。
    func claimLog() -> Bool {
        notifications.withLock {
            guard !$0.logged else { return false }
            $0.logged = true
            return true
        }
    }
}

/// 客户端独立的在途表。锁内原子登记，解析和用户回调均在锁外执行。
final class RequestFlights: Sendable {
    /// 相同请求再次发送时会生成新登记，旧订阅不能取消新的传输。
    private final class Registration: Sendable {
        /// 按准备后的请求定位在途条目。
        let key: FlightKey
        /// 共享者实际使用的传输。
        let transfer: RequestTransfer

        /// 只在首次登记时创建，后续共享者复用同一实例。
        init(_ key: FlightKey, _ transfer: RequestTransfer) {
            self.key = key
            self.transfer = transfer
        }
    }

    /// 仅在传输结束前保留订阅数。
    private struct Entry: Sendable {
        /// 在途表移除条目后，订阅者无需继续持有请求比较值。
        let registration: Registration
        /// 创建者占一份，显式取消和释放只扣一次。
        var subscribers = 1
    }
    /// 传输与订阅数一起更新，取消不会操作已经被替换的传输。
    private let entries = OSAllocatedUnfairLock(initialState: [FlightKey: Entry]())

    /// 按准备后的内容加入或新建传输。拒绝时不构造占位请求。
    func join(_ key: FlightKey?, policy: RequestPolicy, start: @Sendable () -> DataRequest) throws -> RequestBinding {
        guard let key else { return RequestBinding(start(), policy.context) }
        let registration = try entries.withLock { entries -> Registration in
            if var entry = entries[key],
               !entry.registration.transfer.request.isCancelled, !entry.registration.transfer.request.isFinished {
                guard key.mode != .reject else { throw CryoFailure(kind: .duplicate, message: "相同请求正在处理中") }
                entry.subscribers += 1
                entries[key] = entry
                return entry.registration
            }
            let transfer = RequestTransfer(start(), policy.context, coordinated: true)
            let registration = Registration(key, transfer)
            entries[key] = Entry(registration: registration)
            transfer.request.response(queue: .global()) { [weak self, weak registration] _ in
                guard let registration else { return }
                self?.entries.withLock { entries in
                    if entries[registration.key]?.registration === registration { entries[registration.key] = nil }
                }
            }
            return registration
        }
        // 按键查找，无需遍历其他请求。弱引用避免结果长期持有比较用的请求体和凭证。
        return RequestBinding(registration.transfer) { [weak registration] cancelled in
            guard let registration else { return }
            let stop = self.entries.withLock { entries in
                guard let index = entries.index(forKey: registration.key),
                      entries.values[index].registration === registration else { return false }
                entries.values[index].subscribers -= 1
                guard cancelled, entries.values[index].subscribers == 0 else { return false }
                entries.remove(at: index)
                return true
            }
            if stop { registration.transfer.request.cancel() }
        }
    }
}

/// 一次公开调用持有一份订阅。未读取就释放时保持自动启动语义。
final class RequestBinding: Sendable {
    /// 当前订阅使用的实际传输。
    let transfer: RequestTransfer
    /// 防止主动取消与释放重复减计数。
    private let release: OSAllocatedUnfairLock<(@Sendable (Bool) -> Void)?>

    /// 独立传输只在明确取消时停止。
    convenience init(_ request: DataRequest, _ context: RequestAuthenticationContext?) {
        self.init(RequestTransfer(request, context)) { if $0 { request.cancel() } }
    }

    /// 用在途表提供的函数释放共享订阅。
    init(_ transfer: RequestTransfer, release: @escaping @Sendable (Bool) -> Void) {
        self.transfer = transfer
        self.release = OSAllocatedUnfairLock(initialState: release)
    }

    /// 仅由所属结果首次取消时调用。
    func cancel() {
        let callback = release.withLock { action in
            defer { action = nil }
            return action
        }
        callback?(true)
    }

    deinit { release.withLock { $0 }?(false) }
}

/// 连接同步返回值、异步准备和实际传输。准备失败时没有底层请求。
final class RequestHandle: Sendable {
    /// 准备完成后交付真实请求或准备错误。
    typealias Ready = @Sendable (Result<RequestBinding, CryoFailure>) -> Void
    /// 读取者的主执行器取消通知。
    private typealias Listener = @MainActor @Sendable () -> Void

    /// 所有读写在同一把锁内完成，唤醒等候者和执行回调均在锁外。
    private struct State: Sendable {
        /// 准备失败的公共提示是否已发送。
        var preparationNotified = false
        /// 已经确定的准备结果，供后加入的读取者复用。
        var outcome: Result<RequestBinding, CryoFailure>?
        /// 准备结束或取消后统一唤醒的读取者。
        var pending: [Ready] = []
        /// 按订阅编号领取交付权，取消与正常结果只交付其一。
        var listeners: [UUID: Listener] = [:]
        /// 取消时一并终止的预处理任务。
        var preparation: Task<Void, Never>?
        /// 已经取消时禁止继续提交请求。
        var stopped = false
    }
    /// 保护准备、提交与取消之间的状态转换。
    private let state: OSAllocatedUnfairLock<State>

    /// 同一次准备失败可能被多个读取者观察，只通知一次。
    func claimPreparationFailure() -> Bool {
        state.withLock {
            guard !$0.preparationNotified else { return false }
            $0.preparationNotified = true
            return true
        }
    }

    /// 尚未准备好或准备失败时返回 nil。
    var transfer: RequestTransfer? { state.withLock { try? $0.outcome?.get().transfer } }
    /// 在尚无底层请求时也能交付一致的取消原因。
    static let cancelled = CryoFailure(kind: .cancelled, message: "请求已取消")

    /// 可直接绑定已有上传请求，也可稍后异步准备。
    init(_ binding: RequestBinding? = nil) {
        state = OSAllocatedUnfairLock(initialState: State(outcome: binding.map(Result.success)))
    }

    /// 自动启动。准备耗时工作在锁外，只有最终登记与启动在锁内完成。
    func start(_ prepare: @escaping @Sendable () async throws -> @Sendable () throws -> RequestBinding) {
        state.withLock { state in
            state.preparation = Task {
                do {
                    let submit = try await prepare()
                    resolve(submit)
                } catch { resolve { throw error } }
            }
        }
    }

    /// 原子提交准备结果，再唤醒等待者。
    private func resolve(_ submit: @Sendable () throws -> RequestBinding) {
        let ready = state.withLock { state -> ([Ready], Result<RequestBinding, CryoFailure>)? in
            state.preparation = nil
            guard !state.stopped else { return nil }
            let result = Result(catching: submit).mapError { error in
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return Self.cancelled }
                return CryoFailure.wrapping(error, response: nil, responseData: nil)
            }
            state.outcome = result
            defer { state.pending.removeAll() }
            return (state.pending, result)
        }
        if let (callbacks, result) = ready { callbacks.forEach { $0(result) } }
    }

    /// 注册底层请求访问或响应处理，无论准备是否已完成都只调用一次。
    func ready(_ callback: @escaping Ready) {
        let result = state.withLock { state -> Result<RequestBinding, CryoFailure>? in
            if state.stopped { return .failure(Self.cancelled) }
            if state.outcome == nil { state.pending.append(callback) }
            return state.outcome
        }
        if let result { callback(result) }
    }

    /// 订阅取消。已经取消时仍按主队列约定交付。
    func observe(_ callback: @escaping @MainActor @Sendable () -> Void) -> UUID {
        let id = UUID()
        let cancelled = state.withLock {
            if !$0.stopped { $0.listeners[id] = callback }
            return $0.stopped
        }
        if cancelled { DispatchQueue.main.async { callback() } }
        return id
    }

    /// 解析结束时移除订阅，已被取消取走则忽略迟到结果。
    func finish(_ id: UUID) -> Bool { state.withLock { $0.listeners.removeValue(forKey: id) } != nil }

    /// 即使自定义预处理器不响应 Task 取消，也立即结束所有等待者。
    func cancel() {
        let previous = state.withLock { state -> State? in
            guard !state.stopped else { return nil }
            let previous = state
            state.stopped = true
            state.preparation = nil
            state.pending.removeAll()
            state.listeners.removeAll()
            return previous
        }
        guard let previous else { return }
        previous.preparation?.cancel()
        if case .success(let binding) = previous.outcome { binding.cancel() }
        previous.pending.forEach { $0(.failure(Self.cancelled)) }
        let notifications = previous.listeners
        DispatchQueue.main.async { notifications.values.forEach { $0() } }
    }
}
