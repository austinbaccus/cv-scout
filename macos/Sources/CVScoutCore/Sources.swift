import Foundation
import GRDB

extension Store {
    private static let sourceSQL = """
        SELECT s.*, (SELECT count(*) FROM jobs j WHERE j.source_id = s.id AND j.closed_at IS NULL AND j.status <> 'rejected') AS open_jobs
        FROM sources s
        """

    /// Sites the finder found by itself are read this many times less often than the ones the user chose.
    private static let importedInterval = 4.0
    private static let candidateInterval = 30 * day

    public func sources() throws -> [Source] { try database.read(sources) }

    public func sources(_ db: Database) throws -> [Source] {
        try Source.fetchAll(db, sql: Self.sourceSQL + " ORDER BY fold(s.name), s.id")
    }

    /// For agents, because the whole list can be thousands of sites.
    public func searchSources(_ query: String = "", limit: Int = 100) throws -> (total: Int, items: [Source]) {
        let word = query.trimmed.lowercased()
        let found = try sources().filter { word.isEmpty || "\($0.name) \($0.url) \($0.industry ?? "")".lowercased().contains(word) }
        return (found.count, Array(found.prefix(max(1, min(limit, 500)))))
    }

    public func source(_ id: Int64) throws -> Source { try database.read { try self.source($0, id) } }

    func source(_ db: Database, _ id: Int64) throws -> Source {
        guard let source = try Source.fetchOne(db, sql: Self.sourceSQL + " WHERE s.id = ?", arguments: [id]) else {
            throw Problem.notFound("No such source")
        }
        return source
    }

    /// Whether the user has said what jobs they want. Until then the finder gets no work, or it would fill the list with
    /// companies that suit somebody else.
    private func isSetUp(_ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM document_versions WHERE name = 'relevant-jobs')")!
    }

    /// Enabled sources that the finder or an agent should read now.
    ///
    /// Those are the ones never read before, the ones someone asked for, and, if `every` isn't 0, the ones last read longer ago
    /// than that. Imported sites wait longer. The finder also gets every site whose reader isn't known yet.
    public func dueSources(for reader: SourceReader, every interval: TimeInterval = 0) throws -> Handout<Source> {
        // Read first: if an import comes in between, the result is refused and the work is handed out again.
        Handout(dataID: dataID, items: try database.read { try self.dueSources($0, for: reader, every: interval) })
    }

    private func dueSources(_ db: Database, for reader: SourceReader, every interval: TimeInterval) throws -> [Source] {
        guard try isSetUp(db) else { return [] }
        let readers = reader == .agent ? "'agent'" : "'detect', 'finder'"
        return try Source.fetchAll(
            db,
            sql: Self.sourceSQL + """
                 WHERE s.enabled AND s.reader IN (\(readers)) AND (s.reader = 'detect' OR s.check_requested OR s.last_checked_at IS NULL
                   OR (:timer AND s.last_checked_at < CASE WHEN s.imported THEN :imported ELSE :chosen END))
                 ORDER BY s.imported, s.last_checked_at NULLS FIRST, s.id
                """,
            arguments: [
                "timer": interval > 0, "chosen": now.addingTimeInterval(-interval).micros,
                "imported": now.addingTimeInterval(-interval * Self.importedInterval).micros,
            ]
        )
    }

    /// `kind` is worked out from the address if it's left out.
    @discardableResult
    public func addSource(url: String, name: String? = nil, kind: SourceKind? = nil, industry: String? = nil) throws -> Source {
        let url = try WebAddress.clean(url)
        return try database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO sources (name, url, kind, industry, created_at) VALUES (?, ?, ?, ?, ?) ON CONFLICT (url) DO NOTHING
                    """,
                arguments: [
                    name?.orNil ?? WebAddress.name(from: url), url, (kind ?? WebAddress.kind(of: url)).rawValue,
                    industry?.lowercased().orNil, self.now.micros,
                ])
            guard db.changesCount > 0 else { throw Problem.invalid("That site is already on the list") }
            return try self.source(db, db.lastInsertedRowID)
        }
    }

    public struct SourceChanges: Sendable {
        public var name: String?
        public var url: String?
        public var enabled: Bool?
        /// An empty text takes the industry away.
        public var industry: String?
        public var kind: SourceKind?
        /// `.agent` to always have an agent browse it, or `.detect` to let the finder look for a feed again.
        public var reader: SourceReader?

        public init(
            name: String? = nil, url: String? = nil, enabled: Bool? = nil, industry: String? = nil, kind: SourceKind? = nil,
            reader: SourceReader? = nil
        ) {
            self.name = name
            self.url = url
            self.enabled = enabled
            self.industry = industry
            self.kind = kind
            self.reader = reader
        }
    }

    @discardableResult
    public func changeSource(_ id: Int64, _ changes: SourceChanges) throws -> Source {
        try database.write { db in
            let current = try self.source(db, id)
            var values: [(String, (any DatabaseValueConvertible)?)] = []
            if let name = changes.name {
                guard let name = name.orNil else { throw Problem.invalid("A source needs a name") }
                values.append(("name", name))
            }
            if let enabled = changes.enabled { values.append(("enabled", enabled)) }
            if let industry = changes.industry { values.append(("industry", industry.lowercased().orNil)) }
            if let kind = changes.kind { values.append(("kind", kind.rawValue)) }
            let url = try changes.url.map(WebAddress.clean) ?? current.url
            if url != current.url { values += [("url", url), ("last_checked_at", nil)] }
            if changes.reader == .agent || changes.reader == .detect || url != current.url {
                let reader = changes.reader == .agent ? SourceReader.agent : .detect
                values += [("reader", reader.rawValue), ("feed", nil), ("board", nil), ("last_error", nil)]
            }
            if !values.isEmpty {
                do {
                    // The column names are the ones above, never the caller's.
                    try db.execute(
                        sql: "UPDATE sources SET \(values.map { "\($0.0) = ?" }.joined(separator: ", ")) WHERE id = ?",
                        arguments: StatementArguments(values.map(\.1) + [id]))
                } catch let error as DatabaseError where error.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE {
                    throw Problem.invalid("That site is already on the list")
                }
            }
            return try self.source(db, id)
        }
    }

    /// Jobs already found stay, because applications point to them.
    public func removeSource(_ id: Int64) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM sources WHERE id = ?", arguments: [id])
            if db.changesCount == 0 { throw Problem.notFound("No such source") }
        }
    }

    /// Ask for one source to be read, or all of them.
    public func requestCheck(_ id: Int64? = nil) throws {
        try database.write { db in
            try self.requestCheck(db, id: id)
            if let id, db.changesCount == 0 {
                _ = try self.source(db, id)
                throw Problem.invalid("This source is paused. Turn it on first")
            }
        }
    }

    /// Ask for every source that this reader reads.
    public func requestCheck(of reader: SourceReader) throws { try database.write { try self.requestCheck($0, reader: reader) } }

    func requestCheck(_ db: Database, id: Int64? = nil, reader: SourceReader? = nil) throws {
        try db.execute(
            sql: """
                UPDATE sources SET check_requested = 1
                 WHERE enabled AND (:id IS NULL OR id = :id) AND (:reader IS NULL OR reader = :reader)
                """, arguments: ["id": id, "reader": reader?.rawValue])
    }

    public func finderProgress() throws -> FinderProgress {
        try database.read { db in
            FinderProgress(
                waiting: try self.dueSources(db, for: .finder, every: 0).count,
                lastReadAt: try Int64.fetchOne(db, sql: "SELECT max(last_checked_at) FROM sources WHERE reader = 'finder'").map(Date.init(micros:)),
                problems: try FinderProgress.Trouble.fetchAll(
                    db,
                    sql: """
                        SELECT name, last_error AS problem FROM sources
                         WHERE enabled AND reader = 'finder' AND last_error IS NOT NULL ORDER BY name
                        """))
        }
    }

    /// The finder's answer to how a site is read: through a feed it knows, or by an agent.
    @discardableResult
    public func setReader(_ id: Int64, url: String, feed: String?, board: String?, from data: DataID? = nil) throws -> Source {
        guard (feed == nil) == (board == nil) else { throw Problem.invalid("Give both feed and board, or neither") }
        return try database.write { db in
            try self.check(data)
            // The address may have been edited, or an agent chosen, while the finder was looking.
            try db.execute(
                sql: "UPDATE sources SET reader = ?, feed = ?, board = ? WHERE id = ? AND url = ? AND reader = 'detect'",
                arguments: [feed == nil ? "agent" : "finder", feed, board, id, url])
            let updated = db.changesCount > 0
            let source = try self.source(db, id)
            if !updated { throw Problem.invalid("This source has changed since it was handed out") }
            return source
        }
    }

    /// `gone` means the site no longer exists. One that the finder added by itself is then paused.
    public func finishCheck(_ id: Int64, error: String? = nil, gone: Bool = false, from data: DataID? = nil) throws {
        try database.write { db in
            try self.check(data)
            try db.execute(
                sql: """
                    UPDATE sources SET last_checked_at = ?, check_requested = 0, last_error = ?, enabled = enabled AND NOT (imported AND ?)
                     WHERE id = ?
                    """, arguments: [self.now.micros, error, gone, id])
            if db.changesCount == 0 { throw Problem.notFound("No such source") }
        }
    }

    // MARK: - Candidates: company boards that could become sources

    /// Remember boards the finder knows of. Ones already known are left as they are, but can gain a name or an industry.
    /// `searched` is true for the last batch of a search of the web, so the next one waits a month.
    @discardableResult
    public func addCandidates(_ boards: [FoundBoard], searched: Bool = false) throws -> Int {
        try database.write { db in
            let before = try Int.fetchOne(db, sql: "SELECT count(*) FROM candidates")!
            let save = try db.makeStatement(
                sql: """
                    INSERT INTO candidates (feed, board, name, industry, found_at) VALUES (?, ?, ?, ?, ?)
                      ON CONFLICT (feed, lower(board)) DO UPDATE
                      SET name = coalesce(name, excluded.name), industry = coalesce(industry, excluded.industry)
                      WHERE (name IS NULL AND excluded.name IS NOT NULL) OR (industry IS NULL AND excluded.industry IS NOT NULL)
                    """)
            let tag = try db.makeStatement(
                sql: "UPDATE sources SET industry = ? WHERE feed = ? AND lower(board) = lower(?) AND industry IS NULL")
            for board in boards {
                try save.execute(arguments: [board.feed, board.board, board.name, board.industry, self.now.micros])
                if let industry = board.industry { try tag.execute(arguments: [industry, board.feed, board.board]) }
            }
            if searched { try db.execute(sql: "INSERT INTO candidate_searches (at) VALUES (?)", arguments: [self.now.micros]) }
            return try Int.fetchOne(db, sql: "SELECT count(*) FROM candidates")! - before
        }
    }

    public func candidateTotals() throws -> CandidateTotals {
        try database.read { db in
            try CandidateTotals.fetchOne(
                db,
                sql: """
                    SELECT count(*) AS known, count(*) FILTER (WHERE state = 'waiting' AND checked_at IS NULL) AS unchecked,
                      count(*) FILTER (WHERE state = 'added') AS added, (SELECT max(at) FROM candidate_searches) AS last_search_at
                    FROM candidates
                    """)!
        }
    }

    /// Whether the finder should look for companies nobody added.
    public func wantsCompanies() throws -> Bool {
        try database.read { db in try self.isSetUp(db) && self.profile(db).findCompanies }
    }

    private static let favored = "coalesce(c.industry IN (SELECT value FROM json_each((SELECT industries FROM profile))), 0)"

    /// Boards to look at now, those in an industry the user asked for first. None if they don't want companies added.
    public func dueCandidates(feeds: [String], limit: Int = 40) throws -> Handout<Candidate> {
        let id = dataID
        return Handout(
            dataID: id,
            items: try database.read { db in
                guard try self.isSetUp(db) else { return [] }
                return try Candidate.fetchAll(
                    db,
                    sql: """
                        SELECT c.id, c.feed, c.board, c.name, c.industry FROM candidates c
                         WHERE (SELECT find_companies FROM profile) AND c.state = 'waiting'
                           AND c.feed IN (SELECT value FROM json_each(:feeds)) AND (c.checked_at IS NULL OR c.checked_at < :before)
                         ORDER BY \(Self.favored) DESC, c.checked_at NULLS FIRST, c.id LIMIT :limit
                        """,
                    arguments: [
                        "feeds": try Self.json(feeds), "before": self.now.addingTimeInterval(-Self.candidateInterval).micros, "limit": limit,
                    ])
            })
    }

    /// What the finder saw on a board. With a matching job, or in an industry the user asked for, it becomes a source.
    @discardableResult
    public func finishCandidate(
        _ id: Int64, url: String, matches: Int, name: String? = nil, gone: Bool = false, from data: DataID? = nil
    ) throws -> Source? {
        let url = try WebAddress.clean(url)
        return try database.write { db in
            try self.check(data)
            guard let row = try Row.fetchOne(db, sql: "SELECT c.*, \(Self.favored) AS favored FROM candidates c WHERE c.id = ?", arguments: [id])
            else { throw Problem.notFound("No such candidate") }
            let wanted = !gone && (matches > 0 || row["favored"])
            try db.execute(
                sql: "UPDATE candidates SET checked_at = ?, state = ? WHERE id = ?",
                arguments: [self.now.micros, gone ? "gone" : wanted ? "added" : "waiting", id])
            guard wanted, row["state"] != "added" else { return nil }
            try db.execute(
                sql: """
                    INSERT INTO sources (name, url, reader, feed, board, imported, industry, created_at)
                      SELECT :name, :url, 'finder', :feed, :board, 1, :industry, :now
                       WHERE NOT EXISTS (SELECT 1 FROM sources WHERE feed = :feed AND lower(board) = lower(:board))
                      ON CONFLICT (url) DO NOTHING
                    """,
                arguments: [
                    "name": row["name"] as String? ?? name?.orNil ?? WebAddress.name(from: url), "url": url,
                    "feed": row["feed"] as String, "board": row["board"] as String, "industry": row["industry"] as String?,
                    "now": self.now.micros,
                ])
            return db.changesCount > 0 ? try self.source(db, db.lastInsertedRowID) : nil
        }
    }
}
