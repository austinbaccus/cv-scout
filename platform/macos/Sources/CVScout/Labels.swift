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
        case .found: "Found"
        case .notInterested: "Not interested"
        case .rated: "Rated"
        case .badFit: "Bad fit"
        case .resumeMade: "Resume made"
        case .prepared: "Application prepared"
        case .needsAttention: "Needs attention"
        case .toApprove: "Ready to approve"
        case .applied: "Applied"
        case .noInterview: "No interview"
        case .interview: "Interview"
        case .hired: "Hired"
        case .notHired: "Not hired"
        }
    }

    var meaning: String {
        switch self {
        case .found: "Not rated yet"
        case .notInterested: "Turned down by the filter, an agent or you"
        case .rated: "A fit of 3 or higher, and no finished resume yet"
        case .badFit: "A fit of 1 or 2, and no finished resume"
        case .resumeMade: "Has a resume, and no application yet"
        case .prepared: "You approved the application, and it isn’t sent yet"
        case .needsAttention: "The application waits for an answer or a check from you"
        case .toApprove: "The application waits for your approval"
        case .applied: "Sent, and no answer yet"
        case .noInterview: "Turned down, or withdrawn by you, before an interview"
        case .interview: "Invited to an interview, and no decision yet"
        case .hired: "You got an offer"
        case .notHired: "No offer after an interview, or withdrawn by you"
        }
    }

    var whenEmpty: String {
        switch self {
        case .found: "Every job found so far has been rated."
        case .notInterested: "No job has been turned down."
        case .rated: "No job with a fit of 3 or higher is waiting for a resume."
        case .badFit: "No job has a fit of 1 or 2."
        case .resumeMade: "No job with a resume is waiting for its application to be prepared."
        case .prepared: "No approved application is waiting to be sent."
        case .needsAttention: "No application needs anything from you."
        case .toApprove: "No application is waiting for your approval."
        case .applied: "No application is waiting for an answer."
        case .noInterview: "No application ended before an interview."
        case .interview: "No interviews at the moment."
        case .hired: "No offers yet."
        case .notHired: "No interview ended without an offer."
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
