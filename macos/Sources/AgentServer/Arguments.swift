import CVScoutCore
import Foundation
import MCP

/// The arguments of a call, after they were checked against the tool's schema.
struct Arguments {
    private let values: [String: Value]

    init(_ given: [String: Value]?, for tool: Tool) throws {
        let checked = try Schema(root: tool.inputSchema).fit(.object(given ?? [:]), to: tool.inputSchema, at: "")
        values = checked.objectValue ?? [:]
    }

    /// An argument that has to be there, or has a default.
    func get<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T {
        guard let value: T = try find(name) else { throw Problem.invalid("\(name) is missing") }
        return value
    }

    func find<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T? {
        guard let value = values[name], value != .null else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = moment(text) else { throw Problem.invalid("\(name): \"\(text)\" isn't a time such as 2026-12-25T10:00:00Z") }
            return date
        }
        do {
            return try decoder.decode(T.self, from: JSONEncoder().encode(value))
        } catch let error as DecodingError {
            // The schema was checked, so this would be a mistake in it.
            throw Problem.invalid("\(name) can't be read: \(error.localizedDescription)")
        }
    }

    /// An argument as the JSON it came as.
    func json(_ name: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(values[name] ?? .null), as: UTF8.self)
    }
}

/// A time, or the start of a day. Without a time zone it's UTC.
private func moment(_ text: String) -> Date? {
    let text = text.replacing(" ", with: "T")
    for text in [text, text + "Z"] {
        for style in [Date.ISO8601FormatStyle(includingFractionalSeconds: true), Date.ISO8601FormatStyle()] {
            if let date = try? style.parse(text) { return date }
        }
    }
    return text.count == 10 ? try? Date.ISO8601FormatStyle.iso8601.year().month().day().parse(text) : nil
}

/// Checks a value against as much of JSON Schema as the tools use.
///
/// Models get types slightly wrong, such as "5" for 5, or a list written as text. What is meant is clear, so those are put right.
struct Schema {
    let root: Value

    /// The value with the defaults filled in, or a problem that says which part is wrong.
    func fit(_ value: Value, to schema: Value, at path: String) throws -> Value {
        let rules = resolved(schema)
        if let choices = rules["anyOf"]?.arrayValue { return try fit(value, toOneOf: choices, at: path) }
        let value = converted(value, to: rules["type"]?.stringValue)
        try checkType(value, rules, path)
        if let allowed = rules["enum"]?.arrayValue ?? rules["const"].map({ [$0] }), !allowed.contains(value) {
            throw wrong(path, "has to be one of: \(allowed.map(Self.text).joined(separator: ", "))")
        }
        try checkLimits(value, rules, path)
        switch value {
        case .array(let items):
            guard let schema = rules["items"] else { return value }
            return .array(try items.enumerated().map { try fit($1, to: schema, at: "\(path)[\($0)]") })
        case .object(let given):
            guard let properties = rules["properties"]?.objectValue else { return value }
            return .object(try fit(given, to: properties, required: rules["required"]?.arrayValue ?? [], at: path))
        default:
            return value
        }
    }

    private func fit(_ given: [String: Value], to properties: [String: Value], required: [Value], at path: String) throws -> [String: Value] {
        var found: [String: Value] = [:]
        for (name, schema) in properties.sorted(by: { $0.key < $1.key }) {
            let place = path.isEmpty ? name : "\(path).\(name)"
            if let value = given[name] {
                found[name] = try fit(value, to: schema, at: place)
            } else if required.contains(.string(name)) {
                throw wrong(place, "is missing")
            } else {
                found[name] = schema.objectValue?["default"]
            }
        }
        return found
    }

    private func fit(_ value: Value, toOneOf choices: [Value], at path: String) throws -> Value {
        if value == .null, choices.contains(where: { resolved($0)["type"] == "null" }) { return .null }
        var problem: (any Error)?
        for choice in choices where resolved(choice)["type"] != "null" {
            do { return try fit(value, to: choice, at: path) } catch { problem = problem ?? error }
        }
        throw problem ?? wrong(path, "isn't allowed")
    }

    private func resolved(_ schema: Value) -> [String: Value] {
        let rules = schema.objectValue ?? [:]
        guard let name = rules["$ref"]?.stringValue?.split(separator: "/").last else { return rules }
        return root.objectValue?["$defs"]?.objectValue?[String(name)]?.objectValue ?? [:]
    }

    private func converted(_ value: Value, to type: String?) -> Value {
        switch (type, value) {
        case ("integer", .double(let number)): Int(exactly: number).map(Value.int) ?? value
        case ("integer", .string(let text)): Int(text).map(Value.int) ?? value
        case ("boolean", .string(let text)): Bool(text.lowercased()).map(Value.bool) ?? value
        case ("array", .string(let text)), ("object", .string(let text)): (try? JSONDecoder().decode(Value.self, from: Data(text.utf8))) ?? value
        default: value
        }
    }

    private func checkType(_ value: Value, _ rules: [String: Value], _ path: String) throws {
        let (fits, name) =
            switch rules["type"]?.stringValue {
            case "string": (value.stringValue != nil, "text")
            case "integer": (value.intValue != nil, "a whole number")
            case "boolean": (value.boolValue != nil, "true or false")
            case "array": (value.arrayValue != nil, "a list")
            case "object": (value.objectValue != nil, "an object")
            default: (true, "")
            }
        if !fits { throw wrong(path, "has to be \(name)") }
    }

    private func checkLimits(_ value: Value, _ rules: [String: Value], _ path: String) throws {
        func limit(_ name: String) -> Int? { rules[name]?.intValue }
        switch value {
        case .int(let number):
            if let least = limit("minimum"), number < least { throw wrong(path, "has to be at least \(least)") }
            if let most = limit("maximum"), number > most { throw wrong(path, "has to be at most \(most)") }
        case .string(let text):
            if let most = limit("maxLength"), text.count > most { throw wrong(path, "can have at most \(most) characters") }
        case .array(let items):
            if let least = limit("minItems"), items.count < least { throw wrong(path, "needs at least \(least)") }
            if let most = limit("maxItems"), items.count > most { throw wrong(path, "can have at most \(most)") }
        default: break
        }
    }

    private func wrong(_ path: String, _ what: String) -> Problem { .invalid("\(path.isEmpty ? "The input" : path) \(what)") }

    private static func text(_ value: Value) -> String { value.stringValue ?? value.intValue.map(String.init) ?? "null" }
}
