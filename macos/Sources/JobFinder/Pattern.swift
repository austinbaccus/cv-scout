import Foundation

/// A regular expression. Swift's own can't look back yet, which several of these need.
struct Pattern: @unchecked Sendable {
    private let expression: NSRegularExpression

    /// Only for patterns in this code, which the tests run. Upper and lower case are the same unless `exact` is true.
    init(_ pattern: String, exact: Bool = false) {
        expression = try! NSRegularExpression(pattern: pattern, options: exact ? [] : .caseInsensitive)
    }

    static func escaped(_ text: String) -> String { NSRegularExpression.escapedPattern(for: text) }

    func isIn(_ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    /// Every match, each with its groups. Group 0 is the whole match, and a group that isn't part of it is nil.
    func matches(in text: String) -> [[Substring?]] {
        expression.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { text[$0] } }
        }
    }

    func first(in text: String) -> [Substring?]? {
        guard let match = expression.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) else { return nil }
        return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { text[$0] } }
    }

    func replaced(in text: String, with replacement: String) -> String {
        expression.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var orNil: String? { trimmed.isEmpty ? nil : trimmed }

    /// Without accents, so "San José" is "San Jose".
    var plain: String {
        String(String.UnicodeScalarView(decomposedStringWithCompatibilityMapping.unicodeScalars.filter { $0.properties.canonicalCombiningClass == .notReordered }))
    }
}

extension Sequence where Element: Hashable {
    /// The first of each, in order.
    var unique: [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
