import Foundation
import Alamofire
import SwiftyJSON

// MARK: - 上传文件来源 / Upload sources
/// 上传文件来源（支持本地URL或内存二进制数据）
/// The source of a multipart file.
public enum CryoUploadFileSource: Sendable {
    /// 本地文件路径
    /// Reads bytes from a local file URL.
    case fileURL(URL)
    /// 内存二进制数据
    /// Uses bytes already in memory.
    case fileData(Data)
}

// MARK: - 上传文件项 / Upload file
/// 上传任务中的单个文件描述，支持本地文件和内存数据。
/// Describes one multipart file from disk or memory.
///
/// ### 使用示例 / Example
/// ```swift
/// let fileItem1 = CryoUploadFile(fileURL: someURL, name: "image")
/// let fileItem2 = CryoUploadFile(data: imageData, name: "image", fileName: "photo.png", mimeType: "image/png")
/// ```
public struct CryoUploadFile: Sendable {
    /// 从本地文件或内存提供内容。
    /// The local file or in-memory buffer.
    public let file: CryoUploadFileSource
    /// 表单字段名，默认 file。
    /// The form field name, defaulting to `file`.
    public let name: String
    /// 服务端收到的文件名，本地 URL 默认取末段。
    /// The filename sent to the server. Local files default to their last path component.
    public let fileName: String?
    /// 未设置时按扩展名推断，本地类型未知或传入 Data 时使用通用二进制类型。
    /// Media type inferred from a local extension when possible. Defaults to binary for unknown types or buffers.
    public let mimeType: String?
    
    /// 以本地文件初始化
    /// Creates a multipart part from a local file.
    ///
    /// - Parameters:
    ///   - fileURL: 本地文件URL。 Local file URL.
    ///   - name: 表单字段名，默认"file"。 Multipart field name.
    ///   - fileName: 文件名，默认取URL最后一段。 Filename sent with the multipart part.
    ///   - mimeType: MIME类型。 Media type of the file.
    public init(fileURL: URL, name: String = "file", fileName: String? = nil, mimeType: String? = nil) {
        self.file = .fileURL(fileURL)
        self.name = name
        self.fileName = fileName
        self.mimeType = mimeType
    }
    
    /// 以内存二进制数据初始化
    /// Creates a multipart part from a data buffer.
    ///
    /// - Parameters:
    ///   - data: 文件二进制数据。 Input bytes.
    ///   - name: 表单字段名，默认"file"。 Multipart field name.
    ///   - fileName: 文件名（必填）。 Filename sent with the multipart part.
    ///   - mimeType: MIME类型。 Media type of the file.
    public init(data: Data, name: String = "file", fileName: String, mimeType: String? = nil) {
        self.file = .fileData(data)
        self.name = name
        self.fileName = fileName
        self.mimeType = mimeType
    }
}

// MARK: - 上传状态 / Upload state
/// 上传任务状态枚举
/// The state of one upload task.
public enum CryoUploadState: String, Sendable {
    /// 任务处于等待状态
    /// Waiting to start.
    case idle
    /// 任务正在上传
    /// The upload is in progress.
    case uploading
    /// 任务已暂停
    /// The task is suspended and can resume.
    case paused
    /// 任务已完成
    /// The upload succeeded.
    case completed
    /// 任务失败
    /// The upload failed.
    case failed
    /// 任务已取消
    /// The task was cancelled.
    case cancelled
}

// MARK: - 批量上传整体状态 / Batch upload state
/// 批量上传状态（用于整体进度与控制）
/// Aggregate state of a upload batch.
public enum CryoUploadBatchState: String, Sendable {
    /// 所有任务都未开始或无任务
    /// The batch is empty or idle.
    case idle
    /// 至少有一个任务正在上传
    /// The batch is transferring data.
    case uploading
    /// 所有任务都已暂停
    /// The batch is paused.
    case paused
    /// 所有任务都已完成
    /// The batch has completed.
    case completed
}

// MARK: - 上传任务泛型结构体 / Typed upload task
/// 上传队列中一次独立提交的进度、状态和模型。
/// A snapshot of one upload task.
///
/// 通过管理器的 getTask(id:) 获取。客户端支持 Decodable 与 CryoJSONParseable，
/// 独立初始化沿用 CryoJSONParseable。显式要求模型时无法解码将进入 failed。
/// Read tasks with `getTask(id:)`. Client queues accept Decodable or CryoJSONParseable models. Standalone queues require the latter. Decoding errors fail the task.
public struct CryoUploadTask<Model: Sendable>: Identifiable, Equatable, Sendable {
    /// 任务唯一ID
    /// The unique task identifier.
    public let id: UUID
    /// 上传的文件项
    /// Files submitted together in this task.
    public let files: [CryoUploadFile]
    /// 上传进度 0~1
    /// Fraction uploaded, from zero to one.
    public var progress: Double
    /// 当前任务状态
    /// Current upload state.
    public var state: CryoUploadState
    /// 关联的 Alamofire 请求对象
    /// The associated Alamofire request.
    public var response: DataRequest?
    /// 上传任务的 CryoResult 结果信息
    /// The result of the upload request.
    public var cryoResult: CryoResult?
    /// 上传后自动解析的响应数据模型
    /// The response model decoded after upload.
    public var model: Model?
    /// 最后一次传输、业务或解码失败的具体原因。
    /// The latest transport, business or decoding failure.
    public internal(set) var failure: CryoFailure?
    /// 排队时的登录边界，重试和恢复不得改用新账号。
    /// Capture the account at enqueue time and reject retries or resumes under a different login.
    var generation: UUID?
    /// 本次尝试的暂停状态，创建底层任务前也可以安全暂停。
    /// Allow this attempt to pause even before the underlying task exists.
    var control: TransferControl?
    /// 判断两个任务是否同一任务（根据ID）
    /// Compares upload tasks by identifier.
    ///
    /// - Parameters:
    ///   - lhs: 左侧任务。 First task.
    ///   - rhs: 右侧任务。 Second task.
    /// - Returns: 两者的任务标识是否相同。 True if both task identifiers match.
    public static func == (lhs: CryoUploadTask<Model>, rhs: CryoUploadTask<Model>) -> Bool { lhs.id == rhs.id }
}

// MARK: - 上传管理器（支持泛型模型，批量/单个任务管理） / Individual and batch uploads
/// 管理上传队列。一个任务可包含多个文件，支持暂停、恢复、取消和观察进度。
/// Queues multipart submissions and supports pausing, resuming, cancelling and monitoring each task.
///
/// 推荐通过客户端的 uploadManager 创建，复用登录会话和响应规则。客户端支持
/// Decodable 或 CryoJSONParseable 模型，独立初始化要求 CryoJSONParseable。
/// 模型都需要遵循 Sendable。解码失败时任务进入 failed，不会重新上传文件。
/// Use the client’s upload manager to reuse sessions and response rules. Models must be Sendable and support Decodable or CryoJSONParseable. Standalone queues require CryoJSONParseable. Decoding errors fail the task.
///
/// ### 独立队列示例 / Standalone queue example
/// ```swift
/// // 服务返回 {"status":200,"data":{"url":"https://example.com/image.png"}}。 Sample server response.
/// struct UploadModel: CryoJSONParseable, Sendable {
///     let url: String
///     init?(json: JSON) {
///         guard let url = json["url"].string else { return nil }
///         self.url = url
///     }
/// }
///
/// // 配置成功码和提取字段即可，模型会收到 data 中的对象。 Set the success code and extract data for the model.
/// let interceptor = CryoDefaultInterceptor(
///     responseConfig: .standard(codeKey: "status", successCodes: [200])
/// )
/// let manager = CryoUploadManager<UploadModel>(
///     uploadURL: URL(string: "https://example.com/upload")!,
///     interceptor: interceptor
/// )
/// let file = CryoUploadFile(data: imageData, name: "image", fileName: "photo.jpg", mimeType: "image/jpeg")
/// let taskID = await manager.addTask(files: [file])
/// await manager.startTask(id: taskID)
/// ```
/// - SeeAlso: ``CryoUploadFile``, ``CryoUploadTask``
public actor CryoUploadManager<Model: Sendable> {
    // MARK: - 基本属性 / Manager settings
    /// 队列唯一标识
    /// Identifies this upload queue.
    public let identifier: String
    /// 全局上传API接口URL
    /// The endpoint URL shared by queued uploads.
    public let uploadURL: URL
    /// 全局表单参数
    /// Form fields shared by queued uploads.
    public let parameters: CryoParameters?
    /// 全局HTTP请求头
    /// HTTP headers shared by queued uploads.
    public let headers: HTTPHeaders?
    /// 最大并发上传数
    /// Maximum simultaneous uploads.
    public var maxConcurrentUploads: Int = 0

    // 任务存储 Stored tasks
    internal var tasks: [UUID: CryoUploadTask<Model>] = [:]
    /// 客户端工厂使用的队列配置，独立初始化时为空。
    /// Client queue settings, absent for standalone managers.
    private let queue: QueueConfiguration?
    /// 客户端上传端点。
    /// Client upload endpoint.
    private let endpoint: CryoEndpoint?
    /// 显式选择的严格解码方式。
    /// Selected strict model decoder.
    private let decode: @Sendable (Data) throws -> Model
    private let session: Session
    private let logging: CryoLogConfiguration
    /// 暂停只释放名额，取消或完成才移除请求批次。
    /// Pausing frees a slot. Only cancellation or completion ends an attempt.
    private var running = Set<UUID>()
    private var attempts: [UUID: UUID] = [:]
    /// 等待可用并发名额的任务，暂停和取消时按 ID 移除。
    /// Tasks awaiting a slot, removed by ID on pause or cancellation.
    private var pendingQueue = PendingTransfers()
    /// 立即失败的任务由当前循环继续调度，避免连续无效文件递归启动下一项。
    /// Drain synchronous failures in the same loop to avoid recursive scheduling.
    private var scheduling = false

    /// 业务拦截器（必须继承 CryoDefaultInterceptor）
    /// Business interceptor based on CryoDefaultInterceptor.
    internal var interceptor: CryoDefaultInterceptor
    /// Token 管理
    /// Token management
    internal var tokenManager: CryoTokenManaging
    // MARK: - 链式闭包事件属性 / Callback storage
    /// 单任务状态更新回调（每当某个上传任务变化时触发）
    /// Status changes for one upload.
    private var _onUploadDidUpdate: (@MainActor @Sendable (CryoUploadTask<Model>) -> Void)?
    /// 批量总体进度或批量状态更新回调（如所有任务进度、整体状态变化时触发）
    /// Overall progress and state changes.
    private var _onProgressUpdate: (@MainActor @Sendable (Double, CryoUploadBatchState) -> Void)?
    /// 所有任务列表变化回调（任务有增删或状态变更时触发，含全部状态）
    /// Snapshots of all tasks after additions, removals or state changes.
    private var _onTasksUpdate: (@MainActor @Sendable ([CryoUploadTask<Model>]) -> Void)?
    /// 未完成任务列表变化回调（上传中、等待、暂停、失败等非完成状态变化时触发）
    /// Snapshots of unfinished tasks, including failures.
    private var _onActiveTasksUpdate: (@MainActor @Sendable ([CryoUploadTask<Model>]) -> Void)?
    /// 已完成任务列表变化回调（完成任务变化时触发）
    /// Completed upload snapshots.
    private var _onCompletedTasksUpdate: (@MainActor @Sendable ([CryoUploadTask<Model>]) -> Void)?
    /// 失败任务列表变化回调（任务失败相关变化时触发）
    /// Failed upload snapshots.
    private var _onFailureTasksUpdated: (@MainActor @Sendable ([CryoUploadTask<Model>]) -> Void)?
    
    
    /// 初始化方法（必填上传URL、拦截器，其它参数可选）
    /// Creates a queue for one upload URL and interceptor.
    ///
    /// - Parameters:
    ///   - identifier: 队列唯一ID，默认自动生成。 Queue identifier used for lookup and reuse.
    ///   - uploadURL: 上传API接口URL。 Destination URL for uploads.
    ///   - parameters: 全局表单参数。 Multipart text fields sent with the files.
    ///   - headers: 全局HTTP请求头。 Request headers that override matching defaults.
    ///   - maxConcurrentUploads: 最大并发上传数。 Maximum simultaneous uploads.
    ///   - interceptor: 可直接传入配置好响应规则的 CryoDefaultInterceptor。 Interceptor for request preparation and response handling.
    ///   - session: 请求会话，建议与 CryoRequest 配置共用。 Alamofire session used for transport.
    ///   - logging: 调试日志配置，DEBUG 默认详细输出，Release 不输出。 Logging configuration for this operation.
    ///   - tokenManager: Token管理器，默认使用 CryoDefaultTokenManager。 Credential source used to access tokens.
    ///
    /// - Note: 必须正确配置 interceptor 和 Model 泛型。 Configure both the interceptor and the model type.
    public init(
        identifier: String = UUID().uuidString,
        uploadURL: URL,
        parameters: CryoParameters? = nil,
        headers: HTTPHeaders? = nil,
        maxConcurrentUploads: Int = 3,
        interceptor: CryoDefaultInterceptor,
        tokenManager: CryoTokenManaging = CryoDefaultTokenManager(),
        session: Session = .default,
        logging: CryoLogConfiguration = .init()
    ) where Model: CryoJSONParseable {
        queue = nil
        endpoint = nil
        decode = { try BusinessModel.decode(Model.self, json: JSON(data: $0, options: .fragmentsAllowed)) }
        self.session = session
        self.logging = logging
        self.identifier = identifier
        self.uploadURL = uploadURL
        self.parameters = parameters
        self.headers = headers
        self.maxConcurrentUploads = max(1, maxConcurrentUploads)
        self.interceptor = interceptor
        self.tokenManager = tokenManager
    }

    /// 使用客户端的会话和接口配置，每次开始上传都创建独立认证上下文。
    /// Reuse the client session and endpoint settings with a new authentication context for each attempt.
    init(identifier: String, queue: QueueConfiguration, endpoint: CryoEndpoint, url: URL,
         limit: Int, decode: @escaping @Sendable (Data) throws -> Model) {
        self.queue = queue
        self.endpoint = endpoint
        self.decode = decode
        session = queue.config.session
        logging = queue.config.logging
        self.identifier = identifier
        uploadURL = url
        parameters = nil
        headers = nil
        maxConcurrentUploads = limit
        interceptor = CryoDefaultInterceptor()
        tokenManager = queue.config.tokenManager
    }

    // MARK: - 链式闭包事件注册 / Callback registration
    /// 注册单任务更新事件
    /// Observes individual upload changes.
    ///
    /// - Parameter handler: 任务更新回调。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func uploadDidUpdate(_ handler: @escaping @MainActor @Sendable (CryoUploadTask<Model>) -> Void) -> Self {
        self._onUploadDidUpdate = handler
        return self
    }
    /// 注册总体进度与批量状态变化事件
    /// Observes aggregate progress and batch state.
    ///
    /// - Parameter handler: 总体进度变化回调。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onProgressUpdate(_ handler: @escaping @MainActor @Sendable (Double, CryoUploadBatchState) -> Void) -> Self {
        self._onProgressUpdate = handler
        return self
    }
    /// 注册任务列表整体变化事件
    /// Observes changes to the full task list.
    ///
    /// - Parameter handler: 所有任务变化回调。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onTasksUpdate(_ handler: @escaping @MainActor @Sendable ([CryoUploadTask<Model>]) -> Void) -> Self {
        self._onTasksUpdate = handler
        return self
    }
    /// 注册未完成任务列表变化事件
    /// Observes changes to unfinished tasks.
    ///
    /// - Parameter handler: 未完成任务变化回调。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onActiveTasksUpdate(_ handler: @escaping @MainActor @Sendable ([CryoUploadTask<Model>]) -> Void) -> Self {
        self._onActiveTasksUpdate = handler
        return self
    }
    
    /// 注册已失败任务列表变化事件
    /// Observes changes to failed tasks.
    ///
    /// - Parameter handler: 失败任务变化回调。 Receives the current failed uploads.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onFailureTasksUpdated(_ handler: @escaping @MainActor @Sendable ([CryoUploadTask<Model>]) -> Void) -> Self {
        self._onFailureTasksUpdated = handler
        return self
    }
    
    
    /// 注册已完成任务列表变化事件
    /// Observes changes to completed tasks.
    ///
    /// - Parameter handler: 已完成任务变化回调。 Receives updates for this subscription.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult
    public func onCompletedTasksUpdate(_ handler: @escaping @MainActor @Sendable ([CryoUploadTask<Model>]) -> Void) -> Self {
        self._onCompletedTasksUpdate = handler
        return self
    }

    // MARK: - 任务注册与启动 / Task registration and startup
    /// 添加上传任务（只需文件，API和参数全局统一）
    /// Enqueues files as one task using the shared URL and form fields.
    ///
    /// - Parameter files: 上传文件项数组。 Files submitted in a single multipart form.
    /// - Returns: 新建任务ID。 The new task identifier.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let taskID = await uploadManager.addTask(files: [fileItem])
    /// ```
    public func addTask(files: [CryoUploadFile]) -> UUID {
        let id = UUID()
        let task = CryoUploadTask<Model>(
            id: id,
            files: files,
            progress: 0,
            state: .idle,
            response: nil,
            cryoResult: nil,
            model: nil, generation: queue?.scope?.id
        )
        tasks[id] = task
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
        return id
    }
    
    /// 启动单任务
    /// Starts the specified upload.
    ///
    /// - Parameter id: 任务ID。 Task identifier.
    public func startTask(id: UUID) {
        guard var task = tasks[id], [.idle, .paused, .cancelled, .failed].contains(task.state) else { return }
        let previous = task.state
        if task.state == .failed || task.state == .cancelled {
            task.progress = 0
            task.failure = nil
            task.response = nil
            task.cryoResult = nil
        }
        if running.count < maxConcurrentUploads {
            task.state = .uploading
            tasks[id] = task
            pendingQueue.remove(id)
            running.insert(id)
            if task.generation != queue?.scope?.id {
                releaseTask(id)
                task.control = nil
                task.state = .failed
                task.failure = .wrapping(CryoTransferError.accountChanged, response: nil, responseData: nil)
                tasks[id] = task
                notifySingleTaskUpdate(task: task)
                notifyTaskListUpdate()
                notifyProgressAndBatchState()
                return
            }
            // 同步校验失败已由 finish 发送失败快照，不能再补发上传中。 Synchronous validation failures already report their final state. Skip the start notification.
            defer {
                if let started = tasks[id], started.state == .uploading {
                    notifySingleTaskUpdate(task: started)
                    notifyTaskListUpdate()
                    notifyProgressAndBatchState()
                }
            }
            if let control = task.control, attempts[id] != nil {
                control.resume()
                return
            }
            let attempt = UUID()
            attempts[id] = attempt
            if let queue, let endpoint {
                do {
                    let policy = RequestPolicy(endpoint, config: queue.config, headers: [])
                    guard task.generation == nil || task.generation == policy.generation else {
                        throw CryoTransferError.accountChanged
                    }
                    let result = try MultipartUpload.start(endpoint, config: queue.config, policy: policy,
                                                           files: task.files, parameters: [:])
                    observe(result, task: task, attempt: attempt)
                } catch {
                    finish(id, attempt, .failure(.wrapping(error, response: nil, responseData: nil)))
                }
                return
            }
            let authenticationContext = interceptor.authenticationSession == nil
                ? nil
                : RequestAuthenticationContext()
            let interceptorAdapter = InterceptorAdapter(
                interceptor: interceptor,
                tokenManager: tokenManager,
                authenticationSession: interceptor.authenticationSession,
                authenticationContext: authenticationContext
            )
            let files = task.files
            let request = session.upload(
                multipartFormData: { [parameters] multipart in
                    for item in files {
                        switch item.file {
                        case .fileData(let data):
                            let fileName = item.fileName ?? UUID().uuidString
                            let mimeType = item.mimeType ?? "application/octet-stream"
                            multipart.append(data, withName: item.name, fileName: fileName, mimeType: mimeType)
                        case .fileURL(let url):
                            let fileName = item.fileName ?? url.lastPathComponent
                            let mimeType = item.mimeType ?? mimeTypeForURL(url).mime
                            multipart.append(url, withName: item.name, fileName: fileName, mimeType: mimeType)
                        }
                    }
                    parameters?.forEach { key, value in
                        if let str = value as? String {
                            multipart.append(str.data(using: .utf8)!, withName: key)
                        }
                        if let int = value as? Int {
                            multipart.append("\(int)".data(using: .utf8)!, withName: key)
                        }
                        // 其它类型可扩展 Other field types require explicit handling.
                    }
                },
                to: uploadURL,
                headers: headers,
                interceptor: interceptorAdapter
            )
            .validate(statusCode: 200..<300)
            if !session.startRequestsImmediately { request.resume() }
            let result = CryoResult(request: request, session: session, logging: logging,
                                    interceptor: interceptor, authenticationContext: authenticationContext)
            observe(result, task: task, attempt: attempt)
        } else {
            pendingQueue.append(id)
            task.state = .idle
            tasks[id] = task
            if previous != .idle {
                notifySingleTaskUpdate(task: task)
                notifyTaskListUpdate()
                notifyProgressAndBatchState()
            }
        }
    }
    
    // MARK: - 单任务控制（暂停、恢复、取消、删除） / Individual task controls
    
    /// 暂停任务
    /// Pauses one upload.
    ///
    /// - Parameter id: 任务ID。 Task identifier.
    public func pauseTask(id: UUID) {
        if var task = tasks[id], task.state == .uploading || pendingQueue.contains(id) {
            pendingQueue.remove(id)
            task.control?.pause()
            running.remove(id)
            task.state = .paused
            tasks[id] = task
            notifyTaskListUpdate()
            notifyProgressAndBatchState()
            notifySingleTaskUpdate(task: task)
            Task { self.checkAndStartNext() }
        }
    }
    /// 恢复暂停的底层请求，失败或取消后重新创建上传。
    /// Continues a paused transfer or recreates the upload after failure or cancellation.
    ///
    /// - Parameter id: 任务ID。 Task identifier.
    public func resumeTask(id: UUID) {
        startTask(id: id)
    }

    private func releaseTask(_ id: UUID) {
        pendingQueue.remove(id)
        attempts[id] = nil
        tasks[id]?.response?.cancel()
        if running.remove(id) != nil { Task { self.checkAndStartNext() } }
    }

    /// 取消任务(可恢复)
    /// Cancels an upload and keeps it available for restart.
    ///
    /// 已取消任务单独列在 `cancelledTasks` 中，可用 `resumeTask` 或 `batchResume` 重新排队。
    /// Find cancelled tasks in `cancelledTasks` and requeue them with `resumeTask` or `batchResume`.
    /// - Parameter id: 任务ID。 Task identifier.
    public func cancelTask(id: UUID) {
        if var task = tasks[id], [.uploading, .paused, .idle, .failed].contains(task.state) {
            releaseTask(id)
            task.control = nil
            task.response = nil
            task.cryoResult = nil
            task.state = .cancelled
            tasks[id] = task
            notifyTaskListUpdate()
            notifyProgressAndBatchState()
            notifySingleTaskUpdate(task: task)
        }
    }
    
    /// 删除任务(无法恢复)
    /// Permanently removes a task from this queue.
    ///
    /// - Parameter id: 任务ID。 Task identifier.
    public func deleteTask(id: UUID) {
        releaseTask(id)
        tasks[id] = nil
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    
    // MARK: - 批量任务控制 / Batch task controls
    
    /// 批量暂停
    /// Pauses selected uploads.
    ///
    /// - Parameter ids: 任务ID组。 Identifiers of the tasks to update.
    public func batchPause(ids: [UUID]) {
        for id in ids { pauseTask(id: id) }
    }
    
    /// 批量开始
    /// Starts or resumes selected uploads.
    ///
    /// - Parameter ids: 任务ID组。 Identifiers of the tasks to update.
    public func batchResume(ids: [UUID]) {
        for id in ids { resumeTask(id: id) }
    }
    /// 批量取消
    /// Cancels selected uploads.
    ///
    /// - Parameter ids: 任务ID组。 Identifiers of the tasks to update.
    public func batchCancel(ids: [UUID]) {
        for id in ids { cancelTask(id: id) }
    }
    /// 批量删除
    /// Permanently removes selected tasks.
    ///
    /// - Parameter ids: 任务ID组。 Identifiers of the tasks to update.
    public func batchDelete(ids: [UUID]) {
        for id in ids { deleteTask(id: id) }
    }
    
    /// 取消全部任务(可恢复)
    /// Cancels all uploads and keeps them available for restart.
    ///
    /// 已取消任务单独列在 `cancelledTasks` 中，可用 `resumeTask` 或 `batchResume` 重新排队。
    /// Find cancelled tasks in `cancelledTasks` and requeue them with `resumeTask` or `batchResume`.
    public func cancelAllTasks() {
        let ids = allTaskIDs()
        for id in ids { cancelTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    
    /// 暂停全部任务
    /// Pauses all uploads.
    public func stopAllTasks() {
        let ids = allTaskIDs()
        batchPause(ids: ids)
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 删除全部任务
    /// Permanently removes every upload task.
    public func deleteAllTasks() {
        let ids = allTaskIDs()
        for id in ids { deleteTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    
    /// 开启全部任务
    /// Starts all eligible uploads.
    public func startAllTasks() {
        let ids = allTaskIDs()
        for id in ids { startTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 取消所有已失败任务(可恢复)
    /// Marks failed tasks as cancelled so they can be restarted.
    ///
    /// 已取消任务单独列在 `cancelledTasks` 中，可用 `resumeTask` 或 `batchResume` 重新排队。
    /// Find cancelled tasks in `cancelledTasks` and requeue them with `resumeTask` or `batchResume`.
    public func cancelAllFailedTasks() {
        let ids = failedTasks().map { $0.id }
        for id in ids { cancelTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 删除所有已失败任务(不可恢复,彻底删除任务)
    /// Permanently removes failed tasks.
    public func deleteAllFailedTasks() {
        let ids = failedTasks().map { $0.id }
        for id in ids { deleteTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    
    // MARK: - 上传进度与完成回调 / Upload progress and completion
    private func onProgress(id: UUID, attempt: UUID, progress: Double) async {
        guard attempts[id] == attempt, running.contains(id), var task = tasks[id] else { return }
        task.progress = progress
        tasks[id] = task
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
        notifySingleTaskUpdate(task: task)
    }
    /// 新旧队列均复用普通响应管线。模型解码失败不重新提交文件。
    /// Both queue styles use ordinary response handling. A decoding failure never resubmits a file.
    private func observe(_ result: CryoResult, task: CryoUploadTask<Model>, attempt: UUID) {
        var current = task
        let id = task.id
        current.cryoResult = result
        current.response = result.handle.transfer?.request
        current.control = current.response.map(TransferControl.init)
        tasks[id] = current
        result.progress { [weak self] progress in
            Task { await self?.onProgress(id: id, attempt: attempt, progress: progress) }
        }
        result.handleInterceptedResponse(completeData: false, transform: { [decode] in try decode($0) },
            transformErrorMessage: { $0.localizedDescription }, success: .callback { [weak self] model in
                Task { await self?.finish(id, attempt, .success(model)) }
            }, failure: { [weak self] failure in
                Task { await self?.finish(id, attempt, .failure(failure)) }
            })
    }

    /// 只交付仍属于当前尝试的结果，释放并发名额后推进队列。
    /// Deliver only the current attempt, free its slot and advance the queue.
    private func finish(_ id: UUID, _ attempt: UUID, _ result: Result<Model, CryoFailure>) {
        guard attempts[id] == attempt, var task = tasks[id] else { return }
        attempts[id] = nil
        task.control = nil
        running.remove(id)
        pendingQueue.remove(id)
        switch result {
        case .success(let model):
            task.progress = 1
            task.model = model
            task.state = .completed
        case .failure(let failure):
            task.failure = failure
            task.state = failure.kind == .cancelled ? .cancelled : .failed
        }
        tasks[id] = task
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
        notifySingleTaskUpdate(task: task)
        checkAndStartNext()
    }

    // MARK: - 调度与并发控制 / Concurrency and scheduling
    private func checkAndStartNext() {
        guard !scheduling else { return }
        scheduling = true
        defer { scheduling = false }
        while running.count < maxConcurrentUploads, let nextId = pendingQueue.popFirst() {
            if let task = tasks[nextId], task.state == .idle {
                startTask(id: nextId)
            }
        }
        notifyProgressAndBatchState()
    }

    // MARK: - 事件推送 / Event delivery
    /// 通知单个任务变化
    /// Notify observers of one task.
    private func notifySingleTaskUpdate(task: CryoUploadTask<Model>) {
        if let handler = _onUploadDidUpdate {
            DispatchQueue.main.async { handler(task) }
        }
    }
    /// 按管理器生成快照的顺序交给主队列，避免旧进度覆盖新状态。
    /// Dispatch ordered snapshots on the main queue and build only the lists observers requested.
    /// 只为已注册的观察者创建快照，避免每次进度变化都复制全部任务。
    private func notifyTaskListUpdate() {
        if let handler = _onTasksUpdate {
            let all = allTasks()
            DispatchQueue.main.async { handler(all) }
        }
        if let handler = _onActiveTasksUpdate {
            let active = activeTasks()
            DispatchQueue.main.async { handler(active) }
        }
        if let handler = _onCompletedTasksUpdate {
            let completed = completedTasks()
            DispatchQueue.main.async { handler(completed) }
        }
        if let handler = _onFailureTasksUpdated {
            let failed = failedTasks()
            DispatchQueue.main.async { handler(failed) }
        }
    }

    /// 一次遍历计算进度和批次状态。取消项不计入总数，失败项仍占进度分母。
    /// Compute progress and state in one pass. Count failed tasks and exclude cancelled ones.
    private func notifyProgressAndBatchState() {
        guard let handler = _onProgressUpdate else { return }
        var count = 0, completed = 0
        var sum = 0.0
        var uploading = false, paused = false
        for task in tasks.values where task.state != .cancelled {
            count += 1
            sum += min(task.progress, 1)
            switch task.state {
            case .completed: completed += 1
            case .uploading: uploading = true
            case .paused: paused = true
            default: break
            }
        }
        let progress = count == 0 ? 1.0 : sum / Double(count)
        let batch: CryoUploadBatchState
        if count > 0 && completed == count { batch = .completed }
        else if uploading { batch = .uploading }
        else if paused { batch = .paused }
        else { batch = .idle }
        DispatchQueue.main.async { handler(progress, batch) }
    }

    // MARK: - 查询接口 / Task queries
    /// 获取所有任务
    /// Lists all upload tasks.
    ///
    /// - Returns: 所有上传任务。 All tasks in the queue.
    public func allTasks() -> [CryoUploadTask<Model>] {
        Array(tasks.values)
    }
    /// 获取所有未完成（进行中/待处理/失败/暂停）任务
    /// Lists pending, running, failed and paused tasks.
    ///
    /// - Returns: 未完成任务列表。 Tasks that are neither completed nor cancelled.
    public func activeTasks() -> [CryoUploadTask<Model>] {
        tasks.values.filter { $0.state != .completed && $0.state != .cancelled }
    }
    /// 获取所有已完成任务
    /// Lists successful uploads.
    ///
    /// - Returns: 已完成任务列表。 All completed tasks.
    public func completedTasks() -> [CryoUploadTask<Model>] {
        tasks.values.filter { $0.state == .completed }
    }
    /// 获取所有已失败任务
    /// Lists failed uploads.
    ///
    /// - Returns: 已失败任务列表。 All failed tasks.
    public func failedTasks() -> [CryoUploadTask<Model>] {
        tasks.values.filter { $0.state == .failed }
    }
    /// 获取所有已取消任务
    /// Lists cancelled uploads.
    ///
    /// - Returns: 已取消任务列表。 All cancelled tasks.
    public func cancelledTasks() -> [CryoUploadTask<Model>] {
        tasks.values.filter { $0.state == .cancelled }
    }
    /// 获取指定任务
    /// Returns the matching upload, if present.
    ///
    /// - Parameter id: 任务ID。 Task identifier.
    /// - Returns: 指定上传任务。 The requested task or nil if absent.
    public func getTask(id: UUID) -> CryoUploadTask<Model>? {
        tasks[id]
    }
    /// 获取所有任务ID
    /// Lists all upload identifiers.
    ///
    /// - Returns: 所有任务ID。 All task identifiers.
    public func allTaskIDs() -> [UUID] {
        Array(tasks.keys)
    }
}
