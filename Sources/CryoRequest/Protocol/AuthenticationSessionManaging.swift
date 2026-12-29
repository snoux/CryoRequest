import os
import Foundation

/// 应用认证状态。
/// The application's authentication state.
public enum CryoAuthenticationState: String, Sendable {
    /// 当前持有有效登录会话。
    /// A login session is active.
    case authenticated

    /// 已开始处理退出，后续并发登录失效事件不应再次执行退出操作。
    /// Logout is in progress. Concurrent expiration events must not start it again.
    case loggingOut

    /// 当前没有有效登录会话。
    /// No active login exists.
    case unauthenticated
}

/// 请求发出时的认证会话快照。
/// Authentication state captured for a request.
public struct CryoAuthenticationSnapshot: Sendable {
    /// 请求发出时的认证状态。
    /// Authentication state at dispatch.
    public let state: CryoAuthenticationState

    /// 当前认证会话的唯一 revision。
    /// Unique revision of the current login.
    ///
    /// revision 只用于相等性比较，不表示大小或先后顺序。登录、退出或切换账号后会生成新的 UUID。
    /// Compare revisions for equality only. Login, logout and account changes generate a new UUID.
    public let revision: UUID

    /// 创建认证会话快照。
    /// Captures authentication state and revision together.
    ///
    /// - Parameters:
    ///   - state: 当前认证状态。 Authentication state at capture.
    ///   - revision: 当前认证会话唯一 revision。 Identifier of the current login.
    public init(state: CryoAuthenticationState, revision: UUID) {
        self.state = state
        self.revision = revision
    }
}

/// 认证会话状态管理协议。
/// Coordinates authentication changes across requests.
///
/// 用户可实现该协议接入自己的账号系统与持久化方案；框架默认实现只维护运行期状态，
/// 不强制使用 Keychain、UserDefaults 或数据库。
/// Supply your own account storage. The default implementation keeps state in memory.
public protocol CryoAuthenticationSessionManaging: Sendable {
    /// 获取当前认证状态与 revision 快照。
    /// Returns current authentication state and revision.
    ///
    /// - Returns: 认证状态与版本快照。 A snapshot of login state and revision.
    func snapshot() async -> CryoAuthenticationSnapshot

    /// 当前请求 revision 仍属于现有登录会话时，原子切换到退出中。
    /// Atomically begins logout only if the request still belongs to this login.
    ///
    /// - Parameter expectedRevision: 请求发出时记录的会话 revision；为 `nil` 时只检查登录状态。 Revision that must still match before logout.
    /// - Returns: 当前调用是否获得执行退出操作的权限。 True if this caller claimed logout.
    func beginLogoutIfCurrent(expectedRevision: UUID?) async -> Bool

    /// 登录成功后切换到已登录状态，并生成新的会话 revision。
    /// Marks a new login and rotates the revision.
    func markAuthenticated() async

    /// 退出完成后切换到未登录状态，并生成新的会话 revision。
    /// Completes logout and rotates the revision.
    func markLoggedOut() async
}

public extension CryoAuthenticationSessionManaging {
    /// 当前失败仍属于现有登录会话时，原子切换到退出中。
    /// Claims logout only for a failure belonging to the current login.
    ///
    /// 这是 ``beginLogoutIfCurrent(expectedRevision:)`` 的便捷封装，会自动使用
    /// ``CryoFailure/authenticationRevision``，适合在 `handleFailure` 中直接调用。
    /// - Parameter failure: 当前请求产生的统一失败信息。 The request failure whose login revision must still match.
    /// - Returns: 当前调用是否获得执行退出操作的权限。 True if this caller claimed logout.
    func beginLogoutIfCurrent(for failure: CryoFailure) async -> Bool {
        await beginLogoutIfCurrent(expectedRevision: failure.authenticationRevision)
    }
}

/// 线程安全的默认认证会话状态管理器。
/// An actor that serializes authentication state changes.
///
/// 该实现通过 Actor 保证 revision 比较和状态切换为原子操作。Token 的持久化仍由用户自己的
/// `CryoTokenManaging` 或账号系统负责。
/// The actor checks the revision and updates state atomically. Your account system or token manager handles persistence.
public actor CryoDefaultAuthenticationSessionManager: CryoAuthenticationSessionManaging {
    /// 当前认证状态。
    /// Current authentication state.
    public private(set) var state: CryoAuthenticationState

    /// 当前认证会话的唯一 revision。
    /// Unique revision of the current login.
    public private(set) var revision: UUID

    /// 创建默认认证会话状态管理器。
    /// Creates a manager with the specified initial state and revision.
    ///
    /// - Parameters:
    ///   - initialState: App 启动时根据持久化 Token 或账号状态恢复的初始状态。 Starting authentication state.
    ///   - initialRevision: 初始会话 revision，默认自动生成 UUID。 Revision assigned to the initial session.
    public init(
        initialState: CryoAuthenticationState = .unauthenticated,
        initialRevision: UUID = UUID()
    ) {
        self.state = initialState
        self.revision = initialRevision
    }

    /// 根据当前是否已登录创建默认认证会话状态管理器。
    /// Selects the initial state from the supplied login flag.
    ///
    /// 适合 App 启动时可以同步判断本地是否存在 Token 或账号信息的场景。
    /// - Parameters:
    ///   - isAuthenticated: 当前是否已登录。 Whether a login is already active.
    ///   - initialRevision: 初始会话 revision，默认自动生成 UUID。 Revision assigned to the initial session.
    public init(
        isAuthenticated: Bool,
        initialRevision: UUID = UUID()
    ) {
        self.state = isAuthenticated ? .authenticated : .unauthenticated
        self.revision = initialRevision
    }

    /// 根据 Token 管理器中的持久化结果恢复默认认证状态管理器。
    /// Restores authentication state from the token manager.
    ///
    /// - Parameter tokenManager: 用户配置的 Token 管理器。 Credential source used to access tokens.
    /// - Returns: 有 Token 时初始为已登录，否则初始为未登录的状态管理器。 A manager initialized from the presence of a stored token.
    public static func restore(
        using tokenManager: CryoTokenManaging
    ) async -> CryoDefaultAuthenticationSessionManager {
        let token = await tokenManager.getToken()
        return CryoDefaultAuthenticationSessionManager(
            initialState: token == nil ? .unauthenticated : .authenticated
        )
    }

    /// 获取当前认证状态与 revision 快照。
    /// Returns the current state and revision together.
    ///
    /// - Returns: 认证状态与版本快照。 A snapshot of login state and revision.
    public func snapshot() -> CryoAuthenticationSnapshot {
        CryoAuthenticationSnapshot(state: state, revision: revision)
    }

    /// 当前 revision 匹配且处于已登录状态时，原子切换到退出中。
    /// Begins logout only when authenticated and the expected revision matches.
    ///
    /// - Parameter expectedRevision: 需要匹配的登录版本。 Revision that must still match before logout.
    /// - Returns: 是否取得退出执行权。 True if this caller claimed logout.
    public func beginLogoutIfCurrent(expectedRevision: UUID?) -> Bool {
        if let expectedRevision, expectedRevision != revision {
            return false
        }
        guard state == .authenticated else {
            return false
        }
        state = .loggingOut
        return true
    }

    /// 登录成功后切换到已登录状态，并生成新的会话 revision。
    /// Marks a new login and rotates the revision.
    public func markAuthenticated() {
        revision = UUID()
        state = .authenticated
    }

    /// 退出完成后切换到未登录状态，并生成新的会话 revision。
    /// Completes logout and rotates the revision.
    public func markLoggedOut() {
        revision = UUID()
        state = .unauthenticated
    }
}

/// 为请求保存认证 revision 的内部线程安全上下文。
/// Thread-safe storage for the request’s authentication revision.
final class RequestAuthenticationContext: Sendable {
    /// 记录一次传输的认证过程，所有订阅复用。
    /// Share authentication history across subscribers to one transfer.
    private struct State: Sendable {
        /// 当前传输是否成功刷新过凭证。
        /// Whether credentials were refreshed successfully.
        var refreshed = false
        /// 首次适配时绑定的登录版本。
        /// Login revision captured at first adaptation.
        var revision: UUID?
        /// 重试决策结束后记录的 HTTP 失败与通知决定。
        /// HTTP failure and notification decision recorded after retry evaluation.
        var finalHTTPFailure: (failure: CryoFailure, consumed: Bool)?
    }
    /// 使适配器和响应处理器可以同步访问同一份记录。
    /// Share a synchronous record between adaptation and response handling.
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// 仅用于标记实际发生过的刷新。
    /// Mark only a refresh that actually happened.
    var didRefresh: Bool { state.withLock { $0.refreshed } }
    /// 刷新成功后设置标记，后续重试保留它。
    /// Preserve the successful refresh flag across retries.
    func markRefreshed() { state.withLock { $0.refreshed = true } }

    /// 记录最终 HTTP 结果，供同一请求的多个响应订阅者复用失效处理决定。
    /// Share the final HTTP outcome and expiry decision across readers.
    func record(_ failure: CryoFailure, consumed: Bool) {
        state.withLock { $0.finalHTTPFailure = (failure, consumed) }
    }

    /// 只复用已完成重试决策的 HTTP 失败，不替换其他错误或取消结果。
    /// Reuse only a final HTTP failure. Preserve other errors and cancellations.
    func recordedHTTPFailure(status: Int?) -> (failure: CryoFailure, consumed: Bool)? {
        guard let status else { return nil }
        return state.withLock {
            guard $0.finalHTTPFailure?.failure.statusCode == status else { return nil }
            return $0.finalHTTPFailure
        }
    }

    /// 请求首次适配时记录认证 revision，重试不会覆盖初始 revision。
    /// Capture the original revision during first adaptation and keep it across retries.
    func captureIfNeeded(_ revision: UUID) {
        state.withLock { if $0.revision == nil { $0.revision = revision } }
    }

    /// 返回请求首次适配时记录的认证 revision。
    /// Return the revision captured on first adaptation.
    var revision: UUID? { state.withLock { $0.revision } }
}

/// 为拦截器提供可选认证会话状态管理器。
/// Exposes an optional authentication state manager to interceptors.
public protocol CryoAuthenticationSessionProviding: Sendable {
    /// 当前拦截器使用的认证会话状态管理器。
    /// The state manager used by this interceptor, if any.
    var authenticationSession: CryoAuthenticationSessionManaging? { get }
}
