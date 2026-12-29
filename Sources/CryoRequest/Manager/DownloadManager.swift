import Foundation
import Alamofire

#if canImport(Photos)
import Photos
#endif

// MARK: - 下载任务状态 / Download states
/// 下载任务的状态枚举。
/// The state of one download task.
public enum CryoDownloadState: String, Sendable {
    /// 等待开始下载。
    /// Waiting to start.
    case idle
    /// 任务正在进行下载。
    /// The download is in progress.
    case downloading
    /// 任务已暂停，可以恢复。
    /// The task is suspended and can resume.
    case paused
    /// 任务已成功完成下载。
    /// The download succeeded.
    case completed
    /// 任务下载失败。
    /// The download failed.
    case failed
    /// 任务已被取消。
    /// The task was cancelled.
    case cancelled
}

// MARK: - 批量/全部下载的整体状态 / Batch download state
/// 批量或全部下载任务的整体状态枚举。
/// Aggregate state of a download batch.
public enum CryoDownloadBatchState: String, Sendable {
    /// 没有下载任务，或者所有任务都处于非活动状态。
    /// The batch is empty or idle.
    case idle
    /// 批次中有任务正在下载。
    /// The batch is transferring data.
    case downloading
    /// 所有未完成的任务都处于暂停状态。
    /// The batch is paused.
    case paused
    /// 所有未取消的任务都已成功完成。
    /// The batch has completed.
    case completed
}

// MARK: - 下载任务信息 / Download details
/// 下载任务的信息结构体。
/// A snapshot of one download task.
///
/// 该结构体用于管理和展示下载任务的关键信息，实现了 `Identifiable` 和 `Equatable` 协议，方便在SwiftUI等框架中使用。
/// Use the task’s identity and equality in SwiftUI lists.
public struct CryoDownloadTask: Identifiable, Equatable, Sendable {
    /// 按任务 ID 判断是否为同一下载。
    /// Compares tasks by identifier.
    ///
    /// - Parameters:
    ///   - lhs: 左侧任务。 First task.
    ///   - rhs: 右侧任务。 Second task.
    /// - Returns: 两者的任务标识是否相同。 True if both task identifiers match.
    public static func == (lhs: CryoDownloadTask, rhs: CryoDownloadTask) -> Bool {
        lhs.id == rhs.id
    }
    /// 任务的唯一标识符。
    /// The unique task identifier.
    public let id: UUID
    /// 下载资源的URL。
    /// The remote resource URL.
    public let url: URL
    /// 文件保存的本地路径。
    /// Local file destination.
    public let destination: URL
    /// 下载完成后是否自动保存到相册。
    /// Whether to save the finished download to Photos.
    public let saveToAlbum: Bool
    /// 当前下载进度，范围从0.0到1.0。
    /// Fraction downloaded, from zero to one.
    public var progress: Double
    /// 当前任务的状态。
    /// Current download state.
    public var state: CryoDownloadState
    /// 关联的Alamofire下载请求对象。
    /// The associated Alamofire download request.
    public var response: DownloadRequest?
    /// 最近一次下载、写入或账号错误。重新排队时清空。
    /// The most recent download, file or account error. Requeueing clears it.
    public internal(set) var failure: CryoFailure?
    /// 入队账号边界，用于拒绝跨账号继续。
    /// Check the account captured at enqueue time before resuming.
    var generation: UUID?
    /// 本次尝试的暂停状态，创建底层任务前也可以安全暂停。
    /// Allow this attempt to pause even before the underlying task exists.
    var control: TransferControl?
    /// 附加参数（query/body参数，可选）。
    /// Optional parameters for this task.
    public let parameters: CryoParameters?
    /// 单任务自定义header（可选）。
    /// Optional headers for this task.
    public let headers: HTTPHeaders?
}

// MARK: - 下载管理器事件委托 / Download delegate
/// 下载管理器的事件委托协议。
/// Receives individual and aggregate download updates.
///
/// 通过实现本协议，可以订阅下载任务和整体的各种状态变更事件，便于UI或业务层响应。
/// Observe individual and batch updates for the UI.
@MainActor
public protocol CryoDownloadManagerDelegate: AnyObject, Sendable {
    /// 单任务状态或进度更新
    /// Reports progress or a state change for one download.
    ///
    /// - Parameter task: 最新的任务信息。 Updated download task.
    func downloadDidUpdate(task: CryoDownloadTask)
    /// 所有未完成任务更新时回调
    /// Reports changes to unfinished downloads.
    ///
    /// - Parameter tasks: 当前所有未完成任务(非 completed/cancelled)。 Current task snapshots for this category.
    func downloadManagerDidUpdateActiveTasks(_ tasks: [CryoDownloadTask])
    /// 已完成任务更新时回调
    /// Reports changes to completed downloads.
    ///
    /// - Parameter tasks: 当前所有已完成任务。 Current task snapshots for this category.
    func downloadManagerDidUpdateCompletedTasks(_ tasks: [CryoDownloadTask])
    
    /// 已失败任务更新时回调
    /// Reports changes to failed downloads.
    ///
    /// - Parameter tasks: 当前所有已失败任务。 Current task snapshots for this category.
    func downloadManagerDidUpdateFailureTasks(_ tasks: [CryoDownloadTask])
    
    /// 已取消任务更新时回调
    /// Reports changes to cancelled downloads.
    ///
    /// - Parameter tasks: 当前所有已取消任务。 Current task snapshots for this category.
    func downloadManagerDidUpdateCancelTasks(_ tasks: [CryoDownloadTask])
    
    /// 整体进度或批量状态更新时回调
    /// Reports overall progress or a change in batch state.
    ///
    /// - Parameters:
    ///   - overallProgress: 总体进度(0.0-1.0)。 Overall fraction completed.
    ///   - batchState: 批量下载状态。 Current state of the batch.
    func downloadManagerDidUpdateProgress(overallProgress: Double, batchState: CryoDownloadBatchState)
}
public extension CryoDownloadManagerDelegate {
    /// 默认忽略单个任务的更新。
    /// Ignores individual download updates by default.
    ///
    /// - Parameter task: 更新后的任务。 Updated download task.
    func downloadDidUpdate(task: CryoDownloadTask) {}
    /// 默认忽略未完成任务的更新。
    /// Ignores unfinished download updates by default.
    ///
    /// - Parameter tasks: 当前分类下的任务。 Current task snapshots for this category.
    func downloadManagerDidUpdateActiveTasks(_ tasks: [CryoDownloadTask]) {}
    /// 默认忽略已完成任务的更新。
    /// Ignores completed download updates by default.
    ///
    /// - Parameter tasks: 当前分类下的任务。 Current task snapshots for this category.
    func downloadManagerDidUpdateCompletedTasks(_ tasks: [CryoDownloadTask]) {}
    /// 默认忽略整体进度和批次状态的更新。
    /// Ignores batch progress updates by default.
    ///
    /// - Parameters:
    ///   - overallProgress: 总体进度。 Overall fraction completed.
    ///   - batchState: 批次状态。 Current state of the batch.
    func downloadManagerDidUpdateProgress(overallProgress: Double, batchState: CryoDownloadBatchState) {}
    /// 默认忽略失败任务的更新。
    /// Ignores failed download updates by default.
    ///
    /// - Parameter tasks: 当前分类下的任务。 Current task snapshots for this category.
    func downloadManagerDidUpdateFailureTasks(_ tasks: [CryoDownloadTask]){}
    /// 默认忽略已取消任务的更新。
    /// Ignores cancelled download updates by default.
    ///
    /// - Parameter tasks: 当前分类下的任务。 Current task snapshots for this category.
    func downloadManagerDidUpdateCancelTasks(_ tasks: [CryoDownloadTask]){}
}

// MARK: - 批量/单任务下载管理器 / Download manager
/// 下载管理器，支持批量/单个下载、并发控制、进度与状态推送，支持额外参数与自定义header。
/// Coordinates single and batch downloads with a concurrency limit and progress notifications.
///
/// 支持最大并发数设置，自动排队。
/// 支持批量/单个暂停、恢复、取消、移除，并自动删除本地文件。
/// 线程安全，基于 actor 实现。
/// The actor queues downloads up to the concurrency limit. Pause, resume, cancel or remove tasks individually or in batches. Removal deletes files by default.
///
/// ### 使用示例 / Example
/// ```swift
/// let manager = CryoDownloadManager(baseURL: URL(string: "https://files.example.com"))
/// await manager.addDelegate(self)
/// let id1 = manager.addTask(pathOrURL: "/video/1.mp4", parameters: ["token": "abc"], headers: ["X-Auth": "token"])
/// let ids = manager.batchAddTasks(pathsOrURLs: ["/a.png", "/b.png"], parameters: ["userId":123])
/// await manager.batchStart(ids: ids)
/// ```
///
/// - Note: 推荐仅在主UI层持有DownloadManager实例，避免多实例并发下载同一文件。 Keep a single manager at the root of your UI to avoid downloading the same file twice.
/// - SeeAlso: ``CryoDownloadManagerDelegate``
public actor CryoDownloadManager {
    /// 下载队列的唯一标识。
    /// Identifies this download queue.
    public let identifier: String
    /// 下载基础URL。支持传相对路径给下载任务。
    /// Base URL for relative download paths.
    private let baseURL: URL?
    /// 客户端管理器使用与简单下载相同的配置，独立入口保留原设置。
    /// Client queues use direct download settings. Standalone queues retain their own configuration.
    private let queue: QueueConfiguration?
    /// 仅保留正在传输和暂停的客户端任务。
    /// Retain only active and paused client downloads.
    private var downloads: [UUID: CryoDownloadResult] = [:]
    private var tasks: [UUID: CryoDownloadTask] = [:]
    private var delegates: NSHashTable<AnyObject> = NSHashTable.weakObjects()
    private var maxConcurrentDownloads: Int
    private let session: Session
    private let logging: CryoLogConfiguration
    /// 暂停只释放名额，取消或完成才移除请求批次。
    /// Pausing frees a slot. Only cancellation or completion ends an attempt.
    private var running = Set<UUID>()
    private var attempts: [UUID: UUID] = [:]
    /// 等待可用并发名额的任务，暂停和取消时按 ID 移除。
    /// Tasks awaiting a slot, removed by ID on pause or cancellation.
    private var pendingQueue = PendingTransfers()
    private let globalHeaders: HTTPHeaders?
    private let interceptor: CryoRequestIntercepting?
    private let tokenManager: CryoTokenManaging?
    /// 每个下载任务首次适配时捕获的认证会话上下文。
    /// Authentication context captured when each download is first adapted.
    private var authenticationContexts: [UUID: RequestAuthenticationContext] = [:]
    
    // MARK: - 闭包回调属性 / Callback storage
    /// 单任务状态或进度更新回调
    /// State or progress updates for one task.
    private var onDownloadDidUpdate: (@MainActor @Sendable (CryoDownloadTask) -> Void)?
    /// 活跃任务列表更新回调
    /// Active task snapshots.
    private var onActiveTasksUpdate: (@MainActor @Sendable ([CryoDownloadTask]) -> Void)?
    /// 已完成任务列表更新回调
    /// Completed task snapshots.
    private var onCompletedTasksUpdate: (@MainActor @Sendable ([CryoDownloadTask]) -> Void)?
    /// 总体进度与状态更新回调
    /// Overall progress and batch state.
    private var onProgressUpdate: (@MainActor @Sendable (Double, CryoDownloadBatchState) -> Void)?
    /// 已失败任务列表更新回调
    /// Failed task snapshots.
    private var onFailedTasksUpdate: (@MainActor @Sendable ([CryoDownloadTask]) -> Void)?
    /// 已取消任务列表更新回调
    /// Cancelled task snapshots.
    private var onCancelTasksUpdate: (@MainActor @Sendable ([CryoDownloadTask]) -> Void)?
    
    /// 创建下载管理器
    /// Creates a queue with its own download settings.
    ///
    /// - Parameters:
    ///   - identifier: 队列唯一ID，默认自动生成。 Identifier for the new download queue.
    ///   - baseURL: 下载基础URL（可选），如传入则addTask和批量任务可用相对路径。 Base URL for relative paths.
    ///   - maxConcurrentDownloads: 最大并发数，默认3。 Maximum simultaneous downloads.
    ///   - headers: 全局请求头。 Request headers that override matching defaults.
    ///   - interceptor: 业务拦截器。 Interceptor for request preparation and response handling.
    ///   - session: 请求会话，建议与 CryoRequest 配置共用。 Alamofire session used for transport.
    ///   - logging: 调试日志配置，DEBUG 默认详细输出，Release 不输出。 Logging configuration for this operation.
    ///   - tokenManager: Token 管理。 Credential source used to access tokens.
    ///
    /// - Note:
    ///   - ``CryoRequestIntercepting`` 与 ``CryoTokenManaging`` 需要搭配一起使用. Provide both an interceptor and a token manager.
    ///   - 当``CryoRequestIntercepting``为请求注入token时,会默认从传入的``CryoTokenManaging``进行读取 The interceptor reads credentials from the supplied token manager.
    public init(
        identifier: String = UUID().uuidString,
        baseURL: URL? = nil,
        maxConcurrentDownloads: Int = 3,
        headers: HTTPHeaders? = nil,
        interceptor: CryoRequestIntercepting? = nil,
        tokenManager: CryoTokenManaging? = nil,
        session: Session = .default,
        logging: CryoLogConfiguration = .init()
    ) {
        queue = nil
        self.session = session
        self.logging = logging
        self.identifier = identifier
        self.baseURL = baseURL
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.globalHeaders = headers
        self.interceptor = interceptor
        self.tokenManager = tokenManager
    }
    
    /// 使用当前客户端配置创建独立队列。
    /// Create a queue using the current client settings.
    init(identifier: String, queue: QueueConfiguration, limit: Int) {
        self.queue = queue
        self.identifier = identifier
        session = queue.config.session
        logging = queue.config.logging
        baseURL = URL(string: queue.config.baseURL)
        maxConcurrentDownloads = limit
        globalHeaders = nil
        interceptor = nil
        tokenManager = queue.config.tokenManager
    }

    /// 客户端相对路径遵循与普通接口相同的地址拼接规则。
    /// Resolve relative paths using the same rules as ordinary requests.
    private func makeAbsoluteURL(from pathOrURL: String) -> URL? {
        if let url = URL(string: pathOrURL), url.scheme != nil {
            return url
        } else if let queue {
            return URL(string: queue.config.baseURL + pathOrURL)
        } else if let baseURL, let url = URL(string: pathOrURL, relativeTo: baseURL) {
            return url.absoluteURL
        } else {
            return nil
        }
    }
    
    // MARK: - 事件委托注册 / Delegate registration
    /// 添加下载状态观察者。
    /// Registers a download observer.
    ///
    /// - Parameter delegate: 下载观察者。 Download observer.
    public func addDelegate(_ delegate: CryoDownloadManagerDelegate) {
        delegates.add(delegate)
    }
    /// 停止向指定观察者发送下载更新。
    /// Stops delivering updates to this observer.
    ///
    /// - Parameter delegate: 下载观察者。 Download observer.
    public func removeDelegate(_ delegate: CryoDownloadManagerDelegate) {
        delegates.remove(delegate)
    }
    
    // MARK: - 任务注册与调度 / Task registration and scheduling
    
    /// 注册单个任务（支持参数/headers）
    /// Enqueues a download without starting it.
    ///
    /// - Parameters:
    ///   - pathOrURL: 下载资源的相对路径或完整URL。 Relative path or absolute download URL.
    ///   - destination: 保存路径(可选)。 Full local file URL. Omit when specifying a cache filename.
    ///   - saveToAlbum: 是否自动保存到相册。 Whether to copy the completed download to Photos.
    ///   - parameters: 附加参数（query/body参数，可选）。 Values encoded according to the endpoint policy.
    ///   - headers: 单任务自定义header（可选）。 Request headers that override matching defaults.
    /// - Returns: 任务ID。 The new task identifier.
    public func addTask(
        pathOrURL: String,
        destination: URL? = nil,
        saveToAlbum: Bool = false,
        parameters: CryoParameters? = nil,
        headers: HTTPHeaders? = nil
    ) -> UUID {
        let id = UUID()
        guard let url = makeAbsoluteURL(from: pathOrURL) else {
            let failedURL = URL(string: "about:blank")!
            let fallbackName = UUID().uuidString
            let destURL = destination ?? Self.defaultDownloadFolder().appendingPathComponent(fallbackName)
            let task = CryoDownloadTask(
                id: id,
                url: failedURL,
                destination: destURL,
                saveToAlbum: saveToAlbum,
                progress: 0,
                state: .failed,
                response: nil,
                failure: .wrapping(URLError(.badURL), response: nil, responseData: nil),
                parameters: parameters,
                headers: headers
            )
            tasks[id] = task
            notifyTaskListUpdate()
            notifyProgressAndBatchState()
            return id
        }
        let name = url.lastPathComponent
        let safeName = ["", "/", ".", ".."].contains(name) ? id.uuidString : name
        let destURL = destination ?? Self.defaultDownloadFolder().appendingPathComponent(safeName)
        let task = CryoDownloadTask(
            id: id,
            url: url,
            destination: destURL,
            saveToAlbum: saveToAlbum,
            progress: 0,
            state: .idle,
            response: nil,
            generation: queue?.scope?.id,
            parameters: parameters,
            headers: headers
        )
        tasks[id] = task
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
        return id
    }
    
    /// 批量注册任务（支持参数/headers）
    /// Enqueues multiple downloads without starting them.
    ///
    /// - Parameters:
    ///   - pathsOrURLs: 路径/URL字符串数组。 Relative paths or absolute download URLs.
    ///   - destinationFolder: 保存目录(可选)。 Directory for downloaded files.
    ///   - saveToAlbum: 是否自动保存到相册。 Whether to copy the completed download to Photos.
    ///   - parameters: 附加参数（query/body参数，可选）。 Values encoded according to the endpoint policy.
    ///   - headers: 单任务自定义header（可选）。 Request headers that override matching defaults.
    /// - Returns: 任务ID数组。 Identifiers for the newly registered tasks.
    public func batchAddTasks(
        pathsOrURLs: [String],
        destinationFolder: URL? = nil,
        saveToAlbum: Bool = false,
        parameters: CryoParameters? = nil,
        headers: HTTPHeaders? = nil
    ) -> [UUID] {
        var ids: [UUID] = []
        for pathOrURL in pathsOrURLs {
            let id = addTask(
                pathOrURL: pathOrURL,
                destination: destinationFolder?.appendingPathComponent((URL(string: pathOrURL)?.lastPathComponent) ?? (pathOrURL as NSString).lastPathComponent),
                saveToAlbum: saveToAlbum,
                parameters: parameters,
                headers: headers
            )
            ids.append(id)
        }
        return ids
    }
    
    /// 启动单任务（注册并立即下载），支持参数/headers
    /// Enqueues and starts one download.
    ///
    /// - Parameters:
    ///   - pathOrURL: 下载资源的相对路径或完整URL。 Relative path or absolute download URL.
    ///   - destination: 保存路径(可选)。 Full local file URL. Omit when specifying a cache filename.
    ///   - saveToAlbum: 是否自动保存到相册。 Whether to copy the completed download to Photos.
    ///   - parameters: 附加参数（query/body参数，可选）。 Values encoded according to the endpoint policy.
    ///   - headers: 单任务自定义header（可选）。 Request headers that override matching defaults.
    /// - Returns: 任务ID。 The new task identifier.
    public func startDownload(
        pathOrURL: String,
        destination: URL? = nil,
        saveToAlbum: Bool = false,
        parameters: CryoParameters? = nil,
        headers: HTTPHeaders? = nil
    ) async -> UUID {
        let id = addTask(
            pathOrURL: pathOrURL,
            destination: destination,
            saveToAlbum: saveToAlbum,
            parameters: parameters,
            headers: headers
        )
        startTask(id: id)
        return id
    }
    
    /// 批量注册并立即启动下载任务，支持参数/headers
    /// Enqueues and starts a batch of downloads.
    ///
    /// - Parameters:
    ///   - pathsOrURLs: 路径/URL字符串数组。 Relative paths or absolute download URLs.
    ///   - destinationFolder: 保存目录(可选)。 Directory for downloaded files.
    ///   - saveToAlbum: 是否自动保存到相册。 Whether to copy the completed download to Photos.
    ///   - parameters: 附加参数（query/body参数，可选）。 Values encoded according to the endpoint policy.
    ///   - headers: 单任务自定义header（可选）。 Request headers that override matching defaults.
    /// - Returns: 任务ID数组。 Identifiers for the newly registered tasks.
    public func batchDownload(
        pathsOrURLs: [String],
        destinationFolder: URL? = nil,
        saveToAlbum: Bool = false,
        parameters: CryoParameters? = nil,
        headers: HTTPHeaders? = nil
    ) async -> [UUID] {
        var ids: [UUID] = []
        for pathOrURL in pathsOrURLs {
            let id = await startDownload(
                pathOrURL: pathOrURL,
                destination: destinationFolder?.appendingPathComponent((URL(string: pathOrURL)?.lastPathComponent) ?? (pathOrURL as NSString).lastPathComponent),
                saveToAlbum: saveToAlbum,
                parameters: parameters,
                headers: headers
            )
            ids.append(id)
        }
        return ids
    }
    
    /// 启动所有任务（idle/paused）
    /// Starts pending downloads and resumes paused ones.
    public func startAllTasks() {
        self.batchStart(ids: allTaskIDs())
    }
    /// 暂停所有任务
    /// Pauses downloads without removing the tasks.
    public func stopAllTasks() {
        self.batchPause(ids: allTaskIDs())
    }
    
    /// 取消全部任务（可以重新启动/恢复）
    /// Cancels all downloads but keeps the tasks available for restart.
    ///
    /// - Parameter shouldDeleteFile: 是否同时删除已下载文件,默认不删除。 Whether to delete the completed local file.
    public func cancelAllTasks(shouldDeleteFile: Bool = false) {
        let ids = allTaskIDs()
        for id in ids {
            cancelTask(id: id, shouldDeleteFile: shouldDeleteFile)
        }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }

    /// 删除全部任务（彻底删除，无法恢复/重新启动）
    /// Removes every task from the queue. Removed tasks cannot resume.
    ///
    /// - Parameter shouldDeleteFile: 是否同时删除已下载文件,默认删除。 Whether to delete the completed local file.
    public func removeAllTasks(shouldDeleteFile: Bool = true) {
        let ids = allTaskIDs()
        for id in ids {
            cancelTask(id: id, shouldDeleteFile: shouldDeleteFile)
            tasks[id] = nil
        }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    
    /// 批量启动任务
    /// Starts the selected downloads.
    ///
    /// - Parameter ids: 需要启动的任务ID数组。 Identifiers of the tasks to update.
    public func batchStart(ids: [UUID]) {
        for id in ids {
            if let task = tasks[id], task.state == .idle || task.state == .paused || task.state == .cancelled || task.state == .failed{
                enqueueOrStartTask(id: id)
            }
        }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 批量恢复任务（等价于批量启动）
    /// Starts or resumes the selected downloads.
    ///
    /// - Parameter ids: 需要恢复的任务ID数组。 Identifiers of the tasks to update.
    public func batchResume(ids: [UUID]) {
        batchStart(ids: ids)
    }
    /// 批量暂停任务
    /// Pauses the selected downloads.
    ///
    /// - Parameter ids: 需要暂停的任务ID数组。 Identifiers of the tasks to update.
    public func batchPause(ids: [UUID]) {
        for id in ids { pauseTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 批量取消任务
    /// Cancels selected tasks and keeps downloaded files by default.
    ///
    /// - Parameters:
    ///   - ids: 需要取消的任务ID数组。 Identifiers of the tasks to update.
    ///   - shouldDeleteFile: 是否删除本地文件（默认不删除）。 Whether to delete the completed local file.
    public func batchCancel(ids: [UUID], shouldDeleteFile: Bool = false) {
        for id in ids { cancelTask(id: id, shouldDeleteFile: shouldDeleteFile) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 批量移除任务
    /// Removes selected tasks and deletes their files by default.
    ///
    /// - Parameters:
    ///   - ids: 需要移除的任务ID数组。 Identifiers of the tasks to update.
    ///   - shouldDeleteFile: 是否删除本地文件（默认删除）。 Whether to delete the completed local file.
    public func batchRemove(ids: [UUID], shouldDeleteFile: Bool = true) {
        for id in ids { removeTask(id: id, shouldDeleteFile: shouldDeleteFile) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 设置最大并发下载数
    /// Changes the maximum number of simultaneous downloads.
    ///
    /// - Parameter count: 新的并发数，最小1。 Maximum number of simultaneous transfers.
    public func setMaxConcurrentDownloads(_ count: Int) {
        self.maxConcurrentDownloads = max(1, count)
        Task { self.checkAndStartNext() }
    }
    
    // MARK: - 单任务控制 / Individual task controls
    /// 在并发限制内启动指定下载任务。
    /// Starts the specified download subject to the concurrency limit.
    ///
    /// - Parameter id: 任务标识。 Task identifier.
    public func startTask(id: UUID) {
        enqueueOrStartTask(id: id)
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 暂停指定下载任务，稍后可继续传输。
    /// Suspends a download so the same transfer can resume.
    ///
    /// - Parameter id: 任务标识。 Task identifier.
    public func pauseTask(id: UUID) {
        guard var task = tasks[id], task.state == .downloading || pendingQueue.contains(id) else { return }
        pendingQueue.remove(id)
        task.control?.pause()
        running.remove(id)
        task.state = .paused
        tasks[id] = task
        notifySingleTaskUpdate(task)
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
        Task { self.checkAndStartNext() }
    }
    /// 暂停时复用底层请求，取消或失败后从头发起新请求。
    /// Resumes a paused transfer or starts over after failure or cancellation.
    ///
    /// - Parameter id: 任务标识。 Task identifier.
    public func resumeTask(id: UUID) {
        guard let task = tasks[id] else {return}
        if task.state == .paused || task.state == .idle || task.state == .failed || task.state == .cancelled{
            enqueueOrStartTask(id: id)
            notifyTaskListUpdate()
            notifyProgressAndBatchState()
        }
    }
    /// 取消指定任务，默认保留已下载的文件。
    /// Cancels the task. Completed files are kept unless deletion is requested.
    ///
    /// - Parameters:
    ///   - id: 任务标识。 Task identifier.
    ///   - shouldDeleteFile: 是否删除已完成的本地文件。 Whether to delete the completed local file.
    public func cancelTask(id: UUID, shouldDeleteFile: Bool = false) {
        guard var task = tasks[id] else { return }
        pendingQueue.remove(id)
        attempts[id] = nil
        authenticationContexts[id] = nil
        downloads.removeValue(forKey: id)?.cancel()
        task.response?.cancel()
        task.response = nil
        task.control = nil
        if running.remove(id) != nil { Task { self.checkAndStartNext() } }
        if shouldDeleteFile, task.state == .completed, FileManager.default.fileExists(atPath: task.destination.path) {
            try? FileManager.default.removeItem(at: task.destination)
        }
        let changed = task.state != .cancelled
        task.state = .cancelled
        tasks[id] = task
        if changed { notifySingleTaskUpdate(task) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 移除指定任务，默认删除已下载的文件。
    /// Removes the task and deletes its completed file by default.
    ///
    /// - Parameters:
    ///   - id: 任务标识。 Task identifier.
    ///   - shouldDeleteFile: 是否删除已完成的本地文件。 Whether to delete the completed local file.
    public func removeTask(id: UUID, shouldDeleteFile: Bool = true) {
        cancelTask(id: id, shouldDeleteFile: shouldDeleteFile)
        tasks[id] = nil
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    
    // MARK: - 私有：任务调度与下载 / Download scheduling
    /// 将任务加入队列或立即启动。参数/headers会应用到实际请求。
    /// Start now or queue the task with its parameters and headers.
    private func enqueueOrStartTask(id: UUID) {
        guard var task = tasks[id] else { return }
        guard [.idle, .paused, .failed, .cancelled].contains(task.state),
              task.url.scheme != "about" else { return }
        let previous = task.state
        if task.state == .failed || task.state == .cancelled {
            task.progress = 0
            task.response = nil
            task.failure = nil
            task.state = .idle
            tasks[id] = task
        }
        if running.count < maxConcurrentDownloads {
            startTaskInternal(id: id)
        } else {
            pendingQueue.append(id)
            task.state = .idle
            tasks[id] = task
            if previous != .idle { notifySingleTaskUpdate(task) }
        }
    }
    
    /// 内部启动任务，支持参数/headers
    /// Start the download using the task’s parameters and headers.
    private func startTaskInternal(id: UUID) {
        guard var currentTask = tasks[id] else { return }
        guard currentTask.state == .idle || currentTask.state == .paused else { return }
        pendingQueue.remove(id)
        running.insert(id)
        currentTask.state = .downloading
        tasks[id] = currentTask
        if currentTask.generation != queue?.scope?.id {
            downloads.removeValue(forKey: id)?.cancel()
            currentTask.response?.cancel()
            let attempt = UUID()
            attempts[id] = attempt
            let error = CryoFailure.wrapping(CryoTransferError.accountChanged, response: nil, responseData: nil)
            Task { await self.finishClientDownload(id, attempt, .failure(error)) }
            return
        }
        // 首个进度到达前也要交付开始或恢复状态，携带本次实际请求。 Report starts and resumes with the underlying request before progress arrives.
        defer {
            if let started = tasks[id] { notifySingleTaskUpdate(started) }
        }
        if let control = currentTask.control, attempts[id] != nil {
            control.resume()
            return
        }
        let attempt = UUID()
        attempts[id] = attempt
        if let queue {
            let endpoint = CryoEndpoint(path: currentTask.url.absoluteString, useBaseURL: false, method: .get)
            let download = CryoDownloadResult(endpoint, config: queue.config, parameters: currentTask.parameters,
                headers: Array(currentTask.headers ?? HTTPHeaders()), fileName: nil, destination: currentTask.destination,
                validateJSON: false, expectedGeneration: currentTask.generation)
            downloads[id] = download
            currentTask.response = download.request
            currentTask.control = download.control
            tasks[id] = currentTask
            download.progress { [weak self] value in
                Task { await self?.onProgress(id: id, attempt: attempt, progress: value) }
            }.file(success: { [weak self] url in
                Task { await self?.finishClientDownload(id, attempt, .success(url)) }
            }, failure: { [weak self] failure in
                Task { await self?.finishClientDownload(id, attempt, .failure(failure)) }
            })
            return
        }
        let destinationURL = currentTask.destination.deletingLastPathComponent()
            .appendingPathComponent(".cryo-" + attempt.uuidString)
        let started = ProcessInfo.processInfo.systemUptime
        let destination: DownloadRequest.Destination = { _, _ in
            (destinationURL, [.createIntermediateDirectories, .removePreviousFile])
        }
        
        // 合并全局header和任务header Merge global and task headers.
        var mergedHeaders = globalHeaders ?? HTTPHeaders()
        if let headers = currentTask.headers {
            for h in headers { mergedHeaders.update(name: h.name, value: h.value) }
        }
        
        // 保留已有查询项。 Keep existing query items.
        let urlRequestConvertible: URLConvertible
        if let parameters = currentTask.parameters, !parameters.isEmpty {
            var components = URLComponents(url: currentTask.url, resolvingAgainstBaseURL: false)
            let queryItems: [URLQueryItem] = parameters.map { (k,v) in URLQueryItem(name: k, value: "\(v)") }
            let existing = components?.queryItems ?? []
            components?.queryItems = existing + queryItems
            urlRequestConvertible = components?.url ?? currentTask.url
        } else {
            urlRequestConvertible = currentTask.url
        }
        
        let authenticationSession =
            (interceptor as? CryoAuthenticationSessionProviding)?.authenticationSession
        let authenticationContext = authenticationSession == nil
            ? nil
            : RequestAuthenticationContext()
        if let authenticationContext {
            authenticationContexts[id] = authenticationContext
        }
        let interceptorAdapter = InterceptorAdapter(
            interceptor: interceptor,
            tokenManager: tokenManager,
            authenticationSession: authenticationSession,
            authenticationContext: authenticationContext
        )

        let request = session.download(
            urlRequestConvertible,
            method: .get,
            headers: mergedHeaders,
            interceptor: interceptorAdapter,
            to: destination
        )
            .validate(statusCode: 200..<300)
            .downloadProgress { [weak self] progress in
                Task { await self?.onProgress(id: id, attempt: attempt, progress: progress.fractionCompleted) }
            }
            .responseURL { [weak self] response in
                guard let self else {
                    try? FileManager.default.removeItem(at: destinationURL)
                    return
                }
                Task { await self.onComplete(id: id, attempt: attempt, response: response, staging: destinationURL, started: started) }
            }
        if !session.startRequestsImmediately { request.resume() }
        currentTask.response = request
        currentTask.control = TransferControl(request)
        tasks[id] = currentTask
    }
    
    /// The direct download has already validated and moved the file. Ignore late callbacks from cancelled attempts.
    /// 文件已由简单下载管线完成校验和移动。忽略已取消尝试的迟到回调。
    private func finishClientDownload(_ id: UUID, _ attempt: UUID, _ outcome: CryoDownloadResult.Outcome) async {
        guard attempts[id] == attempt, var task = tasks[id] else { return }
        attempts[id] = nil
        task.control = nil
        downloads[id] = nil
        running.remove(id)
        pendingQueue.remove(id)
        switch outcome {
        case .success:
            task.progress = 1
            task.state = .completed
        case .failure(let error):
            task.failure = error
            task.state = error.kind == .cancelled ? .cancelled : .failed
        }
        tasks[id] = task
        notifyTaskListUpdate()
        notifySingleTaskUpdate(task)
        checkAndStartNext()
        #if canImport(Photos)
        if task.state == .completed && task.saveToAlbum { await Self.saveToAlbumIfNeeded(fileURL: task.destination) }
        #endif
    }

    private func checkAndStartNext() {
        while running.count < maxConcurrentDownloads, let nextId = pendingQueue.popFirst() {
            if let task = tasks[nextId], task.state == .idle {
                startTaskInternal(id: nextId)
            }
        }
        notifyProgressAndBatchState()
    }
    
    // MARK: - 下载事件处理 / Download events
    private func onProgress(id: UUID, attempt: UUID, progress: Double) {
        guard attempts[id] == attempt, var currentTask = tasks[id] else { return }
        currentTask.progress = progress
        if currentTask.state == .downloading {
            tasks[id] = currentTask
            notifyTaskListUpdate()
            notifyProgressAndBatchState()
            notifySingleTaskUpdate(currentTask)
        }
    }
    private func onComplete(id: UUID, attempt: UUID, response: AFDownloadResponse<URL>,
                            staging: URL, started: TimeInterval) async {
        let files = FileManager.default
        defer { try? files.removeItem(at: staging) }
        guard attempts[id] == attempt, var task = tasks[id] else { return }
        attempts[id] = nil
        task.control = nil
        running.remove(id)
        pendingQueue.remove(id)
        let context = authenticationContexts.removeValue(forKey: id)
        do {
            let file = try response.result.get()
            if files.fileExists(atPath: task.destination.path) {
                _ = try files.replaceItemAt(task.destination, withItemAt: file)
            } else {
                try files.moveItem(at: file, to: task.destination)
            }
            task.progress = 1
            task.state = .completed
            if let request = task.response { logging.write(request, started: started) }
        } catch {
            let cancelled = response.error?.isExplicitlyCancelledError == true ||
                (response.error?.underlyingError as? URLError)?.code == .cancelled
            task.state = cancelled ? .cancelled : .failed
            var body: Data?
            // 错误正文最多读取 64 KiB，成功的文件不读入内存。 Read at most 64 KiB of error data and leave successful files on disk.
            if let code = response.response?.statusCode, !(200..<300).contains(code),
               let handle = try? FileHandle(forReadingFrom: staging) {
                defer { try? handle.close() }
                body = try? handle.read(upToCount: 65536)
            }
            // 认证拦截器可能已经处理了这次错误。任务快照仍需保留相同的失败原因。 Keep the original failure in the snapshot even when authentication already handled it.
            let recorded = cancelled ? nil : context?.recordedHTTPFailure(status: response.response?.statusCode)
            let failure = recorded?.failure ?? CryoFailure.wrapping(
                error, response: response.response, responseData: body,
                authenticationRevision: context?.revision, preferredKind: cancelled ? .cancelled : nil
            )
            task.failure = failure
            if let request = task.response, !cancelled {
                logging.write(request, started: started, data: body, failure: failure)
            }
            if recorded?.consumed != true {
                (interceptor as? CryoFailureHandling)?.handleFailure(failure, request: response.request)
            }
        }
        tasks[id] = task
        notifyTaskListUpdate()
        notifySingleTaskUpdate(task)
        checkAndStartNext()
        #if canImport(Photos)
        if task.state == .completed && task.saveToAlbum {
            await Self.saveToAlbumIfNeeded(fileURL: task.destination)
        }
        #endif
    }

    /// 推送单任务更新事件
    /// Notify observers of one task.
    private func notifySingleTaskUpdate(_ task: CryoDownloadTask) {
        for case let delegate as CryoDownloadManagerDelegate in delegates.allObjects {
            DispatchQueue.main.async {
                delegate.downloadDidUpdate(task: task)
            }
        }
        if let handler = onDownloadDidUpdate {
            DispatchQueue.main.async { handler(task) }
        }
    }

    // MARK: - 事件派发 / Event delivery
    /// 按管理器生成快照的顺序交给主队列，避免旧进度覆盖新状态。
    /// Dispatch snapshots to the main queue in order so stale progress cannot overwrite newer state.
    private func notifyTaskListUpdate() {
        let observers = delegates.allObjects.compactMap { $0 as? CryoDownloadManagerDelegate }
        let active = !observers.isEmpty || onActiveTasksUpdate != nil ? activeTasks() : []
        let completed = !observers.isEmpty || onCompletedTasksUpdate != nil ? completedTasks() : []
        let failed = !observers.isEmpty || onFailedTasksUpdate != nil ? failedTasks() : []
        let cancelled = !observers.isEmpty || onCancelTasksUpdate != nil ? cancelledTasks() : []
        for delegate in observers {
            DispatchQueue.main.async {
                delegate.downloadManagerDidUpdateActiveTasks(active)
                delegate.downloadManagerDidUpdateCompletedTasks(completed)
                delegate.downloadManagerDidUpdateCancelTasks(cancelled)
                delegate.downloadManagerDidUpdateFailureTasks(failed)
            }
        }
        if let handler = onActiveTasksUpdate { DispatchQueue.main.async { handler(active) } }
        if let handler = onCompletedTasksUpdate { DispatchQueue.main.async { handler(completed) } }
        if let handler = onFailedTasksUpdate { DispatchQueue.main.async { handler(failed) } }
        if let handler = onCancelTasksUpdate { DispatchQueue.main.async { handler(cancelled) } }
    }

    /// 仅在存在进度订阅时扫描一次任务，已完成项不影响其余任务的暂停判断。
    /// Scan once only for subscribers. Ignore completed tasks when checking whether all remaining tasks are paused.
    private func notifyProgressAndBatchState() {
        let observers = delegates.allObjects.compactMap { $0 as? CryoDownloadManagerDelegate }
        guard !observers.isEmpty || onProgressUpdate != nil else { return }
        var count = 0, completed = 0, paused = 0
        var sum = 0.0
        var downloading = false
        for task in tasks.values where task.state != .cancelled {
            count += 1
            sum += min(task.progress, 1)
            switch task.state {
            case .completed: completed += 1
            case .paused: paused += 1
            case .downloading: downloading = true
            default: break
            }
        }
        let progress = count == 0 ? 1.0 : sum / Double(count)
        let batch: CryoDownloadBatchState
        if count > 0 && completed == count { batch = .completed }
        else if downloading { batch = .downloading }
        else if paused > 0 && paused + completed == count { batch = .paused }
        else { batch = .idle }
        for delegate in observers {
            DispatchQueue.main.async {
                delegate.downloadManagerDidUpdateProgress(overallProgress: progress, batchState: batch)
            }
        }
        if let handler = onProgressUpdate { DispatchQueue.main.async { handler(progress, batch) } }
    }

    // MARK: - 状态/查询接口 / Task queries
    /// 获取所有任务信息
    /// Returns snapshots of all downloads.
    ///
    /// - Returns: 所有任务。 All tasks in the queue.
    public func allTaskInfos() -> [CryoDownloadTask] {
        return Array(tasks.values)
    }
    /// 获取所有任务ID
    /// Lists all download identifiers.
    ///
    /// - Returns: 所有任务标识。 All task identifiers.
    public func allTaskIDs() -> [UUID] {
        return Array(tasks.keys)
    }
    /// 获取单个任务信息
    /// Returns the matching download, if present.
    ///
    /// - Parameter id: 任务标识。 Task identifier.
    /// - Returns: 指定的任务，不存在时为 nil。 The requested task or nil if absent.
    public func getTaskInfo(id: UUID) -> CryoDownloadTask? {
        return tasks[id]
    }
    
    /// 获取所有已完成任务
    /// Lists successful downloads.
    ///
    /// - Returns: 已完成的任务。 All completed tasks.
    public func completedTasks() -> [CryoDownloadTask] {
        tasks.values.filter { $0.state == .completed }
    }
    /// 获取所有未完成任务（非 completed/cancelled）
    /// Lists tasks that have neither completed nor been cancelled.
    ///
    /// - Returns: 未完成且未取消的任务。 Tasks that are neither completed nor cancelled.
    public func activeTasks() -> [CryoDownloadTask] {
        tasks.values.filter { $0.state != .completed && $0.state != .cancelled }
    }
    /// 获取所有已失败任务
    /// Lists failed downloads.
    ///
    /// - Returns: 失败的任务。 All failed tasks.
    public func failedTasks() -> [CryoDownloadTask] {
        tasks.values.filter { $0.state == .failed }
    }
    /// 获取所有已取消任务
    /// Lists cancelled downloads.
    ///
    /// - Returns: 已取消的任务。 All cancelled tasks.
    public func cancelledTasks() -> [CryoDownloadTask] {
        tasks.values.filter { $0.state == .cancelled }
    }
    
    // MARK: - 下载目录 / Download directory
    private static func defaultDownloadFolder() -> URL {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let downloadsFolder = documentsPath.appendingPathComponent("Downloads")
        if !FileManager.default.fileExists(atPath: downloadsFolder.path) {
            try? FileManager.default.createDirectory(at: downloadsFolder, withIntermediateDirectories: true, attributes: nil)
        }
        return downloadsFolder
    }
    
    #if canImport(Photos)
    private static func saveToAlbumIfNeeded(fileURL: URL) async {
        let category = mimeTypeForURL(fileURL).category
        guard category == .image || category == .video else { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        switch status {
        case .authorized:
            performSaveToAlbum(fileURL: fileURL, isVideo: category == .video)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { newStatus in
                if newStatus == .authorized {
                    performSaveToAlbum(fileURL: fileURL, isVideo: category == .video)
                }
            }
        default:
            break
        }
    }
    private static func performSaveToAlbum(fileURL: URL, isVideo: Bool) {
        PHPhotoLibrary.shared().performChanges {
            if isVideo {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            } else {
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
            }
        } completionHandler: { _, _ in }
    }
#endif

    // MARK: - 链式闭包回调注册 / Callback registration
    /// 单任务状态或进度更新回调
    /// Registers a handler for individual download updates.
    ///
    /// - Parameter handler: 回调闭包，参数为最新的任务信息。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onDownloadDidUpdate(_ handler: @escaping @MainActor @Sendable (CryoDownloadTask) -> Void) -> Self {
        self.onDownloadDidUpdate = handler
        return self
    }
    /// 所有未完成任务更新时回调
    /// Observes changes to unfinished downloads.
    ///
    /// - Parameter handler: 回调闭包，参数为当前所有未完成任务。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onActiveTasksUpdate(_ handler: @escaping @MainActor @Sendable ([CryoDownloadTask]) -> Void) -> Self {
        self.onActiveTasksUpdate = handler
        return self
    }
    /// 已完成任务更新时回调
    /// Observes changes to completed downloads.
    ///
    /// - Parameter handler: 回调闭包，参数为当前所有已完成任务。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onCompletedTasksUpdate(_ handler: @escaping @MainActor @Sendable ([CryoDownloadTask]) -> Void) -> Self {
        self.onCompletedTasksUpdate = handler
        return self
    }
    /// 所有已取消任务更新时回调
    /// Observes changes to cancelled downloads.
    ///
    /// - Parameter handler: 回调闭包，参数为当前所有已取消任务。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onCancelTasksUpdate(_ handler: @escaping @MainActor @Sendable ([CryoDownloadTask]) -> Void) -> Self {
        self.onCancelTasksUpdate = handler
        return self
    }
    /// 所有已失败任务更新时回调
    /// Observes changes to failed downloads.
    ///
    /// - Parameter handler: 回调闭包，参数为当前所有已失败任务。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onFailedTasksUpdate(_ handler: @escaping @MainActor @Sendable ([CryoDownloadTask]) -> Void) -> Self {
        self.onFailedTasksUpdate = handler
        return self
    }
    /// 整体进度或批量状态更新时回调
    /// Observes overall progress and batch state.
    ///
    /// - Parameter handler: 回调闭包，参数为总体进度(0.0-1.0)和批量下载状态。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onProgressUpdate(_ handler: @escaping @MainActor @Sendable (Double, CryoDownloadBatchState) -> Void) -> Self {
        self.onProgressUpdate = handler
        return self
    }
}
