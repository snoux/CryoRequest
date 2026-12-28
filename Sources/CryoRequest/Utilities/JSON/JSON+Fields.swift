@_exported import CryoCore
import Foundation
@_exported import SwiftyJSON

public extension JSON {
    /// 主动进行字段类型转换。按当前层的字面键取值，不解释点号路径。
    var fields: CryoJSONFields { CryoJSONFields(json: self) }
}

/// 当前对象的字段读取器，避免与旧版同名 keyPath 方法冲突。
public struct CryoJSONFields {
    /// 仅保留当前解析节点。
    fileprivate let json: JSON

    /// 将指定字段转换为 String，缺失、null 或格式错误时返回 nil。
    public func stringIfPresent(_ key: String) -> String? {
        CryoField(json[key].object).string
    }

    /// 读取 String，仅在转换失败时使用默认值 ""。
    public func string(_ key: String, default fallback: String = "") -> String {
        stringIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Int，缺失、null 或格式错误时返回 nil。
    public func intIfPresent(_ key: String) -> Int? {
        CryoField(json[key].object).int
    }

    /// 读取 Int，仅在转换失败时使用默认值 0。
    public func int(_ key: String, default fallback: Int = 0) -> Int {
        intIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Int64，缺失、null 或格式错误时返回 nil。
    public func int64IfPresent(_ key: String) -> Int64? {
        CryoField(json[key].object).int64
    }

    /// 读取 Int64，仅在转换失败时使用默认值 0。
    public func int64(_ key: String, default fallback: Int64 = 0) -> Int64 {
        int64IfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Float，缺失、null 或格式错误时返回 nil。
    public func floatIfPresent(_ key: String) -> Float? {
        CryoField(json[key].object).float
    }

    /// 读取 Float，仅在转换失败时使用默认值 0。
    public func float(_ key: String, default fallback: Float = 0) -> Float {
        floatIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Double，缺失、null 或格式错误时返回 nil。
    public func doubleIfPresent(_ key: String) -> Double? {
        CryoField(json[key].object).double
    }

    /// 读取 Double，仅在转换失败时使用默认值 0。
    public func double(_ key: String, default fallback: Double = 0) -> Double {
        doubleIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Bool，缺失、null 或格式错误时返回 nil。
    public func boolIfPresent(_ key: String) -> Bool? {
        CryoField(json[key].object).bool
    }

    /// 读取 Bool，仅在转换失败时使用默认值 false。
    public func bool(_ key: String, default fallback: Bool = false) -> Bool {
        boolIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Decimal，缺失、null 或格式错误时返回 nil。
    public func decimalIfPresent(_ key: String) -> Decimal? {
        CryoField(json[key].object).decimal
    }

    /// 读取 Decimal，仅在转换失败时使用默认值 0。
    public func decimal(_ key: String, default fallback: Decimal = 0) -> Decimal {
        decimalIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Date，缺失、null 或格式错误时返回 nil。
    public func dateIfPresent(_ key: String, format: CryoDateFormat) -> Date? {
        CryoField(json[key].object).date(format: format)
    }

    /// 读取 Date，仅在转换失败时使用默认值（默认 nil）。
    public func date(_ key: String, format: CryoDateFormat, default fallback: Date? = nil) -> Date? {
        dateIfPresent(key, format: format) ?? fallback
    }

}
