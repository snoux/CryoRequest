import os
import Alamofire
import Foundation
import SwiftyJSON

/// 客户端文件任务的配置错误。不会把令牌、签名或文件内容写入错误文本。
/// A transfer configuration error that omits tokens, signatures and file contents.
public enum CryoTransferError: LocalizedError, Sendable {
    /// 方法、编码、表单字段或本地文件名不符合传输要求。
    /// An unsupported method, encoding, form field or local filename.
    case invalidConfiguration
    /// 当前客户端已经有同名但配置不兼容的队列。
    /// The client already has an incompatible queue with this identifier.
    case conflictingManager
    /// 自定义凭证管理器无法提供可校验的账号边界。
    /// The credential provider cannot establish a verifiable account identity.
    case unknownAccount
    /// 任务入队后发生登录、登出或账号切换。
    /// The login changed after this task was enqueued.
    case accountChanged

    /// 给调用者的配置或账号错误说明。
    /// A description of the configuration or account error.
    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return "请检查文件传输的地址、方法、编码、文件和表单参数"
        case .conflictingManager: return "同名任务管理器配置冲突，请复用原配置或更换标识"
        case .unknownAccount: return "认证队列需要 CryoSession 或内置凭证管理器"
        case .accountChanged: return "登录账号已变化，请重新添加任务"
        }
    }
}

/// 一次上传共享的表单构造。磁盘文件交给 Alamofire 流式编码。
/// Build a single multipart form. Alamofire streams files from disk.
enum MultipartUpload {
    /// 以单个 multipart 请求提交所有文件，自动生成匹配的 boundary。
    /// Submit all files in one request with a matching boundary.
    static func start(_ endpoint: CryoEndpoint, config: CryoRequestConfiguration, policy: RequestPolicy,
                      files: [CryoUploadFile], query: CryoParameters? = nil, parameters: [String: String]) throws -> CryoResult {
        try validate(endpoint)
        guard !files.isEmpty else { throw CryoTransferError.invalidConfiguration }
        let form = MultipartFormData()
        for file in files {
            let name: String
            switch file.file {
            case .fileURL(let url): name = file.fileName ?? url.lastPathComponent
            case .fileData: name = file.fileName ?? UUID().uuidString
            }
            guard valid(file.name), valid(name), file.mimeType.map(valid) ?? true else {
                throw CryoTransferError.invalidConfiguration
            }
            switch file.file {
            case .fileData(let data):
                form.append(data, withName: file.name, fileName: name,
                            mimeType: file.mimeType ?? "application/octet-stream")
            case .fileURL(let url):
                form.append(url, withName: file.name, fileName: name, mimeType: file.mimeType ?? mimeTypeForURL(url).mime)
            }
        }
        for (key, value) in parameters {
            guard valid(key) else { throw CryoTransferError.invalidConfiguration }
            form.append(Data(value.utf8), withName: key)
        }
        var headers = policy.headers
        headers.remove(name: "Content-Type")
        headers.remove(name: "Content-Length")
        var request = try URLRequest(url: endpoint.fullURL(with: config.baseURL), method: endpoint.method, headers: headers)
        guard HTTPOrigin(request.url) != nil else { throw CryoTransferError.invalidConfiguration }
        request = try URLEncoding.queryString.encode(request, with: query)
        request.timeoutInterval = endpoint.timeout > 0 ? endpoint.timeout : config.defaultTimeout
        let adapter = policy.makeAdapter(multipartType: form.contentType)
        let upload = config.session.upload(multipartFormData: form, with: request, interceptor: adapter)
            .redirect(using: OriginRedirect(upstream: config.session.redirectHandler))
            .validate(statusCode: 200..<300)
        upload.resume()
        return CryoResult(request: upload, session: config.session, logging: config.logging.scoped(to: endpoint),
                          interceptor: policy.response, authenticationContext: policy.context, handlerID: policy.handlerID)
    }

    /// 只接受有请求体的上传方法，表单编码由 SDK 负责。
    /// Allow only upload methods with a body. The SDK encodes the form.
    static func validate(_ endpoint: CryoEndpoint) throws {
        guard [.post, .put, .patch].contains(endpoint.method), case .automatic = endpoint.encoding else {
            throw CryoTransferError.invalidConfiguration
        }
    }

    /// 禁止字段名或文件名注入额外表单头。
    /// Reject field names and filenames that could inject form headers.
    private static func valid(_ value: String) -> Bool {
        !value.isEmpty && value.rangeOfCharacter(from: .newlines.union(CharacterSet(charactersIn: "\""))) == nil
    }
}

public extension CryoRequest {
    /// 上传一个本地文件或 Data。使用 POST、PUT 或 PATCH 与自动编码，单次请求头覆盖客户端设置。
    /// Uploads one file or data buffer using POST, PUT or PATCH with automatic encoding.
    ///
    /// - Parameters:
    ///   - endpoint: 使用自动编码的 POST、PUT 或 PATCH 接口。 A POST, PUT or PATCH endpoint with automatic encoding.
    ///   - file: 本地文件或内存数据。 Local file or data buffer to upload.
    ///   - query: 签名前追加到 URL，同名项保留。 URL items appended before signing. Duplicate names are preserved.
    ///   - parameters: 与文件一同提交的 multipart 文本字段。 Multipart text fields sent with the files.
    ///   - headers: 单次请求头，覆盖同名默认值。 Request headers that override matching defaults.
    /// - Returns: 可取消的结果。进度和模型读取与普通请求一致，解析失败不会重传。 A cancellable result. Decoding failures do not repeat the upload.
    func upload(_ endpoint: CryoEndpoint, file: CryoUploadFile, query: CryoParameters? = nil, parameters: [String: String] = [:],
                headers: [HTTPHeader] = []) -> CryoResult {
        upload(endpoint, files: [file], query: query, parameters: parameters, headers: headers)
    }

    /// 一次 multipart 提交多个文件及文本字段。编码器负责 Content-Type 和 boundary。
    /// Sends multiple files and text fields in one multipart request. The encoder sets Content-Type.
    ///
    /// - Parameters:
    ///   - endpoint: 使用自动编码的 POST、PUT 或 PATCH 接口。 A POST, PUT or PATCH endpoint with automatic encoding.
    ///   - files: 同一表单中的文件列表，不能为空。 Files submitted in a single multipart form.
    ///   - query: 签名前追加到 URL，同名项保留。 URL items appended before signing. Duplicate names are preserved.
    ///   - parameters: 与文件一同提交的 multipart 文本字段。 Multipart text fields sent with the files.
    ///   - headers: 单次请求头，覆盖同名默认值。 Request headers that override matching defaults.
    /// - Returns: 一个共享表单的请求结果。空文件列表或配置错误在读取时报告。 A cancellable result. Decoding failures do not repeat the upload.
    func upload(_ endpoint: CryoEndpoint, files: [CryoUploadFile], query: CryoParameters? = nil, parameters: [String: String] = [:],
                headers: [HTTPHeader] = []) -> CryoResult {
        let config = getConfiguration()
        let policy = RequestPolicy(endpoint, config: config, headers: headers)
        do {
            return try MultipartUpload.start(endpoint, config: config, policy: policy, files: files, query: query, parameters: parameters)
        } catch {
            let handle = RequestHandle()
            handle.start { throw error }
            return CryoResult(handle: handle, session: config.session, logging: config.logging,
                              interceptor: policy.response, authenticationContext: policy.context, handlerID: policy.handlerID)
        }
    }

    /// 下载完整 URL。跨源时不继承客户端默认请求头、凭证或请求预处理器。
    /// Downloads an absolute URL. Cross-origin requests omit inherited headers, credentials and adapters.
    ///
    /// - Parameters:
    ///   - url: 完整下载地址。 Absolute download URL.
    ///   - fileName: 缓存目录中的文件名。 Cache filename. Omit when passing a destination URL.
    ///   - destination: 完整本地文件地址。 Full local file URL. Omit when specifying a cache filename.
    ///   - headers: 单次请求头。 Request headers that override matching defaults.
    ///   - validateJSON: 是否对 JSON 响应执行业务校验。 Enable business validation for JSON download responses.
    /// - Returns: 可暂停、恢复和取消的下载结果。 A download handle for pausing, resuming or cancelling.
    func download(_ url: URL, fileName: String? = nil, destination: URL? = nil,
                  headers: [HTTPHeader] = [], validateJSON: Bool = false) -> CryoDownloadResult {
        download(.init(path: url.absoluteString, useBaseURL: false, method: .get), headers: headers,
                 fileName: fileName, destination: destination, validateJSON: validateJSON)
    }

    /// 下载 GET 接口。仅接受自动或查询编码，不覆盖已有文件。
    /// Downloads a GET endpoint with automatic or query encoding. Existing files are preserved.
    ///
    /// - Parameters:
    ///   - endpoint: 文件接口，须指定 .get。 A GET endpoint for the file.
    ///   - parameters: 追加到现有 URL 的查询参数。 Query items appended to the URL.
    ///   - headers: 接口级请求头，优先于默认值。 Request headers that override matching defaults.
    ///   - fileName: 缓存目录中的单个文件名，默认使用路径最后一段。 Cache filename. Omit when passing a destination URL.
    ///   - destination: 完整本地目标 URL，不能与 fileName 同时使用。 Full local file URL. Omit when specifying a cache filename.
    ///   - validateJSON: 仅在服务约定 JSON 表示业务结果时启用，对 JSON 响应执行业务校验。 Enable business validation for JSON download responses.
    /// - Returns: 下载结果。默认存入 Caches/CryoRequest，系统可回收。 A download handle for pausing, resuming or cancelling.
    func download(_ endpoint: CryoEndpoint, parameters: CryoParameters? = nil, headers: [HTTPHeader] = [],
                  fileName: String? = nil, destination: URL? = nil, validateJSON: Bool = false) -> CryoDownloadResult {
        CryoDownloadResult(endpoint, config: getConfiguration(), parameters: parameters, headers: headers,
                           fileName: fileName, destination: destination, validateJSON: validateJSON)
    }
}

/// 在 Alamofire 的串行队列上管理暂停，避免对尚未首次启动的 URLSessionTask 重复挂起。
/// Serialize pause and resume on Alamofire’s queue to avoid suspending a new task twice.
final class TransferControl: Sendable {
    private let request: Request
    /// 重试换任务时保留暂停意图。所有请求操作仍在 underlyingQueue 排序。
    /// Keep a pending pause across retries and order operations on the underlying queue.
    private let paused = OSAllocatedUnfairLock(initialState: false)

    init(_ request: Request) {
        self.request = request
        request.onURLSessionTaskCreation(on: request.underlyingQueue) { [weak self] _ in
            guard let self, self.paused.withLock({ $0 }) else { return }
            self.request.suspend()
        }
    }

    /// 任务还未创建时只记录意图，已经启动则立即挂起。
    /// Remember the pause until the task exists or suspend a running task immediately.
    func pause() {
        request.underlyingQueue.async { [self] in
            paused.withLock { $0 = true }
            if request.task?.state == .running { request.suspend() }
        }
    }

    /// 清除尚未执行的暂停，已挂起时恢复一次。
    /// Clear a pending pause or resume a suspended task once.
    func resume() {
        request.underlyingQueue.async { [self] in
            paused.withLock { $0 = false }
            if request.isSuspended { request.resume() }
        }
    }
}
