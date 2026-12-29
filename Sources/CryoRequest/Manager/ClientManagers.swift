import os
import Alamofire
import Foundation
import SwiftyJSON

/// 每个客户端独立持有管理器。只比较可验证的配置，闭包规则以端点副本身份辨认。
/// Each client owns its managers. Compare concrete settings and use endpoint identity for closures.
final class ClientManagers: Sendable {
    /// 保护首次并发创建和配置比对。
    /// Serialize initial creation and configuration checks.
    private let entries = OSAllocatedUnfairLock(initialState: [String: (Signature, any Actor)]())

    /// 影响任务执行的不可变配置。模型类型通过管理器泛型检查。
    /// Immutable settings that affect execution. The manager’s generic parameter checks the model type.
    struct Signature: Equatable {
        /// 创建时的并发上限。
        /// Initial concurrency limit.
        let limit: Int
        /// 目标地址，下载按任务选择时为空。
        /// Upload URL, or nil for downloads with per-task destinations.
        var address: String?
        /// 上传方法。
        /// HTTP method for uploads.
        var method: String?
        /// 接口超时。
        /// Timeout for this endpoint.
        var timeout: TimeInterval?
        /// 是否携带凭证。
        /// Whether credentials are permitted.
        var authenticated: Bool?
        /// 账号存储的对象标识，不保存令牌。
        /// Identity of the account store, without the token.
        var session: ObjectIdentifier?
        /// 自定义响应规则或预处理器的配置身份。
        /// Identity of custom parsing or adaptation rules.
        var custom: UUID?
        /// 接口错误通知配置。
        /// Endpoint failure notification policy.
        var handler: UUID?
    }

    /// 相同客户端及兼容配置复用原队列，否则明确拒绝。
    /// Reuse a compatible queue for this client or report a conflict.
    func resolve<M: Actor>(_ key: String, signature: Signature, create: @Sendable () -> M) throws -> M {
        try entries.withLock { entries in
            if let (existing, manager) = entries[key] {
                guard existing == signature, let typed = manager as? M else { throw CryoTransferError.conflictingManager }
                return typed
            }
            let manager = create()
            entries[key] = (signature, manager)
            return manager
        }
    }
}

/// 客户端队列共用的配置。每个任务入队时单独记录当时的账号。
/// Shared queue configuration. Each task captures its own account when enqueued.
struct QueueConfiguration: Sendable {
    /// 与普通请求相同的客户端配置。
    /// The same client settings used for ordinary requests.
    let config: CryoRequestConfiguration
    /// 需要认证时用于校验账号变化，匿名队列为空。
    /// Tracks account changes for authenticated queues. Anonymous queues omit it.
    let scope: FlightScope?

    /// 对未知自定义凭证存储拒绝排队，简单上传下载仍可使用。
    /// Unknown credential stores cannot queue authenticated tasks. Direct transfers remain available.
    init(_ config: CryoRequestConfiguration, endpoint: CryoEndpoint) throws {
        let policy = RequestPolicy(endpoint, config: config, headers: [])
        guard !policy.sendsToken || policy.scope != nil else { throw CryoTransferError.unknownAccount }
        self.config = config
        scope = policy.sendsToken ? policy.scope : nil
    }
}

public extension CryoRequest {
    /// 创建或复用当前客户端的下载队列，按任务解析相对路径或完整地址。
    /// Creates or reuses a download queue on this client. Each task resolves its own path or URL.
    ///
    /// - Parameters:
    ///   - identifier: 队列标识。 Queue identifier used for lookup and reuse.
    ///   - maxConcurrentDownloads: 最大并发下载数。 Maximum simultaneous downloads.
    /// - Throws: 同名并发配置冲突，或带认证的队列无法验证账号边界。 An incompatible queue configuration or unverifiable account identity.
    /// - Returns: 下载队列。 The existing or newly created download queue.
    func downloadManager(identifier: String, maxConcurrentDownloads: Int = 3) throws -> CryoDownloadManager {
        let config = getConfiguration()
        let queue = try QueueConfiguration(config, endpoint: .init(path: "/", method: .get))
        let limit = max(1, maxConcurrentDownloads)
        return try managers.resolve("download/" + identifier, signature: .init(limit: limit)) {
            CryoDownloadManager(identifier: identifier, queue: queue, limit: limit)
        }
    }

    /// 创建或复用原生模型上传队列。每个任务独立提交并严格解码业务数据。
    /// Creates or reuses a queue that decodes each upload response with Decodable.
    ///
    /// - Parameters:
    ///   - endpoint: 请求接口。 Endpoint settings for this request.
    ///   - identifier: 队列标识。 Queue identifier used for lookup and reuse.
    ///   - model: 上传响应模型类型。 Upload response model type.
    ///   - maxConcurrentUploads: 最大并发上传数。 Maximum simultaneous uploads.
    /// - Throws: 配置不兼容、无法确认账号或同名队列的模型不同。 An incompatible queue configuration or unverifiable account identity.
    /// - Returns: 上传队列。 The existing or newly created typed upload queue.
    func uploadManager<T: Decodable & Sendable>(_ endpoint: CryoEndpoint, identifier: String, model: T.Type,
                                     maxConcurrentUploads: Int = 3) throws -> CryoUploadManager<T> {
        try makeUploads(endpoint, identifier, maxConcurrentUploads) { try JSONDecoder().decode(T.self, from: $0) }
    }

    /// 创建或复用自定义模型上传队列。初始化返回 nil 会将任务标为失败。
    /// Creates or reuses a custom model queue. A nil model fails the task.
    ///
    /// - Parameters:
    ///   - endpoint: 请求接口。 Endpoint settings for this request.
    ///   - identifier: 队列标识。 Queue identifier used for lookup and reuse.
    ///   - model: 上传响应模型类型。 Upload response model type.
    ///   - maxConcurrentUploads: 最大并发上传数。 Maximum simultaneous uploads.
    /// - Throws: 接口配置、账号或同名队列不兼容。 An incompatible queue configuration or unverifiable account identity.
    /// - Returns: 上传队列。 The existing or newly created typed upload queue.
    func uploadManager<T: CryoJSONParseable & Sendable>(_ endpoint: CryoEndpoint, identifier: String, model: T.Type,
                                             maxConcurrentUploads: Int = 3) throws -> CryoUploadManager<T> {
        try makeUploads(endpoint, identifier, maxConcurrentUploads) {
            try BusinessModel.decode(T.self, json: JSON(data: $0, options: .fragmentsAllowed))
        }
    }

    /// 双协议模型优先使用 Decodable，和普通 model 读取保持一致。
    /// Uses Decodable when the model supports both parsing protocols.
    ///
    /// - Parameters:
    ///   - endpoint: 请求接口。 Endpoint settings for this request.
    ///   - identifier: 队列标识。 Queue identifier used for lookup and reuse.
    ///   - model: 上传响应模型类型。 Upload response model type.
    ///   - maxConcurrentUploads: 最大并发上传数。 Maximum simultaneous uploads.
    /// - Throws: 接口配置、账号或同名队列不兼容。 An incompatible queue configuration or unverifiable account identity.
    /// - Returns: 上传队列。 The existing or newly created typed upload queue.
    func uploadManager<T: CryoJSONParseable & Decodable & Sendable>(_ endpoint: CryoEndpoint, identifier: String, model: T.Type,
                                                         maxConcurrentUploads: Int = 3) throws -> CryoUploadManager<T> {
        try makeUploads(endpoint, identifier, maxConcurrentUploads) { try JSONDecoder().decode(T.self, from: $0) }
    }

    /// 检查接口和模型后原子登记队列，不依赖全局管理器池。
    /// Validate the endpoint and model, then register atomically within the client.
    private func makeUploads<T: Sendable>(_ endpoint: CryoEndpoint, _ identifier: String, _ count: Int,
                                decode: @escaping @Sendable (Data) throws -> T) throws -> CryoUploadManager<T> {
        try MultipartUpload.validate(endpoint)
        let config = getConfiguration()
        let queue = try QueueConfiguration(config, endpoint: endpoint)
        let address = endpoint.fullURL(with: config.baseURL)
        guard let url = URL(string: address), HTTPOrigin(url) != nil else { throw CryoTransferError.invalidConfiguration }
        let signature = ClientManagers.Signature(limit: max(1, count), address: address, method: endpoint.method.rawValue,
            timeout: endpoint.timeout, authenticated: endpoint.shouldSendToken, session: endpoint.credentials.map(ObjectIdentifier.init),
            custom: endpoint.extraAdapter != nil || endpoint.rules != nil ? endpoint.identity : nil,
            handler: endpoint.failures.identity)
        return try managers.resolve("upload/" + identifier, signature: signature) {
            CryoUploadManager(identifier: identifier, queue: queue, endpoint: endpoint, url: url,
                              limit: signature.limit, decode: decode)
        }
    }
}

/// 上传和下载各自持有的先进先出队列。按任务 ID 定位相邻节点，取消或出队无需移动其余任务。
/// A FIFO queue per manager. Index neighbors by task ID to remove any item without shifting the rest.
struct PendingTransfers {
    /// 等待最久和最近入队的任务。
    /// Oldest and newest pending tasks.
    private var first: UUID?
    private var last: UUID?
    /// 同一 ID 只登记一次，由所属管理器的 actor 串行修改。
    /// The owning actor serializes changes to one entry per ID.
    private var links: [UUID: (previous: UUID?, next: UUID?)] = [:]

    /// 判断任务是否正在等待并发名额。
    /// Whether the task is waiting for a slot.
    func contains(_ id: UUID) -> Bool { links[id] != nil }

    /// 重复启动不改变排队顺序。
    /// Repeated starts preserve the original position.
    mutating func append(_ id: UUID) {
        guard !contains(id) else { return }
        links[id] = (last, nil)
        if let last { links[last]?.next = id } else { first = id }
        last = id
    }

    /// 暂停或取消后，恢复时重新排到队尾。
    /// A paused or cancelled task rejoins at the back.
    mutating func remove(_ id: UUID) {
        guard let (previous, next) = links.removeValue(forKey: id) else { return }
        if let previous { links[previous]?.next = next } else { first = next }
        if let next { links[next]?.previous = previous } else { last = previous }
    }

    /// 领取下一项，空队列返回 nil。
    /// Take the next task or return nil when empty.
    mutating func popFirst() -> UUID? {
        guard let first else { return nil }
        remove(first)
        return first
    }
}
