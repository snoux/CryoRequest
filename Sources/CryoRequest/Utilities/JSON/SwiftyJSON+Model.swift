import Foundation
import SwiftyJSON

// MARK: - JSON 值包装器（支持类型推断和默认值） / Inferred JSON values and defaults

/// JSON 值包装器，用于支持类型推断的下标访问和默认值设置
/// A type-inferred JSON subscript result that supports the nil-coalescing operator.
///
/// 此结构体用于实现 `json["key"] ?? "默认值"` 的便捷语法。
/// 支持 String、Int、Double、Bool 等常见类型的自动推断。
/// The fallback value determines the inferred type, such as String, Int, Double or Bool.
///
/// - Note: 内部使用，您无需直接使用此类型 For internal use only.
public struct CryoJSONValue<T> {
    let json: JSON
    let keyPath: String
    
    /// 获取值（如果存在且类型匹配）
    /// Read a matching value if present.
    var value: T? {
        let jsonValue = json[keyPath]
        
        // 根据类型进行转换（使用类型擦除和强制转换） Select the conversion for the inferred type.
        if T.self == String.self {
            if jsonValue.type == .string && !jsonValue.stringValue.isEmpty {
                return unsafeBitCast(jsonValue.stringValue, to: T.self)
            }
            return nil
        } else if T.self == Int.self {
            if jsonValue.type == .number {
                return unsafeBitCast(jsonValue.intValue, to: T.self)
            }
            return nil
        } else if T.self == Double.self {
            if jsonValue.type == .number {
                return unsafeBitCast(jsonValue.doubleValue, to: T.self)
            }
            return nil
        } else if T.self == Bool.self {
            if jsonValue.type == .bool {
                return unsafeBitCast(jsonValue.boolValue, to: T.self)
            }
            return nil
        }
        
        return nil
    }
}

// MARK: - CryoJSONValue 默认值支持 / Default values for CryoJSONValue

/// 支持 `??` 操作符设置默认值（基本类型）
/// Supply a scalar fallback using the nil-coalescing operator.
extension CryoJSONValue {
    /// 使用 `??` 操作符设置默认值
    /// Uses the fallback when the selected value is unavailable.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let title = json["title"] ?? "默认标题"
    /// let status = json["status"] ?? 0
    /// ```
    ///
    /// - Parameters:
    ///   - lhs: JSON 值包装器。 Selected JSON value.
    ///   - rhs: 默认值。 Fallback used when conversion fails.
    /// - Returns: JSON 中的值（如果存在）或默认值。 The selected value or the supplied fallback.
    public static func ?? (lhs: CryoJSONValue<T>, rhs: T) -> T {
        return lhs.value ?? rhs
    }
}

// MARK: - CryoJSONValue 嵌套模型支持 / Nested model support

/// 支持嵌套模型解析（CryoJSONParseable 类型）
/// Handle nested models that conform to CryoJSONParseable.
extension CryoJSONValue where T: CryoJSONParseable {
    /// 获取嵌套模型值（如果存在且类型匹配）
    /// Read a nested model when present and compatible.
    var modelValue: T? {
        let jsonValue = json[keyPath]
        // 如果 JSON 值为 null 或不存在，返回 nil Return nil for missing or null values.
        if jsonValue.type == .null || jsonValue.type == .unknown {
            return nil
        }
        // 使用 toModel 方法解析嵌套模型 Decode the nested model with toModel.
        return jsonValue.toModel(T.self)
    }
    
    /// 使用 `??` 操作符设置默认值（嵌套模型）
    /// Uses the fallback model when the nested model is unavailable.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let details = json["details"] ?? NewDetailsModel(json: JSON())!
    /// // 或者使用默认模型 Or supply a default model
    /// let defaultDetails = NewDetailsModel(json: JSON(["title": "默认详情"]))!
    /// let details = json["details"] ?? defaultDetails
    /// ```
    ///
    /// - Parameters:
    ///   - lhs: JSON 值包装器。 Selected JSON value.
    ///   - rhs: 默认模型实例。 Fallback used when conversion fails.
    /// - Returns: JSON 中的模型（如果存在）或默认模型。 The selected value or the supplied fallback.
    public static func ?? (lhs: CryoJSONValue<T>, rhs: T) -> T {
        return lhs.modelValue ?? rhs
    }
}

// MARK: - CryoJSONValue 嵌套模型数组支持 / Nested model collections

/// 支持嵌套模型数组解析（[CryoJSONParseable] 类型）
/// Decode nested collections whose elements conform to CryoJSONParseable.
/// 使用条件扩展来处理 Array<Element> 类型，其中 Element 遵循 CryoJSONParseable
extension CryoJSONValue where T: RangeReplaceableCollection, T.Element: CryoJSONParseable {
    /// 获取嵌套模型数组值（如果存在且类型匹配）
    /// Read a nested model collection when present and compatible.
    var modelArrayValue: T? {
        let jsonValue = json[keyPath]
        // 如果 JSON 值为 null 或不存在，返回 nil Return nil for missing or null values.
        if jsonValue.type == .null || jsonValue.type == .unknown {
            return nil
        }
        // 使用 toModelArray 方法解析嵌套模型数组 Decode nested elements with toModelArray.
        let array = jsonValue.toModelArray(T.Element.self)
        // 将 [T.Element] 转换为 T 类型 Convert the element array to the requested collection.
        // 由于 T 是 RangeReplaceableCollection，我们可以使用 init(_:) 初始化 Use the collection initializer provided by RangeReplaceableCollection.
        return T(array)
    }
    
    /// 使用 `??` 操作符设置默认值（嵌套模型数组）
    /// Uses the fallback array when the nested models are unavailable.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let comments: [CommentModel] = json["comments"] ?? []
    /// // 或者使用默认数组 Or supply a default array
    /// let defaultComments: [CommentModel] = [CommentModel(json: JSON(["title": "默认"]))!]
    /// let comments = json["comments"] ?? defaultComments
    /// ```
    ///
    /// - Parameters:
    ///   - lhs: JSON 值包装器。 Selected JSON value.
    ///   - rhs: 默认模型数组。 Fallback used when conversion fails.
    /// - Returns: JSON 中的模型数组（如果存在）或默认数组。 The selected value or the supplied fallback.
    public static func ?? (lhs: CryoJSONValue<T>, rhs: T) -> T {
        return lhs.modelArrayValue ?? rhs
    }
}

// MARK: - JSON解析协议 / JSON parsing protocol

/// 通过 SwiftyJSON 值校验并初始化模型。
/// A model that can validate and parse a SwiftyJSON value.
///
/// 适用于支持从 SwiftyJSON 直接解析的模型。
/// Use for models initialized directly from SwiftyJSON.
///
/// 实现该协议后可通过 `toModel`、`toModelArray` 等扩展方法，直接从 JSON 生成模型或模型数组。
/// Use `toModel` or `toModelArray` to decode a single model or an array.
///
/// ### 使用示例 / Example
/// ```swift
/// struct User: CryoJSONParseable {
///     let id: Int
///     let name: String
///     init?(json: JSON) {
///         guard let id = json["id"].int, let name = json["name"].string else { return nil }
///         self.id = id
///         self.name = name
///     }
/// }
/// let user = json.toModel(User.self)
/// let users = json.toModelArray(User.self)
/// ```
/// - Note: 只需实现 `init(json:)` 初始化方法即可。 Implement init(json:) to construct the model.
/// - SeeAlso: `JSON.toModel(_:, keyPath:)`, `JSON.toModelArray(_:, keyPath:)`
///   - json: SwiftyJSON.JSON对象 The input SwiftyJSON value.
public protocol CryoJSONParseable {
    /// 从JSON初始化模型
    /// Creates a model or returns nil for invalid JSON input.
    ///
    /// - Parameter json: SwiftyJSON.JSON对象。 JSON value to inspect.
    init?(json: JSON)
}

/// 同时遵循 Decodable 时提供默认桥接。显式实现 init(json:) 会覆盖这个默认实现。
/// Provide a Decodable bridge unless the model defines its own JSON initializer.
extension CryoJSONParseable where Self: Decodable {
    /// 使用 JSONDecoder 解码，失败返回 nil。不会打印业务正文或凭证。
    /// Uses JSONDecoder and returns nil on failure without logging the body or credentials.
    ///
    /// - Parameter json: 待处理的 JSON。 JSON value to inspect.
    public init?(json: JSON) {
        guard let data = try? json.rawData(), let model = try? JSONDecoder().decode(Self.self, from: data) else {
            return nil
        }
        self = model
    }
}

/// 按字段名选择 JSON 值并解析自定义模型。
/// Selects JSON fields by name and parses custom models.
public extension JSON {
    /// 从JSON中提取目标数据为Data
    /// Extracts JSON bytes for containers or unquoted text bytes for scalars.
    ///
    /// 支持直接提取JSON中的Data数据，若JSON无效则返回原始Data。
    /// Returns the original data if the JSON is invalid.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let result = JSON.extractDataFromJSON(json, originalData: data)
    /// ```
    /// - Note: 若JSON为null或不存在，则返回原始Data。 Returns the original data for a missing or null JSON value.
    /// - Parameters:
    ///   - json: 已选中的业务节点，例如完整响应中的 json["data"]。 JSON value to inspect.
    ///   - originalData: 传入 extractData 的完整响应字节，仅供缺失或空节点回退。 Original response body before extraction.
    /// - Returns: 对象和数组返回 JSON 字节，标量返回文本字节（字符串不带引号）。 JSON bytes for containers or unquoted text bytes for scalars, or a conversion error.
    ///   缺失或 null 返回原始响应。需要严格选择字段时用 data(keyPath:)。
    static func extractDataFromJSON(_ json: SwiftyJSON.JSON, originalData: Data) -> Result<Data, Error> {
        if !json.exists() || json.type == .null {
            return .success(originalData)
        } else {
            do {
                let validData: Data
                switch json.type {
                case .dictionary, .array:
                    validData = try json.rawData()
                case .string:
                    validData = Data(json.stringValue.utf8)
                case .number, .bool:
                    validData = Data(json.stringValue.utf8)
                default:
                    return .success(originalData)
                }
                return .success(validData)
            } catch {
                return .failure(NSError(
                    domain: "DataError",
                    code: -1004,
                    userInfo: [
                        NSLocalizedDescriptionKey: "数据转换失败",
                        NSUnderlyingErrorKey: error
                    ]
                ))
            }
        }
    }

    /// 直接从 JSON 对象转换为遵循 CryoJSONParseable 协议的模型
    /// Creates a model through its JSON initializer.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let user = json.toModel(User.self)
    /// let user = json["data"].toModel(User.self, keyPath: "user")
    /// ```
    /// - Note: 若 keyPath 无效或数据不符合模型，返回 nil。 Returns nil for an invalid key path or incompatible model.
    /// - SeeAlso: `toModelArray(_:keyPath:)`
    /// - Parameters:
    ///   - type: 目标模型类型。 Target type for the model or array elements.
    ///   - keyPath: 当前 JSON 的单个字段名，不拆分点号。nil 选择当前节点。 A single literal key. Dots are part of the name.
    /// - Returns: 转换后的模型，失败返回 nil。 The decoded value or nil on failure.
    func toModel<T: CryoJSONParseable>(_ type: T.Type, keyPath: String? = nil) -> T? {
        let targetJSON: JSON
        if let keyPath = keyPath {
            targetJSON = self[keyPath]
            if targetJSON.type == .null || targetJSON.type == .unknown {
                return nil
            }
        } else {
            targetJSON = self
        }
        return T(json: targetJSON)
    }

    /// 直接从 JSON 对象转换为遵循 CryoJSONParseable 协议的模型数组
    /// Converts a JSON array through the element initializer.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let users = json.toModelArray(User.self)
    /// ```
    /// - Note: 仅当JSON为数组类型时有效。 Applies only to JSON arrays.
    /// - Parameters:
    ///   - type: 目标模型类型。 Target type for the model or array elements.
    ///   - keyPath: 当前 JSON 的单个字段名，不拆分点号。nil 选择当前节点。 A single literal key. Dots are part of the name.
    /// - Returns: 转换后的模型数组。 The converted model array.
    func toModelArray<T: CryoJSONParseable>(_ type: T.Type, keyPath: String? = nil) -> [T] {
        let targetJSON: JSON
        if let keyPath = keyPath {
            targetJSON = self[keyPath]
        } else {
            targetJSON = self
        }

        guard targetJSON.type == .array else { return [] }

        var result: [T] = []
        for (_, json) in targetJSON {
            if let model = T(json: json) {
                result.append(model)
            }
        }
        return result
    }

    /// 直接从 JSON 对象转换为模型（使用自定义解析闭包）
    /// Converts a JSON value using a custom parser.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let user = json.toModel { json in User(json: json) }
    /// ```
    /// - Parameters:
    ///   - parser: 自定义解析闭包。 Converts the selected JSON value into a model.
    /// - Returns: 转换后的模型。 The decoded value or nil on failure.
    func toModel<T>(parser: (JSON) -> T?) -> T? {
        return parser(self)
    }

    /// 直接从 JSON 对象转换为模型数组（使用自定义解析闭包）
    /// Converts a JSON array using a custom parser.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let users = json.toModelArray { json in User(json: json) }
    /// ```
    /// - Parameters:
    ///   - keyPath: 当前 JSON 的单个字段名，不拆分点号。nil 选择当前节点。 A single literal key. Dots are part of the name.
    ///   - parser: 自定义解析闭包。 Converts the selected JSON value into a model.
    /// - Returns: 转换后的模型数组。 The converted model array.
    func toModelArray<T>(keyPath: String? = nil, parser: (JSON) -> T?) -> [T] {
        let targetJSON: JSON
        if let keyPath = keyPath {
            targetJSON = self[keyPath]
        } else {
            targetJSON = self
        }

        guard targetJSON.type == .array else { return [] }

        var result: [T] = []
        for (_, json) in targetJSON {
            if let model = parser(json) {
                result.append(model)
            }
        }
        return result
    }

    // MARK: - 类型安全的便捷取值方法 / Typed value access

    /// 获取数组，支持默认值
    /// Reads an array with a caller-supplied fallback.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let items = json.array("items", defaultValue: [])
    /// ```
    /// - Parameters:
    ///   - keyPath: 键路径。 A single literal key. Dots are part of the name.
    ///   - defaultValue: 默认值，默认为空数组。 Value used when the field is missing or invalid.
    /// - Returns: JSON 数组或默认值。 The array or the supplied fallback.
    func array(_ keyPath: String, defaultValue: [JSON] = []) -> [JSON] {
        return self[keyPath].type == .array ? self[keyPath].arrayValue : defaultValue
    }

    /// 获取可选数组
    /// Reads an array if available.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let items = json.optionalArray("items")
    /// ```
    /// - Parameter keyPath: 键路径。 A single literal key. Dots are part of the name.
    /// - Returns: JSON 数组或 nil。 The array or nil if unavailable.
    func optionalArray(_ keyPath: String) -> [JSON]? {
        return self[keyPath].type == .array ? self[keyPath].arrayValue : nil
    }

    /// 获取字典，支持默认值
    /// Reads a dictionary with a caller-supplied fallback.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let dict = json.dictionary("detail", defaultValue: [:])
    /// ```
    /// - Parameters:
    ///   - keyPath: 键路径。 A single literal key. Dots are part of the name.
    ///   - defaultValue: 默认值，默认为空字典。 Value used when the field is missing or invalid.
    /// - Returns: JSON 字典或默认值。 The dictionary or the supplied fallback.
    func dictionary(_ keyPath: String, defaultValue: [String: JSON] = [:]) -> [String: JSON] {
        return self[keyPath].type == .dictionary ? self[keyPath].dictionaryValue : defaultValue
    }

    /// 获取可选字典
    /// Reads a dictionary if available.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let dict = json.optionalDictionary("detail")
    /// ```
    /// - Parameter keyPath: 键路径。 A single literal key. Dots are part of the name.
    /// - Returns: JSON 字典或 nil。 The dictionary or nil if unavailable.
    func optionalDictionary(_ keyPath: String) -> [String: JSON]? {
        return self[keyPath].type == .dictionary ? self[keyPath].dictionaryValue : nil
    }
    
    // MARK: - 类型推断下标访问（便捷方式） / Type-inferred subscripts
    
    /// 类型推断下标按单个字段名读取，缺失或类型不匹配时可用 `??` 提供默认值。
    /// Selects a typed value that can be used with `??`.
    ///
    /// 点号属于字段名。读取嵌套对象时逐层访问。
    /// Use chained subscripts for nested objects. A dot in a key is literal.
    ///
    /// ```swift
    /// // 读取顶层字段 "user.name"。 Read the literal top-level key.
    /// let literal = json["user.name"] ?? "未知用户"
    /// // 读取 user 对象的 name 字段。 Read the nested name.
    /// let nested = json["user"]["name"].string ?? "未知用户"
    /// ```
    ///
    /// - Parameter keyPath: 当前对象中的单个字段名。 A single literal key. Dots are part of the name.
    /// - Returns: 支持类型推断和 `??` 的包装器。 A typed wrapper supporting `??`.
    subscript<T>(_ keyPath: String) -> CryoJSONValue<T> {
        return CryoJSONValue(json: self, keyPath: keyPath)
    }

    /// 安全获取嵌套 JSON 字符串并解析
    /// Reads an object or array directly or parses a nested JSON string.
    ///
    /// 若目标为对象或数组，直接返回；若为字符串类型，尝试解析为 JSON。
    /// Returns objects and arrays directly and attempts to parse strings as JSON.
    ///
    /// ### 使用示例 / Example
    /// ```swift
    /// let nested = json.parseNestedJSON("profile")
    /// ```
    /// - Parameter keyPath: 键路径。 A single literal key. Dots are part of the name.
    /// - Returns: 如果是对象或数组直接返回，若为字符串则尝试解析，否则返回空 JSON。 The parsed object or array, or an empty JSON value on failure.
    func parseNestedJSON(_ keyPath: String) -> JSON {
        let value = self[keyPath]

        // 如果已经是对象或数组类型，直接返回 Return existing objects and arrays directly.
        if value.type == .dictionary || value.type == .array {
            return value
        }

        // 如果是字符串类型，尝试解析为 JSON Try parsing a string as JSON.
        if value.type == .string {
            let jsonString = value.stringValue
            if let data = jsonString.data(using: .utf8) {
                do {
                    return try JSON(data: data)
                } catch {
                    print("解析嵌套JSON字符串失败: \(error.localizedDescription)")
                }
            }
        }

        // 解析失败返回空 JSON 对象 Return an empty JSON object on failure.
        return JSON()
    }
}
