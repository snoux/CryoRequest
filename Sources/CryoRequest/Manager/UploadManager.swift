import Foundation
import Alamofire
import SwiftyJSON

// MARK: - 上传文件来源
/// 上传文件来源（支持本地URL或内存二进制数据）
///
/// - fileURL: 本地文件路径
/// - fileData: 内存二进制数据
public enum CryoUploadFileSource: Sendable {
    /// 本地文件路径
    case fileURL(URL)
    /// 内存二进制数据
    case fileData(Data)
}

// MARK: - 上传文件项
/// 上传任务中的单个文件描述，支持本地文件和内存数据。
///
/// - file: 文件来源（URL或Data）
/// - name: 此文件对应的表单字段名
/// - fileName: 文件名（对于Data类型必填，URL类型默认lastPathComponent）
/// - mimeType: MIME类型（可选，建议Data类型传）
///
/// ### 使用示例
/// ```swift
/// let fileItem1 = CryoUploadFile(fileURL: someURL, name: "image")
/// let fileItem2 = CryoUploadFile(data: imageData, name: "image", fileName: "photo.png", mimeType: "image/png")
/// ```
public struct CryoUploadFile: Sendable {
    /// 从本地文件或内存提供内容。
    public let file: CryoUploadFileSource
    /// 表单字段名，默认 file。
    public let name: String
    /// 服务端收到的文件名，本地 URL 默认取末段。
    public let fileName: String?
    /// 未设置时按扩展名推断，本地类型未知或传入 Data 时使用通用二进制类型。
    public let mimeType: String?
    
    /// 以本地文件初始化
    ///
    /// - Parameters:
    ///   - fileURL: 本地文件URL
    ///   - name: 表单字段名，默认"file"
    ///   - fileName: 文件名，默认取URL最后一段
    ///   - mimeType: MIME类型
    public init(fileURL: URL, name: String = "file", fileName: String? = nil, mimeType: String? = nil) {
        self.file = .fileURL(fileURL)
        self.name = name
        self.fileName = fileName
        self.mimeType = mimeType
    }
    
    /// 以内存二进制数据初始化
    ///
    /// - Parameters:
    ///   - data: 文件二进制数据
    ///   - name: 表单字段名，默认"file"
    ///   - fileName: 文件名（必填）
    ///   - mimeType: MIME类型
    public init(data: Data, name: String = "file", fileName: String, mimeType: String? = nil) {
        self.file = .fileData(data)
        self.name = name
        self.fileName = fileName
        self.mimeType = mimeType
    }
}

// MARK: - 上传状态
/// 上传任务状态枚举
///
/// - idle: 任务处于等待状态
/// - uploading: 任务正在上传
/// - paused: 任务已暂停
/// - completed: 任务已完成
/// - failed: 任务失败
/// - cancelled: 任务已取消
public enum CryoUploadState: String, Sendable {
    /// 任务处于等待状态
    case idle
    /// 任务正在上传
    case uploading
    /// 任务已暂停
    case paused
    /// 任务已完成
    case completed
    /// 任务失败
    case failed
    /// 任务已取消
    case cancelled
}

// MARK: - 批量上传整体状态
/// 批量上传状态（用于整体进度与控制）
///
/// - idle: 所有任务都未开始或无任务
/// - uploading: 至少有一个任务正在上传
/// - paused: 所有任务都已暂停
/// - completed: 所有任务都已完成
public enum CryoUploadBatchState: String, Sendable {
    /// 所有任务都未开始或无任务
    case idle
    /// 至少有一个任务正在上传
    case uploading
    /// 所有任务都已暂停
    case paused
    /// 所有任务都已完成
    case completed
}

// MARK: - 上传任务泛型结构体
/// 上传队列中一次独立提交的进度、状态和模型。
///
/// 通过管理器的 getTask(id:) 获取。客户端支持 Decodable 与 CryoJSONParseable，
/// 独立初始化沿用 CryoJSONParseable。显式要求模型时无法解码将进入 failed。
public struct CryoUploadTask<Model: Sendable>: Identifiable, Equatable, Sendable {
    /// 任务唯一ID
    public let id: UUID
    /// 上传的文件项
    public let files: [CryoUploadFile]
    /// 上传进度 0~1
    public var progress: Double
    /// 当前任务状态
    public var state: CryoUploadState
    /// 关联的 Alamofire 请求对象
    public var response: DataRequest?
    /// 上传任务的 CryoResult 结果信息
    public var cryoResult: CryoResult?
    /// 上传后自动解析的响应数据模型
    public var model: Model?
    /// 最后一次传输、业务或解码失败的具体原因。
    public internal(set) var failure: CryoFailure?
    /// 排队时的登录边界，重试和恢复不得改用新账号。
    var generation: UUID?
    /// 本次尝试的暂停状态，创建底层任务前也可以安全暂停。
    var control: TransferControl?
    /// 判断两个任务是否同一任务（根据ID）
    public static func == (lhs: CryoUploadTask<Model>, rhs: CryoUploadTask<Model>) -> Bool { lhs.id == rhs.id }
}

// MARK: - 上传管理器（支持泛型模型，批量/单个任务管理）
/// 管理上传队列。一个任务可包含多个文件，支持暂停、恢复、取消和观察进度。
///
/// 推荐通过客户端的 uploadManager 创建，复用登录会话和响应规则。客户端支持
/// Decodable 或 CryoJSONParseable 模型，独立初始化要求 CryoJSONParseable。
/// 模型都需要遵循 Sendable。解码失败时任务进入 failed，不会重新上传文件。
///
/// ### 独立队列示例
/// ```swift
/// // 服务返回 {"status":200,"data":{"url":"https://example.com/image.png"}}。
/// struct UploadModel: CryoJSONParseable, Sendable {
///     let url: String
///     init?(json: JSON) {
///         guard let url = json["url"].string else { return nil }
///         self.url = url
///     }
/// }
///
/// // 配置成功码和提取字段即可，模型会收到 data 中的对象。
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
    // MARK: - 基本属性
    /// 队列唯一标识
    public let identifier: String
    /// 全局上传API接口URL
    public let uploadURL: URL
    /// 全局表单参数
    public let parameters: CryoParameters?
    /// 全局HTTP请求头
    public let headers: HTTPHeaders?
    /// 最大并发上传数
    public var maxConcurrentUploads: Int = 0

    // 任务存储
    internal var tasks: [UUID: CryoUploadTask<Model>] = [:]
    /// 客户端工厂使用的队列配置，独立初始化时为空。
    private let queue: QueueConfiguration?
    /// 客户端上传端点。
    private let endpoint: CryoEndpoint?
    /// 显式选择的严格解码方式。
    private let decode: @Sendable (Data) throws -> Model
    private let session: Session
    private let logging: CryoLogConfiguration
    /// 暂停只释放名额，取消或完成才移除请求批次。
    private var running = Set<UUID>()
    private var attempts: [UUID: UUID] = [:]
    internal var pendingQueue: [UUID] = []
    internal var lastBatchState: CryoUploadBatchState = .idle

    /// 业务拦截器（必须继承 CryoDefaultInterceptor）
    internal var interceptor: CryoDefaultInterceptor
    /// Token 管理
    internal var tokenManager: CryoTokenManaging
    // MARK: - 链式闭包事件属性
    /// 单任务状态更新回调（每当某个上传任务变化时触发）
    private var _onUploadDidUpdate: (@MainActor @Sendable (CryoUploadTask<Model>) -> Void)?
    /// 批量总体进度或批量状态更新回调（如所有任务进度、整体状态变化时触发）
    private var _onProgressUpdate: (@MainActor @Sendable (Double, CryoUploadBatchState) -> Void)?
    /// 所有任务列表变化回调（任务有增删或状态变更时触发，含全部状态）
    private var _onTasksUpdate: (@MainActor @Sendable ([CryoUploadTask<Model>]) -> Void)?
    /// 未完成任务列表变化回调（上传中、等待、暂停、失败等非完成状态变化时触发）
    private var _onActiveTasksUpdate: (@MainActor @Sendable ([CryoUploadTask<Model>]) -> Void)?
    /// 已完成任务列表变化回调（完成任务变化时触发）
    private var _onCompletedTasksUpdate: (@MainActor @Sendable ([CryoUploadTask<Model>]) -> Void)?
    /// 失败任务列表变化回调（任务失败相关变化时触发）
    private var _onFailureTasksUpdated: (@MainActor @Sendable ([CryoUploadTask<Model>]) -> Void)?
    
    
    /// 初始化方法（必填上传URL、拦截器，其它参数可选）
    /// - Parameters:
    ///   - identifier: 队列唯一ID，默认自动生成
    ///   - uploadURL: 上传API接口URL
    ///   - parameters: 全局表单参数
    ///   - headers: 全局HTTP请求头
    ///   - maxConcurrentUploads: 最大并发上传数
    ///   - interceptor: 可直接传入配置好响应规则的 CryoDefaultInterceptor。
    ///   - session: 请求会话，建议与 CryoRequest 配置共用。
    ///   - logging: 调试日志配置，DEBUG 默认详细输出，Release 不输出。
    ///   - tokenManager: Token管理器，默认DefaultTokenManager
    ///
    /// - Note: 必须正确配置 interceptor 和 Model 泛型。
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

    // MARK: - 链式闭包事件注册
    /// 注册单任务更新事件
    ///
    /// - Parameter handler: 任务更新回调
    /// - Returns: Self
    @discardableResult
    public func uploadDidUpdate(_ handler: @escaping @MainActor @Sendable (CryoUploadTask<Model>) -> Void) -> Self {
        self._onUploadDidUpdate = handler
        return self
    }
    /// 注册总体进度与批量状态变化事件
    ///
    /// - Parameter handler: 总体进度变化回调
    /// - Returns: Self
    @discardableResult
    public func onProgressUpdate(_ handler: @escaping @MainActor @Sendable (Double, CryoUploadBatchState) -> Void) -> Self {
        self._onProgressUpdate = handler
        return self
    }
    /// 注册任务列表整体变化事件
    ///
    /// - Parameter handler: 所有任务变化回调
    /// - Returns: Self
    @discardableResult
    public func onTasksUpdate(_ handler: @escaping @MainActor @Sendable ([CryoUploadTask<Model>]) -> Void) -> Self {
        self._onTasksUpdate = handler
        return self
    }
    /// 注册未完成任务列表变化事件
    ///
    /// - Parameter handler: 未完成任务变化回调
    /// - Returns: Self
    @discardableResult
    public func onActiveTasksUpdate(_ handler: @escaping @MainActor @Sendable ([CryoUploadTask<Model>]) -> Void) -> Self {
        self._onActiveTasksUpdate = handler
        return self
    }
    
    /// 注册已失败任务列表变化事件
    ///
    /// - Parameter handler: 未完成任务变化回调
    /// - Returns: Self
    @discardableResult
    public func onFailureTasksUpdated(_ handler: @escaping @MainActor @Sendable ([CryoUploadTask<Model>]) -> Void) -> Self {
        self._onFailureTasksUpdated = handler
        return self
    }
    
    
    /// 注册已完成任务列表变化事件
    ///
    /// - Parameter handler: 已完成任务变化回调
    /// - Returns: Self
    @discardableResult
    public func onCompletedTasksUpdate(_ handler: @escaping @MainActor @Sendable ([CryoUploadTask<Model>]) -> Void) -> Self {
        self._onCompletedTasksUpdate = handler
        return self
    }

    // MARK: - 任务注册与启动
    /// 添加上传任务（只需文件，API和参数全局统一）
    ///
    /// - Parameter files: 上传文件项数组
    /// - Returns: 新建任务ID
    ///
    /// ### 使用示例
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
    ///
    /// - Parameter id: 任务ID
    public func startTask(id: UUID) {
        guard var task = tasks[id], [.idle, .paused, .cancelled, .failed].contains(task.state) else { return }
        if task.state == .failed || task.state == .cancelled {
            task.progress = 0
            task.failure = nil
            task.response = nil
            task.cryoResult = nil
        }
        if running.count < maxConcurrentUploads {
            task.state = .uploading
            tasks[id] = task
            pendingQueue.removeAll { $0 == id }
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
                        // 其它类型可扩展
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
            if !pendingQueue.contains(id) {
                pendingQueue.append(id)
            }
            task.state = .idle
            tasks[id] = task
        }
    }
    
    // MARK: - 单任务控制（暂停、恢复、取消、删除）
    
    /// 暂停任务
    /// - Parameter id: 任务ID
    public func pauseTask(id: UUID) {
        if var task = tasks[id], task.state == .uploading || pendingQueue.contains(id) {
            pendingQueue.removeAll { $0 == id }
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
    /// - Parameter id: 任务ID
    public func resumeTask(id: UUID) {
        startTask(id: id)
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
        if let task = tasks[id] { notifySingleTaskUpdate(task: task) }
    }

    private func releaseTask(_ id: UUID) {
        pendingQueue.removeAll { $0 == id }
        attempts[id] = nil
        tasks[id]?.response?.cancel()
        if running.remove(id) != nil { Task { self.checkAndStartNext() } }
    }

    /// 取消任务(可恢复)
    /// 取消的任务不会出现在未完成任务组中
    /// 可通过`cancelledTasks`方法获取已取消的任务组
    /// 通过`resumeTask`、`batchResume`将已取消任务重新加入队列并开始任务
    /// - Parameter id: 任务ID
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
    /// - Parameter id: 任务ID
    public func deleteTask(id: UUID) {
        releaseTask(id)
        tasks[id] = nil
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    
    // MARK: - 批量任务控制
    
    /// 批量暂停
    /// - Parameter ids: 任务ID组
    public func batchPause(ids: [UUID]) {
        for id in ids { pauseTask(id: id) }
    }
    
    /// 批量开始
    /// - Parameter ids: 任务ID组
    public func batchResume(ids: [UUID]) {
        for id in ids { resumeTask(id: id) }
    }
    /// 批量取消
    /// - Parameter ids: 任务ID组
    public func batchCancel(ids: [UUID]) {
        for id in ids { cancelTask(id: id) }
    }
    /// 批量删除
    /// - Parameter ids: 任务ID组
    public func batchDelete(ids: [UUID]) {
        for id in ids { deleteTask(id: id) }
    }
    
    /// 取消全部任务(可恢复)
    /// 取消的任务不会出现在未完成任务组中
    /// 可通过`cancelledTasks`方法获取已取消的任务组
    /// 通过`resumeTask`、`batchResume`将已取消任务重新加入队列并开始任务
    public func cancelAllTasks() {
        let ids = allTaskIDs()
        for id in ids { cancelTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    
    /// 暂停全部任务
    public func stopAllTasks() {
        let ids = allTaskIDs()
        batchPause(ids: ids)
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 删除全部任务
    public func deleteAllTasks() {
        let ids = allTaskIDs()
        for id in ids { deleteTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    
    /// 开启全部任务
    public func startAllTasks() {
        let ids = allTaskIDs()
        for id in ids { startTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 取消所有已失败任务(可恢复)
    /// 取消的任务不会出现在未完成任务组中
    /// 可通过`cancelledTasks`方法获取已取消的任务组
    /// 通过`resumeTask`、`batchResume`将已取消任务重新加入队列并开始任务
    public func cancelAllFailedTasks() {
        let ids = failedTasks().map { $0.id }
        for id in ids { cancelTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    /// 删除所有已失败任务(不可恢复,彻底删除任务)
    public func deleteAllFailedTasks() {
        let ids = failedTasks().map { $0.id }
        for id in ids { deleteTask(id: id) }
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
    }
    
    // MARK: - 上传进度与完成回调
    private func onProgress(id: UUID, attempt: UUID, progress: Double) async {
        guard attempts[id] == attempt, running.contains(id), var task = tasks[id] else { return }
        task.progress = progress
        tasks[id] = task
        notifyTaskListUpdate()
        notifyProgressAndBatchState()
        notifySingleTaskUpdate(task: task)
    }
    /// 新旧队列均复用普通响应管线。模型解码失败不重新提交文件。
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
    private func finish(_ id: UUID, _ attempt: UUID, _ result: Result<Model, CryoFailure>) {
        guard attempts[id] == attempt, var task = tasks[id] else { return }
        attempts[id] = nil
        task.control = nil
        running.remove(id)
        pendingQueue.removeAll { $0 == id }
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

    // MARK: - 调度与并发控制
    private func checkAndStartNext() {
        while running.count < maxConcurrentUploads, !pendingQueue.isEmpty {
            let nextId = pendingQueue.removeFirst()
            if let task = tasks[nextId], task.state == .idle {
                startTask(id: nextId)
            }
        }
        notifyProgressAndBatchState()
    }

    // MARK: - 事件推送
    /// 通知单个任务变化
    private func notifySingleTaskUpdate(task: CryoUploadTask<Model>) {
        if let handler = _onUploadDidUpdate {
            DispatchQueue.main.async { handler(task) }
        }
    }
    /// 按管理器生成快照的顺序交给主队列，避免旧进度覆盖新状态。
    private func notifyTaskListUpdate() {
        let all = allTasks()
        let active = activeTasks()
        let completed = completedTasks()
        let failed = failedTasks()
        if let handler = _onTasksUpdate {
            DispatchQueue.main.async { handler(all) }
        }
        if let handler = _onActiveTasksUpdate {
            DispatchQueue.main.async { handler(active) }
        }
        if let handler = _onCompletedTasksUpdate {
            DispatchQueue.main.async { handler(completed) }
        }
        if let handler = _onFailureTasksUpdated {
            DispatchQueue.main.async { handler(failed) }
        }
    }
    /// 通知总体进度和批量状态
    private func notifyProgressAndBatchState() {
        let progress = calcOverallProgress()
        let batch = calcBatchState()
        if let handler = _onProgressUpdate {
            DispatchQueue.main.async { handler(progress, batch) }
        }
    }
    
    // MARK: - 进度与批量状态计算
    private func calcOverallProgress() -> Double {
        let validTasks = tasks.values.filter { $0.state != .cancelled }
        guard !validTasks.isEmpty else { return 1.0 }
        let sum = validTasks.map { min($0.progress, 1.0) }.reduce(0, +)
        return sum / Double(validTasks.count)
    }
    private func calcBatchState() -> CryoUploadBatchState {
        let validTasks = tasks.values.filter { $0.state != .cancelled }
        if validTasks.isEmpty { return .idle }
        let completedCount = validTasks.filter { $0.state == .completed }.count
        let pausedCount = validTasks.filter { $0.state == .paused }.count
        let uploadingCount = validTasks.filter { $0.state == .uploading }.count
        let idleCount = validTasks.filter { $0.state == .idle }.count
        if completedCount == validTasks.count { return .completed }
        if pausedCount == validTasks.count { return .paused }
        if uploadingCount > 0 { return .uploading }
        if idleCount > 0 && uploadingCount == 0 && pausedCount == 0 { return .idle }
        if pausedCount > 0 && uploadingCount == 0 { return .paused }
        return .idle
    }

    // MARK: - 查询接口
    /// 获取所有任务
    ///
    /// - Returns: 所有上传任务
    public func allTasks() -> [CryoUploadTask<Model>] {
        Array(tasks.values)
    }
    /// 获取所有未完成（进行中/待处理/失败/暂停）任务
    ///
    /// - Returns: 未完成任务列表
    public func activeTasks() -> [CryoUploadTask<Model>] {
        tasks.values.filter { $0.state != .completed && $0.state != .cancelled }
    }
    /// 获取所有已完成任务
    ///
    /// - Returns: 已完成任务列表
    public func completedTasks() -> [CryoUploadTask<Model>] {
        tasks.values.filter { $0.state == .completed }
    }
    /// 获取所有已失败任务
    ///
    /// - Returns: 已失败任务列表
    public func failedTasks() -> [CryoUploadTask<Model>] {
        tasks.values.filter { $0.state == .failed }
    }
    /// 获取所有已取消任务
    ///
    /// - Returns: 已取消任务列表
    public func cancelledTasks() -> [CryoUploadTask<Model>] {
        tasks.values.filter { $0.state == .cancelled }
    }
    /// 获取指定任务
    ///
    /// - Parameter id: 任务ID
    /// - Returns: 指定上传任务
    public func getTask(id: UUID) -> CryoUploadTask<Model>? {
        tasks[id]
    }
    /// 获取所有任务ID
    ///
    /// - Returns: 所有任务ID
    public func allTaskIDs() -> [UUID] {
        Array(tasks.keys)
    }
}
