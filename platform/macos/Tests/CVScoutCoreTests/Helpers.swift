import Foundation
import GRDB
import Synchronization
import Testing

@testable import CVScoutCore

let repository = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL
let cases = repository.appending(path: "shared/cases")

let experience = """
    # Sam Doe

    ## Contact

    | Field | Value |
    |---|---|
    | Name | Sam Doe |
    | Email | sam@example.com |
    | Phone | (555) 010-0000 |
    | Location | Reno, NV |

    ## Professional experience

    ### Acme: Nurse (2020 – 2024)

    - Cared for 20 patients a day.

    ## Education and university work

    ## Projects

    ## Skills

    """

/// A new installation in a folder of its own, whose clock can be moved. The folder is deleted afterwards.
final class Installation: Sendable {
    let store: Store
    let folder: URL
    /// The store holds on to it, so the folder stays for as long as anything uses the store, also when the installation itself is gone.
    private final class Clock: Sendable {
        let ahead = Mutex<TimeInterval>(0)
        let folder: URL

        init(_ folder: URL) { self.folder = folder }

        deinit { try? FileManager.default.removeItem(at: folder) }
    }
    private let clock: Clock

    init(isSetUp: Bool = true, links: LinkChecker = LinkChecker { _ in 404 }) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "cv-scout-test-\(UUID().uuidString)")
        let clock = Clock(folder)
        self.clock = clock
        store = try Store(
            .init(database: folder.appending(path: "data.sqlite"), resumes: folder.appending(path: "resumes"), shared: repository),
            links: links, clock: { Date.now.addingTimeInterval(clock.ahead.withLock { $0 }) })
        if isSetUp {
            try store.saveDocument(.experience, text: experience)
            try store.saveDocument(.applicationAnswers, text: "# Standard answers")
            try store.saveDocument(.relevantJobs, text: "# What counts as a relevant job")
        }
    }

    func wait(_ time: TimeInterval) { clock.ahead.withLock { $0 += time } }

    func sql(_ sql: String, _ arguments: StatementArguments = []) throws {
        try store.database.write { try $0.execute(sql: sql, arguments: arguments) }
    }

    /// Everything in the database, for comparing.
    func contents() throws -> [String: [String]] {
        try store.database.read { db in
            let tables = try String.fetchAll(
                db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite%' AND name NOT LIKE 'grdb%'")
            return try Dictionary(uniqueKeysWithValues: tables.map { ($0, try Row.fetchAll(db, sql: "SELECT * FROM \($0)").map(\.description).sorted()) })
        }
    }

    // MARK: Shortcuts

    /// The numbers at the end of the addresses, in the order of a list.
    func queue(_ query: JobQuery) throws -> [Int] { try store.jobs(query).items.map { Int($0.url.split(separator: "/").last!)! } }
    func queue(_ list: JobList = .new) throws -> [Int] { try queue(JobQuery(list)) }

    func accepted(_ n: Int = 1, company: String = "Acme") throws -> Int64 {
        try store.savePostings([posting(n, company: company)])
        return try store.judge(id(n), accept: true, by: .agent, reason: "Fits", rank: 2).id
    }

    func id(_ n: Int) throws -> Int64 {
        try store.database.read { try Int64.fetchOne($0, sql: "SELECT id FROM jobs WHERE url LIKE ?", arguments: ["%/\(n)"])! }
    }

    func progress(_ job: Int64) throws -> JobProgress? { try store.job(job).progress }

    /// - Parameter verdict: What the screening says. nil leaves the resume unscreened.
    func makeResume(_ job: Int64, _ verdict: Verdict? = .interview) throws {
        try store.saveResume(job: job, content: #"{"experience": []}"#)
        let request = try #require(try store.resumesToMake().items.first { $0.jobId == job })
        try store.finishResume(request.id, .pdf(pdf, pageFill: 90))
        if let verdict, try progress(job) == .toScreen { try screen(job, verdict) }
    }

    @discardableResult
    func screen(_ job: Int64, _ verdict: Verdict) throws -> Screening {
        try store.saveScreening(
            job: job, resume: #require(try store.resume(forJob: job)).id, verdict, reasons: ["Because"], changes: ["Show Go"],
            requirements: [Requirement("Go", shown: .no)])
    }

    @discardableResult
    func prepare(_ job: Int64, answers: [FormAnswer] = [answer], missing: [MissingAnswer] = []) async throws -> Draft {
        try await store.saveDraft(job: job, formURL: "https://acme.com/apply", answers: answers, missing: missing)
    }

    func approved(_ n: Int = 1) async throws -> Int64 {
        let job = try accepted(n)
        try makeResume(job)
        try store.approve([.init(try await prepare(job))])
        return job
    }

    func needing(_ step: AgentStep) throws -> [Int64] { try store.jobsNeeding(step).items.map(\.job.id) }
}

let pdf = Data("%PDF-1.7 test".utf8)
let answer = FormAnswer(question: "Are you a U.S. citizen?", answer: "Yes", source: .applicationAnswers)
let notice = MissingAnswer(question: "Notice period?")

func posting(
    _ n: Int, title: String? = nil, company: String? = "Acme", location: String? = "Seattle, WA", workplace: Workplace? = nil,
    payMin: Int? = nil, payMax: Int? = nil, description: String? = "Do it", postedAt: Date? = nil, preferred: Bool = false, score: Int = 1,
    rejection: String? = nil
) -> Posting {
    Posting(
        url: "https://acme.com/jobs/\(n)", title: title ?? "Software Engineer \(n + 1)", company: company, location: location,
        workplace: workplace, payMin: payMin, payMax: payMax, description: description, postedAt: postedAt, preferred: preferred, score: score,
        rejection: rejection)
}

func date(_ text: String) -> Date { PostgresText.time(text + " 00:00:00+00")! }

/// The work is refused, with a message that has these words.
func expectRefused(_ words: String = "", sourceLocation: SourceLocation = #_sourceLocation, _ work: () async throws -> Void) async {
    do {
        try await work()
        Issue.record("This should have been refused", sourceLocation: sourceLocation)
    } catch let problem as Problem {
        let message = problem.localizedDescription
        #expect(words.isEmpty || message.contains(words), "\(message)", sourceLocation: sourceLocation)
    } catch {
        Issue.record(error, sourceLocation: sourceLocation)
    }
}
