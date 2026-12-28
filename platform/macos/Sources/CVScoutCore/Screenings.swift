import Foundation
import GRDB

/// Screening: an agent takes the place of the employer's software and decides whether a resume gets an interview.
///
/// Only a resume that passes goes on to an application, unless the user overrules it. A verdict is about one version of a resume.
extension Store {
    /// How often a resume is written again because it didn't pass. After that, the user decides.
    public static let rewrites = 2

    /// A job whose finished resume hasn't been screened, with that resume.
    public func resumeToScreen(job jobID: Int64) throws -> (job: Job, resume: Resume) {
        try database.read { try self.resumeToScreen($0, job: jobID) }
    }

    private func resumeToScreen(_ db: Database, job jobID: Int64) throws -> (job: Job, resume: Resume) {
        let job = try openJob(db, jobID)
        guard job.progress == .toScreen, let resume = try resume(db, forJob: jobID) else {
            throw Problem.invalid("This job has no resume that waits to be screened")
        }
        return (job, resume)
    }

    /// Keep what the screener said about the version it read.
    @discardableResult
    public func saveScreening(
        job jobID: Int64, resume resumeID: Int64, _ verdict: Verdict, reasons: [String], changes: [String] = [], requirements: [Requirement] = []
    ) throws -> Screening {
        let reasons = reasons.compactMap(\.orNil), changes = changes.compactMap(\.orNil)
        if reasons.isEmpty { throw Problem.invalid("Give the reasons for the verdict") }
        if verdict == .improve, changes.isEmpty { throw Problem.invalid("Say in changes what would make this resume pass") }
        if verdict == .unqualified, !requirements.contains(where: { $0.required && $0.shown == .no }) {
            throw Problem.invalid("\"unqualified\" needs a requirement that is required and that the resume doesn't show")
        }
        if let item = requirements.first(where: { $0.shown != .no && $0.line?.orNil == nil }) {
            throw Problem.invalid("Quote the line of the resume that shows \"\(item.requirement)\"")
        }
        return try database.write { db in
            guard try self.resumeToScreen(db, job: jobID).resume.id == resumeID else {
                throw Problem.invalid("The resume has changed. Read it again and screen the new one")
            }
            try db.execute(
                sql: """
                    INSERT INTO resume_screenings (resume_id, verdict, reasons, changes, requirements, created_at) VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    resumeID, verdict.rawValue, try Self.json(reasons), try Self.json(changes), try Self.json(requirements), self.now.micros,
                ])
            return try self.screening(db, ofResume: resumeID)!
        }
    }

    /// The user wants to use a resume that didn't pass, as they saw it.
    public func overruleScreening(job jobID: Int64, resume resumeID: Int64) throws {
        try database.write { db in
            let progress = try self.openJob(db, jobID).progress
            guard progress == .needsRewrite || progress == .decideResume, try self.resume(db, forJob: jobID)?.id == resumeID else {
                throw Problem.invalid("The resume has changed. Look at it again first")
            }
            try db.execute(sql: "UPDATE resume_screenings SET overruled_at = ? WHERE resume_id = ?", arguments: [self.now.micros, resumeID])
        }
    }

    public func screening(_ db: Database, ofResume id: Int64) throws -> Screening? {
        try Screening.fetchOne(db, sql: "SELECT * FROM resume_screenings WHERE resume_id = ?", arguments: [id])
    }

    /// Why the last resume that was screened didn't pass, also when a newer one failed its checks since.
    func lastRejection(_ db: Database, job jobID: Int64) throws -> Screening? {
        let last = try Screening.fetchOne(
            db, sql: "SELECT c.* FROM resume_screenings c JOIN resumes r ON r.id = c.resume_id WHERE r.job_id = ? ORDER BY r.id DESC LIMIT 1",
            arguments: [jobID])
        return last?.verdict == .interview || last?.overruledAt != nil ? nil : last
    }
}
