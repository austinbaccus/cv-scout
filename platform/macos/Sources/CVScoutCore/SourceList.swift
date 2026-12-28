import Foundation

/// How the Sources page tells, sorts and filters what it shows.
extension Source {
    /// Whether the finder still has to get to this site.
    public var awaitsFinder: Bool { enabled && reader != .agent && (reader == .detect || checkRequested || lastCheckedAt == nil) }

    public var readBy: String {
        switch (reader, feed) {
        case (.detect, _): "Finding out"
        case (.agent, _), (_, nil): "AI agent"
        case (_, "smartrecruiters"?): "SmartRecruiters feed"
        case (_, let feed?): "\(feed.prefix(1).uppercased())\(feed.dropFirst()) feed"
        }
    }

    public var kindName: String { kind == .company ? "Company" : "Job board" }

    /// The address without what every address has.
    public var shortURL: String { Self.start.replaced(in: url, with: "") }

    private static let start = Pattern(#"^https?://(www\.)?"#)
}

public struct SourceFilter: Equatable, Sendable {
    public var search = ""
    public var kind: SourceKind?
    public var readBy: String?
    public var industry: String?

    public init() {}

    public func callAsFunction(_ sources: [Source]) -> [Source] {
        let words = search.trimmed.lowercased()
        return sources.filter {
            (kind == nil || $0.kind == kind) && (readBy == nil || $0.readBy == readBy) && (industry == nil || $0.industry == industry)
                && (words.isEmpty || "\($0.name) \($0.url)".lowercased().contains(words))
        }
    }

    /// The last site of a kind can change while its filter is on. Then the filter no longer applies.
    public mutating func forget(whatIsNotIn sources: [Source]) {
        if !sources.contains(where: { $0.readBy == readBy }) { readBy = nil }
        if !sources.contains(where: { $0.industry == industry }) { industry = nil }
    }
}

/// Sorts sites by one column. Those without an industry or a date stay at the bottom either way.
public struct SourceOrder: SortComparator, Sendable {
    public enum Column: Sendable { case name, kind, industry, readBy, checked, matches }

    public let column: Column
    public var order: SortOrder

    /// Text starts from A. Dates and counts start from the newest and the most.
    public init(_ column: Column) { (self.column, order) = (column, column == .checked || column == .matches ? .reverse : .forward) }

    public func compare(_ a: Source, _ b: Source) -> ComparisonResult {
        let byColumn: ComparisonResult =
            switch column {
            case .name: directed(Self.text(a.name, b.name))
            case .kind: directed(Self.text(a.kindName, b.kindName))
            case .readBy: directed(Self.text(a.readBy, b.readBy))
            case .matches: directed(Self.values(a.openJobs, b.openJobs))
            case .industry: compare(a.industry, b.industry, by: Self.text)
            case .checked: compare(a.lastCheckedAt, b.lastCheckedAt, by: Self.values)
            }
        return byColumn != .orderedSame ? byColumn : column == .name ? Self.values(a.id, b.id) : Self.text(a.name, b.name)
    }

    private func directed(_ result: ComparisonResult) -> ComparisonResult {
        guard order == .reverse else { return result }
        return result == .orderedAscending ? .orderedDescending : result == .orderedDescending ? .orderedAscending : .orderedSame
    }

    private func compare<T>(_ a: T?, _ b: T?, by compare: (T, T) -> ComparisonResult) -> ComparisonResult {
        guard let a, let b else { return Self.values(a == nil ? 1 : 0, b == nil ? 1 : 0) }
        return directed(compare(a, b))
    }

    private static func text(_ a: String, _ b: String) -> ComparisonResult { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) }

    private static func values<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult { a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame }
}
