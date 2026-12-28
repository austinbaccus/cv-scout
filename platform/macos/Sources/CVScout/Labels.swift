import CVScoutCore
import Foundation

extension Stage {
    var name: String {
        switch self {
        case .applied: "Applied"
        case .phoneScreen: "Phone screen"
        case .round1: "Round 1"
        case .round2: "Round 2"
        case .round3: "Round 3"
        case .round4: "Round 4"
        case .round5: "Round 5"
        case .final: "Final round"
        }
    }
}

extension Outcome {
    var name: String {
        switch self {
        case .noResponse: "No response"
        case .interviewing: "Interviewing"
        case .noInterview: "No interview"
        case .noOffer: "No offer"
        case .offer: "Offer"
        case .withdrawn: "Withdrawn"
        }
    }
}

extension JobStage {
    var name: String {
        switch self {
        case .new: "New"
        case .notInterested: "Not interested"
        case .fitRated: "Fit rated"
        case .lowFit: "Low fit"
        case .resumeCreated: "Resume created"
        case .resumeNeedsWork: "CV needs work"
        case .applied: "Applied"
        }
    }

    var meaning: String {
        switch self {
        case .new: "Found, and not rated yet"
        case .notInterested: "Turned down by the filter, an agent or you"
        case .fitRated: "A fit of 3 or higher, and no resume yet"
        case .lowFit: "A fit of 1 or 2, and no resume yet"
        case .resumeCreated: "Has a resume, and isn’t sent yet"
        case .resumeNeedsWork: "The resume has a problem, or you asked for changes"
        case .applied: "Sent"
        }
    }

    var whenEmpty: String {
        switch self {
        case .new: "Every job found so far has been rated."
        case .notInterested: "No job has been turned down."
        case .fitRated: "No job with a fit of 3 or higher is waiting for a resume."
        case .lowFit: "No job has a fit of 1 or 2."
        case .resumeCreated: "No resumes yet. Once you or an agent pick a job, an agent can write its resume."
        case .resumeNeedsWork: "No resume needs changes."
        case .applied: "No applications yet."
        }
    }
}

/// Such as "1 job" or "2,000 jobs".
func count(_ n: Int, _ thing: String) -> String { "\(n.formatted()) \(thing)\(n == 1 ? "" : "s")" }

func fileSize(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }

let fitNames = ["0 · Not rated yet", "1 · Long shot", "2 · Hard", "3 · Fair chance", "4 · Likely", "5 · Easy"]

/// Such as "Dec 25", with the year when it's another one.
func day(_ date: Date) -> String {
    let isThisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
    return date.formatted(isThisYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
}

/// Such as "3 h ago", short enough for a column.
func ago(_ date: Date) -> String {
    let minutes = Int(Date.now.timeIntervalSince(date) / 60)
    if minutes < 1 { return "just now" }
    if minutes < 60 { return "\(minutes) min ago" }
    if minutes < 60 * 24 { return "\(minutes / 60) h ago" }
    let days = minutes / (60 * 24)
    return days < 31 ? "\(days) d ago" : day(date)
}
