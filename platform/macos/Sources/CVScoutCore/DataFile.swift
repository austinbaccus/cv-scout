import Foundation
import GRDB
import ZIPFoundation

/// Everything in this installation as one file: the whole database and the finished resumes.
///
/// It moves an installation to another Mac, or from the portable version to this one and back. The file is a zip with a list of
/// what's in it (`about.json`), one file per table, and the resumes. shared/data-file.md describes it.
public struct DataFileContents: Sendable, Equatable {
    public let exportedAt: Date
    public let applications: Int
    public let jobs: Int
    public let sources: Int
    public let resumes: Int
}

private struct About: Codable {
    static let format = "cv-scout-data"
    /// What it was before the app got its new name. Files from then still work.
    static let oldFormat = "career-blops-data"
    static let version = 1

    var format: String
    var version: Int
    var exported_at: String
    /// The portable version's migrations that the tables had.
    var migrations: [String]
    /// The columns of each table, in the order they're written.
    var tables: [String: [String]]
    var applications: Int
    var jobs: Int
    var sources: Int
    var resumes: Int
}

private enum ColumnKind { case number, flag, text, time, list, json }

/// The tables of the file. They're the portable version's, and each comes after those it refers to.
private struct FileTable {
    let name: String
    let columns: [(name: String, kind: ColumnKind)]

    /// How many migrations a file has when it has this table.
    let since: Int

    /// How many it has when it has these columns, which came later.
    let added: [String: Int]

    init(_ name: String, since: Int = 0, added: [String: Int] = [:], _ columns: KeyValuePairs<String, ColumnKind>) {
        (self.name, self.since, self.added) = (name, since, added)
        self.columns = columns.map { ($0.key, $0.value) }
    }

    /// The migrations of the portable version's database. Export everything came with the 12th.
    static let migrations = [
        "0001_init.sql", "0002_separate_finder.sql", "0003_profile.sql", "0004_agent_steps.sql", "0005_fit.sql", "0006_unrated.sql",
        "0007_source_kind.sql", "0008_many_companies.sql", "0009_saronic_site.sql", "0010_documents.sql", "0011_own_sources.sql",
        "0012_answer_company.sql", "0013_decided_by_user.sql", "0014_resume_screenings.sql", "0015_blocker_kind.sql",
    ]
    static let oldestMigrations = 12

    static let all = [
        FileTable(
            "sources",
            [
                "id": .number, "name": .text, "url": .text, "enabled": .flag, "feed": .text, "board": .text, "check_requested": .flag,
                "last_checked_at": .time, "last_error": .text, "created_at": .time, "reader": .text, "kind": .text, "imported": .flag,
                "industry": .text, "listed": .number,
            ]),
        FileTable(
            "jobs",
            [
                "id": .number, "source_id": .number, "url": .text, "apply_url": .text, "company": .text, "title": .text, "location": .text,
                "workplace": .text, "pay_min": .number, "pay_max": .number, "description": .text, "fingerprint": .text, "preferred": .flag,
                "status": .text, "decided_by": .text, "rank": .number, "reason": .text, "posted_at": .time, "found_at": .time,
                "last_seen_at": .time, "closed_at": .time, "fit": .number, "fit_reason": .text, "fit_by": .text, "score": .number,
            ]),
        FileTable(
            "applications",
            [
                "id": .number, "job_id": .number, "stage": .text, "outcome": .text, "resume": .text, "notes": .text, "applied_at": .time,
                "updated_at": .time,
            ]),
        FileTable("application_events", ["id": .number, "application_id": .number, "stage": .text, "outcome": .text, "at": .time]),
        FileTable(
            "profile",
            [
                "only_row": .flag, "pay_min": .number, "pay_max": .number, "desired_salary": .number, "years_min": .number,
                "years_max": .number, "workplaces": .list, "prefer_remote": .flag, "preferred_places": .list, "anywhere_in_us": .flag,
                "notes": .text, "updated_at": .time, "job_titles": .list, "industries": .list, "find_companies": .flag,
            ]),
        FileTable(
            "resumes",
            [
                "id": .number, "job_id": .number, "content": .json, "state": .text, "problems": .list, "file": .text, "page_fill": .number,
                "feedback": .text, "created_at": .time,
            ]),
        FileTable(
            "resume_screenings", since: 14,
            [
                "id": .number, "resume_id": .number, "verdict": .text, "reasons": .list, "changes": .list, "requirements": .json,
                "overruled_at": .time, "created_at": .time,
            ]),
        FileTable(
            "drafts", added: ["blocker_kind": 15],
            [
                "job_id": .number, "form_url": .text, "answers": .json, "missing": .json, "blocker": .text, "state": .text,
                "version": .number, "note": .text, "approved_at": .time, "started_at": .time, "updated_at": .time,
                "blocker_kind": .text,
            ]),
        FileTable("saved_answers", ["id": .number, "job_id": .number, "question": .text, "answer": .text, "at": .time, "company": .text]),
        FileTable(
            "candidates",
            [
                "id": .number, "feed": .text, "board": .text, "name": .text, "industry": .text, "found_at": .time, "checked_at": .time,
                "state": .text,
            ]),
        FileTable("candidate_searches", ["at": .time]),
        FileTable("document_versions", ["id": .number, "name": .text, "text": .text, "note": .text, "saved_at": .time]),
    ]
}

extension Store {
    // MARK: - Export

    /// Write everything to a file, replacing one that's there.
    public func exportEverything(to destination: URL) throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "cv-scout-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let zip = folder.appending(path: "export")
        let archive = try Archive(url: zip, accessMode: .create)

        // One moment in time for all tables, although the finder goes on working.
        var about = try database.read { db in
            for table in FileTable.all {
                let file = folder.appending(path: table.name)
                try Data().write(to: file)
                let out = try FileHandle(forWritingTo: file)
                defer { try? out.close() }
                let rows = try Row.fetchCursor(db, sql: "SELECT \(table.columns.map(\.name).joined(separator: ", ")) FROM \(table.name)")
                var buffer = ""
                while let row = try rows.next() {
                    buffer += PostgresText.line(try table.columns.indices.map { try Self.written(row[$0], as: table.columns[$0].kind) })
                    if buffer.utf8.count > 1 << 20 {
                        try out.write(contentsOf: Data(buffer.utf8))
                        buffer = ""
                    }
                }
                try out.write(contentsOf: Data(buffer.utf8))
            }
            func count(_ table: String) throws -> Int { try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)")! }
            return About(
                format: About.format, version: About.version, exported_at: PostgresText.text(self.now).replacing(" ", with: "T") + ":00",
                migrations: FileTable.migrations,
                tables: Dictionary(uniqueKeysWithValues: FileTable.all.map { ($0.name, $0.columns.map(\.name)) }),
                applications: try count("applications"), jobs: try count("jobs"), sources: try count("sources"), resumes: 0)
        }
        for table in FileTable.all {
            try archive.addEntry(with: "tables/\(table.name)", fileURL: folder.appending(path: table.name), compressionMethod: .deflate)
        }
        for resume in resumeFiles() {
            guard let file = try? resumeFile(resume.name) else { continue }  // Deleted just now.
            try archive.addEntry(with: "resumes/\(resume.name)", fileURL: file, compressionMethod: .deflate)
            about.resumes += 1
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let list = folder.appending(path: "about.json")
        try encoder.encode(about).write(to: list)
        try archive.addEntry(with: "about.json", fileURL: list, compressionMethod: .deflate)
        try Data(contentsOf: zip, options: .mappedIfSafe).write(to: destination, options: .atomic)
    }

    private static func written(_ value: DatabaseValue, as kind: ColumnKind) throws -> String? {
        if value.isNull { return nil }
        switch kind {
        case .number: return Int64.fromDatabaseValue(value).map(String.init)
        case .flag: return Bool.fromDatabaseValue(value) == true ? "t" : "f"
        case .time: return Int64.fromDatabaseValue(value).map { PostgresText.text(Date(micros: $0)) }
        case .list: return PostgresText.text(try JSONDecoder().decode([String].self, from: Data((String.fromDatabaseValue(value) ?? "[]").utf8)))
        // PostgreSQL's text can't have this character. Nothing here should, but one bad posting mustn't spoil the file.
        case .text, .json: return String.fromDatabaseValue(value)?.replacing("\0", with: "")
        }
    }

    // MARK: - Import

    /// What's in a file, without importing it.
    public func lookInside(_ file: URL) throws -> DataFileContents {
        let about = try Self.about(in: Self.open(file))
        guard let date = PostgresText.time(about.exported_at) else { throw Problem.invalid("This isn't a file with exported data") }
        return DataFileContents(
            exportedAt: date, applications: about.applications, jobs: about.jobs, sources: about.sources, resumes: about.resumes)
    }

    /// Replace the whole database with what's in the file. If anything goes wrong, nothing changes.
    public func importEverything(from file: URL) throws {
        let archive = try Self.open(file)
        let about = try Self.about(in: archive)
        var unpacked: URL?
        defer { if let unpacked { try? FileManager.default.removeItem(at: unpacked) } }
        do {
            unpacked = try unpackResumes(archive)
            try database.write { db in
                // While nothing else can write, so whatever the steps hand in from now on is refused.
                self.renewDataID()
                for table in FileTable.all.reversed() { try db.execute(sql: "DELETE FROM \(table.name)") }
                for table in FileTable.all where table.since <= about.migrations.count {
                    let rows = try self.fill(db, table, from: archive, about: about)
                    let expected = ["jobs": about.jobs, "applications": about.applications, "sources": about.sources][table.name]
                    if let expected, expected != rows { throw PostgresText.Damaged(reason: "\(table.name) isn't complete") }
                }
                if try Int.fetchOne(db, sql: "SELECT count(*) FROM profile") != 1 { throw PostgresText.Damaged(reason: "there is no profile") }
                try db.execute(sql: Schema.sortBlockers)
                // An approval doesn't travel. In an old copy, the application may have been sent since, and the installation it came
                // from may still send it.
                try db.execute(sql: "UPDATE drafts SET state = 'ready', approved_at = NULL, version = version + 1 WHERE state = 'approved'")
                // Last, when the database has taken everything.
                if let unpacked { try self.moveResumes(from: unpacked) }
            }
        } catch let problem as Problem {
            throw problem
        } catch let error as PostgresText.Damaged {
            throw Problem.invalid("Nothing was imported. The file is damaged (\(error.reason))")
        } catch let error as DatabaseError where error.resultCode != .SQLITE_CONSTRAINT && error.resultCode != .SQLITE_MISMATCH {
            throw Problem.invalid("Nothing was imported, because the database had a problem (\(error.message ?? "\(error.resultCode)"))")
        } catch is DatabaseError {
            throw Problem.invalid("Nothing was imported. The file is damaged (its records don't fit together)")
        } catch is Archive.ArchiveError {
            throw Problem.invalid("Nothing was imported. The file is damaged (it can't be unpacked)")
        } catch {
            throw Problem.invalid("Nothing was imported. CV Scout can't write the resumes (\(error.localizedDescription))")
        }
    }

    private static func open(_ file: URL) throws -> Archive {
        do { return try Archive(url: file, accessMode: .read) } catch { throw Problem.invalid("This isn't a file with exported data") }
    }

    private static func about(in archive: Archive) throws -> About {
        var data = Data()
        guard let entry = archive["about.json"], (try? archive.extract(entry, consumer: { data += $0 })) != nil,
            let about = try? JSONDecoder().decode(About.self, from: data), [About.format, About.oldFormat].contains(about.format)
        else { throw Problem.invalid("This isn't a file with exported data") }
        if about.version > About.version || !Set(about.migrations).isSubset(of: FileTable.migrations) {
            throw Problem.invalid("This file is from a newer version of CV Scout. Update this one first")
        }
        if about.migrations.count < FileTable.oldestMigrations || about.migrations != Array(FileTable.migrations.prefix(about.migrations.count)) {
            throw Problem.invalid("The file's list of migrations is damaged")
        }
        return about
    }

    /// Returns how many rows there were.
    private func fill(_ db: Database, _ table: FileTable, from archive: Archive, about: About) throws -> Int {
        let names = table.columns.map(\.name).filter { table.added[$0, default: 0] <= about.migrations.count }
        guard let given = about.tables[table.name], Set(given) == Set(names), given.count == names.count,
            let entry = archive["tables/\(table.name)"]
        else { throw PostgresText.Damaged(reason: "the table \(table.name) is missing") }
        let kinds = given.map { name in table.columns.first { $0.name == name }!.kind }
        // A column that the file doesn't have, because it only exists here.
        let isJobs = table.name == "jobs"
        let company = given.firstIndex(of: "company")
        let columns = given + (isJobs ? ["company_key"] : [])
        let insert = try db.makeStatement(
            sql: "INSERT INTO \(table.name) (\(columns.joined(separator: ", "))) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))")
        let isBeforeNewWords = about.migrations.count < 13
        var count = 0

        func add(_ line: some Collection<UInt8>) throws {
            var fields = try PostgresText.fields(line)
            guard fields.count == given.count else { throw PostgresText.Damaged(reason: "a row of \(table.name) has too few or too many values") }
            if isBeforeNewWords { try Self.useNewWords(table.name, given, &fields) }
            var values = try zip(fields, kinds).map { field, kind in try field.map { try Self.read($0, as: kind) } ?? .null }
            if isJobs, let company { values.append((fields[company] ?? "").lowercased().databaseValue) }
            try insert.execute(arguments: StatementArguments(values))
            count += 1
        }
        var rest = Data()
        _ = try archive.extract(entry) { chunk in
            rest += chunk
            var start = rest.startIndex
            while let end = rest[start...].firstIndex(of: 10) {
                try add(rest[start..<end])
                start = rest.index(after: end)
            }
            rest = Data(rest[start...])
        }
        if !rest.isEmpty { throw PostgresText.Damaged(reason: "\(table.name) ends in the middle of a row") }
        return count
    }

    private static func read(_ text: String, as kind: ColumnKind) throws -> DatabaseValue {
        switch kind {
        case .text, .json: return text.databaseValue
        case .number:
            guard let number = Int64(text) else { throw PostgresText.Damaged(reason: "a number is written wrongly") }
            return number.databaseValue
        case .flag:
            guard text == "t" || text == "f" else { throw PostgresText.Damaged(reason: "a yes or no is written wrongly") }
            return (text == "t").databaseValue
        case .time:
            guard let time = PostgresText.time(text) else { throw PostgresText.Damaged(reason: "a time is written wrongly") }
            return time.micros.databaseValue
        case .list: return try json(PostgresText.list(text)).databaseValue
        }
    }

    /// What the portable version's 13th migration did. Before it, what the user decided was marked with another word, which is
    /// whatever isn't one of the known ones.
    private static func useNewWords(_ table: String, _ columns: [String], _ fields: inout [String?]) throws {
        func change(_ column: String, unless known: Set<String>, to word: String) {
            if let i = columns.firstIndex(of: column), let value = fields[i], !known.contains(value) { fields[i] = word }
        }
        if table == "jobs" {
            change("decided_by", unless: ["filter", "agent", "user"], to: "user")
            change("fit_by", unless: ["agent", "user"], to: "user")
        } else if table == "drafts" {
            change("state", unless: ["needs_user", "ready", "approved", "sending", "unknown", "sent"], to: "needs_user")
            guard let i = columns.firstIndex(of: "answers"), let text = fields[i],
                var answers = try? JSONDecoder().decode([[String: String]].self, from: Data(text.utf8))
            else { return }
            for n in answers.indices where answers[n]["source"].flatMap(AnswerSource.init) == nil { answers[n]["source"] = "user" }
            fields[i] = try json(answers)
        }
    }

    // MARK: Resumes

    private func unpackResumes(_ archive: Archive) throws -> URL? {
        let entries = archive.filter { $0.path.hasPrefix("resumes/") && $0.type != .directory }
        if entries.isEmpty { return nil }
        // In the same place, so that moving them afterwards can't fail halfway for lack of space.
        let folder = folders.resumes.appending(path: ".import-\(UUID().uuidString)")
        do {
            for entry in entries {
                let parts = entry.path.split(separator: "/").dropFirst()
                if entry.type != .file || parts.isEmpty || parts.contains("..") || entry.path.contains("\\") {
                    throw Problem.invalid("The file has a resume with a name that isn't allowed")
                }
                let target = folder.appending(path: parts.joined(separator: "/"))
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = try archive.extract(entry, to: target)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return folder
    }

    private func moveResumes(from folder: URL) throws {
        let files = FileManager.default
        let root = folders.resumes.resolvingSymlinksInPath().standardizedFileURL
        for case let name as String in files.enumerator(atPath: folder.path) ?? .init() {
            let source = folder.appending(path: name)
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: source.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            let target = root.appending(path: name)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let place = target.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            guard place == root.path || place.hasPrefix(root.path + "/") else {
                throw Problem.invalid("The file has a resume with a name that isn't allowed")
            }
            try Data(contentsOf: source).write(to: target, options: .atomic)
        }
    }
}
