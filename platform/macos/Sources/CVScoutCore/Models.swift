import Foundation
import GRDB

/// A row of the database, with snake_case columns and times in microseconds.
public protocol StoredRow: Decodable, FetchableRecord, Sendable {}

extension StoredRow {
    public static var databaseColumnDecodingStrategy: DatabaseColumnDecodingStrategy { .convertFromSnakeCase }
    public static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .custom { value in Int64.fromDatabaseValue(value).map(Date.init(micros:)) }
    }
}

/// Who decided something.
public enum Decider: String, Codable, Sendable { case filter, agent, user }

public enum Workplace: String, Codable, Sendable, CaseIterable { case remote, hybrid, onsite }

// MARK: - Sources

public enum SourceKind: String, Codable, Sendable, CaseIterable { case company, board }

/// Who reads a site. `detect` means that the finder still has to find out.
public enum SourceReader: String, Codable, Sendable, CaseIterable { case detect, finder, agent }

public struct Source: StoredRow, Identifiable, Hashable {
    public let id: Int64
    public let name: String
    public let url: String
    public let enabled: Bool
    public let feed: String?
    public let board: String?
    public let checkRequested: Bool
    public let lastCheckedAt: Date?
    public let lastError: String?
    public let createdAt: Date
    public let reader: SourceReader
    public let kind: SourceKind
    public let imported: Bool
    public let industry: String?
    public let listed: Int?
    public let openJobs: Int
}

public struct Candidate: StoredRow, Identifiable {
    public let id: Int64
    public let feed: String
    public let board: String
    public let name: String?
    public let industry: String?
}

/// A company board that the finder has learned of.
public struct FoundBoard: Sendable {
    public var feed: String
    public var board: String
    public var name: String?
    public var industry: String?

    public init(feed: String, board: String, name: String? = nil, industry: String? = nil) {
        (self.feed, self.board, self.name, self.industry) = (feed, board, name, industry)
    }
}

public struct CandidateTotals: StoredRow, Equatable {
    public let known: Int
    public let unchecked: Int
    public let added: Int
    public let lastSearchAt: Date?
}

public struct FinderProgress: Sendable {
    public struct Trouble: StoredRow {
        public let name: String
        public let problem: String
    }
    public let waiting: Int
    public let lastReadAt: Date?
    public let problems: [Trouble]
}

// MARK: - Jobs

public enum JobStatus: String, Codable, Sendable { case new, accepted, rejected }

/// The lists on the Jobs page, and `all`. `accepted` has the jobs still to apply to that someone picked or that have a resume.
public enum JobList: String, Codable, Sendable, CaseIterable { case new, held, accepted, rejected, all }

/// The circles on the Jobs page, in the order it happens. Every job is in exactly one of them.
public enum JobStage: String, Codable, Sendable, CaseIterable {
    case found
    /// Also those that were taken down before the user applied.
    case notInterested = "not_interested"
    case rated
    case badFit = "bad_fit"
    case resumeMade = "resume_made"
    /// Its resume didn't pass the checks or the screening, or the user sent it back.
    case resumeNeedsWork = "resume_needs_work"
    /// Its resume passed the screening, or the user wants to use it anyway.
    case screened
    case toApprove = "to_approve"
    case needsAttention = "needs_attention"
    case approved
    /// Sent, and no answer yet.
    case applied
    case noInterview = "no_interview"
    case interview
    case offer
    case noOffer = "no_offer"
    case withdrawn

    /// Whether the user can still be deciding about these jobs, so they can be to review, held or interesting.
    public var isBeforeResume: Bool { [.found, .rated, .badFit].contains(self) }

    /// Whether these jobs have a resume and are still on their way to being sent.
    public var isUnderway: Bool { [.resumeMade, .resumeNeedsWork, .screened, .toApprove, .needsAttention, .approved].contains(self) }
}

/// Where a job that wasn't turned down stands on its way to being sent, in the order it happens.
public enum JobProgress: String, Codable, Sendable, CaseIterable {
    case needsResume = "needs_resume"
    case makingResume = "making_resume"
    case resumeProblem = "resume_problem"
    case toScreen = "to_screen"
    /// It didn't pass the screening, and an agent can improve it.
    case needsRewrite = "needs_rewrite"
    /// It didn't pass the screening, and another version wouldn't help.
    case decideResume = "decide_resume"
    case resumeReady = "resume_ready"
    case needsYou = "needs_you"
    case toApprove = "to_approve"
    case approved
    case sending
    case checkSent = "check_sent"
    case applied

    /// Whether it waits for the user, not for an agent.
    public var isYours: Bool { [.decideResume, .needsYou, .toApprove, .checkSent].contains(self) }
}

/// Why an application waits for the user, in the order that the lists sort by. An agent says which kind of blocker there is.
public enum Attention: String, Codable, Sendable, CaseIterable {
    case securityCode = "security_code"
    case accountNeeded = "account_needed"
    case applicationLimit = "application_limit"
    /// Nothing is in the way but questions, so an agent never says this one.
    case questions
    case antiAI = "anti_ai"
    case other
    /// It may have been sent. That isn't a blocker either.
    case checkSent = "check_sent"
}

public struct Job: StoredRow, Identifiable, Hashable {
    public let id: Int64
    public let sourceId: Int64?
    public let sourceName: String?
    public let url: String
    public let applyUrl: String?
    public let company: String
    public let title: String
    public let location: String?
    public let workplace: Workplace?
    public let payMin: Int?
    public let payMax: Int?
    public let preferred: Bool
    public let status: JobStatus
    public let decidedBy: Decider?
    public let rank: Int?
    public let reason: String?
    public let postedAt: Date?
    public let foundAt: Date
    public let closedAt: Date?
    public let fit: Int
    public let fitReason: String?
    public let fitBy: Decider?
    public let applicationId: Int64?
    /// The file that went out with its application. Not there when the user applied with one that CV Scout doesn't have.
    public let sentResume: String?
    public let progress: JobProgress?
    /// Only there while its application waits for the user.
    public let attention: Attention?
    /// Only there when one job is asked for, because it can be long.
    public let description: String?
}

public struct JobPage: Sendable, Equatable {
    public let total: Int
    public let offset: Int
    public let items: [Job]
}

/// What each column of the Jobs page sorts by. `best` is the order of the queue.
public enum JobSort: String, Codable, Sendable, CaseIterable {
    case best, title, company, location, workplace, pay, posted, fit, progress
}

public struct JobQuery: Sendable, Equatable {
    public var list: JobList = .accepted
    public var search = ""
    public var limit = 50
    public var offset = 0
    public var sort: JobSort = .best
    public var descending = false
    public var remote: Bool?
    public var minFit: Int?
    public var maxFit: Int?
    public var progress: JobProgress?
    public var stage: JobStage?
    public var attention: Attention?

    public init(_ list: JobList = .accepted) { self.list = list }
}

public struct SavedPosting: StoredRow {
    public let url: String
    public let status: JobStatus
    public let open: Bool
}

public struct SaveCounts: Sendable, Equatable {
    public var added = 0
    public var toReview = 0
    public var updated = 0
    public var duplicates = 0
    public var closed = 0
    public var invalid = 0
    public var skipped = 0
}

/// A step that an agent does.
public enum AgentStep: String, Codable, Sendable, CaseIterable { case rate, resume, screen, prepare, submit }

/// A job that's ready for a step.
public struct ReadyJob: StoredRow {
    public let job: Job
    public let resumeProblems: [String]
    public let resumeFeedback: String?
    /// Employers cap how many applications they take from one person.
    public let othersAtCompany: Int
    /// Why the last resume that was screened didn't pass. Only there when the job needs a new one.
    public internal(set) var screening: Screening?

    private enum Keys: String, CodingKey { case resumeProblems, resumeFeedback, othersAtCompany }

    public init(from decoder: any Decoder) throws {
        job = try Job(from: decoder)
        let row = try decoder.container(keyedBy: Keys.self)
        resumeProblems = try row.decodeIfPresent([String].self, forKey: .resumeProblems) ?? []
        resumeFeedback = try row.decodeIfPresent(String.self, forKey: .resumeFeedback)
        othersAtCompany = try row.decode(Int.self, forKey: .othersAtCompany)
    }
}

// MARK: - Resumes and unsent applications

public enum ResumeState: String, Codable, Sendable { case waiting, ready, failed, sentBack = "sent_back" }

public struct Resume: StoredRow, Identifiable, Equatable {
    public let id: Int64
    public let jobId: Int64
    /// The JSON the agent wrote.
    public let content: String
    public let state: ResumeState
    public let problems: [String]
    public let file: String?
    public let pageFill: Int?
    public let feedback: String?
    public let createdAt: Date
}

public enum Verdict: String, Codable, Sendable {
    case interview
    /// No interview, and a better resume could change that.
    case improve
    /// No interview, because the user doesn't have something that the job requires.
    case unqualified
}

/// Something the posting asks for, and how well the resume shows it.
public struct Requirement: Codable, Sendable, Equatable, Hashable {
    public enum Shown: String, Codable, Sendable { case yes, weakly, no }

    public var requirement: String
    /// False for what is only nice to have.
    public var required: Bool
    public var shown: Shown
    /// The words on the resume that show it.
    public var line: String?

    public init(_ requirement: String, required: Bool = true, shown: Shown, line: String? = nil) {
        (self.requirement, self.required, self.shown, self.line) = (requirement, required, shown, line)
    }
}

/// What an agent in the place of the employer's screening software said about one version of a resume.
public struct Screening: StoredRow, Equatable {
    public let resumeId: Int64
    public let verdict: Verdict
    public let reasons: [String]
    /// What would change the verdict.
    public let changes: [String]
    public let requirements: [Requirement]
    /// When the user chose to use the resume anyway.
    public let overruledAt: Date?
    public let createdAt: Date
}

public enum DraftState: String, Codable, Sendable { case needsUser = "needs_user", ready, approved, sending, unknown, sent }

/// Where an answer on a form came from.
public enum AnswerSource: String, Codable, Sendable {
    case applicationAnswers = "application-answers"
    case experience, profile, posting
    case savedAnswers = "saved-answers"
    case written, user
}

public struct FormAnswer: Codable, Sendable, Equatable, Hashable {
    public var question: String
    public var answer: String
    public var source: AnswerSource

    public init(question: String, answer: String, source: AnswerSource) {
        (self.question, self.answer, self.source) = (question, answer, source)
    }
}

/// A question on a form that only the user can answer.
public struct MissingAnswer: Codable, Sendable, Equatable, Hashable {
    public var question: String
    public var required: Bool
    /// What the form offers to choose from, if it does.
    public var options: [String]
    /// Why an agent can't answer it.
    public var why: String?

    public init(question: String, required: Bool = true, options: [String] = [], why: String? = nil) {
        (self.question, self.required, self.options, self.why) = (question, required, options, why)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        question = try values.decode(String.self, forKey: .question)
        required = try values.decodeIfPresent(Bool.self, forKey: .required) ?? true
        options = try values.decodeIfPresent([String].self, forKey: .options) ?? []
        why = try values.decodeIfPresent(String.self, forKey: .why)
    }
}

public struct Draft: StoredRow, Identifiable, Equatable {
    public var id: Int64 { jobId }
    public let jobId: Int64
    public let formUrl: String
    public let answers: [FormAnswer]
    public let missing: [MissingAnswer]
    public let blocker: String?
    public let blockerKind: Attention?
    public let state: DraftState
    public let version: Int
    public let note: String?
    public let approvedAt: Date?
    public let startedAt: Date?
    public let updatedAt: Date
    public let company: String
    public let title: String
    public let location: String?
    public let workplace: Workplace?
    public let payMin: Int?
    public let payMax: Int?
    public let url: String
    public let closedAt: Date?
    public let fit: Int
    public let resume: String?
    public let progress: JobProgress?
    public let attention: Attention?
}

public struct SavedAnswer: StoredRow, Codable, Equatable {
    public let question: String
    public let answer: String
    public let company: String?
    public let at: Date

    public init(question: String, answer: String, company: String?, at: Date) {
        (self.question, self.answer, self.company, self.at) = (question, answer, company, at)
    }
}

/// What came of sending an application.
public enum SubmissionResult: String, Codable, Sendable { case sent, unknown, notSent = "not_sent" }

// MARK: - Applications

public enum Stage: String, Codable, Sendable, CaseIterable {
    case applied
    case phoneScreen = "phone_screen"
    case round1 = "round_1"
    case round2 = "round_2"
    case round3 = "round_3"
    case round4 = "round_4"
    case round5 = "round_5"
    case final

    /// 0 for applied, up to 7 for the final round.
    public var step: Int { Self.allCases.firstIndex(of: self)! }
}

public enum Outcome: String, Codable, Sendable, CaseIterable {
    case noResponse = "no_response"
    case interviewing
    case noInterview = "no_interview"
    case noOffer = "no_offer"
    case offer
    case withdrawn

    public var isActive: Bool { self == .noResponse || self == .interviewing }
}

public enum ApplicationList: String, Codable, Sendable, CaseIterable { case active, decided, all }

public struct ApplicationEvent: StoredRow, Hashable {
    public let applicationId: Int64
    public let stage: Stage
    public let outcome: Outcome
    public let at: Date
}

public struct Application: StoredRow, Identifiable, Hashable {
    public let id: Int64
    public let jobId: Int64
    public let stage: Stage
    public let outcome: Outcome
    public let resume: String?
    public let notes: String
    public let appliedAt: Date
    public let updatedAt: Date
    public let company: String
    public let title: String
    public let location: String?
    public let workplace: Workplace?
    public let payMin: Int?
    public let payMax: Int?
    public let url: String
    public let applyUrl: String?
    public let closedAt: Date?
    public let fit: Int
    public let sourceName: String?
    public internal(set) var events: [ApplicationEvent] = []

    private enum CodingKeys: String, CodingKey {
        case id, jobId, stage, outcome, resume, notes, appliedAt, updatedAt, company, title, location, workplace, payMin, payMax
        case url, applyUrl, closedAt, fit, sourceName
    }
}

// MARK: - Stats

public struct Stats: Sendable, Equatable {
    public struct Day: Sendable, Equatable {
        /// Such as 2026-12-25, in the time zone that was asked for.
        public let date: String
        public let count: Int
    }
    public struct Jobs: StoredRow, Equatable {
        public let toApply: Int
        public let toReview: Int
        public let held: Int
        public let foundThisWeek: Int
        public let read: Int
    }
    public struct Sources: StoredRow, Equatable {
        public let total: Int
        public let enabled: Int
        public let failing: Int
    }
    public let applications: Int
    public let applicationsThisWeek: Int
    public let interviews: Int
    public let outcomes: [Outcome: Int]
    /// How many got at least as far as each stage.
    public let reached: [Stage: Int]
    public let perDay: [Day]
    public let today: String
    public let jobs: Jobs
    public let sources: Sources
}
