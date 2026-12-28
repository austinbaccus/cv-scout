import Foundation
import GRDB

extension Store {
    private static let applicationSQL = """
        SELECT a.*, j.company, j.title, j.location, j.workplace, j.pay_min, j.pay_max, j.url, j.apply_url, j.closed_at, j.fit,
          s.name AS source_name
        FROM applications a JOIN jobs j ON j.id = a.job_id LEFT JOIN sources s ON s.id = j.source_id
        """

    public func applications(_ list: ApplicationList = .active) throws -> [Application] {
        try database.read { try self.applications($0, list) }
    }

    /// For agents. Every word has to be in the company, the title or the notes.
    public func searchApplications(_ query: String, in list: ApplicationList = .active) throws -> [Application] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return try applications(list).filter { application in
            let text = "\(application.company) \(application.title) \(application.notes)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    public func applications(_ db: Database, _ list: ApplicationList) throws -> [Application] {
        let filter =
            switch list {
            case .active: "a.outcome IN ('no_response', 'interviewing')"
            case .decided: "a.outcome NOT IN ('no_response', 'interviewing')"
            case .all: "1"
            }
        return try applications(db, sql: "WHERE \(filter) ORDER BY a.applied_at DESC, a.id DESC")
    }

    public func application(_ id: Int64) throws -> Application { try database.read { try self.application($0, id) } }

    func application(_ db: Database, _ id: Int64) throws -> Application {
        guard let application = try applications(db, sql: "WHERE a.id = ?", [id]).first else { throw Problem.notFound("No such application") }
        return application
    }

    private func applications(_ db: Database, sql: String, _ arguments: StatementArguments = []) throws -> [Application] {
        var found = try Application.fetchAll(db, sql: "\(Self.applicationSQL) \(sql)", arguments: arguments)
        let events = Dictionary(
            grouping: try ApplicationEvent.fetchAll(
                db,
                sql: """
                    SELECT application_id, stage, outcome, at FROM application_events
                     WHERE application_id IN (SELECT value FROM json_each(?)) ORDER BY at, id
                    """, arguments: [try Self.json(found.map(\.id))]), by: \.applicationId)
        for i in found.indices { found[i].events = events[found[i].id] ?? [] }
        return found
    }

    /// Record that the user applied to a job. This never sends anything.
    @discardableResult
    public func addApplication(job jobID: Int64, resume: String? = nil, notes: String = "", appliedAt: Date? = nil) throws -> Application {
        try database.write { try self.addApplication($0, job: jobID, resume: resume, notes: notes, appliedAt: appliedAt) }
    }

    func addApplication(_ db: Database, job jobID: Int64, resume: String? = nil, notes: String, appliedAt: Date? = nil) throws -> Application {
        _ = try job(db, jobID)
        let resume = try checkedResume(resume) ?? currentResume(db, jobID)
        let at = (appliedAt ?? now).micros
        try db.execute(
            sql: """
                INSERT INTO applications (job_id, resume, notes, applied_at, updated_at) VALUES (?, ?, ?, ?, ?) ON CONFLICT (job_id) DO NOTHING
                """, arguments: [jobID, resume, notes, at, now.micros])
        guard db.changesCount > 0 else { throw Problem.invalid("There is already an application for this job") }
        let id = db.lastInsertedRowID
        try addEvent(db, id, .applied, .noResponse, at: at)
        try db.execute(
            sql: "UPDATE jobs SET status = 'accepted', decided_by = 'user' WHERE id = ? AND status <> 'accepted'", arguments: [jobID])
        return try application(db, id)
    }

    private func addEvent(_ db: Database, _ id: Int64, _ stage: Stage, _ outcome: Outcome, at: Int64) throws {
        try db.execute(
            sql: "INSERT INTO application_events (application_id, stage, outcome, at) VALUES (?, ?, ?, ?)",
            arguments: [id, stage.rawValue, outcome.rawValue, at])
    }

    private func checkedResume(_ name: String?) throws -> String? {
        guard let name, !name.isEmpty else { return nil }
        _ = try resumeFile(name)
        return name
    }

    /// The resume made for this job, if there is one.
    private func currentResume(_ db: Database, _ jobID: Int64) throws -> String? {
        guard let resume = try resume(db, forJob: jobID), resume.state == .ready, let file = resume.file, (try? resumeFile(file)) != nil
        else { return nil }
        return file
    }

    /// Combine a change with the current state, keeping stage and outcome consistent with each other.
    static func nextState(_ stage: Stage, _ outcome: Outcome, stage newStage: Stage?, outcome newOutcome: Outcome?) throws -> (Stage, Outcome) {
        let stage = newStage ?? stage
        let interviewed = stage != .applied
        guard let newOutcome else {
            // Reaching an interview means they answered. Undoing that brings back the waiting state.
            if newStage != nil, interviewed, [.noResponse, .noInterview].contains(outcome) { return (stage, .interviewing) }
            if newStage != nil, !interviewed, [.interviewing, .noOffer].contains(outcome) { return (stage, .noResponse) }
            return (stage, outcome)
        }
        if interviewed, newOutcome == .noInterview { throw Problem.invalid("This one got an interview, so record it as no offer instead") }
        if !interviewed, [.interviewing, .noOffer].contains(newOutcome) { throw Problem.invalid("Set how far the interviews got first") }
        return (stage, newOutcome)
    }

    @discardableResult
    public func changeApplication(
        _ id: Int64, stage: Stage? = nil, outcome: Outcome? = nil, notes: String? = nil, resume: String? = nil, appliedAt: Date? = nil
    ) throws -> Application {
        try database.write { db in
            let resume = try self.checkedResume(resume)
            let current = try self.application(db, id)
            let (newStage, newOutcome) = try Self.nextState(current.stage, current.outcome, stage: stage, outcome: outcome)
            try db.execute(
                sql: """
                    UPDATE applications SET stage = ?, outcome = ?, notes = coalesce(?, notes), resume = coalesce(?, resume),
                      applied_at = coalesce(?, applied_at), updated_at = ? WHERE id = ?
                    """,
                arguments: [newStage.rawValue, newOutcome.rawValue, notes, resume, appliedAt?.micros, self.now.micros, id])
            if (newStage, newOutcome) != (current.stage, current.outcome) {
                try self.addEvent(db, id, newStage, newOutcome, at: self.now.micros)
            }
            return try self.application(db, id)
        }
    }

    /// Undo a mistaken "I applied". The job goes back to the queue.
    public func removeApplication(_ id: Int64) throws {
        try database.write { db in
            let application = try self.application(db, id)
            try db.execute(sql: "DELETE FROM applications WHERE id = ?", arguments: [id])
            // Whatever was approved before, sending it now needs a new approval.
            try db.execute(
                sql: """
                    UPDATE drafts SET state = 'ready', version = version + 1, approved_at = NULL
                     WHERE job_id = ? AND state IN ('approved', 'sending', 'unknown', 'sent') AND blocker IS NULL
                       AND json_array_length(missing) = 0
                    """, arguments: [application.jobId])
        }
    }
}
