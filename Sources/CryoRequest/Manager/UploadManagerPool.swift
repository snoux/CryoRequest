import Foundation
import Alamofire

// 多实例池，支持泛型队列 Pool of typed upload queues.
/// 按标识和模型类型管理上传队列。
/// Manages named upload queues by response model type.
public actor CryoUploadManagerPool {
    /// 共享的上传队列池。
    /// The shared upload queue pool.
    public static let shared = CryoUploadManagerPool()
    private var managers: [String: any Actor] = [:]

    /// 获取或创建指定 identifier 的泛型 CryoUploadManager
    /// Looks up or creates a typed upload queue.
    ///
    /// - Parameters:
    ///   - identifier: 队列唯一标识。 Queue identifier used for lookup and reuse.
    ///   - uploadURL: 上传API。 Destination URL for uploads.
    ///   - parameters: 全局参数。 Multipart text fields sent with the files.
    ///   - headers: HTTP头部。 Request headers that override matching defaults.
    ///   - maxConcurrentUploads: 最大并发上传数。 Maximum simultaneous uploads.
    ///   - modelType: 必须传，保证泛型类型安全。 Response model type used to select the queue.
    ///   - interceptor: 首次创建时使用的请求拦截器。 Interceptor for request preparation and response handling.
    ///   - tokenManager: 当前账号的凭证管理器，传入相同实例以合并并发刷新。 Credential source used to access tokens.
    ///   - session: 首次创建时使用的会话，默认 Session.default。 Alamofire session used for transport.
    ///   - logging: 首次创建时使用的日志配置，DEBUG 默认详细输出，Release 不输出。 Logging configuration for this operation.
    /// - Returns: 泛型 CryoUploadManager<Model>。 The existing or newly created typed upload queue.
    public func manager<Model: CryoJSONParseable & Sendable>(
        for identifier: String,
        uploadURL: URL,
        parameters: CryoParameters? = nil,
        headers: HTTPHeaders? = nil,
        maxConcurrentUploads: Int = 3,
        modelType: Model.Type,
        interceptor: CryoDefaultInterceptor,
        tokenManager: CryoTokenManaging = CryoDefaultTokenManager(),
        session: Session = .default, logging: CryoLogConfiguration = .init()
    ) -> CryoUploadManager<Model> {
        if let exist = managers[identifier] as? CryoUploadManager<Model> {
            return exist
        }
        let manager = CryoUploadManager<Model>(
            identifier: identifier,
            uploadURL: uploadURL,
            parameters: parameters,
            headers: headers,
            maxConcurrentUploads: maxConcurrentUploads, interceptor: interceptor,
            tokenManager: tokenManager, session: session, logging: logging
        )
        managers[identifier] = manager
        return manager
    }

    /// 获取指定 identifier 的泛型 CryoUploadManager
    /// Finds an existing upload queue for the requested model type.
    ///
    /// - Parameters:
    ///   - identifier: 队列标识。 Queue identifier used for lookup and reuse.
    ///   - modelType: 响应模型类型。 Response model type used to select the queue.
    /// - Returns: 匹配的队列，不存在时为 nil。 The matching queue or nil if absent.
    public func getManager<Model: CryoJSONParseable & Sendable>(for identifier: String, modelType: Model.Type) -> CryoUploadManager<Model>? {
        managers[identifier] as? CryoUploadManager<Model>
    }

    /// 移除指定 identifier 的 CryoUploadManager
    /// Removes the named queue for the specified model type.
    ///
    /// - Parameters:
    ///   - identifier: 队列标识。 Queue identifier used for lookup and reuse.
    ///   - modelType: 响应模型类型。 Response model type used to select the queue.
    public func removeManager<Model: CryoJSONParseable & Sendable>(for identifier: String, modelType: Model.Type) async {
        if let manager = managers[identifier] as? CryoUploadManager<Model> {
            managers[identifier] = nil
            await manager.deleteAllTasks()
        }
    }
}
