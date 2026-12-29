import os
import Alamofire
import Foundation

/// 单个下载的磁盘交付和生命周期。暂停仅对本进程中的当前任务有效。
/// Controls one download and its file delivery. Pausing is limited to the current process.
public final class CryoDownloadResult: Sendable {
    /// 一次落盘的最终结果，重复读取不会再次移动文件。
    /// The final file result. Repeated reads never move the file again.
    typealias Outcome = Result<URL, CryoFailure>
    /// 保留客户端会话直到完成。
    /// Retain the client session until completion.
    private let session: Session
    /// 实际下载任务。配置错误时不会创建。
    /// Underlying download, absent for invalid configurations.
    let request: DownloadRequest?
    /// 与批量管理器共用同一个暂停状态。
    /// Pause state shared with the batch manager.
    let control: TransferControl?
    /// 等待文件落盘的主执行器回调。
    /// Main actor callback awaiting the saved file.
    private typealias Callback = @MainActor @Sendable (Outcome) -> Void
    /// 同时维护落盘结果与仍在等待它的订阅。
    /// Track both the saved result and outstanding subscribers.
    private struct State: Sendable {
        /// 确认结果后供后续订阅直接读取。
        /// Replay the result to future subscribers.
        var result: Outcome?
        /// 每个订阅单独登记，允许异步读取独立取消。
        /// Register readers separately so each can cancel independently.
        var waiting: [UUID: Callback] = [:]
    }
    /// 保护取消、落盘和订阅登记，不在锁内执行用户代码。
    /// Serialize cancellation, file placement and registration. Call user code outside the lock.
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// 生成同目录唯一中间文件，校验通过后才移动到最终位置。
    /// Use a unique staging file in the target directory until validation succeeds.
    init(_ endpoint: CryoEndpoint, config: CryoRequestConfiguration, parameters: CryoParameters?,
         headers: [HTTPHeader], fileName: String?, destination: URL?, validateJSON: Bool,
         expectedGeneration: UUID? = nil) {
        session = config.session
        let policy = RequestPolicy(endpoint, config: config, headers: headers)
        let logging = config.logging.scoped(to: endpoint)
        let started = ProcessInfo.processInfo.systemUptime
        do {
            guard endpoint.method == .get else { throw CryoTransferError.invalidConfiguration }
            switch endpoint.encoding {
            case .automatic, .query: break
            default: throw CryoTransferError.invalidConfiguration
            }
            if let expectedGeneration, policy.generation != expectedGeneration { throw CryoTransferError.accountChanged }
            var fields = policy.headers
            fields.remove(name: "Content-Type")
            fields.remove(name: "Content-Length")
            let input = try PreparedRequest(endpoint, config: config, headers: fields,
                                            parameters: .dictionary(parameters)).asURLRequest()
            guard HTTPOrigin(input.url) != nil else { throw CryoTransferError.invalidConfiguration }
            let target = try Self.target(input.url, fileName: fileName, destination: destination)
            let stage = target.deletingLastPathComponent().appendingPathComponent(".cryo-" + UUID().uuidString)
            let task = session.download(input, interceptor: policy.makeAdapter(), to: { _, _ in
                // 重试仅可替换本次尝试自己的临时文件。 A retry may replace only its own staging file.
                (stage, [.createIntermediateDirectories, .removePreviousFile])
            }).redirect(using: OriginRedirect(upstream: session.redirectHandler)).validate(statusCode: 200..<300)
            request = task
            control = TransferControl(task)
            // 注册响应前先进入 resumed，避免 Alamofire 延迟的自动启动覆盖调用方立即暂停。 Resume before registering the response so automatic startup cannot override an immediate pause.
            task.resume()
            task.responseURL(queue: .global(qos: .utility)) { response in
                defer { try? FileManager.default.removeItem(at: stage) }
                let validated = Self.validate(response, stage: stage, policy: policy, validateJSON: validateJSON)
                self.complete(validated, target: target, policy: policy, logging: logging, started: started)
            }
        } catch {
            request = nil
            control = nil
            complete(.failure(.wrapping(error, response: nil, responseData: nil)), target: nil,
                     policy: policy, logging: logging, started: started)
        }
    }

    /// 校验本地文件名，拒绝目录穿越或同时指定两种目标。
    /// Validate the local name and reject traversal or conflicting destinations.
    private static func target(_ url: URL?, fileName: String?, destination: URL?) throws -> URL {
        if let destination {
            guard destination.isFileURL, !destination.hasDirectoryPath, fileName == nil else {
                throw CryoTransferError.invalidConfiguration
            }
            return destination
        }
        let component = url?.lastPathComponent ?? ""
        let name = fileName ?? (component.isEmpty || component == "/" ? UUID().uuidString : component)
        guard !name.isEmpty, ![".", ".."].contains(name), !name.contains("/"), !name.contains("\0") else {
            throw CryoTransferError.invalidConfiguration
        }
        return try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("CryoRequest", isDirectory: true).appendingPathComponent(name)
    }

    /// 普通文件不进内存。错误正文和显式约定的 JSON 消息最多读取 64 KiB。
    /// Stream files to disk and limit error or configured JSON bodies to 64 KiB.
    private static func validate(_ response: AFDownloadResponse<URL>, stage: URL,
                                 policy: RequestPolicy, validateJSON: Bool) -> Outcome {
        if response.error?.isExplicitlyCancelledError == true { return .failure(RequestHandle.cancelled) }
        if let recorded = policy.context?.recordedHTTPFailure(status: response.response?.statusCode) {
            return .failure(recorded.failure)
        }
        let json = validateJSON && response.response?.mimeType?.lowercased().contains("json") == true
        if response.error == nil && !json { return .success(stage) }
        var data: Data?
        if let file = try? FileHandle(forReadingFrom: stage) {
            defer { try? file.close() }
            data = try? file.read(upToCount: 65537)
            if let count = data?.count, count > 65536 {
                if response.error == nil { return .failure(.init(kind: .decoding, message: "业务 JSON 超过 64 KiB")) }
                data = data.map { Data($0.prefix(65536)) }
            }
        }
        let wrapped = AFDataResponse<Data?>(request: response.request, response: response.response, data: data,
            metrics: response.metrics, serializationDuration: 0,
            result: response.error.map { .failure($0) } ?? .success(data))
        switch policy.response.interceptResponseWithCompleteData(wrapped) {
        case .success: return .success(stage)
        case .failure(let error):
            return .failure(.wrapping(error, response: response.response, responseData: data,
                                      authenticationRevision: policy.context?.revision))
        }
    }

    /// 同目录移动与取消互斥。目标已存在时 FileManager 会拒绝移动，保留原文件。
    /// Serialize the move with cancellation. Preserve any existing destination.
    private func complete(_ validated: Outcome, target: URL?, policy: RequestPolicy,
                          logging: CryoLogConfiguration, started: TimeInterval) {
        let completion = state.withLock { state -> (Outcome, [UUID: Callback])? in
            guard state.result == nil else { return nil }
            let final = validated.flatMap { stage -> Outcome in
                guard let target else { return .failure(RequestHandle.cancelled) }
                do {
                    try FileManager.default.moveItem(at: stage, to: target)
                    return .success(target)
                } catch { return .failure(.wrapping(error, response: request?.response, responseData: nil)) }
            }
            state.result = final
            defer { state.waiting.removeAll() }
            return (final, state.waiting)
        }
        guard let (final, callbacks) = completion else { return }
        var failure: CryoFailure?
        if case .failure(let error) = final { failure = error }
        if let request { logging.write(request, started: started, failure: failure, refreshed: policy.context?.didRefresh == true) }
        let error = failure
        DispatchQueue.main.async {
            if let error, policy.context?.recordedHTTPFailure(status: error.statusCode)?.consumed != true {
                (policy.response as? CryoFailureHandling)?.handleFailure(error, request: self.request?.request)
            }
            callbacks.values.forEach { $0(final) }
        }
    }

    /// 注册主队列进度，范围 0 到 1。再次设置会替换原进度回调。
    /// Replaces the main-queue progress callback. Values range from zero to one.
    ///
    /// - Parameter callback: 主队列进度回调。 Main-queue progress handler.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult public func progress(_ callback: @escaping @MainActor @Sendable (Double) -> Void) -> Self {
        request?.downloadProgress(queue: .main) { progress in
            MainActor.assumeIsolated { callback(progress.fractionCompleted) }
        }
        return self
    }

    /// 暂停当前传输，不保存跨进程恢复信息。
    /// Suspends the transfer without persisting resume data across launches.
    public func pause() { control?.pause() }

    /// 继续暂停的传输，已取消的任务不能恢复。
    /// Continues a paused transfer. Cancelled downloads cannot resume.
    public func resume() { control?.resume() }

    /// 终止传输并保留目标目录里已有的文件，完成后调用无效。
    /// Stops the transfer and preserves existing files. Has no effect after completion.
    public func cancel() {
        cancel(removing: nil)
    }

    /// 移除等待者与判断最后一位在同一临界区完成，避免误取消新订阅。
    /// Remove the waiter and check for remaining subscribers atomically.
    private func cancel(removing id: UUID?) {
        let callbacks = state.withLock { state -> [UUID: Callback]? in
            guard state.result == nil else { return nil }
            if let id {
                guard state.waiting.removeValue(forKey: id) != nil, state.waiting.isEmpty else { return nil }
            }
            state.result = .failure(RequestHandle.cancelled)
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        guard let callbacks else { return }
        request?.cancel()
        DispatchQueue.main.async { callbacks.values.forEach { $0(.failure(RequestHandle.cancelled)) } }
    }

    /// 等待落盘并在主队列返回本地文件或错误。
    /// Delivers the saved file URL or an error on the main queue.
    ///
    /// - Parameters:
    ///   - success: 成功回调。 Receives the successful result on the main actor.
    ///   - failure: 当前调用的失败回调。 Receives local failures even when shared notifications are suppressed.
    /// - Returns: 当前实例，可继续链式调用。 The same instance for chaining.
    @discardableResult public func file(success: @escaping @MainActor @Sendable (URL) -> Void,
                                        failure: @escaping @MainActor @Sendable (CryoFailure) -> Void = { _ in }) -> Self {
        observe(UUID()) { outcome in
            switch outcome {
            case .success(let url): success(url)
            case .failure(let error): failure(error)
            }
        }
        return self
    }

    /// 等待文件落盘。最后一位等待者取消时终止下载。
    /// Waits for the saved file. Cancelling the last waiter stops the download.
    ///
    /// - Returns: 已通过校验的本地 URL。 The validated local file URL.
    /// - Throws: HTTP、业务校验、写入或取消错误。 An HTTP, business validation, file or cancellation error.
    public func file() async throws -> URL {
        let id = UUID()
        let stream = AsyncThrowingStream<URL, Error> { continuation in
            observe(id) { continuation.yield(with: $0.mapError { $0 as Error }) }
        }
        defer { if Task.isCancelled { cancel(removing: id) } }
        var iterator = stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return value
    }

    /// 已完成时异步回放文件地址，其余读取等落盘后统一交付。
    /// Replay the saved URL asynchronously or wait until the file is ready.
    private func observe(_ id: UUID, callback: @escaping Callback) {
        let outcome = state.withLock { state -> Outcome? in
            if state.result == nil { state.waiting[id] = callback }
            return state.result
        }
        if let outcome { DispatchQueue.main.async { callback(outcome) } }
    }
}
