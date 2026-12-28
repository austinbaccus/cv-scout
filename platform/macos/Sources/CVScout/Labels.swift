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
    var name: String { lines.joined(separator: " ") }

    /// The name on short lines, to fit under a circle.
    var lines: [String] {
        switch self {
        case .found: ["Found"]
        case .notInterested: ["Not", "interested"]
        case .rated: ["Rated"]
        case .badFit: ["Bad fit"]
        case .resumeMade: ["Resume", "made"]
        case .resumeNeedsWork: ["Resume", "needs work"]
        case .screened: ["Screened"]
        case .needsAttention: ["Needs", "attention"]
        case .toApprove: ["Applications", "ready for", "approval"]
        case .approved: ["Approved"]
        case .applied: ["Applied"]
        case .noInterview: ["No", "interview"]
        case .interview: ["Interview"]
        case .offer: ["Offer"]
        case .noOffer: ["No offer"]
        case .withdrawn: ["Withdrawn"]
        }
    }

    /// The command that has an agent move these jobs on, if there is one.
    var command: String? {
        switch self {
        case .found: "/cv-rate-jobs"
        case .rated, .resumeNeedsWork: "/cv-make-resumes"
        case .resumeMade: "/cv-screen-resumes"
        case .screened: "/cv-prepare-applications"
        case .approved: "/cv-submit-applications"
        case .applied: "/cv-check-email"
        default: nil
        }
    }

    var meaning: String {
        switch self {
        case .found: "Not rated yet"
        case .notInterested: "Turned down by the filter, an agent or you, or taken down before you applied"
        case .rated: "A fit of 3 or higher, and no resume yet"
        case .badFit: "A fit of 1 or 2, and no resume"
        case .resumeMade: "Has a resume that isn’t screened yet"
        case .resumeNeedsWork: "The resume wouldn’t get an interview, failed its checks, or was sent back by you"
        case .screened: "The resume would get an interview, or you use it anyway, and there is no application yet"
        case .needsAttention: "The application waits for an answer or a check from you"
        case .toApprove: "The application waits for your approval"
        case .approved: "You approved the application, and it isn’t sent yet"
        case .applied: "Sent, and no answer yet"
        case .noInterview: "Turned down without an interview"
        case .interview: "Invited to an interview, and no decision yet"
        case .offer: "You got an offer"
        case .noOffer: "Turned down after an interview"
        case .withdrawn: "You pulled out after applying"
        }
    }

    var whenEmpty: String {
        switch self {
        case .found: "Every job found so far has been rated."
        case .notInterested: "No job has been turned down."
        case .rated: "No job with a fit of 3 or higher is waiting for a resume."
        case .badFit: "No job has a fit of 1 or 2."
        case .resumeMade: "No resume is waiting to be screened."
        case .resumeNeedsWork: "No resume needs work."
        case .screened: "No job with a screened resume is waiting for its application to be prepared."
        case .needsAttention: "No application needs anything from you."
        case .toApprove: "No application is waiting for your approval."
        case .approved: "No approved application is waiting to be sent."
        case .applied: "No application is waiting for an answer."
        case .noInterview: "No application was turned down without an interview."
        case .interview: "No interviews at the moment."
        case .offer: "No offers yet."
        case .noOffer: "No interview ended without an offer."
        case .withdrawn: "You haven’t withdrawn an application."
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
