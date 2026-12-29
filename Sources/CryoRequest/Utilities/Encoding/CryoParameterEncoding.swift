import Alamofire
import Foundation

/// 决定 parameters 写到哪里。普通请求和单次流共享这些规则。
/// Controls parameter placement for ordinary and single-stream requests.
public enum CryoParameterEncoding: Sendable {
    /// GET、HEAD、DELETE 追加到 URL，其他方法使用 JSON 请求体。
    /// Appends GET, HEAD and DELETE parameters to the URL and uses JSON for other methods.
    case automatic
    /// 强制追加到 URL，保留路径里已有的查询参数。
    /// Appends parameters to the URL while preserving existing query items.
    case query
    /// 把参数编码为 JSON 请求体。模型使用 JSONEncoder，支持数组和自定义 CodingKeys。
    /// Encodes a JSON body. Models use JSONEncoder and may encode arrays.
    case json
    /// 写入 application/x-www-form-urlencoded 表单，适合普通键值对。
    /// Writes a URL-encoded form body.
    case form
    /// 自行编码请求。模型先转换为字段字典。闭包可抛错中止发送，不得改变目标源。
    /// Encodes a field dictionary without changing the origin. Throwing prevents transmission.
    case custom(@Sendable (any URLRequestConvertible, Parameters?) throws -> URLRequest)

    private func resolved(for method: HTTPMethod) -> Self {
        guard case .automatic = self else { return self }
        return [.get, .head, .delete].contains(method) ? .query : .json
    }

    /// 由编码器在实际写入请求体时补充 Content-Type，保留显式请求头。
    /// Set Content-Type when writing a body and preserve explicit headers.
    func encode(_ request: URLRequest, method: HTTPMethod, parameters: RequestParameters, sorted: Bool) throws -> URLRequest {
        let encoding = resolved(for: method)
        if case .json = encoding, case let .model(data) = parameters {
            var result = request
            result.httpBody = try data.get()
            if result.value(forHTTPHeaderField: "Content-Type") == nil {
                result.headers.update(.contentType(.json))
            }
            return result
        }
        let fields = try parameters.fields()
        switch encoding {
        case .query: return try URLEncoding.queryString.encode(request, with: fields)
        case .form: return try URLEncoding.httpBody.encode(request, with: fields)
        case .custom(let encode): return try encode(request, fields)
        case .automatic, .json:
            let json = sorted ? JSONEncoding(options: .sortedKeys) : .default
            return try json.encode(request, with: fields)
        }
    }
}

/// 模型在调用处编码，避免将非 Sendable 的业务对象传入网络队列。
/// Encode at the call site so non-Sendable models stay off the network queue.
enum RequestParameters {
    case dictionary(Parameters?)
    case model(Result<Data, Error>)

    init<T: Encodable>(_ model: T, sorted: Bool = false) {
        let encoder = JSONEncoder()
        if sorted { encoder.outputFormatting = .sortedKeys }
        self = .model(Result { try encoder.encode(model) })
    }

    /// URL 和表单需要字段名，顶层数组或标量无法推断字段名。
    /// Query and form encoding require named fields, which arrays and scalars lack.
    func fields() throws -> Parameters? {
        switch self {
        case .dictionary(let fields): return fields
        case .model(let data):
            let object = try JSONSerialization.jsonObject(with: data.get(), options: .fragmentsAllowed)
            guard let fields = object as? Parameters else {
                throw EncodingError.invalidValue(object, .init(codingPath: [],
                    debugDescription: "查询、表单和自定义编码需要顶层为对象的参数模型"))
            }
            return fields
        }
    }
}

/// 只编码一次。编码失败交给 Alamofire 的正常失败路径，禁止发送缺失参数的请求。
/// Encode once and propagate failures without sending incomplete parameters.
struct PreparedRequest: URLRequestConvertible {
    private let result: Result<URLRequest, Error>

    /// 先追加独立查询项，再让接口编码器处理 parameters，保证签名和去重使用同一请求。
    /// Append the explicit query before encoding parameters so signing and deduplication use the same request.
    init(_ endpoint: CryoEndpoint, config: CryoRequestConfiguration,
         headers: HTTPHeaders, query: CryoParameters? = nil, parameters: RequestParameters, sorted: Bool = false) {
        result = Result {
            var request = try URLRequest(url: endpoint.fullURL(with: config.baseURL),
                                         method: endpoint.method, headers: headers)
            request = try URLEncoding.queryString.encode(request, with: query)
            request.timeoutInterval = endpoint.timeout > 0 ? endpoint.timeout : config.defaultTimeout
            let encoded = try endpoint.encoding.encode(request, method: endpoint.method, parameters: parameters, sorted: sorted)
            guard HTTPOrigin(encoded.url) == HTTPOrigin(request.url) else { throw URLError(.badURL) }
            return encoded
        }
    }

    func asURLRequest() throws -> URLRequest { try result.get() }
}
