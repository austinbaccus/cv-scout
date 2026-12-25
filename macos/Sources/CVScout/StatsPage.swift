import CVScoutCore
import SwiftUI

struct StatsPage: View {
    private struct Shown: Sendable {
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
            Tile("Got an interview", stats.interviews, share(stats.interviews, of: stats.applications))
            Tile("Interviewing now", stats.outcomes[.interviewing] ?? 0)
            Tile("Offers", stats.outcomes[.offer] ?? 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        HStack(alignment: .top, spacing: 24) {
            Reached(stats: stats)
            FurthestRuns(applications: furthest)
        }
        .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 20) {
            Heading("Applications per day")
            ActivityGrid(days: stats.perDay, today: stats.today)
        }
        .panel()
        VStack(alignment: .leading, spacing: 20) {
            Heading("Job finder")
            Facts([
                ("Ready to apply to", stats.jobs.toApply.formatted()), ("Waiting for review", stats.jobs.toReview.formatted()),
                ("Matches found in 7 days", stats.jobs.foundThisWeek.formatted()), ("Postings read in total", stats.jobs.read.formatted()),
                ("Sources turned on", "\(stats.sources.enabled.formatted()) of \(stats.sources.total.formatted())"),
                ("Sources with a problem", stats.sources.failing.formatted()),
            ])
        }
        .panel()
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
        VStack(alignment: .leading, spacing: 12) {
            Text(label).microLabel().lineLimit(1).minimumScaleFactor(0.7)
            Text(value.formatted()).font(.dots(44)).foregroundStyle(Color.brand)
            if let note { Text(note).note() }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .panel()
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
                VStack(alignment: .leading, spacing: 8) {
                    Text(fact.name).font(.mono(12)).foregroundStyle(Color.muted)
                    Text(fact.value).font(.mono(18))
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
        VStack(alignment: .leading, spacing: 20) {
            Heading("How far they got")
            VStack(spacing: 9) {
                ForEach(Stage.allCases, id: \.self) { stage in
                    let count = stats.reached[stage] ?? 0
                    HStack(spacing: 12) {
                        Text(stage.name).font(.mono(12)).frame(width: 110, alignment: .leading)
                        GeometryReader { lane in
                            UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4).fill(Color.brand)
                                .frame(width: stats.applications == 0 ? 0 : lane.size.width * Double(count) / Double(stats.applications))
                        }
                        .frame(height: 12)
                        .overlay(alignment: .leading) { Rectangle().fill(Color.borderSoft).frame(width: 1) }
                        Text(count.formatted()).frame(minWidth: 30, alignment: .trailing)
                    }
                    .help("\(count) of \(stats.applications) got to \(stage.name.lowercased()) or further")
                    .accessibilityElement(children: .combine)
                }
            }
            Text("Each bar counts the applications that got at least that far.").note()
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .panel()
    }
}

private struct FurthestRuns: View {
    let applications: [Application]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Heading("Furthest runs")
            if applications.isEmpty { Text("The applications that get past the first step show up here.").note() }
            VStack(spacing: 14) {
                ForEach(applications) { application in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 12) {
                            Text(application.company).fontWeight(.bold)
                            Text(application.title).font(.mono(12)).foregroundStyle(Color.muted)
                            Spacer(minLength: 0)
                            StageTrack(stage: application.stage, outcome: application.outcome)
                        }
                        .lineLimit(1)
                        Text("\(application.stage.name) · \(application.outcome.name)").microLabel()
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .panel()
    }
}

/// One cell per stage, filled up to the furthest one. Orange while it's alive or won, gray once it's over.
struct StageTrack: View {
    let stage: Stage
    let outcome: Outcome

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Stage.allCases, id: \.self) { cell in
                Octagon().fill(cell.step > stage.step ? Color.cellEmpty : outcome.isActive || outcome == .offer ? .brand : .cellOver)
                    .frame(width: 14, height: 14)
            }
        }
        .fixedSize()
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
        let style = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        let last = (try? style.parse(today)) ?? .now
        let start = calendar.date(byAdding: .day, value: -(calendar.component(.weekday, from: last) - 1 + (Self.weekCount - 1) * 7), to: last)!
        var month = 0
        weeks = (0..<Self.weekCount).map { week in
            let dates = (0..<7).map { calendar.date(byAdding: .day, value: week * 7 + $0, to: start)! }
            let new = calendar.component(.month, from: dates[0])
            defer { month = new }
            return Week(
                id: week, month: new != month && week < Self.weekCount - 2 ? calendar.shortMonthSymbols[new - 1] : nil,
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
        .font(.mono(10)).foregroundStyle(Color.muted)
        .accessibilityElement()
        .accessibilityLabel("Applications per day over the past year")
    }

    private func level(_ count: Int) -> Int { count == 0 ? 0 : Int((Double(count) / Double(most) * 4).rounded(.up)) }

    private func cell(_ level: Int) -> some View {
        RoundedRectangle(cornerRadius: 2).fill(level == 0 ? Color(light: 0xE6E6E6, dark: 0x2A2A2A) : .brand.opacity([0, 0.35, 0.57, 0.8, 1][level]))
            .aspectRatio(1, contentMode: .fit)
    }
}
