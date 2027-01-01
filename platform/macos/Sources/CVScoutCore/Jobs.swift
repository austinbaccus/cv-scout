import Foundation
import GRDB

/// Pieces of SQL that several queries about jobs share. All of them need `:now`, `:week`, `:month` and `:lost`: see `Store.moments`.
enum JobSQL {
    /// A run that stopped halfway can't say whether it sent the application, so after 30 minutes the user has to check.
    static let progress = """
        CASE
          WHEN a.id IS NOT NULL THEN 'applied'
          WHEN d.state = 'unknown' OR (d.state = 'sending' AND d.started_at < :lost) THEN 'check_sent'
          WHEN d.state = 'sending' THEN 'sending'
          WHEN j.status = 'rejected' THEN NULL
          WHEN r.state = 'waiting' THEN 'making_resume'
          WHEN r.state = 'failed' THEN 'resume_problem'
          WHEN r.state IS NOT 'ready' THEN 'needs_resume'
          WHEN d.state = 'approved' THEN 'approved'
          WHEN d.state = 'ready' THEN 'to_approve'
          WHEN d.state = 'needs_user' THEN 'needs_you'
          WHEN c.id IS NULL THEN 'to_screen'
          WHEN c.verdict = 'interview' OR c.overruled_at IS NOT NULL THEN 'resume_ready'
          WHEN c.verdict = 'improve' AND \(timesToImprove) <= \(Store.rewrites) THEN 'needs_rewrite'
          ELSE 'decide_resume' END
        """

    /// What the user has to do. Answering the questions isn't enough while there is a blocker, so that goes first.
    static let attention = """
        CASE \(progress) WHEN 'check_sent' THEN 'check_sent'
          WHEN 'needs_you' THEN CASE WHEN d.blocker IS NULL THEN 'questions' ELSE coalesce(d.blocker_kind, 'other') END END
        """

    private static let timesToImprove = """
        (SELECT count(*) FROM resume_screenings oc JOIN resumes o ON o.id = oc.resume_id WHERE o.job_id = j.id AND oc.verdict = 'improve')
        """

    /// The highest fit that still counts as bad: see docs/job-fit.md.
    static let badFit = 2

    /// The stage that a job is in. Until it has a resume, the job stays where its fit puts it.
    static let stage = """
        CASE
          WHEN a.outcome IN ('offer', 'no_offer', 'no_interview', 'withdrawn') THEN a.outcome
          WHEN a.outcome = 'interviewing' OR a.stage <> 'applied' THEN 'interview'
          WHEN a.id IS NOT NULL THEN 'applied'
          WHEN j.status = 'rejected' THEN 'not_interested'
          WHEN \(progress) = 'check_sent' THEN 'needs_attention'
          WHEN j.closed_at IS NOT NULL THEN 'not_interested'
          WHEN \(progress) = 'needs_you' THEN 'needs_attention'
          WHEN \(progress) = 'to_approve' THEN 'to_approve'
          WHEN \(progress) IN ('approved', 'sending') THEN 'approved'
          WHEN \(progress) = 'resume_ready' THEN 'screened'
          WHEN \(progress) IN ('making_resume', 'to_screen') THEN 'resume_made'
          WHEN \(progress) IN ('resume_problem', 'needs_rewrite', 'decide_resume') OR (j.status = 'accepted' AND r.state = 'sent_back')
            THEN 'resume_needs_work'
          WHEN j.fit = 0 THEN 'found'
          WHEN j.fit <= \(badFit) THEN 'bad_fit'
          ELSE 'rated' END
        """

    static let columns = """
        j.id, j.source_id, s.name AS source_name, j.url, j.apply_url, j.company, j.title, j.location, j.workplace,
        j.pay_min, j.pay_max, j.preferred, j.status, j.decided_by, j.rank, j.reason, j.posted_at, j.found_at, j.closed_at,
        j.fit, j.fit_reason, j.fit_by, a.id AS application_id, a.resume AS sent_resume, \(progress) AS progress,
        \(attention) AS attention
        """

    static let from = """
         FROM jobs j LEFT JOIN sources s ON s.id = j.source_id LEFT JOIN applications a ON a.job_id = j.id
         LEFT JOIN drafts d ON d.job_id = j.id
         LEFT JOIN resumes r ON r.id = (SELECT max(id) FROM resumes WHERE job_id = j.id)
         LEFT JOIN resume_screenings c ON c.resume_id = r.id
        """

    /// The finder's score, and a bonus for a place the user prefers and for being new.
    private static let score = """
        (j.score + CASE WHEN j.preferred THEN 2 ELSE 0 END
          + CASE WHEN j.posted_at > :week THEN 2 WHEN j.posted_at > :month THEN 1 ELSE 0 END)
        """
    static let bestFirst = "j.rank NULLS LAST, \(score) DESC, j.posted_at DESC NULLS LAST, j.id DESC"

    /// Employers cap how many applications they take from one person, and a few post hundreds of jobs. So only this many jobs of a
    /// company are in play at a time. The rest are held, and move up by themselves when one is rejected or a month has passed.
    static let perCompany = 12
    private static let toReview = "j.status = 'new' AND j.closed_at IS NULL AND a.id IS NULL"
    static let inTurn = """
        j.id IN (
          SELECT t.id FROM (
            SELECT j.id, j.company_key, row_number() OVER (PARTITION BY j.company_key ORDER BY \(bestFirst)) AS place
              FROM jobs j LEFT JOIN applications a ON a.job_id = j.id WHERE \(toReview)
          ) t LEFT JOIN (
            SELECT o.company_key, count(*) AS n FROM jobs o LEFT JOIN applications oa ON oa.job_id = o.id
             WHERE oa.applied_at > :month OR (oa.id IS NULL AND o.status = 'accepted' AND o.closed_at IS NULL)
             GROUP BY 1
          ) busy ON busy.company_key = t.company_key WHERE t.place + coalesce(busy.n, 0) <= \(perCompany))
        """

    /// The jobs that agents write resumes for by themselves: what was started, what the user picked, and what isn't a bad fit. A company's
    /// jobs that nobody has rated wait for their turn, or one that posts hundreds would get hundreds of resumes.
    static let needsResume = """
        \(progress) IN ('resume_problem', 'needs_rewrite') OR (\(progress) = 'needs_resume' AND (r.id IS NOT NULL OR \(userPicked)
          OR j.fit > \(badFit) OR (j.fit = 0 AND (j.status = 'accepted' OR \(inTurn)))))
        """
    private static let userPicked = "(j.status = 'accepted' AND j.decided_by IS 'user')"

    /// The order that agents work in: what was started, what the user picked, and then the best fit. Jobs without a rating come last.
    static let workOrder = "r.id IS NULL, \(userPicked) DESC, j.fit DESC, j.status = 'accepted' DESC, \(bestFirst)"

    static func list(_ list: JobList) -> String {
        switch list {
        case .new: "\(toReview) AND \(inTurn)"
        case .held: "\(toReview) AND NOT \(inTurn)"
        case .accepted: "j.status = 'accepted' AND j.closed_at IS NULL AND a.id IS NULL"
        case .rejected: "j.status = 'rejected'"
        case .all: "1"
        }
    }

    static let isRemote = "is_remote(j.workplace, j.location)"

    /// Jobs that don't state something come last both ways. Pay goes up from the bottom of the range, and down from the top.
    static func order(_ sort: JobSort, descending: Bool) -> String {
        let column =
            switch sort {
            case .best: ""
            case .title: "fold(j.title)"
            case .company: "j.company_key"
            case .location: "fold(j.location)"
            case .workplace: "CASE WHEN \(isRemote) THEN 'remote' ELSE j.workplace END"
            case .pay: descending ? "coalesce(j.pay_max, j.pay_min)" : "coalesce(j.pay_min, j.pay_max)"
            case .posted: "j.posted_at"
            case .fit: "j.fit"
            // Those that need the same from the user come together.
            case .progress: "\(place(of: progress, in: JobProgress.self)) * 10 + coalesce(\(place(of: attention, in: Attention.self)), 0)"
            }
        return sort == .best ? bestFirst : "\(column) \(descending ? "DESC" : "ASC") NULLS LAST, \(bestFirst)"
    }

    private static func place<Choice: CaseIterable & RawRepresentable<String>>(of value: String, in choices: Choice.Type) -> String {
        "CASE \(value) \(choices.allCases.enumerated().map { "WHEN '\($1.rawValue)' THEN \($0)" }.joined(separator: " ")) END"
    }
}

extension Store {
    /// The times that the queries compare with.
    var moments: StatementArguments {
        [
            "now": now.micros, "week": now.addingTimeInterval(-7 * day).micros, "month": now.addingTimeInterval(-30 * day).micros,
            "lost": now.addingTimeInterval(-30 * 60).micros,
        ]
    }

    public func jobs(_ query: JobQuery = JobQuery()) throws -> JobPage { try database.read { try self.jobs($0, query) } }

    public func jobs(_ db: Database, _ query: JobQuery) throws -> JobPage {
        var filters = [JobSQL.list(query.list)]
        var arguments = moments
        if let remote = query.remote { filters.append("\(remote ? "" : "NOT ")\(JobSQL.isRemote)") }
        if let fit = query.minFit { filters.append("j.fit >= :min_fit"); arguments += ["min_fit": fit] }
        if let fit = query.maxFit { filters.append("j.fit <= :max_fit"); arguments += ["max_fit": fit] }
        if let progress = query.progress {
            filters.append("\(JobSQL.progress) = :progress")
            arguments += ["progress": progress.rawValue]
        }
        if let stage = query.stage {
            filters.append("\(JobSQL.stage) = :stage")
            arguments += ["stage": stage.rawValue]
        }
        if let attention = query.attention {
            filters.append("\(JobSQL.attention) = :attention")
            arguments += ["attention": attention.rawValue]
        }
        for (i, word) in query.search.lowercased().split(whereSeparator: \.isWhitespace).enumerated() {
            filters.append("instr(fold(concat_ws(' ', j.company, j.title, j.location)), :word\(i)) > 0")
            arguments += ["word\(i)": String(word)]
        }
        let whole = "\(JobSQL.from) WHERE \(filters.joined(separator: " AND "))"
        let total = try Int.fetchOne(db, sql: "SELECT count(*) \(whole)", arguments: arguments)!
        arguments += ["limit": max(1, min(query.limit, 200)), "offset": max(0, query.offset)]
        let items = try Job.fetchAll(
            db,
            sql: """
                SELECT \(JobSQL.columns) \(whole) ORDER BY \(JobSQL.order(query.sort, descending: query.descending))
                LIMIT :limit OFFSET :offset
                """, arguments: arguments)
        return JobPage(total: total, offset: max(0, query.offset), items: items)
    }

    /// How many jobs are in each circle of the Jobs page.
    public func jobsPerStage() throws -> [JobStage: Int] { try database.read { try self.jobsPerStage($0) } }

    public func jobsPerStage(_ db: Database) throws -> [JobStage: Int] {
        struct Counted: StoredRow { let stage: JobStage, n: Int }
        let counted = try Counted.fetchAll(
            db, sql: "SELECT \(JobSQL.stage) AS stage, count(*) AS n \(JobSQL.from) GROUP BY 1", arguments: moments)
        return Dictionary(uniqueKeysWithValues: counted.map { ($0.stage, $0.n) })
    }

    public func job(_ id: Int64) throws -> Job { try database.read { try self.job($0, id) } }

    public func job(_ db: Database, _ id: Int64) throws -> Job {
        let sql = "SELECT \(JobSQL.columns), j.description \(JobSQL.from) WHERE j.id = :id"
        guard let job = try Job.fetchOne(db, sql: sql, arguments: moments &+ ["id": id]) else { throw Problem.notFound("No such job") }
        return job
    }

    /// Which of these postings are already saved.
    public func knownURLs(_ urls: [String]) throws -> [String] {
        let cleaned = urls.compactMap { url in (try? WebAddress.clean(url)).map { (url, $0) } }
        let known = try database.read { db in
            try Set(
                String.fetchAll(
                    db, sql: "SELECT url FROM jobs WHERE url IN (SELECT value FROM json_each(?))", arguments: [try Self.json(cleaned.map(\.1))]))
        }
        return cleaned.filter { known.contains($0.1) }.map(\.0)
    }

    /// The postings already saved from a source, so the finder doesn't have to open them again.
    public func savedPostings(of sourceID: Int64, from data: DataID? = nil) throws -> [SavedPosting] {
        try database.read { db in
            try self.check(data)
            return try SavedPosting.fetchAll(
                db, sql: "SELECT url, status, closed_at IS NULL AS open FROM jobs WHERE source_id = ?", arguments: [sourceID])
        }
    }

    // MARK: - Saving postings

    /// Add or refresh postings.
    ///
    /// - Parameters:
    ///   - complete: This is everything the source lists, so a job that's missing has closed.
    ///   - stillOpen: Saved postings that are still listed but weren't opened again. They stay as they are.
    ///   - listed: How many postings the site has in all.
    @discardableResult
    public func savePostings(
        _ postings: [Posting], source sourceID: Int64? = nil, complete: Bool = false, stillOpen: [String] = [], listed: Int? = nil,
        from data: DataID? = nil
    ) throws -> SaveCounts {
        try database.write { db in
            try self.check(data)
            return try self.savePostings(db, postings, source: sourceID, complete: complete, stillOpen: stillOpen, listed: listed)
        }
    }

    func savePostings(
        _ db: Database, _ given: [Posting], source sourceID: Int64?, complete: Bool = false, stillOpen: [String] = [], listed: Int? = nil
    ) throws -> SaveCounts {
        var counts = SaveCounts()
        let source = try sourceID.map { try self.source(db, $0) }
        var postings: [Posting] = []
        var places: [String: Int] = [:]
        for var posting in given {
            guard let url = try? WebAddress.clean(posting.url), let applyURL = try? posting.applyUrl.map(WebAddress.clean) ?? "",
                !posting.title.isEmpty
            else {
                counts.invalid += 1
                continue
            }
            posting.url = url
            posting.applyUrl = applyURL.orNil
            if let place = places[url] {
                postings[place] = posting
            } else {
                places[url] = postings.count
                postings.append(posting)
            }
        }

        struct Old: StoredRow { let id: Int64, url: String, status: JobStatus, decidedBy: Decider? }
        let old = Dictionary(
            uniqueKeysWithValues: try Old.fetchAll(
                db, sql: "SELECT id, url, status, decided_by FROM jobs WHERE url IN (SELECT value FROM json_each(?))",
                arguments: [try Self.json(postings.map(\.url))]
            ).map { ($0.url, $0) })
        let found = postings.count
        postings.removeAll { old[$0.url] == nil && !isWorthKeeping($0, from: source) }
        counts.skipped = found - postings.count

        func company(_ posting: Posting) -> String {
            (posting.company?.orNil ?? source?.name ?? WebAddress.name(from: posting.url)).trimmed
        }
        let prints = postings.map { Fingerprint.of(company: company($0), title: $0.title, location: $0.location) }
        // The same job under another address, still open or already applied to.
        var taken = try Set(
            String.fetchAll(
                db,
                sql: """
                    SELECT j.fingerprint FROM jobs j LEFT JOIN applications a ON a.job_id = j.id
                     WHERE j.fingerprint IN (SELECT value FROM json_each(?)) AND (j.closed_at IS NULL OR a.id IS NOT NULL)
                    """, arguments: [try Self.json(prints)]))

        for (posting, print) in zip(postings, prints) {
            let old = old[posting.url]
            if old == nil, taken.contains(print) {
                counts.duplicates += 1
                continue
            }
            let company = company(posting)
            // Clear mismatches are kept to explain the filter, but their text isn't worth the space.
            let isTextWanted = posting.rejection == nil || (old != nil && old?.decidedBy != .filter)
            let values: StatementArguments = [
                "id": old?.id, "source_id": sourceID, "url": posting.url, "apply_url": posting.applyUrl, "company": company,
                "company_key": company.lowercased(), "title": posting.title, "location": posting.location,
                "workplace": posting.workplace?.rawValue, "pay_min": posting.payMin, "pay_max": posting.payMax,
                "description": isTextWanted ? posting.description : nil, "fingerprint": print, "preferred": posting.preferred,
                "score": posting.score, "status": posting.rejection == nil ? "new" : "rejected",
                "decided_by": posting.rejection == nil ? nil : "filter", "reason": posting.rejection,
                "posted_at": posting.postedAt?.micros, "now": now.micros,
            ]
            if let old {
                counts.updated += 1
                // A new reading only changes the filter's own decisions, never an agent's or the user's.
                let verdict =
                    old.status == .new || old.decidedBy == .filter ? ", status = :status, decided_by = :decided_by, reason = :reason" : ""
                try db.cachedStatement(
                    sql: """
                        UPDATE jobs SET source_id = coalesce(:source_id, source_id), apply_url = coalesce(:apply_url, apply_url),
                          company = :company, company_key = :company_key, title = :title, location = coalesce(:location, location),
                          workplace = coalesce(:workplace, workplace), pay_min = coalesce(:pay_min, pay_min),
                          pay_max = coalesce(:pay_max, pay_max), description = coalesce(:description, description),
                          fingerprint = :fingerprint, preferred = :preferred, score = :score, posted_at = coalesce(:posted_at, posted_at),
                          last_seen_at = :now, closed_at = NULL\(verdict) WHERE id = :id
                        """
                ).execute(arguments: values)
            } else {
                taken.insert(print)
                counts.added += 1
                if posting.rejection == nil { counts.toReview += 1 }
                try db.cachedStatement(
                    sql: """
                        INSERT INTO jobs (source_id, url, apply_url, company, company_key, title, location, workplace, pay_min, pay_max,
                          description, fingerprint, preferred, score, status, decided_by, reason, posted_at, found_at, last_seen_at)
                        VALUES (:source_id, :url, :apply_url, :company, :company_key, :title, :location, :workplace, :pay_min, :pay_max,
                          :description, :fingerprint, :preferred, :score, :status, :decided_by, :reason, :posted_at, :now, :now)
                        """
                ).execute(arguments: values)
            }
        }

        if !stillOpen.isEmpty {
            try db.execute(
                sql: """
                    UPDATE jobs SET last_seen_at = :now, closed_at = NULL
                     WHERE url IN (SELECT value FROM json_each(:urls)) AND source_id IS :source
                    """, arguments: ["now": now.micros, "urls": try Self.json(stillOpen), "source": sourceID])
        }
        guard let sourceID else { return counts }
        if let listed { try db.execute(sql: "UPDATE sources SET listed = ? WHERE id = ?", arguments: [listed, sourceID]) }
        if complete {
            try db.execute(
                sql: """
                    UPDATE jobs SET closed_at = :now WHERE source_id = :source AND closed_at IS NULL
                       AND url NOT IN (SELECT value FROM json_each(:urls))
                    """, arguments: ["now": now.micros, "source": sourceID, "urls": try Self.json(postings.map(\.url) + stillOpen)])
            counts.closed = db.changesCount
        }
        return counts
    }

    /// Clear mismatches and old postings of imported sites aren't kept, because they would add hundreds of thousands of rows.
    ///
    /// A mismatch that comes with its text was only found by opening the posting. It's kept, so that it isn't opened again.
    private func isWorthKeeping(_ posting: Posting, from source: Source?) -> Bool {
        guard let source, source.imported else { return true }
        if posting.rejection != nil { return posting.description != nil }
        return posting.postedAt.map { $0 >= now.addingTimeInterval(-30 * day) } ?? true
    }

    /// Add a job by hand. It counts as accepted, because the user chose it.
    @discardableResult
    public func addJob(url: String, title: String, company: String, location: String? = nil) throws -> Job {
        let url = try WebAddress.clean(url)
        guard let title = title.orNil, let company = company.orNil else { throw Problem.invalid("A job needs a title and a company") }
        return try database.write { db in
            if try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM jobs WHERE url = ?)", arguments: [url])! {
                throw Problem.invalid("That job is already saved")
            }
            let posting = Posting(url: url, title: title, company: company, location: location?.orNil)
            if try self.savePostings(db, [posting], source: nil).duplicates > 0 {
                throw Problem.invalid("The same job is already saved under another address")
            }
            let id = try Int64.fetchOne(db, sql: "SELECT id FROM jobs WHERE url = ?", arguments: [url])!
            return try self.judge(db, id, accept: true, by: .user, reason: "Added by hand")
        }
    }

    // MARK: - Deciding

    /// How likely the user is to get the job, from 1 (a long shot) to 5 (easy to get).
    @discardableResult
    public func rate(_ id: Int64, fit: Int, by: Decider, reason: String? = nil) throws -> Job {
        guard (1...5).contains(fit) else { throw Problem.invalid("fit must be a whole number from 1 to 5") }
        return try database.write { db in
            if by == .agent, try self.job(db, id).fitBy == .user { throw Problem.invalid("The user already rated this job") }
            try db.execute(
                sql: "UPDATE jobs SET fit = ?, fit_by = ?, fit_reason = ? WHERE id = ?", arguments: [fit, by.rawValue, reason, id])
            return try self.job(db, id)
        }
    }

    @discardableResult
    public func judge(_ id: Int64, accept: Bool, by: Decider, reason: String? = nil, rank: Int? = nil) throws -> Job {
        try database.write { try self.judge($0, id, accept: accept, by: by, reason: reason, rank: rank) }
    }

    private func judge(_ db: Database, _ id: Int64, accept: Bool, by: Decider, reason: String?, rank: Int? = nil) throws -> Job {
        if let rank, !(1...4).contains(rank) { throw Problem.invalid("rank must be 1, 2, 3 or 4") }
        let job = try job(db, id)
        if by == .agent, job.decidedBy == .user { throw Problem.invalid("The user already decided on this job") }
        try db.execute(
            sql: "UPDATE jobs SET status = ?, decided_by = ?, reason = ?, rank = ? WHERE id = ?",
            arguments: [accept ? "accepted" : "rejected", by.rawValue, reason, accept ? rank ?? job.rank : nil, id])
        return try self.job(db, id)
    }
}
