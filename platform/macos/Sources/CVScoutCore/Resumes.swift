import Foundation
import GRDB

public struct ResumeFile: Sendable, Equatable {
    /// Its place in the resumes folder.
    public let name: String
    public let size: Int
    public let modifiedAt: Date
}

extension Store {
    /// The jobs that are ready for a step, in the order to do them.
    public func jobsNeeding(_ step: AgentStep, limit: Int = 25) throws -> (total: Int, items: [ReadyJob]) {
        let ready =
            switch step {
            case .rate: "j.fit = 0 AND a.id IS NULL AND (j.status = 'accepted' OR (j.status = 'new' AND \(JobSQL.inTurn)))"
            case .resume: JobSQL.needsResume
            case .screen: "\(JobSQL.progress) = 'to_screen'"
            case .prepare: "\(JobSQL.progress) = 'resume_ready'"
            case .submit: "\(JobSQL.progress) = 'approved'"
            }
        let whole = "\(JobSQL.from) WHERE (\(ready)) AND j.closed_at IS NULL"
        return try database.read { db in
            let total = try Int.fetchOne(db, sql: "SELECT count(*) \(whole)", arguments: self.moments)!
            var items = try ReadyJob.fetchAll(
                db,
                sql: """
                    SELECT \(JobSQL.columns), r.problems AS resume_problems, r.feedback AS resume_feedback,
                      (SELECT count(*) FROM jobs o LEFT JOIN applications oa ON oa.job_id = o.id LEFT JOIN drafts od ON od.job_id = o.id
                        WHERE o.id <> j.id AND o.company_key = j.company_key AND (oa.applied_at > :month
                          OR (oa.id IS NULL AND od.job_id IS NOT NULL AND o.status = 'accepted' AND o.closed_at IS NULL)))
                        AS others_at_company
                    \(whole) ORDER BY \(JobSQL.workOrder) LIMIT :limit
                    """, arguments: self.moments &+ ["limit": max(1, min(limit, 100))])
            if step == .resume { for i in items.indices { items[i].screening = try self.lastRejection(db, job: items[i].job.id) } }
            return (total, items)
        }
    }

    /// A job that can still be worked on.
    @discardableResult
    func openJob(_ db: Database, _ id: Int64) throws -> Job {
        let job = try job(db, id)
        if job.applicationId != nil { throw Problem.invalid("The user already applied to this job") }
        if job.status == .rejected { throw Problem.invalid("This job was turned down. The user can press Interested to bring it back") }
        if job.closedAt != nil { throw Problem.invalid("This posting was taken down") }
        if job.progress == .sending || job.progress == .checkSent {
            throw Problem.invalid("This application is being sent, or may have been. Leave it alone")
        }
        return job
    }

    /// Keep what the agent wrote, as a JSON object, for the resume maker to check and lay out.
    @discardableResult
    public func saveResume(job jobID: Int64, content: String) throws -> Resume {
        guard (try? JSONSerialization.jsonObject(with: Data(content.utf8))) is [String: Any] else {
            throw Problem.invalid("A resume has to be a JSON object")
        }
        return try database.write { db in
            try self.openJob(db, jobID)
            if let old = try self.resume(db, forJob: jobID), old.state == .ready, try self.screening(db, ofResume: old.id)?.overruledAt != nil {
                throw Problem.invalid("The user chose to use this job's resume as it is. If they want another one, they can ask for changes in CV Scout")
            }
            // Feedback stays visible until a version is good enough to replace the one it was about.
            try db.execute(
                sql: """
                    INSERT INTO resumes (job_id, content, created_at, feedback) VALUES (:job, :content, :now,
                      (SELECT feedback FROM resumes WHERE job_id = :job AND state <> 'ready' ORDER BY id DESC LIMIT 1))
                    """, arguments: ["job": jobID, "content": content, "now": self.now.micros])
            let id = db.lastInsertedRowID
            // Work has started, so it isn't waiting for a decision any more. Nobody decided on it, so `decided_by` stays empty.
            try db.execute(sql: "UPDATE jobs SET status = 'accepted' WHERE id = ? AND status = 'new'", arguments: [jobID])
            try self.resumeChanged(db, job: jobID)
            return try self.resume(db, id)
        }
    }

    /// An approval covers one resume, so it ends when the resume changes.
    private func resumeChanged(_ db: Database, job jobID: Int64) throws {
        try db.execute(
            sql: """
                UPDATE drafts SET version = version + 1, updated_at = ?, approved_at = NULL,
                  state = CASE WHEN state = 'approved' THEN 'ready' ELSE state END
                 WHERE job_id = ? AND state IN ('needs_user', 'ready', 'approved')
                """, arguments: [now.micros, jobID])
    }

    private func resume(_ db: Database, _ id: Int64) throws -> Resume {
        guard let resume = try Resume.fetchOne(db, sql: "SELECT * FROM resumes WHERE id = ?", arguments: [id]) else {
            throw Problem.notFound("No such resume")
        }
        return resume
    }

    public func resume(_ id: Int64) throws -> Resume { try database.read { try self.resume($0, id) } }

    /// The newest version, whatever state it's in.
    public func resume(forJob jobID: Int64) throws -> Resume? {
        try database.read { db in
            _ = try self.job(db, jobID)
            return try self.resume(db, forJob: jobID)
        }
    }

    public func resume(_ db: Database, forJob jobID: Int64) throws -> Resume? {
        try Resume.fetchOne(db, sql: "SELECT * FROM resumes WHERE job_id = ? ORDER BY id DESC LIMIT 1", arguments: [jobID])
    }

    /// What agents wrote that has no PDF yet. Only the newest version of each job's resume is worth making.
    public func resumesToMake() throws -> Handout<Resume> {
        Handout(
            dataID: dataID,
            items: try database.read { db in
                try Resume.fetchAll(
                    db,
                    sql: """
                        SELECT * FROM resumes r WHERE state = 'waiting'
                           AND NOT EXISTS (SELECT 1 FROM resumes n WHERE n.job_id = r.job_id AND n.id > r.id) ORDER BY id
                        """)
            })
    }

    /// The resume maker's answer.
    public enum MadeResume: Sendable {
        /// The file, and how much of the page is used, in percent.
        case pdf(Data, pageFill: Int?)
        /// What has to change first.
        case problems([String])
    }

    @discardableResult
    public func finishResume(_ id: Int64, _ made: MadeResume, from data: DataID? = nil) throws -> Resume {
        try database.write { db in
            try self.check(data)
            let resume = try self.resume(db, id)
            guard resume.state == .waiting else { throw Problem.invalid("This resume isn't waiting to be made") }
            var file: String?
            var problems: [String] = []
            var fill: Int?
            switch made {
            case .problems(let found):
                guard !found.isEmpty else { throw Problem.invalid("Give either a PDF or the problems") }
                problems = found
            case .pdf(let pdf, let pageFill):
                guard pdf.starts(with: Data("%PDF".utf8)) else { throw Problem.invalid("That isn't a PDF") }
                fill = pageFill
                let name = try self.resumeFileName(db, for: resume)
                let place = self.folders.resumes.appending(path: name)
                do {
                    try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try pdf.write(to: place, options: .atomic)
                    file = name
                } catch {
                    problems = [
                        "CV Scout can't write to the resumes folder (\(error.localizedDescription)). The user has to fix this, not the resume"
                    ]
                }
            }
            try db.execute(
                sql: "UPDATE resumes SET state = ?, problems = ?, file = ?, page_fill = ? WHERE id = ?",
                arguments: [file == nil ? "failed" : "ready", try Self.json(problems), file, fill, id])
            try self.resumeChanged(db, job: resume.jobId)
            return try self.resume(db, id)
        }
    }

    /// The employer sees this name. It names the company too, so that nobody uploads another job's resume by mistake.
    private func resumeFileName(_ db: Database, for resume: Resume) throws -> String {
        let job = try job(db, resume.jobId)
        let company = Self.dashed(job.company, limit: 40).orNil ?? "Job"
        let slug = Self.dashed("\(job.company) \(job.title)".lowercased(), limit: 60).orNil ?? "job"
        let person = Self.dashed(Self.withoutAccents(try personName(db)), limit: 60)
        let name = person.isEmpty ? "Resume-\(company).pdf" : "\(person)-Resume-\(company).pdf"
        return "\(now.formatted(.iso8601.year().month().day()))-\(slug)-\(resume.id)/\(name)"
    }

    private static func withoutAccents(_ text: String) -> String {
        String(String.UnicodeScalarView(text.decomposedStringWithCompatibilityMapping.unicodeScalars.filter(\.isASCII)))
    }

    private static func dashed(_ text: String, limit: Int) -> String {
        let ends = CharacterSet(charactersIn: "-")
        let words = text.unicodeScalars.split { !($0.isASCIILetter || $0.isASCIIDigit) }.map(String.init)
        return String(words.joined(separator: "-").prefix(limit)).trimmingCharacters(in: ends)
    }

    /// The user wants a different resume. An agent makes it on its next run.
    @discardableResult
    public func sendBackResume(job jobID: Int64, feedback: String) throws -> Resume {
        try database.write { db in
            try self.openJob(db, jobID)
            guard let feedback = feedback.orNil else { throw Problem.invalid("Say what should change") }
            guard let resume = try self.resume(db, forJob: jobID), resume.state != .waiting else {
                throw Problem.invalid("There is no finished resume to send back")
            }
            try db.execute(sql: "UPDATE resumes SET state = 'sent_back', feedback = ? WHERE id = ?", arguments: [feedback, resume.id])
            try self.resumeChanged(db, job: jobID)
            return try self.resume(db, resume.id)
        }
    }

    // MARK: - Drawing finished resumes again

    /// The finished resumes of jobs that the user can still apply to.
    public func finishedResumes() throws -> Handout<Resume> {
        Handout(dataID: dataID, items: try database.read {
            try Resume.fetchAll($0, sql: "SELECT r.* \(Self.canStillBeSent) ORDER BY r.id", arguments: self.moments)
        })
    }

    private static let canStillBeSent = """
        \(JobSQL.from) WHERE r.state = 'ready' AND a.id IS NULL AND j.closed_at IS NULL AND j.status <> 'rejected'
          AND \(JobSQL.progress) NOT IN ('sending', 'check_sent')
        """

    /// Puts a better drawing of the same resume in place of its file. The words are the same, so what was said about it still counts.
    public func redrawResume(_ id: Int64, _ pdf: Data, from data: DataID) throws {
        try database.write { db in
            try self.check(data)
            let resume = try Resume.fetchOne(db, sql: "SELECT r.* \(Self.canStillBeSent) AND r.id = :id", arguments: self.moments &+ ["id": id])
            guard let file = resume?.file else { throw Problem.invalid("This resume can't be changed any more") }
            try pdf.write(to: self.resumeFile(file), options: .atomic)
        }
    }

    // MARK: - Files

    public func resumeFiles() -> [ResumeFile] {
        let root = folders.resumes
        guard let paths = FileManager.default.enumerator(atPath: root.path) else { return [] }
        return paths.compactMap { $0 as? String }.sorted().compactMap { path in
            let name = (path as NSString).lastPathComponent
            guard !name.hasPrefix("."), name != "README.md",
                let facts = try? FileManager.default.attributesOfItem(atPath: root.appending(path: path).path),
                facts[.type] as? FileAttributeType == .typeRegular
            else { return nil }
            return ResumeFile(name: path, size: (facts[.size] as? NSNumber)?.intValue ?? 0, modifiedAt: facts[.modificationDate] as? Date ?? now)
        }
    }

    /// Where a resume is. The name can't lead out of the folder.
    public func resumeFile(_ name: String) throws -> URL {
        let root = folders.resumes.resolvingSymlinksInPath().standardizedFileURL
        let file = root.appending(path: name).resolvingSymlinksInPath().standardizedFileURL
        var isFolder: ObjCBool = false
        guard file.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue
        else { throw Problem.notFound("No resume called \(name)") }
        return file
    }
}
