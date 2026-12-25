import CVScoutCore
import Foundation

/// Data from a job site, read without counting on anything: whatever is missing or of another kind is nil or empty.
struct JSON {
    private let value: Any?

    private init(_ value: Any?) { self.value = value }

    init(_ data: Data) throws { value = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }

    subscript(name: String) -> JSON { JSON((value as? [String: Any])?[name]) }

    /// nil when there's nothing but space.
    var text: String? { (value as? String)?.orNil }

    /// The parts of a list, or none.
    var items: [JSON] { (value as? [Any] ?? []).map(JSON.init) }

    var isList: Bool { value is [Any] }

    /// The names and values of an object, in the order of the names.
    var fields: [(name: String, value: JSON)] {
        (value as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, JSON($0.value)) }
    }

    var number: Double? { (value as? NSNumber)?.doubleValue }

    /// A whole number, with what's after the point left out. Amounts that can't be meant are nil.
    var whole: Int? { number.flatMap { abs($0) < 1e15 ? Int($0) : nil } }

    var isTrue: Bool { value as? Bool == true }
    var isFalse: Bool { value as? Bool == false }

    /// An id, which some sites write as a number and others as text.
    var id: String? { text ?? whole.map(String.init) }

    /// For what a posting can't do without.
    func needed(_ name: String) throws -> String {
        guard let text = self[name].text else { throw SiteProblem.failed("The site sent a posting without its \(name)") }
        return text
    }

    func neededList(_ name: String) throws -> [JSON] {
        guard self[name].isList else { throw SiteProblem.failed("The site sent something unexpected") }
        return self[name].items
    }
}
