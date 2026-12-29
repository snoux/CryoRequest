import Foundation
import Alamofire
import SwiftyJSON
import os

// MARK: - 流式请求结果对象 / Streaming results

/// 单次流式请求的响应读取入口。
/// Provides readers for one streaming response.
///
/// 封装 Alamofire DataStreamRequest，提供多种流式数据消费接口：
/// - 支持原始数据块、SwiftyJSON、Decodable、SSE、自动模型判定等异步流 Streams raw chunks, SwiftyJSON, Decodable models and SSE with automatic model detection.
/// - 支持自动内容类型判定、流式调试日志、流控制器 Supports content type detection, stream logging and stream controls.
///
/// ### 使用示例 / Example
/// ```swift
/// let stream = CryoStreamResult(request: dataStreamRequest)
/// for try await data in stream.dataStream() { ... }
/// ```
public final class CryoStreamResult: Sendable {
    /// 底层 Alamofire DataStreamRequest
    /// The underlying Alamofire stream request.
    public let request: DataStreamRequest

    private let session: Session
    private let consumers = RequestConsumers()
    private let logging: CryoLogConfiguration
    private let started = ProcessInfo.processInfo.systemUptime

    /// 创建单次流结果。
    /// Wraps a single streaming request.
    ///
    /// - Parameters:
    ///   - request: 已创建的 Alamofire 流请求。 The underlying stream request.
    ///   - session: 请求所属会话，保持至传输结束。 Alamofire session used for transport.
    ///   - logging: 调试日志设置，DEBUG 默认详细输出，Release 不输出。 Logging configuration for this operation.
    public init(request: DataStreamRequest, session: Session = .default, logging: CryoLogConfiguration = .init()) {
        self.request = request
        self.session = session
        self.logging = logging
        if logging.level != .off { observe(logging) }
    }

    /// 主动取消底层传输，影响当前请求的全部消费者。
    /// Cancels the underlying transfer for all readers.
    public func cancel() { request.cancel() }

    private func observe(_ config: CryoLogConfiguration) {
        #if DEBUG
        request.responseStream { [weak request, started] chunk in
            if case .complete = chunk.event, let request {
                config.write(request, started: started)
            }
        }
        #endif
    }

    /// 启用脱敏调试日志。仅 DEBUG 输出元数据，不记录原始数据块和 cURL。
    /// Enables redacted Debug metadata without raw chunks or cURL commands.
    ///
    /// - Returns: 当前流式请求。 The same instance for chaining.
    @discardableResult
    public func enableDebugLogging() -> Self {
        if logging.level == .off {
            var config = logging
            config.level = .metadata
            observe(config)
        }
        return self
    }

    /// 每个订阅独立分帧。最后一位消费者提前终止才取消共享请求。
    /// Frame each subscription independently. Only the last consumer to stop early cancels the transfer.
    private func stream<T>(_ format: StreamFrames.Format,
                           transform: @escaping @Sendable (Data, StreamFrames.Format) throws -> sending T) -> AsyncThrowingStream<T, Error> {
        let state = OSAllocatedUnfairLock<StreamFrames?>(initialState: StreamFrames(format))
        let queue = DispatchQueue(label: "CryoRequest.stream.decoder")
        return AsyncThrowingStream { [request, consumers, session] continuation in
            consumers.acquire()
            continuation.onTermination = { [weak request] reason in
                guard let request else { return }
                switch reason {
                case .finished(nil): consumers.release(request, cancelled: false)
                default: consumers.release(request, cancelled: true)
                }
            }
            request.responseStream(on: queue) { [weak request, session] chunk in
                _ = session
                dispatchPrecondition(condition: .onQueue(queue))
                guard let request else { return }
                if let status = request.response?.statusCode, !(200..<300).contains(status),
                   case .stream = chunk.event { return }
                // 串行队列保证分片顺序。取出状态后在锁外解码，避免持锁调用自定义模型。 A serial queue preserves chunk order. Call custom decoders outside the lock.
                guard var frames = state.withLock({ current in
                    defer { current = nil }
                    return current
                }) else { return }
                do {
                    let data: Data?
                    switch chunk.event {
                    case .stream(.success(let bytes)): data = bytes
                    case .complete(let completion):
                        if let error = completion.error { throw error }
                        data = nil
                    }
                    try frames.consume(data, mime: request.response?.mimeType) { bytes, mode in
                        continuation.yield(try transform(bytes, mode))
                    }
                    // 只有正常处理完分片才放回状态。结束或失败后忽略迟到的分片。 Restore state only after a successful chunk. Ignore late chunks after completion or failure.
                    if data != nil {
                        state.withLock { [frames] in $0 = frames }
                    } else {
                        continuation.finish()
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    /// 返回原始网络块，无消息边界保证。
    /// Streams raw network chunks that may split messages.
    ///
    /// - Returns: 原始数据块序列。 A stream of raw network chunks.
    public func dataStream() -> AsyncThrowingStream<Data, Error> {
        stream(.raw) { bytes, _ in bytes }
    }

    /// 根据 Content-Type 解码 SSE、完整 JSON 或逐行 JSON。
    /// Reads SSE, complete JSON or line-delimited JSON according to Content-Type.
    ///
    /// - Returns: 解析后的 JSON 序列。 A stream of parsed JSON records.
    public func jsonStream() -> AsyncThrowingStream<JSON, Error> {
        stream(.auto) { bytes, _ in try JSON(data: bytes) }
    }

    /// 按响应格式分帧，并转换为指定的 CryoJSONParseable 类型。
    /// Frames records by response format and parses them into custom models.
    ///
    /// - Parameter type: 目标类型。 Target type for the model or array elements.
    /// - Returns: 模型序列，转换失败时终止。 A stream of models that terminates on conversion failure.
    public func modelStream<T: CryoJSONParseable & Sendable>(_ type: T.Type) -> AsyncThrowingStream<T, Error> {
        stream(.auto) { bytes, _ in try Self.model(type, bytes) }
    }

    private static func model<T: CryoJSONParseable & Sendable>(_ type: T.Type, _ data: Data) throws -> T {
        guard let model = try JSON(data: data).toModel(type) else {
            throw CryoFailure(kind: .decoding, message: "流式消息无法转换为模型")
        }
        return model
    }

    /// 解码 SSE、完整 JSON 或逐行 JSON。未知类型按逐行 JSON 处理。
    /// Decodes SSE or JSON records. Unknown content types use line-delimited JSON.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - decoder: 用于读取数据的解码器。 Decoder for each JSON payload.
    /// - Returns: 模型序列，转换失败时终止。 A stream of models that terminates on conversion failure.
    public func decodableStream<T: Decodable & Sendable>(_ type: T.Type, decoder: JSONDecoder = JSONDecoder()) -> AsyncThrowingStream<T, Error> {
        stream(.auto) { bytes, _ in try decoder.decode(type, from: bytes) }
    }

    /// 强制按 LF 或 CRLF 分隔 JSON，正常结束时解析末尾无换行的记录。
    /// Splits JSON on LF or CRLF and decodes a final unterminated record at normal EOF.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - decoder: 用于读取数据的解码器。 Decoder for each JSON payload.
    /// - Returns: 模型序列，转换失败时终止。 A stream of models that terminates on conversion failure.
    public func lineDelimitedDecodableStream<T: Decodable & Sendable>(_ type: T.Type, decoder: JSONDecoder = JSONDecoder()) -> AsyncThrowingStream<T, Error> {
        stream(.lines) { bytes, _ in try decoder.decode(type, from: bytes) }
    }

    /// 消费单次 SSE 响应。忽略心跳，合并多行 data，丢弃未结束的事件块。
    /// Reads one SSE connection, ignores heartbeats, joins data lines and discards incomplete events.
    ///
    /// - Returns: 按服务器顺序交付的消息文本流。超限或网络失败时抛出错误。 Event text in delivery order. Network and size-limit errors terminate the stream.
    /// - Note: 需要事件类型、游标与自动重连时使用 ``CryoSSEClient``。 Use `CryoSSEClient` for event types, cursors and automatic reconnection.
    public func sseStream() -> AsyncThrowingStream<String, Error> {
        stream(.sse) { bytes, _ in String(decoding: bytes, as: UTF8.self) }
    }

    /// 将每个完整 SSE 事件的 data 转换为模型。
    /// Parses each complete SSE data payload into a custom model.
    ///
    /// - Parameter type: 目标模型类型。 Target type for the model or array elements.
    /// - Returns: 单次订阅的模型流，转换失败时终止。 A stream of models that terminates on conversion failure.
    public func sseModelStream<T: CryoJSONParseable & Sendable>(_ type: T.Type) -> AsyncThrowingStream<T, Error> {
        stream(.sse) { bytes, _ in try Self.model(type, bytes) }
    }

    /// 使用 JSONDecoder 解析每条完整 SSE 消息。
    /// Decodes each complete SSE message with JSONDecoder.
    ///
    /// - Parameters:
    ///   - type: 目标模型类型。 Target type for the model or array elements.
    ///   - decoder: 解码器，默认使用新的 JSONDecoder。 Decoder for each JSON payload.
    /// - Returns: 单次订阅的模型流，解码失败时终止。 A stream of models that terminates on conversion failure.
    public func sseDecodableStream<T: Decodable & Sendable>(_ type: T.Type, decoder: JSONDecoder = JSONDecoder()) -> AsyncThrowingStream<T, Error> {
        stream(.sse) { bytes, _ in try decoder.decode(type, from: bytes) }
    }

    /// 收到数据后根据实际 MIME 类型选择分帧方式。
    /// Selects framing from the received MIME type before decoding.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - decoder: 用于读取数据的解码器。 Decoder for each JSON payload.
    /// - Returns: 模型序列，转换失败时终止。 A stream of models that terminates on conversion failure.
    public func autoDecodableStream<T: Decodable & Sendable>(_ type: T.Type, decoder: JSONDecoder = JSONDecoder()) -> AsyncThrowingStream<T, Error> {
        decodableStream(type, decoder: decoder)
    }

    /// 收到数据后根据实际 MIME 类型选择分帧方式。
    /// Selects framing from the received MIME type before custom parsing.
    ///
    /// - Parameter type: 目标类型。 Target type for the model or array elements.
    /// - Returns: 模型序列，转换失败时终止。 A stream of models that terminates on conversion failure.
    public func autoModelStream<T: CryoJSONParseable & Sendable>(_ type: T.Type) -> AsyncThrowingStream<T, Error> {
        modelStream(type)
    }

    /// 返回完整 SSE 文本、JSON 记录或未识别格式的原始数据块。
    /// Yields complete SSE text, JSON records or raw chunks for unknown formats.
    ///
    /// - Returns: 按格式区分的数据项序列。 A stream of typed payloads.
    public func asStreamDataItems() -> AsyncThrowingStream<CryoStreamDataItem, Error> {
        stream(.items) { data, format in
            switch format {
            case .sse: return .sseEvent(String(decoding: data, as: UTF8.self))
            case .raw: return .data(data)
            default: return .json(try JSON(data: data))
            }
        }
    }
}

/// 每个订阅独享的分帧状态。JSON 文档与 NDJSON 行的缓冲上限为 16 MiB。
/// Per-subscriber framing state with a 16 MiB limit per JSON document or NDJSON line.
private struct StreamFrames: Sendable {
    /// 自动模式在首次收到响应时按 MIME 类型确定实际格式。
    /// Automatic mode selects a format from the initial MIME type.
    enum Format: Sendable { case raw, auto, items, sse, lines, document }
    /// 当前订阅采用的分帧方式。
    /// Framing mode for this subscription.
    private var mode: Format
    /// 保留跨网络分片的事件、行和游标。
    /// Retain partial events, lines and cursors across chunks.
    private var parser = SSEParser()
    /// 尚未解码的 JSON 文档或单行数据。
    /// Buffered JSON document or line awaiting decoding.
    private var buffer = Data()

    /// 每个新订阅从空缓冲区开始。
    /// Start every subscription with an empty buffer.
    init(_ mode: Format) { self.mode = mode }

    /// 按顺序交付完整记录。传入 nil 表示流结束，尝试交付最后一条 JSON。
    /// Emit complete records in order. At EOF, try to decode the last JSON value.
    mutating func consume(_ bytes: Data?, mime: String?, emit: (Data, Format) throws -> Void) throws {
        if mode == .auto || mode == .items {
            let type = mime?.lowercased() ?? ""
            if type == "text/event-stream" { mode = .sse }
            else if type == "application/json" || type.hasSuffix("+json") { mode = .document }
            else if type.contains("ndjson") || type.contains("jsonl") || mode == .auto { mode = .lines }
            else { mode = .raw }
        }
        switch mode {
        case .sse:
            guard let bytes else { return }
            for item in parser.consume(bytes) {
                switch item {
                case .event(let message): try emit(Data(message.data.utf8), mode)
                case .overflow: throw CryoFailure(kind: .decoding, message: "SSE 行或事件超过字节上限")
                default: break
                }
            }
        case .lines, .document:
            guard let bytes else { return try flush(emit) }
            for byte in bytes {
                if mode == .lines && byte == 10 { try flush(emit) }
                else {
                    guard buffer.count < 16 * 1024 * 1024 else {
                        throw CryoFailure(kind: .decoding, message: "JSON 记录超过 16 MiB")
                    }
                    buffer.append(byte)
                }
            }
        case .raw: if let bytes { try emit(bytes, mode) }
        default: break
        }
    }

    /// 仅交付非空白记录，解码失败也释放本条记录的内容。
    /// Skip blank records and release the current buffer contents even after a decoding error.
    private mutating func flush(_ emit: (Data, Format) throws -> Void) throws {
        defer { buffer.removeAll(keepingCapacity: true) }
        if buffer.contains(where: { ![9, 10, 13, 32].contains($0) }) { try emit(buffer, mode) }
    }
}

// MARK: - 通用流式数据项 / Stream items

/// 数据流交付的内容或错误。
/// One typed stream payload or failure.
///
/// 封装流式数据块：支持原始Data、SwiftyJSON、模型、SSE事件、错误等类型的统一包装
/// Wraps bytes, JSON, models, SSE events and failures.
public enum CryoStreamDataItem {
    /// 原始数据块。
    /// A raw chunk of bytes.
    case data(Data)
    /// 解析后的 JSON 值。
    /// A parsed JSON value.
    case json(JSON)
    /// 由自定义 JSON 初始化器创建的模型。
    /// A model created by a custom JSON initializer.
    case model(any CryoJSONParseable)
    /// 通过 Decodable 解码的值。
    /// A value decoded through Decodable.
    case decodable(any Decodable)
    /// 单个完整 SSE 消息的 data 文本，多行用 LF 连接。
    /// The data lines of a complete SSE event joined with LF.
    case sseEvent(String)
    /// 消费数据流时收到的错误。
    /// An error received while consuming the stream.
    case error(Error)

    /// 获取 Data 值
    /// Returns the bytes for a data item, otherwise nil.
    public var dataValue: Data? {
        if case .data(let data) = self { return data }
        return nil
    }
    /// 获取 JSON 值
    /// Returns the JSON payload for a JSON item, otherwise nil.
    public var jsonValue: JSON? {
        if case .json(let json) = self { return json }
        return nil
    }
    /// 获取模型值
    /// Returns the custom model if its type matches.
    public var modelValue: (any CryoJSONParseable)? {
        if case .model(let model) = self { return model }
        return nil
    }
    /// 获取 Decodable 值
    /// Returns the decoded value if its type matches.
    public var decodableValue: (any Decodable)? {
        if case .decodable(let model) = self { return model }
        return nil
    }
    /// 获取 SSE 字符串
    /// Returns SSE text for an event item, otherwise nil.
    public var sseValue: String? {
        if case .sseEvent(let event) = self { return event }
        return nil
    }
    /// 获取错误
    /// Returns the associated error for a failure item, otherwise nil.
    public var errorValue: Error? {
        if case .error(let error) = self { return error }
        return nil
    }
}

// MARK: - 控制管理 / Stream controls

/// 管理单个活跃订阅的流式控制器。
/// Controls a single active stream consumer.
///
/// 用于管理和控制流式请求的控制器，支持随时启动、停止流消费任务。
/// 控制器及消费回调位于主执行器，分帧和解码仍在每个订阅的后台串行队列执行。
/// Start and stop consumption on the main actor. Each subscription frames and decodes data on a background serial queue.
@MainActor
public final class CryoStreamController {
    /// 关联的 CryoStreamResult
    /// The stream result managed by this controller.
    public let streamResult: CryoStreamResult
    private var task: Task<Void, Never>?
    private var generation = UUID()

    /// 当前是否有消费任务。并发调用启动方法只保留第一个订阅。
    /// Whether a consumer is active. Concurrent starts keep only the first subscription.
    public var isActive: Bool {
        return task != nil
    }

    /// 初始化控制器。
    /// Creates a controller for the supplied stream.
    ///
    /// - Parameter streamResult: 控制器消费的单次请求。 Single streaming request to consume.
    public init(streamResult: CryoStreamResult) { self.streamResult = streamResult }

    deinit { task?.cancel() }

    /// 启动原始数据消费，回调返回 false 时停止消费。
    /// Consumes raw chunks until the callback returns false.
    ///
    /// - Parameter onData: 返回 false 停止消费数据块。 Return false to stop reading chunks.
    public func startDataStream(onData: @escaping @MainActor @Sendable (Data) -> Bool) {
        start({ $0.dataStream() }, receive: onData)
    }

    /// 启动 JSON 消费，回调返回 false 时停止消费。
    /// Consumes JSON records until the callback returns false.
    ///
    /// - Parameter onJSON: 返回 false 停止消费 JSON。 Return false to stop reading JSON.
    public func startJSONStream(onJSON: @escaping @MainActor @Sendable (JSON) -> Bool) {
        start({ $0.jsonStream() }, receive: onJSON)
    }

    /// 启动模型消费，回调返回 false 时停止消费。
    /// Consumes decoded models until the callback returns false.
    ///
    /// - Parameters:
    ///   - type: 目标类型。 Target type for the model or array elements.
    ///   - onModel: 返回 false 停止消费模型。 Return false to stop reading models.
    public func startDecodableStream<T: Decodable & Sendable>(_ type: T.Type, onModel: @escaping @MainActor @Sendable (T) -> Bool) {
        start({ $0.decodableStream(type) }, receive: onModel)
    }

    /// 启动单次 SSE 消费，没有自动重连。
    /// Consumes a single SSE connection without automatic reconnection.
    ///
    /// - Parameter onEvent: 每次接收一个完整事件的 data，返回 false 停止消费。 Receives complete event text. Return false to stop.
    public func startSSEStream(onEvent: @escaping @MainActor @Sendable (String) -> Bool) {
        start({ $0.sseStream() }, receive: onEvent)
    }

    private func start<T>(_ makeStream: (CryoStreamResult) -> AsyncThrowingStream<T, Error>,
                          receive: @escaping @MainActor @Sendable (T) -> Bool) {
        guard task == nil else { return }
        let id = UUID()
        generation = id
        let stream = makeStream(streamResult)
        task = Task { [weak self] in
            defer { self?.finished(id) }
            do {
                for try await item in stream {
                    if Task.isCancelled || !receive(item) { break }
                }
            } catch {
                // 需要处理传输或解码错误时使用对应的 AsyncThrowingStream。 Use the corresponding AsyncThrowingStream to handle transport or decoding failures.
            }
        }
    }

    private func finished(_ id: UUID) {
        if id == generation { task = nil }
    }

    /// 停止当前订阅，最后一位消费者离开时取消网络请求。
    /// Stops this subscription. The last departing consumer cancels the network request.
    public func stop() {
        let current = task
        task = nil
        current?.cancel()
    }
}
