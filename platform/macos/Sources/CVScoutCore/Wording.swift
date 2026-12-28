import Foundation

/// What a job, a prepared application and a sent one have in common.
public protocol JobFacts {
    var company: String { get }
    var title: String { get }
    var location: String? { get }
    var workplace: Workplace? { get }
    var payMin: Int? { get }
    var payMax: Int? { get }
}

extension Job: JobFacts {}
extension Draft: JobFacts {}
extension Application: JobFacts {}

extension Workplace {
    public var name: String {
        switch self {
        case .remote: "Remote"
        case .hybrid: "Hybrid"
        case .onsite: "On-site"
        }
    }
}

private let saysRemote = Pattern(#"\bremote\b"#)

extension JobFacts {
    /// Some postings only say it in the location.
    public var workMode: String? { workplace?.name ?? (saysRemote.isIn(location ?? "") ? Workplace.remote.name : nil) }

    public var place: String {
        guard let location else { return workplace?.name ?? "Location not stated" }
        guard let name = workplace?.name, !location.lowercased().contains(name.lowercased()) else { return location }
        return "\(location) · \(name)"
    }

    /// Such as "$120k–$150k".
    public var pay: String? {
        func thousands(_ n: Int) -> String { "$\(Int((Double(n) / 1000).rounded()))k" }
        if let payMin, let payMax { return "\(thousands(payMin))–\(thousands(payMax))" }
        return (payMin ?? payMax).map(thousands)
    }

    /// Whether every word is in the company, title or location.
    public func matches(_ search: String) -> Bool {
        let text = "\(company) \(title) \(location ?? "")".lowercased()
        return search.lowercased().split(whereSeparator: \.isWhitespace).allSatisfy { text.contains($0) }
    }
}

extension JobProgress {
    public var name: String {
        switch self {
        case .needsResume: "Needs resume"
        case .makingResume: "Making resume"
        case .resumeProblem: "Resume problem"
        case .toScreen: "To screen"
        case .needsRewrite: "Needs rewrite"
        case .decideResume: "Your call"
        case .resumeReady: "Resume ready"
        case .needsYou: "Needs you"
        case .toApprove: "To approve"
        case .approved: "Approved"
        case .sending: "Sending"
        case .checkSent: "Check if sent"
        case .applied: "Applied"
        }
    }
}

extension Attention {
    public var name: String {
        switch self {
        case .securityCode: "Security code"
        case .accountNeeded: "Account needed"
        case .applicationLimit: "Too many applications"
        case .questions: "Questions to answer"
        case .antiAI: "Anti-AI challenge"
        case .other: "Other"
        case .checkSent: "Check if sent"
        }
    }
}

extension AccountState {
    public var name: String {
        switch self {
        case .new: "Not made yet"
        case .waiting: "Waiting for the email to confirm"
        case .working: "Works"
        case .locked: "Needs you"
        }
    }
}

extension Stage {
    /// The results that make sense for how far an application got.
    public var outcomes: [Outcome] {
        self == .applied ? [.noResponse, .noInterview, .offer, .withdrawn] : [.interviewing, .noResponse, .noOffer, .offer, .withdrawn]
    }
}

extension Draft {
    /// For sorting, in the same order as the list of jobs: by progress, and those that need the same from the user together.
    public var standing: Int {
        let progress = progress.flatMap(JobProgress.allCases.firstIndex) ?? JobProgress.allCases.count
        return progress * 10 + (attention.flatMap(Attention.allCases.firstIndex) ?? 0)
    }

    public var leftToDo: String {
        if progress == .checkSent { return "Find out whether it was sent" }
        guard progress == .needsYou else { return note ?? "" }
        let questions = missing.isEmpty ? nil : "Answer \(missing.count) \(missing.count == 1 ? "question" : "questions")"
        return [questions, blocker].compactMap { $0 }.joined(separator: ". ")
    }

    /// Whether the user can still change it.
    public var isEditable: Bool { progress == .needsYou || progress == .toApprove || progress == .approved }
}
