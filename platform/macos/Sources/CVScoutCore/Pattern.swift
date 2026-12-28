import Foundation

/// A regular expression. Swift's own can't look back yet, which several of these need.
package struct Pattern: @unchecked Sendable {
    private let expression: NSRegularExpression

    /// Only for patterns in this code, which the tests run. Upper and lower case are the same unless `exact` is true. With `byLine`, "^" and
    /// "$" are the ends of each line.
    package init(_ pattern: String, exact: Bool = false, byLine: Bool = false) {
        var options: NSRegularExpression.Options = exact ? [] : .caseInsensitive
        if byLine { options.insert(.anchorsMatchLines) }
        expression = try! NSRegularExpression(pattern: pattern, options: options)
    }

    package static func escaped(_ text: String) -> String { NSRegularExpression.escapedPattern(for: text) }

    package func isIn(_ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    /// Every match, each with its groups. Group 0 is the whole match, and a group that isn't part of it is nil.
    package func matches(in text: String) -> [[Substring?]] {
        expression.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { text[$0] } }
        }
    }

    package func first(in text: String) -> [Substring?]? {
        guard let match = expression.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) else { return nil }
        return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { text[$0] } }
    }

    package func replaced(in text: String, with replacement: String) -> String {
        expression.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }
}

extension String {
    /// Without accents, so "San José" is "San Jose".
    package var plain: String {
        let letters = decomposedStringWithCompatibilityMapping.unicodeScalars.filter { $0.properties.canonicalCombiningClass == .notReordered }
        return String(String.UnicodeScalarView(letters))
    }
}

extension Sequence where Element: Hashable {
    /// The first of each, in order.
    package var unique: [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
