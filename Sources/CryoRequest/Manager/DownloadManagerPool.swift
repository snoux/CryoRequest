import Foundation
import Alamofire

/// 全局管理多个 CryoDownloadManager 实例（每个可设置并发数、任务隔离）
/// Manages named download queues with independent concurrency limits.
public actor CryoDownloadManagerPool {
    /// 共享的下载队列池。
    /// The shared download queue pool.
    public static let shared = CryoDownloadManagerPool()
    private var managers: [String: CryoDownloadManager] = [:]

    /// 获取（或创建）指定 identifier 的 CryoDownloadManager
    /// Finds or creates a named download queue.
    ///
    /// - Parameters:
    ///   - identifier: 标识符（如 "default"、"image"、"video" 等）。 Queue identifier used for lookup and reuse.
    ///   - maxConcurrentDownloads: 并发数（首次创建时生效，已存在则忽略）。 Maximum simultaneous downloads.
    ///   - interceptor: 首次创建时使用的请求拦截器。 Interceptor for request preparation and response handling.
    ///   - tokenManager: 当前账号的凭证管理器，传入相同实例以合并并发刷新。 Credential source used to access tokens.
    ///   - session: 首次创建时使用的会话，默认 Session.default。 Alamofire session used for transport.
    ///   - logging: 首次创建时使用的日志配置，DEBUG 默认详细输出，Release 不输出。 Logging configuration for this operation.
    /// - Returns: CryoDownloadManager 实例。 The existing or newly created download queue.
    public func manager(for identifier: String, maxConcurrentDownloads: Int = 3,
                        session: Session = .default, interceptor: CryoRequestIntercepting? = nil,
                        tokenManager: CryoTokenManaging? = nil, logging: CryoLogConfiguration = .init()) -> CryoDownloadManager {
        if let exist = managers[identifier] {
            return exist
        }
        let manager = CryoDownloadManager(identifier: identifier, maxConcurrentDownloads: maxConcurrentDownloads,
                                      interceptor: interceptor, tokenManager: tokenManager, session: session, logging: logging)
        managers[identifier] = manager
        return manager
    }
    
    /// 获取指定 identifier 的 CryoDownloadManager（不存在不创建，返回 nil）
    /// Looks up a queue without creating one.
    ///
    /// - Parameter identifier: 队列标识。 Queue identifier used for lookup and reuse.
    /// - Returns: 匹配的队列，不存在时为 nil。 The matching queue or nil if absent.
    public func getManager(for identifier: String) -> CryoDownloadManager? {
        managers[identifier]
    }

    /// 获取所有已创建的 CryoDownloadManager
    /// Returns all registered download queues.
    ///
    /// - Returns: 所有已注册的队列。 All registered queues.
    public func allManagers() -> [CryoDownloadManager] {
        Array(managers.values)
    }
    
    /// 移除指定 identifier 的 CryoDownloadManager
    /// Removes one named download queue.
    ///
    /// - Parameters:
    ///   - identifier: CryoDownloadManager  的  identifier。 Queue identifier used for lookup and reuse.
    ///   - shouldDeleteFile: 是否同时删除已下载的文件,默认不删除。 Whether to delete the completed local file.
    public func removeManager(
        for identifier: String,
        shouldDeleteFile:Bool = false
    ) async {
        if let manager = managers.removeValue(forKey: identifier) {
            await manager.removeAllTasks(shouldDeleteFile:shouldDeleteFile)
        }
    }
    
    /// 移除全部 CryoDownloadManager
    /// Removes all registered download queues.
    ///
    /// - Parameter shouldDeleteFile: 是否同时删除已下载的文件,默认不删除。 Whether to delete the completed local file.
    public func removeAll(shouldDeleteFile:Bool = false) async {
        let removed = allManagers()
        managers.removeAll()
        for manager in removed {
            await manager.removeAllTasks(shouldDeleteFile:shouldDeleteFile)
        }
    }
}
