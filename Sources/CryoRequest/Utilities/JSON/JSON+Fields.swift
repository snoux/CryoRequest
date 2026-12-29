@_exported import CryoCore
import Foundation
@_exported import SwiftyJSON

/// 从当前 JSON 对象按字面键读取并转换标量，键中的点号不表示路径。
/// Converts scalar fields on the current object using literal keys, including dots.
public extension JSON {
    /// 保留字符串原文，数字和布尔值通过 CryoCore 转成文本。容器和 null 不参与转换。
    /// Preserve strings and convert numbers and booleans with CryoCore. Ignore containers and null.
    private func scalarText(_ key: String) -> String? {
        let value = self[key].object
        return (value as? String) ?? (value as? NSNumber)?.string
    }

    /// 将指定字段转换为 String，缺失、null 或格式错误时返回 nil。
    /// Reads a String by literal key. Returns nil for a missing, null or invalid value.
    ///
    /// - Parameter key: 当前对象中的字面字段名。 Literal field name.
    /// - Returns: 转换后的值，失败时返回 nil。 The converted value or nil on failure.
    func stringIfPresent(_ key: String) -> String? {
        scalarText(key)
    }

    /// 读取 String，仅在转换失败时使用默认值 ""。
    /// Reads a String by literal key. Failed conversion uses the fallback, initially an empty string.
    ///
    /// - Parameters:
    ///   - key: 当前对象中的字面字段名。 Literal field name.
    ///   - fallback: 转换失败时使用的值。 Value used if conversion fails.
    /// - Returns: 转换后的值，失败时返回指定值或默认值。 The converted value or the supplied or default fallback on failure.
    func string(_ key: String, default fallback: String = "") -> String {
        stringIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Int，缺失、null 或格式错误时返回 nil。
    /// Reads an Int by literal key. Returns nil for a missing, null or invalid value.
    ///
    /// - Parameter key: 当前对象中的字面字段名。 Literal field name.
    /// - Returns: 转换后的值，失败时返回 nil。 The converted value or nil on failure.
    func intIfPresent(_ key: String) -> Int? {
        scalarText(key)?.int
    }

    /// 读取 Int，仅在转换失败时使用默认值 0。
    /// Reads an Int by literal key. Failed conversion uses the fallback, initially zero.
    ///
    /// - Parameters:
    ///   - key: 当前对象中的字面字段名。 Literal field name.
    ///   - fallback: 转换失败时使用的值。 Value used if conversion fails.
    /// - Returns: 转换后的值，失败时返回指定值或默认值。 The converted value or the supplied or default fallback on failure.
    func int(_ key: String, default fallback: Int = 0) -> Int {
        intIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Int64，缺失、null 或格式错误时返回 nil。
    /// Reads an Int64 by literal key. Returns nil for a missing, null or invalid value.
    ///
    /// - Parameter key: 当前对象中的字面字段名。 Literal field name.
    /// - Returns: 转换后的值，失败时返回 nil。 The converted value or nil on failure.
    func int64IfPresent(_ key: String) -> Int64? {
        scalarText(key)?.int64
    }

    /// 读取 Int64，仅在转换失败时使用默认值 0。
    /// Reads an Int64 by literal key. Failed conversion uses the fallback, initially zero.
    ///
    /// - Parameters:
    ///   - key: 当前对象中的字面字段名。 Literal field name.
    ///   - fallback: 转换失败时使用的值。 Value used if conversion fails.
    /// - Returns: 转换后的值，失败时返回指定值或默认值。 The converted value or the supplied or default fallback on failure.
    func int64(_ key: String, default fallback: Int64 = 0) -> Int64 {
        int64IfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Float，缺失、null 或格式错误时返回 nil。
    /// Reads a Float by literal key. Returns nil for a missing, null or invalid value.
    ///
    /// - Parameter key: 当前对象中的字面字段名。 Literal field name.
    /// - Returns: 转换后的值，失败时返回 nil。 The converted value or nil on failure.
    func floatIfPresent(_ key: String) -> Float? {
        scalarText(key)?.float
    }

    /// 读取 Float，仅在转换失败时使用默认值 0。
    /// Reads a Float by literal key. Failed conversion uses the fallback, initially zero.
    ///
    /// - Parameters:
    ///   - key: 当前对象中的字面字段名。 Literal field name.
    ///   - fallback: 转换失败时使用的值。 Value used if conversion fails.
    /// - Returns: 转换后的值，失败时返回指定值或默认值。 The converted value or the supplied or default fallback on failure.
    func float(_ key: String, default fallback: Float = 0) -> Float {
        floatIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Double，缺失、null 或格式错误时返回 nil。
    /// Reads a Double by literal key. Returns nil for a missing, null or invalid value.
    ///
    /// - Parameter key: 当前对象中的字面字段名。 Literal field name.
    /// - Returns: 转换后的值，失败时返回 nil。 The converted value or nil on failure.
    func doubleIfPresent(_ key: String) -> Double? {
        scalarText(key)?.double
    }

    /// 读取 Double，仅在转换失败时使用默认值 0。
    /// Reads a Double by literal key. Failed conversion uses the fallback, initially zero.
    ///
    /// - Parameters:
    ///   - key: 当前对象中的字面字段名。 Literal field name.
    ///   - fallback: 转换失败时使用的值。 Value used if conversion fails.
    /// - Returns: 转换后的值，失败时返回指定值或默认值。 The converted value or the supplied or default fallback on failure.
    func double(_ key: String, default fallback: Double = 0) -> Double {
        doubleIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Bool，缺失、null 或格式错误时返回 nil。
    /// Reads a Bool by literal key. Returns nil for a missing, null or invalid value.
    ///
    /// - Parameter key: 当前对象中的字面字段名。 Literal field name.
    /// - Returns: 转换后的值，失败时返回 nil。 The converted value or nil on failure.
    func boolIfPresent(_ key: String) -> Bool? {
        scalarText(key)?.bool
    }

    /// 读取 Bool，仅在转换失败时使用默认值 false。
    /// Reads a Bool by literal key. Failed conversion uses the fallback, initially false.
    ///
    /// - Parameters:
    ///   - key: 当前对象中的字面字段名。 Literal field name.
    ///   - fallback: 转换失败时使用的值。 Value used if conversion fails.
    /// - Returns: 转换后的值，失败时返回指定值或默认值。 The converted value or the supplied or default fallback on failure.
    func bool(_ key: String, default fallback: Bool = false) -> Bool {
        boolIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Decimal，缺失、null 或格式错误时返回 nil。
    /// Reads a Decimal by literal key. Returns nil for a missing, null or invalid value.
    ///
    /// - Parameter key: 当前对象中的字面字段名。 Literal field name.
    /// - Returns: 转换后的值，失败时返回 nil。 The converted value or nil on failure.
    func decimalIfPresent(_ key: String) -> Decimal? {
        scalarText(key)?.decimal
    }

    /// 读取 Decimal，仅在转换失败时使用默认值 0。
    /// Reads a Decimal by literal key. Failed conversion uses the fallback, initially zero.
    ///
    /// - Parameters:
    ///   - key: 当前对象中的字面字段名。 Literal field name.
    ///   - fallback: 转换失败时使用的值。 Value used if conversion fails.
    /// - Returns: 转换后的值，失败时返回指定值或默认值。 The converted value or the supplied or default fallback on failure.
    func decimal(_ key: String, default fallback: Decimal = 0) -> Decimal {
        decimalIfPresent(key) ?? fallback
    }

    /// 将指定字段转换为 Date，缺失、null 或格式错误时返回 nil。
    /// Reads a Date by literal key. Returns nil for a missing, null or invalid value.
    ///
    /// - Parameters:
    ///   - key: 当前对象中的字面字段名。 Literal field name.
    ///   - format: 输入日期的格式。 Format used to parse dates.
    /// - Returns: 转换后的值，失败时返回 nil。 The converted value or nil on failure.
    func dateIfPresent(_ key: String, format: CryoDateFormat) -> Date? {
        scalarText(key)?.date(format: format)
    }

    /// 读取 Date，仅在转换失败时使用默认值（默认 nil）。
    /// Reads a Date by literal key. Failed conversion uses the fallback, initially nil.
    ///
    /// - Parameters:
    ///   - key: 当前对象中的字面字段名。 Literal field name.
    ///   - format: 输入日期的格式。 Format used to parse dates.
    ///   - fallback: 转换失败时使用的值。 Value used if conversion fails.
    /// - Returns: 转换后的值，失败时返回指定值或默认值。 The converted value or the supplied or default fallback on failure.
    func date(_ key: String, format: CryoDateFormat, default fallback: Date? = nil) -> Date? {
        dateIfPresent(key, format: format) ?? fallback
    }

}
