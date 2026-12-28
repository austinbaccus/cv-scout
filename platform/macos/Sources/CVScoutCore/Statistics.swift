import Foundation
import GRDB

extension Store {
    public func stats(in timeZone: TimeZone = .current) throws -> Stats { try database.read { try self.stats($0, in: timeZone) } }

    public func stats(_ db: Database, in timeZone: TimeZone) throws -> Stats {
        struct Applied: StoredRow { let stage: Stage, outcome: Outcome, appliedAt: Date }
        let applications = try Applied.fetchAll(db, sql: "SELECT stage, outcome, applied_at FROM applications")
        let jobs = try Stats.Jobs.fetchOne(
            db,
            sql: """
                SELECT count(*) FILTER (WHERE \(JobSQL.list(.accepted))) AS to_apply, count(*) FILTER (WHERE \(JobSQL.list(.new))) AS to_review,
                  count(*) FILTER (WHERE \(JobSQL.list(.held))) AS held,
                  count(*) FILTER (WHERE j.decided_by IS NOT 'filter' AND j.found_at > :week) AS found_this_week, count(*) AS read
                FROM jobs j LEFT JOIN applications a ON a.job_id = j.id
                """, arguments: moments)!
        let sources = try Stats.Sources.fetchOne(
            db,
            sql: """
                SELECT count(*) AS total, count(*) FILTER (WHERE enabled) AS enabled,
                  count(*) FILTER (WHERE enabled AND last_error IS NOT NULL) AS failing FROM sources
                """)!

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let style = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
        let today = calendar.startOfDay(for: now)
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: today)!
        var days: [String: Int] = [:]
        var thisWeek = 0
        for application in applications {
            days[application.appliedAt.formatted(style), default: 0] += 1
            let day = calendar.startOfDay(for: application.appliedAt)
            if day > weekAgo, day <= today { thisWeek += 1 }
        }
        return Stats(
            applications: applications.count, applicationsThisWeek: thisWeek, interviews: applications.count { $0.stage != .applied },
            outcomes: Dictionary(uniqueKeysWithValues: Outcome.allCases.map { outcome in (outcome, applications.count { $0.outcome == outcome }) }),
            reached: Dictionary(uniqueKeysWithValues: Stage.allCases.map { stage in (stage, applications.count { $0.stage.step >= stage.step }) }),
            perDay: days.sorted { $0.key < $1.key }.map { Stats.Day(date: $0.key, count: $0.value) }, today: now.formatted(style), jobs: jobs,
            sources: sources)
    }
}
