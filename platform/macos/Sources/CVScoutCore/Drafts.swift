import Foundation
import GRDB

/// Applications before they're sent. Agents prepare and send them. Only the user approves them, in the app's window.
extension Store {
    private static let draftSQL = """
        SELECT d.*, j.company, j.title, j.location, j.workplace, j.pay_min, j.pay_max, j.url, j.closed_at, j.fit, r.file AS resume,
          \(JobSQL.progress) AS progress, \(JobSQL.attention) AS attention
        \(JobSQL.from.replacing("LEFT JOIN drafts", with: "JOIN drafts"))
        """

    /// Every application that's written but not sent. One that may have been sent stays until the user has checked.
    public func drafts() throws -> [Draft] { try database.read(drafts) }

    public func drafts(_ db: Database) throws -> [Draft] {
        try Draft.fetchAll(
            db,
            sql: """
                \(Self.draftSQL)
                WHERE a.id IS NULL AND ((j.status = 'accepted' AND j.closed_at IS NULL) OR d.state IN ('sending', 'unknown'))
                ORDER BY \(JobSQL.bestFirst)
                """, arguments: moments)
    }

    public func draft(forJob id: Int64) throws -> Draft { try database.read { try self.draft($0, id) } }

    func draft(_ db: Database, _ id: Int64) throws -> Draft {
        guard let draft = try Draft.fetchOne(db, sql: "\(Self.draftSQL) WHERE j.id = :id", arguments: moments &+ ["id": id]) else {
            throw Problem.notFound("No application has been prepared for this job")
        }
        return draft
    }

    private static func same(_ question: String) -> String { joinWords(question.lowercased(), keeping: \.isWord) }

    /// Put new answers over the old ones. What the user wrote is never replaced or asked again.
    private static func combine(_ old: [FormAnswer], _ answers: [FormAnswer], _ missing: [MissingAnswer]) -> ([FormAnswer], [MissingAnswer]) {
        var kept: [(question: String, answer: FormAnswer)] = []
        for answer in old where answer.source == .user {
            let question = same(answer.question)
            if let i = kept.firstIndex(where: { $0.question == question }) {
                kept[i].answer = answer
            } else {
                kept.append((question, answer))
            }
        }
        var merged = answers.map { answer in
            kept.firstIndex { $0.question == same(answer.question) }.map { kept.remove(at: $0).answer } ?? answer
        }
        merged += kept.map(\.answer)
        let answered = Set(merged.filter { $0.source == .user }.map { same($0.question) })
        return (merged, missing.filter { !answered.contains(same($0.question)) })
    }

    /// Keep a prepared application. With nothing missing and no blocker, it waits for the user's approval.
    ///
    /// - Parameter blockerKind: Without it, the text of the blocker decides.
    @discardableResult
    public func saveDraft(
        job jobID: Int64, formURL: String, answers: [FormAnswer], missing: [MissingAnswer] = [], blocker: String? = nil,
        blockerKind: Attention? = nil, note: String? = nil
    ) async throws -> Draft {
        @Sendable func checkReady(_ db: Database) throws {
            switch try self.openJob(db, jobID).progress {
            case .needsResume, .makingResume, .resumeProblem: throw Problem.invalid("Make this job's resume first")
            case .toScreen: throw Problem.invalid("This job's resume has to be screened first")
            case .needsRewrite, .decideResume: throw Problem.invalid("This job's resume didn't pass the screening")
            default: break
            }
        }
        try await database.read(checkReady)
        let formURL = try WebAddress.clean(formURL)
        let blocker = blocker?.orNil
        if blockerKind != nil, blocker == nil { throw Problem.invalid("Say in blocker what is in the way") }
        if answers.isEmpty, missing.isEmpty, blocker == nil {
            throw Problem.invalid("Give the form's answers, or say what is missing or in the way")
        }
        let hidden = await links.hiddenRepositories(in: answers.map(\.answer).joined(separator: "\n"))
        if !hidden.isEmpty {
            throw Problem.invalid(
                "An employer can't open \(hidden.joined(separator: ", ")): private, gone, or GitHub couldn't be asked. Mention the project"
                    + " by name if it helps, without its link")
        }
        return try await database.write { db in
            // Again, because asking GitHub takes time.
            try checkReady(db)
            let old = try? self.draft(db, jobID)
            let (answers, missing) = Self.combine(old?.answers ?? [], answers, missing)
            try db.execute(
                sql: """
                    INSERT INTO drafts (job_id, form_url, answers, missing, blocker, blocker_kind, note, state, updated_at)
                      VALUES (:job, :url, :answers, :missing, :blocker, :kind, :note, :state, :now)
                      ON CONFLICT (job_id) DO UPDATE SET form_url = excluded.form_url, answers = excluded.answers,
                      missing = excluded.missing, blocker = excluded.blocker, blocker_kind = excluded.blocker_kind,
                      note = excluded.note, state = excluded.state, version = version + 1, approved_at = NULL, started_at = NULL, updated_at = excluded.updated_at
                    """,
                arguments: [
                    "job": jobID, "url": formURL, "answers": try Self.json(answers), "missing": try Self.json(missing), "blocker": blocker,
                    "kind": blockerKind?.rawValue, "note": note?.orNil, "state": missing.isEmpty && blocker == nil ? "ready" : "needs_user", "now": self.now.micros,
                ])
            try db.execute(sql: Schema.sortBlockers)
            return try self.draft(db, jobID)
        }
    }

    /// A draft that the user is changing, if it's still what they were shown.
    private func shown(_ db: Database, _ jobID: Int64, version: Int, in states: [DraftState]) throws -> Draft {
        let draft = try draft(db, jobID)
        if draft.version != version || !states.contains(draft.state) {
            throw Problem.invalid("The application to \(draft.company) has changed. Look at it again first")
        }
        return draft
    }

    /// The user answers questions, or corrects answers. Optional questions they leave empty are skipped.
    @discardableResult
    public func answerDraft(job jobID: Int64, version: Int, answers given: [String: String]) throws -> Draft {
        let given = Dictionary(given.map { (Self.same($0), $1.trimmed) }) { _, last in last }
        return try database.write { db in
            try self.openJob(db, jobID)
            let draft = try self.shown(db, jobID, version: version, in: [.needsUser, .ready, .approved])
            var new: [FormAnswer] = []
            var answers = draft.answers.map { item in
                guard let text = given[Self.same(item.question)], !text.isEmpty, text != item.answer else { return item }
                new.append(FormAnswer(question: item.question, answer: text, source: .user))
                return new.last!
            }
            var missing: [MissingAnswer] = []
            for item in draft.missing {
                let text = given[Self.same(item.question)]
                if let text, !text.isEmpty {
                    new.append(FormAnswer(question: item.question, answer: text, source: .user))
                    answers.append(new.last!)
                } else if item.required || text == nil {
                    missing.append(item)
                }
            }
            for item in new {
                try db.execute(
                    sql: "INSERT INTO saved_answers (job_id, question, answer, at) VALUES (?, ?, ?, ?)",
                    arguments: [jobID, item.question, item.answer, self.now.micros])
            }
            try db.execute(
                sql: """
                    UPDATE drafts SET answers = ?, missing = ?, state = ?, version = version + 1, approved_at = NULL, updated_at = ?
                     WHERE job_id = ?
                    """,
                arguments: [
                    try Self.json(answers), try Self.json(missing), missing.isEmpty && draft.blocker == nil ? "ready" : "needs_user",
                    self.now.micros, jobID,
                ])
            return try self.draft(db, jobID)
        }
    }

    // MARK: - Approving

    /// One application, as the user saw it.
    public struct Shown: Sendable, Hashable {
        public let job: Int64
        public let version: Int

        public init(job: Int64, version: Int) { (self.job, self.version) = (job, version) }
        public init(_ draft: Draft) { self.init(job: draft.jobId, version: draft.version) }
    }

    /// The user approves a batch. All of it, or none.
    public func approve(_ batch: [Shown]) throws {
        try database.write { db in
            for item in batch {
                let draft = try self.shown(db, item.job, version: item.version, in: [.ready])
                if draft.progress != .toApprove || draft.closedAt != nil {
                    throw Problem.invalid("The application to \(draft.company) can't be sent any more. Look at it again first")
                }
                try db.execute(
                    sql: "UPDATE drafts SET state = 'approved', approved_at = ? WHERE job_id = ?", arguments: [self.now.micros, item.job])
            }
        }
    }

    @discardableResult
    public func takeBackApproval(job jobID: Int64) throws -> Draft {
        try database.write { db in
            try db.execute(
                sql: "UPDATE drafts SET state = 'ready', approved_at = NULL, version = version + 1 WHERE job_id = ? AND state = 'approved'",
                arguments: [jobID])
            if db.changesCount == 0 { throw Problem.invalid("Too late: this application isn't waiting to be sent any more") }
            return try self.draft(db, jobID)
        }
    }

    /// Forget a prepared application, so an agent prepares it again.
    public func discardDraft(job jobID: Int64) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM drafts WHERE job_id = ? AND state IN ('needs_user', 'ready', 'approved')", arguments: [jobID])
            if db.changesCount == 0 { throw Problem.invalid("There is no unsent application to prepare again") }
        }
    }

    // MARK: - Sending

    /// Hand out an approved application to be sent, once. This is the only way to get one.
    public func startSubmission(job jobID: Int64) throws -> Draft {
        try database.write { db in
            guard try self.openJob(db, jobID).progress == .approved else {
                throw Problem.invalid("The user hasn't approved this application. Don't send it")
            }
            try db.execute(
                sql: "UPDATE drafts SET state = 'sending', started_at = ?, note = NULL WHERE job_id = ?", arguments: [self.now.micros, jobID])
            return try self.draft(db, jobID)
        }
    }

    /// What came of sending it. Only `.sent` makes it an application, and `.unknown` is never tried again by itself.
    ///
    /// - Parameter blockerKind: Without it, the note decides if it was blocked.
    @discardableResult
    public func finishSubmission(
        job jobID: Int64, _ result: SubmissionResult, note: String, missing: [MissingAnswer] = [], blocked: Bool = false,
        blockerKind: Attention? = nil
    ) throws -> Draft {
        let blocked = blocked || blockerKind != nil
        guard let note = note.orNil else { throw Problem.invalid("Say what the site showed") }
        if result != .notSent, !missing.isEmpty || blocked {
            throw Problem.invalid("Only an application that wasn't sent can have missing answers or a blocker")
        }
        return try database.write { db in
            let draft = try self.draft(db, jobID)
            guard draft.state == .sending else {
                throw Problem.invalid("This application isn't being sent. Call start_submission first")
            }
            // The user may have pressed "I applied" in the meantime. Then it's already recorded.
            if result == .sent, try self.job(db, jobID).applicationId == nil {
                _ = try self.addApplication(db, job: jobID, notes: "Sent by an agent. \(note)")
            }
            let (answers, missing) = Self.combine(draft.answers, draft.answers, missing)
            let state: DraftState =
                switch result {
                case .sent: .sent
                case .unknown: .unknown
                case .notSent: missing.isEmpty && !blocked ? .ready : .needsUser
                }
            try db.execute(
                sql: """
                    UPDATE drafts SET state = ?, note = ?, answers = ?, missing = ?, blocker = ?, blocker_kind = ?,
                      version = version + 1, updated_at = ?
                     WHERE job_id = ?
                    """,
                arguments: [
                    state.rawValue, note, try Self.json(answers), try Self.json(missing), blocked ? note : nil,
                    blockerKind?.rawValue, self.now.micros, jobID,
                ])
            try db.execute(sql: Schema.sortBlockers)
            return try self.draft(db, jobID)
        }
    }

    /// The user checked whether an application of unknown fate was sent.
    public func settleSubmission(job jobID: Int64, sent: Bool) throws {
        try database.write { db in
            let draft = try self.draft(db, jobID)
            guard draft.progress == .checkSent else { throw Problem.invalid("There is nothing to check for this application") }
            if sent { _ = try self.addApplication(db, job: jobID, notes: draft.note ?? "") }
            try db.execute(
                sql: "UPDATE drafts SET state = ?, version = version + 1, updated_at = ? WHERE job_id = ?",
                arguments: [sent ? "sent" : "ready", self.now.micros, jobID])
        }
    }

    // MARK: - Saved answers

    /// What the user answered on earlier forms, newest first.
    public func savedAnswers(limit: Int? = 500) throws -> [SavedAnswer] { try database.read { try self.savedAnswers($0, limit: limit) } }

    func savedAnswers(_ db: Database, limit: Int?) throws -> [SavedAnswer] {
        try SavedAnswer.fetchAll(
            db,
            sql: """
                SELECT s.question, s.answer, coalesce(j.company, s.company) AS company, s.at
                FROM saved_answers s LEFT JOIN jobs j ON j.id = s.job_id ORDER BY s.at DESC, s.id DESC LIMIT ?
                """, arguments: [limit ?? -1])
    }

    /// Add answers from an exported profile, given newest first. Those that are here already are skipped.
    func addSavedAnswers(_ db: Database, _ answers: [SavedAnswer]) throws {
        for answer in answers.reversed() {
            try db.execute(
                sql: """
                    INSERT INTO saved_answers (question, answer, company, at) SELECT :question, :answer, :company, :at
                     WHERE NOT EXISTS (SELECT 1 FROM saved_answers s LEFT JOIN jobs j ON j.id = s.job_id
                       WHERE s.question = :question AND s.answer = :answer AND coalesce(j.company, s.company) IS :company)
                    """,
                arguments: ["question": answer.question, "answer": answer.answer, "company": answer.company, "at": answer.at.micros])
        }
    }
}
