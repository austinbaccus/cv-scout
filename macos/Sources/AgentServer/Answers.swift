import CVScoutCore
import Foundation
import MCP

/// A record as JSON: its properties in snake_case, times in UTC, and null for what isn't there.
func record(_ value: Any) -> Value {
    switch value {
    case let value as Value: return value
    case let value as String: return .string(value)
    case let value as Bool: return .bool(value)
    case let value as Int: return .int(value)
    case let value as Int64: return .int(Int(value))
    case let value as Date: return .string(moment(value))
    case let value as any RawRepresentable: return record(value.rawValue)
    default: break
    }
    let mirror = Mirror(reflecting: value)
    switch mirror.displayStyle {
    case .optional: return mirror.children.first.map { record($0.value) } ?? .null
    case .collection: return .array(mirror.children.map { record($0.value) })
    default:
        return .object(Dictionary(uniqueKeysWithValues: mirror.children.compactMap { child in child.label.map { (snakeCase($0), record(child.value)) } }))
    }
}

private func moment(_ date: Date) -> String {
    let (seconds, micros) = date.micros.quotientAndRemainder(dividingBy: 1_000_000)
    let whole = Date(timeIntervalSince1970: Double(seconds)).formatted(.iso8601)
    guard micros > 0 else { return whole }
    let digits = String(micros)
    return "\(whole.dropLast()).\(String(repeating: "0", count: 6 - digits.count))\(digits)Z"
}

private func snakeCase(_ name: String) -> String {
    name.reduce(into: "") { $0 += $1.isUppercase ? "_\($1.lowercased())" : String($1) }
}

extension Value {
    /// Only these fields of a record.
    func only(_ names: String...) -> Value { .object((objectValue ?? [:]).filter { names.contains($0.key) }) }

    func without(_ names: String...) -> Value { .object((objectValue ?? [:]).filter { !names.contains($0.key) }) }

    func with(_ more: [String: Value]) -> Value { .object((objectValue ?? [:]).merging(more) { $1 }) }
}

extension CallTool.Result {
    /// As text for agents that only read that, and as structured content. That has to be an object, so other values go inside one.
    static func answer(_ value: Value) throws -> CallTool.Result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = try value.stringValue ?? String(decoding: encoder.encode(value), as: UTF8.self)
        return try .structured(value.objectValue == nil ? ["result": value] : value, content: [.text(text)])
    }
}
