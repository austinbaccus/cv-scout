import CVScoutCore
import Foundation

/// Rules in Claude Code's settings that take away the tools that send or change email. Reading keeps working.
///
/// Claude Code never offers a denied tool to an agent, whatever the agent was told, also with permission prompts turned off. The Code tab
/// of Claude Desktop follows the same settings.
public struct EmailGuard: Sendable {
    private let rules: [String]
    private let claude: URL

    /// - Parameter claude: Claude Code's own folder.
    public init(store: Store, claude: URL) throws { (rules, self.claude) = (try store.blockedEmailTools(), claude) }

    /// Whether Claude Code has ever run here.
    public var isPossible: Bool { FileManager.default.fileExists(atPath: claude.path) }

    /// Whether all the rules are there.
    public func isOn() throws -> Bool {
        let there = Set(try denied(in: read()).compactMap(\.text))
        return there.isSuperset(of: rules)
    }

    /// Adds the rules or takes them out, and leaves every other setting as it is.
    public func turn(on: Bool) throws {
        var settings = try read()
        var permissions = settings["permissions"] ?? .object([])
        var denied = try denied(in: settings)
        if on {
            let there = Set(denied.compactMap(\.text))
            denied += rules.filter { !there.contains($0) }.map { .plain("\"\($0)\"") }
        } else {
            denied.removeAll { $0.text.map(rules.contains) == true }
        }
        permissions["deny"] = denied.isEmpty ? nil : .list(denied)
        settings["permissions"] = permissions.isEmpty ? nil : permissions
        try write(settings)
    }

    private static let unreadable = Problem.invalid("Claude Code's settings file can't be read, so nothing was changed. Check ~/.claude/settings.json for a typing mistake")

    /// Some people keep the file elsewhere, with a link to it here.
    private var file: URL { claude.appending(path: "settings.json").resolvingSymlinksInPath() }

    private func read() throws -> OrderedJSON {
        guard FileManager.default.fileExists(atPath: file.path) else { return .object([]) }
        let data = try Data(contentsOf: file)
        if String(decoding: data, as: UTF8.self).trimmed.isEmpty { return .object([]) }
        guard let settings = OrderedJSON(data), case .object = settings else { throw Self.unreadable }
        return settings
    }

    private func denied(in settings: OrderedJSON) throws -> [OrderedJSON] {
        guard let permissions = settings["permissions"] else { return [] }
        guard case .object = permissions else { throw Self.unreadable }
        guard let denied = permissions["deny"] else { return [] }
        guard case .list(let rules) = denied else { throw Self.unreadable }
        return rules
    }

    private func write(_ settings: OrderedJSON) throws {
        let files = FileManager.default
        guard isPossible else { throw Problem.invalid("Claude Code hasn't been used on this computer yet") }
        let mode = try? files.attributesOfItem(atPath: file.path)[.posixPermissions]
        try Data((settings.written() + "\n").utf8).write(to: file, options: .atomic)
        if let mode { try files.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path) }
    }
}

/// JSON that keeps its order and the way its values are written, so a person finds their file as they left it.
enum OrderedJSON {
    case object([(name: String, value: OrderedJSON)])
    case list([OrderedJSON])
    /// Text, a number, true, false or null, as it is in the file. Names of an object are kept the same way, with their quotation marks.
    case plain(String)

    /// nil if it isn't valid.
    init?(_ data: Data) {
        guard (try? JSONSerialization.jsonObject(with: data)) != nil else { return nil }
        var reader = Reader(bytes: Array(data))
        self = reader.value()
    }

    var isEmpty: Bool {
        switch self {
        case .object(let fields): fields.isEmpty
        case .list(let items): items.isEmpty
        case .plain: false
        }
    }

    /// What a text says.
    var text: String? {
        guard case .plain(let written) = self else { return nil }
        return try? JSONDecoder().decode(String.self, from: Data(written.utf8))
    }

    subscript(name: String) -> OrderedJSON? {
        get {
            guard case .object(let fields) = self else { return nil }
            return fields.last { $0.name == "\"\(name)\"" }?.value
        }
        set {
            guard case .object(var fields) = self else { return }
            let place = fields.lastIndex { $0.name == "\"\(name)\"" }
            switch (place, newValue) {
            case (let place?, let value?): fields[place].value = value
            case (let place?, nil): fields.remove(at: place)
            case (nil, let value?): fields.append(("\"\(name)\"", value))
            case (nil, nil): break
            }
            self = .object(fields)
        }
    }

    func written(_ indent: String = "") -> String {
        let inner = indent + "  "
        func lines(_ parts: [String], _ open: String, _ close: String) -> String {
            parts.isEmpty ? open + close : "\(open)\n\(parts.map { inner + $0 }.joined(separator: ",\n"))\n\(indent)\(close)"
        }
        switch self {
        case .object(let fields): return lines(fields.map { "\($0.name): \($0.value.written(inner))" }, "{", "}")
        case .list(let items): return lines(items.map { $0.written(inner) }, "[", "]")
        case .plain(let text): return text
        }
    }

    /// Only for text that is known to be valid.
    private struct Reader {
        let bytes: [UInt8]
        var place = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        private var next: UInt8? { place < bytes.count ? bytes[place] : nil }

        private mutating func skip(_ characters: String) {
            while let next, characters.utf8.contains(next) { place += 1 }
        }

        mutating func value() -> OrderedJSON {
            skip(" \t\r\n")
            switch next {
            case UInt8(ascii: "{"):
                var fields: [(name: String, value: OrderedJSON)] = []
                while startsPart(before: "}") {
                    let name = plain()
                    skip(" \t\r\n:")
                    fields.append((name, value()))
                }
                return .object(fields)
            case UInt8(ascii: "["):
                var items: [OrderedJSON] = []
                while startsPart(before: "]") { items.append(value()) }
                return .list(items)
            default: return .plain(plain())
            }
        }

        /// Goes past the bracket or comma in front of the next part, or past the closing bracket when there is none.
        private mutating func startsPart(before close: Unicode.Scalar) -> Bool {
            skip(" \t\r\n")
            if next != UInt8(ascii: close) { place += 1 }
            skip(" \t\r\n")
            guard let next, next != UInt8(ascii: close) else {
                place += 1
                return false
            }
            return true
        }

        private mutating func plain() -> String {
            let start = place
            if next == UInt8(ascii: "\"") {
                place += 1
                while let next, next != UInt8(ascii: "\"") { place += next == UInt8(ascii: "\\") ? 2 : 1 }
                place += 1
            } else {
                while let next, !" \t\r\n,]}".utf8.contains(next) { place += 1 }
            }
            return String(decoding: bytes[start..<min(place, bytes.count)], as: UTF8.self)
        }
    }
}
