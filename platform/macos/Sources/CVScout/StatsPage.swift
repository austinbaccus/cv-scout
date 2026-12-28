import CVScoutCore
import Charts
import SwiftUI

struct StatsPage: View {
    private struct Shown: Sendable, Equatable {
        let stats: Stats
        let furthest: [Application]
    }

    let store: Store
    @State private var live = Live<Shown>()

    var body: some View {
        ScrollingPage {
            if let problem = live.problem { ProblemText(text: problem) }
            if let shown = live.value { parts(shown.stats, shown.furthest) }
        }
        .task {
            await live.follow(store) { db in
                let applications = try store.applications(db, .all)
                let furthest = applications.filter { $0.stage != .applied }.sorted { $0.stage.step > $1.stage.step }.prefix(6)
                return Shown(stats: try store.stats(db, in: .current), furthest: Array(furthest))
            }
        }
    }

    @ViewBuilder private func parts(_ stats: Stats, _ furthest: [Application]) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Tile("Applications", stats.applications, "\(stats.applicationsThisWeek.formatted()) in the last 7 days")
            Tile("Waiting", stats.outcomes[.noResponse] ?? 0, "No response yet")
            Tile("Interviews", stats.interviews, share(stats.interviews, of: stats.applications))
            Tile("Interviewing", stats.outcomes[.interviewing] ?? 0)
            Tile("Offers", stats.outcomes[.offer] ?? 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        HStack(alignment: .top, spacing: 16) {
            Reached(stats: stats)
            FurthestRuns(applications: furthest)
        }
        .fixedSize(horizontal: false, vertical: true)
        Card("Applications per Day") { ActivityGrid(days: stats.perDay, today: stats.today) }
        Card("Job Finder") {
            Facts([
                ("Ready to apply to", stats.jobs.toApply.formatted()), ("Waiting for review", stats.jobs.toReview.formatted()),
                ("Matches found in 7 days", stats.jobs.foundThisWeek.formatted()), ("Postings read in total", stats.jobs.read.formatted()),
                ("Sources turned on", "\(stats.sources.enabled.formatted()) of \(stats.sources.total.formatted())"),
                ("Sources with a problem", stats.sources.failing.formatted()),
            ])
        }
    }

    private func share(_ n: Int, of total: Int) -> String? {
        total == 0 ? nil : "\((Double(n) / Double(total)).formatted(.percent.precision(.fractionLength(0)))) of applications"
    }
}

private struct Tile: View {
    let label: String
    let value: Int
    let note: String?

    init(_ label: String, _ value: Int, _ note: String? = nil) { (self.label, self.value, self.note) = (label, value, note) }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.headline).foregroundStyle(.secondary).lineLimit(1)
                Text(value.formatted()).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                if let note { Text(note).note() }
            }
            .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Small facts next to each other, each with its name above it.
struct Facts: View {
    let facts: [(name: String, value: String)]

    init(_ facts: [(String, String)]) { self.facts = facts.map { (name: $0.0, value: $0.1) } }

    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            ForEach(facts, id: \.name) { fact in
                VStack(alignment: .leading, spacing: 4) {
                    Text(fact.name).note()
                    Text(fact.value).font(.title3).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct Reached: View {
    let stats: Stats

    var body: some View {
        Card("How Far They Got") {
            Chart(Stage.allCases, id: \.self) { stage in
                let reached = stats.reached[stage] ?? 0
                BarMark(x: .value("Applications", reached), y: .value("Stage", stage.name), height: .fixed(14))
                    .annotation(position: .trailing) { Text(reached.formatted()).font(.callout).monospacedDigit() }
            }
            .chartXAxis(.hidden)
            // The longest bar leaves room for its number.
            .chartXScale(domain: 0...max(1, stats.applications), range: .plotDimension(endPadding: 52))
            // The names stand beside the bars, without lines between the rows.
            .chartYAxis { AxisMarks(preset: .aligned, position: .leading) { _ in AxisValueLabel().font(.callout) } }
            .frame(height: 256)
            Text("Each bar counts the applications that got at least that far.").note()
        }
    }
}

private struct FurthestRuns: View {
    let applications: [Application]

    var body: some View {
        Card("Furthest Runs") {
            if applications.isEmpty { Text("The applications that get past the first step show up here.").note() }
            VStack(spacing: 14) {
                ForEach(applications) { application in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 12) {
                            Text(application.company).fontWeight(.semibold)
                            Text(application.title).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            StageTrack(stage: application.stage, outcome: application.outcome)
                        }
                        .lineLimit(1)
                        Text("\(application.stage.name) · \(application.outcome.name)").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// One segment per stage, filled up to the furthest one. In color while it's alive or won, gray once it's over.
struct StageTrack: View {
    let stage: Stage
    let outcome: Outcome

    var body: some View {
        let color = RowColor(outcome.isActive || outcome == .offer ? .accentColor : .gray)
        // Not NSLevelIndicator, because tables have one in each row. See RowChoices.
        HStack(spacing: 2) {
            ForEach(Stage.allCases, id: \.self) { one in
                RoundedRectangle(cornerRadius: 2).fill(one.step <= stage.step ? AnyShapeStyle(color) : AnyShapeStyle(.quaternary))
            }
        }
        .frame(width: 112, height: 10)
        .help(stage.name)
        .accessibilityElement()
        .accessibilityLabel("Got to: \(stage.name)")
    }
}

/// Applications per day over the past year, with a column for each week.
private struct ActivityGrid: View {
    private struct Day: Identifiable {
        let id: String
        let count: Int
    }
    private struct Week: Identifiable {
        let id: Int
        let month: String?
        /// The last week ends today.
        let days: [Day]
    }

    private static let weekCount = 53
    private let weeks: [Week]
    private let most: Int

    /// `today` is a date such as 2026-12-25. Everything is counted in whole days, so time zones don't matter here.
    init(days: [Stats.Day], today: String) {
        let counts = Dictionary(uniqueKeysWithValues: days.map { ($0.date, $0.count) })
        most = counts.values.max() ?? 0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = Locale(identifier: "en_US")
        let style = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        let last = (try? style.parse(today)) ?? .now
        let start = calendar.date(byAdding: .day, value: -(calendar.component(.weekday, from: last) - 1 + (Self.weekCount - 1) * 7), to: last)!
        var month = 0
        weeks = (0..<Self.weekCount).map { week in
            let dates = (0..<7).map { calendar.date(byAdding: .day, value: week * 7 + $0, to: start)! }
            let new = calendar.component(.month, from: dates[0])
            defer { month = new }
            // The first weeks can be the end of a month, whose name would run into the next one.
            let isShort = week == 0 && calendar.component(.month, from: calendar.date(byAdding: .day, value: 14, to: dates[0])!) != new
            return Week(
                id: week, month: new != month && week < Self.weekCount - 2 && !isShort ? calendar.shortMonthSymbols[new - 1] : nil,
                days: dates.filter { $0 <= last }.map { date in
                    let name = date.formatted(style)
                    return Day(id: name, count: counts[name] ?? 0)
                })
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 3) {
                ForEach(weeks) { week in
                    VStack(alignment: .leading, spacing: 3) {
                        Color.clear.frame(height: 12).overlay(alignment: .leading) { Text(week.month ?? "").fixedSize() }
                        ForEach(week.days) { day in
                            cell(level(day.count)).help("\(count(day.count, "application")) on \(day.id)")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            HStack(spacing: 3) {
                Spacer()
                Text("Less")
                ForEach(0..<5) { cell($0).frame(width: 10) }
                Text("More")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .accessibilityElement()
        .accessibilityLabel("Applications per day over the past year")
    }

    private func level(_ count: Int) -> Int { count == 0 ? 0 : Int((Double(count) / Double(most) * 4).rounded(.up)) }

    private func cell(_ level: Int) -> some View {
        RoundedRectangle(cornerRadius: 2).fill(level == 0 ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.tint.opacity([0, 0.35, 0.57, 0.8, 1][level])))
            .aspectRatio(1, contentMode: .fit)
    }
}
