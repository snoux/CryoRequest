import Foundation
import SwiftyJSON

// MARK: - Token 管理协议与默认实现 / Token management

/// `CryoTokenManaging` 定义访问和管理 Token 的接口，支持异步获取、设置和刷新。
/// Provides asynchronous token access and refresh.
///
/// 可自定义实现以适配不同的 Token 存储、刷新逻辑（如 OAuth、JWT、API Key 等）。
///
/// ### 使用示例 / Example
/// ```swift
/// class MyTokenManager: CryoTokenManaging {
///     func getToken() async -> String? { ... }
///     func setToken(_ newToken: String) async { ... }
///     func clearToken() async { ... }
///     func refreshToken() async -> String? { ... }
/// }
/// ```
public protocol CryoTokenManaging: Sendable {
    /// 并发刷新按此对象的身份合并。引用类型默认使用自身，值类型可返回共享凭证存储。
    /// Requests sharing this object identity can share a refresh operation.
    var refreshIdentity: AnyObject? { get }
    /// 获取当前 Token
    /// Returns the current token if available.
    ///
    /// - Returns: 当前凭证，不存在时为 nil。 The current token or nil if absent.
    func getToken() async -> String?
    /// 设置新的 Token
    /// Stores a replacement token.
    ///
    /// - Parameter newToken: 新凭证。 Replacement credential.
    func setToken(_ newToken: String) async
    /// 清除当前 Token 及其持久化副本，完成后 getToken() 应返回 nil。
    /// Clears the token and its persisted copy so subsequent reads return nil.
    func clearToken() async
    /// 刷新 Token（如支持则返回新 token）
    /// Returns a refreshed token when supported.
    ///
    /// - Returns: 刷新后的凭证，无法刷新时为 nil。 The new token or nil if unavailable.
    func refreshToken() async -> String?
}

public extension CryoTokenManaging {
    /// 引用类型默认以实例身份合并刷新，值类型默认返回 nil。
    /// Uses the instance identity for reference types and nil for value types.
    var refreshIdentity: AnyObject? {
        type(of: self) is AnyObject.Type ? self as AnyObject : nil
    }
}

/// 线程安全的 token 存储 Actor，封装单实例 Token。
/// An actor protecting one token.
actor TokenStorageActor {
    nonisolated let flightScope = FlightScope()
    private var token: String?

    /// 创建 Token 存储。
    /// Initialize the store with an optional token.
    /// - Parameter token: 初始 Token。
    init(token: String? = nil) {
        self.token = token
    }
    
    /// 获取 token
    /// Read the token.
    func get() -> String? {
        token
    }
    
    /// 设置 token
    /// Replace the token.
    func set(_ newToken: String?) {
        token = newToken
        flightScope.rotate()
    }
}
