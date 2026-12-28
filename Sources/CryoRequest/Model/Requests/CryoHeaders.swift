import Alamofire

/// 常用媒体类型。用于 Accept（希望收到的格式）和 Content-Type（实际发送的格式）。
/// Media types for HTTP content negotiation.
public enum CryoMediaType: String, Sendable, CaseIterable {
    /// JSON 数据。
    /// JSON content.
    case json = "application/json"
    /// XML 文档。
    /// XML content.
    case xml = "application/xml"
    /// HTML 网页。
    /// HTML content.
    case html = "text/html"
    /// 纯文本。
    /// Plain text content.
    case text = "text/plain"
    /// Markdown 文本。
    /// Markdown content.
    case markdown = "text/markdown"
    /// URL 编码的表单，不含上传文件。
    /// URL-encoded form content.
    case form = "application/x-www-form-urlencoded"
    /// PDF 文档。
    /// PDF content.
    case pdf = "application/pdf"
    /// JPEG 图片。
    /// JPEG content.
    case jpeg = "image/jpeg"
    /// PNG 图片。
    /// PNG content.
    case png = "image/png"
    /// GIF 图片。
    /// GIF content.
    case gif = "image/gif"
    /// WebP 图片。
    /// WebP content.
    case webp = "image/webp"
    /// SSE 事件流。
    /// Server-sent event stream content.
    case eventStream = "text/event-stream"
    /// 通用二进制数据。
    /// Generic binary content.
    case binary = "application/octet-stream"
    /// 接受任意响应格式，仅用于 Accept。
    /// Wildcard accepting any content.
    case any = "*/*"
}

/// Accept-Language 的常用语言标签。其他语言和权重可直接使用字符串。
/// Language preferences for the Accept-Language header.
public enum CryoLanguage: String, Sendable, CaseIterable {
    /// 简体中文。
    /// Requests Simplified Chinese.
    case simplifiedChinese = "zh-Hans"
    /// 繁体中文。
    /// Requests Traditional Chinese.
    case traditionalChinese = "zh-Hant"
    /// 英语。
    /// Requests English.
    case english = "en"
}

/// 请求发给缓存和服务端的指令。URLSession 的本地缓存策略仍需单独配置。
/// Cache directives for one request.
public enum CryoCacheControl: Sendable, Equatable {
    /// 复用缓存前必须重新验证。
    /// Requires revalidation before reusing a cached response.
    case noCache
    /// 要求缓存不存储这次请求或响应。
    /// Requests that caches store neither the request nor its response.
    case noStore
    /// 接受缓存的最长年龄，单位为秒。
    /// Maximum acceptable cache age in seconds.
    case maxAge(UInt)
}

/// 为单次请求创建常用 HTTP 请求头。
/// Builds common HTTP headers for individual requests.
public extension HTTPHeader {
    /// 默认优先请求 JSON，同时允许服务器返回文本、图片等其他格式。
    /// Prefers JSON while allowing other response formats.
    static var cryoDefaultAccept: Self { .accept("application/json, */*;q=0.1") }

    /// 指定期望收到的媒体类型。普通请求会按 Accept 校验响应格式。
    /// Specifies accepted media types for response validation.
    ///
    /// - Parameter type: 目标类型。 Accepted response media type.
    /// - Returns: 请求头。 A field for the request headers.
    static func accept(_ type: CryoMediaType) -> Self { .accept(type.rawValue) }

    /// 声明请求体的媒体类型，不改变参数编码。上传文件的 boundary 由上传模块生成。
    /// Declares the body media type without changing encoding. Uploads generate their own boundary.
    ///
    /// - Parameter type: 目标类型。 Request body media type.
    /// - Returns: 请求头。 A field for the request headers.
    static func contentType(_ type: CryoMediaType) -> Self { .contentType(type.rawValue) }

    /// 指定期望收到的语言，不修改系统语言。
    /// Sets the preferred response language without changing system settings.
    ///
    /// - Parameter language: 期望的响应语言。 Preferred response language.
    /// - Returns: 请求头。 A field for the request headers.
    static func acceptLanguage(_ language: CryoLanguage) -> Self { .acceptLanguage(language.rawValue) }

    /// 为本次请求设置 Idempotency-Key，供支持幂等处理的服务端识别重复提交。
    /// Sets the Idempotency-Key header for servers that recognize repeated submissions.
    ///
    /// - Parameter key: 业务层按接口约定提供的完整字段值，原样发送，不自动添加引号。 Complete idempotency key sent as supplied, without automatic quoting.
    ///   重试同一次操作时复用原值，新操作使用新值。
    /// - Returns: 可传给单次请求 `headers` 的请求头。 A field for the request headers.
    static func idempotencyKey(_ key: String) -> Self { Self(name: "Idempotency-Key", value: key) }

    /// 设置本次请求的 Cache-Control 指令。
    /// Creates a Cache-Control header from a typed directive.
    ///
    /// - Parameter directive: 缓存指令。 Cache directive.
    /// - Returns: 请求头。 A field for the request headers.
    static func cacheControl(_ directive: CryoCacheControl) -> Self {
        switch directive {
        case .noCache: return .cacheControl("no-cache")
        case .noStore: return .cacheControl("no-store")
        case .maxAge(let seconds): return .cacheControl("max-age=\(seconds)")
        }
    }

    /// 直接传入其他缓存指令或组合多个指令。
    /// Creates a Cache-Control header from custom or combined directives.
    ///
    /// - Parameter value: 自定义缓存指令。 Custom Cache-Control field value.
    /// - Returns: 请求头。 A field for the request headers.
    static func cacheControl(_ value: String) -> Self { Self(name: "Cache-Control", value: value) }
}
